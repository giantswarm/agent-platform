#!/usr/bin/env python3
"""Assert that the agent chart line is 4.x, the Agent of kagent 2, and moves
only with what makes it safe.

This chart runs kagent 2, whose Agent only the Generic chart 4.x renders
(spec.template.inline): the 2.x and 3.x lines are refused, so the cases of
moving between them are gone. 4.x carries no muster.requireApproval, like 3.x:
agent-manager's migrate rewrites it to `toolApproval: Ask` from
agent-platform.agentManager.agentChartV3Floor, muster enforces `toolApproval: Ask`
from agent-platform.muster.agentApprovalFloor, and the agent-manager that
composes 4.x and migrates to it is agent-platform.agentManager.agentChartV4Floor.
agent-manager.agentChart.semver feeds agent-manager, its migrate run and the
agent-platform-operator (every organization's chart source), so:

- with agentChartV4Floor unset the default 4.x line is refused (the agent-manager
  for kagent 2 is not released); 2.x and 3.x lines are refused whatever the
  floors;
- with the floors set (a copy of the chart with test floors) the default 4.x
  line renders with agent-manager and muster at their floors, and the range
  reaches agent-manager's release, the connectivity release (the migrate
  run's input) and the default agent's source;
- the 4.x line is refused with agent-manager below agentChartV4Floor, with
  muster on and below its floor, with agent-manager.muster.toolApproval.enabled
  false, with the default agent's range on another major, and a range spanning
  majors is refused; with muster off it renders, the approval floors aside
  (kagent's own requireApproval holds there);
- the placeholder floors (the 4.x line, agent approval, the hop, governance,
  session bindings) are unset or above the last release without the feature;
- a floor that needs the governance wiring (agent approval, the hop, tool
  approval, session bindings) set while the governance floor is unset fails
  the render naming both;
- the bounds that admit a pre-release of the next major: the probes serve
  Helm 4 and the textual read of the upper bounds Helm 3.17 (whose semver
  never matches a pre-release against a range with no pre-release lower
  bound); HELM_LEGACY, the Helm 3.17 binary, runs the bound cases once more
  under it (`make` passes the one in .bin/ when it is there).

Stdlib only: documents are matched by text.
Usage: verify-agent-chart-line.py <meta chart dir>
Environment: HELM selects the binary.
"""
from __future__ import annotations

import os
import re
import shutil
import subprocess
import sys
import tempfile

META = META_ORIG = sys.argv[1]
CONN = sys.argv[2] if len(sys.argv) > 2 else ""
HELM = os.environ.get("HELM") or "helm"
BASE = [
    "--namespace", "agent-platform",
    "--set", "global.domain=example.com",
    "--set", "global.identity.issuerUrl=https://dex.example.com",
    "--set", "global.identity.clientId=agent-platform",
    "--set", "global.identity.existingSecret=agent-platform-idp",
    "--set", "global.gatewayApi.parentRefs[0].name=example-gateway",
    "--set", "model-manager.ollama.endpoint=http://ollama.example.com:11434",
    "--set", "kagent.harness.snapshotLocation=s3://ci-agent-snapshots/agents",
    "--set", "kagent.database.postgres.readWriteConnectionStringSecretRef.name=kagent-db", "--set", "substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-db",
    "--set", "postgres.enabled=true",
    "--set", "components.kagent.enabled=true",
    "--set", "components.agent-manager.enabled=true",
]
V3 = ">=3.0.0 <4.0.0"
V4 = ">=4.0.0 <5.0.0"
AM = ["--set", "components.agent-manager.versionRange=>={floor}-rc.1 <6.0.0-0"]
MUSTER = ["--set", "components.muster.versionRange=>={floor} <6.0.0"]
KAGENT2 = "this chart runs kagent 2, whose Agent only the 4.x line renders"
UNRELEASED = "agent-platform.agentManager.agentChartV4Floor, giantswarm/agent-manager#764) is not released yet"

failures: list[str] = []


def fail(msg: str) -> None:
    failures.append(msg)


def run(*args: str) -> subprocess.CompletedProcess:
    return subprocess.run([HELM, "template", "ap", META, *BASE, *args], capture_output=True, text=True)


def renders(what: str, *args: str) -> str:
    r = run(*args)
    if r.returncode != 0:
        fail(f"{what}: render failed:\n{r.stderr}")
        return ""
    return r.stdout


def refused(what: str, needle: str, *args: str) -> None:
    r = run(*args)
    if r.returncode == 0 or needle not in r.stderr:
        fail(f"{what}: not refused with {needle!r}:\n{r.stderr[-600:]}")


def line(r: str) -> list[str]:
    return ["--set", f"agent-manager.agentChart.semver={r}", "--set", f"components.default-agent.versionRange={r}"]


# The releases that do not carry what the 4.x line needs: a floor at or below
# them would let it through against a muster that ignores toolApproval: Ask or an
# agent-manager that writes 2.x values and has no hop to 4.x.
# agentChartV4Floor: the last release whose agents get `toolset` instead of `tools`.
LAST_WITHOUT = {"muster.agentApprovalFloor": "5.67.0-rc.60", "agentManager.agentChartV3Floor": "4.0.1",
                "agentManager.toolApprovalFloor": "4.0.1", "muster.governanceFloor": "5.67.0-rc.60",
                "muster.sessionBindingsPortFloor": "5.67.0-rc.60", "agentManager.agentChartV4Floor": "5.0.0-rc.93"}
PLACEHOLDERS = list(LAST_WITHOUT)
# Test values for the floors in a copy of the chart, so the paths they gate
# are exercised whatever the chart itself sets. They sit above the default
# component ranges, so the default render is below every one of them;
# agentChartV4Floor sits above the hop's floor, so agent-manager can be between.
TEST_FLOORS = {"muster.agentApprovalFloor": "5.89.0", "agentManager.agentChartV3Floor": "5.89.0",
               "agentManager.toolApprovalFloor": "5.89.0", "muster.governanceFloor": "5.89.0",
               "muster.sessionBindingsPortFloor": "5.89.0", "agentManager.agentChartV4Floor": "5.90.0"}
# agent-manager and muster below the chart's own floors.
BELOW = ["--set", "components.agent-manager.versionRange=>=4.0.0 <4.1.0-0", "--set", "components.muster.versionRange=>=5.66.0 <5.67.0-0"]


def semver_key(v: str) -> tuple:
    """Semver precedence: a pre-release sorts below its release, its
    dot-separated identifiers numerically where they are numbers."""
    core, _, pre = v.partition("-")
    ids = tuple((0, int(i), "") if i.isdigit() else (1, 0, i) for i in pre.split(".")) if pre else ()
    return (tuple(map(int, core.split("."))), 0 if pre else 1, ids)


def floor_value(chart: str, name: str) -> str | None:
    text = open(os.path.join(chart, "templates", "_helpers.tpl"), encoding="utf-8").read()
    m = re.search(r'\{\{- define "agent-platform\.' + re.escape(name) + r'" -\}\}([^{]*)\{\{- end -\}\}', text)
    if not m:
        fail(f"agent-platform.{name}: no one-line define")
        return None
    return m.group(1)


def with_floors(dst: str, floors: dict[str, str] | None = None) -> str:
    chart = os.path.join(dst, "agent-platform")
    shutil.copytree(META_ORIG, chart)
    path = os.path.join(chart, "templates", "_helpers.tpl")
    text = open(path, encoding="utf-8").read()
    for name, v in (TEST_FLOORS if floors is None else floors).items():
        text, n = re.subn(r'(\{\{- define "agent-platform\.' + re.escape(name) + r'" -\}\})[^{]*(\{\{- end -\}\})', r"\g<1>" + v + r"\g<2>", text)
        if n != 1:
            fail(f"agent-platform.{name}: cannot set the test floor")
    open(path, "w", encoding="utf-8").write(text)
    return chart


# The chart's own floors: unset until the releases exist, else above the last
# release without the feature.
for name in PLACEHOLDERS:
    v = floor_value(META, name)
    if v is None or v == "":
        continue
    if not re.fullmatch(r"\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?", v):
        fail(f"agent-platform.{name} {v!r} is neither unset nor one X.Y.Z[-pre]")
    elif semver_key(v) <= semver_key(LAST_WITHOUT[name]):
        fail(f"agent-platform.{name} {v} admits a release without the feature (last without it: {LAST_WITHOUT[name]})")
unreleased = not floor_value(META, "agentManager.agentChartV4Floor")


def floored(what: str, *args: str) -> None:
    """A 4.x line on the chart as it is: refused while agentChartV4Floor is unset,
    else refused with agent-manager and muster below the floors."""
    if unreleased:
        refused(f"{what} while agentChartV4Floor is unset", UNRELEASED, *args)
    else:
        refused(f"{what} below the floors", "admits a release below", *BELOW, *args)


# On the chart as it is.
floored("the default line")
for r in ["~4.2", "4.1.x", ">=4.1.0 <4.6.0", "4.x", "4.0.1"]:
    floored(r, *line(r))
floored("4.x with agent-manager off: the operator still gets the range", "--set", "components.agent-manager.enabled=false")
for r in ["2.6.1", ">=2.6.0 <3.0.0", "2.x", V3, "3.x", "~3.2", "3.0.1"]:
    refused(f"{r} on kagent 2", KAGENT2, *line(r))
refused("a pre-release alone", "admits no release version", *line("4.0.0-rc.6"))
refused(">=4.0.0 spans majors as for migrate", "admits agent chart majors 4, 5, 6, 7, 8, …", "--set", "agent-manager.agentChart.semver=>=4.0.0")
# QB-07: majors past the probes (99) are refused as unsupported, as
# agent-manager's migrate and the operator refuse them, never read short.
for r in [">=100.0.0 <102.0.0", "100.x", ">=99.5.0", "^4.0.0 || 150.0.0"]:
    refused(f"{r} past major 99", "admits an agent chart major of 100 or more", "--set", f"agent-manager.agentChart.semver={r}")
refused("range spanning 3.x and 4.x", "admits agent chart majors 3, 4", "--set", "agent-manager.agentChart.semver=>=3.6.0 <5.0.0")
# D-GO-08: every alternative of a || range and every version a range names
# counts, here as in migrate and the agent-platform-operator.
refused("an alternative on another major", "admits agent chart majors 3, 4", "--set", "agent-manager.agentChart.semver=4.0.1 || 3.6.0")
refused("majors beyond 5", "admits agent chart majors 4, 6", "--set", "agent-manager.agentChart.semver=>=4.0.0 <5.0.0 || 6.x")
refused("latest", "is not a semver range", "--set", "agent-manager.agentChart.semver=latest")
refused("empty", "is not a semver range", "--set-string", "agent-manager.agentChart.semver=")

# With the floors set (a copy of the chart), the gated paths.
with tempfile.TemporaryDirectory() as tmp:
    META = with_floors(tmp)
    am = [a.replace("{floor}", TEST_FLOORS["agentManager.agentChartV4Floor"]) for a in AM]
    hop = [a.replace("{floor}", TEST_FLOORS["agentManager.agentChartV3Floor"]) for a in AM]
    muster = [a.replace("{floor}", TEST_FLOORS["muster.agentApprovalFloor"]) for a in MUSTER]
    out = renders("the default 4.x line with its floors", *am, *muster)
    if out.count(V4) < 3:
        fail(f"the 4.x line reaches {out.count(V4)} places; want agent-manager's release, the connectivity release and the default agent's source")
    for r in ["~4.2", "4.1.x", ">=4.1.0 <4.6.0", ">=4.6.1 <4.6.9", "= 4.6.1", "~4.250", "4.6.1 - 4.6.5", ">=4.0.0-0 <5.0.0-0"]:
        renders(f"{r} with its floors", *line(r), *am, *muster)
        refused(f"{r}, muster below its floor", "admits a release below 5.89.0", *line(r), *am)
    renders("an exact 4.x pin", "--set-string", "agent-manager.agentChart.semver=4.0.1", "--set-string", "components.default-agent.versionRange=4.0.1", *am, *muster)
    refused("4.x line, agent-manager below agentChartV4Floor", f"admits a release below {TEST_FLOORS['agentManager.agentChartV4Floor']}", *hop, *muster)
    refused("4.x line, agent-manager below every floor", f"admits a release below {TEST_FLOORS['agentManager.agentChartV4Floor']}", *muster)
    refused("4.x line, muster below its floor", "admits a release below 5.89.0", *am)
    # Without muster nothing enforces toolApproval: Ask, and an agent keeps kagent's
    # own requireApproval: the approval floors do not apply.
    renders("4.x line, muster off", *am, "--set", "components.muster.enabled=false")
    renders("4.x line, muster off, muster below its floor", *am, "--set", "components.muster.enabled=false",
            "--set", "components.muster.versionRange=>=5.66.0 <5.67.0-0")
    refused("4.x line, tool approval off", "agent-manager.muster.toolApproval.enabled is false",
            *am, *muster, "--set", "agent-manager.muster.toolApproval.enabled=false")
    refused("4.x line, default agent on 3.x", "select different agent chart majors", *am, *muster, "--set", f"components.default-agent.versionRange={V3}")
    refused("3.x line with every floor", KAGENT2, *line(V3), *am, *muster)
    # The preflight range reaches the connectivity release and is not the
    # line: no guard refuses it.
    out = renders("preflight on the 4.x line", *am, *muster, "--set", f"agentManager.migration.preflightSemver={V4}")
    if f"preflightSemver: '{V4}'" not in out:
        fail("agentManager.migration.preflightSemver does not reach the connectivity release")
    # An || range is held to its lowest alternative's floor.
    for what, args in (("muster", ["--set", "components.muster.versionRange=>=5.89.0 <6.0.0 || >=5.0.0", *am]),
                       ("muster, exact alternatives", ["--set", "components.muster.versionRange=5.89.0 || 5.66.2", *am]),
                       ("agent-manager", ["--set", "components.agent-manager.versionRange=>=5.90.0 || >=4.6.0", *muster])):
        refused(f"|| range of {what} below its floor", "admits a release below", *args)
# A floor that names a release candidate refuses the ones before it.
with tempfile.TemporaryDirectory() as tmp:
    META = with_floors(tmp, TEST_FLOORS | {"agentManager.agentChartV4Floor": "5.90.0-rc.10"})
    muster = [a.replace("{floor}", TEST_FLOORS["muster.agentApprovalFloor"]) for a in MUSTER]
    for r in ("5.90.0-rc.9", ">=5.90.0-rc.9 <6.0.0-0", ">=5.90.0-0 <6.0.0-0"):
        refused(f"agent-manager {r} below an rc floor", "admits a release below 5.90.0-rc.10", "--set", f"components.agent-manager.versionRange={r}", *muster)
    for r in ("5.90.0-rc.10", ">=5.90.0-rc.11 <6.0.0-0", ">=5.90.0-rc.100 <6.0.0-0", ">=5.90.0 <6.0.0"):
        renders(f"agent-manager {r} at an rc floor", "--set", f"components.agent-manager.versionRange={r}", *muster)
    # A branch build has no order among the release candidates.
    build = "5.90.0-r0a1b2c3dt20261218000000h0a1b2c3"
    renders("an agent-manager branch build at an rc floor", "--set", f"components.agent-manager.versionRange={build}", *muster)
    renders("agent-manager on a dev channel at an rc floor", "--set", "components.agent-manager.versionRange=>=5.90.0-0 <6.0.0-0",
            "--set", "components.agent-manager.semverFilter=^.*-r0a1b2c3dt[0-9]{14}h[0-9a-f]{7}$", *muster)
with tempfile.TemporaryDirectory() as tmp:
    META = with_floors(tmp, TEST_FLOORS | {"agentManager.agentChartV4Floor": ""})
    refused("agentChartV4Floor unset, every other floor set", UNRELEASED)
META = META_ORIG

# The migrate run reads organization namespaces on the 3.x and 4.x paths:
# list on namespaces always, cluster-wide reads of releases, sources and Agents
# with organizations on, no write anywhere outside its own namespaces.
if CONN:
    conn_base = [HELM, "template", "t", CONN, "-n", "agent-platform", "-f", f"{CONN}/ci/test-substrate-values.yaml",
                 "-f", f"{CONN}/ci/test-llm-routing-values.yaml", "-f", os.path.join(os.path.dirname(__file__), "fixtures", "organizations-operator-values.yaml"),
                 "--set", "kagent.fluxServiceAccountName=kagent-flux", "--set", "global.domain=ci.example.com",
                 "--set", "components.agent-manager.enabled=true", "--set", "global.identity.issuerUrl=https://dex.ci.example.com",
                 "--set", "global.identity.clientId=platform", "--set", "global.identity.existingSecret=platform-oauth",
                 "--api-versions", "admissionregistration.k8s.io/v1/MutatingAdmissionPolicy"]

    def migrate_cluster_rules(*args: str) -> str:
        r = subprocess.run([*conn_base, *args], capture_output=True, text=True)
        if r.returncode != 0:
            fail(f"connectivity render {args} failed:\n{r.stderr[-600:]}")
            return ""
        found = [d for d in r.stdout.split("\n---\n") if "\nkind: ClusterRole\n" in "\n" + d and "-agent-manager-migrate-crds\n" in d]
        return found[0] if found else ""

    v3 = ("--set", f"agent-manager.agentChart.semver={V4}")
    ns_rule = 'resources: ["namespaces"]\n    verbs: ["list"]'
    two = migrate_cluster_rules()
    two_orgs = migrate_cluster_rules("--set", "agentPlatformOrganizations.enabled=true")
    three = migrate_cluster_rules(*v3)
    three_orgs = migrate_cluster_rules(*v3, "--set", "agentPlatformOrganizations.enabled=true")
    cutover = ("--set", "agentManager.migration.cutover=true")
    three_cut = migrate_cluster_rules(*v3, *cutover, "--set", "agentPlatformOrganizations.enabled=true")
    for what, text in (("2.x line", two), ("2.x line with organizations", two_orgs)):
        if ns_rule in text or "helm.toolkit.fluxcd.io" in text:
            fail(f"{what}: the migrate run reads no organization namespace, so its identity gets no namespace list and no cluster-wide release read")
    pre = ("--set", f"agentManager.migration.preflightSemver={V4}")
    pre_orgs = migrate_cluster_rules(*pre, "--set", "agentPlatformOrganizations.enabled=true")
    if ns_rule not in pre_orgs or 'resources: ["helmreleases"]\n    verbs: ["get", "list"]' not in pre_orgs:
        fail("a 3.x preflight range on the 2.x line grants the reads its dry run needs")
    r = subprocess.run([*conn_base, *v3], capture_output=True, text=True)
    roles = [d for d in r.stdout.split("\n---\n") if "\nkind: Role\n" in "\n" + d and "-agent-manager-migrate\n" in d]
    if not roles or any('resources: ["modelconfigs"]\n    verbs: ["list"]' not in d for d in roles):
        fail("the migrate run's Role in each platform namespace lists ModelConfigs")
    r = subprocess.run([*conn_base, *pre], capture_output=True, text=True)
    cron = [d for d in r.stdout.split("\n---\n") if "\nkind: CronJob\n" in "\n" + d and "-agent-manager-preflight\n" in d]
    if len(cron) != 1:
        fail("a preflight range renders one CronJob <name>-agent-manager-preflight")
    else:
        body = cron[0]
        if "suspend: true" not in body or "- --dry-run" not in body or f"value: '{V4}'" not in body or "AGENT_CHART_SEMVER_FILTER" in body:
            fail(f"the preflight CronJob is suspended, runs migrate --dry-run against the preflight range, without the line's filter:\n{body}")
    r = subprocess.run([*conn_base], capture_output=True, text=True)
    if "-agent-manager-preflight" in r.stdout:
        fail("without a preflight range no preflight CronJob renders")
    # A CronJob's name is at most 52 characters (the controller appends 11 to
    # name its Jobs): the platform's release agent-platform-connectivity with
    # the preflight on renders both the migrate and the preflight CronJob, the
    # migrate one under its earlier name (UPGRADE.md's re-run names it).
    release = "agent-platform-connectivity"
    r = subprocess.run([HELM, "template", release, CONN, *conn_base[4:], *pre], capture_output=True, text=True)
    names = re.findall(r"^kind: CronJob\nmetadata:\n  name: (\S+)$", r.stdout, re.M)
    if r.returncode != 0 or len(names) != 2:
        fail(f"release {release} with a preflight range renders two CronJobs, got {names}:\n{r.stderr[-600:]}")
    for name in names:
        if len(name) > 52:
            fail(f"release {release}: CronJob {name} is {len(name)} characters, more than the 52 a CronJob may have")
    if "agent-platform-connectivity-agent-manager-migrate" not in names or "agent-platform-connectivity-agent-manager-preflight" not in names:
        fail(f"release {release}: the CronJobs are agent-platform-connectivity-agent-manager-migrate and -agent-manager-preflight (UPGRADE.md), got {names}")
    for name in names:
        if f"--from=cronjob/{name}" not in open(os.path.join(os.path.dirname(__file__), "..", "UPGRADE.md")).read():
            fail(f"UPGRADE.md does not name the CronJob {name} in its kubectl create job --from=cronjob/ command")
    if ns_rule not in three or "helm.toolkit.fluxcd.io" in three:
        fail("3.x line without organizations: the run lists namespaces (and finds none) and reads no release cluster-wide")
    for want in ('resources: ["helmreleases"]\n    verbs: ["get", "list"]', 'resources: ["ocirepositories"]\n    verbs: ["get", "list"]', 'resources: ["agents", "egresspolicies", "modelconfigs"]\n    verbs: ["list"]', ns_rule):
        if want not in three_orgs:
            fail(f"4.x line with organizations: the migrate run's ClusterRole lacks {want!r}")
    # D-GO-03, D-GO-27: on the 3.x line itself (not a preflight) and only
    # while agentManager.migration.cutover is set, the run rewrites the
    # organization releases agent-manager owns and writes its report there:
    # update on HelmReleases, the report ConfigMap; nothing else, and the
    # scope policy holds those writes to organization namespaces and the
    # kagent namespace, spec.values only, the report's name only.
    def org_rules(text: str) -> str:
        return text.split("cluster-wide list on their kagent.dev", 1)[-1].split('resources: ["namespaces"]', 1)[-1]
    writes = ('resources: ["helmreleases"]\n    verbs: ["update"]', 'resources: ["configmaps"]\n    verbs: ["create"]',
              'resources: ["configmaps"]\n    resourceNames: ["agent-manager-migrate-report"]\n    verbs: ["get", "update"]')
    for want in writes:
        if want not in three_cut:
            fail(f"3.x line with organizations during the cut-over: the migrate run's ClusterRole lacks {want!r}")
    rules = org_rules(three_cut)
    for w in writes:
        rules = rules.replace(w, "")
    for verb in ("create", "update", "patch", "delete", "watch"):
        if f'"{verb}"' in rules:
            fail(f"the migrate run's organization rights carry {verb} beyond the release update and its report")
    pre_cut = migrate_cluster_rules(*pre, *cutover, "--set", "agentPlatformOrganizations.enabled=true")
    for what, text in (("a 3.x preflight on the 2.x line", pre_orgs), ("a 3.x preflight with cutover set", pre_cut),
                       ("3.x line without organizations", three), ("3.x line with organizations, cutover unset", three_orgs)):
        for verb in ("create", "update", "patch", "delete", "watch"):
            if f'"{verb}"' in org_rules(text):
                fail(f"{what}: the migrate run's cluster-wide rights carry {verb}; only the 3.x line with organizations writes")
    if '"get", "list"]\n' in rules.split('resources: ["agents", "egresspolicies", "modelconfigs"]', 1)[-1][:40]:
        fail("the run lists Agents in organization namespaces, it gets none")
    # In an organization namespace the run reads the skills credential only to
    # move a release off an earlier name of it, and a refused read keeps that
    # name with a warning: the identity reads no Secret cluster-wide.
    for what, text in (("2.x line with organizations", two_orgs), ("a 3.x preflight on the 2.x line", pre_orgs),
                       ("3.x line with organizations, cutover unset", three_orgs), ("3.x line with organizations during the cut-over", three_cut)):
        if re.search(r"\bsecrets\b", "\n".join(l for l in text.splitlines() if not l.lstrip().startswith("#"))):
            fail(f"{what}: the migrate run's ClusterRole reads Secrets cluster-wide")

    def scope_policy(*args: str) -> str:
        r = subprocess.run([*conn_base, *args], capture_output=True, text=True)
        found = [d for d in r.stdout.split("\n---\n") if "\nkind: ValidatingAdmissionPolicy\n" in "\n" + d and "name: agent-platform-organization-migrate-scope\n" in d]
        return found[0] if found else ""
    policy = scope_policy(*v3, *cutover, "--set", "agentPlatformOrganizations.enabled=true")
    if not policy:
        fail("3.x line with organizations: no agent-platform-organization-migrate-scope policy holds the run's writes")
    else:
        for want in ("system:serviceaccount:", "-agent-manager-migrate'", "request.name == 'agent-manager-migrate-report'",
                     "k == 'values'", "variables.organizationNamespace", 'resources: ["helmreleases"]', 'resources: ["configmaps"]',
                     "variables.sameMetadata", "ownerReferences", "finalizers"):
            if want not in policy:
                fail(f"the migrate scope policy lacks {want!r}:\n{policy}")
    for what, args in (("2.x line", (*cutover, "--set", "agentPlatformOrganizations.enabled=true")), ("preflight", (*pre, *cutover, "--set", "agentPlatformOrganizations.enabled=true")),
                       ("3.x without organizations", (*v3, *cutover)), ("3.x, cutover unset", (*v3, "--set", "agentPlatformOrganizations.enabled=true"))):
        if scope_policy(*args):
            fail(f"{what}: the migrate scope policy renders without the writes it holds")

    # D-GO-38: only a boolean true grants the writes. A string, also "false",
    # fails the render naming the key; a boolean false and an unset value
    # grant none.
    for text in ("false", "true", "no", ""):
        r = subprocess.run([*conn_base, *v3, "--set-string", f"agentManager.migration.cutover={text}", "--set", "agentPlatformOrganizations.enabled=true"],
                           capture_output=True, text=True)
        if r.returncode == 0 or "agentManager.migration.cutover must be the boolean" not in r.stderr:
            fail(f"agentManager.migration.cutover as the string {text!r} is not refused:\n{r.stderr[-400:]}")
    if scope_policy(*v3, "--set", "agentManager.migration.cutover=false", "--set", "agentPlatformOrganizations.enabled=true"):
        fail("a boolean false cutover renders the migrate scope policy")
    if not scope_policy(*v3, "--set-json", "agentManager.migration.cutover=true", "--set", "agentPlatformOrganizations.enabled=true"):
        fail("a boolean true cutover (set as JSON) renders no migrate scope policy")

    # Once the cut-over is done (cutover unset on the 3.x line) the run may not
    # write its report in an organization namespace, so it skips them; while
    # the cut-over runs it migrates them, and the 2.x line reads none anyway.
    def migrate_cronjob(*args: str) -> str:
        r = subprocess.run([*conn_base, *args], capture_output=True, text=True)
        if r.returncode != 0:
            fail(f"connectivity render {args} failed:\n{r.stderr[-600:]}")
            return ""
        found = [d for d in r.stdout.split("\n---\n") if "\nkind: CronJob\n" in "\n" + d and "-agent-manager-migrate\n" in d]
        return found[0] if found else ""
    skip = re.compile(r"name: AGENT_MANAGER_MIGRATE_ORGANIZATION_NAMESPACES\n\s+value: none\n")
    orgs = ("--set", "agentPlatformOrganizations.enabled=true")
    if not skip.search(migrate_cronjob(*v3, *orgs)):
        fail("the 3.x line with cutover unset does not keep the migrate run out of the organization namespaces")
    for what, args in (("3.x line with cutover set", (*v3, *cutover, *orgs)), ("2.x line", orgs)):
        text = migrate_cronjob(*args)
        if not text or "AGENT_MANAGER_MIGRATE_ORGANIZATION_NAMESPACES" in text:
            fail(f"{what}: the migrate run's organization namespaces are restricted")

    # The connectivity chart's own probe (v3Values): an exact pin and an
    # alternative only the named-version probes see (D-GO-08, D-GO-31).
    for r in ("3.0.1", "=3.0.1", "2.6.0 || 3.0.1", "3.0.1 || 3.2.0", "4.0.1", "=4.0.1", "2.6.0 || 4.0.1", V4, "~4.250"):
        if ns_rule not in migrate_cluster_rules("--set", f"agent-manager.agentChart.semver={r}"):
            fail(f"the connectivity chart does not read {r} as a line without muster.requireApproval")
    for r in ("2.6.1", ">=2.6.1 <2.6.9", "~2.250"):
        if ns_rule in migrate_cluster_rules("--set", f"agent-manager.agentChart.semver={r}"):
            fail(f"the connectivity chart reads {r} as a line without muster.requireApproval")

# A floor that needs the governance wiring, set while the governance floor is
# unset (a release that sets its floors in two steps): the render fails naming
# both, not an agent-manager that binds what muster refuses.
for dependent in ("muster.agentApprovalFloor", "agentManager.agentChartV3Floor", "agentManager.toolApprovalFloor", "muster.sessionBindingsPortFloor"):
    with tempfile.TemporaryDirectory() as tmp:
        META = with_floors(tmp, {n: "" for n in PLACEHOLDERS} | {dependent: TEST_FLOORS[dependent]})
        refused(f"{dependent} set, governance floor unset", f"agent-platform.{dependent} is set while agent-platform.muster.governanceFloor is unset")
META = META_ORIG
with tempfile.TemporaryDirectory() as tmp:
    META = with_floors(tmp, {n: v for n, v in TEST_FLOORS.items() if n != "muster.governanceFloor"} | {"muster.governanceFloor": ""})
    refused("every floor but the governance floor set", "agent-platform.muster.governanceFloor is unset")
META = META_ORIG


# A bound that admits a pre-release of the next major, and range
# shapes that are no semver range. Run under the Helm of the run, and once more
# under Helm 3.17 (HELM_LEGACY), whose semver library never matches a
# pre-release against a range with no pre-release lower bound, so only the
# textual read of the upper bounds (nextMajorPreRelease) can see them there.
def bound_cases() -> None:
    refused("<=5.0.0-rc.1 bound", "admits 5.0.0-0, a pre-release of the next agent chart major", "--set", "agent-manager.agentChart.semver=>=4.0.0 <=5.0.0-rc.1")
    refused("<5.0.0-rc.1 bound", "a pre-release of the next agent chart major", "--set", "agent-manager.agentChart.semver=>=4.0.0 <5.0.0-rc.1")
    refused("<5.0.0-0.1 bound (not the -0 exception)", "a pre-release of the next agent chart major", "--set", "agent-manager.agentChart.semver=>=4.0.0 <5.0.0-0.1")
    floored("<5.0.0-0 bound (the exception)", "--set", "agent-manager.agentChart.semver=>=4.0.0 <5.0.0-0")


bound_cases()
if os.environ.get("HELM_LEGACY"):
    HELM = os.environ["HELM_LEGACY"]
    bound_cases()
    HELM = os.environ.get("HELM") or "helm"
elif not failures:
    print("note: HELM_LEGACY (Helm 3.17) is not set: the textual read of pre-release upper bounds ran only where the probes find them", file=sys.stderr)

if failures:
    for f in failures:
        print(f"FAIL: {f}", file=sys.stderr)
    sys.exit(1)
print("agent chart line verified.")
