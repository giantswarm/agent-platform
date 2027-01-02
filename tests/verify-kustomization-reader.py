#!/usr/bin/env python3
"""Assert agent-manager's Kustomization reader in the Flux namespace
(giantswarm/giantswarm#39600).

In commit mode agent-manager takes the target of a write in an organization
namespace from the organization's own Kustomization (agents-<name> or
public-agents-<name> in agentPlatformOrganizations.fluxNamespace) only for a
release in its inventory. An organization's members may not read that
Kustomization, so agent-manager reads it with its own ServiceAccount
(giantswarm/agent-manager#544). The meta chart derives that ServiceAccount
onto the connectivity release (agentPlatformOrganizations.kustomizationReader,
agent-platform.agentManager.kustomizationReader), and the connectivity chart
binds it in the Flux namespace to a Role with get and list on Kustomizations
and get on GitRepositories alone
(make verify-organization-admission proves no organization policy holds the
pair for the release's writer).

Render checks, on the meta chart with the CI shape (agent-manager on), then on
the connectivity chart with the values the meta render hands its release:
- the organizations on and fluxNamespace set: the connectivity release
  carries agent-manager's ServiceAccount, and the connectivity chart renders
  the Role agent-manager-kustomization-reader in the Flux namespace with
  exactly two rules (get and list on kustomize.toolkit.fluxcd.io
  kustomizations, get on source.toolkit.fluxcd.io gitrepositories) and a
  RoleBinding there of that Role to that ServiceAccount alone;
- the ServiceAccount is agent-manager's: its own name
  (agent-manager.serviceAccount.name) in its own namespace
  (components.agent-manager.targetNamespace);
- with the organizations off, agent-manager off, no fluxNamespace, or a
  remote target (gitops.target.kubeConfig: the organizations are not proven
  on one, as for the release reader), the connectivity release carries
  nothing and its chart renders neither object;
- agent-manager.serviceAccount.create false without a name fails the render
  naming the key, with neither of agent-manager's other grants on (tool
  approval off, an own muster.rbac.approvalBinder.subjects); the same values
  without fluxNamespace render;
- an own agentPlatformOrganizations.kustomizationReader fails the meta
  chart's render naming the key, and the connectivity chart with it set in
  part fails naming it.

agent-manager's tenants.fluxNamespace (giantswarm/agent-manager#543,
agent-platform.agentManager.organizations): with the reader on and the floor
of components.agent-manager.versionRange at 4.2.0-rc.20, the agent-manager
release carries the Flux namespace; nothing with the organizations off, no
fluxNamespace or a remote target at that floor, and nothing at 4.2.0-rc.19,
at a branch build's floor that sorts above rc.20, or at 4.2.0 widened by
gitops.prereleases to 4.2.0-0 (an rc.20 floor keeps it there), each of which renders
(the compare includes the prerelease: the earlier candidates' schemas refuse
the key); an own agent-manager.tenants.fluxNamespace fails the render, saying
that the chart derives it.

The migrate run's reader (giantswarm/agent-manager#546): agent-manager
migrate counts a release's or chart source's Flux labels only where the
Kustomization they name lists it in its inventory, and names its repository
from the GitRepository. Over every binding of its ServiceAccount, the run may
get Kustomizations and GitRepositories in exactly these namespaces, by the
Role <run>-flux-reader with exactly those two rules and its RoleBinding to
the run's ServiceAccount alone, one pair per namespace, and nowhere else:
- the GitOps namespaces (agentManager.migration.gitopsNamespaces);
- agentPlatformOrganizations.fluxNamespace while the run reads the
  organization namespaces: the 3.x preflight, the 3.x cut-over, the run by
  hand of a connector move that names organization namespaces (3.x and 4.x
  only, giantswarm/giantswarm#39880), the 4.x cut-over the meta chart hands
  on; not on the 2.x line without a preflight, not on the 3.x or 4.x line
  after the cut-over (a connector move that names none included), not with a
  remote target;
- one pair where fluxNamespace is one of the GitOps namespaces;
- a Flux namespace named null (YAML's null, unquoted) keeps the pair in it;
- none with neither value, with the migration off or with agent-manager off.

model-manager's organizations.fluxNamespace (giantswarm/model-manager#602):
the Flux namespace with the organizations on, fluxNamespace set, no remote
target and a floor of components.model-manager.versionRange of 2.2.0-rc.29
(agent-platform.modelManager.fluxNamespaceFloor), with gitops.prereleases
too; nothing with the organizations off, no fluxNamespace or a remote
target, and nothing at 2.2.0-rc.28, at a branch build's floor or at 2.2.0
widened by gitops.prereleases, each of which renders; an own equal value
renders, an own one that differs fails the render naming the key.

Needs PyYAML. HELM selects the binary.

Usage: verify-kustomization-reader.py META_CHART CONNECTIVITY_CHART

An agent-manager below agent-platform.agentManager.agentChartV4Floor cannot
render on the agent chart 4.x line: the meta chart renders here run on a copy
whose line floors admit the older agent-manager ranges these checks pin
(chart_line_floors.line_floor_copy), so their feature floors are what the
render reads.
"""

import os
import subprocess
import sys
import tempfile

import yaml

from chart_line_floors import line_floor_copy

HELM = os.environ.get("HELM", "helm")
RELEASE_NS = "agent-platform"
FLUX_NS = "flux-giantswarm"
MAP_API = ["--api-versions", "admissionregistration.k8s.io/v1/MutatingAdmissionPolicy"]
ORGS = ["--set", "agentPlatformOrganizations.enabled=true"]
COMMIT = ["--set", f"agentPlatformOrganizations.fluxNamespace={FLUX_NS}",
          "--set", "agentPlatformOrganizations.fluxSource.name=giantswarm-config"]
NAME = "agent-manager-kustomization-reader"
RULES = [{"apiGroups": ["kustomize.toolkit.fluxcd.io"], "resources": ["kustomizations"], "verbs": ["get", "list"]},
         {"apiGroups": ["source.toolkit.fluxcd.io"], "resources": ["gitrepositories"], "verbs": ["get"]}]
ROLE_REF = {"apiGroup": "rbac.authorization.k8s.io", "kind": "Role", "name": NAME}
AGENT_MANAGER = {"namespace": RELEASE_NS, "name": "agent-manager"}
CREATE_FALSE = "agent-manager.serviceAccount.create is false without agent-manager.serviceAccount.name"
# Neither of agent-manager's other grants names its ServiceAccount: muster off
# (no tool approval, so no release reader, and no approval binder).
# A remote target (gitops.target.kubeConfig): the organizations are not proven
# on one, so the reader stays off, as the release reader does.
REMOTE_TARGET = ["--set", "gitops.target.kubeConfig.secretRef.name=wc-kubeconfig", "--set", "gitops.target.name=wc",
                 "--set", "components.flux.enabled=false"]
NO_OTHER_GRANT = ["--set", "components.muster.enabled=false"]
# The migrate run's reader.
MIGRATE_RULES = [{"apiGroups": ["kustomize.toolkit.fluxcd.io"], "resources": ["kustomizations"], "verbs": ["get"]},
                 {"apiGroups": ["source.toolkit.fluxcd.io"], "resources": ["gitrepositories"], "verbs": ["get"]}]
FLUX_KINDS = (("kustomize.toolkit.fluxcd.io", "kustomizations"), ("source.toolkit.fluxcd.io", "gitrepositories"))
V3 = ">=3.0.0 <4.0.0"
PREFLIGHT = ["--set", f"agentManager.migration.preflightSemver={V3}"]
# The 3.x line, set on the connectivity render: the meta chart's own 3.x line
# needs the floors verify-agent-chart-line covers.
LINE_V3 = ["--set", f"agent-manager.agentChart.semver={V3}"]
# The 2.x line, set on the connectivity render: the meta chart hands it the
# 4.x line, which reads the organization namespaces like 3.x.
LINE_V2 = ["--set", "agent-manager.agentChart.semver=>=2.6.0 <3.0.0"]
CUTOVER = ["--set", "agentManager.migration.cutover=true"]
# The run by hand of a connector move (giantswarm/giantswarm#39880), with a migrate
# image that has --moved-connectors, with and without organization namespaces.
MOVE = ["--set", "agentManager.migration.connectorMove.movedConnectors[0]=slack",
        "--set-string", "agentManager.migration.image.tag=4.4.0"]
MOVE_ORGS = ["--set", "agentManager.migration.connectorMove.organizationNamespaces[0]=agents-acme"]
# agent-manager at the first release that takes tenants.fluxNamespace
# (agent-platform.agentManager.fluxNamespaceFloor), and at the candidate before it.
AM_FLOOR = ["--set", "components.agent-manager.versionRange=>=4.2.0-rc.20 <5.0.0-0"]
AM_BELOW = ["--set", "components.agent-manager.versionRange=>=4.2.0-rc.19 <5.0.0-0"]
# A branch build's floor: its prerelease sorts by the hash ("rd…" above "rc"), and says
# nothing about the values its chart takes.
AM_BRANCH = ["--set", "components.agent-manager.versionRange=>=4.2.0-rd0123456t20261203120000h0123456 <5.0.0-0"]
# gitops.prereleases widens a range for Flux as components.yaml does: >=4.2.0 becomes
# >=4.2.0-0, which admits 4.2.0-rc.19; a floor that names rc.20 stays rc.20.
PRERELEASES = ["--set", "gitops.prereleases=true"]
AM_WIDENED = ["--set", "components.agent-manager.versionRange=>=4.2.0 <5.0.0", *PRERELEASES]
# model-manager at the first release that takes organizations.fluxNamespace
# (agent-platform.modelManager.fluxNamespaceFloor), and at the candidate before it.
MM_FLOOR = ["--set", "components.model-manager.versionRange=>=2.2.0-rc.29 <3.0.0-0"]
MM_BELOW = ["--set", "components.model-manager.versionRange=>=2.2.0-rc.28 <3.0.0-0"]
MM_BRANCH = ["--set", "components.model-manager.versionRange=>=2.2.0-rd0123456t20261203120000h0123456 <3.0.0-0"]
MM_WIDENED = ["--set", "components.model-manager.versionRange=>=2.2.0 <3.0.0", *PRERELEASES]
ORG_FLUX_NS = "flux-organizations"
ORG_COMMIT = ["--set", f"agentPlatformOrganizations.fluxNamespace={ORG_FLUX_NS}",
              "--set", "agentPlatformOrganizations.fluxSource.name=giantswarm-config"]

failures = []


def check(ok, what):
    print(("ok:  " if ok else "FAIL:"), what)
    if not ok:
        failures.append(what)


def run(cmd):
    return subprocess.run(cmd, capture_output=True, text=True)


def meta(chart, *extra):
    return run([HELM, "template", "t", chart, "-n", RELEASE_NS, "-f", f"{chart}/ci/ci-values.yaml",
                "--set", "kagent.fluxServiceAccountName=kagent-flux", "--set", "llmRouting.enabled=true",
                "--set", "global.domain=ci.example.com", *MAP_API, *extra])


def release_values(r, release, what, prefix=""):
    """The values the meta render hands a release (a remote target prefixes the child names)."""
    if r.returncode != 0:
        sys.exit(f"FAIL: {what}: the meta render failed:\n{r.stderr}")
    for d in yaml.safe_load_all(r.stdout):
        if isinstance(d, dict) and d.get("kind") == "HelmRelease" and d["metadata"]["name"] == f"{prefix}{release}":
            return d["spec"].get("values") or {}
    sys.exit(f"FAIL: {what}: the meta render has no {prefix}{release} HelmRelease")


def connectivity_values(r, what, prefix=""):
    return release_values(r, "agent-platform-connectivity", what, prefix)


def am_flux_namespace(r, what, prefix=""):
    """agent-manager's tenants.fluxNamespace as the meta render hands its release; None while not derived."""
    return (release_values(r, "agent-manager", what, prefix).get("tenants") or {}).get("fluxNamespace")


def mm_flux_namespace(r, what, prefix=""):
    """model-manager's organizations.fluxNamespace as the meta render hands its release; None while not derived."""
    return (release_values(r, "model-manager", what, prefix).get("organizations") or {}).get("fluxNamespace")


def model_manager(chart):
    r = meta(chart, *ORGS, *COMMIT, *MM_FLOOR)
    check(mm_flux_namespace(r, "model-manager on") == FLUX_NS,
          f"model-manager at 2.2.0-rc.29: its release carries organizations.fluxNamespace {FLUX_NS} ({mm_flux_namespace(r, 'model-manager on')})")
    got = mm_flux_namespace(meta(chart, *ORGS, *COMMIT, *MM_FLOOR, *PRERELEASES), "model-manager at 2.2.0-rc.29, prereleases")
    check(got == FLUX_NS,
          f"model-manager at 2.2.0-rc.29 with gitops.prereleases: its release carries organizations.fluxNamespace {FLUX_NS} ({got})")
    for what, floor in (("2.2.0-rc.28", MM_BELOW), ("a branch build of 2.2.0 that sorts above rc.29", MM_BRANCH),
                        ("2.2.0 widened by gitops.prereleases to 2.2.0-0, which admits rc.28", MM_WIDENED)):
        below = mm_flux_namespace(meta(chart, *ORGS, *COMMIT, *floor), f"model-manager at {what}")
        check(below is None,
              f"model-manager at {what}: the render passes and its release carries no organizations.fluxNamespace ({below})")
    for what, extra, prefix in (("the organizations off", COMMIT, ""), ("no fluxNamespace", ORGS, ""),
                                ("a remote target", [*ORGS, *COMMIT, *REMOTE_TARGET], "wc-")):
        got = mm_flux_namespace(meta(chart, *MM_FLOOR, *extra), f"model-manager, {what}", prefix)
        check(got is None, f"model-manager at 2.2.0-rc.29, {what}: its release carries no organizations.fluxNamespace ({got})")
    r = meta(chart, *ORGS, *COMMIT, *MM_FLOOR, "--set", f"model-manager.organizations.fluxNamespace={FLUX_NS}")
    check(r.returncode == 0 and mm_flux_namespace(r, "an own equal value") == FLUX_NS,
          f"an own model-manager.organizations.fluxNamespace equal to the derived one renders ({r.stderr.strip()[-160:]})")
    r = meta(chart, *ORGS, *COMMIT, *MM_BELOW, "--set", f"model-manager.organizations.fluxNamespace={FLUX_NS}")
    check(r.returncode != 0 and "model-manager.organizations.fluxNamespace (flux-giantswarm) differs" in r.stderr,
          f"an own model-manager.organizations.fluxNamespace below the floor fails the render, naming the key ({r.stderr.strip()[-200:]})")


def derived(values):
    return (values.get("agentPlatformOrganizations") or {}).get("kustomizationReader")


def connectivity(conn, values, *extra):
    """The connectivity chart, rendered with the values the meta render hands its release."""
    with tempfile.NamedTemporaryFile("w", suffix=".yaml", delete=False) as f:
        yaml.safe_dump(values, f)
    try:
        return run([HELM, "template", "agent-platform-connectivity", conn, "-n", RELEASE_NS,
                    "-f", f"{conn}/ci/ci-values.yaml", "-f", f.name,
                    "--set", "global.identity.clientId=ci", "--set", "global.identity.existingSecret=ci",
                    "--set", "gatewayApi.gateway.create=true", "--set", "gatewayApi.gateway.tls.secretName=ci",
                    "--api-versions", "kyverno.io/v2/PolicyException", *MAP_API, *extra])
    finally:
        os.unlink(f.name)


def reader_objects(conn, values, what):
    """The Role and RoleBinding named after the reader that the connectivity chart renders, by kind."""
    r = connectivity(conn, values)
    if r.returncode != 0:
        sys.exit(f"FAIL: {what}: the connectivity render with the derived values failed:\n{r.stderr}")
    out = {}
    for d in yaml.safe_load_all(r.stdout):
        if isinstance(d, dict) and d.get("kind") in ("Role", "RoleBinding") and d["metadata"]["name"] == NAME:
            out.setdefault(d["kind"], []).append(d)
    return out


def check_pair(objs, subject, what):
    roles, bindings = objs.get("Role", []), objs.get("RoleBinding", [])
    check(len(roles) == 1 and roles[0]["metadata"].get("namespace") == FLUX_NS and roles[0]["rules"] == RULES,
          f"{what}: the Role {NAME} in {FLUX_NS} has one rule, get on kustomize.toolkit.fluxcd.io kustomizations "
          f"({[(x['metadata'].get('namespace'), x.get('rules')) for x in roles]})")
    want = [{"kind": "ServiceAccount", **subject}]
    check(len(bindings) == 1 and bindings[0]["metadata"].get("namespace") == FLUX_NS
          and bindings[0]["roleRef"] == ROLE_REF and bindings[0]["subjects"] == want,
          f"{what}: the RoleBinding {NAME} in {FLUX_NS} binds that Role to {subject['namespace']}/{subject['name']} alone "
          f"({[(x['metadata'].get('namespace'), x.get('roleRef'), x.get('subjects')) for x in bindings]})")


def gitops(*namespaces):
    return [a for i, ns in enumerate(namespaces) for a in ("--set", f"agentManager.migration.gitopsNamespaces[{i}]={ns}")]


def connectivity_docs(conn, values, what, *extra):
    r = connectivity(conn, values, *extra)
    if r.returncode != 0:
        sys.exit(f"FAIL: {what}: the connectivity render with the derived values failed:\n{r.stderr}")
    return [d for d in yaml.safe_load_all(r.stdout) if isinstance(d, dict)]


def migrate_identity(docs):
    """The migrate run's ServiceAccount (namespace, name), from its CronJob; None while the migration is off."""
    for d in docs:
        if d.get("kind") == "CronJob" and d["metadata"]["name"].endswith("agent-manager-migrate"):
            return d["metadata"]["namespace"], d["spec"]["jobTemplate"]["spec"]["template"]["spec"]["serviceAccountName"]
    return None


def flux_reads(docs, sa):
    """Where sa may act on each Flux kind through any binding of the render:
    {resource: {binding namespace, or * cluster-wide: verbs}}."""
    roles = {(d["metadata"].get("namespace"), d["kind"], d["metadata"]["name"]): d
             for d in docs if d.get("kind") in ("Role", "ClusterRole")}
    subject = {"kind": "ServiceAccount", "namespace": sa[0], "name": sa[1]}
    out = {}
    for b in docs:
        if b.get("kind") not in ("RoleBinding", "ClusterRoleBinding"):
            continue
        if not any({k: s.get(k) for k in subject} == subject for s in b.get("subjects") or []):
            continue
        ref, ns = b["roleRef"], b["metadata"].get("namespace")
        role = roles.get((ns if ref["kind"] == "Role" else None, ref["kind"], ref["name"])) or {}
        for rule in role.get("rules") or []:
            for group, resource in FLUX_KINDS:
                if {group, "*"} & set(rule.get("apiGroups") or []) and {resource, "*"} & set(rule.get("resources") or []):
                    out.setdefault(resource, {}).setdefault(ns if b["kind"] == "RoleBinding" else "*", set()).update(rule.get("verbs") or [])
    return out


def check_migrate_reader(docs, namespaces, what):
    """The migrate run may get Kustomizations and GitRepositories in exactly namespaces, through one
    <run>-flux-reader pair each: the Role with exactly MIGRATE_RULES, the RoleBinding to the run alone."""
    readers = [d for d in docs if d.get("kind") in ("Role", "RoleBinding") and d["metadata"]["name"].endswith("-flux-reader")]
    sa = migrate_identity(docs)
    if sa is None:
        check(not namespaces and not readers,
              f"{what}: no migrate run renders and no reader ({[(d['kind'], d['metadata'].get('namespace')) for d in readers]})")
        return
    got = flux_reads(docs, sa)
    want = {resource: {ns: {"get"} for ns in namespaces} for _, resource in FLUX_KINDS} if namespaces else {}
    check(got == want, f"{what}: over every binding, the migrate run may only get Kustomizations and GitRepositories, "
                       f"in exactly {sorted(namespaces)} ({got})")
    name = f"{sa[1]}-flux-reader"
    roles = [d for d in readers if d["kind"] == "Role"]
    bindings = [d for d in readers if d["kind"] == "RoleBinding"]
    check(sorted(d["metadata"].get("namespace") for d in roles) == sorted(namespaces)
          and all(d["metadata"]["name"] == name and d["rules"] == MIGRATE_RULES for d in roles),
          f"{what}: one Role {name} in each of {sorted(namespaces)}, with exactly get on kustomizations and on gitrepositories "
          f"({[(d['metadata'].get('namespace'), d['metadata']['name'], d.get('rules')) for d in roles]})")
    subjects = [{"kind": "ServiceAccount", "name": sa[1], "namespace": sa[0]}]
    check(sorted(d["metadata"].get("namespace") for d in bindings) == sorted(namespaces)
          and all(d["metadata"]["name"] == name and d["roleRef"] == {**ROLE_REF, "name": name} and d["subjects"] == subjects
                  for d in bindings),
          f"{what}: one RoleBinding {name} in each of {sorted(namespaces)}, of that Role to {sa[0]}/{sa[1]} alone "
          f"({[(d['metadata'].get('namespace'), d.get('roleRef'), d.get('subjects')) for d in bindings]})")


def migrate_reader(chart, conn):
    # what, the meta chart's extra values, the connectivity render's, the namespaces of the reader
    cases = (
        ("the GitOps namespaces", gitops("flux-giantswarm", "flux-team"), [], ["flux-giantswarm", "flux-team"]),
        ("the organizations in commit mode, the 3.x preflight", [*ORGS, *ORG_COMMIT, *PREFLIGHT], LINE_V2, [ORG_FLUX_NS]),
        ("the organizations in commit mode, the 3.x cut-over", [*ORGS, *ORG_COMMIT], [*LINE_V3, *CUTOVER], [ORG_FLUX_NS]),
        ("the organizations in commit mode, the 4.x cut-over", [*ORGS, *ORG_COMMIT], CUTOVER, [ORG_FLUX_NS]),
        ("the organizations in commit mode, the 4.x line after the cut-over (the run leaves them alone)",
         [*ORGS, *ORG_COMMIT, *gitops("flux-giantswarm")], [], ["flux-giantswarm"]),
        ("the organizations in commit mode, the 3.x line after the cut-over (the run leaves them alone)",
         [*ORGS, *ORG_COMMIT, *gitops("flux-giantswarm")], LINE_V3, ["flux-giantswarm"]),
        ("the organizations in commit mode, the 2.x line without a preflight (the run reads no organization namespace)",
         [*ORGS, *ORG_COMMIT, *gitops("flux-giantswarm")], LINE_V2, ["flux-giantswarm"]),
        ("the organizations in commit mode, the 3.x line after the cut-over, a connector move that names organization namespaces",
         [*ORGS, *ORG_COMMIT, *gitops("flux-giantswarm")], [*LINE_V3, *MOVE, *MOVE_ORGS], ["flux-giantswarm", ORG_FLUX_NS]),
        ("the organizations in commit mode, the 3.x line after the cut-over, a connector move that names none",
         [*ORGS, *ORG_COMMIT, *gitops("flux-giantswarm")], [*LINE_V3, *MOVE], ["flux-giantswarm"]),
        ("fluxNamespace among the GitOps namespaces", [*ORGS, *COMMIT, *PREFLIGHT, *gitops(FLUX_NS, "flux-team")], LINE_V2,
         [FLUX_NS, "flux-team"]),
        # A namespace name that YAML reads as null unquoted: the pair stays in it, not in the release namespace.
        ("a Flux namespace named null", [*ORGS, "--set-string", "agentPlatformOrganizations.fluxNamespace=null",
                                         "--set", "agentPlatformOrganizations.fluxSource.name=giantswarm-config", *PREFLIGHT],
         LINE_V2, ["null"]),
        ("neither value", [], [], []),
        ("the migration off", [*ORGS, *ORG_COMMIT, *PREFLIGHT, *gitops("flux-giantswarm"),
                               "--set", "agentManager.migration.enabled=false"], [], []),
        ("agent-manager off", [*ORGS, *ORG_COMMIT, *PREFLIGHT, *gitops("flux-giantswarm"),
                               "--set", "components.agent-manager.enabled=false"], [], []),
    )
    for what, meta_extra, conn_extra, namespaces in cases:
        values = connectivity_values(meta(chart, *meta_extra), what)
        check_migrate_reader(connectivity_docs(conn, values, what, *conn_extra), namespaces, what)
    what = "a remote target, the organizations in commit mode, the 3.x preflight"
    values = connectivity_values(meta(chart, *ORGS, *ORG_COMMIT, *PREFLIGHT, *gitops("flux-giantswarm"), *REMOTE_TARGET), what, "wc-")
    check_migrate_reader(connectivity_docs(conn, values, what, *LINE_V2), ["flux-giantswarm"], what)


def main():
    chart, conn = sys.argv[1:3]
    chart = line_floor_copy(chart)

    r = meta(chart, *ORGS, *COMMIT, *AM_FLOOR)
    on = connectivity_values(r, "on")
    check(derived(on) == {"serviceAccount": AGENT_MANAGER},
          f"the organizations on and fluxNamespace set: the connectivity release carries agent-manager's ServiceAccount ({derived(on)})")
    check_pair(reader_objects(conn, on, "on"), AGENT_MANAGER, "on")
    check(am_flux_namespace(r, "on") == FLUX_NS,
          f"the reader on, agent-manager at 4.2.0-rc.20: its release carries tenants.fluxNamespace {FLUX_NS} ({am_flux_namespace(r, 'on')})")
    got = am_flux_namespace(meta(chart, *ORGS, *COMMIT, *AM_FLOOR, *PRERELEASES), "agent-manager at 4.2.0-rc.20, prereleases")
    check(got == FLUX_NS,
          f"the reader on, agent-manager at 4.2.0-rc.20 with gitops.prereleases: its release carries tenants.fluxNamespace {FLUX_NS} ({got})")
    for what, floor in (("4.2.0-rc.19", AM_BELOW), ("a branch build of 4.2.0 that sorts above rc.20", AM_BRANCH),
                        ("4.2.0 widened by gitops.prereleases to 4.2.0-0, which admits rc.19", AM_WIDENED)):
        below = am_flux_namespace(meta(chart, *ORGS, *COMMIT, *floor), f"agent-manager at {what}")
        check(below is None,
              f"the reader on, agent-manager at {what}: the render passes and its release carries no tenants.fluxNamespace ({below})")
    r = meta(chart, *ORGS, *COMMIT, *AM_FLOOR, "--set", f"agent-manager.tenants.fluxNamespace={FLUX_NS}")
    check(r.returncode != 0 and "agent-manager.tenants.fluxNamespace is unsupported" in r.stderr
          and "the chart derives" in r.stderr and "tenants.fluxNamespace from agentPlatformOrganizations.fluxNamespace" in r.stderr,
          f"an own agent-manager.tenants.fluxNamespace fails the render, saying that the chart derives it ({r.stderr.strip()[-200:]})")

    own = {"namespace": "am-system", "name": "am"}
    named = connectivity_values(meta(chart, *ORGS, *COMMIT, "--set", f"agent-manager.serviceAccount.name={own['name']}",
                                     "--set", f"components.agent-manager.targetNamespace={own['namespace']}"), "named")
    check(derived(named) == {"serviceAccount": own},
          f"agent-manager's own ServiceAccount name and namespace: the connectivity release carries them ({derived(named)})")
    check_pair(reader_objects(conn, named, "named"), own, "agent-manager's own ServiceAccount")

    # Each at agent-manager's 4.2.0-rc.20, so only the named condition keeps tenants.fluxNamespace off.
    for what, extra, prefix, am in (("the organizations off", COMMIT, "", True),
                                    ("agent-manager off", [*ORGS, *COMMIT, "--set", "components.agent-manager.enabled=false"], "", False),
                                    ("no fluxNamespace", ORGS, "", True),
                                    ("a remote target", [*ORGS, *COMMIT, *REMOTE_TARGET], "wc-", True)):
        r = meta(chart, *AM_FLOOR, *extra)
        values = connectivity_values(r, what, prefix)
        objs = reader_objects(conn, values, what)
        check(derived(values) is None and not objs,
              f"{what}: the connectivity release carries no ServiceAccount and renders neither {NAME} object ({derived(values)}, {sorted(objs)})")
        if am:
            got = am_flux_namespace(r, what, prefix)
            check(got is None, f"{what}: agent-manager's release carries no tenants.fluxNamespace ({got})")

    r = meta(chart, *ORGS, *COMMIT, *NO_OTHER_GRANT, "--set", "agent-manager.serviceAccount.create=false")
    check(r.returncode != 0 and CREATE_FALSE in r.stderr,
          f"agent-manager.serviceAccount.create false without a name, no other grant on: the render fails naming the key ({r.stderr.strip()[-160:]})")
    r = meta(chart, *ORGS, *NO_OTHER_GRANT, "--set", "agent-manager.serviceAccount.create=false")
    check(r.returncode == 0,
          f"the same values without fluxNamespace: no grant names agent-manager's ServiceAccount, the render passes ({r.stderr.strip()[-160:]})")

    r = meta(chart, *ORGS, *COMMIT, "--set", "agentPlatformOrganizations.kustomizationReader.serviceAccount.name=am")
    check(r.returncode != 0 and "agentPlatformOrganizations.kustomizationReader is set" in r.stderr,
          "an own agentPlatformOrganizations.kustomizationReader fails the meta render, naming it")
    r = connectivity(conn, on, "--set", "agentPlatformOrganizations.kustomizationReader.serviceAccount.namespace=")
    check(r.returncode != 0 and "agentPlatformOrganizations.kustomizationReader needs serviceAccount.namespace and serviceAccount.name together" in r.stderr,
          "the connectivity chart with the ServiceAccount set in part fails, naming the key")

    migrate_reader(chart, conn)
    model_manager(chart)

    if failures:
        sys.exit(f"FAIL: {len(failures)} check(s) failed: {'; '.join(failures)}")


if __name__ == "__main__":
    main()
