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
  agents' Helm ServiceAccount's, muster's Secret reader's and agent-manager
  migrate's;
- in it, agent-platform:admin binds the subjects of muster's mcpserver-editor
  binding (giantswarm/giantswarm#39879): muster.rbac.mcpServerEditor.subjects
  with tenants.platformTeam appended, each once, a ServiceAccount that names
  no namespace muster's, as in the muster release's derived
  rbac.mcpServerEditor.subjects; an own
  agentPlatformOrganizations.platformPublicAdmins fails the meta render;
- in it, agent-platform:muster-secret-reader binds muster's ServiceAccount to
  the ClusterRole muster-secret-reader, exactly while that renders (not with
  muster off), at every muster floor;
- one condition (giantswarm/giantswarm#39882): from a muster floor of
  5.75.0-rc.1 (also 5.75.0 with gitops.prereleases) muster's release gets
  mcpServerNamespaceSelectors, the organization selector and public-agents by
  name, and no single selector; with the change-over as well, its
  mcpserver-editor binds muster's own subjects without tenants.platformTeam,
  which keeps workflow-editor and agent-platform:admin in public-agents. The
  chart's default range is at the floor. Below it (gazelle's
  >=5.68.0) the change-over changes neither. Then the render fails while
  muster's own subjects name a subject of the team as an RBAC identity (a
  group, the team's ServiceAccount without a
  namespace as muster's binding and as the kagent namespace's, the User name
  of a ServiceAccount), naming it, and passes for a ServiceAccount of the same
  name in another namespace, below the floor and without the change-over;
- with the organizations off at that floor, muster's release gets neither
  selector key, and mcpserver-editor keeps tenants.platformTeam;
- from the muster floor 5.78.0-rc.1 (also 5.78.0 with gitops.prereleases,
  giantswarm/giantswarm#39884) muster's release gets platformNamespaces
  [public-agents]: muster exposes the connectors there without the namespace,
  with the names they had in muster's namespace. The chart's default range
  is at the floor. Below it and with the organizations off it gets
  none; an own
  muster.muster.platformNamespaces fails the render where it differs, or where
  the chart derives none (muster's chart below the floor refuses the key).
  The floor read is that of the range muster's OCIRepository selects: where
  gitops.prereleases leaves it as written (the exact version 6.0.0,
  components.muster.prereleases: false, a semverFilter) 6.0.0 meets the 6.x
  floor 6.0.0-rc.76, where it widens >=6.0.0 to 6.0.0-0 it does not;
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
are without it, its default, but where the muster rows above name it.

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
MUSTER_READER_BINDING = "agent-platform:muster-secret-reader"
# The muster floor of its list of namespace selectors
# (agent-platform.muster.namespaceSelectorsFloor, giantswarm/giantswarm#39882),
# as a release candidate holds it.
MUSTER_AT = ["--set", "components.muster.versionRange=>=5.75.0-rc.1 <6.0.0-0"]
# The muster floor of platformNamespaces
# (agent-platform.muster.platformNamespacesFloor, giantswarm/giantswarm#39884),
# as a release candidate holds it.
MUSTER_NAMES_AT = ["--set", "components.muster.versionRange=>=5.78.0-rc.1 <6.0.0-0"]
OVER = ["--set", "platformPublicNamespace.changeOver=true"]
ORG_SELECTOR = {"matchExpressions": [{"key": "agent-platform.giantswarm.io/organization", "operator": "Exists"}]}
PUBLIC_SELECTOR = {"matchLabels": {"kubernetes.io/metadata.name": "public-agents"}}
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
    check(set(bindings) == {"agent-platform:editor", "agent-platform:admin", MUSTER_READER_BINDING, f"{helm_sa}-agent-releases", migrate_sa},
          f"the bindings in {PUBLIC} are the editors', the admins', muster's Secret reader's, the Helm ServiceAccount's and migrate's, "
          f"nothing else ({sorted(bindings)})")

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

    # muster's Secret reader: muster reads the key a connector here names, as
    # the operator binds it in an organization namespace.
    reader = bindings.get(MUSTER_READER_BINDING)
    check(reader is not None and on_.find(c, "ClusterRole", "muster-secret-reader") is not None
          and reader["roleRef"] == {"apiGroup": RBAC, "kind": "ClusterRole", "name": "muster-secret-reader"}
          and reader["subjects"] == [{"kind": "ServiceAccount", "name": "muster", "namespace": muster_ns}],
          f"{MUSTER_READER_BINDING} in {PUBLIC} binds muster's ServiceAccount {muster_ns}/muster to the ClusterRole muster-secret-reader "
          f"the chart renders ({reader})")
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


def check_platform_names(chart, conn):
    """From the muster floor 5.78.0-rc.1 (6.0.0-rc.76 on the 6.x line), while muster
    serves public-agents and it is not muster's own namespace,
    muster's release gets platformNamespaces [public-agents]: the connectors there
    keep the names they had in muster's namespace (x_slack_<tool>); the chart's
    default range is at the floor. Below it and with the organizations off it gets
    none; an own muster.muster.platformNamespaces fails the render where it
    differs, or where the chart derives none (muster's chart below the floor has
    a closed schema)."""
    for what, extra, on, want in (
        ("muster >=5.78.0-rc.1 <6.0.0-0", MUSTER_NAMES_AT, True, [PUBLIC]),
        ("muster >=5.78.0 <6.0.0 with gitops.prereleases",
         ["--set", "components.muster.versionRange=>=5.78.0 <6.0.0", "--set", "gitops.prereleases=true"], True, [PUBLIC]),
        ("muster >=5.78.0-rc.1 <6.0.0-0 with its own matching platformNamespaces",
         [*MUSTER_NAMES_AT, "--set-json", f'muster.muster.platformNamespaces=["{PUBLIC}"]'], True, [PUBLIC]),
        ("the muster list floor >=5.75.0-rc.1 <6.0.0-0", MUSTER_AT, True, None),
        ("the default muster range (>=5.80.1 <6.0.0)", [], True, [PUBLIC]),
        ("muster >=5.68.0 <6.0.0", ["--set", "components.muster.versionRange=>=5.68.0 <6.0.0"], True, None),
        ("the organizations off at the platformNamespaces floor", MUSTER_NAMES_AT, False, None),
        # The 6.0.0 release candidates before giantswarm/muster#2142 refuse the key.
        ("muster >=6.0.0-rc.75 <7.0.0-0, before the 6.x floor", ["--set", "components.muster.versionRange=>=6.0.0-rc.75 <7.0.0-0"], True, None),
        ("muster >=6.0.0-rc.76 <7.0.0-0, the 6.x floor", ["--set", "components.muster.versionRange=>=6.0.0-rc.76 <7.0.0-0"], True, [PUBLIC]),
        # Every alternative of the range and its widened form meet their line's floor.
        ("muster >=5.78.0-rc.1 <6.0.0-0 || 6.0.0-rc.75", ["--set", "components.muster.versionRange=>=5.78.0-rc.1 <6.0.0-0 || 6.0.0-rc.75"], True, None),
        ("muster >=5.78.0-rc.1 <6.0.0-0 || >=6.0.0-rc.76 <7.0.0-0",
         ["--set", "components.muster.versionRange=>=5.78.0-rc.1 <6.0.0-0 || >=6.0.0-rc.76 <7.0.0-0"], True, [PUBLIC]),
        ("muster >=6.0.0 <7.0.0 with gitops.prereleases (6.0.0-0 admits rc.75)",
         ["--set", "components.muster.versionRange=>=6.0.0 <7.0.0", "--set", "gitops.prereleases=true"], True, None),
        ("muster >=6.0.0 <7.0.0", ["--set", "components.muster.versionRange=>=6.0.0 <7.0.0"], True, [PUBLIC]),
        # muster refuses its own namespace as a platform namespace.
        ("muster's own namespace public-agents at the floor", [*MUSTER_NAMES_AT, "--set", f"muster.muster.namespace={PUBLIC}"], True, None),
    ):
        m = on_.docs(on_.meta(chart, *(on_.ON if on else []), *SHAPE, *extra), f"meta, {what}")
        got = (values(m, "muster").get("muster") or {}).get("platformNamespaces")
        check(got == want, f"{what}: muster's release gets platformNamespaces {want} ({got})")
    for what, extra, needle in (
        ("an own platformNamespaces that names another namespace at the floor",
         [*MUSTER_NAMES_AT, "--set-json", 'muster.muster.platformNamespaces=["shared"]'],
         "differs from the one agentPlatformOrganizations.enabled derives"),
        ("an own platformNamespaces below the floor",
         [*MUSTER_AT, "--set-json", f'muster.muster.platformNamespaces=["{PUBLIC}"]'],
         "is set, but below muster 5.78.0-rc.1 on the 5.x line"),
        ("an own empty platformNamespaces at the floor",
         [*MUSTER_NAMES_AT, "--set-json", "muster.muster.platformNamespaces=[]"],
         "differs from the one agentPlatformOrganizations.enabled derives"),
        ("an own empty platformNamespaces below the floor",
         [*MUSTER_AT, "--set-json", "muster.muster.platformNamespaces=[]"],
         "is set, but below muster 5.78.0-rc.1 on the 5.x line"),
    ):
        r = on_.meta(chart, *on_.ON, *SHAPE, *extra)
        check(r.returncode != 0 and needle in r.stderr and "muster.muster.platformNamespaces" in r.stderr,
              f"{what}: the render fails naming muster.muster.platformNamespaces "
              f"({r.stderr.strip().splitlines()[-1:] if r.stderr else 'rendered'})")
    # The organizations off: the chart derives none, so an own value fails.
    for what, extra in (
        ("the organizations off, an own platformNamespaces at the floor", [*MUSTER_NAMES_AT, "--set-json", 'muster.muster.platformNamespaces=["shared"]']),
        ("the organizations off, an own empty platformNamespaces at the default range", ["--set-json", "muster.muster.platformNamespaces=[]"]),
    ):
        r = on_.meta(chart, *SHAPE, *extra)
        check(r.returncode != 0 and "agentPlatformOrganizations.enabled is off" in r.stderr and "muster.muster.platformNamespaces" in r.stderr,
              f"{what}: the render fails naming muster.muster.platformNamespaces "
              f"({r.stderr.strip().splitlines()[-1:] if r.stderr else 'rendered'})")


OWN_PUBLIC = ["--set-json", f'muster.muster.platformNamespaces=["{PUBLIC}"]']


def muster_semver(m):
    """The range muster's OCIRepository selects, the one components.yaml renders."""
    src = on_.find(m, "OCIRepository", on_.release(m, "muster")["chartRef"]["name"])
    return src["spec"]["ref"].get("semver") if src else None


def test_platform_names_read_the_rendered_range(chart):
    """The floor check reads the range muster's OCIRepository selects
    (agent-platform.componentRef), not an estimate of how gitops.prereleases
    widens it: where components.yaml keeps the range as written (an exact
    version, components.muster.prereleases: false, a semverFilter) a 6.x floor
    of 6.0.0 meets 6.0.0-rc.76, muster's release gets platformNamespaces
    [public-agents], and an own matching value renders."""
    pre = ["--set", "gitops.prereleases=true"]
    for what, extra, semver in (
        ("muster 6.0.0 with gitops.prereleases (an exact version stays as written)",
         [*pre, "--set", "components.muster.versionRange=6.0.0"], "6.0.0"),
        ("muster >=6.0.0 <7.0.0 with gitops.prereleases and components.muster.prereleases: false",
         [*pre, "--set", "components.muster.prereleases=false", "--set", "components.muster.versionRange=>=6.0.0 <7.0.0"], ">=6.0.0 <7.0.0"),
        ("muster >=6.0.0 <7.0.0 with gitops.prereleases and a semverFilter",
         [*pre, "--set", "components.muster.semverFilter=^v?6[.]", "--set", "components.muster.versionRange=>=6.0.0 <7.0.0"], ">=6.0.0 <7.0.0"),
    ):
        for own in ([], OWN_PUBLIC):
            label = f"{what}{', its own matching platformNamespaces' if own else ''}"
            m = on_.docs(on_.meta(chart, *on_.ON, *SHAPE, *extra, *own), f"meta, {label}")
            got = (values(m, "muster").get("muster") or {}).get("platformNamespaces")
            check(got == [PUBLIC], f"{label}: muster's release gets platformNamespaces {[PUBLIC]} ({got})")
            got = muster_semver(m)
            check(got == semver, f"{label}: muster's OCIRepository selects {semver!r}, the range the floor check read ({got!r})")


def test_platform_names_below_the_effective_floor(chart):
    """A range whose effective floor (as components.yaml renders it, widened by
    gitops.prereleases where it widens it) is below the muster floor of its line
    (5.78.0-rc.1, 6.0.0-rc.76) derives no platformNamespaces, and an own
    muster.muster.platformNamespaces fails the render naming the key."""
    for what, extra, semver in (
        ("muster >=6.0.0-rc.75 <7.0.0-0, before the 6.x floor",
         ["--set", "components.muster.versionRange=>=6.0.0-rc.75 <7.0.0-0"], ">=6.0.0-rc.75 <7.0.0-0"),
        ("muster >=6.0.0 <7.0.0 widened by gitops.prereleases to 6.0.0-0 (admits rc.75)",
         ["--set", "components.muster.versionRange=>=6.0.0 <7.0.0", "--set", "gitops.prereleases=true"], ">=6.0.0-0 <7.0.0-0"),
        ("muster >=5.77.0 <6.0.0 widened by gitops.prereleases",
         ["--set", "components.muster.versionRange=>=5.77.0 <6.0.0", "--set", "gitops.prereleases=true"], ">=5.77.0-0 <6.0.0-0"),
    ):
        m = on_.docs(on_.meta(chart, *on_.ON, *SHAPE, *extra), f"meta, {what}")
        got = (values(m, "muster").get("muster") or {}).get("platformNamespaces")
        check(got is None, f"{what}: muster's release gets no platformNamespaces ({got})")
        got = muster_semver(m)
        check(got == semver, f"{what}: muster's OCIRepository selects {semver!r}, the range the floor check read ({got!r})")
        r = on_.meta(chart, *on_.ON, *SHAPE, *extra, *OWN_PUBLIC)
        check(r.returncode != 0 and "is set, but below muster 5.78.0-rc.1 on the 5.x line or 6.0.0-rc.76 on the 6.x line" in r.stderr
              and "muster.muster.platformNamespaces" in r.stderr and f'selects as "{semver}"' in r.stderr,
              f"{what}, its own platformNamespaces: the render fails naming muster.muster.platformNamespaces and the selected range {semver!r} "
              f"({r.stderr.strip().splitlines()[-1:] if r.stderr else 'rendered'})")


def check_muster_serves(chart, conn):
    """One condition (agent-platform.muster.servesPlatformPublic): from the muster
    floor 5.75.0-rc.1 muster serves public-agents beside the organization
    namespaces, and with the change-over its own namespace closes to the platform
    team in the same render: mcpserver-editor without tenants.platformTeam, which
    stays in workflow-editor and agent-platform:admin of public-agents."""
    own = [{"apiGroup": RBAC, "kind": "Group", "name": "connector-admins"}, {"kind": "ServiceAccount", "name": "connector-bot"}]
    own_set = ["--set-json", f"muster.rbac.mcpServerEditor.subjects={json.dumps(own)}"]
    own_ids = {("Group", "connector-admins", ""), ("ServiceAccount", "connector-bot", "agent-platform")}
    team = {("Group", "customer:platform", ""), ("Group", "platform-admins", ""), ("ServiceAccount", "builder", "agent-platform")}
    for what, extra, serves, closed in (
        ("the default muster range, the change-over on", OVER, True, True),
        ("muster >=5.68.0 <6.0.0, the change-over on", ["--set", "components.muster.versionRange=>=5.68.0 <6.0.0", *OVER], False, False),
        ("muster >=5.75.0-rc.1 <6.0.0-0", MUSTER_AT, True, False),
        ("muster >=5.75.0-rc.1 <6.0.0-0, the change-over on", [*MUSTER_AT, *OVER], True, True),
        ("muster >=5.75.0 <6.0.0 with gitops.prereleases, the change-over on",
         ["--set", "components.muster.versionRange=>=5.75.0 <6.0.0", "--set", "gitops.prereleases=true", *OVER], True, True),
    ):
        m, c = renders(chart, conn, *own_set, *extra)
        mv = values(m, "muster")
        got = (mv["muster"].get("mcpServerNamespaceSelector"), mv["muster"].get("mcpServerNamespaceSelectors"))
        check(got == ((None, [ORG_SELECTOR, PUBLIC_SELECTOR]) if serves else (ORG_SELECTOR, None)),
              f"{what}: muster serves the organization namespaces{' and ' + PUBLIC + ', by a list' if serves else ' alone, by the single selector'} ({got})")
        editors = identities(mv["rbac"]["mcpServerEditor"]["subjects"], "agent-platform")
        check(editors == (own_ids if closed else own_ids | team),
              f"{what}: muster's mcpserver-editor binds {'its own subjects alone' if closed else 'its own subjects and tenants.platformTeam'} ({editors})")
        workflow = identities(mv["rbac"]["workflowEditor"]["subjects"], "agent-platform")
        check(team <= workflow, f"{what}: muster's workflow-editor binds tenants.platformTeam ({workflow})")
        bindings = in_ns(c, "RoleBinding", PUBLIC)
        admins = identities((bindings.get("agent-platform:admin") or {}).get("subjects") or [], PUBLIC)
        check(admins == own_ids | team, f"{what}: agent-platform:admin in {PUBLIC} binds muster's own connector admins and tenants.platformTeam ({admins})")
        check(MUSTER_READER_BINDING in bindings and on_.find(c, "ClusterRole", "muster-secret-reader") is not None,
              f"{what}: muster-secret-reader renders, and {MUSTER_READER_BINDING} in {PUBLIC}")

    # The guard: muster's own mcpserver-editor subjects name a subject of the
    # team, as an RBAC identity, once the namespace closes to it; SHAPE's own
    # list repeats the team's customer:platform.
    group = '{"apiGroup":"rbac.authorization.k8s.io","kind":"Group","name":"customer:platform"}'
    for what, extra, needle in (
        ("SHAPE's connector admins, which repeat the team's group", [], group),
        ("the team's ServiceAccount builder, with muster's namespace written out",
         ["--set-json", 'muster.rbac.mcpServerEditor.subjects=[{"kind":"ServiceAccount","name":"builder","namespace":"agent-platform"}]'],
         '{"kind":"ServiceAccount","name":"builder","namespace":"agent-platform"}'),
        # The platform tenant binds the team's builder in the kagent namespace.
        ("the team's ServiceAccount builder of the kagent namespace",
         ["--set-json", 'muster.rbac.mcpServerEditor.subjects=[{"kind":"ServiceAccount","name":"builder","namespace":"kagent"}]'],
         '{"kind":"ServiceAccount","name":"builder","namespace":"kagent"}'),
        # RBAC grants a ServiceAccount and the User of its name alike.
        ("the User name of the team's ServiceAccount builder",
         ["--set-json", 'muster.rbac.mcpServerEditor.subjects=[{"kind":"User","name":"system:serviceaccount:agent-platform:builder"}]'],
         '{"kind":"User","name":"system:serviceaccount:agent-platform:builder"}'),
    ):
        r = on_.meta(chart, *on_.ON, *SHAPE, *MUSTER_AT, *OVER, *extra)
        check(r.returncode != 0 and f"muster.rbac.mcpServerEditor.subjects names {needle}, a subject of tenants.platformTeam" in r.stderr
              and "Remove it from muster.rbac.mcpServerEditor.subjects" in r.stderr,
              f"the change-over at the muster floor with {what}: the render fails naming the subject and what to change "
              f"({r.stderr.strip().splitlines()[-1:] if r.stderr else 'rendered'})")
    for what, extra in (
        ("a ServiceAccount builder of another namespace",
         ["--set-json", 'muster.rbac.mcpServerEditor.subjects=[{"kind":"ServiceAccount","name":"builder","namespace":"ci"}]', *MUSTER_AT, *OVER]),
        ("SHAPE's connector admins below the muster floor (gazelle's shape)", ["--set", "components.muster.versionRange=>=5.68.0 <6.0.0", *OVER]),
        ("SHAPE's connector admins at the muster floor without the change-over", MUSTER_AT),
    ):
        r = on_.meta(chart, *on_.ON, *SHAPE, *extra)
        check(r.returncode == 0, f"{what}: the render passes ({r.stderr.strip().splitlines()[-1:] if r.stderr else 'rendered'})")

    # The organizations off at the floor: muster serves its own namespace alone,
    # and nothing closes it (the change-over needs the organizations).
    m = on_.docs(on_.meta(chart, *SHAPE, *MUSTER_AT), "meta, the organizations off at the muster floor")
    mv = values(m, "muster")
    got = (mv.get("muster", {}).get("mcpServerNamespaceSelector"), mv.get("muster", {}).get("mcpServerNamespaceSelectors"))
    editors = identities(mv["rbac"]["mcpServerEditor"]["subjects"], "agent-platform")
    check(got == (None, None) and team <= editors,
          f"the organizations off at the muster floor: no selector key for muster ({got}), and mcpserver-editor binds tenants.platformTeam ({editors})")

    # muster-secret-reader in public-agents exactly while the ClusterRole renders:
    # both come from the derived agentPlatformOrganizations.musterSecretReader.
    # muster off, the meta chart derives no such entry. (The connectivity chart
    # does not render with muster off in this shape: its edge Gateway fronts muster.)
    off = on_.docs(on_.meta(chart, *on_.ON, *SHAPE, "--set", "components.muster.enabled=false"), "meta, muster off")
    handed = (on_.release(off, "agent-platform-connectivity")["values"].get("agentPlatformOrganizations") or {}).get("musterSecretReader")
    check(handed is None, f"muster off: the connectivity release gets no agentPlatformOrganizations.musterSecretReader ({handed})")
    m = on_.docs(on_.meta(chart, *on_.ON, *SHAPE), "meta, the organizations on")
    on_.release(m, "agent-platform-connectivity")["values"]["agentPlatformOrganizations"].pop("musterSecretReader", None)
    c = on_.connectivity_of(conn, m, "without agentPlatformOrganizations.musterSecretReader")
    check(on_.find(c, "ClusterRole", "muster-secret-reader") is None and MUSTER_READER_BINDING not in in_ns(c, "RoleBinding", PUBLIC),
          f"without agentPlatformOrganizations.musterSecretReader: neither the ClusterRole muster-secret-reader nor {MUSTER_READER_BINDING} in {PUBLIC}")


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
    check_muster_serves(chart, conn)
    check_platform_names(chart, conn)
    test_platform_names_read_the_rendered_range(chart)
    test_platform_names_below_the_effective_floor(chart)
    failed = [w for ok, w in results if not ok]
    print(f"{len(results) - len(failed)}/{len(results)} checks as expected")
    if failed:
        sys.exit("FAIL: " + "; ".join(failed))


if __name__ == "__main__":
    main()
