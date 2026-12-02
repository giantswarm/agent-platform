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
  entry of the default agent names public-agents; agent-manager migrate's
  KAGENT_NAMESPACE is public-agents, its CronJob stays in the kagent
  namespace;
- kagent's authorization.includeNamespaces and the controller-extensions'
  KAGENT_EXTENSIONS_INCLUDE_NAMESPACE are public-agents alone;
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
- the kagent release's substrateWorkerPool.replicas is 0, with
  kagent.substrateWorkerPool.replicas 4 set (4 without the change-over);
- the guards follow the shared place: the connectivity chart refuses
  agent-manager.kagent.namespace and model-manager.kagent.namespace other
  than public-agents, the meta chart workspace-manager.workspaces.namespace
  other than public-agents, and an own agent-manager.kagent.namespace,
  klausGateway.a2a.namespace and workspace-manager.grant.agentNamespace that
  differ; the change-over is refused with the organizations off and with an
  agent-platform-operator floor below 0.7.0-rc.2;
- platformPublicNamespace.changeOver is false by default in both charts, and
  without it the connectivity release gets no platformPublicNamespace (its
  values stay those of slice 2, verify-platform-public-namespace's);
- every place of the two charts' templates that names the kagent namespace
  itself is the shared-place helper (agent-platform.platformNamespace) or a
  listed reference to the kagent components or the curated sources
  (COMPONENTS); an unlisted one fails, which a copy of the connectivity chart
  with one more template proves.

The places are classified by reference (template and the define it sits in),
not by object: a render shows a namespace's name, not which template
expression named it, and the meta chart names every value in one helper
file. Needs PyYAML. HELM selects the binary.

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
OVER = ["--set", "platformPublicNamespace.changeOver=true"]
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
COMMENT = re.compile(r"\{\{-?\s*/\*.*?\*/\s*-?\}\}", re.S)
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
    (META, "templates/_helpers.tpl", "agent-platform.kagent.namespace"): "the kagent namespace itself",
    (META, "templates/_helpers.tpl", "agent-platform.kagent.hookNamespace"): "the hook that creates the kagent namespace",
    (META, "templates/_helpers.tpl", "agent-platform.kagentControllerTarget"): "the kagent controller",
    (META, "templates/_helpers.tpl", "agent-platform.kagent.controllerAddress"): "the kagent controller",
    (META, "templates/_helpers.tpl", "agent-platform.validateKagentLineCrossing"): "the kagent controller's Deployment",
    (META, "templates/_helpers.tpl", "agent-platform.muster.namespace"): "components.muster.inKagentNamespace",
    (META, "templates/_helpers.tpl", "agent-platform.klausGateway.namespace"): "components.klaus-gateway.inKagentNamespace",
    (META, "templates/_helpers.tpl", "agent-platform.componentNamespace"): "components.<name>.inKagentNamespace",
    (META, "templates/_helpers.tpl", "agent-platform.validateOrganizations"): "components.substrate.inKagentNamespace",
    (META, "templates/components.yaml", ""): "components.<name>.inKagentNamespace",
    (META, "templates/_helpers.tpl", "agent-platform.operator.derived"): "the operator's curated sources (platformNamespace)",
    (META, "templates/_helpers.tpl", "agent-platform.operator.everyone"): "the namespace of a ServiceAccount subject that names none",
    (META, "templates/_helpers.tpl", "agent-platform.skillManager.callerNamespaces"): "agent-manager migrate's pod",
    (META, "templates/_helpers.tpl", "agent-platform.changeOver.kagentNamespace"): "a manager block's default before the change-over",
    (META, "templates/_helpers.tpl", "agent-platform.componentDerivedValues"):
        "workspace-manager's kagent controller, and credential-api's platformNamespace, read only without the organizations",
    (CONN, "templates/namespace.yaml", ""): "the kagent namespace itself",
    (CONN, "templates/kagent/controller-route.yaml", ""): "the kagent controller",
    (CONN, "templates/kagent/controller-vpa.yaml", ""): "the kagent controller",
    (CONN, "templates/kagent/netpol.yaml", ""): "the kagent controller and UI",
    (CONN, "templates/kagent/ui-backendtrafficpolicy.yaml", ""): "the kagent UI",
    (CONN, "templates/kagent/ui-httproute.yaml", ""): "the kagent UI",
    (CONN, "templates/kagent/validate.yaml", ""): "the kagent controller's database",
    (CONN, "templates/kagent/migrate-cronjob.yaml", ""): "agent-manager migrate's CronJob and start hook",
    (CONN, "templates/kagent/migrate-networkpolicy-cilium.yaml", ""): "agent-manager migrate's pod",
    (CONN, "templates/kagent/migrate-networkpolicy-kubernetes.yaml", ""): "agent-manager migrate's pod",
    (CONN, "templates/kagent/migrate-rbac.yaml", ""): "agent-manager migrate's ServiceAccount",
    (CONN, "templates/agent-manager/skill-manager-token.yaml", ""): "agent-manager migrate's pod",
    (CONN, "templates/organizations/migrate-scope.yaml", ""): "agent-manager migrate's writes",
    (CONN, "templates/klausgateway/netpol.yaml", ""): "the kagent controller",
    (CONN, "templates/organization-erasure/netpol.yaml", ""): "the kagent controller",
    (CONN, "templates/workspace-manager/_helpers.tpl", "agent-platform.workspaceManager.kagentNamespace"): "the kagent controller",
    (CONN, "templates/substrate/netpol.yaml", ""): "the curated WorkerPool's workers",
    (CONN, "templates/substrate/policy-exceptions.yaml", ""): "the curated WorkerPool's workers",
    (CONN, "templates/substrate/tenant-workers-admission.yaml", ""): "the curated WorkerPool's workers",
    (CONN, "templates/organizations/platform-public-namespace.yaml", ""): "the namespace of a ServiceAccount subject that names none",
    (CONN, "templates/organizations/_helpers.tpl", "agent-platform.organizations.everyone"): "the namespace of a ServiceAccount subject that names none",
    (CONN, "templates/organizations/_helpers.tpl", "agent-platform.platformNamespaces"): "the HelmRelease lock and the credential-reference rule hold it",
    (CONN, "templates/tenants/platform-helmreleases.yaml", ""): "kagent's own release in it",
    (CONN, "templates/tenants/_helpers.tpl", "agent-platform.orgNamespaces.selector"): "the organizations' policies leave it out",
    (CONN, "templates/llm/modelconfig-policy.yaml", ""): "the LLM routing holds it",
}

results = []


def check(cond, what):
    results.append((bool(cond), what))
    print(("ok:  " if cond else "FAIL:"), what)


def values(m, name):
    return on_.release(m, name)["values"]


def refused(r, needle, what):
    check(r.returncode != 0 and needle in r.stderr, f"{what} ({(r.stderr.strip().splitlines() or ['rendered'])[-1][:200]})")


def connectivity_run(conn, m, set_path, value):
    """The connectivity render of the values the meta render hands its release, with one value changed."""
    hr = copy.deepcopy(on_.release(m, "agent-platform-connectivity"))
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

    controller = values(m, "kagent")["controller"]
    env = next((e["value"] for e in controller.get("env", []) if e["name"] == "KAGENT_EXTENSIONS_INCLUDE_NAMESPACE"), None)
    got = (controller["authorization"].get("includeNamespaces"), env)
    check(got == ([PUBLIC], PUBLIC), f"kagent's includeNamespaces and KAGENT_EXTENSIONS_INCLUDE_NAMESPACE are {PUBLIC} alone ({got})")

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
    m_bare, _ = ppn.renders(chart, conn, *OVER, "--set", "klausGateway.a2a.defaultAgent=sre-agent")
    kg = values(m_bare, "klaus-gateway")["a2a"]
    check((kg.get("namespace"), kg.get("defaultAgent")) == (PUBLIC, "sre-agent"),
          f"with an own bare a2a.defaultAgent, a2a.namespace is {PUBLIC} all the same ({kg})")


def references(chart_dir):
    """Every place of a chart's templates that names the kagent namespace itself, as {(chart, template, define)}."""
    name = os.path.basename(os.path.normpath(chart_dir))
    out = set()
    for root, _, files in os.walk(os.path.join(chart_dir, "templates")):
        for f in files:
            path = os.path.join(root, f)
            text = COMMENT.sub(lambda c: "\n" * c.group(0).count("\n"), open(path, encoding="utf-8").read())
            define = ""
            for line in text.splitlines():
                if d := DEFINE.search(line):
                    define = d.group(1)
                if KAGENT_NS.search(line):
                    out.add((name, os.path.relpath(path, chart_dir), define))
    return out


def unclassified(chart_dirs):
    found = set().union(*(references(d) for d in chart_dirs))
    return sorted(found - SHARED - set(COMPONENTS)), sorted((SHARED | set(COMPONENTS)) - found)


def check_classification(chart, conn):
    loose, stale = unclassified([chart, conn])
    check(not loose, f"every place that names the kagent namespace is the shared-place helper or a listed component ({loose})")
    check(not stale, f"every listed place still names it ({stale})")
    with tempfile.TemporaryDirectory() as tmp:
        copy_dir = os.path.join(tmp, CONN)
        shutil.copytree(conn, copy_dir)
        with open(os.path.join(copy_dir, "templates", "zz-unclassified.yaml"), "w", encoding="utf-8") as f:
            f.write("apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: unclassified\n"
                    "  namespace: {{ .Values.kagent.namespaceOverride | default .Release.Namespace }}\n")
        loose, _ = unclassified([chart, copy_dir])
        check(loose == [(CONN, "templates/zz-unclassified.yaml", "")],
              f"a template that names the kagent namespace and is neither is found ({loose})")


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
    check_guards(chart, conn, m)
    check_classification(chart, conn)
    failed = [w for ok, w in results if not ok]
    print(f"{len(results) - len(failed)}/{len(results)} checks as expected")
    if failed:
        sys.exit("FAIL: " + "; ".join(failed))


if __name__ == "__main__":
    main()
