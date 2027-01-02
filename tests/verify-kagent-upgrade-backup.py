#!/usr/bin/env python3
"""The backup gate before kagent 2.0 migrates its database in place.

The connectivity chart renders the pre-upgrade hook Job
<release>-kagent-upgrade-backup and the Roles it needs while postgres.backup,
postgres.backup.kagentUpgradeGate, kagent and the kagent-v2 database are on,
and nothing otherwise. The hook's script is run against a stub kubectl: it
backs up only while the controller Deployment carries a 1.x helm.sh/chart
label, and fails when the Backup fails. The meta chart raises the connectivity
release's timeout to cover the wait unless an own timeout is set.

Usage: verify-kagent-upgrade-backup.py <meta chart> <connectivity chart>
"""
import os
import stat
import subprocess
import sys
import tempfile

import yaml

CONN = ["--set", "ingress.parentRefs[0].name=x", "--set", "components.kagent.enabled=true",
        "--set", "postgres.enabled=true"]
BACKUP = [*CONN, "--set", "postgres.backup.enabled=true",
          "--set", "postgres.backup.objectStore.destinationPath=s3://kagent-pg-backups/",
          "--set", "postgres.backup.objectStore.s3.accessKeyId.name=minio",
          "--set", "postgres.backup.objectStore.s3.secretAccessKey.name=minio"]
META = ["--set", "ingress.parentRefs[0].name=x", "--set", "components.kagent.enabled=true",
        "--set", "kagent.harness.snapshotLocation=s3://ci-agent-snapshots/agents",
        "--set", "substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-db",
        "--set", "global.identity.issuerUrl=https://dex.ci.example.com",
        "--set", "global.identity.clientId=agent-platform"]
JOB = "t-kagent-upgrade-backup"

STUB = """#!/bin/sh
echo "$*" >>"$STUB_LOG"
case "$*" in
  *"get deployment"*"-o name"*) [ -n "$STUB_CHART" ] && echo "deployment.apps/kagent-controller"; exit 0 ;;
  *"get deployment"*) [ "$STUB_CHART" = unlabelled ] || printf '%s' "$STUB_CHART"; exit 0 ;;
  *"create -f -"*) cat >>"$STUB_LOG"; exit 0 ;;
  *"status.phase"*) printf '%s' "$STUB_PHASE"; exit 0 ;;
  *"status.error"*) printf 'object store unreachable'; exit 0 ;;
esac
exit 1
"""


def fail(msg: str) -> None:
    sys.exit(f"FAIL: {msg}")


def render(chart: str, args: list[str]) -> list[dict]:
    r = subprocess.run(["helm", "template", "t", chart, *args], capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"helm template {chart} {' '.join(args)}: {r.stderr.strip()}")
    return [d for d in yaml.safe_load_all(r.stdout) if d]


def find(docs: list[dict], kind: str, name: str) -> dict | None:
    return next((d for d in docs if d["kind"] == kind and d["metadata"]["name"] == name), None)


def gate_objects(docs: list[dict]) -> list[str]:
    return [f"{d['kind']}/{d['metadata']['name']}" for d in docs if "kagent-upgrade" in d["metadata"]["name"]]


def run_script(script: str, chart: str, phase: str) -> tuple[int, str]:
    with tempfile.TemporaryDirectory() as tmp:
        kubectl = os.path.join(tmp, "kubectl")
        with open(kubectl, "w") as f:
            f.write(STUB)
        os.chmod(kubectl, stat.S_IRWXU)
        log = os.path.join(tmp, "log")
        open(log, "w").close()
        env = {**os.environ, "PATH": f"{tmp}:{os.environ['PATH']}", "STUB_LOG": log,
               "STUB_CHART": chart, "STUB_PHASE": phase}
        r = subprocess.run(["/bin/sh", "-eu", "-c", script], env=env, capture_output=True, text=True, timeout=60)
        with open(log) as f:
            return r.returncode, f.read()


def check_connectivity(conn: str) -> None:
    docs = render(conn, BACKUP)
    job = find(docs, "Job", JOB)
    if not job:
        fail(f"no Job {JOB} with postgres.backup on")
    if job["metadata"]["annotations"].get("helm.sh/hook") != "pre-upgrade":
        fail(f"{JOB} is not a pre-upgrade hook: {job['metadata']['annotations']}")
    if job["spec"]["activeDeadlineSeconds"] != 3720:
        fail(f"{JOB} activeDeadlineSeconds {job['spec']['activeDeadlineSeconds']}, want timeoutSeconds 3600 + 120")
    role = find(docs, "Role", "t-hooks-kagent-upgrade-backup")
    if not role or role["metadata"]["namespace"] != "kagent":
        fail("no Role t-hooks-kagent-upgrade-backup in the kagent namespace")
    want = [{"apiGroups": ["postgresql.cnpg.io"], "resources": ["backups"], "verbs": ["create", "get"]},
            {"apiGroups": ["apps"], "resources": ["deployments"], "resourceNames": ["kagent-controller"], "verbs": ["get"]}]
    if role["rules"] != want:
        fail(f"the backup Role's rules are {role['rules']}, want {want}")
    if "pre-upgrade" not in find(docs, "ServiceAccount", "t-hooks")["metadata"]["annotations"]["helm.sh/hook"]:
        fail("the hook identity is not created for pre-upgrade")
    print("ok: pre-upgrade Job and its Role in the kagent namespace")

    script = job["spec"]["template"]["spec"]["containers"][0]["args"][0]
    code, log = run_script(script, "", "completed")
    if code != 0 or "create" in log:
        fail(f"without a controller Deployment the hook must exit 0 and create nothing (exit {code}): {log}")
    code, log = run_script(script, "kagent-2.0.0", "completed")
    if code != 0 or "create" in log:
        fail(f"on the 2.x line the hook must exit 0 and create nothing (exit {code}): {log}")
    for chart in ("kagent-1.34.0", "unlabelled"):
        code, log = run_script(script, chart, "completed")
        if code != 0 or "kind: Backup" not in log or "method: plugin" not in log \
                or "name: barman-cloud.cloudnative-pg.io" not in log or "name: kagent-pg\n" not in log:
            fail(f"a controller on {chart} must get a completed plugin Backup of kagent-pg (exit {code}): {log}")
    code, log = run_script(script, "kagent-1.34.0", "failed")
    if code == 0:
        fail(f"a failed Backup must fail the hook: {log}")
    print("ok: the hook backs up a 1.x controller only and fails with the Backup")

    snap = render(conn, [*CONN, "--set", "postgres.backup.enabled=true", "--set", "postgres.backup.method=volumeSnapshot",
                         "--set", "postgres.backup.volumeSnapshot.className=csi"])
    snap_script = find(snap, "Job", JOB)["spec"]["template"]["spec"]["containers"][0]["args"][0]
    if "method: volumeSnapshot" not in snap_script or "pluginConfiguration" in snap_script:
        fail("method volumeSnapshot must create a volumeSnapshot Backup without pluginConfiguration")
    print("ok: volumeSnapshot method")

    for label, args in (("postgres.backup off", CONN),
                        ("kagentUpgradeGate off", [*BACKUP, "--set", "postgres.backup.kagentUpgradeGate.enabled=false"]),
                        ("kagent-v2 off", [*BACKUP, "--set", "postgres.databases.kagent-v2.enabled=false"]),
                        ("kagent off", [*BACKUP, "--set", "components.kagent.enabled=false"])):
        if left := gate_objects(render(conn, args)):
            fail(f"{label} still renders {left}")
    print("ok: nothing renders while the gate is off")


def check_meta(meta: str) -> None:
    def timeout(args: list[str]) -> str | None:
        hr = find(render(meta, [*META, *args]), "HelmRelease", "agent-platform-connectivity")
        return hr["spec"].get("timeout")

    backup = ["--set", "postgres.enabled=true", "--set", "postgres.backup.enabled=true",
              "--set", "postgres.backup.objectStore.destinationPath=s3://kagent-pg-backups/",
              "--set", "postgres.backup.objectStore.s3.accessKeyId.name=minio",
              "--set", "postgres.backup.objectStore.s3.secretAccessKey.name=minio"]
    cases = (("no backup", ["--set", "kagent.database.postgres.readWriteConnectionStringSecretRef.name=kagent-db"], None),
             ("backup on", backup, "3900s"),
             ("timeoutSeconds 600", [*backup, "--set", "postgres.backup.kagentUpgradeGate.timeoutSeconds=600"], "900s"),
             ("own timeout", [*backup, "--set", "components.agent-platform-connectivity.timeout=2h"], "2h"),
             ("gate off", [*backup, "--set", "postgres.backup.kagentUpgradeGate.enabled=false"], None))
    for label, args, want in cases:
        if (got := timeout(args)) != want:
            fail(f"meta, {label}: the connectivity release's timeout is {got!r}, want {want!r}")
    print("ok: the meta chart's connectivity timeout covers the wait")


def main() -> None:
    meta, conn = sys.argv[1], sys.argv[2]
    check_connectivity(conn)
    check_meta(meta)


if __name__ == "__main__":
    main()
