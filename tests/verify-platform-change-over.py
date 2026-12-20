#!/usr/bin/env python3
"""Assert the change-over to the platform public namespace public-agents
(platformPublicNamespace.changeOver, giantswarm/giantswarm#39703, epic
giantswarm/giantswarm#39639).

With agentPlatformOrganizations.enabled and platformPublicNamespace.changeOver
true the meta chart is rendered, then the connectivity chart with the values
that render hands its release (agent-manager, model-manager, klaus-gateway,
the portal and the default agent on, kagent.remoteMcpServers set,
kagent.substrateWorkerPool.replicas 4). The two renders must say:

- the default agent's release installs into public-agents (target and
  storage namespace: helm-controller uninstalls the one in the kagent
  namespace);
- agent-manager's kagent.namespace is public-agents, its managed namespaces
  add neither public-agents nor the kagent namespace, and its tool approval
  entry of the default agent names public-agents (platformReleases, and
  platformAgents with a remote target); agent-manager migrate's
  KAGENT_NAMESPACE is public-agents, its CronJob stays in the kagent
  namespace;
- kagent's authorization.includeNamespaces and the controller-extensions'
  includeNamespaces (extensions.yaml) are public-agents alone;
- klaus-gateway's a2a.namespace is public-agents and its derived
  a2a.defaultAgent public-agents/default-agent; with an own bare defaultAgent
  the namespace is derived all the same;
- the portal's meta agents are <installation>/public-agents/default-agent;
- model-manager's kagent.namespace is public-agents;
- with workspaces on, workspace-manager's workspaces.namespace and
  grant.agentNamespace are public-agents, and its kagent.namespace (the
  controller's) stays the kagent namespace;
- the workers' PodDisruptionBudget and the RemoteMCPServers of
  kagent.remoteMcpServers are in public-agents and not in the kagent
  namespace;
- agent-platform:everyone binds tenants.platform.users to
  agent-platform:platform-user in public-agents, as the RBAC identities of
  the kagent namespace's binding before (a ServiceAccount without a
  namespace the kagent namespace's), each subject once; in the kagent
  namespace no RoleBinding names a subject but a ServiceAccount;
- the default agent installs into the shared place whatever its entry's
  inKagentNamespace and targetNamespace say: with inKagentNamespace: false (the earlier way to place it elsewhere), with
  and without a targetNamespace of its own, its release (target and storage
  namespace), klaus-gateway's derived a2a.defaultAgent, agent-manager's tool
  approval entry of it and the portal's meta agents all name the kagent
  namespace without the change-over and public-agents with it; its
  inPlatformNamespace false, or removed with null, with and without a
  targetNamespace, fails the render naming the key, with and without the
  change-over, also with the default agent off;
- the kagent release's substrateWorkerPool.replicas is 0, with
  kagent.substrateWorkerPool.replicas 4 set (4 without the change-over);
- the guards follow the shared place: the connectivity chart refuses
  agent-manager.kagent.namespace and model-manager.kagent.namespace other
  than public-agents, the meta chart workspace-manager.workspaces.namespace
  other than public-agents, and an own agent-manager.kagent.namespace,
  klausGateway.a2a.namespace and workspace-manager.grant.agentNamespace that
  differ; the change-over is refused with the organizations off and with an
  agent-platform-operator floor below 0.7.0-rc.2; a manager that is off is not
  checked;
- platformPublicNamespace.changeOver is false by default in both charts, and
  without it the connectivity release gets no platformPublicNamespace (its
  values stay those of slice 2, verify-platform-public-namespace's);
- every place of the two charts' templates that names the kagent namespace
  itself is the shared-place helper (agent-platform.platformNamespace) or a
  listed reference to the kagent components or the curated sources
  (COMPONENTS), as often as listed; an unlisted one fails, which a copy of the
  connectivity chart with one more template proves;
- rendered with the change-over and the kagent namespace under a name of its
  own (kagent-runtime), every template whose objects name that namespace
  reaches a listed place: it is one, or includes a listed define, directly or
  through other defines. A copy of the connectivity chart with a template
  that names it by an expression the reference scan does not read fails
  there.

The places are listed by reference (template and the define it sits in), as
a render shows a namespace's name, not which template expression named it,
and the meta chart names every value in one helper file; the render leg finds
a template that names the namespace some other way. Needs PyYAML. HELM selects
the binary.

Usage: verify-platform-change-over.py META_CHART CONNECTIVITY_CHART
"""

import copy
import importlib.util
import json
import os
import re
import shutil
import sys
import tempfile

import yaml

HERE = os.path.dirname(os.path.abspath(__file__))


def _load(name, file):
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, file))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


on_ = _load("operator_names", "verify-operator-names.py")
ppn = _load("platform_public_namespace", "verify-platform-public-namespace.py")

PUBLIC = ppn.PUBLIC
RBAC = ppn.RBAC
# The change-over at the chart's default muster range, which closes muster's
# namespace to tenants.platformTeam: muster's own connector admins name no
# subject of the team (ppn.SHAPE's repeat its group, which the render refuses
# then), as UPGRADE.md asks of an installation.
OVER = ["--set", "platformPublicNamespace.changeOver=true",
        "--set-json", f"muster.rbac.mcpServerEditor.subjects={json.dumps([s for s in ppn.CONNECTOR_ADMINS if s not in ppn.TEAM])}"]
# tenants.platform.users with a ServiceAccount that names no namespace and a
# duplicate: the everyone binding's subjects are the same RBAC identities as
# the kagent namespace's binding gave them, each once.
USERS = [{"apiGroup": RBAC, "kind": "Group", "name": "customer:everyone"}, {"kind": "ServiceAccount", "name": "portal"},
         {"apiGroup": RBAC, "kind": "Group", "name": "customer:everyone"}]
SHAPE = ["--set", "components.backstage.enabled=true", "--set-json", f"tenants.platform.users={json.dumps(USERS)}",
         "--set-json", 'kagent.remoteMcpServers=[{"name":"docs","url":"https://docs.example.com/mcp","tokenSecret":"docs-token"}]',
         "--set", "kagent.substrateWorkerPool.replicas=4"]
WORKSPACES = ["-f", os.path.join(HERE, "fixtures", "workspaces-values.yaml"),
              "-f", os.path.join(HERE, "fixtures", "workspaces-agents-values.yaml")]
ROLES = ("generalInformation", "agentManagement", "workflowManagement", "platformOperations", "skillEvaluation", "skillCreation")

# How a template names the kagent namespace itself: its value, or the meta
# chart's helper of it. Comments are not read.
KAGENT_NS = re.compile(r'Values\.kagent\.namespaceOverride|"namespaceOverride" "" \(\.Values\.kagent|include "agent-platform\.kagent\.namespace"')
DEFINE = re.compile(r'\{\{-?\s*define\s+"([^"]+)"')
INCLUDE = re.compile(r'(?:include|template)\s+"([^"]+)"')
COMMENT = re.compile(r"\{\{-?\s*/\*.*?\*/\s*-?\}\}", re.S)
# The render leg: the kagent namespace under a name of its own, which no other
# value of the render carries, and the managers' blocks that must name it
# before the change-over (their default is kagent).
RUNTIME = "kagent-runtime"
RUNTIME_SET = ["--set", f"kagent.namespaceOverride={RUNTIME}", "--set", f"agent-manager.kagent.namespace={RUNTIME}",
               "--set", f"model-manager.kagent.namespace={RUNTIME}"]
NAMES_RUNTIME = re.compile(rf"(?<![-\w]){RUNTIME}(?![-\w])")
SOURCE = re.compile(r"^# Source: ([^/\n]+)/(templates/\S+)", re.M)
META, CONN = "agent-platform", "agent-platform-connectivity"
# The shared place: the one helper of each chart, which names the kagent
# namespace until the change-over.
SHARED = {(META, "templates/_helpers.tpl", "agent-platform.platformNamespace"),
          (CONN, "templates/organizations/_helpers.tpl", "agent-platform.platformNamespace")}
# The places that name the kagent namespace for what stays there after the
# change-over: the kagent components, the curated sources (the Harnesses, the
# WorkerPool and its workers' policies), the platform's own ServiceAccounts,
# and the policies that hold the namespace itself. (chart, template, define):
# why.
COMPONENTS = {
    (META, "templates/_helpers.tpl", "agent-platform.kagent.namespace"): (1, "the kagent namespace itself"),
    (META, "templates/_helpers.tpl", "agent-platform.kagent.hookNamespace"): (1, "the hook that creates the kagent namespace"),
    (META, "templates/_helpers.tpl", "agent-platform.kagentControllerTarget"): (1, "the kagent controller"),
    (META, "templates/_helpers.tpl", "agent-platform.kagent.controllerAddress"): (1, "the kagent controller"),
    (META, "templates/_helpers.tpl", "agent-platform.validateKagentLineCrossing"): (1, "the kagent controller's Deployment"),
    (META, "templates/_helpers.tpl", "agent-platform.muster.namespace"): (1, "components.muster.inKagentNamespace"),
    (META, "templates/_helpers.tpl", "agent-platform.klausGateway.namespace"): (1, "components.klaus-gateway.inKagentNamespace"),
    (META, "templates/_helpers.tpl", "agent-platform.componentNamespace"): (1, "components.<name>.inKagentNamespace"),
    (META, "templates/_helpers.tpl", "agent-platform.validateOrganizations"): (1, "components.substrate.inKagentNamespace"),
    (META, "templates/components.yaml", ""): (2, "components.<name>.inKagentNamespace"),
    (META, "templates/_helpers.tpl", "agent-platform.operator.derived"): (1, "the operator's curated sources (platformNamespace)"),
    (META, "templates/_helpers.tpl", "agent-platform.operator.everyone"): (1, "the namespace of a ServiceAccount subject that names none"),
    (META, "templates/_helpers.tpl", "agent-platform.validateMusterConnectorAdmins"): (1, "the namespace of a ServiceAccount subject of the team that names none"),
    (META, "templates/_helpers.tpl", "agent-platform.changeOver.kagentNamespace"): (1, "a manager block's default before the change-over"),
    (META, "templates/_helpers.tpl", "agent-platform.componentDerivedValues"): (4, "workspace-manager's kagent controller, the atenet router's admitted kagent controller, kagent-crds' CR backup Secrets beside the controller, Substrate's bootstrap owner (the kagent controller's pod identity)"),
    (CONN, "templates/namespace.yaml", ""): (2, "the kagent namespace itself"),
    (CONN, "templates/kagent/controller-route.yaml", ""): (1, "the kagent controller"),
    (CONN, "templates/kagent/controller-vpa.yaml", ""): (1, "the kagent controller"),
    (CONN, "templates/kagent/controller-authorization.yaml", ""): (1, "the kagent controller's ServiceAccount"),
    (CONN, "templates/kagent/controller-extensions.yaml", ""): (1, "the kagent controller's extensions.yaml"),
    (CONN, "templates/kagent/_chatgpt.tpl", "agent-platform.kagent.chatgptLogin"): (1, "the Agents the refs hook points at the ChatGPT EgressPolicy"),
    (CONN, "templates/kagent/egresspolicies.yaml", ""): (1, "the platform's EgressPolicies, curated sources agent-platform-operator copies; the namespace prefixes a credentialProvider's path"),
    (CONN, "templates/kagent/netpol.yaml", ""): (1, "the kagent controller and UI"),
    (CONN, "templates/kagent/ui-backendtrafficpolicy.yaml", ""): (1, "the kagent UI"),
    (CONN, "templates/kagent/ui-httproute.yaml", ""): (1, "the kagent UI"),
    (CONN, "templates/_helpers.tpl", "agent-platform.edgeRouteNamespaces"): (1, "the kagent UI route on the edge's HTTPS listener"),
    (CONN, "templates/kagent/validate.yaml", ""): (1, "the kagent controller's database"),
    (CONN, "templates/kagent/migrate-cronjob.yaml", ""): (1, "agent-manager migrate's CronJob and start hook"),
    (CONN, "templates/kagent/migrate-networkpolicy-cilium.yaml", ""): (1, "agent-manager migrate's pod"),
    (CONN, "templates/kagent/migrate-networkpolicy-kubernetes.yaml", ""): (1, "agent-manager migrate's pod"),
    (CONN, "templates/kagent/migrate-rbac.yaml", ""): (1, "agent-manager migrate's ServiceAccount"),
    (CONN, "templates/organizations/migrate-scope.yaml", ""): (1, "agent-manager migrate's writes"),
    (CONN, "templates/klausgateway/netpol.yaml", ""): (1, "the kagent controller"),
    (CONN, "templates/organization-erasure/netpol.yaml", ""): (1, "the kagent controller"),
    (CONN, "templates/workspace-manager/_helpers.tpl", "agent-platform.workspaceManager.kagentNamespace"): (1, "the kagent controller"),
    (CONN, "templates/substrate/netpol.yaml", ""): (1, "the curated WorkerPool's workers"),
    (CONN, "templates/substrate/policy-exceptions.yaml", ""): (1, "the curated WorkerPool's workers"),
    (CONN, "templates/substrate/policy-exceptions-cel.yaml", ""): (1, "the curated WorkerPool's workers"),
    (CONN, "templates/substrate/tenant-workers-admission.yaml", ""): (1, "the curated WorkerPool's workers"),
    (CONN, "templates/organizations/platform-public-namespace.yaml", ""): (1, "the namespace of a ServiceAccount subject that names none"),
    (CONN, "templates/organizations/_helpers.tpl", "agent-platform.organizations.everyone"): (1, "the namespace of a ServiceAccount subject that names none"),
    (CONN, "templates/organizations/_helpers.tpl", "agent-platform.platformNamespaces"): (1, "the HelmRelease lock and the credential-reference rule hold it"),
    (CONN, "templates/tenants/platform-helmreleases.yaml", ""): (1, "kagent's own release in it"),
    (CONN, "templates/tenants/_helpers.tpl", "agent-platform.orgNamespaces.selector"): (1, "the organizations' policies leave it out"),
    (CONN, "templates/llm/modelconfig-policy.yaml", ""): (1, "the LLM routing holds it"),
    (CONN, "templates/agent-manager/_helpers.tpl", "agent-platform.agentManager.credentialApiNamespace"): (1, "agent-manager's credential-api bindings and the impersonated Secret writes' policy without the organizations, which have no change-over"),
}

results = []


def check(cond, what):
    results.append((bool(cond), what))
    print(("ok:  " if cond else "FAIL:"), what)


def values(m, name):
    return on_.release(m, name)["values"]


def refused(r, needle, what):
    check(r.returncode != 0 and needle in r.stderr, f"{what} ({(r.stderr.strip().splitlines() or ['rendered'])[0][:200]})")


def connectivity_run(conn, m, set_path=None, value=None):
    """The connectivity render of the values the meta render hands its release, with one value changed when set_path is given."""
    hr = copy.deepcopy(on_.release(m, "agent-platform-connectivity"))
    if set_path:
        node = hr["values"]
        *parents, leaf = set_path.split(".")
        for key in parents:
            node = node.setdefault(key, {})
        node[leaf] = value
    with tempfile.NamedTemporaryFile("w", suffix=".yaml", delete=False) as f:
        yaml.safe_dump(hr["values"], f)
    try:
        return on_.run([on_.HELM, "template", "agent-platform-connectivity", conn, "-n", hr["targetNamespace"],
                        "-f", f"{conn}/ci/ci-values.yaml", "-f", f.name,
                        "--set", "global.identity.clientId=ci", "--set", "global.identity.existingSecret=ci",
                        "--set", "gatewayApi.gateway.create=true", "--set", "gatewayApi.gateway.tls.secretName=ci",
                        "--api-versions", "kyverno.io/v2/PolicyException", *on_.MAP_API])
    finally:
        os.unlink(f.name)


def meta_agents(c):
    cm = on_.find(c, "ConfigMap", "agent-platform-backstage-app-config")
    return yaml.safe_load(cm["data"]["app-config.agent-platform.yaml"])["agentPlatform"].get("metaAgents") if cm else None


def check_meta(m, m_off, kagent_ns):
    da = on_.release(m, "default-agent")
    check(da is not None and da["targetNamespace"] == PUBLIC and da.get("storageNamespace") == PUBLIC,
          f"the default agent's release installs into {PUBLIC} ({da and (da['targetNamespace'], da.get('storageNamespace'))})")
    off = on_.release(m_off, "default-agent")
    check(off["targetNamespace"] == kagent_ns, f"without the change-over it installs into {kagent_ns} ({off['targetNamespace']})")

    am = values(m, "agent-manager")
    check(am["kagent"]["namespace"] == PUBLIC, f"agent-manager's kagent.namespace is {PUBLIC} ({am['kagent']['namespace']})")
    extra = am["kagent"].get("additionalNamespaces") or []
    check(PUBLIC not in extra and kagent_ns not in extra, f"agent-manager manages no namespace besides it ({extra})")
    releases = am["muster"]["toolApproval"].get("platformReleases") or []
    check(releases and all(r["agent"]["namespace"] == PUBLIC for r in releases),
          f"agent-manager's tool approval entry of the default agent names {PUBLIC} ({releases})")

    extensions = ((values(m, "agent-platform-connectivity").get("kagent") or {}).get("controller") or {}).get("extensionsConfig") or {}
    include = extensions.get("includeNamespaces")
    check(include == [PUBLIC], f"the extensions binary's includeNamespaces is {PUBLIC} alone ({include})")

    kg = values(m, "klaus-gateway")["a2a"]
    check((kg.get("namespace"), kg.get("defaultAgent")) == (PUBLIC, f"{PUBLIC}/default-agent"),
          f"klaus-gateway's a2a.namespace is {PUBLIC} and its derived a2a.defaultAgent {PUBLIC}/default-agent ({kg})")
    check("namespace" not in values(m_off, "klaus-gateway")["a2a"], "without the change-over a2a.namespace is the chart's own")

    check(values(m, "model-manager")["kagent"]["namespace"] == PUBLIC, f"model-manager's kagent.namespace is {PUBLIC}")

    pool = (values(m, "kagent")["substrateWorkerPool"].get("replicas"), values(m_off, "kagent")["substrateWorkerPool"].get("replicas"))
    check(pool == (0, 4), f"with kagent.substrateWorkerPool.replicas 4 the kagent namespace's pool runs 0 workers, 4 without the change-over ({pool})")

    conn = values(m, "agent-platform-connectivity")
    got = (conn.get("platformPublicNamespace"), conn["agent-manager"]["kagent"]["namespace"], conn["model-manager"]["kagent"]["namespace"])
    check(got == ({"changeOver": True}, PUBLIC, PUBLIC),
          f"the connectivity release gets platformPublicNamespace.changeOver and the managers' kagent.namespace as their releases do ({got})")
    check("platformPublicNamespace" not in values(m_off, "agent-platform-connectivity"),
          "without the change-over the connectivity release gets no platformPublicNamespace")


def check_connectivity(c, c_off, kagent_ns):
    bindings = ppn.in_ns(c, "RoleBinding", PUBLIC)
    everyone = bindings.get("agent-platform:everyone")
    subjects = (everyone or {}).get("subjects") or []
    want = ppn.identities(USERS, kagent_ns)
    check(everyone is not None and everyone["roleRef"] == {"apiGroup": RBAC, "kind": "ClusterRole", "name": "agent-platform:platform-user"}
          and ppn.identities(subjects, PUBLIC) == want and len(subjects) == len(want),
          f"agent-platform:everyone binds tenants.platform.users to agent-platform:platform-user in {PUBLIC}, each once, "
          f"a ServiceAccount without a namespace the kagent namespace's ({subjects})")
    before = ppn.in_ns(c_off, "RoleBinding", kagent_ns).get("agent-platform:platform-user")
    check(before is not None and ppn.identities(before["subjects"], kagent_ns) == ppn.identities(subjects, PUBLIC),
          "its subjects are the RBAC identities of the kagent namespace's agent-platform:platform-user before the change-over")
    check("agent-platform:editor" in bindings, f"agent-platform:editor stays in {PUBLIC}")
    people = sorted(n for n, b in ppn.in_ns(c, "RoleBinding", kagent_ns).items()
                    if any(s["kind"] != "ServiceAccount" for s in b.get("subjects") or []))
    check(not people, f"the kagent namespace keeps no binding for people ({people})")

    pool = on_.find(c, "PodDisruptionBudget", "kagent-default")
    check(pool is not None and pool["metadata"]["namespace"] == PUBLIC, f"the workers' PodDisruptionBudget is in {PUBLIC}")
    servers = [d["metadata"]["namespace"] for d in c if d.get("kind") == "RemoteMCPServer" and d["metadata"]["name"] == "docs"]
    check(servers == [PUBLIC], f"kagent.remoteMcpServers render in {PUBLIC} ({servers})")

    migrate = next(d for d in c if d.get("kind") == "CronJob" and d["metadata"]["name"].endswith("agent-manager-migrate"))
    env = {e["name"]: e.get("value") for e in migrate["spec"]["jobTemplate"]["spec"]["template"]["spec"]["containers"][0].get("env", [])}
    check(env.get("KAGENT_NAMESPACE") == PUBLIC and PUBLIC not in (env.get("AGENT_MANAGER_MANAGED_NAMESPACES") or "").split(","),
          f"agent-manager migrate's default namespace is {PUBLIC}, not a further managed one "
          f"({env.get('KAGENT_NAMESPACE')}, {env.get('AGENT_MANAGER_MANAGED_NAMESPACES')})")
    check(migrate["metadata"]["namespace"] == kagent_ns, f"agent-manager migrate's CronJob stays in {kagent_ns}")

    agents, before = meta_agents(c), meta_agents(c_off)
    installation = next(iter((before or {}).values()), "").split("/")[0]
    check(installation and agents == {r: f"{installation}/{PUBLIC}/default-agent" for r in ROLES},
          f"the portal's meta agents are {installation}/{PUBLIC}/default-agent ({agents})")


def check_workspaces(chart, conn, kagent_ns):
    m, _ = ppn.renders(chart, conn, *OVER, *WORKSPACES)
    wm = values(m, "workspace-manager")
    got = (wm["workspaces"]["namespace"], wm["grant"].get("agentNamespace"), wm["kagent"]["namespace"], bool(wm["grant"].get("signingKey")))
    check(got == (PUBLIC, PUBLIC, kagent_ns, True),
          f"workspace-manager's workspaces.namespace and grant.agentNamespace are {PUBLIC}, its kagent controller's namespace {kagent_ns} ({got})")
    off = values(ppn.renders(chart, conn, *WORKSPACES)[0], "workspace-manager")
    check((off["workspaces"]["namespace"], "agentNamespace" in off["grant"]) == (kagent_ns, False),
          f"without the change-over the workspaces are in {kagent_ns} and grant.agentNamespace is the chart's own")
    refused(on_.meta(chart, *on_.ON, *ppn.SHAPE, *OVER, *WORKSPACES, "--set", f"workspace-manager.workspaces.namespace={kagent_ns}"),
            f"workspace-manager.workspaces.namespace ({kagent_ns}) differs from the platform's namespace ({PUBLIC})",
            "the meta chart's guard of workspace-manager.workspaces.namespace follows the shared place")
    refused(on_.meta(chart, *on_.ON, *ppn.SHAPE, *OVER, *WORKSPACES, "--set", "workspace-manager.grant.agentNamespace=kagent"),
            "workspace-manager.grant.agentNamespace (kagent) differs", "an own grant.agentNamespace that differs is refused")


def check_no_own_placement(chart, conn, kagent_ns):
    """The default agent's entry cannot place it elsewhere: inKagentNamespace: false (the earlier way), with and
    without a targetNamespace of its own, moves neither its release nor what names it; inPlatformNamespace other
    than true (false, or removed with null), with and without a targetNamespace, also with the default agent off, fails
    the render naming the key."""
    no_kagent = ["--set", "components.default-agent.inKagentNamespace=false"]
    own_ns = ["--set", "components.default-agent.targetNamespace=agents-own"]
    for what, over, want in (("without the change-over", [], kagent_ns), ("with the change-over", OVER, PUBLIC)):
        for entry, own in (("inKagentNamespace: false", no_kagent),
                           ("inKagentNamespace: false and a targetNamespace", [*no_kagent, *own_ns])):
            m, c = ppn.renders(chart, conn, *over, *SHAPE, *own)
            da = on_.release(m, "default-agent")
            got = {"release": {da["targetNamespace"]}, "storage": {da.get("storageNamespace")},
                   "a2a.defaultAgent": {values(m, "klaus-gateway")["a2a"]["defaultAgent"].split("/")[0]},
                   "tool approval": {r["agent"]["namespace"] for r in values(m, "agent-manager")["muster"]["toolApproval"]["platformReleases"]},
                   "meta agents": {a.split("/")[1] for a in (meta_agents(c) or {}).values()}}
            check(all(v == {want} for v in got.values()), f"with {entry}, {what}, the default agent and every reference to it are in {want} ({got})")
        for entry, own in (("inPlatformNamespace: false", ["--set", "components.default-agent.inPlatformNamespace=false"]),
                           ("inPlatformNamespace: false and a targetNamespace", ["--set", "components.default-agent.inPlatformNamespace=false", *own_ns]),
                           ("inPlatformNamespace: null and a targetNamespace", ["--set", "components.default-agent.inPlatformNamespace=null", *own_ns]),
                           ("inPlatformNamespace: null and the default agent off", ["--set", "components.default-agent.inPlatformNamespace=null",
                                                                                     "--set", "components.default-agent.enabled=false"])):
            refused(on_.meta(chart, *on_.ON, *ppn.SHAPE, *SHAPE, *over, *own),
                    "components.default-agent.inPlatformNamespace must be true: the default agent always lives in the platform namespace",
                    f"with {entry}, {what}, the render fails naming components.default-agent.inPlatformNamespace")


def check_remote_target(chart):
    """With a remote target agent-manager gets the default agent's approval values (platformAgents), not its release."""
    target = ["--set", "components.flux.enabled=false", "--set", "gitops.target.kubeConfig.secretRef.name=wc1-kubeconfig",
              "--set", "gitops.target.name=wc1", "--set", "gitops.namespace=flux-giantswarm"]
    m = on_.docs(on_.meta(chart, *on_.ON, *ppn.SHAPE, *OVER, *target), "meta (remote target)")
    agents = on_.release(m, "wc1-agent-manager")["values"]["muster"]["toolApproval"].get("platformAgents") or []
    check(agents and all(a["namespace"] == PUBLIC for a in agents),
          f"with a remote target agent-manager's platformAgents entry of the default agent names {PUBLIC} ({[a['namespace'] for a in agents]})")


def check_guards(chart, conn, m):
    refused(connectivity_run(conn, m, "agent-manager.kagent.namespace", "kagent"),
            f"agent-manager.kagent.namespace (kagent) must equal the platform public namespace ({PUBLIC})",
            "the connectivity chart's guard of agent-manager.kagent.namespace follows the shared place")
    refused(connectivity_run(conn, m, "model-manager.kagent.namespace", "kagent"),
            f"model-manager.kagent.namespace (kagent) must equal the platform public namespace ({PUBLIC})",
            "the connectivity chart's guard of model-manager.kagent.namespace follows the shared place")
    refused(on_.meta(chart, *OVER), "platformPublicNamespace.changeOver needs agentPlatformOrganizations.enabled",
            "the change-over is refused with the organizations off")
    refused(on_.meta(chart, *on_.ON, *ppn.SHAPE, *OVER, "--set", "components.agent-platform-operator.versionRange=>=0.7.0-rc.1 <0.8.0"),
            "platformPublicNamespace.changeOver needs agent-platform-operator 0.7.0-rc.2",
            "the change-over is refused with an operator floor below 0.7.0-rc.2")
    refused(on_.meta(chart, *on_.ON, *ppn.SHAPE, *OVER, "--set", "agent-manager.kagent.namespace=elsewhere"),
            "agent-manager.kagent.namespace (elsewhere) is neither", "an own agent-manager.kagent.namespace that differs is refused")
    refused(on_.meta(chart, *on_.ON, *ppn.SHAPE, *OVER, "--set", "klausGateway.a2a.namespace=kagent"),
            "klausGateway.a2a.namespace (kagent) differs", "an own klausGateway.a2a.namespace that differs is refused")
    # A manager that is off is not held to the shared place: its block keeps the
    # default kagent while the kagent namespace has a name of its own.
    r = on_.meta(chart, *on_.ON, *ppn.SHAPE, *OVER, "--set", f"kagent.namespaceOverride={RUNTIME}",
                 "--set", f"model-manager.kagent.namespace={RUNTIME}", "--set", "components.agent-manager.enabled=false")
    c = connectivity_run(conn, on_.docs(r, "meta (agent-manager off)")) if r.returncode == 0 else r
    check(c.returncode == 0, f"with agent-manager off its kagent.namespace is not checked ({(c.stderr.strip().splitlines() or ['rendered'])[0][:200]})")
    m_bare, _ = ppn.renders(chart, conn, *OVER, "--set", "klausGateway.a2a.defaultAgent=sre-agent")
    kg = values(m_bare, "klaus-gateway")["a2a"]
    check((kg.get("namespace"), kg.get("defaultAgent")) == (PUBLIC, "sre-agent"),
          f"with an own bare a2a.defaultAgent, a2a.namespace is {PUBLIC} all the same ({kg})")


def templates(chart_dir):
    """The chart's name and its template files, comments blanked out: {template path: text}."""
    out = {}
    for root, _, files in os.walk(os.path.join(chart_dir, "templates")):
        for f in files:
            path = os.path.join(root, f)
            out[os.path.relpath(path, chart_dir)] = COMMENT.sub(lambda c: "\n" * c.group(0).count("\n"), open(path, encoding="utf-8").read())
    return yaml.safe_load(open(os.path.join(chart_dir, "Chart.yaml")))["name"], out


def references(chart_dir):
    """How often each place of a chart's templates names the kagent namespace itself: {(chart, template, define): count}."""
    name, files = templates(chart_dir)
    out = {}
    for rel, text in files.items():
        define = ""
        for line in text.splitlines():
            if d := DEFINE.search(line):
                define = d.group(1)
            if KAGENT_NS.search(line):
                out[(name, rel, define)] = out.get((name, rel, define), 0) + 1
    return out


def unclassified(chart_dirs):
    """The places that name the kagent namespace and are not listed (or more often than listed), and the listed ones gone."""
    found = {}
    for d in chart_dirs:
        found.update(references(d))
    listed = {**{k: 1 for k in SHARED}, **{k: n for k, (n, _) in COMPONENTS.items()}}
    return sorted(k for k, n in found.items() if n != listed.get(k)), sorted(set(listed) - set(found))


def reaching(chart_dir):
    """The templates of a chart that reach a listed place: listed themselves, or including a listed define, directly or through others."""
    name, files = templates(chart_dir)
    includes, defines = {}, {}
    for rel, text in files.items():
        includes[rel] = set(INCLUDE.findall(text))
        parts = DEFINE.split(text)
        for define, body in zip(parts[1::2], parts[2::2]):
            defines[define] = set(INCLUDE.findall(body))
    places = SHARED | set(COMPONENTS)
    listed_defines = {d for c, _, d in places if c == name and d}
    listed_files = {f for c, f, d in places if c == name and not d}

    def closure(start):
        seen, todo = set(), list(start)
        while todo:
            n = todo.pop()
            if n not in seen:
                seen.add(n)
                todo.extend(defines.get(n, ()))
        return seen

    return {(name, rel) for rel, inc in includes.items() if rel in listed_files or closure(inc) & listed_defines}


def naming(stdout):
    """The templates whose rendered objects name the kagent namespace RUNTIME: {(chart, template)}."""
    out = set()
    for chunk in stdout.split("\n---\n"):
        if (src := SOURCE.search(chunk)) and NAMES_RUNTIME.search(chunk):
            out.add((src.group(1), src.group(2)))
    return out


def render_leg(chart, conn):
    """The change-over render with the kagent namespace under a name of its own: the templates that name it, and those of
    them that reach no listed place; or the render's error."""
    r = on_.meta(chart, *on_.ON, *ppn.SHAPE, *SHAPE, *OVER, *RUNTIME_SET)
    if r.returncode:
        return set(), None, r.stderr
    c = connectivity_run(conn, on_.docs(r, "meta (kagent namespace of its own name)"))
    if c.returncode:
        return set(), None, c.stderr
    named = naming(r.stdout) | naming(c.stdout)
    return named, sorted(named - reaching(chart) - reaching(conn)), ""


def check_classification(chart, conn):
    loose, stale = unclassified([chart, conn])
    check(not loose, f"every place that names the kagent namespace is the shared-place helper or a listed component, as often as listed ({loose})")
    check(not stale, f"every listed place still names it ({stale})")
    named, loose, err = render_leg(chart, conn)
    check((CONN, "templates/namespace.yaml") in named and loose == [],
          f"every template whose render names the kagent namespace ({RUNTIME}) reaches a listed place ({loose if loose is not None else err.strip()[-300:]})")
    with tempfile.TemporaryDirectory() as tmp:
        copy_dir = os.path.join(tmp, CONN)
        shutil.copytree(conn, copy_dir)
        with open(os.path.join(copy_dir, "templates", "zz-unclassified.yaml"), "w", encoding="utf-8") as f:
            f.write("apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: unclassified\n"
                    "  namespace: {{ .Values.kagent.namespaceOverride | default .Release.Namespace }}\n")
        loose, _ = unclassified([chart, copy_dir])
        check(loose == [(CONN, "templates/zz-unclassified.yaml", "")],
              f"a template that names the kagent namespace and is neither is found ({loose})")
        os.unlink(os.path.join(copy_dir, "templates", "zz-unclassified.yaml"))
        # The same namespace by an expression the reference scan does not read:
        # only the render finds it.
        with open(os.path.join(copy_dir, "templates", "zz-indirect.yaml"), "w", encoding="utf-8") as f:
            f.write("apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: indirect\n"
                    "  namespace: {{ index .Values.kagent \"namespaceOverride\" }}\n")
        scanned, _ = unclassified([chart, copy_dir])
        _, loose, err = render_leg(chart, copy_dir)
        check(not scanned and loose == [(CONN, "templates/zz-indirect.yaml")],
              f"a template that names it by another expression is found by the render ({scanned}, {loose if loose is not None else err.strip()[-300:]})")


def main():
    chart, conn = sys.argv[1:3]
    for path in (chart, conn):
        check(yaml.safe_load(open(os.path.join(path, "values.yaml")))["platformPublicNamespace"]["changeOver"] is False,
              f"platformPublicNamespace.changeOver is false by default ({os.path.basename(os.path.normpath(path))})")
    m_off, c_off = ppn.renders(chart, conn, *SHAPE)
    m, c = ppn.renders(chart, conn, *OVER, *SHAPE)
    kagent_ns = values(m, "agent-platform-operator")["platformNamespace"]
    check_meta(m, m_off, kagent_ns)
    check_connectivity(c, c_off, kagent_ns)
    check_workspaces(chart, conn, kagent_ns)
    check_no_own_placement(chart, conn, kagent_ns)
    check_remote_target(chart)
    check_guards(chart, conn, m)
    check_classification(chart, conn)
    failed = [w for ok, w in results if not ok]
    print(f"{len(results) - len(failed)}/{len(results)} checks as expected")
    if failed:
        sys.exit("FAIL: " + "; ".join(failed))


if __name__ == "__main__":
    main()
