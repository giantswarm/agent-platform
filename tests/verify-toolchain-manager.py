#!/usr/bin/env python3
"""Assert the toolchain-manager component (components.toolchain-manager, giantswarm/giantswarm#38787).

toolchain-manager is the Agent Platform's toolchain surface (giantswarm/toolchain-manager):
the toolchain sources an installation offers, package search, binaries and the Dockerfile a
toolchain is built from, MCP only through muster. The meta chart carries it as an opt-in
component release with the chart's own MCPServer CR, and derives what the platform already
knows (agent-platform.toolchainManager.derived). Each case below pins one property of that:

- off by default: no release, the roster forwarded to connectivity has no toolchain-manager
  entry (gatedRoster), the toolchain-manager block never reaches connectivity (its omitKeys),
  and the meta and connectivity renders carry nothing named toolchain-manager;
- on: ONE OCIRepository (the catalog's toolchain-manager chart on its range) and ONE
  HelmRelease that dependsOn muster, the block forwarded in helm-mcp-lib's layout with the
  derived login (oauth.resourceServer.trustedIssuers: the issuer and its client from
  global.identity, else muster's login, the cross-client audiences muster requests, the
  issuer's CA from global.identity.ca), muster.mcpServer.auth.requiredAudiences from
  global.identity.kubernetes.audiences, muster.mcpServer.enabled,
  observability.metrics.serviceMonitor and the giantswarm/agent-toolchains source; no auth,
  serviceMonitor, muster.mcpUrl or muster.agentManagerToolsPrefix (0.8.0 refuses or ignores them);
  connectivity receives the roster entry and the MCP backend entry, and renders the ingress
  policy that admits muster to the manager's pods, in both flavors;
- the pin: with workspaces on, the registration is pinned to the App of the
  workspace-manager's github provider instance (its issuer, GitHub's endpoints and iss, the
  App's client Secret in the workspace-manager's namespace); without workspaces, none;
- the manager's own GitHub grants, with github.oauth.client.id: its authorization server
  (on, the issuer https://toolchain-manager.<global.domain>, the platform's Dex as openIDProvider
  with its own client toolchain-manager and the Secret toolchain-manager-dex-client), the grants
  on the platform Valkey as its own ACL user while the installation declares it (oauth.storage,
  the user's permissions and the Valkey's admission of its pods), the connectivity release's route to /connect/github and
  /oauth/callback on its host with the data plane's egress, the gateway admitted from another
  namespace; own keys stand, nothing without the client or with the component off;
- own values stand: trusted issuers, required audiences, the pin, muster.mcpServer.enabled;
- additionalSources follow sources and are not forwarded as such;
- muster off: the registration off and no dependsOn on muster;
- agent-manager's muster.toolchainsToolsPrefix is x_<the MCPServer name>_ while the component is
  on, from agent-manager 2.14.0 (none off or below the floor), an own value that differs fails;
- kagent's controller.sessionToolImageRepositories are the sources' registries while the
  component is on, from kagent 1.26.0 (none off or below the floor), an own list stands;
- with klaus-gateway on and klausGateway.reviews.enabled, from toolchain-manager 0.4.0:
  toolchain-manager's klausGateway.url (the gateway's Service) and .audience, and the manager's
  ServiceAccount in klaus-gateway's reviews.allowedCallers after the block's own callers (else
  the chart's default); none with reviews off or below the floor; own url and audience stand;
- the guards: no issuer, no OAuth client, a repository named twice, the keys 0.8.0 refuses
  (auth, muster.mcpServer.requiredAudiences);
- examples/customer-bom.yaml pins the exact version and the pin reaches the OCIRepository.

Deliberately stdlib-only: the CI image has no PyYAML. HELM selects the binary.
"""

import os
import re
import subprocess
import sys
import tempfile

import floors

HELM = os.environ.get("HELM", "helm")
NAME = "toolchain-manager"
REPOSITORY = "oci://gsoci.azurecr.io/charts/giantswarm"
CI = ["--set", "components.flux.enabled=false"]
ON = ["--set", f"components.{NAME}.enabled=true"]
IDENTITY = [
    "--set", "global.domain=ci.example.com",
    "--set", "global.identity.issuerUrl=https://dex.ci.example.com",
    "--set", "global.identity.clientId=platform",
    "--set", "global.identity.existingSecret=platform-oauth",
]
WORKSPACES = ["-f", "tests/fixtures/workspaces-values.yaml"]
GRANTS = [
    "--set", "toolchain-manager.github.oauth.client.id=Iv1.ci",
    "--set", "toolchain-manager.github.oauth.client.secretKeyRef.name=toolchain-manager-github",
]
VALKEY_USER = [
    "--set", "valkey.valkey.auth.usersExistingSecret=valkey-credentials",
    "--set", "valkey.valkey.auth.aclUsers.toolchain-manager.passwordKey=toolchain-manager-password",
]


def fail(msg: str) -> None:
    sys.exit(f"FAIL: {msg}")


def ok(msg: str) -> None:
    print(f"ok: {msg}")


def helm(chart: str, flags: list, expect_fail: bool = False) -> str:
    cmd = [HELM, "template", "t", chart, "-f", f"{chart}/ci/ci-values.yaml", *CI, *flags]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if expect_fail:
        if r.returncode == 0:
            fail(f"the render passed but had to fail: {' '.join(flags)}")
        return r.stderr
    if r.returncode != 0:
        fail(f"the render failed: {' '.join(flags)}\n{r.stderr}")
    return r.stdout


def documents(render: str) -> dict:
    """(kind, name) -> the document, for every document that has both."""
    out = {}
    for doc in render.split("\n---\n"):
        kind = re.search(r"^kind: (\S+)", doc, re.M)
        name = re.search(r"^  name: (\S+)", doc, re.M)
        if kind and name:
            out[(kind.group(1), name.group(1))] = doc.rstrip("\n") + "\n"
    return out


def values(doc: str) -> str:
    """A HelmRelease's spec.values, dedented to the top level."""
    m = re.search(r"^  values:\n((?:    .*\n|\n)*)", doc, re.M)
    if not m:
        fail(f"no spec.values in:\n{doc}")
    return "\n".join(line[4:] for line in m.group(1).splitlines()) + "\n"


def must_have(text: str, lines: tuple, what: str) -> None:
    for line in lines:
        if line not in text:
            fail(f"{what} lacks {line!r}:\n{text}")


def must_lack(text: str, lines: tuple, what: str) -> None:
    for line in lines:
        if line in text:
            fail(f"{what} carries {line!r}:\n{text}")


def release(meta: str, flags: list) -> tuple:
    """The component's HelmRelease values and the connectivity release's values."""
    d = documents(helm(meta, flags))
    hr = d.get(("HelmRelease", NAME))
    if not hr:
        fail(f"no HelmRelease {NAME} with {' '.join(flags)}")
    return hr, values(hr), values(d[("HelmRelease", "agent-platform-connectivity")])


def main(meta: str, connectivity: str) -> int:
    rng = floors.range_of(NAME, meta)
    # --- off by default -------------------------------------------------------
    off = helm(meta, [])
    off_docs = documents(off)
    for kind in ("OCIRepository", "HelmRelease"):
        if (kind, NAME) in off_docs:
            fail(f"components.{NAME} is off by default, but the render has a {kind} {NAME}")
    if NAME in off:
        fail(f"the default render names {NAME}: nothing of it may reach an installation that leaves it off")
    ok(f"off by default: no release, and neither the roster entry nor the block reach connectivity")

    # --- on -------------------------------------------------------------------
    on_docs = documents(helm(meta, [*ON, *IDENTITY]))
    oci = on_docs.get(("OCIRepository", NAME))
    hr = on_docs.get(("HelmRelease", NAME))
    if not oci or not hr:
        fail(f"components.{NAME} on did not render one OCIRepository + one HelmRelease")
    must_have(oci, (f"  url: {REPOSITORY}/{NAME}\n", f'semver: "{rng}"'), "the OCIRepository")
    must_lack(oci, ("semverFilter:",), "the stable OCIRepository")
    rc_docs = documents(helm(meta, [*ON, *IDENTITY, "--set", "gitops.prereleases=true"]))
    rc_oci = rc_docs[("OCIRepository", NAME)]
    rc_range = " ".join(f"{bound}-0" for bound in rng.split())
    must_have(rc_oci, (f'semver: "{rc_range}"', "(-rc"), "the RC OCIRepository")
    must_have(hr, ("  releaseName: toolchain-manager\n", "  dependsOn:\n    - name: muster\n"), "the HelmRelease")
    vals = values(hr)
    must_have(vals, (
        "oauth:\n  resourceServer:\n    trustedIssuers:\n    - acceptedTypHeaders:\n      - \"\"\n      - JWT\n"
        "      allowPrivateIPJWKSHosts:\n      - dex.ci.example.com\n      audiences:\n      - platform\n      - dex-k8s-authenticator\n"
        "      issuer: https://dex.ci.example.com\n      jwksURI: https://dex.ci.example.com/keys\n      openIDProvider: true\n",
        "muster:\n  mcpServer:\n    auth:\n      requiredAudiences:\n      - dex-k8s-authenticator\n    enabled: true\n",
        "  metrics:\n    serviceMonitor:\n      enabled: false\n      interval: 60s\n      labels:\n        observability.giantswarm.io/tenant: giantswarm\n",
        "sources:\n- registry: gsoci.azurecr.io/giantswarm/agent-toolchains\n  repository: giantswarm/agent-toolchains\n",
        "global:\n",
    ), "the release values")
    must_lack(vals, ("authorizationServer", "additionalSources", "certificateAuthority", "\nauth:", "\nserviceMonitor:", "mcpUrl", "agentManagerToolsPrefix"),
              "the release values without workspaces or a CA")
    conn = values(on_docs[("HelmRelease", "agent-platform-connectivity")])
    must_have(conn, (
        "  toolchain-manager:\n    enabled: true\n",
    ), "the connectivity release values")
    # Its entry among the MCP backends (the skill-manager's sorts before it):
    # the API port, and the metrics port with the collectors admitted there.
    if not re.search(r"^  mcpBackends:\n(    \S.*\n(      .*\n)*)*    toolchain-manager:\n      metrics: true\n      namespace: default\n      podSelector:\n        app\.kubernetes\.io/name: toolchain-manager\n      ports:\n      - 8080\n      - 9464\n", conn, re.M):
        fail(f"the connectivity release values lack networkPolicy.mcpBackends.toolchain-manager:\n{conn}")
    if re.search(r"^toolchain-manager:", conn, re.M):
        fail("the toolchain-manager block reached the connectivity release, whose root schema refuses it")
    ok(f"on: one OCIRepository ({REPOSITORY}/{NAME}, {rng}) and one HelmRelease after muster, the login derived from global.identity, the registration on, the agent-toolchains source; connectivity gets the roster and MCP backend entries")

    # The MCP backend entry renders muster's ingress to the manager in both flavors.
    for flavor, kind in (("cilium", "CiliumNetworkPolicy"), ("kubernetes", "NetworkPolicy")):
        cmd = [HELM, "template", "t", connectivity, "-f", f"{connectivity}/ci/ci-values.yaml",
               "--set", "ingress.parentRefs[0].name=x", "--set", f"networkPolicy.flavor={flavor}",
               "--set", "networkPolicy.mcpBackends.toolchain-manager.namespace=agent-platform",
               "--set", "networkPolicy.mcpBackends.toolchain-manager.ports={8080}",
               "--set", "networkPolicy.mcpBackends.toolchain-manager.podSelector.app\\.kubernetes\\.io/name=toolchain-manager"]
        r = subprocess.run(cmd, capture_output=True, text=True)
        if r.returncode != 0:
            fail(f"the connectivity render with the MCP backend entry failed ({flavor}):\n{r.stderr}")
        policy = documents(r.stdout).get((kind, "agent-platform-connectivity-mcp-backend-toolchain-manager"))
        if not policy:
            fail(f"connectivity ({flavor}) renders no {kind} agent-platform-connectivity-mcp-backend-toolchain-manager")
        must_have(policy, ("app.kubernetes.io/name: muster", "app.kubernetes.io/name: toolchain-manager"), f"the {flavor} ingress policy")
    ok("connectivity admits muster to the manager's pods (CiliumNetworkPolicy and NetworkPolicy)")

    # muster's login stands in for global.identity.
    _, vals, _ = release(meta, [*ON, "--set", "global.identity.issuerUrl=", "--set", "kagent.controller.image.repository=giantswarm/kagent/controller", "--set", "muster.muster.oauth.server.dex.issuerUrl=https://login.ci.example.com",
                                "--set", "muster.muster.oauth.server.dex.clientId=muster-client",
                                # This login names no Secret and no domain, which the skill-manager's absence guard refuses.
                                "--set", "components.skill-manager.enabled=false"])
    must_have(vals, ("      issuer: https://login.ci.example.com\n", "      audiences:\n      - muster-client\n      - dex-k8s-authenticator\n"), "the release values from muster's login")
    _, vals, _ = release(meta, [*ON, *IDENTITY, "--set", "global.identity.ca.secretName=dex-ca"])
    must_have(vals, ("      certificateAuthority:\n        secretKeyRef:\n          key: ca.crt\n          name: dex-ca\n",), "the release values with global.identity.ca")
    ok("the login from muster's OAuth server without global.identity; the issuer's CA from global.identity.ca")

    # --- the workspace-manager's github provider App ----------------------------
    _, vals, _ = release(meta, [*ON, *IDENTITY, *WORKSPACES])
    must_have(vals, ("  grantApp: github\n",), "the release values with workspaces")
    must_lack(vals, ("authorizationServer:",), "the release values with workspaces")
    ok("with workspaces on the registration receives the workspace-manager's github provider App (github.grantApp), never a pin")

    # The workspace-manager's own pin (auth.provider), deprecated, still pins both.
    _, vals, _ = release(meta, [*ON, *IDENTITY, *WORKSPACES, "--set", "components.workspace-manager.versionRange=0.18.0", "--set", "workspace-manager.muster.mcpServer.auth.provider=github"])
    must_have(vals, (
        "    auth:\n"
        "      authorizationServer:\n"
        "        authorizationEndpoint: https://github.com/login/oauth/authorize\n"
        "        clientCredentialsSecretRef:\n"
        "          clientIdKey: client-id\n"
        "          clientSecretKey: client-secret\n"
        "          name: workspace-github\n"
        "          namespace: default\n"
        "        expectedIssuer: https://github.com/login/oauth\n"
        "        issuer: https://github.com/apps/ci-agents\n"
        "        tokenEndpoint: https://github.com/login/oauth/access_token\n",
    ), "the release values with the workspace-manager's own pin")
    must_lack(vals, ("grantApp:",), "the release values with the workspace-manager's own pin")
    ok("the workspace-manager's own pin (auth.provider) pins the registration to its App, as before")

    # --- own values stand ------------------------------------------------------
    _, vals, _ = release(meta, [*ON, *IDENTITY, *WORKSPACES,
                                "--set-json", 'toolchain-manager.oauth.resourceServer.trustedIssuers=[{"issuer":"https://own.example.com","audiences":["own"]}]',
                                "--set", "toolchain-manager.muster.mcpServer.auth.authorizationServer.issuer=https://github.com/apps/own",
                                "--set", "toolchain-manager.muster.mcpServer.enabled=false"])
    must_have(vals, ("    trustedIssuers:\n    - audiences:\n      - own\n      issuer: https://own.example.com\n",
                     "        issuer: https://github.com/apps/own\n", "    enabled: false\n"), "the release values with own keys")
    must_lack(vals, ("ci-agents", "dex.ci.example.com/keys"), "the release values with own keys")
    ok("own trusted issuers, pin and registration switch stand")

    for audiences, expected, trusted in (
        ('["portal"]', "      requiredAudiences:\n      - portal\n", "      audiences:\n      - platform\n      - portal\n      issuer:"),
        ("[]", "      requiredAudiences: []\n", "      audiences:\n      - platform\n      issuer:"),
    ):
        _, vals, _ = release(meta, [*ON, *IDENTITY,
                                    "--set-json", f"toolchain-manager.muster.mcpServer.auth.requiredAudiences={audiences}"])
        must_have(vals, (expected, trusted), "the release values with own required audiences")
    ok("the registration requests global.identity.kubernetes.audiences at login and the trusted issuer accepts them beside the platform's client; an own audience list or empty list stands in both")

    # --- additionalSources ------------------------------------------------------
    _, vals, _ = release(meta, [*ON, *IDENTITY,
                                "--set", "toolchain-manager.additionalSources[0].repository=acme/toolchains",
                                "--set", "toolchain-manager.additionalSources[0].registry=registry.acme.example/toolchains"])
    must_have(vals, ("sources:\n- registry: gsoci.azurecr.io/giantswarm/agent-toolchains\n  repository: giantswarm/agent-toolchains\n"
                     "- registry: registry.acme.example/toolchains\n  repository: acme/toolchains\n",), "the release values with additionalSources")
    must_lack(vals, ("additionalSources",), "the release values with additionalSources")
    ok("additionalSources follow sources, and the key itself is not forwarded")

    # --- muster off --------------------------------------------------------------
    d = documents(helm(meta, [*ON, *IDENTITY, "--set", "components.muster.enabled=false"]))
    hr = d.get(("HelmRelease", NAME))
    if not hr or "dependsOn" in hr:
        fail(f"with muster off the {NAME} release must render without dependsOn:\n{hr}")
    must_have(values(hr), ("  mcpServer:\n    auth:\n      requiredAudiences:\n      - dex-k8s-authenticator\n    enabled: false\n",), "the release values with muster off")
    ok("muster off: the registration off, no dependsOn on a release that does not exist")

    # --- agent-manager asks list_toolchains by muster's name ------------------------
    AGENTS = ["--set", "components.kagent.enabled=true", "--set", "components.agent-manager.enabled=true"]
    PREFIX = "  toolchainsToolsPrefix: x_toolchain-manager_\n"
    d = documents(helm(meta, [*ON, *IDENTITY, *AGENTS]))
    must_have(values(d[("HelmRelease", "agent-manager")]), (PREFIX,), "the agent-manager release values with the component on")
    d = documents(helm(meta, [*IDENTITY, *AGENTS]))
    must_lack(values(d[("HelmRelease", "agent-manager")]), ("toolchainsToolsPrefix",), "the agent-manager release values with the component off")
    d = documents(helm(meta, [*ON, *IDENTITY, *AGENTS, "--set", "toolchain-manager.muster.mcpServer.name=toolchains"]))
    must_have(values(d[("HelmRelease", "agent-manager")]), ("  toolchainsToolsPrefix: x_toolchains_\n",), "the agent-manager release values with a renamed MCPServer")
    d = documents(helm(meta, [*ON, *IDENTITY, *AGENTS, "--set", "components.agent-manager.versionRange=>=2.13.0 <3.0.0"]))
    must_lack(values(d[("HelmRelease", "agent-manager")]), ("toolchainsToolsPrefix",), "the agent-manager release values below the 2.14.0 floor")
    if "differs from the prefix muster gives" not in helm(meta, [*ON, *IDENTITY, *AGENTS, "--set", "agent-manager.muster.toolchainsToolsPrefix=x_other_"], expect_fail=True):
        fail("an own agent-manager.muster.toolchainsToolsPrefix that differs failed for the wrong reason")
    must_lack(values(documents(helm(meta, [*ON, *IDENTITY, *AGENTS]))[("HelmRelease", NAME)]), ("agentManagerToolsPrefix", "mcpUrl"),
              "the toolchain-manager release values with agent-manager on")
    ok("toolchain-manager receives no muster.mcpUrl or muster.agentManagerToolsPrefix, which 0.8.0 ignores")
    ok("agent-manager's muster.toolchainsToolsPrefix is x_<the MCPServer name>_ while the component is on, from agent-manager 2.14.0; none off or below the floor; an own value that differs fails")

    # --- the other side of a toolchain: read and pulled with the sources' registries and one pull secret
    LAB = "gsociprivate.azurecr.io/giantswarm/agent-toolchains-lab"
    PRIVATE = ["--set", "toolchain-manager.additionalSources[0].repository=giantswarm/agent-toolchains-lab",
               "--set", f"toolchain-manager.additionalSources[0].registry={LAB}",
               "--set", "toolchain-manager.registryPullSecret=toolchains-pull"]
    LINES = ["--set", "components.substrate.versionRange=1.18.0-rc.1", "--set", "components.substrate-crds.versionRange=1.18.0-rc.1",
             "--set", "components.agent-manager.versionRange=>=2.16.0 <3.0.0"]
    PULL = "  imagePullSecrets:\n  - name: toolchains-pull\n"
    d = documents(helm(meta, [*ON, *IDENTITY, *AGENTS, *PRIVATE, *LINES]))
    must_have(values(d[("HelmRelease", "agent-manager")]), (
        "toolchains:\n  registryConfig:\n    secretName: toolchains-pull\n  repository: gsoci.azurecr.io/giantswarm/agent-toolchains\n",
    ), "the agent-manager release values with a private source")
    must_have(values(d[("HelmRelease", "substrate")]), (PULL,), "the substrate release values with a private source")
    must_lack(values(d[("HelmRelease", NAME)]), ("registryPullSecret",), "the toolchain-manager release values")
    d = documents(helm(meta, [*ON, *IDENTITY, *AGENTS, *PRIVATE, *LINES,
                              "--set", "agent-manager.toolchains.repository=registry.example.com/toolchains",
                              "--set", "substrate.atelet.imagePullSecrets[0].name=own"]))
    must_have(values(d[("HelmRelease", "agent-manager")]), ("  repository: registry.example.com/toolchains\n",), "the agent-manager release values with an own repository")
    must_have(values(d[("HelmRelease", "substrate")]), ("  imagePullSecrets:\n  - name: own\n  - name: toolchains-pull\n",), "the substrate release values with an own pull secret")
    d = documents(helm(meta, [*IDENTITY, *AGENTS, *PRIVATE, *LINES]))
    must_lack(values(d[("HelmRelease", "agent-manager")]), ("registryConfig", "agent-toolchains"), "the agent-manager release values with the component off")
    must_lack(values(d[("HelmRelease", "substrate")]), ("toolchains-pull",), "the substrate release values with the component off")
    d = documents(helm(meta, [*ON, *IDENTITY, *AGENTS, *PRIVATE, "--set", "components.agent-manager.versionRange=>=2.14.0 <3.0.0",
                              "--set", "components.substrate.versionRange=>=1.17.5 <1.18.0", "--set", "components.substrate-crds.versionRange=>=1.17.5 <1.18.0"]))
    must_lack(values(d[("HelmRelease", "agent-manager")]), ("registryConfig",), "the agent-manager release values below the 2.16.0 floor")
    must_lack(values(d[("HelmRelease", "substrate")]), ("toolchains-pull",), "the substrate release values below the 1.18.0 floor")
    if "differs from toolchain-manager.registryPullSecret" not in helm(meta, [*ON, *IDENTITY, *AGENTS, *PRIVATE, *LINES, "--set", "agent-manager.toolchains.registryConfig.secretName=other"], expect_fail=True):
        fail("an own agent-manager.toolchains.registryConfig.secretName that differs failed for the wrong reason")
    ok("while the component is on: agent-manager's toolchains.repository the first source's registry (an own value stands) and toolchains.registryConfig.secretName toolchain-manager.registryPullSecret from agent-manager 2.16.0 (an own value that differs fails), Substrate's atelet.imagePullSecrets the pull secret after its own from Substrate 1.18.0; none off or below a floor; registryPullSecret not forwarded")
    # --- kagent admits the sources' tool images ------------------------------------
    KAGENT = ["--set", "components.kagent.enabled=true"]
    REPOS = "  sessionToolImageRepositories:\n  - gsoci.azurecr.io/giantswarm/agent-toolchains\n"
    must_have(values(documents(helm(meta, [*ON, *IDENTITY, *KAGENT]))[("HelmRelease", "kagent")]), (REPOS,), "the kagent release values with the component on")
    must_have(values(documents(helm(meta, [*ON, *IDENTITY, *KAGENT,
                                           "--set", "toolchain-manager.additionalSources[0].repository=acme/toolchains",
                                           "--set", "toolchain-manager.additionalSources[0].registry=registry.acme.example/toolchains"]))[("HelmRelease", "kagent")]),
              (REPOS + "  - registry.acme.example/toolchains\n",), "the kagent release values with additionalSources")
    must_lack(values(documents(helm(meta, [*IDENTITY, *KAGENT]))[("HelmRelease", "kagent")]), ("sessionToolImageRepositories",), "the kagent release values with the component off")
    must_lack(values(documents(helm(meta, [*ON, *IDENTITY, *KAGENT, "--set", "components.kagent.versionRange=>=1.25.0 <1.26.0", "--set", "kagent.controller.image.repository=giantswarm/kagent/controller",
                                           "--set", "kagent.controller.auth.mode=insecure",
                                           "--set", "components.kagent-crds.versionRange=>=1.25.0 <1.26.0"]))[("HelmRelease", "kagent")]),
              ("sessionToolImageRepositories",), "the kagent release values below the 1.26.0 floor")
    must_have(values(documents(helm(meta, [*ON, *IDENTITY, *KAGENT, "--set", "kagent.controller.sessionToolImageRepositories[0]=registry.own.example/tools"]))[("HelmRelease", "kagent")]),
              ("  sessionToolImageRepositories:\n  - registry.own.example/tools\n",), "the kagent release values with an own list")
    ok("kagent's controller.sessionToolImageRepositories are the sources' registries while the component is on, from kagent 1.26.0; none off or below the floor; an own list stands")

    # --- the notices and asks through klaus-gateway --------------------------------
    GATEWAY = ["--set", "components.klaus-gateway.enabled=true"]
    REVIEWS = [*GATEWAY, "--set", "klausGateway.reviews.enabled=true"]
    CALLER = "  - system:serviceaccount:default:toolchain-manager\n"
    DEFAULT_CALLER = "  - system:serviceaccount:giantswarm-platform-manager:giantswarm-platform-manager\n"
    d = documents(helm(meta, [*ON, *IDENTITY, *REVIEWS]))
    must_have(values(d[("HelmRelease", NAME)]), (
        "klausGateway:\n  audience: klaus-gateway\n  url: http://klaus-gateway.default.svc.cluster.local:8080\n",
    ), "the toolchain-manager release values with klaus-gateway's reviews on")
    must_have(values(d[("HelmRelease", "klaus-gateway")]), ("  allowedCallers:\n" + DEFAULT_CALLER + CALLER,), "the klaus-gateway release values with the component on")
    d = documents(helm(meta, [*ON, *IDENTITY, *REVIEWS,
                              "--set", "klausGateway.reviews.allowedCallers[0]=system:serviceaccount:x:y",
                              "--set", "klausGateway.reviews.audience=reviews",
                              "--set", "klausGateway.server.port=9090",
                              "--set", "klausGateway.fullnameOverride=kg",
                              "--set", "components.toolchain-manager.targetNamespace=toolchains"]))
    must_have(values(d[("HelmRelease", NAME)]), (
        "klausGateway:\n  audience: reviews\n  url: http://kg.default.svc.cluster.local:9090\n",
    ), "the toolchain-manager release values with klaus-gateway's own name, port and audience")
    kg = values(d[("HelmRelease", "klaus-gateway")])
    must_have(kg, ("  allowedCallers:\n  - system:serviceaccount:x:y\n  - system:serviceaccount:toolchains:toolchain-manager\n",), "the klaus-gateway release values with own callers")
    must_lack(kg, (DEFAULT_CALLER,), "the klaus-gateway release values with own callers")
    d = documents(helm(meta, [*ON, *IDENTITY, *REVIEWS, "--set", "klausGateway.reviews.allowedCallers[0]=system:serviceaccount:default:toolchain-manager"]))
    if values(d[("HelmRelease", "klaus-gateway")]).count("toolchain-manager") != 1:
        fail("a caller the block already lists is added again")
    tm = values(documents(helm(meta, [*ON, *IDENTITY, *REVIEWS, "--set", "toolchain-manager.klausGateway.url=http://own:1", "--set", "toolchain-manager.klausGateway.audience=own"]))[("HelmRelease", NAME)])
    must_have(tm, ("klausGateway:\n  audience: own\n  url: http://own:1\n",), "the toolchain-manager release values with own klausGateway keys")
    for flags, what in (
        ([*ON, *IDENTITY, *GATEWAY], "reviews off"),
        ([*ON, *IDENTITY, "--set", "klausGateway.reviews.enabled=true", "--set", "components.klaus-gateway.enabled=false"], "klaus-gateway off"),
        ([*ON, *IDENTITY, *REVIEWS, "--set", "components.toolchain-manager.versionRange=>=0.3.0 <0.4.0"], "below the 0.4.0 floor"),
        ([*IDENTITY, *REVIEWS], "the component off"),
    ):
        d = documents(helm(meta, flags))
        if ("HelmRelease", NAME) in d:
            must_lack(values(d[("HelmRelease", NAME)]), ("klausGateway",), f"the toolchain-manager release values with {what}")
        if ("HelmRelease", "klaus-gateway") in d:
            must_lack(values(d[("HelmRelease", "klaus-gateway")]), ("toolchain-manager",), f"the klaus-gateway release values with {what}")
    ok("with klaus-gateway's reviews on, from toolchain-manager 0.4.0: klausGateway.url and .audience derived (own values stand) and the manager's ServiceAccount added to reviews.allowedCallers after the own callers, else the chart's default; nothing with reviews off, the gateway off, below the floor or the component off")

    # --- the manager's own GitHub grants ------------------------------------------
    for flags, what in (([*ON, *IDENTITY], "without the client"), ([*IDENTITY, *GRANTS, *VALKEY_USER], "the component off")):
        d = documents(helm(meta, flags))
        if ("HelmRelease", NAME) in d:
            must_lack(values(d[("HelmRelease", NAME)]), ("authorizationServer", "storage:"), f"the release values {what}")
        must_lack(values(d[("HelmRelease", "agent-platform-connectivity")]), ("toolchainManager:",), f"the connectivity release values {what}")
        must_lack(values(d[("HelmRelease", "valkey")]), ("~default:toolchain-manager:", "app.kubernetes.io/name: toolchain-manager"), f"the valkey release values {what}")
    d = documents(helm(meta, [*ON, *IDENTITY, *GRANTS, *VALKEY_USER]))
    tm = values(d[("HelmRelease", NAME)])
    must_have(tm, (
        "oauth:\n  authorizationServer:\n    enabled: true\n    issuer: https://toolchain-manager.ci.example.com\n"
        "    openIDProvider:\n      client:\n        id: toolchain-manager\n        secretKeyRef:\n          key: dex-client-secret\n"
        "          name: toolchain-manager-dex-client\n      issuer: https://dex.ci.example.com\n",
        "  storage:\n    type: valkey\n    valkey:\n      address: valkey:6379\n      keyPrefix: 'default:toolchain-manager:'\n"
        "      password:\n        secretKeyRef:\n          key: toolchain-manager-password\n          name: valkey-credentials\n"
        "      tls: false\n      username: toolchain-manager\n",
        "github:\n  appInstallURL: \"\"\n  oauth:\n    client:\n      id: Iv1.ci\n      secretKeyRef:\n        key: clientSecret\n        name: toolchain-manager-github\n",
    ), "the release values with the GitHub App's client")
    valkey = values(d[("HelmRelease", "valkey")])
    must_have(valkey, (
        "      toolchain-manager:\n        passwordKey: toolchain-manager-password\n        permissions: resetchannels -@all ~default:toolchain-manager:* +hello",
        "    - matchLabels:\n        app.kubernetes.io/name: toolchain-manager\n      namespace: \"\"\n",
    ), "the valkey release values with the toolchain-manager's user")
    conn = values(d[("HelmRelease", "agent-platform-connectivity")])
    route = ("toolchainManager:\n  connectRoute:\n    hostname: toolchain-manager.ci.example.com\n    name: toolchain-manager\n"
             "    namespace: default\n    pathPrefixes:\n    - /connect/github\n    - /oauth/callback\n    port: 8080\n    service: toolchain-manager\n")
    must_have(conn, (route,), "the connectivity release values with the GitHub App's client")
    with tempfile.NamedTemporaryFile("w", suffix=".yaml") as f:
        f.write(conn)
        f.flush()
        r = subprocess.run([HELM, "template", "t", connectivity, "-f", f.name, "--set", "ingress.parentRefs[0].name=x", "--set", "networkPolicy.flavor=cilium"], capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"the connectivity render with the connect route failed:\n{r.stderr}")
    cd = documents(r.stdout)
    must_have(cd.get(("HTTPRoute", "t-toolchain-manager"), ""), (
        '  hostnames:\n    - "toolchain-manager.ci.example.com"\n',
        '        - path:\n            type: PathPrefix\n            value: "/connect/github"\n        - path:\n            type: PathPrefix\n            value: "/oauth/callback"\n',
        "        - name: toolchain-manager\n          port: 8080\n",
    ), "the connect HTTPRoute")
    if "app.kubernetes.io/name: toolchain-manager" not in cd.get(("CiliumNetworkPolicy", "agent-platform-connectivity-dataplane"), ""):
        fail("the data plane's egress does not reach the toolchain-manager's pods")
    # Own keys stand.
    tm = values(documents(helm(meta, [*ON, *IDENTITY, *GRANTS, *VALKEY_USER,
                                      "--set", "toolchain-manager.oauth.storage.type=memory",
                                      "--set", "toolchain-manager.oauth.authorizationServer.issuer=https://tm.ci.example.com",
                                      "--set", "toolchain-manager.oauth.authorizationServer.openIDProvider.client.id=own"]))[("HelmRelease", NAME)])
    must_have(tm, ("  storage:\n    type: memory\n", "    issuer: https://tm.ci.example.com\n"), "the release values with own OAuth keys")
    must_lack(tm, ("toolchain-manager-dex-client", "type: valkey"), "the release values with own OAuth keys")
    tm = values(documents(helm(meta, [*ON, *IDENTITY, *GRANTS]))[("HelmRelease", NAME)])
    must_have(tm, ("    enabled: true\n    issuer: https://toolchain-manager.ci.example.com\n",), "the release values without the Valkey user")
    must_lack(tm, ("storage:",), "the release values without the Valkey user")
    d = documents(helm(meta, [*ON, *IDENTITY, *GRANTS, "--set", "components.toolchain-manager.targetNamespace=toolchains"]))
    must_have(values(d[("HelmRelease", "agent-platform-connectivity")]), (
        "      additionalPeers:\n      - matchLabels:\n          app.kubernetes.io/name: agentgateway\n        namespace: default\n",
    ), "the MCP backend entry with the manager in its own namespace")
    ok("with github.oauth.client: its own authorization server on https://toolchain-manager.<domain> signing in at the platform's Dex as toolchain-manager, the grants on the platform Valkey as its own ACL user (admitted by the Valkey), the connect route on its host with the data plane's egress and, from another namespace, the gateway admitted; own keys stand; nothing without the client")

    # --- guards --------------------------------------------------------------------
    for flags, needle, what in (
        ([*ON, "--set", "global.identity.issuerUrl=", "--set", "kagent.controller.image.repository=giantswarm/kagent/controller"], "needs the platform's login", "no issuer"),
        ([*ON, "--set", "global.identity.issuerUrl=https://dex.ci.example.com"], "needs the platform's OAuth client", "no OAuth client"),
        ([*ON, *IDENTITY, "--set", "toolchain-manager.additionalSources[0].repository=giantswarm/agent-toolchains",
          "--set", "toolchain-manager.additionalSources[0].registry=x"], "named twice", "a repository named twice"),
        ([*ON, *IDENTITY, "--set", "toolchain-manager.auth.trustedAudiences={own}"], "toolchain-manager.auth is the layout", "the auth block 0.8.0 refuses"),
        ([*ON, *IDENTITY, "--set", "toolchain-manager.muster.mcpServer.requiredAudiences={own}"], "muster.mcpServer.auth.requiredAudiences", "muster.mcpServer.requiredAudiences, which 0.8.0 refuses"),
    ):
        if needle not in helm(meta, flags, expect_fail=True):
            fail(f"the guard for {what} failed for the wrong reason")
        ok(f"guard: {what}")

    # --- the BOM pin ----------------------------------------------------------------
    pin = re.search(rf'^\s*{NAME}:\s*\{{\s*versionRange:\s*"([^"]+)"', open(f"{meta}/examples/customer-bom.yaml").read(), re.M)
    if not pin:
        fail(f"examples/customer-bom.yaml does not pin components.{NAME}")
    d = documents(helm(meta, ["-f", f"{meta}/examples/customer-bom.yaml", *ON, *IDENTITY]))
    if f'semver: "{pin.group(1)}"' not in d[("OCIRepository", NAME)]:
        fail(f"the BOM pin {pin.group(1)} did not reach the OCIRepository")
    ok(f"the BOM pins {pin.group(1)} and the pin reaches the OCIRepository")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1], sys.argv[2]))
