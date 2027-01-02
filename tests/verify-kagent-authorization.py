#!/usr/bin/env python3
"""Assert the kagent controller's authorizer and its NetworkPolicy
(giantswarm/agent-platform#706; the agent-permissions plan, D3 and R1).

On the 2.0 line the controller is the kagent-extensions binary and the kagent
chart renders no authorization settings, review RBAC or NetworkPolicy for it.
The meta chart keeps kagent.controller.authorization and kagent.controller.auth
as its own inputs: the binary's settings (tests/verify-kagent-extensions.py)
and the connectivity release's objects. Each case pins one property:

- the kagent release carries no controller.authorization, controller.auth or
  controller.networkPolicy;
- the connectivity release's kagent.controller.networkPolicy.from admits the
  agentgateway data plane (gateway.name, the connectivity release's namespace)
  and Substrate's egress gateway, workspace-manager with workspaces on (its
  release namespace followed); an own peer is admitted beside them once;
  enabled: false fails the render naming the key; mode noop derives none;
- the connectivity chart renders, from those values, the NetworkPolicy
  kagent-controller that admits exactly those peers on the API port 8083 and a
  ClusterRole and binding that let the controller's ServiceAccount create
  tokenreviews and subjectaccessreviews;
- with workspaces on, an own serviceAccountTokenAudience other than the
  manager's fails, and a workspace-manager range whose floor sends no token
  fails; the connectivity release binds workspace-manager's ServiceAccount, and
  only it, to `list` on sessions.api.kagent.dev; nothing without workspaces;
- the people's issuer reaches the binary (oidcIssuers in extensions.yaml): the
  issuer (global.identity.issuerUrl, else
  kagent.controllerRoute.jwtAuthentication.issuer), the key set (http to the
  in-cluster Dex, https to an issuer on 443) and the trusted audiences (the
  explicit controller or route trust set, else the issuer's login client); an
  own key stands; nothing with the line's own controller in the insecure mode
  or without an issuer; a derived https key set behind a private CA fails;
- the connectivity release's controller egress (cilium) opens the in-cluster
  Dex's namespace on the JWKS port, an external key set's port other than 443
  to the world, and nothing in the insecure mode.

Needs PyYAML. HELM selects the binary.
"""

import importlib.util
import json
import os
import re
import subprocess
import sys
import tempfile

import yaml

HELM = os.environ.get("HELM", "helm")
HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("components_charts", os.path.join(HERE, "verify-components-charts.py"))
cc = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(cc)
CHART, CONNECTIVITY = sys.argv[1], sys.argv[2]
NAMESPACE = "agent-platform"
KAGENT_CHART = "oci://gsoci.azurecr.io/giantswarm/kagent/helm/kagent"
BASE = [
    "-n", NAMESPACE, "-f", f"{CHART}/ci/ci-values.yaml",
    "--set", "components.flux.enabled=false",
    "--set", "components.kagent.enabled=true",
    "--set", "kagent.database.postgres.readWriteConnectionStringSecretRef.name=kagent-db", "--set", "substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-db",
    "--set", "kagent.harness.snapshotLocation=s3://ci/agents",
    "--set", "ingress.parentRefs[0].name=x",
    "--set", "global.domain=ci.example.com",
    "--set", "global.identity.issuerUrl=https://dex.ci.example.com",
    "--set", "global.identity.clientId=platform",
    "--set", "global.identity.existingSecret=platform-oauth",
    "--set", "kagent.controller.auth.audiences=null",
]
WORKSPACES = ["-f", "tests/fixtures/workspaces-values.yaml", "-f", "tests/fixtures/workspaces-agents-values.yaml"]
AUTHZ = "kagent.controller.authorization"
GATEWAY = {"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": NAMESPACE}},
           "podSelector": {"matchLabels": {"gateway.networking.k8s.io/gateway-name": "agentgateway"}}}
EGRESS = {"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "ate-system"}},
          "podSelector": {"matchLabels": {"app": "atenet-egress"}}}
MANAGER = {"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": NAMESPACE}},
           "podSelector": {"matchLabels": {"app.kubernetes.io/name": "workspace-manager"}}}
UI = {"podSelector": {"matchLabels": {"app.kubernetes.io/component": "ui", "app.kubernetes.io/instance": "kagent",
                                      "app.kubernetes.io/name": "kagent"}}}
DEFAULT = {"mode": "kubernetes", "usernamePrefix": "", "groupsClaim": "groups", "groupsPrefix": "",
           "namespaceSelector": "agent-platform.giantswarm.io/organization", "includeNamespaces": ["kagent"]}
ROLE = "agent-platform:workspace-manager-sessions"
AUTH = "kagent.controller.auth"
# The line's own controller: the insecure and noop modes, no issuer and a kagent
# range below the kagent-extensions floor are its alone.
OWN = ["--set", "kagent.controller.image.repository=giantswarm/kagent/controller"]
DEX_KEYS = "http://dex.giantswarm.svc.cluster.local:5556/keys"
AUTHENTICATION = {"issuer": "https://dex.ci.example.com", "jwks_url": DEX_KEYS, "audiences": ["platform"]}
DEX_EGRESS = {"toEndpoints": [{"matchLabels": {"io.kubernetes.pod.namespace": "giantswarm"}}],
              "toPorts": [{"ports": [{"port": "5556", "protocol": "TCP"}]}]}
CILIUM = ["--set", "networkPolicy.enabled=true", "--set", "networkPolicy.flavor=cilium"]


def fail(msg: str) -> None:
    sys.exit(f"FAIL: {msg}")


def ok(msg: str) -> None:
    print(f"ok: {msg}")


def helm(chart: str, flags: list, expect_fail: bool = False, release: str = "t") -> str:
    r = subprocess.run([HELM, "template", release, chart, *flags], capture_output=True, text=True)
    if expect_fail:
        if r.returncode == 0:
            fail(f"the render passed but had to fail: {' '.join(flags)}")
        return r.stderr
    if r.returncode != 0:
        fail(f"the render failed: {' '.join(flags)}\n{r.stderr}")
    return r.stdout


def must_fail(flags: list, needle: str, what: str) -> None:
    err = helm(CHART, [*BASE, *flags], expect_fail=True)
    if needle not in err:
        fail(f"{what} failed for another reason (expected {needle!r}):\n{err}")
    ok(f"{what} fails the render naming {needle}")


def find(docs: list, kind: str, name: str):
    return next((d for d in docs if d.get("kind") == kind and d.get("metadata", {}).get("name") == name), None)


def release_values(flags: list, release: str) -> dict:
    docs = [d for d in yaml.safe_load_all(helm(CHART, [*BASE, *flags])) if d]
    hr = find(docs, "HelmRelease", release)
    if hr is None:
        fail(f"no {release} HelmRelease rendered: {' '.join(flags)}")
    return hr["spec"]["values"]


def controller(flags: list) -> dict:
    return release_values(flags, "kagent")["controller"]


def extensions_config(values: dict) -> dict:
    """The binary's extensions.yaml, from the connectivity release's values
    (kagent.controller.extensionsConfig), {} without the binary."""
    return ((values.get("kagent") or {}).get("controller") or {}).get("extensionsConfig") or {}


def extensions(flags: list) -> dict:
    """The binary's extensions.yaml the meta chart derives for flags."""
    return extensions_config(release_values(flags, "agent-platform-connectivity"))


def auth(flags: list) -> dict | None:
    """The people's issuer the binary receives (oidcIssuers), None without one."""
    issuers = extensions(flags).get("oidcIssuers")
    return issuers[0] if issuers else None


def peers(flags: list) -> dict:
    """The connectivity release's kagent.controller.networkPolicy."""
    return ((release_values(flags, "agent-platform-connectivity").get("kagent") or {}).get("controller") or {}).get("networkPolicy") or {}


def expect(got, want, what: str) -> None:
    if got != want:
        fail(f"{what}:\n  got  {got!r}\n  want {want!r}")
    ok(what)


def controller_egress(flags: list) -> list:
    """The egress rules of the connectivity release's kagent controller policy (cilium)."""
    docs = connectivity([*CILIUM, *flags])
    policy = find(docs, "CiliumNetworkPolicy", "agent-platform-connectivity-kagent-controller-egress")
    if policy is None:
        fail(f"no CiliumNetworkPolicy agent-platform-connectivity-kagent-controller-egress: {' '.join(flags)}")
    return policy["spec"]["egress"]


def connectivity(flags: list) -> list:
    """The connectivity chart rendered with the values the meta chart forwards to its release."""
    with tempfile.NamedTemporaryFile("w", suffix=".yaml") as f:
        yaml.safe_dump(release_values(flags, "agent-platform-connectivity"), f)
        f.flush()
        return [d for d in yaml.safe_load_all(helm(CONNECTIVITY, ["-n", NAMESPACE, "-f", f.name])) if d]


def check_authentication() -> None:
    expect(auth([]), AUTHENTICATION,
           "trusted-proxy: the binary verifies people's tokens against global.identity.issuerUrl and the in-cluster Dex's key set")
    expect(auth(["--set", "kagent.controllerRoute.jwtAuthentication.issuer=https://route.example.com",
                 "--set", "kagent.controllerRoute.jwtAuthentication.audiences={route-client}"])["issuer"],
           "https://route.example.com", "the issuer follows kagent.controllerRoute.jwtAuthentication.issuer")
    public = ["--set", "kagent.controllerRoute.jwtAuthentication.jwks.host=dex.ci.example.com",
              "--set", "kagent.controllerRoute.jwtAuthentication.jwks.port=443"]
    expect(auth(public)["jwks_url"], "https://dex.ci.example.com/keys", "an issuer on 443: an https key set")
    expect(auth(["--set", f"{AUTH}.issuer=https://own.example.com", "--set", f"{AUTH}.audiences={{own-client}}"]),
           {**AUTHENTICATION, "issuer": "https://own.example.com", "audiences": ["own-client"]}, "an own issuer and audiences stand, the key set is derived")
    got = auth(["--set", f"{AUTH}.jwksURL=https://keys.example.com/jwks"])
    expect((got["issuer"], got["jwks_url"]), ("https://dex.ci.example.com", "https://keys.example.com/jwks"), "an own jwksURL stands")
    expect(auth([*OWN, "--set", f"{AUTH}.mode=insecure"]), None, "the line's own controller in the insecure mode: no issuer reaches it")
    expect(auth([*OWN, "--set", "global.identity.issuerUrl="]), None, "the line's own controller without an issuer: none reaches it")
    must_fail(["--set", "kagent.controllerRoute.jwtAuthentication.jwks.tls.enabled=true",
               "--set", "kagent.controllerRoute.jwtAuthentication.jwks.tls.caSecretName=dex-ca"],
              "the controller trusts the system roots only", "a derived https key set behind a private CA")

    expect(auth(["--set", "kagent.controllerRoute.jwtAuthentication.audiences={route-client}"])["audiences"],
           ["route-client"], "the explicit route trust set precedes inferred login clients")
    expect(auth(["--set", f"{AUTH}.audiences={{own-client}}",
                       "--set", "kagent.controllerRoute.jwtAuthentication.audiences={route-client}"])["audiences"],
           ["own-client"], "an explicit controller audience set stands")
    must_fail(["--set", f"{AUTH}.audiences={{}}"], "kagent.controller.auth.audiences", "an explicitly empty controller trust set")
    must_fail(["--set", "global.identity.clientId="], "kagent.controller.auth.audiences", "no inferable token audience")
    must_fail(["--set", f"{AUTH}.issuer=https://other.example.com"], "kagent.controller.auth.audiences",
              "a different issuer requires its own trusted clients")
    docs = connectivity(["--set", "kagent.controllerRoute.enabled=true", "--set", "gateway.jwksEgress.enabled=true"])
    for name in ("kagent-controller-jwt", "kagent-mcp-jwt"):
        policy = find(docs, "AgentgatewayPolicy", name)
        expect(policy["spec"]["traffic"]["jwtAuthentication"]["providers"][0]["audiences"],
               ["platform"], f"{name}: the edge checks the controller's inferred trust set")
    a2a = ["-f", f"{CHART}/ci/test-klausgateway-a2a-values.yaml"]
    must_fail([*a2a, "--set", "klausGateway.agentgatewayRoute.a2aServer.exchange.audiences[2]=dex-k8s-authenticator"],
              "exchange.audiences[0] must be a nonempty string", "a sparse audience override cannot create a null primary audience")
    must_fail([*a2a, "--set-json", 'klausGateway.agentgatewayRoute.a2aServer.exchange.audiences=["agent-platform",""]'],
              "exchange.audiences[1] must be a nonempty string", "an empty exchange audience cannot become a Dex scope")
    for invalid in ("bad audience", 'bad"audience', "bad\\audience", "non-ascii-é", 123):
        must_fail([*a2a, "--set-json", "klausGateway.agentgatewayRoute.a2aServer.exchange.audiences=" + json.dumps(["agent-platform", invalid])],
                  "OAuth scope-token characters", "an exchange audience must fit its generated Dex cross-client scope")
    must_fail(a2a, "exchange.audiences must include", "an exchanged token outside the controller's trust set")
    expect(auth([*a2a, "--set", "klausGateway.a2a.url=grpcs://remote.private.example:8443"])["audiences"],
           ["platform"], "an explicit remote A2A upstream retains its own authentication contract")
    expect(auth([*a2a, "--set", "klausGateway.agentgatewayRoute.a2aServer.exchange.audiences={klaus-gateway,platform,dex-k8s-authenticator}"])["audiences"],
           ["platform"], "a trusted exchanged audience needs no broader controller trust set")
    separate = [*a2a, "--set", f"{AUTH}.audiences={{controller-client}}",
                "--set", "kagent.controllerRoute.jwtAuthentication.audiences={route-client}",
                "--set", "klausGateway.agentgatewayRoute.a2aServer.exchange.audiences={klaus-gateway,controller-client,dex-k8s-authenticator}"]
    must_fail(separate, "trusted by kagent.controllerRoute.jwtAuthentication.audiences",
              "an exchanged token accepted by the controller but refused by the route")
    expect(auth([*separate, "--set", "klausGateway.agentgatewayRoute.a2aServer.exchange.audiences[3]=route-client"])["audiences"],
           ["controller-client"], "separate route and controller trust sets accept a token naming both")
    proxy_environment = [{"name": "HTTPS_PROXY", "value": "http://proxy.proxy-system.svc:3128"},
                         {"name": "NO_PROXY", "value": ".svc,.cluster.local"}]
    proxied = controller(["--set-json", "kagent.controller.env=" + json.dumps(proxy_environment)])
    expect(proxied["env"][:2], proxy_environment, "the audience derivation preserves explicit proxy environment")

    egress = controller_egress([])
    expect(DEX_EGRESS in egress, True, "cilium: the controller's egress opens the in-cluster Dex on the JWKS port")
    expect(DEX_EGRESS in controller_egress([*OWN, "--set", f"{AUTH}.mode=insecure"]), False, "cilium: no Dex rule in the insecure mode")
    world = {"toEntities": ["world"], "toPorts": [{"ports": [{"port": "8443", "protocol": "TCP"}]}]}
    expect(world in controller_egress(["--set", f"{AUTH}.jwksURL=https://keys.example.com:8443/jwks"]), True,
           "cilium: an own external key set on 8443 is opened to the world on that port")


def check_muster_kubernetes_audience() -> None:
    key = "muster.muster.writesAsCaller.kubernetesAudience"
    def audience(settings):
        return release_values(settings, "muster")["muster"].get("writesAsCaller", {}).get("kubernetesAudience")

    expect(audience([]), "dex-k8s-authenticator", "muster uses the declared default Kubernetes audience")
    custom = ["--set", "global.identity.kubernetes.audiences={customer-api,other-api}"]
    expect(audience(custom), "customer-api", "muster derives the primary declared API audience")
    expect(audience([*custom, "--set", f"{key}=own-api"]), "own-api", "muster preserves an explicit native audience")
    a2a = ["-f", f"{CHART}/ci/test-klausgateway-a2a-values.yaml",
           "--set", "klausGateway.agentgatewayRoute.a2aServer.exchange.audiences={klaus-gateway,platform,dex-k8s-authenticator}"]
    visibility = ["--set-json", "muster.muster.mcpServerNamespaceSelector={}"]
    must_fail([*a2a, "--set", "klausGateway.agentgatewayRoute.a2aServer.exchange.audiences[2]=kubernetes"],
              "from global.identity.kubernetes.audiences", "a generic Kubernetes audience is not the installation's registered client")
    must_fail([*a2a, *visibility, "--set-json", "global.identity.kubernetes.audiences=[]",
               "--set", "klausGateway.agentgatewayRoute.a2aServer.exchange.audiences[2]=kubernetes"],
              'must include "dex-k8s-authenticator"', "an empty API trust list keeps muster's native audience default")
    native_muster = release_values(a2a, "klaus-gateway")["obo"]["musterUrl"]
    must_fail([*a2a, *visibility, "--set", f"klausGateway.obo.musterUrl={native_muster}",
               "--set", "klausGateway.agentgatewayRoute.a2aServer.exchange.audiences[2]=kubernetes"],
              'must include "dex-k8s-authenticator"', "an explicit native muster URL keeps its audience guard")
    public = ["--set", "muster.muster.oauth.server.baseUrl=https://muster.ci.example.com"]
    for url in ("https://muster.ci.example.com", "https://Muster.ci.example.com:443"):
        must_fail([*a2a, *visibility, *public, "--set", f"klausGateway.obo.musterUrl={url}",
                   "--set", "klausGateway.agentgatewayRoute.a2aServer.exchange.audiences[2]=kubernetes"],
                  'must include "dex-k8s-authenticator"', f"muster's public origin {url} keeps its audience guard")
    expect(audience([*a2a, *visibility, *public, "--set", "klausGateway.obo.musterUrl=https://muster.ci.example.com:8443",
                     "--set", "klausGateway.agentgatewayRoute.a2aServer.exchange.audiences[2]=kubernetes"]),
           "dex-k8s-authenticator", "another port of muster's host is an operator-owned muster")
    must_fail([*a2a, *custom], "from global.identity.kubernetes.audiences", "downstream agent-manager requires an actual API audience")
    expect(audience([*a2a, *custom, "--set", "klausGateway.agentgatewayRoute.a2aServer.exchange.audiences[2]=customer-api"]),
           "customer-api", "an exchange for the custom API audience passes")
    must_fail([*a2a, *visibility, "--set", f"{key}=own-api"], 'must include "own-api"', "an explicit muster visibility audience must reach the exchange")
    expect(audience([*a2a, *visibility, "--set", f"{key}=own-api", "--set", "klausGateway.agentgatewayRoute.a2aServer.exchange.audiences[3]=own-api"]),
           "own-api", "the exchange can satisfy separate muster and API audience requirements")
    must_fail([*a2a, *visibility, *custom, "--set", f"{key}=dex-k8s-authenticator"],
              "from global.identity.kubernetes.audiences", "muster's precheck alone does not prove API audience compatibility")
    expect(audience([*a2a, *visibility, "--set", "global.identity.kubernetes.audiences={kubernetes}",
                     "--set", f"{key}=kubernetes", "--set", "klausGateway.agentgatewayRoute.a2aServer.exchange.audiences[2]=kubernetes"]),
           "kubernetes", "an explicitly configured Kubernetes client ID remains supported")
    remote = [*a2a, *visibility, "--set", "klausGateway.a2a.url=grpcs://remote.private.example:8443",
              "--set", "components.kagent.enabled=false",
              "--set", "klausGateway.agentgatewayRoute.a2aServer.exchange.audiences[2]=other-api"]
    must_fail(remote, 'must include "dex-k8s-authenticator"', "a remote A2A target still starts sessions through native muster")
    expect(audience([*remote, "--set", "klausGateway.obo.musterUrl=https://muster.remote.example"]),
           "dex-k8s-authenticator", "an explicit remote muster retains its own exchange contract")
    no_api = [*a2a, "--set", "agent-manager.oauth.downstream.enabled=false",
              "--set-json", "muster.muster.mcpServerNamespaceSelector=null",
              "--set", f"{key}=own-api", "--set", "klausGateway.agentgatewayRoute.a2aServer.exchange.audiences[2]=other-api"]
    expect(audience(no_api), "own-api", "no caller visibility and no downstream API profile imposes no Kubernetes audience")
    must_fail([*no_api, *visibility], 'must include "own-api"', "an empty visibility selector activates caller audience checks")
    must_fail([*no_api, "--set-json", 'muster.muster.mcpServerNamespaceSelectors=[{"matchLabels":{"team":"a"}}]'], 'must include "own-api"',
              "an own list of namespace selectors (muster 5.75.0-rc.1) activates caller audience checks")
    expect(audience([*a2a, "--set", f"{key}=own-api"]), "own-api",
           "muster's native write audience is not required for a session start without caller visibility")


def kagent_chart_render(values: dict, version: str) -> list:
    """The kagent chart of one release, pulled and rendered with the release's values."""
    with tempfile.TemporaryDirectory() as tmp:
        with open(f"{tmp}/values.yaml", "w", encoding="utf-8") as f:
            yaml.safe_dump(values, f)
        r = subprocess.run([HELM, "pull", KAGENT_CHART, "--version", version, "--untar", "-d", tmp], capture_output=True, text=True)
        if r.returncode != 0:
            fail(f"helm pull kagent {version}: {r.stderr}")
        out = helm(f"{tmp}/kagent", ["-n", "kagent", "-f", f"{tmp}/values.yaml"], release="kagent")
    return [d for d in yaml.safe_load_all(out) if d]


def main() -> None:
    check_muster_kubernetes_audience()
    c = controller([])
    expect([k for k in ("authorization", "auth", "networkPolicy") if k in c], [],
           "the kagent release carries none of the 1.x authorization keys")
    expect(peers([]), {"from": [GATEWAY, EGRESS]},
           "default: the controller's ingress admits the agentgateway data plane and Substrate's egress gateway")
    expect(peers(["--set", "gateway.name=edge"])["from"][0]["podSelector"],
           {"matchLabels": {"gateway.networking.k8s.io/gateway-name": "edge"}}, "the data-plane peer follows gateway.name")
    expect(peers([*OWN, "--set", f"{AUTHZ}.mode=noop"]), {}, "mode noop: no ingress peers derived")
    extra = {"podSelector": {"matchLabels": {"app": "probe"}}}
    expect(peers(["--set", "kagent.controller.networkPolicy.from[0].podSelector.matchLabels.app=probe",
                  "--set", "kagent.controller.networkPolicy.from[1].podSelector.matchLabels.app=probe"])["from"],
           [GATEWAY, EGRESS, extra], "an own peer is admitted beside the derived ones, once")
    must_fail(["--set", "kagent.controller.networkPolicy.enabled=false"], "kagent.controller.networkPolicy.enabled is false",
              "the authorizer without the NetworkPolicy")

    expect(peers(WORKSPACES)["from"], [GATEWAY, EGRESS, MANAGER], "workspaces: workspace-manager is admitted to the API port")
    must_fail([*WORKSPACES, "--set", f"{AUTHZ}.serviceAccountTokenAudience=other"],
              "kagent.controller.authorization.serviceAccountTokenAudience (other) differs", "an own audience other than the manager's")
    pre_grant = ["--set", "workspace-manager.oauth.enabled=false", "--set", "workspace-manager.grant.signingKey=null",
                 "--set", "workspace-manager.muster.mcpServer.auth.authorizationServer=null",
                 "--set", "muster.muster.credentialProvider.releasable.github=https://github.com/apps/ci-agents"]
    must_fail([*WORKSPACES, *pre_grant, "--set", "components.workspace-manager.versionRange=>=0.9.0 <0.11.0"],
              "admits a workspace-manager before 0.10.0", "a workspace-manager floor that sends no token")
    split = ["--set", "components.workspace-manager.targetNamespace=elsewhere"]
    expect(peers([*WORKSPACES, *split])["from"][2]["namespaceSelector"],
           {"matchLabels": {"kubernetes.io/metadata.name": "elsewhere"}}, "the workspace-manager peer follows its release's namespace")

    docs = connectivity(WORKSPACES)
    np = find(docs, "NetworkPolicy", "kagent-controller")
    if np is None:
        fail("the connectivity chart renders no NetworkPolicy kagent-controller")
    expect((np["metadata"]["namespace"], np["spec"]["podSelector"], np["spec"]["ingress"]),
           ("kagent", {"matchLabels": {"app.kubernetes.io/name": "kagent", "app.kubernetes.io/component": "controller"}},
            [{"from": [GATEWAY, EGRESS, MANAGER], "ports": [{"port": 8083, "protocol": "TCP"}]}]),
           "the connectivity chart admits to the controller's API port exactly the platform's callers")
    name = "agent-platform-connectivity-kagent-controller-reviews"
    role, binding = find(docs, "ClusterRole", name), find(docs, "ClusterRoleBinding", name)
    expect(role and sorted((g, res, v) for r in role["rules"] for g in r["apiGroups"] for res in r["resources"] for v in r["verbs"]),
           [("authentication.k8s.io", "tokenreviews", "create"), ("authorization.k8s.io", "subjectaccessreviews", "create")],
           "the connectivity chart lets the controller create tokenreviews and subjectaccessreviews")
    expect(binding and binding["subjects"], [{"kind": "ServiceAccount", "name": "kagent-controller", "namespace": "kagent"}],
           "the review ClusterRole is bound to the controller's ServiceAccount only")

    for flags, sa, ns in (([], "workspace-manager", NAMESPACE), (["--set", "workspace-manager.serviceAccount.name=wm-sa"], "wm-sa", NAMESPACE),
                          (split, "workspace-manager", "elsewhere")):
        docs = connectivity([*WORKSPACES, *flags])
        role, binding = find(docs, "ClusterRole", ROLE), find(docs, "ClusterRoleBinding", ROLE)
        if role is None or binding is None:
            fail(f"workspaces: no ClusterRole/ClusterRoleBinding {ROLE}")
        expect(role["rules"], [{"apiGroups": ["api.kagent.dev"], "resources": ["sessions"], "verbs": ["list"]}],
               f"{ROLE} grants list on sessions.api.kagent.dev and nothing else")
        expect((binding["roleRef"]["name"], binding["subjects"]),
               (ROLE, [{"kind": "ServiceAccount", "name": sa, "namespace": ns}]),
               f"{ROLE} is bound to workspace-manager's ServiceAccount {ns}/{sa} only")
    expect(find(connectivity([]), "ClusterRole", ROLE), None, f"without workspaces no {ROLE}")

    check_authentication()


if __name__ == "__main__":
    main()
