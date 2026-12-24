#!/usr/bin/env python3
"""Assert the connector-manager component (components.connector-manager, giantswarm/giantswarm#39277).

connector-manager creates, changes, suspends, restarts and removes the connectors muster
serves (giantswarm/connector-manager), MCP only through muster. The meta chart carries it as
a component release that is on with muster where a login is known, and derives what the platform already knows
(agent-platform.connectorManager.derived, agent-platform.connectorManager.mcpBackend). Each
case below pins one property of that:

- without a switch it is on with muster and a login (global.identity.issuerUrl or muster's
  own), and off without either;
- off: no release, and nothing of the render names connector-manager (neither
  its roster entry, gatedRoster, nor its block, omitKeys, reaches connectivity);
- on with chart defaults: the catalog's connector-manager source has the 0.6 range,
  the customer BOM pins it to 0.6.1, and the release has no namespaces.flux;
- on with CI values: ONE OCIRepository and ONE
  HelmRelease after muster, the block forwarded with the sign-in derived in
  helm-mcp-lib's oauth layout (oauth.resourceServer.authorizationServers the issuer;
  oauth.authorizationServer.openIDProvider's issuer and client ID from muster's login only
  where global.identity leaves them unset, no client Secret; explicit Dex trustedIssuers
  with the same pod configuration as helm-mcp-lib 0.8.0's implicit trust;
  muster.mcpServer.auth.requiredAudiences from
  global.identity.kubernetes.audiences), namespaces.default muster's namespace, the
  musterPeers muster's pods in muster's namespace, no commit mode, no credential-api;
  connectivity receives the roster entry and exactly the MCP backend entry: the MCP port,
  no ingress policy of its own, the Kubernetes API and the login on Cilium;
- namespaces.selector is the mcpServerNamespaceSelector muster's release gets, with the
  organizations off and on, after the change-over, and with an own selector of muster's;
  with muster serving public-agents (its mcpServerNamespaceSelectors from muster
  5.75.0-rc.1), the organization selector, the list's first entry;
  namespaces.public, where new Public connectors go (connector-manager 0.3.0 and later), is public-agents
  only while the change-over is on and muster serves public-agents (an own empty value
  takes it), and absent otherwise: the organizations off or on, and the change-over with
  muster below 5.75.0-rc.1;
  namespaces.default follows muster.muster.namespace and inKagentNamespace;
- namespaces.flux, the namespace whose organization Kustomizations connector-manager follows
  to commit an organization's connector (giantswarm/connector-manager#86), is
  agentPlatformOrganizations.fluxNamespace with the organizations on, no remote target and a
  connector-manager floor of 0.5.0; absent with fluxNamespace empty, the organizations off, a
  remote target, or a floor below 0.5.0, a 0.5.0 prerelease and gitops.prereleases' widening
  included (the render passes); an own equal value renders, an own empty one is dropped, one
  that differs fails naming the key, with muster off too; the connector-manager chart the
  default range selects renders, from the forwarded values, a Role in that namespace that lists
  Kustomizations and its RoleBinding to the ServiceAccount its Deployment runs as (this pulls
  the chart);
- the governance entry muster gets for connector-manager: the reads list_connectors and
  get_connector are safe, and get_info, which 0.3.0 removed, is not;
- credentials and networkPolicy.credentialAPI, credential-api's manager port, namespace and
  audience, while the operator binds connector-manager to credential-api:manager; none with an
  own credentials.apiURL;
- muster.url and muster.oauthCallbackPath from muster's mcpClient while it is on;
- commit mode (github.tokenExchange) from muster's token broker client connector-manager: the
  client ID is the brokerClients key muster registers, whatever the Secret's client-id, and
  the Secret is in the reference's namespace, else muster's;
- own values stand: the sign-in (the OpenID Provider, the advertised authorization
  servers, the key and credential-api, the login egress following the own issuer),
  muster.url and its callback path, musterPeers, requiredAudiences, the exchange;
- muster off: the registration off, no dependsOn, no namespaces;
- the entry without the chart's NetworkPolicy or its OAuth;
- the connectivity chart's Cilium policy for the connector-manager's pods, rendered from the
  values the connectivity release receives: the kubelet's probes alone while the chart's
  own NetworkPolicy is on, whatever musterPeers says (derived, [] or narrowed: Cilium's
  allowances add up, so muster is admitted only by the chart's own policy), and with that
  policy off muster's pods in muster's namespace on the MCP port too (the release
  namespace, or kagent with inKagentNamespace);
- the guards: no issuer, an own oauth.idp (the 0.1.x layout connector-manager refuses
  from 0.2.0), a differing namespace, selector or public namespace (another one after the
  change-over, public-agents before it, one that is no string), the exchange's broker without
  a baseUrl, with two audiences, another secret key, or a Secret in another namespace than
  the manager's (the reference's, or muster.muster.namespace).

The connectivity chart's handling of the entry's fields is make verify-mcp-backend-netpol's
and make verify-idp-egress's. HELM selects the binary.
"""

from copy import deepcopy
import json
import os
from pathlib import Path, PurePosixPath
import subprocess
import sys
import tempfile

import yaml

HELM = os.environ.get("HELM", "helm")
NAME = "connector-manager"
NS = "agent-platform"
REPOSITORY = "oci://gsoci.azurecr.io/charts/giantswarm"
ON = ["--set", f"components.{NAME}.enabled=true"]
OFF = ["--set", f"components.{NAME}.enabled=false"]
IDENTITY = [
    "--set", "global.domain=ci.example.com",
    "--set", "global.identity.issuerUrl=https://dex.ci.example.com",
    "--set", "global.identity.clientId=platform",
    "--set", "global.identity.existingSecret=platform-oauth",
]
OWN_AUDIENCE = ["--set-json", f'{NAME}.muster.mcpServer.auth.requiredAudiences=["other-audience"]']
# Without global.identity's issuer: the kagent line's controller with the
# extensions needs one, and the skill-manager the login's Secret.
NO_ISSUER = ["--set", "global.identity.issuerUrl=", "--set", "kagent.controller.image.repository=giantswarm/kagent/controller",
             "--set", "components.skill-manager.enabled=false"]
ORGANIZATIONS = ["--set", "agentPlatformOrganizations.enabled=true", "--set", "agentPlatformOrganizations.fluxNamespace=flux-giantswarm",
                 "--set", "agentPlatformOrganizations.fluxSource.name=giantswarm-config",
                 "--set", "kagent.fluxServiceAccountName=kagent-flux", "--set", "llmRouting.enabled=true"]
BROKER = '{"brokerClients":{"connector-manager":{"clientCredentialsSecretRef":{"name":"connector-manager-github-broker"}}},' \
         '"clientAudiences":{"connector-manager":["connector-manager"]},"targets":{"connector-manager":{"grantIssuer":"https://github.com/apps/connectors"}}}'
COMMIT = ["--set", "muster.muster.oauth.server.baseUrl=https://muster.ci.example.com/",
          "--set-json", f"muster.muster.oauth.server.tokenExchangeBroker={BROKER}"]
MUSTER_PEERS = [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": NS}},
                 "podSelector": {"matchLabels": {"app.kubernetes.io/name": "muster"}}}]


def fail(msg: str) -> None:
    sys.exit(f"FAIL: {msg}")


def ok(msg: str) -> None:
    print(f"ok: {msg}")


def helm(meta: str, flags: list, expect_fail: bool = False, *, ci_values: bool = True):
    cmd = [HELM, "template", "t", meta, "-n", NS]
    if ci_values:
        cmd += ["-f", f"{meta}/ci/ci-values.yaml", "--set", "components.flux.enabled=false"]
    cmd += flags
    r = subprocess.run(cmd, capture_output=True, text=True)
    if expect_fail:
        if r.returncode == 0:
            fail(f"the render passed but had to fail: {' '.join(flags)}")
        return r.stderr
    if r.returncode != 0:
        fail(f"the render failed: {' '.join(flags)}\n{r.stderr}")
    return r.stdout


def documents(render: str) -> dict:
    """(kind, name) -> the document."""
    return {(d["kind"], d["metadata"]["name"]): d for d in yaml.safe_load_all(render) if d and "kind" in d}


def releases(meta: str, flags: list) -> dict:
    """HelmRelease name -> its spec, the component on."""
    d = documents(helm(meta, [*ON, *flags]))
    if ("HelmRelease", NAME) not in d:
        fail(f"no HelmRelease {NAME} with {' '.join(flags)}")
    return {name: doc["spec"] for (kind, name), doc in d.items() if kind == "HelmRelease"}


def values(meta: str, flags: list) -> dict:
    """The component release's values, without global."""
    v = dict(releases(meta, flags)[NAME]["values"])
    v.pop("global", None)
    return v


def expect(got, want, what: str) -> None:
    if got != want:
        fail(f"{what}: got {got!r}, want {want!r}")


def connectivity_ingress(meta: str, flags: list) -> list:
    """The ingress of the connectivity chart's Cilium policy for the connector-manager's pods,
    rendered from the values the meta chart gives the connectivity release."""
    conn = releases(meta, [*IDENTITY, "--set", "networkPolicy.flavor=cilium", *flags])["agent-platform-connectivity"]
    return connectivity_policy(meta, conn, "")["ingress"]


def connectivity_policy(meta: str, conn: dict, suffix: str) -> dict:
    name = f"agent-platform-connectivity-mcp-backend-{NAME}{suffix}"
    with tempfile.NamedTemporaryFile("w", suffix=".yaml", delete=False) as f:
        yaml.safe_dump(conn["values"], f)
    try:
        # The meta chart's CI shape leaves the edge and the platform client to
        # the installation; the connectivity chart refuses to render without them.
        chart = os.path.join(os.path.dirname(os.path.abspath(meta)), "agent-platform-connectivity")
        cmd = [HELM, "template", "agent-platform-connectivity", chart, "-n", conn.get("targetNamespace") or NS,
               "-f", f"{chart}/ci/ci-values.yaml", "-f", f.name,
               "--set", "global.identity.clientId=ci", "--set", "global.identity.existingSecret=ci",
               "--set", "gatewayApi.gateway.create=true", "--set", "gatewayApi.gateway.tls.secretName=ci",
               "--api-versions", "kyverno.io/v2/PolicyException",
               "--api-versions", "admissionregistration.k8s.io/v1/MutatingAdmissionPolicy"]
        r = subprocess.run(cmd, capture_output=True, text=True)
    finally:
        os.unlink(f.name)
    if r.returncode != 0:
        fail(f"the connectivity render failed: {name}\n{r.stderr}")
    pols = [d for d in yaml.safe_load_all(r.stdout) if d and d.get("kind") == "CiliumNetworkPolicy" and d["metadata"]["name"] == name]
    if len(pols) != 1:
        fail(f"{len(pols)} CiliumNetworkPolicies {name} render, want one")
    pol = pols[0]
    expect((pol["metadata"]["namespace"], pol["spec"]["endpointSelector"]), (NS, {"matchLabels": {"app.kubernetes.io/name": NAME}}),
           f"the namespace and pods {name} selects")
    return pol["spec"]


def refused(meta: str, flags: list, needle: str, what: str) -> None:
    if needle not in helm(meta, [*ON, *flags], expect_fail=True):
        fail(f"the guard for {what} failed for the wrong reason")
    ok(f"guard: {what}")


def trusted_issuers(vals: dict):
    return vals.get("oauth", {}).get("resourceServer", {}).get("trustedIssuers")


def test_derived_trusted_issuer(meta: str) -> None:
    vals = values(meta, [*IDENTITY, "--set", f"{NAME}.oauth.enabled=true",
                         "--set", "global.identity.issuerUrl=https://dex.ci.example.com:8443/dex/",
                         "--set-json", 'global.identity.kubernetes.audiences=["platform","kube-one","kube-two"]'])
    expect(trusted_issuers(vals), [{
        "issuer": "https://dex.ci.example.com:8443/dex",
        "jwksURI": "https://dex.ci.example.com:8443/dex/keys",
        "openIDProvider": True,
        "acceptedTypHeaders": ["", "JWT"],
        "allowPrivateIPJWKSHosts": ["dex.ci.example.com"],
        "audiences": ["platform", "kube-one", "kube-two"],
    }], "the platform Dex trusted issuer")
    ok("Dex trust uses the normalized issuer, keys endpoint and client and Kubernetes audiences")


def test_trusted_issuer_ca(meta: str) -> None:
    for flags, key in (([], "ca.crt"), (["--set", "global.identity.ca.key=roots.pem"], "roots.pem")):
        vals = values(meta, [*IDENTITY, "--set", "global.identity.ca.secretName=dex-ca", *flags])
        expect([entry.get("certificateAuthority") for entry in trusted_issuers(vals) or []],
               [{"secretKeyRef": {"name": "dex-ca", "key": key}}],
               f"the trusted issuer's CA from global.identity.ca with key {key}")
    ok("Dex trust names the platform CA Secret with the default or configured key")


def test_explicit_trusted_issuers(meta: str) -> None:
    own = [{"issuer": "https://id.ci.example.com", "jwksURI": "https://keys.ci.example.com/jwks",
            "audiences": ["custom"], "acceptedTypHeaders": ["JWT"]}]
    for entries in (own, []):
        vals = values(meta, [*IDENTITY, "--set-json", f"{NAME}.oauth.resourceServer.trustedIssuers={json.dumps(entries)}"])
        expect(trusted_issuers(vals), entries, "an installation's explicit trustedIssuers list")
    ok("an installation's trustedIssuers list is forwarded as written, including an empty list")


def test_approval_skill_uses_etag() -> None:
    skill = Path(__file__).resolve().parents[1] / "skills" / "agent-platform-tools" / "SKILL.md"
    text = skill.read_text(encoding="utf-8")
    if any(key in text for key in ("ifMatch", "precondition_failed")):
        fail("agent-platform-tools still documents the legacy connector concurrency API")
    approval_tool = "`x_connector-manager_set_connector_approval`"
    paragraph = next((p for p in text.split("\n\n") if approval_tool in p), "")
    guidance = " ".join(paragraph.partition(approval_tool)[2].split())
    if ("Pass the `etag` of `get_connector` as `etag`." not in guidance
            or "On `conflict`, read the connector again." not in guidance):
        fail("agent-platform-tools must tell agents to pass get_connector's etag as etag and read again on conflict")
    ok("agent-platform-tools uses etag for connector approval and reads again on conflict")


def test_connector_manager_default_and_bom(meta: str) -> None:
    defaults = [*ON, *IDENTITY]
    d = documents(helm(meta, defaults, ci_values=False))
    source = d[("OCIRepository", NAME)]["spec"]
    expect(source["url"], f"{REPOSITORY}/{NAME}", "the OCIRepository's chart URL")
    expect(source["ref"], {"semver": ">=0.6.1 <0.7.0"}, "the OCIRepository's default range")
    namespaces = d[("HelmRelease", NAME)]["spec"]["values"]["namespaces"]
    expect("flux" in namespaces, False, "the default HelmRelease omits namespaces.flux")

    pinned = documents(helm(meta, [*defaults, "-f", f"{meta}/examples/customer-bom.yaml"], ci_values=False))
    expect(pinned[("OCIRepository", NAME)]["spec"]["ref"]["semver"], "0.6.1", "the customer BOM pin")
    ok("the connector-manager source renders its 0.6 range and BOM pin, with namespaces.flux unset by default")


def flux_values(meta: str, flags: list, prefix: str = "") -> dict:
    """connector-manager's release values with the organizations' Flux namespace set (a remote
    target prefixes the child names)."""
    d = documents(helm(meta, [*ON, *IDENTITY, *ORGANIZATIONS, *flags]))
    hr = d.get(("HelmRelease", f"{prefix}{NAME}"))
    if not hr:
        fail(f"no HelmRelease {prefix}{NAME} with {' '.join(flags)}")
    return hr["spec"]


def test_credential_api(meta: str) -> None:
    """credentials and networkPolicy.credentialAPI while the operator binds connector-manager to
    credential-api:manager; nothing with an own apiURL or without the binding."""
    on = ["--set", "components.credential-api.enabled=true"]

    def settings(flags: list, prefix: str = "") -> tuple:
        vals = flux_values(meta, flags, prefix)["values"]
        return vals.get("credentials"), vals.get("networkPolicy", {}).get("credentialAPI")

    def derived(port: int, ns: str = "agent-platform-credential-api", audience: str = "credential-api") -> tuple:
        return ({"apiURL": f"http://credential-api.{ns}.svc:{port}", "audience": audience},
                {"port": port, "peers": [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": ns}},
                                          "podSelector": {"matchLabels": {"app.kubernetes.io/name": "credential-api"}}}]})

    for versions, port in ((">=0.10.0 <0.11.0", 8080), (">=0.11.0 <0.12.0", 8081)):
        expect(settings([*on, "--set", f"components.credential-api.versionRange={versions}"]), derived(port), f"credential-api {versions}")
    at_011 = [*on, "--set", "components.credential-api.versionRange=>=0.11.0 <0.12.0"]
    expect(settings([*at_011, "--set", "components.credential-api.targetNamespace=own-ns", "--set", "credential-api.audience=own-audience"]),
           derived(8081, "own-ns", "own-audience"), "credential-api's own namespace and audience")
    own = "http://credential-api.agent-platform-credential-api.svc:8080"
    expect(settings([*at_011, "--set", f"{NAME}.credentials.apiURL={own}"]), ({"apiURL": own}, None), "an own credentials.apiURL")
    remote = ["--set", "gitops.target.kubeConfig.secretRef.name=wc-kubeconfig", "--set", "gitops.target.name=wc"]
    for what, flags, prefix in (("credential-api off", [], ""),
                                ("the organizations off", [*at_011, "--set", "agentPlatformOrganizations.enabled=false"], ""),
                                ("a remote target", [*at_011, *remote], "wc-")):
        expect(settings(flags, prefix), (None, None), f"{what}: no credential-api settings")
    ok("credentials and the egress to credential-api follow its version range, namespace and audience while the operator binds "
       "connector-manager; none with an own apiURL, credential-api or the organizations off, or a remote target")


def component_render(spec: dict, version: str) -> list:
    """The connector-manager chart at version (a range selects its newest release), rendered with
    the values the meta chart's HelmRelease forwards, as its documents."""
    with tempfile.TemporaryDirectory() as tmp:
        with open(f"{tmp}/values.yaml", "w", encoding="utf-8") as f:
            yaml.safe_dump(spec["values"], f)
        r = subprocess.run([HELM, "pull", f"{REPOSITORY}/{NAME}", "--version", version, "--untar", "-d", tmp], capture_output=True, text=True)
        if r.returncode != 0:
            fail(f"helm pull {NAME} {version!r}: {r.stderr}")
        r = subprocess.run([HELM, "template", spec["releaseName"], f"{tmp}/{NAME}", "-n", NS, "-f", f"{tmp}/values.yaml"],
                           capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"the {NAME} chart {version!r} refuses the forwarded values:\n{r.stderr}")
    return [d for d in yaml.safe_load_all(r.stdout) if d and "kind" in d]


def test_flux_namespace(meta: str) -> None:
    """namespaces.flux, the organizations' Flux namespace connector-manager follows their
    Kustomizations in (commit mode, connector-manager 0.5.0 and later)."""
    flux = "flux-giantswarm"
    at_floor = ["--set", f"components.{NAME}.versionRange=>=0.5.0 <0.6.0"]
    spec = flux_values(meta, at_floor)
    expect(spec["values"]["namespaces"].get("flux"), flux, "the organizations on, fluxNamespace set, floor 0.5.0: namespaces.flux")
    # Floors above 0.5.0 by SemVer: a later release, a later version's release candidate, a branch
    # build of a later version (its prerelease sorts after 0.5.0 whatever the hash).
    for floor in (">=0.5.1 <0.6.0", ">=0.6.0-rc.1 <0.7.0", "0.5.1-rabc123t20261220120000h1234567"):
        ns = flux_values(meta, ["--set", f"components.{NAME}.versionRange={floor}"])["values"]["namespaces"]
        expect(ns.get("flux"), flux, f"connector-manager range {floor!r}: namespaces.flux")
    ok("namespaces.flux is agentPlatformOrganizations.fluxNamespace with the organizations on, no remote target and a connector-manager floor "
       "of 0.5.0 or later (a later release, release candidate or branch build)")

    remote = ["--set", "gitops.target.kubeConfig.secretRef.name=wc-kubeconfig", "--set", "gitops.target.name=wc"]
    for what, extra, prefix in (
        ("fluxNamespace empty", ["--set", "agentPlatformOrganizations.fluxNamespace="], ""),
        ("the organizations off", ["--set", "agentPlatformOrganizations.enabled=false"], ""),
        ("a remote target", remote, "wc-"),
    ):
        ns = flux_values(meta, [*at_floor, *extra], prefix)["values"]["namespaces"]
        expect("flux" in ns, False, f"{what}: namespaces.flux is absent ({ns})")
    ok("no namespaces.flux with fluxNamespace empty, the organizations off, or a remote target")

    # Floors below 0.5.0, prereleases of 0.5.0 included (they admit release candidates that may not
    # take the key), and 0.5.0 widened by gitops.prereleases to 0.5.0-0.
    for what, extra in (
        (">=0.4.0 <0.6.0", ["--set", f"components.{NAME}.versionRange=>=0.4.0 <0.6.0"]),
        (">=0.4.2 <0.5.0", ["--set", f"components.{NAME}.versionRange=>=0.4.2 <0.5.0"]),
        (">=0.5.0-0 <0.6.0", ["--set", f"components.{NAME}.versionRange=>=0.5.0-0 <0.6.0"]),
        (">=0.5.0-rc.1 <0.6.0", ["--set", f"components.{NAME}.versionRange=>=0.5.0-rc.1 <0.6.0"]),
        ("a branch build of 0.5.0", ["--set", f"components.{NAME}.versionRange=0.5.0-rabc123t20261220120000h1234567"]),
        (">=0.5.0 <0.6.0 widened by gitops.prereleases", [*at_floor, "--set", "gitops.prereleases=true"]),
    ):
        ns = flux_values(meta, extra)["values"]["namespaces"]
        expect("flux" in ns, False, f"connector-manager range {what}, fluxNamespace set: namespaces.flux is absent ({ns})")
    ok("below connector-manager 0.5.0, its release candidates included, nothing is derived and the render passes")

    own = flux_values(meta, [*at_floor, "--set", f"{NAME}.namespaces.flux={flux}"])
    expect(own["values"]["namespaces"].get("flux"), flux, "an own namespaces.flux equal to the derived one")
    # An own empty value is unset: it renders, and nothing empty reaches the release.
    for what, extra in (
        ("fluxNamespace set", []),
        ("fluxNamespace empty", ["--set", "agentPlatformOrganizations.fluxNamespace="]),
        ("muster off", ["--set", "components.muster.enabled=false"]),
    ):
        vals = flux_values(meta, [*at_floor, "--set", f"{NAME}.namespaces.flux=", *extra])["values"]
        want = flux if not extra else None
        expect((vals.get("namespaces") or {}).get("flux"), want, f"an own empty namespaces.flux, {what}: namespaces.flux")
    for what, extra in (
        ("another namespace", ["--set", f"{NAME}.namespaces.flux=elsewhere"]),
        ("one without fluxNamespace", ["--set", f"{NAME}.namespaces.flux={flux}", "--set", "agentPlatformOrganizations.fluxNamespace="]),
        ("one below connector-manager 0.5.0", ["--set", f"{NAME}.namespaces.flux={flux}", "--set", f"components.{NAME}.versionRange=>=0.4.0 <0.6.0"]),
        ("one at a 0.5.0 prerelease floor", ["--set", f"{NAME}.namespaces.flux={flux}", "--set", f"components.{NAME}.versionRange=>=0.5.0-0 <0.6.0"]),
        ("one with muster off", ["--set", f"{NAME}.namespaces.flux={flux}", "--set", "components.muster.enabled=false"]),
    ):
        err = helm(meta, [*ON, *IDENTITY, *ORGANIZATIONS, *at_floor, *extra], expect_fail=True)
        if "connector-manager.namespaces.flux" not in err or "differs" not in err:
            fail(f"an own namespaces.flux, {what}, failed for the wrong reason:\n{err}")
    ok("an own namespaces.flux equal to the derived one renders, an empty one is dropped; one that differs fails naming "
       "connector-manager.namespaces.flux, with muster off too")

    # The chart the default range selects, with the values the release forwards.
    default = flux_values(meta, [])
    rng = documents(helm(meta, [*ON, *IDENTITY, *ORGANIZATIONS]))[("OCIRepository", NAME)]["spec"]["ref"]["semver"]
    docs = component_render(default, rng)
    # The account the workload runs as, not merely a ServiceAccount object of the chart.
    pods = [d["spec"]["template"]["spec"] for d in docs if d["kind"] == "Deployment"]
    if len(pods) != 1:
        fail(f"the {NAME} chart {rng!r} renders {len(pods)} Deployments, want one")
    sa = [pods[0].get("serviceAccountName") or "default"]
    if sa[0] == "default" or not any(d["kind"] == "ServiceAccount" and d["metadata"]["name"] == sa[0] for d in docs):
        fail(f"the {NAME} Deployment runs as {sa[0]!r}, not a ServiceAccount the chart renders")
    roles = [d for d in docs if d["kind"] == "Role" and d["metadata"].get("namespace") == flux
             and any("kustomize.toolkit.fluxcd.io" in r.get("apiGroups", []) and "kustomizations" in r.get("resources", [])
                     and "list" in r.get("verbs", []) for r in d.get("rules") or [])]
    if len(roles) != 1:
        fail(f"the {NAME} chart {rng!r} renders {len(roles)} Roles in {flux} that list Kustomizations, want one")
    bindings = [d for d in docs if d["kind"] == "RoleBinding" and d["metadata"].get("namespace") == flux
                and d["roleRef"] == {"apiGroup": "rbac.authorization.k8s.io", "kind": "Role", "name": roles[0]["metadata"]["name"]}]
    expect([b["subjects"] for b in bindings], [[{"kind": "ServiceAccount", "name": sa[0], "namespace": NS}]],
           f"the RoleBinding in {flux} of that Role, to connector-manager's ServiceAccount")
    ok(f"the {NAME} chart {rng!r} renders a Role in {flux} that lists Kustomizations and its RoleBinding to {NS}/{sa[0]}")


def test_default_follows_muster_and_login(meta: str) -> None:
    dex = "https://dex.ci.example.com"
    cases = [
        ("a platform login", ["--set", f"global.identity.issuerUrl={dex}"], True),
        ("muster's own login", ["--set", f"muster.muster.oauth.server.dex.issuerUrl={dex}"], True),
        ("no login", [], False),
        ("muster off", ["--set", f"global.identity.issuerUrl={dex}", "--set", "components.muster.enabled=false"], False),
    ]
    for case, flags, want in cases:
        d = documents(helm(meta, ["--set", "components.flux.enabled=false", *flags], ci_values=False))
        expect(("HelmRelease", NAME) in d, want, f"{NAME} without a switch: {case}")
    ok(f"without a switch {NAME} is on with muster and a login, and off without either")


def test_trusted_issuer_when_disabled(meta: str) -> None:
    off = helm(meta, [*IDENTITY, *OFF])
    if NAME in off:
        fail(f"the render names {NAME} with its switch off")
    vals = values(meta, [*IDENTITY, "--set", f"{NAME}.oauth.enabled=false"])
    if "trustedIssuers" in vals.get("oauth", {}).get("resourceServer", {}):
        fail("with connector-manager OAuth off, a trusted issuer was written")
    ok("no derived issuer with OAuth off and no connector-manager release with the component off")


def pull_chart(url: str, version: str, directory: Path) -> Path:
    result = subprocess.run([HELM, "pull", url, "--version", version, "--untar", "--untardir", str(directory)],
                            capture_output=True, text=True, timeout=300)
    if result.returncode:
        fail(f"helm pull {NAME} {version}: {result.stderr}")
    return directory / NAME


def connector_manager_pod(chart: Path, release: dict, vals: dict, *values_files: Path,
                          set_values: tuple[str, ...] = ()) -> dict:
    files = [arg for path in values_files for arg in ("-f", str(path))]
    result = subprocess.run([HELM, "template", release["releaseName"], str(chart),
                             "-n", release.get("targetNamespace") or NS, *files, "-f", "-", *set_values],
                            input=yaml.safe_dump(vals), capture_output=True, text=True, timeout=300)
    if result.returncode:
        fail(f"the {NAME} chart refuses the forwarded values:\n{result.stderr}")
    return documents(result.stdout)[("Deployment", release["releaseName"])]["spec"]["template"]["spec"]


def pod_trusted_issuer(chart: Path, release: dict, vals: dict, *values_files: Path,
                       set_values: tuple[str, ...] = ()) -> dict:
    pod = connector_manager_pod(chart, release, vals, *values_files, set_values=set_values)
    container = pod["containers"][0]
    env = {item["name"]: item.get("value") for item in container["env"]}
    issuers = json.loads(env["OAUTH_TRUSTED_ISSUERS"])
    expect(len(issuers), 1, "the number of issuers in the connector-manager pod")
    issuer = issuers[0]
    ca_path = issuer.pop("caFile", None)
    if ca_path is None:
        return issuer
    ca_file = PurePosixPath(ca_path)
    for mount in container["volumeMounts"]:
        mount_path = PurePosixPath(mount["mountPath"])
        if not ca_file.is_relative_to(mount_path):
            continue
        volume = next(vol for vol in pod["volumes"] if vol["name"] == mount["name"])
        for source in volume["projected"]["sources"]:
            for item in source.get("secret", {}).get("items", []):
                if item["path"] == str(ca_file.relative_to(mount_path)):
                    return {**issuer, "caSecretKeyRef": {"name": source["secret"]["name"], "key": item["key"]}}
    fail(f"the pod's CA file {ca_file} has no mounted Secret key")


def test_referenced_trusted_issuers(meta: str, chart: Path, legacy: Path, tmp: Path) -> None:
    own = {
        "issuer": "https://id.ci.example.com", "jwksURI": "https://id.ci.example.com/keys",
        "audiences": ["custom"], "openIDProvider": True,
        "certificateAuthority": {"secretKeyRef": {"name": "own-ca", "key": "roots.pem"}},
    }
    ref = {"kind": "ConfigMap", "name": "installation-oauth", "valuesKey": "oauth.yaml", "optional": True}
    flags = [*IDENTITY, "--set", "global.identity.ca.secretName=dex-ca", "--set", "gitops.namespace=flux-system",
             "--set-json", f"components.{NAME}.valuesFromRefs={json.dumps([ref])}"]
    release = releases(meta, flags)[NAME]
    vals = release["values"]
    expect(trusted_issuers(vals), None, "inline values must leave trust to the referenced settings")
    expect(release["valuesFrom"], [ref], "the installation's values reference")
    override = tmp / "oauth.yaml"
    override.write_text(yaml.safe_dump({"oauth": {"resourceServer": {"trustedIssuers": [own]}}}))
    provider = tmp / "provider.yaml"
    provider_ca = {"name": "referenced-provider-ca", "key": "provider.pem"}
    provider.write_text(yaml.safe_dump({"oauth": {"authorizationServer": {"openIDProvider": {
        "certificateAuthority": {"secretKeyRef": provider_ca},
    }}}}))
    # Apply the ordinary values reference before inline values, as Flux does.
    expect(pod_trusted_issuer(legacy, release, vals, provider)["caSecretKeyRef"],
           provider_ca, "the pod's provider CA from a values reference")
    provider_path = "oauth.authorizationServer.openIDProvider"
    referenced_issuer = "https://referenced-dex.ci.example.com"
    for path, value, field, expected in (
        (f"{provider_path}.issuer", referenced_issuer, "issuer", referenced_issuer),
        (f"{provider_path}.client.id", "provider-client", "audiences", ["provider-client", "kube-original"]),
        (f"{provider_path}.certificateAuthority.secretKeyRef.name", "referenced-provider-ca",
         "caSecretKeyRef", {"name": "referenced-provider-ca", "key": "ca.crt"}),
        ("global.identity.clientId", "referenced-client", "audiences", ["referenced-client", "kube-original"]),
        ("global.identity.ca.secretName", "referenced-platform-ca", "caSecretKeyRef",
         {"name": "referenced-platform-ca", "key": "ca.crt"}),
        ("global.identity.ca.key", "referenced.pem", "caSecretKeyRef", {"name": "dex-ca", "key": "referenced.pem"}),
        ("global.identity.kubernetes.audiences[1]", "kube-appended", "audiences",
         ["platform", "kube-original", "kube-appended"]),
    ):
        literal_ref = {**ref, "targetPath": path, "literal": True}
        literal = releases(meta, [*IDENTITY, "--set", "global.identity.ca.secretName=dex-ca",
                                  "--set-json", 'global.identity.kubernetes.audiences=["kube-original"]',
                                  "--set-json", f"components.{NAME}.valuesFromRefs={json.dumps([literal_ref])}"])[NAME]
        expect(literal["valuesFrom"], [literal_ref], f"the HelmRelease's literal {path} reference")
        expect(trusted_issuers(literal["values"]), None, f"inline trust leaves referenced {path} effective")
        target = literal["valuesFrom"][0]["targetPath"]
        issuer = pod_trusted_issuer(legacy, literal, literal["values"], set_values=("--set-literal", f"{target}={value}"))
        expect(issuer[field], expected, f"the pod's {field} from literal {path}")
    issuer_entry = {"issuer": own["issuer"], "jwksURI": own["jwksURI"], "audiences": own["audiences"]}
    issuer_fields = {"issuer": issuer_entry["issuer"], "jwksURI": issuer_entry["jwksURI"],
                     "audiences[0]": issuer_entry["audiences"][0]}
    literal_refs = [{**ref, "valuesKey": field.split("[")[0], "literal": True,
                     "targetPath": f"oauth.resourceServer.trustedIssuers[0].{field}"} for field in issuer_fields]
    literal_trust = releases(meta, [*IDENTITY,
                                    "--set-json", f"components.{NAME}.valuesFromRefs={json.dumps(literal_refs)}"])[NAME]
    emitted_refs = literal_trust["valuesFrom"]
    expect(emitted_refs, literal_refs, "the HelmRelease's complete literal issuer references")
    expect(trusted_issuers(literal_trust["values"]), None, "inline trust leaves the referenced issuer entry effective")
    literal_overrides = tuple(arg for reference, value in zip(emitted_refs, issuer_fields.values())
                              for arg in ("--set-literal", f"{reference['targetPath']}={value}"))
    expect(pod_trusted_issuer(chart, literal_trust, literal_trust["values"], set_values=literal_overrides),
           issuer_entry, "the pod's trusted issuer assembled from literal references")
    disabled = tmp / "disabled.yaml"
    disabled.write_text(yaml.safe_dump({"oauth": {"enabled": False}}))
    pod = connector_manager_pod(chart, release, vals, disabled)
    if "OAUTH_TRUSTED_ISSUERS" in {item["name"] for item in pod["containers"][0].get("env", [])}:
        fail("the pod has trusted issuers with OAuth disabled by a values reference")
    actual = pod_trusted_issuer(chart, release, vals, override)
    expect(actual, {**{k: v for k, v in own.items() if k != "certificateAuthority"},
                    "caSecretKeyRef": {"name": "own-ca", "key": "roots.pem"}},
           "the pod's trusted issuer from the installation's values reference")

    # A reference can also satisfy an audience the chart's default trust cannot cover.
    custom = releases(meta, [*flags, "--set-json", f'{NAME}.muster.mcpServer.auth.requiredAudiences=["custom"]'])[NAME]
    expect(pod_trusted_issuer(chart, custom, custom["values"], override), actual,
           "the pod's referenced trust covering the custom registration audience")
    ok("referenced values can supply trust, change the provider CA or turn OAuth off in the connector-manager pod")


def test_unrelated_values_reference(meta: str, current: Path, legacy: Path) -> None:
    targets = {"image.name": "installation/connector-manager", "image.tag": "installation",
               "image.pullPolicy": "Always", "image.repository": "example.test/connectors", "image.registry": "example.test",
               "registry.domain": "example.test", "namespaces.flux": "flux-system", "replicaCount": "2",
               "muster.mcpServer.description": "Manage connectors",
               "oauth.authorizationServer.openIDProvider.connectorID": "installation",
               "global.identity.existingSecret": "installation-oauth",
               "muster.mcpServer.labels.team/owner": "platform",
               r"muster.mcpServer.labels.example\.test/owner": "platform",
               "networkPolicy.musterPeers[0].podSelector.matchLabels.app": "muster"}
    for path, value in targets.items():
        ref = {"kind": "ConfigMap", "name": "installation-image", "targetPath": path, "literal": True, "optional": True}
        assert_literal_reference_trust(meta, current, legacy, ref, value)

    ref = {"kind": "ConfigMap", "name": "installation-image", "targetPath": "image.tag", "literal": True}
    scaling_ref = {"kind": "ConfigMap", "name": "installation-scaling", "targetPath": "replicaCount"}
    scaling = releases(meta, [*IDENTITY, "--set-json", f"components.{NAME}.valuesFromRefs={json.dumps([ref, scaling_ref])}"])[NAME]
    expect(trusted_issuers(scaling["values"]), None, "a nonliteral reference may assign additional paths")
    pod = connector_manager_pod(current, scaling, scaling["values"], set_values=("--set", "replicaCount=2,oauth.enabled=false"))
    if "OAUTH_TRUSTED_ISSUERS" in {item["name"] for item in pod["containers"][0].get("env", [])}:
        fail("the pod has trusted issuers with OAuth disabled by nonliteral reference data")
    ok("unrelated literal references preserve pod trust with and without a CA Secret")


def assert_literal_reference_trust(meta: str, current: Path, legacy: Path, ref: dict, value: str) -> None:
    path = ref["targetPath"]
    flags = [*IDENTITY, "--set-json", f"components.{NAME}.valuesFromRefs={json.dumps([ref])}"]
    for ca_flags, ca in (([], None), (["--set", "global.identity.ca.secretName=dex-ca"], {"name": "dex-ca", "key": "ca.crt"})):
        release = releases(meta, [*flags, *ca_flags])[NAME]
        expect(release["valuesFrom"], [ref], "the unrelated Flux reference")
        vals = release["values"]
        expect(len(trusted_issuers(vals) or []), 1, f"derived trust alongside a literal {path} reference")
        # The current and the legacy chart name the image by different keys,
        # and replicaCount is an integer. Render the pod with these optional
        # string references absent.
        override = () if path in ("image.name", "registry.domain", "image.repository", "image.registry", "replicaCount") else ("--set-literal", f"{path}={value}")
        if "\\" in path:
            # Flux handles escaped path separators with Helm's string parser.
            override = ("--set-string", f"{path}={value}")
        actual = pod_trusted_issuer(current, release, vals, set_values=override)
        legacy_values = deepcopy(vals)
        del legacy_values["oauth"]["resourceServer"]["trustedIssuers"]
        expect(actual, pod_trusted_issuer(legacy, release, legacy_values, set_values=override),
               f"pod trust parity with a literal {path} reference")
        expect(actual.get("caSecretKeyRef"), ca, f"pod CA with a literal {path} reference")


def test_google_trusted_issuer(meta: str, legacy: Path) -> None:
    issuer = "https://accounts.google.com"
    for provider_type in ("global.identity.type", f"{NAME}.oauth.authorizationServer.openIDProvider.type"):
        release = releases(meta, [*IDENTITY, "--set", f"global.identity.issuerUrl={issuer}",
                                  "--set", f"{provider_type}=google",
                                  "--set", f"{NAME}.oauth.authorizationServer.openIDProvider.client.id=google-client",
                                  "--set-json", 'global.identity.kubernetes.audiences=["kube-google"]'])[NAME]
        vals = release["values"]
        expect(trusted_issuers(vals), None, f"Google via {provider_type} leaves trust to the published chart")
        expect(pod_trusted_issuer(legacy, release, vals), {
            "issuer": issuer, "jwksURI": "https://www.googleapis.com/oauth2/v3/certs",
            "audiences": ["google-client", "kube-google"], "acceptedTypHeaders": ["JWT"], "openIDProvider": True,
        }, f"the pod's Google trust via {provider_type}")
    ok("Google ID tokens retain the published chart's issuer, keys and audiences")


def test_trusted_issuer_matches_legacy_chart(meta: str, source: dict, release: dict) -> None:
    platform_ca = ["--set", "global.identity.ca.secretName=dex-ca", "--set", "global.identity.ca.key=roots.pem"]
    component = releases(meta, [*IDENTITY, *platform_ca,
                                "--set", f"{NAME}.global.identity.issuerUrl=https://component-dex.ci.example.com/dex//",
                                "--set", f"{NAME}.global.identity.clientId=component-client",
                                "--set-json", f'{NAME}.global.identity.kubernetes.audiences=["component-audience"]',
                                "--set-json", f'{NAME}.muster.mcpServer.auth.requiredAudiences=["component-audience"]',
                                "--set", f"{NAME}.global.identity.ca.secretName=component-ca",
                                "--set", f"{NAME}.global.identity.ca.key=component.pem",
                                "--set", "networkPolicy.flavor=cilium"])
    conn = component["agent-platform-connectivity"]
    entry = conn["values"]["networkPolicy"]["mcpBackends"][NAME]
    expect(entry["identityProvider"], {"provider": "dex", "issuerUrl": "https://component-dex.ci.example.com/dex//"},
           "connectivity uses the component issuer")
    policy = connectivity_policy(meta, conn, "-idp-egress")
    hosts = [fqdn["matchName"] for rule in policy["egress"] for fqdn in rule.get("toFQDNs", [])]
    expect(hosts, ["component-dex.ci.example.com"], "Cilium permits the component JWKS host")
    cases = (
        (release, {"name": "dex-ca", "key": "ca.crt"}, ["platform", "dex-k8s-authenticator"]),
        (releases(meta, [*IDENTITY, *platform_ca,
                         "--set-json", 'global.identity.kubernetes.audiences=["dex-k8s-authenticator",""]',
                         "--set", f"{NAME}.muster.mcpServer.enabled=false"])[NAME],
         {"name": "dex-ca", "key": "roots.pem"}, ["platform", "dex-k8s-authenticator"]),
        (component[NAME],
         {"name": "component-ca", "key": "component.pem"}, ["component-client", "component-audience"]),
        (releases(meta, [*IDENTITY, *platform_ca,
                         "--set", f"{NAME}.oauth.authorizationServer.openIDProvider.certificateAuthority.secretKeyRef.name=provider-ca",
                         "--set", f"{NAME}.oauth.authorizationServer.openIDProvider.certificateAuthority.secretKeyRef.key=provider.pem"])[NAME],
         {"name": "provider-ca", "key": "provider.pem"}, ["platform", "dex-k8s-authenticator"]),
    )
    with tempfile.TemporaryDirectory() as tmp:
        current = pull_chart(source["url"], source["ref"]["semver"], Path(tmp) / "current")
        chart_metadata = yaml.safe_load((current / "Chart.yaml").read_text())
        version = chart_metadata["version"]
        library = next(dep["version"] for dep in chart_metadata["dependencies"] if dep["name"] == "helm-mcp-lib")
        # 0.5.0 is a published reference for 0.8.0 once the selected chart moves on.
        legacy = current if library == "0.8.0" else pull_chart(source["url"], "0.5.0", Path(tmp) / "legacy")
        for case, ca, audiences in cases:
            explicit = pod_trusted_issuer(current, case, case["values"])
            legacy_values = deepcopy(case["values"])
            del legacy_values["oauth"]["resourceServer"]["trustedIssuers"]
            expect(explicit, pod_trusted_issuer(legacy, case, legacy_values),
                   f"the pod's trusted issuer in {NAME} {version} with CA {ca['name']} against helm-mcp-lib 0.8.0")
            expect(explicit["caSecretKeyRef"], ca, "the CA Secret and key mounted in the pod")
            expect(explicit["audiences"], audiences, f"the pod's trusted audiences with CA {ca['name']}")
            pod = connector_manager_pod(current, case, case["values"])
            env = {item["name"]: item.get("value") for item in pod["containers"][0]["env"]}
            expect(env["OAUTH_AUTHORIZATION_SERVERS"], explicit["issuer"], "the pod advertises its trusted issuer by default")

        # A custom list can satisfy a registration outside the default Dex audiences.
        own = {**trusted_issuers(release["values"])[0], "audiences": ["other-audience"]}
        custom = releases(meta, [*IDENTITY, *platform_ca, *OWN_AUDIENCE,
                                 "--set-json", f"{NAME}.oauth.resourceServer.trustedIssuers={json.dumps([own])}"])[NAME]
        expect(pod_trusted_issuer(current, custom, custom["values"])["audiences"], ["other-audience"],
               "the pod's trusted audiences with a custom list")
        test_referenced_trusted_issuers(meta, current, legacy, Path(tmp))
        test_unrelated_values_reference(meta, current, legacy)
        test_google_trusted_issuer(meta, legacy)
    ok(f"{source['url']} {source['ref']['semver']} selected {version} (helm-mcp-lib {library}); pod trust matches helm-mcp-lib 0.8.0")


def dex_resource_server(host: str, client: str, ca: dict | None = None) -> dict:
    issuer = f"https://{host}"
    entry = {
        "issuer": issuer, "jwksURI": f"{issuer}/keys", "openIDProvider": True,
        "acceptedTypHeaders": ["", "JWT"], "allowPrivateIPJWKSHosts": [host],
        "audiences": [client, "dex-k8s-authenticator"],
    }
    if ca:
        entry["certificateAuthority"] = {"secretKeyRef": ca}
    return {"authorizationServers": [issuer], "trustedIssuers": [entry]}


def test_other_connector_writers_refuse(meta: str) -> None:
    flags = [*IDENTITY, "--set", "components.agent-manager.enabled=true"]
    spec = releases(meta, flags)
    muster = spec["muster"]["values"]["muster"]["coreTools"]["mcpserver"]
    expect(muster["readOnly"], True, "muster refuses connector writes while connector-manager is on")
    agent_manager = spec["agent-manager"]["values"]["tenants"]["connectors"]
    expect(agent_manager, muster, "agent-manager refuses connector writes with muster's message")
    for tool in ("create_connector", "update_connector", "delete_connector"):
        expect(f"x_connector-manager_{tool}" in muster["message"], True, f"the message names {tool}")

    d = documents(helm(meta, [*flags, *OFF]))
    expect(("HelmRelease", NAME) in d, False, "connector-manager is off with its switch")
    spec = {name: doc["spec"] for (kind, name), doc in d.items() if kind == "HelmRelease"}
    expect("mcpserver" in spec["muster"]["values"]["muster"].get("coreTools", {}), False,
           "muster writes connectors while connector-manager is off")
    expect("connectors" in spec["agent-manager"]["values"].get("tenants", {}), False,
           "agent-manager writes connectors while connector-manager is off")
    ok("muster and agent-manager refuse connector writes exactly while connector-manager is on")


def main(meta: str) -> int:
    test_other_connector_writers_refuse(meta)
    test_approval_skill_uses_etag()
    test_default_follows_muster_and_login(meta)
    test_connector_manager_default_and_bom(meta)
    test_derived_trusted_issuer(meta)
    test_explicit_trusted_issuers(meta)
    test_trusted_issuer_when_disabled(meta)
    test_trusted_issuer_ca(meta)

    # --- on -------------------------------------------------------------------
    flags = [*IDENTITY, "--set", "global.identity.ca.secretName=dex-ca",
             "--set-json", 'global.identity.kubernetes.audiences=["dex-k8s-authenticator"]']
    d = documents(helm(meta, [*ON, *flags]))
    oci, hr = d.get(("OCIRepository", NAME)), d.get(("HelmRelease", NAME))
    if not oci or not hr:
        fail(f"components.{NAME} on did not render one OCIRepository + one HelmRelease")
    rng = oci["spec"]["ref"]["semver"]
    expect((hr["spec"]["releaseName"], hr["spec"]["dependsOn"]), (NAME, [{"name": "muster"}]), "the HelmRelease's name and dependsOn")
    test_trusted_issuer_matches_legacy_chart(meta, oci["spec"], hr["spec"])
    vals = dict(hr["spec"]["values"])
    if "global" not in vals:
        fail("the release values carry no global")
    vals.pop("global")
    expect(vals, {
        "oauth": {"resourceServer": dex_resource_server("dex.ci.example.com", "platform", {"name": "dex-ca", "key": "ca.crt"})},
        "muster": {"mcpServer": {"auth": {"requiredAudiences": ["dex-k8s-authenticator"]}}},
        "namespaces": {"default": NS},
        "networkPolicy": {"musterPeers": MUSTER_PEERS},
    }, "the release values")
    conn = d[("HelmRelease", "agent-platform-connectivity")]["spec"]["values"]
    expect(conn["components"].get(NAME), {"enabled": True}, "the connectivity roster entry")
    if NAME in conn:
        fail("the connector-manager block reached the connectivity release, whose root schema refuses it")
    expect(conn["networkPolicy"]["mcpBackends"].get(NAME), {
        "namespace": NS, "ports": [8081], "podSelector": {"app.kubernetes.io/name": NAME}, "ingressPolicy": False,
        "kubernetesAPI": True, "identityProvider": {"provider": "dex", "issuerUrl": "https://dex.ci.example.com"},
    }, "networkPolicy.mcpBackends.connector-manager")
    ok("on: one OCIRepository and one HelmRelease after muster, the sign-in derived from global.identity, "
       "muster's namespace and pods, no commit mode; connectivity gets the roster entry and the MCP backend entry (MCP port, no ingress policy, API and login egress)")
    # connector-manager has no get_info from 0.3.0: a safe entry that names it matches no tool.
    governed = d[("HelmRelease", "muster")]["spec"]["values"]["muster"]["governance"]["governedServers"]
    expect([e.get("safe") for e in governed if e.get("role") == "connectorManager"], [["list_connectors", "get_connector"]],
           "muster's governance entry for connector-manager: its safe reads")
    ok("muster governs connector-manager with the safe reads list_connectors and get_connector, without get_info")


    # muster's login names a Secret too: a resource server takes none.
    login = [*NO_ISSUER, "--set", "global.identity.clientId=",
             "--set", "muster.muster.oauth.server.dex.issuerUrl=https://login.ci.example.com/",
             "--set", "muster.muster.oauth.server.dex.clientId=muster-client", "--set", "muster.muster.oauth.server.existingSecret=muster-login"]
    fallback = releases(meta, [*login, "--set", f"{NAME}.global.identity.issuerUrl=https://component.example.com"])
    expect(fallback["agent-platform-connectivity"]["values"]["networkPolicy"]["mcpBackends"][NAME]["identityProvider"],
           {"provider": "dex", "issuerUrl": "https://login.ci.example.com/"}, "egress follows the provider derived from muster")
    expect(trusted_issuers(fallback[NAME]["values"])[0]["issuer"], "https://login.ci.example.com",
           "the provider derived from muster takes precedence over component global values")
    vals = values(meta, login)
    expect(vals["oauth"], {"resourceServer": dex_resource_server("login.ci.example.com", "muster-client"),
                           "authorizationServer": {"openIDProvider": {"issuer": "https://login.ci.example.com/", "client": {"id": "muster-client"}}}},
           "the sign-in from muster's login")
    vals = values(meta, [*login, "--set", "global.identity.clientId=platform"])
    expect(vals["oauth"], {"resourceServer": dex_resource_server("login.ci.example.com", "platform"),
                           "authorizationServer": {"openIDProvider": {"issuer": "https://login.ci.example.com/"}}},
           "the sign-in from muster's login, global.identity naming the client")
    ok("the sign-in from muster's OAuth server where global.identity leaves it unset (the issuer advertised without its trailing slash), "
       "no client Secret")
    # credential-api without an own key (the chart generates it from 0.2.0-rc.10),
    # and an own empty list of authorization servers, which helm-mcp-lib refuses.
    api = "http://credential-api.agent-platform-credential-api.svc:8080"
    vals = values(meta, [*IDENTITY, "--set", f"{NAME}.credentials.apiURL={api}", "--set-json", f"{NAME}.oauth.resourceServer.authorizationServers=[]"])
    expect((vals["oauth"], vals["credentials"]), ({"resourceServer": dex_resource_server("dex.ci.example.com", "platform")}, {"apiURL": api}),
           "credential-api without an own key, and an own empty authorizationServers")
    ok("credential-api without an own key renders and derives no key; an own empty authorizationServers list takes the issuer")

    # --- the namespaces muster serves -------------------------------------------
    # Below muster 5.75.0-rc.1 muster takes one selector.
    below = ["--set", "components.muster.versionRange=>=5.71.0 <6.0.0"]
    for what, extra, selector in (
        ("the organizations off", [], None),
        ("the organizations on, muster below 5.75.0-rc.1", [*ORGANIZATIONS, *below],
         {"matchExpressions": [{"key": "agent-platform.giantswarm.io/organization", "operator": "Exists"}]}),
        ("after the change-over, muster below 5.75.0-rc.1", [*ORGANIZATIONS, *below, "--set", "platformPublicNamespace.changeOver=true"],
         {"matchExpressions": [{"key": "agent-platform.giantswarm.io/organization", "operator": "Exists"}]}),
        ("muster's own selector", ["--set-json", 'muster.muster.mcpServerNamespaceSelector={"matchLabels":{"team":"a"}}'], {"matchLabels": {"team": "a"}}),
        ("muster's own selector {}", ["--set-json", "muster.muster.mcpServerNamespaceSelector={}"], {}),
    ):
        rel = releases(meta, [*IDENTITY, *extra])
        muster = rel["muster"]["values"]["muster"].get("mcpServerNamespaceSelector")
        ns = rel[NAME]["values"]["namespaces"]
        expect(muster, selector, f"{what}: muster's mcpServerNamespaceSelector")
        expect(ns.get("selector"), muster, f"{what}: connector-manager's namespaces.selector against muster's")
        expect(ns["default"], rel["muster"]["targetNamespace"], f"{what}: namespaces.default against muster's namespace")
        # muster serves no public-agents here, so new Public connectors stay in
        # muster's namespace, also after the change-over.
        expect(ns.get("public"), None, f"{what}: namespaces.public")
    # From muster 5.75.0-rc.1, the chart's default range, muster serves
    # public-agents too, by a list (giantswarm/giantswarm#39882);
    # connector-manager takes one selector and keeps the organizations', the
    # list's first entry. It reaches public-agents as its namespaces.public,
    # from the change-over only.
    org = {"matchExpressions": [{"key": "agent-platform.giantswarm.io/organization", "operator": "Exists"}]}
    public = {"matchLabels": {"kubernetes.io/metadata.name": "public-agents"}}
    change_over = ["--set", "platformPublicNamespace.changeOver=true"]
    for what, extra, want_public in (
        ("muster serving public-agents", [], None),
        ("muster serving public-agents, after the change-over", change_over, "public-agents"),
        ("muster serving public-agents, after the change-over, an own empty namespaces.public", [*change_over, "--set", f"{NAME}.namespaces.public="],
         "public-agents"),
    ):
        rel = releases(meta, [*IDENTITY, *ORGANIZATIONS, *extra])
        muster = rel["muster"]["values"]["muster"]
        expect((muster.get("mcpServerNamespaceSelector"), muster.get("mcpServerNamespaceSelectors")), (None, [org, public]), f"{what}: muster's selectors")
        ns = rel[NAME]["values"]["namespaces"]
        expect((ns.get("selector"), ns.get("public")), (org, want_public),
               f"{what}: connector-manager's namespaces.selector (the organization selector) and namespaces.public")
    rel = releases(meta, [*IDENTITY, "--set", "components.muster.inKagentNamespace=true", "--set", "components.kagent.enabled=true", "--set", "kagent.namespaceOverride=kagent"])
    expect(rel[NAME]["values"]["namespaces"], {"default": "kagent"}, "with muster in the kagent namespace, namespaces")
    expect(rel[NAME]["values"]["networkPolicy"]["musterPeers"][0]["namespaceSelector"], {"matchLabels": {"kubernetes.io/metadata.name": "kagent"}},
           "with muster in the kagent namespace, the musterPeers' namespace")
    expect(values(meta, [*IDENTITY, "--set", "muster.muster.namespace=muster-servers"])["namespaces"], {"default": "muster-servers"},
           "with muster.muster.namespace, namespaces")
    ok("namespaces.selector is muster's own (none, the organizations', after the change-over, an installation's), the organizations' while muster "
       "serves public-agents beside them, namespaces.public public-agents only after the change-over with muster serving it, "
       "namespaces.default muster's namespace")

    test_flux_namespace(meta)
    test_credential_api(meta)

    # --- muster's public URL and callback ----------------------------------------
    vals = values(meta, [*IDENTITY, "--set", "muster.muster.oauth.mcpClient.enabled=true", "--set", "muster.muster.oauth.mcpClient.publicUrl=https://muster.ci.example.com",
                         "--set", "muster.muster.oauth.mcpClient.callbackPath=/oauth/cb"])
    expect((vals["muster"].get("url"), vals["muster"].get("oauthCallbackPath")), ("https://muster.ci.example.com", "/oauth/cb"), "muster.url and oauthCallbackPath")
    ok("muster.url and muster.oauthCallbackPath from muster's mcpClient")

    # --- commit mode -----------------------------------------------------------------
    vals = values(meta, [*IDENTITY, *COMMIT])
    expect(vals.get("github"), {"tokenExchange": {"tokenEndpoint": "https://muster.ci.example.com/oauth/token", "audience": NAME,
                                                  "clientID": NAME, "existingSecret": "connector-manager-github-broker"}}, "github.tokenExchange from the broker")
    ref = "muster.muster.oauth.server.tokenExchangeBroker.brokerClients.connector-manager.clientCredentialsSecretRef"
    vals = values(meta, [*IDENTITY, *COMMIT, "--set", f"{ref}.clientIdKey=id", "--set", f"{ref}.namespace={NS}"])
    expect((vals["github"]["tokenExchange"]["clientID"], vals["github"]["tokenExchange"]["existingSecret"]), (NAME, "connector-manager-github-broker"),
           "with the reference's own client ID key and the manager's namespace named, the exchange's client and Secret")
    if "github" in values(meta, [*IDENTITY, *COMMIT, "--set", f"{NAME}.oauth.enabled=false"]):
        fail("with OAuth off, commit mode derives nothing")
    ok("commit mode from muster's broker client connector-manager (the client ID its key, the Secret of the reference), none with OAuth off")

    # --- own values stand ---------------------------------------------------------------
    vals = values(meta, [*IDENTITY, *COMMIT, "--set", "global.identity.ca.secretName=dex-ca",
                         "--set", "muster.muster.oauth.mcpClient.enabled=true", "--set", "muster.muster.oauth.mcpClient.publicUrl=https://muster.ci.example.com",
                         "--set", f"{NAME}.oauth.authorizationServer.openIDProvider.issuer=https://own.example.com",
                         "--set", f"{NAME}.oauth.authorizationServer.openIDProvider.client.id=own",
                         "--set", f"{NAME}.oauth.authorizationServer.openIDProvider.certificateAuthority.secretKeyRef.name=own-ca",
                         "--set-json", f'{NAME}.oauth.resourceServer.authorizationServers=["https://own-as.example.com"]',
                         "--set", f"{NAME}.oauth.encryptionKey.secretKeyRef.name=own-key",
                         "--set", f"{NAME}.credentials.apiURL=http://credential-api.agent-platform-credential-api.svc:8080",
                         "--set", f"{NAME}.muster.url=https://own-muster.example.com",
                         "--set", f"{NAME}.muster.oauthCallbackPath=/own", "--set-json", f"{NAME}.muster.mcpServer.auth.requiredAudiences=[]",
                         "--set-json", f"{NAME}.networkPolicy.musterPeers=[]",
                         "--set", f"{NAME}.github.tokenExchange.tokenEndpoint=https://broker.example.com/token",
                         "--set", f"{NAME}.github.tokenExchange.audience=own-app", "--set", f"{NAME}.github.tokenExchange.existingSecret=own-broker",
                         "--set", f"{NAME}.github.tokenExchange.clientID=own-client"])
    expect(vals["oauth"], {"authorizationServer": {"openIDProvider": {"issuer": "https://own.example.com", "client": {"id": "own"},
                                                                       "certificateAuthority": {"secretKeyRef": {"name": "own-ca"}}}},
                           "resourceServer": {**dex_resource_server("own.example.com", "own", {"name": "own-ca", "key": "ca.crt"}),
                                              "authorizationServers": ["https://own-as.example.com"]},
                           "encryptionKey": {"secretKeyRef": {"name": "own-key"}}}, "the own sign-in")
    expect(vals["credentials"], {"apiURL": "http://credential-api.agent-platform-credential-api.svc:8080"}, "the own credential-api")
    expect(vals["muster"], {"url": "https://own-muster.example.com", "oauthCallbackPath": "/own", "mcpServer": {"auth": {"requiredAudiences": []}}}, "the own muster keys")
    expect(vals["networkPolicy"], {"musterPeers": []}, "the own musterPeers")
    expect(vals["github"], {"tokenExchange": {"tokenEndpoint": "https://broker.example.com/token", "audience": "own-app", "existingSecret": "own-broker",
                                              "clientID": "own-client"}},
           "the own exchange")
    issuer = ["--set", f"{NAME}.oauth.authorizationServer.openIDProvider.issuer=https://own.example.com"]
    rel = releases(meta, [*IDENTITY, "--set", f"{NAME}.global.identity.issuerUrl=https://component.example.com", *issuer])
    expect(rel[NAME]["values"]["oauth"]["resourceServer"], dex_resource_server("own.example.com", "platform"),
           "the authorization servers advertised for the own issuer")
    expect(rel["agent-platform-connectivity"]["values"]["networkPolicy"]["mcpBackends"][NAME]["identityProvider"],
           {"provider": "dex", "issuerUrl": "https://own.example.com"}, "the login egress for the own issuer")
    ok("own values stand: the sign-in (the OpenID Provider, the authorization servers, the key, credential-api; the advertised "
       "issuer and the login egress follow the own issuer), muster.url and its callback, requiredAudiences, musterPeers, the exchange")

    # --- muster off ---------------------------------------------------------------------------
    hr = releases(meta, [*IDENTITY, "--set", "components.muster.enabled=false"])[NAME]
    if hr.get("dependsOn"):
        fail(f"with muster off the release still dependsOn {hr['dependsOn']}")
    expect(hr["values"]["muster"]["mcpServer"].get("enabled"), False, "with muster off, muster.mcpServer.enabled")
    if "namespaces" in hr["values"] or "networkPolicy" in hr["values"]:
        fail("with muster off, no namespaces and no musterPeers")
    ok("muster off: the registration off, no dependsOn, no namespaces")

    # --- the entry without the chart's policy or its OAuth -------------------------------------------
    for flag, want in ((f"{NAME}.networkPolicy.enabled=false", {}), (f"{NAME}.oauth.enabled=false", {"kubernetesAPI": True})):
        conn = releases(meta, [*IDENTITY, "--set", flag])["agent-platform-connectivity"]["values"]
        entry = conn["networkPolicy"]["mcpBackends"][NAME]
        expect({k: v for k, v in entry.items() if k in ("kubernetesAPI", "identityProvider")}, want, f"with {flag}, the entry's egress")
    ok("the entry opens no egress without the chart's NetworkPolicy, and no login without its OAuth")

    # --- the connectivity chart's Cilium policy for the pods ---------------------------------------
    host = {"fromEntities": ["host"]}
    narrowed = '[{"namespaceSelector":{"matchLabels":{"kubernetes.io/metadata.name":"agent-platform"}},"podSelector":{"matchLabels":{"app.kubernetes.io/name":"muster","tier":"canary"}}}]'
    for what, extra in (
        ("derived musterPeers", []),
        ("musterPeers []", ["--set-json", f"{NAME}.networkPolicy.musterPeers=[]"]),
        ("narrowed musterPeers", ["--set-json", f"{NAME}.networkPolicy.musterPeers={narrowed}"]),
    ):
        expect(connectivity_ingress(meta, extra), [host], f"the chart's NetworkPolicy on, {what}: the connectivity chart's ingress for the pods")
    for what, extra, muster_ns in (
        ("muster in the release namespace", [], NS),
        ("muster in the kagent namespace", ["--set", "components.muster.inKagentNamespace=true", "--set", "components.kagent.enabled=true",
                                            "--set", "kagent.namespaceOverride=kagent"], "kagent"),
    ):
        got = connectivity_ingress(meta, ["--set", f"{NAME}.networkPolicy.enabled=false", *extra])
        expect(got, [{"fromEndpoints": [{"matchLabels": {"app.kubernetes.io/name": "muster", "io.kubernetes.pod.namespace": muster_ns}}],
                      "toPorts": [{"ports": [{"port": "8081", "protocol": "TCP"}]}]}, host],
               f"the chart's NetworkPolicy off, {what}: the connectivity chart's ingress for the pods")
    ok("the connectivity chart's Cilium policy admits the kubelet's probes alone while the chart's NetworkPolicy is on (musterPeers derived, [] "
       "or narrowed), and muster in its own namespace on the MCP port too while it is off")

    # --- guards -----------------------------------------------------------------------------------
    for flags, needle, what in (
        (NO_ISSUER, "needs the platform's login", "no issuer"),
        ([*IDENTITY, "--set", "global.identity.clientId=", "--set-json", "global.identity.kubernetes.audiences=[]"],
         "needs a client ID or Kubernetes audiences", "no accepted audiences"),
        ([*IDENTITY, *OWN_AUDIENCE], "requiredAudiences names other-audience", "a required audience outside derived Dex trust"),
        ([*IDENTITY, "--set", f"{NAME}.oauth.idp.issuer=https://dex.ci.example.com"],
         "oauth.idp is the layout of connector-manager 0.1.x", "an own oauth.idp"),
        ([*IDENTITY, "--set", f"{NAME}.namespaces.default=elsewhere"], "differs from muster's namespace", "a differing namespaces.default"),
        ([*IDENTITY, *ORGANIZATIONS, "--set-json", f"{NAME}.namespaces.selector={{}}"], "differs from the mcpServerNamespaceSelector", "a differing namespaces.selector"),
        ([*IDENTITY, *ORGANIZATIONS, "--set", "platformPublicNamespace.changeOver=true", "--set", f"{NAME}.namespaces.public=elsewhere"],
         "namespaces.public (elsewhere) differs", "a namespaces.public other than public-agents after the change-over"),
        ([*IDENTITY, *ORGANIZATIONS, "--set", f"{NAME}.namespaces.public=public-agents"],
         "namespaces.public (public-agents) differs", "namespaces.public public-agents before the change-over"),
        ([*IDENTITY, "--set-json", f"{NAME}.namespaces.public=false"], "namespaces.public (false) differs",
         "a namespaces.public that is no string (the connector-manager chart takes a string only)"),
        ([*IDENTITY, "--set-json", f"muster.muster.oauth.server.tokenExchangeBroker={BROKER}", "--set", "muster.muster.oauth.server.baseUrl="],
         "baseUrl is empty", "a broker without muster's baseUrl"),
        ([*IDENTITY, *COMMIT, "--set-json", 'muster.muster.oauth.server.tokenExchangeBroker.clientAudiences.connector-manager=["a","b"]'],
         "names 2 targets", "a broker client with two audiences"),
        ([*IDENTITY, *COMMIT, "--set", "muster.muster.oauth.server.tokenExchangeBroker.brokerClients.connector-manager.clientCredentialsSecretRef.clientSecretKey=secret"],
         "clientSecretKey is secret", "a broker Secret with another secret key"),
        ([*IDENTITY, *COMMIT, "--set", f"components.{NAME}.targetNamespace=elsewhere"], f"in {NS}, but connector-manager runs in elsewhere",
         "a broker Secret in muster's namespace, the manager in another"),
        ([*IDENTITY, *COMMIT, "--set", "muster.muster.oauth.server.tokenExchangeBroker.brokerClients.connector-manager.clientCredentialsSecretRef.namespace=broker-secrets"],
         f"in broker-secrets, but connector-manager runs in {NS}", "a broker Secret in the reference's own namespace"),
        ([*IDENTITY, *COMMIT, "--set", "muster.muster.namespace=muster-servers"], f"in muster-servers, but connector-manager runs in {NS}",
         "a broker Secret in muster.muster.namespace, where muster reads it"),
    ):
        refused(meta, flags, needle, what)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
