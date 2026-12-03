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
binds it in the Flux namespace to a Role with get on Kustomizations alone
(make verify-organization-admission proves no organization policy holds the
pair for the release's writer).

Render checks, on the meta chart with the CI shape (agent-manager on), then on
the connectivity chart with the values the meta render hands its release:
- the organizations on and fluxNamespace set: the connectivity release
  carries agent-manager's ServiceAccount, and the connectivity chart renders
  the Role agent-manager-kustomization-reader in the Flux namespace with
  exactly one rule (get on kustomize.toolkit.fluxcd.io kustomizations) and a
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

Needs PyYAML. HELM selects the binary.

Usage: verify-kustomization-reader.py META_CHART CONNECTIVITY_CHART
"""

import os
import subprocess
import sys
import tempfile

import yaml

HELM = os.environ.get("HELM", "helm")
RELEASE_NS = "agent-platform"
FLUX_NS = "flux-giantswarm"
MAP_API = ["--api-versions", "admissionregistration.k8s.io/v1/MutatingAdmissionPolicy"]
ORGS = ["--set", "agentPlatformOrganizations.enabled=true"]
COMMIT = ["--set", f"agentPlatformOrganizations.fluxNamespace={FLUX_NS}",
          "--set", "agentPlatformOrganizations.fluxSource.name=giantswarm-config"]
NAME = "agent-manager-kustomization-reader"
RULES = [{"apiGroups": ["kustomize.toolkit.fluxcd.io"], "resources": ["kustomizations"], "verbs": ["get"]}]
ROLE_REF = {"apiGroup": "rbac.authorization.k8s.io", "kind": "Role", "name": NAME}
AGENT_MANAGER = {"namespace": RELEASE_NS, "name": "agent-manager"}
CREATE_FALSE = "agent-manager.serviceAccount.create is false without agent-manager.serviceAccount.name"
# Neither of agent-manager's other grants names its ServiceAccount: tool
# approval off (no release reader) and an own approval-binder list.
# A remote target (gitops.target.kubeConfig): the organizations are not proven
# on one, so the reader stays off, as the release reader does.
REMOTE_TARGET = ["--set", "gitops.target.kubeConfig.secretRef.name=wc-kubeconfig", "--set", "gitops.target.name=wc",
                 "--set", "components.flux.enabled=false"]
NO_OTHER_GRANT = ["--set", "agent-manager.muster.toolApproval.enabled=false",
                  "--set", "muster.rbac.approvalBinder.subjects[0].kind=ServiceAccount",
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


def connectivity_values(r, what, prefix=""):
    """The values the meta render hands the connectivity release (a remote target prefixes the child names)."""
    if r.returncode != 0:
        sys.exit(f"FAIL: {what}: the meta render failed:\n{r.stderr}")
    for d in yaml.safe_load_all(r.stdout):
        if isinstance(d, dict) and d.get("kind") == "HelmRelease" and d["metadata"]["name"] == f"{prefix}agent-platform-connectivity":
            return d["spec"].get("values") or {}
    sys.exit(f"FAIL: {what}: the meta render has no agent-platform-connectivity HelmRelease")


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


def main():
    chart, conn = sys.argv[1:3]

    on = connectivity_values(meta(chart, *ORGS, *COMMIT), "on")
    check(derived(on) == {"serviceAccount": AGENT_MANAGER},
          f"the organizations on and fluxNamespace set: the connectivity release carries agent-manager's ServiceAccount ({derived(on)})")
    check_pair(reader_objects(conn, on, "on"), AGENT_MANAGER, "on")

    own = {"namespace": "am-system", "name": "am"}
    named = connectivity_values(meta(chart, *ORGS, *COMMIT, "--set", f"agent-manager.serviceAccount.name={own['name']}",
                                     "--set", f"components.agent-manager.targetNamespace={own['namespace']}"), "named")
    check(derived(named) == {"serviceAccount": own},
          f"agent-manager's own ServiceAccount name and namespace: the connectivity release carries them ({derived(named)})")
    check_pair(reader_objects(conn, named, "named"), own, "agent-manager's own ServiceAccount")

    for what, extra, prefix in (("the organizations off", COMMIT, ""),
                                ("agent-manager off", [*ORGS, *COMMIT, "--set", "components.agent-manager.enabled=false"], ""),
                                ("no fluxNamespace", ORGS, ""),
                                ("a remote target", [*ORGS, *COMMIT, *REMOTE_TARGET], "wc-")):
        values = connectivity_values(meta(chart, *extra), what, prefix)
        objs = reader_objects(conn, values, what)
        check(derived(values) is None and not objs,
              f"{what}: the connectivity release carries no ServiceAccount and renders neither {NAME} object ({derived(values)}, {sorted(objs)})")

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

    if failures:
        sys.exit(f"FAIL: {len(failures)} check(s) failed: {'; '.join(failures)}")


if __name__ == "__main__":
    main()
