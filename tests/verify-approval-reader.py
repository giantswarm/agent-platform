#!/usr/bin/env python3
"""Assert agent-manager's release reader in the organization namespaces
(giantswarm/giantswarm#39706).

With tool approval on, agent-manager reads the HelmRelease that renders an
agent before it starts a Session: the release's values hold the agent's tool
approval settings, and without them the start fails closed. In an
organization namespace a member with agent-platform:user only, and an A2A
caller, may not read the release, so agent-platform-operator binds
agent-manager's ServiceAccount there to a ClusterRole with get on
HelmReleases alone: one more entry of its additionalRoleBindings, which the
meta chart derives (agent-platform.operator.approvalReader). The meta chart
hands the connectivity release the same pair
(agentPlatformOrganizations.approvalReader); that chart renders the
ClusterRole, and its admission policies admit the operator's binding of it
(make verify-organization-admission proves what they admit and refuse, make
verify-operator-names that every pair of the list is one they admit).

Render checks, on the meta chart with the organizations on and the CI shape
(agent-manager on, muster on):
- tool approval on and the default agent-manager range (floor 4.1.6): the
  operator's list ends with agent-manager's ServiceAccount (agent-manager, in
  agent-manager's namespace) and agent-manager-helmrelease-reader, after the
  credential providers' Secret readers; the connectivity release carries the
  same pair; the connectivity chart, rendered with the values that release
  hands it, renders that ClusterRole with exactly one rule, get on
  helm.toolkit.fluxcd.io helmreleases;
- the pair follows the tool approval agent-manager's release gets: absent with
  muster off (the derived value false), present with an own true; an own
  agent-manager.muster.toolApproval.enabled false with muster on is refused
  by the 4.x line;
  absent with an agent-manager floor below 4.1.6 (whose agent-manager reads
  the RemoteMCPServer with the reader that read the release and starts the
  Session without the valuesFrom check), with agent-manager off, with a remote
  target (gitops.target.kubeConfig, as muster.toolApproval.releaseNamespaces)
  and with the organizations off;
- agent-manager.serviceAccount.create false without a name fails the render
  naming the key, also with an own muster.rbac.approvalBinder.subjects (the
  pair would bind the namespace's default ServiceAccount, which other pods may
  run as); with a name the pair names it; with the organizations off and an
  own binder list nothing names it, and the render passes;
- an own agentPlatformOrganizations.approvalReader fails the meta chart's
  render naming the key, and the connectivity chart with the pair set in part
  fails naming it.

Needs PyYAML. HELM selects the binary.

Usage: verify-approval-reader.py META_CHART CONNECTIVITY_CHART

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
MAP_API = ["--api-versions", "admissionregistration.k8s.io/v1/MutatingAdmissionPolicy"]
ON = ["--set", "agentPlatformOrganizations.enabled=true"]
ROLE = "agent-manager-helmrelease-reader"
PAIR = {"clusterRole": ROLE, "serviceAccount": {"namespace": RELEASE_NS, "name": "agent-manager"}}
RULES = [{"apiGroups": ["helm.toolkit.fluxcd.io"], "resources": ["helmreleases"], "verbs": ["get"]}]
CREATE_FALSE = "agent-manager.serviceAccount.create is false without agent-manager.serviceAccount.name"
OWN_BINDER = ["--set", "muster.rbac.approvalBinder.subjects[0].kind=ServiceAccount",
              "--set", "muster.rbac.approvalBinder.subjects[0].name=binder",
              "--set", "muster.rbac.approvalBinder.subjects[0].namespace=muster"]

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


def releases(r, what, prefix=""):
    """The rendered HelmReleases by chart name (a remote target prefixes the child names)."""
    if r.returncode != 0:
        sys.exit(f"FAIL: {what}: the meta render failed:\n{r.stderr}")
    return {d["metadata"]["name"][len(prefix):]: d["spec"] for d in yaml.safe_load_all(r.stdout)
            if isinstance(d, dict) and d.get("kind") == "HelmRelease"}


def grants(bindings):
    """The operator's additionalRoleBindings, {clusterRoleName, subjects}, as one
    {clusterRole, serviceAccount} grant per ServiceAccount subject."""
    return [{"clusterRole": b["clusterRoleName"], "serviceAccount": {"name": s["name"], "namespace": s["namespace"]}}
            for b in bindings for s in b["subjects"] if s["kind"] == "ServiceAccount"]


def pair_of(rel):
    """(agent-manager's entry of the operator's list, the pair the connectivity release carries)."""
    bindings = grants(((rel.get("agent-platform-operator") or {}).get("values") or {}).get("additionalRoleBindings") or [])
    entry = [b for b in bindings if b["clusterRole"] == ROLE]
    derived = (rel["agent-platform-connectivity"]["values"].get("agentPlatformOrganizations") or {}).get("approvalReader")
    return (entry[0] if len(entry) == 1 else entry or None), derived


def tool_approval(rel):
    return (((rel.get("agent-manager") or {}).get("values") or {}).get("muster") or {}).get("toolApproval", {}).get("enabled")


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


def main():
    chart, conn = sys.argv[1:3]
    chart = line_floor_copy(chart)

    on = releases(meta(chart, *ON), "on")
    entry, derived = pair_of(on)
    bindings = grants(on["agent-platform-operator"]["values"]["additionalRoleBindings"])
    check(entry == PAIR and bindings[-1] == PAIR and derived == PAIR and tool_approval(on) is True,
          f"tool approval on, floor 4.1.6: the operator binds agent-manager's ServiceAccount to {ROLE} after the Secret readers, "
          f"and the connectivity release carries the same pair ({[b['clusterRole'] for b in bindings]}, {derived})")
    r = connectivity(conn, on["agent-platform-connectivity"]["values"])
    if r.returncode != 0:
        sys.exit(f"FAIL: the connectivity render with the derived values failed:\n{r.stderr}")
    roles = [d for d in yaml.safe_load_all(r.stdout) if isinstance(d, dict) and d.get("kind") == "ClusterRole"
             and d["metadata"]["name"] == ROLE]
    check(len(roles) == 1 and roles[0]["rules"] == RULES,
          f"the connectivity chart renders {ROLE} with one rule, get on helm.toolkit.fluxcd.io helmreleases ({[x.get('rules') for x in roles]})")

    own_true = releases(meta(chart, *ON, "--set", "agent-manager.muster.toolApproval.enabled=true"), "own true")
    check(pair_of(own_true) == (PAIR, PAIR), f"an own agent-manager.muster.toolApproval.enabled true: the pair is on ({pair_of(own_true)})")
    # Each with the tool approval agent-manager's release gets (None: no release).
    for what, extra, prefix, ta in (
            ("muster off (agent-manager's derived tool approval false)", ["--set", "components.muster.enabled=false"], "", False),
            ("agent-manager's floor 4.1.5", ["--set", "components.agent-manager.versionRange=>=4.1.5 <5.0.0"], "", True),
            ("agent-manager off", ["--set", "components.agent-manager.enabled=false"], "", None),
            ("a remote target", ["--set", "gitops.target.kubeConfig.secretRef.name=wc-kubeconfig", "--set", "gitops.target.name=wc",
                                 "--set", "components.flux.enabled=false"], "wc-", True)):
        rel = releases(meta(chart, *ON, *extra), what, prefix)
        check(pair_of(rel) == (None, None) and tool_approval(rel) is ta,
              f"{what}: tool approval {ta}, no entry in the operator's list, no pair on the connectivity release ({pair_of(rel)}, {tool_approval(rel)})")
    r = meta(chart, *ON, "--set", "agent-manager.muster.toolApproval.enabled=false")
    check(r.returncode != 0 and "agent-manager.muster.toolApproval.enabled is false" in r.stderr,
          f"an own agent-manager.muster.toolApproval.enabled false with muster on: the 4.x line refuses it ({r.stderr.strip()[-160:]})")
    off = releases(meta(chart), "organizations off")
    check("agent-platform-operator" not in off and (off["agent-platform-connectivity"]["values"].get("agentPlatformOrganizations") or {}).get("approvalReader") is None,
          "the organizations off: no operator, no pair on the connectivity release")

    for what, extra in (("", []), (" and an own approvalBinder list", OWN_BINDER)):
        r = meta(chart, *ON, "--set", "agent-manager.serviceAccount.create=false", *extra)
        check(r.returncode != 0 and CREATE_FALSE in r.stderr,
              f"agent-manager.serviceAccount.create false without a name{what}: the render fails naming the key ({r.stderr.strip()[-160:]})")
    named = releases(meta(chart, *ON, "--set", "agent-manager.serviceAccount.create=false", "--set", "agent-manager.serviceAccount.name=am"), "named")
    want = {**PAIR, "serviceAccount": {"namespace": RELEASE_NS, "name": "am"}}
    check(pair_of(named) == (want, want), f"a ServiceAccount of agent-manager's own name: the pair names it ({pair_of(named)})")
    r = meta(chart, "--set", "agent-manager.serviceAccount.create=false", *OWN_BINDER)
    check(r.returncode == 0, f"the organizations off and an own approvalBinder list: no grant names agent-manager's ServiceAccount, the render passes ({r.stderr.strip()[-160:]})")

    r = meta(chart, *ON, "--set", f"agentPlatformOrganizations.approvalReader.clusterRole={ROLE}")
    check(r.returncode != 0 and "agentPlatformOrganizations.approvalReader is set" in r.stderr,
          "an own agentPlatformOrganizations.approvalReader fails the meta render, naming it")
    r = connectivity(conn, on["agent-platform-connectivity"]["values"], "--set", "agentPlatformOrganizations.approvalReader.serviceAccount.name=")
    check(r.returncode != 0 and "agentPlatformOrganizations.approvalReader needs clusterRole, serviceAccount.namespace and serviceAccount.name together" in r.stderr,
          "the connectivity chart with the pair set in part fails, naming the key")

    if failures:
        sys.exit(f"FAIL: {len(failures)} check(s) failed: {'; '.join(failures)}")


if __name__ == "__main__":
    main()
