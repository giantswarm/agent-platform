#!/usr/bin/env python3
"""Assert the render of the platform public namespace public-agents before the
change-over (giantswarm/giantswarm#39702, epic giantswarm/giantswarm#39639).

With agentPlatformOrganizations.enabled the meta chart is rendered, then the
connectivity chart with the values that render hands its release (the
installation's shape: agent-manager on, platform editors and a platform team
that overlap). The two renders must say:

- the connectivity chart makes the Namespace public-agents, a fixed name,
  with no organization label and no space label, kept by Helm;
- in it, agent-platform:editor binds tenants.platform.editors and
  tenants.platformTeam, each subject once; no binding there reaches
  agent-platform:platform-user or tenants.platform.users (that binding comes
  with the change-over); the only other bindings are the agents' Helm
  ServiceAccount's and agent-manager migrate's;
- the Helm ServiceAccount (kagent.fluxServiceAccountName) is there with the
  Role of the kagent namespace, bound to it alone;
- agent-manager migrate manages it (AGENT_MANAGER_MANAGED_NAMESPACES) and holds
  there the Role it holds in the kagent namespace but for the CronJob and Job
  rules of its start;
- the HelmRelease lock and the credential-reference rule select exactly the
  kagent namespace and public-agents, by name; the LLM routing binds
  public-agents by name for exactly the policies that bind the kagent
  namespace (an organizations-only provider is not routed there);
- the meta chart derives public-agents into kagent's
  authorization.includeNamespaces and into the controller-extensions'
  KAGENT_EXTENSIONS_INCLUDE_NAMESPACE alike, after the kagent namespace or
  after an own list; into agent-manager's kagent.additionalNamespaces, after an
  own list; into Substrate's credential provider and the Google access-token
  plugin: an atespace entry of its own (not repeated beside an own one),
  public-agents in ate-golden's allowedNamespaces, and the Secret readers bound
  there (rbac.namespaces);
- platformPublicNamespace.changeOver is false by default and true changes no
  object of the meta render yet (giantswarm/giantswarm#39703 implements it);
- with the organizations off, nothing of either render names public-agents.

What the policies decide is proven on a local API server by
verify-organization-admission and verify-organization-namespaces; the workers'
network peers and PolicyException by verify-tenant-workers; the operator's
values by verify-operator-names. Needs PyYAML. HELM selects the binary.

Usage: verify-platform-public-namespace.py META_CHART CONNECTIVITY_CHART
"""

import importlib.util
import json
import os
import re
import sys

import yaml

HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("operator_names", os.path.join(HERE, "verify-operator-names.py"))
on_ = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(on_)

PUBLIC = "public-agents"
ORG_LABEL = "agent-platform.giantswarm.io/organization"
SPACE_LABEL = "agent-platform.giantswarm.io/space"
RBAC = "rbac.authorization.k8s.io"
EDITORS = [{"apiGroup": RBAC, "kind": "Group", "name": "platform-admins"}]
TEAM = [{"apiGroup": RBAC, "kind": "Group", "name": "customer:platform"}, {"apiGroup": RBAC, "kind": "Group", "name": "platform-admins"}]
USERS = [{"apiGroup": RBAC, "kind": "Group", "name": "customer:everyone"}]
SHAPE = ["--set", "components.agent-manager.enabled=true",
         "--set-json", f"tenants.platform.editors={json.dumps(EDITORS)}", "--set-json", f"tenants.platformTeam={json.dumps(TEAM)}",
         "--set-json", f"tenants.platform.users={json.dumps(USERS)}"]
# The name public-agents, not an organization's public-agents-<name>.
NAMED = re.compile(r"(?<![-\w])public-agents(?![-\w])")

results = []


def check(cond, what):
    results.append((bool(cond), what))
    print(("ok:  " if cond else "FAIL:"), what)


def renders(chart, conn, *extra, on=True):
    m = on_.docs(on_.meta(chart, *(on_.ON if on else []), *SHAPE, *extra), f"meta {' '.join(extra)}")
    return m, on_.connectivity_of(conn, m, f"connectivity {' '.join(extra)}")


def in_ns(objs, kind, namespace):
    return {d["metadata"]["name"]: d for d in objs if d.get("kind") == kind and d["metadata"].get("namespace") == namespace}


def selector_names(sel):
    """The namespace names a namespaceSelector picks by name, or None when it selects otherwise."""
    if set(sel) == {"matchLabels"} and set(sel["matchLabels"]) == {"kubernetes.io/metadata.name"}:
        return [sel["matchLabels"]["kubernetes.io/metadata.name"]]
    exprs = sel.get("matchExpressions") or []
    if set(sel) == {"matchExpressions"} and len(exprs) == 1 and exprs[0]["key"] == "kubernetes.io/metadata.name" and exprs[0]["operator"] == "In":
        return exprs[0]["values"]
    return None


def check_connectivity(m, c):
    ns = on_.find(c, "Namespace", PUBLIC)
    labels = (ns or {}).get("metadata", {}).get("labels") or {}
    check(ns is not None and ORG_LABEL not in labels and SPACE_LABEL not in labels,
          f"the connectivity chart makes the Namespace {PUBLIC}, with no organization or space label")
    check(ns is not None and (ns["metadata"].get("annotations") or {}).get("helm.sh/resource-policy") == "keep",
          f"Helm keeps {PUBLIC} (helm.sh/resource-policy: keep)")

    kagent_ns = on_.release(m, "agent-platform-operator")["values"]["platformNamespace"]
    helm_sa = on_.release(m, "agent-platform-operator")["values"]["helmReleaseServiceAccount"]
    migrate = next(d for d in c if d.get("kind") == "CronJob" and d["metadata"]["name"].endswith("agent-manager-migrate"))
    migrate_sa = migrate["spec"]["jobTemplate"]["spec"]["template"]["spec"]["serviceAccountName"]
    bindings = in_ns(c, "RoleBinding", PUBLIC)
    editor = bindings.get("agent-platform:editor")
    want_editors = EDITORS + [s for s in TEAM if s not in EDITORS]
    check(editor is not None and editor["roleRef"] == {"apiGroup": RBAC, "kind": "ClusterRole", "name": "agent-platform:editor"}
          and editor["subjects"] == want_editors,
          f"agent-platform:editor in {PUBLIC} binds tenants.platform.editors and tenants.platformTeam, each once ({(editor or {}).get('subjects')})")
    check(set(bindings) == {"agent-platform:editor", f"{helm_sa}-agent-releases", migrate_sa},
          f"the bindings in {PUBLIC} are the editors', the Helm ServiceAccount's and migrate's, nothing else ({sorted(bindings)})")
    everyone = [n for n, b in bindings.items() if b["roleRef"]["name"] == "agent-platform:platform-user"
                or any(s in USERS or s.get("name") == "system:authenticated" for s in b.get("subjects") or [])]
    check(not everyone, f"no binding in {PUBLIC} reaches agent-platform:platform-user or tenants.platform.users before the change-over ({everyone})")

    check(helm_sa in in_ns(c, "ServiceAccount", PUBLIC), f"the Helm ServiceAccount {helm_sa} is in {PUBLIC}")
    roles, kagent_roles = in_ns(c, "Role", PUBLIC), in_ns(c, "Role", kagent_ns)
    name = f"{helm_sa}-agent-releases"
    check(name in roles and name in kagent_roles and roles[name]["rules"] == kagent_roles[name]["rules"],
          f"the Role {name} in {PUBLIC} is the kagent namespace's")
    check(name in bindings and bindings[name]["subjects"] == [{"kind": "ServiceAccount", "name": helm_sa, "namespace": PUBLIC}],
          f"the Role {name} in {PUBLIC} binds {helm_sa} of {PUBLIC} alone")

    env = {e["name"]: e.get("value") for e in migrate["spec"]["jobTemplate"]["spec"]["template"]["spec"]["containers"][0].get("env", [])}
    check(PUBLIC in (env.get("AGENT_MANAGER_MANAGED_NAMESPACES") or "").split(","),
          f"agent-manager migrate manages {PUBLIC} (AGENT_MANAGER_MANAGED_NAMESPACES={env.get('AGENT_MANAGER_MANAGED_NAMESPACES')})")
    start_rules = [r for r in kagent_roles.get(migrate_sa, {}).get("rules", []) if r["apiGroups"] != ["batch"]]
    check(migrate_sa in roles and roles[migrate_sa]["rules"] == start_rules and start_rules,
          f"migrate's Role in {PUBLIC} is the kagent namespace's without its CronJob and Job rules")
    check(migrate_sa in bindings and bindings[migrate_sa]["subjects"] == [{"kind": "ServiceAccount", "name": migrate_sa, "namespace": kagent_ns}],
          f"migrate's Role in {PUBLIC} binds its ServiceAccount of {kagent_ns}")

    for policy in ("agent-platform-platform-helmreleases", "agent-platform-platform-tenant-credential-refs"):
        vap = on_.find(c, "ValidatingAdmissionPolicy", policy)
        got = selector_names(vap["spec"]["matchConstraints"]["namespaceSelector"]) if vap else None
        check(got is not None and sorted(got) == sorted([kagent_ns, PUBLIC]), f"{policy} selects {kagent_ns} and {PUBLIC} by name ({got})")
    maps = [d for d in c if d.get("kind") == "MutatingAdmissionPolicyBinding"]
    by_ns = {}
    for d in maps:
        for n in selector_names(d["spec"]["matchResources"]["namespaceSelector"]) or []:
            by_ns.setdefault(n, set()).add(d["spec"]["policyName"])
    check(by_ns.get(kagent_ns) and by_ns.get(PUBLIC) == by_ns.get(kagent_ns),
          f"the LLM routing binds {PUBLIC} by name for exactly the policies of the kagent namespace ({sorted(by_ns.get(PUBLIC, []))})")


def values(m, name):
    return on_.release(m, name)["values"]


def check_derived(chart, conn, m):
    def kagent_include(m_):
        controller = values(m_, "kagent")["controller"]
        env = next((e["value"] for e in controller.get("env", []) if e["name"] == "KAGENT_EXTENSIONS_INCLUDE_NAMESPACE"), None)
        return controller["authorization"].get("includeNamespaces"), env

    kagent_ns = values(m, "agent-platform-operator")["platformNamespace"]
    got = kagent_include(m)
    check(got == ([kagent_ns, PUBLIC], f"{kagent_ns},{PUBLIC}"),
          f"kagent's includeNamespaces and the extensions' KAGENT_EXTENSIONS_INCLUDE_NAMESPACE are {kagent_ns} and {PUBLIC} ({got})")
    own, _ = renders(chart, conn, "--set-json", 'kagent.controller.authorization.includeNamespaces=["kagent","team-a"]')
    got = kagent_include(own)
    check(got == (["kagent", "team-a", PUBLIC], f"kagent,team-a,{PUBLIC}"), f"an own includeNamespaces keeps its list and adds {PUBLIC}, in both ({got})")

    got = values(m, "agent-manager")["kagent"].get("additionalNamespaces")
    check(got == [PUBLIC], f"agent-manager manages {PUBLIC} beside the kagent namespace (kagent.additionalNamespaces {got})")
    own, _ = renders(chart, conn, "--set-json", 'agent-manager.kagent.additionalNamespaces=["team-a"]')
    got = values(own, "agent-manager")["kagent"].get("additionalNamespaces")
    check(got == ["team-a", PUBLIC], f"an own kagent.additionalNamespaces keeps its list and adds {PUBLIC} ({got})")

    for release, key in (("substrate", ("credentialProvider",)), ("google-access-token-credential-provider", ())):
        block = values(m, release)
        for k in key:
            block = block[k]
        policies, readers = block["namespacePolicies"], block.get("rbac", {}).get("namespaces") or []
        own_entry = [p for p in policies if p.get("atespace") == PUBLIC]
        golden = [p for p in policies if p.get("atespace") == "ate-golden"]
        check(own_entry == [{"atespace": PUBLIC, "allowedNamespaces": [PUBLIC]}],
              f"{release}: the atespace {PUBLIC} reads {PUBLIC} alone ({own_entry})")
        check(len(golden) == 1 and PUBLIC in golden[0].get("allowedNamespaces", []) and kagent_ns in golden[0].get("allowedNamespaces", []),
              f"{release}: ate-golden reads {PUBLIC} beside {kagent_ns} ({golden})")
        check(PUBLIC in readers, f"{release}: its Secret reader is bound in {PUBLIC} (rbac.namespaces {readers})")
    own_policies = [{"atespace": "kagent", "allowedNamespaces": ["kagent"]}, {"atespace": "ate-golden", "allowedNamespaces": ["kagent"]},
                    {"atespace": PUBLIC, "allowedNamespaces": [PUBLIC], "secretSelector": {"matchLabels": {"x": "y"}}}]
    own, _ = renders(chart, conn, "--set-json", f"substrate.credentialProvider.namespacePolicies={json.dumps(own_policies)}")
    got = [p for p in values(own, "substrate")["credentialProvider"]["namespacePolicies"] if p.get("atespace") == PUBLIC]
    check(got == [own_policies[2]], f"an own atespace {PUBLIC} entry stands, not repeated ({got})")


def check_change_over(chart, conn, m):
    check(yaml.safe_load(open(os.path.join(chart, "values.yaml")))["platformPublicNamespace"]["changeOver"] is False,
          "platformPublicNamespace.changeOver is false by default")
    over, _ = renders(chart, conn, "--set", "platformPublicNamespace.changeOver=true")
    check(over == m, "platformPublicNamespace.changeOver: true changes no object of the meta render yet")


def check_off(chart, conn):
    m, c = renders(chart, conn, on=False)
    named = sorted({f"{d['kind']}/{d['metadata']['name']}" for d in m + c if NAMED.search(yaml.safe_dump(d))})
    check(not named, f"organizations off: no object of the meta or the connectivity render names {PUBLIC} ({named})")


def main():
    chart, conn = sys.argv[1:3]
    m, c = renders(chart, conn)
    check_connectivity(m, c)
    check_derived(chart, conn, m)
    check_change_over(chart, conn, m)
    check_off(chart, conn)
    failed = [w for ok, w in results if not ok]
    print(f"{len(results) - len(failed)}/{len(results)} checks as expected")
    if failed:
        sys.exit("FAIL: " + "; ".join(failed))


if __name__ == "__main__":
    main()
