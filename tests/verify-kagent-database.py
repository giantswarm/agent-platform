#!/usr/bin/env python3
"""Assert kagent always has a database: the kagent chart deploys no PostgreSQL,
so the meta chart refuses kagent on without the platform's CloudNativePG
database or an own read/write login (agent-platform.validateKagentDatabase).

- refused, naming CloudNativePG as the supported shape: kagent on with
  postgres.enabled off and no own login; postgres.enabled on but
  postgres.databases.kagent-v2 off;
- the platform's database: both logins (readWriteConnectionStringSecretRef,
  ownerConnectionStringSecretRef) the derived Secret kagent-pg-kagent-v2-app,
  key uri, and both roles (config.database.readWrite.role, owner.role) the
  Cluster's application user; an own Secret reference or role stands; a
  Secret reference set to null is derived like an unset one;
- refused: a urlFile, which kagent 2 ignores, while either login is not named;
  admitted with both, which reach the release;
- admitted: an own read/write login, kagent off.

Usage: verify-kagent-database.py <meta chart dir>
Needs PyYAML.
"""
import subprocess
import sys

import yaml

BASE = ["--set", "ingress.parentRefs[0].name=x", "--set", "kagent.harness.snapshotLocation=s3://ci-agent-snapshots/agents",
        "--set", "components.kagent.enabled=true", "--set", "global.identity.issuerUrl=https://dex.ci.example.com",
        "--set", "kagent.controller.auth.audiences[0]=agent-platform",
        "--set", "substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-db"]
MESSAGE = "components.kagent is on without a database: the kagent chart deploys no PostgreSQL"
DERIVED = {"name": "kagent-pg-kagent-v2-app", "key": "uri"}


def render(chart: str, args: list[str]) -> subprocess.CompletedProcess:
    return subprocess.run(["helm", "template", "agent-platform", chart, "-n", "agent-platform", *BASE, *args],
                          capture_output=True, text=True)


def kagent_values(out: str) -> dict:
    for doc in yaml.safe_load_all(out):
        if isinstance(doc, dict) and doc.get("kind") == "HelmRelease" and doc["metadata"]["name"] == "kagent":
            return doc["spec"].get("values") or {}
    sys.exit("FAIL: the render carries no kagent HelmRelease")


def admitted(chart: str, what: str, args: list[str]) -> dict:
    r = render(chart, args)
    if r.returncode != 0:
        sys.exit(f"FAIL: {what} is refused\n{r.stderr}")
    return kagent_values(r.stdout)


def main(chart: str) -> int:
    for what, args in (
        ("no database", []),
        ("postgres.enabled with the kagent-v2 database off", ["--set", "postgres.enabled=true", "--set", "postgres.databases.kagent-v2.enabled=false"]),
    ):
        r = render(chart, args)
        if r.returncode == 0 or MESSAGE not in r.stderr:
            sys.exit(f"FAIL: {what}: the render did not fail naming the supported shape\n{r.stderr}")
        print(f"ok: refused: {what}")

    v = admitted(chart, "the platform's database", ["--set", "postgres.enabled=true"])
    pg = (v.get("database") or {}).get("postgres") or {}
    roles = (v.get("config") or {}).get("database") or {}
    if pg.get("readWriteConnectionStringSecretRef") != DERIVED or pg.get("ownerConnectionStringSecretRef") != DERIVED:
        sys.exit(f"FAIL: the platform's database does not reach both logins: {pg}")
    if (roles.get("readWrite") or {}).get("role") != "kagent" or (roles.get("owner") or {}).get("role") != "kagent":
        sys.exit(f"FAIL: both roles are not the Cluster's application user: {roles}")
    print("ok: the platform's database: both logins kagent-pg-kagent-v2-app/uri, both roles kagent")

    v = admitted(chart, "own values", ["--set", "postgres.enabled=true",
                                       "--set", "kagent.database.postgres.ownerConnectionStringSecretRef.name=own-owner",
                                       "--set", "kagent.config.database.readWrite.role=own_rw"])
    pg = v["database"]["postgres"]
    if pg["ownerConnectionStringSecretRef"].get("name") != "own-owner" or pg["readWriteConnectionStringSecretRef"] != DERIVED:
        sys.exit(f"FAIL: an own owner login does not stand beside the derived read/write one: {pg}")
    if v["config"]["database"]["readWrite"]["role"] != "own_rw" or v["config"]["database"]["owner"]["role"] != "kagent":
        sys.exit(f"FAIL: an own read/write role does not stand beside the derived owner role: {v['config']['database']}")
    print("ok: an own Secret reference and an own role stand per login")

    for key in ("readWriteConnectionStringSecretRef", "ownerConnectionStringSecretRef"):
        v = admitted(chart, f"{key}: null", ["--set", "postgres.enabled=true", "--set", f"kagent.database.postgres.{key}=null"])
        if v["database"]["postgres"].get(key) != DERIVED:
            sys.exit(f"FAIL: {key} set to null is not derived: {v['database']['postgres']}")
    print("ok: a Secret reference set to null is derived")

    urlfile = ["--set", "postgres.enabled=true", "--set", "kagent.database.postgres.urlFile=/etc/cnpg/uri"]
    both = {k: f"kagent.database.postgres.{k}.name=kagent-pg-kagent-v3-app"
            for k in ("readWriteConnectionStringSecretRef", "ownerConnectionStringSecretRef")}
    for what, named in (("no login", []), ("the read/write login only", ["readWriteConnectionStringSecretRef"]),
                        ("the owner login only", ["ownerConnectionStringSecretRef"])):
        r = render(chart, urlfile + [a for k in named for a in ("--set", both[k])])
        missing = [k for k in both if k not in named]
        if r.returncode == 0 or "urlFile is set" not in r.stderr or not any(f"postgres.{k} is not" in r.stderr for k in missing):
            sys.exit(f"FAIL: urlFile with {what}: the render did not fail naming the missing login\n{r.stderr}")
        print(f"ok: refused: urlFile with {what}")
    v = admitted(chart, "urlFile with both logins", urlfile + [a for s in both.values() for a in ("--set", s)])
    for k in both:
        if v["database"]["postgres"][k].get("name") != "kagent-pg-kagent-v3-app":
            sys.exit(f"FAIL: {k} does not stand beside urlFile: {v['database']['postgres']}")
    print("ok: urlFile with both logins named is admitted")

    for what, args in (
        ("an own read/write login", ["--set", "kagent.database.postgres.readWriteConnectionStringSecretRef.name=kagent-db"]),
        ("kagent off", ["--set", "components.kagent.enabled=false", "--set", "components.substrate.enabled=false"]),
    ):
        r = render(chart, args)
        if r.returncode != 0:
            sys.exit(f"FAIL: {what} is refused\n{r.stderr}")
        print(f"ok: admitted: {what}")
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    sys.exit(main(sys.argv[1]))
