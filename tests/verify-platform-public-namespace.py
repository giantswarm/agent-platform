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
  tenants.platformTeam, each subject once, as the same RBAC identities as the
  kagent namespace's binding (a ServiceAccount that names no namespace is the
  kagent namespace's in both); no binding there reaches
  agent-platform:platform-user or tenants.platform.users (that binding comes
  with the change-over); the only other bindings are the admins', the
  agents' Helm ServiceAccount's and agent-manager migrate's;
- in it, agent-platform:admin binds the subjects of muster's mcpserver-editor
  binding (giantswarm/giantswarm#39879): muster.rbac.mcpServerEditor.subjects
  with tenants.platformTeam appended, each once, a ServiceAccount that names
  no namespace muster's, as in the muster release's derived
  rbac.mcpServerEditor.subjects; an own
  agentPlatformOrganizations.platformPublicAdmins fails the meta render;
- the Helm ServiceAccount (kagent.fluxServiceAccountName) is there with the
  Role of the kagent namespace, bound to it alone;
- agent-manager migrate manages it (AGENT_MANAGER_MANAGED_NAMESPACES) and holds
  there the Role it holds in the kagent namespace but for the CronJob and Job
  rules of its start;
- the HelmRelease lock and the credential-reference rule select exactly the
  kagent namespace and public-agents, by name (the LLM routing's bindings are
  verify-tenant-modelconfigs');
- the meta chart derives public-agents into kagent's
  authorization.includeNamespaces and into the controller-extensions'
  KAGENT_EXTENSIONS_INCLUDE_NAMESPACE alike, after the kagent namespace or
  after an own list; into agent-manager's kagent.additionalNamespaces, after an
  own list (Substrate's credential grants are verify-tenant-credentials', the
  Secret readers' namespaces verify-secret-readers');
- with the organizations off, nothing of either render names public-agents,
  and the connectivity release gets no platformPublicAdmins.

The change-over (platformPublicNamespace.changeOver,
giantswarm/giantswarm#39703) is verify-platform-change-over's; these renders
are without it, its default.

What the policies decide is proven on a local API server by
verify-organization-admission, verify-organization-namespaces and
verify-platform-public-admission; the workers'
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
TEAM = [{"apiGroup": RBAC, "kind": "Group", "name": "customer:platform"}, {"apiGroup": RBAC, "kind": "Group", "name": "platform-admins"},
        {"kind": "ServiceAccount", "name": "builder"}]
USERS = [{"apiGroup": RBAC, "kind": "Group", "name": "customer:everyone"}]
# muster's own connector admins: a group, one the platform team repeats, and
# a ServiceAccount that names no namespace (muster's, in muster's binding).
CONNECTOR_ADMINS = [{"apiGroup": RBAC, "kind": "Group", "name": "connector-admins"},
                    {"apiGroup": RBAC, "kind": "Group", "name": "customer:platform"},
                    {"kind": "ServiceAccount", "name": "connector-bot"}]
SHAPE = ["--set", "components.agent-manager.enabled=true",
         "--set-json", f"tenants.platform.editors={json.dumps(EDITORS)}", "--set-json", f"tenants.platformTeam={json.dumps(TEAM)}",
         "--set-json", f"tenants.platform.users={json.dumps(USERS)}",
         "--set-json", f"muster.rbac.mcpServerEditor.subjects={json.dumps(CONNECTOR_ADMINS)}"]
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


def identities(subjects, namespace):
    """Subjects of a RoleBinding in namespace as RBAC reads them: a ServiceAccount without one is the binding namespace's."""
    return {(s["kind"], s["name"], (s.get("namespace") or namespace) if s["kind"] == "ServiceAccount" else "") for s in subjects}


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
    kagent_editor = in_ns(c, "RoleBinding", kagent_ns).get("agent-platform:editor")
    subjects = (editor or {}).get("subjects") or []
    check(editor is not None and editor["roleRef"] == {"apiGroup": RBAC, "kind": "ClusterRole", "name": "agent-platform:editor"}
          and len(subjects) == len(EDITORS) + 2 and identities(subjects, PUBLIC) == identities(EDITORS + TEAM, kagent_ns),
          f"agent-platform:editor in {PUBLIC} binds tenants.platform.editors and tenants.platformTeam, each once ({subjects})")
    check(kagent_editor is not None and identities(subjects, PUBLIC) == identities(kagent_editor["subjects"], kagent_ns),
          f"agent-platform:editor in {PUBLIC} binds the RBAC identities of the kagent namespace's, a ServiceAccount without a namespace the kagent namespace's")
    check(set(bindings) == {"agent-platform:editor", "agent-platform:admin", f"{helm_sa}-agent-releases", migrate_sa},
          f"the bindings in {PUBLIC} are the editors', the admins', the Helm ServiceAccount's and migrate's, nothing else ({sorted(bindings)})")

    # The admins: muster's connector admins, the platform team appended, each
    # once; a ServiceAccount without a namespace is muster's, as RBAC reads it
    # in muster's binding (its release namespace here: no muster.namespace).
    muster_ns = on_.release(m, "muster")["targetNamespace"]
    admin = bindings.get("agent-platform:admin")
    admins = (admin or {}).get("subjects") or []
    want = {("Group", "connector-admins", ""), ("Group", "customer:platform", ""), ("Group", "platform-admins", ""),
            ("ServiceAccount", "connector-bot", muster_ns), ("ServiceAccount", "builder", muster_ns)}
    check(admin is not None and admin["roleRef"] == {"apiGroup": RBAC, "kind": "ClusterRole", "name": "agent-platform:admin"}
          and len(admins) == len(want) and identities(admins, PUBLIC) == want,
          f"agent-platform:admin in {PUBLIC} binds muster's connector admins and tenants.platformTeam, each once, "
          f"a ServiceAccount without a namespace {muster_ns}'s ({admins})")
    editors = on_.release(m, "muster")["values"]["rbac"]["mcpServerEditor"]["subjects"]
    check(identities(admins, PUBLIC) == identities(editors, muster_ns),
          f"agent-platform:admin in {PUBLIC} binds the RBAC identities of muster's mcpserver-editor binding ({editors})")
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


def check_off(chart, conn):
    m, c = renders(chart, conn, on=False)
    named = sorted({f"{d['kind']}/{d['metadata']['name']}" for d in m + c if NAMED.search(yaml.safe_dump(d))})
    check(not named, f"organizations off: no object of the meta or the connectivity render names {PUBLIC} ({named})")
    got = (values(m, "agent-platform-connectivity").get("agentPlatformOrganizations") or {}).get("platformPublicAdmins")
    check(got is None, f"organizations off: the connectivity release gets no agentPlatformOrganizations.platformPublicAdmins ({got})")


def check_own_namespace(chart, conn):
    """muster's chart puts its mcpserver-editor binding in muster.namespace,
    its own namespace, when that differs from the release's."""
    m, c = renders(chart, conn, "--set", "muster.muster.namespace=connectors")
    admins = (in_ns(c, "RoleBinding", PUBLIC).get("agent-platform:admin") or {}).get("subjects") or []
    got = {s["name"]: s.get("namespace") for s in admins if s["kind"] == "ServiceAccount"}
    check(got == {"connector-bot": "connectors", "builder": "connectors"},
          f"with muster.muster.namespace connectors, a ServiceAccount without a namespace in agent-platform:admin is of connectors, "
          f"where muster binds it, not of muster's release namespace {on_.release(m, 'muster')['targetNamespace']} ({got})")


def check_agent_manager_namespace(chart, conn, m):
    """The connectivity release names agent-manager's ServiceAccount, in the
    public-agents Secrets rule among others, from agentManager.namespace."""
    got = (values(m, "agent-platform-connectivity").get("agentManager") or {}).get("namespace")
    check(got is None, f"agent-manager in the connectivity release's namespace: no agentManager.namespace ({got})")
    own, _ = renders(chart, conn, "--set", "components.agent-manager.targetNamespace=managers")
    got = (values(own, "agent-platform-connectivity").get("agentManager") or {}).get("namespace")
    check(got == "managers", f"agent-manager in a namespace of its own: the connectivity release gets agentManager.namespace managers ({got})")


def check_own_admins(chart):
    own = [{"apiGroup": RBAC, "kind": "Group", "name": "someone-else"}]
    r = on_.meta(chart, *on_.ON, *SHAPE, "--set-json", f"agentPlatformOrganizations.platformPublicAdmins={json.dumps(own)}")
    check(r.returncode != 0 and "agentPlatformOrganizations.platformPublicAdmins is set" in r.stderr,
          f"an own agentPlatformOrganizations.platformPublicAdmins fails the meta render ({r.stderr.strip().splitlines()[-1:] if r.stderr else 'rendered'})")


def main():
    chart, conn = sys.argv[1:3]
    m, c = renders(chart, conn)
    check_connectivity(m, c)
    check_derived(chart, conn, m)
    check_off(chart, conn)
    check_own_namespace(chart, conn)
    check_agent_manager_namespace(chart, conn, m)
    check_own_admins(chart)
    failed = [w for ok, w in results if not ok]
    print(f"{len(results) - len(failed)}/{len(results)} checks as expected")
    if failed:
        sys.exit("FAIL: " + "; ".join(failed))


if __name__ == "__main__":
    main()
