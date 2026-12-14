#!/usr/bin/env python3
"""Assert the kagent controller's authorizer and its NetworkPolicy
(giantswarm/agent-platform#706; the agent-permissions plan, D3 and R1).

Each case pins one property:

- by default the kagent release carries controller.authorization with mode
  kubernetes, groupsClaim groups, no username or groups prefix, the
  Organizations' label as namespaceSelector and the kagent namespace (the
  platform tenant) as includeNamespaces; the kagent namespace follows
  kagent.namespaceOverride;
- each of those keys an installation sets stands as written (agentlab's
  groups prefix oidc:, an own includeNamespaces);
- with the authorizer on the release carries controller.networkPolicy, on,
  admitting the agentgateway data plane (gateway.name, the connectivity
  release's namespace) and Substrate's egress gateway; an own peer is
  admitted beside them once; enabled: false fails the render naming the key;
- `mode: noop` keeps today's controller: no NetworkPolicy and nothing derived;
- with workspaces on: workspace-manager's pods are admitted too,
  serviceAccountTokenAudience is the audience of the manager's token
  (workspace-manager.kagent.tokenAudience, kagent unless set), an own
  audience that differs fails the render and an equal one passes, a
  workspace-manager range whose floor sends no token (below 0.10.0) fails the
  render, and the peer follows the manager's release namespace;
- the connectivity release (with the values the meta chart forwards) binds
  workspace-manager's ServiceAccount, and only it, to a ClusterRole with
  `list` on sessions.api.kagent.dev and nothing else, following
  workspace-manager.serviceAccount.name and the manager's release namespace
  (components.workspace-manager.targetNamespace); nothing without workspaces;
- in the trusted-proxy mode the release carries controller.auth.issuer
  (global.identity.issuerUrl, else kagent.controllerRoute.jwtAuthentication
  .issuer), jwksURL (the controller route's key set, http to the in-cluster
  Dex, https to an issuer on 443) and jwksAllowHTTP true beside a plain-http
  jwksURL; audiences are the explicit controller or route trust set, else the
  same issuer's login client when the UI is off; each own key stands, an own jwksURL carries no derived
  jwksAllowHTTP; nothing in the insecure mode or without an issuer; a kagent
  range whose floor is below agent-platform.kagent.authenticationFloor fails
  naming it; the native controller also needs nativeAudienceFloor, compared
  including its prerelease, and a derived https key set behind a private CA fails;
- the connectivity release's controller egress (cilium) opens the in-cluster
  Dex's namespace on the JWKS port, an external issuer's port other than 443
  to the world, and nothing in the insecure mode;
- the kagent chart at the range's floor, rendered with the values the release
  forwards, renders the KAGENT_AUTHORIZATION_* entries of the controller
  ConfigMap, the NetworkPolicy kagent-controller that admits on the API port
  exactly kagent's UI and the derived peers, the ClusterRole that lets the
  controller create subjectaccessreviews and tokenreviews, and the
  KAGENT_AUTH_ISSUER, KAGENT_AUTH_JWKS_URL and KAGENT_AUTH_JWKS_ALLOW_HTTP
  entries; while the floor is unpublished (UNRELEASED) the chart
  verify-components-charts renders against stands in, and the KAGENT_AUTH_*
  check waits for the floor (network: gsoci).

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
AUTHENTICATION = {"mode": "trusted-proxy", "userIdClaim": "email", "issuer": "https://dex.ci.example.com",
                  "jwksURL": DEX_KEYS, "jwksAllowHTTP": True, "audiences": ["platform"]}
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


def authentication_floor() -> str:
    """agent-platform.kagent.authenticationFloor, read from the meta chart's helpers."""
    with open(f"{CHART}/templates/_helpers.tpl", encoding="utf-8") as f:
        m = re.search(r'^\{\{- define "agent-platform\.kagent\.authenticationFloor" -\}\}([0-9.]+)\{\{- end -\}\}$', f.read(), re.M)
    if not m:
        fail("templates/_helpers.tpl has no one-line define agent-platform.kagent.authenticationFloor")
    return m.group(1)


def check_authentication() -> None:
    expect(controller([]).get("auth"), AUTHENTICATION,
           "trusted-proxy: the controller verifies people's tokens against global.identity.issuerUrl and the in-cluster Dex's key set")
    expect(controller(["--set", "kagent.controllerRoute.jwtAuthentication.issuer=https://route.example.com",
                       "--set", "kagent.controllerRoute.jwtAuthentication.audiences={route-client}"])["auth"]["issuer"],
           "https://route.example.com", "the issuer follows kagent.controllerRoute.jwtAuthentication.issuer")
    public = ["--set", "kagent.controllerRoute.jwtAuthentication.jwks.host=dex.ci.example.com",
              "--set", "kagent.controllerRoute.jwtAuthentication.jwks.port=443"]
    got = controller(public)["auth"]
    expect((got.get("jwksURL"), "jwksAllowHTTP" in got), ("https://dex.ci.example.com/keys", False),
           "an issuer on 443: an https key set and no jwksAllowHTTP")
    expect(controller(["--set", f"{AUTH}.issuer=https://own.example.com", "--set", f"{AUTH}.audiences={{own-client}}"])["auth"],
           {**AUTHENTICATION, "issuer": "https://own.example.com", "audiences": ["own-client"]}, "an own issuer and audiences stand, the key set is derived")
    got = controller(["--set", f"{AUTH}.jwksURL=https://keys.example.com/jwks"])["auth"]
    expect((got.get("issuer"), got.get("jwksURL"), "jwksAllowHTTP" in got),
           ("https://dex.ci.example.com", "https://keys.example.com/jwks", False),
           "an own jwksURL stands and carries no derived jwksAllowHTTP")
    expect(controller(["--set", f"{AUTH}.jwksAllowHTTP=false"])["auth"].get("jwksAllowHTTP"), False, "an own jwksAllowHTTP stands")
    expect(controller([*OWN, "--set", f"{AUTH}.mode=insecure"])["auth"], {"mode": "insecure", "userIdClaim": "email", "audiences": None},
           "the insecure mode: nothing derived")
    expect(controller([*OWN, "--set", "global.identity.issuerUrl="])["auth"], {"mode": "trusted-proxy", "userIdClaim": "email", "audiences": None},
           "without an issuer: nothing derived")
    floor = authentication_floor()
    must_fail([*OWN, "--set", "components.kagent.versionRange=>=1.0.0 <1.1.0"], f"admits a kagent release below {floor}",
              "a kagent floor below the first release that verifies people's tokens")
    for version in ("1.33.0", "1.34.0-rc.1", "1.34.0-rc.2"):
        must_fail([*OWN, "--set", f"components.kagent.versionRange=>={version} <1.35.0-0"],
                  "ignores controller.auth.audiences", f"native controller {version} without audience validation")
    for version in ("1.34.0-rc.3", "1.34.0"):
        expect(controller([*OWN, "--set", f"components.kagent.versionRange=>={version} <1.35.0-0"])["auth"]["audiences"],
               ["platform"], f"native controller {version} supports the configured audiences")
    expect(controller(["--set", "components.kagent.versionRange=>=1.33.0 <1.34.0-0"])["auth"]["audiences"],
           ["platform"], "the extensions controller retains its existing audience support on older releases")
    must_fail(["--set", "kagent.controllerRoute.jwtAuthentication.jwks.tls.enabled=true",
               "--set", "kagent.controllerRoute.jwtAuthentication.jwks.tls.caSecretName=dex-ca"],
              "the controller trusts the system roots only", "a derived https key set behind a private CA")

    expect(controller(["--set", "kagent.controllerRoute.jwtAuthentication.audiences={route-client}"])["auth"]["audiences"],
           ["route-client"], "the explicit route trust set precedes inferred login clients")
    expect(controller(["--set", f"{AUTH}.audiences={{own-client}}",
                       "--set", "kagent.controllerRoute.jwtAuthentication.audiences={route-client}"])["auth"]["audiences"],
           ["own-client"], "an explicit controller audience set stands")
    must_fail(["--set", f"{AUTH}.audiences={{}}"], "kagent.controller.auth.audiences", "an explicitly empty controller trust set")
    must_fail(["--set", "global.identity.clientId="], "kagent.controller.auth.audiences", "no inferable token audience")
    must_fail(["--set", f"{AUTH}.issuer=https://other.example.com"], "kagent.controller.auth.audiences",
              "a different issuer requires its own trusted clients")
    ui = ["--set", "kagent.oauth2-proxy.enabled=true"]
    expect(controller(ui)["auth"]["audiences"], ["platform"], "an enabled UI keeps the inferred login client")
    known_ui = [*ui, "--set", "kagent.oauth2-proxy.config.clientID=ui"]
    literal_ui = [*known_ui, "--set", "kagent.oauth2-proxy.extraArgs.oidc-issuer-url=https://dex.ci.example.com"]
    expect(controller(literal_ui)["auth"]["audiences"], ["platform"], "a literal UI client does not widen the inferred trust set")
    expect(controller([*ui, "--set", f"{AUTH}.audiences={{ui,platform}}"])["auth"]["audiences"],
           ["ui", "platform"], "an explicit trust set supports a secret-only UI client")
    expect(controller([*literal_ui, "--set", "kagent.controllerRoute.jwtAuthentication.audiences={ui,platform}"])["auth"]["audiences"],
           ["ui", "platform"], "the explicit route trust set supports an enabled UI")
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
    expect(controller([*a2a, "--set", "klausGateway.a2a.url=grpcs://remote.private.example:8443"])["auth"]["audiences"],
           ["platform"], "an explicit remote A2A upstream retains its own authentication contract")
    expect(controller([*a2a, "--set", "klausGateway.agentgatewayRoute.a2aServer.exchange.audiences={klaus-gateway,platform,dex-k8s-authenticator}"])["auth"]["audiences"],
           ["platform"], "a trusted exchanged audience needs no broader controller trust set")
    separate = [*a2a, "--set", f"{AUTH}.audiences={{controller-client}}",
                "--set", "kagent.controllerRoute.jwtAuthentication.audiences={route-client}",
                "--set", "klausGateway.agentgatewayRoute.a2aServer.exchange.audiences={klaus-gateway,controller-client,dex-k8s-authenticator}"]
    must_fail(separate, "trusted by kagent.controllerRoute.jwtAuthentication.audiences",
              "an exchanged token accepted by the controller but refused by the route")
    expect(controller([*separate, "--set", "klausGateway.agentgatewayRoute.a2aServer.exchange.audiences[3]=route-client"])["auth"]["audiences"],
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


def kagent_floor() -> str:
    with open(f"{CHART}/values.yaml", encoding="utf-8") as f:
        text = f.read()
    m = re.search(r'^  kagent:.*?^    versionRange: ">=([0-9]+\.[0-9]+\.[0-9]+(?:-rc\.[0-9]+)?)[ "]', text, re.M | re.S)
    if not m:
        fail("components.kagent.versionRange in values.yaml has no `>=X.Y.Z` floor")
    return m.group(1)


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
    expect(c.get("authorization"), DEFAULT, "default: the kubernetes mode with the installation's OIDC mapping and the tenants' namespaces")
    expect(c.get("networkPolicy"), {"enabled": True, "from": [GATEWAY, EGRESS]},
           "default: the controller's NetworkPolicy admits the agentgateway data plane and Substrate's egress gateway")
    c = controller(["--set", "kagent.namespaceOverride=agents", "--set", "gateway.name=edge"])
    expect(c["authorization"]["includeNamespaces"], ["agents"], "includeNamespaces follows kagent.namespaceOverride")
    expect(c["networkPolicy"]["from"][0]["podSelector"], {"matchLabels": {"gateway.networking.k8s.io/gateway-name": "edge"}},
           "the data-plane peer follows gateway.name")

    own = ["--set", f"{AUTHZ}.groupsPrefix=oidc:", "--set", f"{AUTHZ}.usernamePrefix=oidc:",
           "--set", f"{AUTHZ}.groupsClaim=grp", "--set", f"{AUTHZ}.includeNamespaces[0]=shared"]
    expect(controller(own)["authorization"],
           {"mode": "kubernetes", "usernamePrefix": "oidc:", "groupsClaim": "grp", "groupsPrefix": "oidc:",
            "namespaceSelector": "agent-platform.giantswarm.io/organization", "includeNamespaces": ["shared"]},
           "an installation's own keys stand as written; the namespace selector is the organizations' label")

    c = controller([*OWN, "--set", f"{AUTHZ}.mode=noop"])
    expect((c["authorization"]["mode"], c["authorization"]["includeNamespaces"], "networkPolicy" in c), ("noop", [], False),
           "mode noop: no NetworkPolicy and nothing derived")

    extra = {"podSelector": {"matchLabels": {"app": "probe"}}}
    c = controller(["--set", "kagent.controller.networkPolicy.from[0].podSelector.matchLabels.app=probe",
                    "--set", "kagent.controller.networkPolicy.from[1].podSelector.matchLabels.app=probe"])
    expect(c["networkPolicy"]["from"], [GATEWAY, EGRESS, extra], "an own peer is admitted beside the derived ones, once")
    must_fail(["--set", "kagent.controller.networkPolicy.enabled=false"], "kagent.controller.networkPolicy.enabled is false",
              "the authorizer without the NetworkPolicy")

    values = release_values(WORKSPACES, "kagent")
    c = values["controller"]
    expect(c["authorization"].get("serviceAccountTokenAudience"), "kagent", "workspaces: the token audience is workspace-manager's default, kagent")
    expect(c["networkPolicy"]["from"], [GATEWAY, EGRESS, MANAGER], "workspaces: workspace-manager is admitted to the API port")
    expect(controller([*WORKSPACES, "--set", "workspace-manager.kagent.tokenAudience=wm"])["authorization"]["serviceAccountTokenAudience"],
           "wm", "the token audience follows workspace-manager.kagent.tokenAudience")
    expect(controller([*WORKSPACES, "--set", f"{AUTHZ}.serviceAccountTokenAudience=kagent"])["authorization"]["serviceAccountTokenAudience"],
           "kagent", "an own audience equal to the manager's passes")
    must_fail([*WORKSPACES, "--set", f"{AUTHZ}.serviceAccountTokenAudience=other"],
              "kagent.controller.authorization.serviceAccountTokenAudience (other) differs", "an own audience other than the manager's")
    # Below the muster grant floor the manager renders only without OAuth (verify-workspace-manager's PRE_GRANT).
    pre_grant = ["--set", "workspace-manager.oauth.enabled=false", "--set", "workspace-manager.grant.signingKey=null",
                 "--set", "workspace-manager.muster.mcpServer.auth.authorizationServer=null",
                 "--set", "muster.muster.credentialProvider.releasable.github=https://github.com/apps/ci-agents"]
    must_fail([*WORKSPACES, *pre_grant, "--set", "components.workspace-manager.versionRange=>=0.9.0 <0.11.0"],
              "admits a workspace-manager before 0.10.0", "a workspace-manager floor that sends no token")
    split = ["--set", "components.workspace-manager.targetNamespace=elsewhere"]
    expect(controller([*WORKSPACES, *split])["networkPolicy"]["from"][2]["namespaceSelector"],
           {"matchLabels": {"kubernetes.io/metadata.name": "elsewhere"}}, "the workspace-manager peer follows its release's namespace")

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

    pinned = kagent_floor()
    floor = cc.floor_chart("kagent", KAGENT_CHART, f">={pinned}")
    docs = kagent_chart_render(values, floor)
    cm = find(docs, "ConfigMap", "kagent-controller")
    if cm is None:
        fail(f"the kagent chart {floor} renders no ConfigMap kagent-controller")
    expect({k: v for k, v in cm["data"].items() if k.startswith("KAGENT_AUTHORIZATION_")},
           {"KAGENT_AUTHORIZATION_MODE": "kubernetes", "KAGENT_AUTHORIZATION_USERNAME_PREFIX": "",
            "KAGENT_AUTHORIZATION_GROUPS_CLAIM": "groups", "KAGENT_AUTHORIZATION_GROUPS_PREFIX": "",
            "KAGENT_AUTHORIZATION_NAMESPACE_SELECTOR": "agent-platform.giantswarm.io/organization",
            "KAGENT_AUTHORIZATION_INCLUDE_NAMESPACES": "kagent",
            "KAGENT_AUTHORIZATION_SERVICE_ACCOUNT_TOKEN_AUDIENCE": "kagent",
            # From 1.20.0 the chart renders the session reader, empty without one.
            "KAGENT_AUTHORIZATION_SESSION_READER_SERVICE_ACCOUNT": ""},
           f"the kagent chart {floor} configures the authorizer from the forwarded block")
    np = find(docs, "NetworkPolicy", "kagent-controller")
    if np is None:
        fail(f"the kagent chart {floor} renders no NetworkPolicy kagent-controller")
    api = [r for r in np["spec"]["ingress"] if r.get("ports") == [{"port": "http", "protocol": "TCP"}]]
    expect([r.get("from") for r in api], [[UI, GATEWAY, EGRESS, MANAGER]],
           f"the kagent chart {floor} admits to the API port exactly the UI and the platform's callers")
    role = find(docs, "ClusterRole", "kagent-authorization-role")
    expect(role and sorted((g, res, v) for r in role["rules"] for g in r["apiGroups"] for res in r["resources"] for v in r["verbs"]),
           [("authentication.k8s.io", "tokenreviews", "create"), ("authorization.k8s.io", "subjectaccessreviews", "create")],
           f"the kagent chart {floor} lets the controller create subjectaccessreviews and tokenreviews")
    if floor != pinned:
        print(f"NOTE: the KAGENT_AUTH_* check waits for kagent {pinned} (UNRELEASED); {floor} does not carry the keys")
        return
    authentication = {"KAGENT_AUTH_ISSUER": "https://dex.ci.example.com", "KAGENT_AUTH_JWKS_URL": DEX_KEYS, "KAGENT_AUTH_JWKS_ALLOW_HTTP": "true"}
    if tuple(map(int, pinned.split("-")[0].split("."))) >= (1, 34, 0):
        authentication["KAGENT_AUTH_AUDIENCES"] = "platform"
    expect({k: v for k, v in cm["data"].items() if k in authentication}, authentication,
           f"the kagent chart {floor} configures the verification of people's tokens from the forwarded block")


if __name__ == "__main__":
    main()
