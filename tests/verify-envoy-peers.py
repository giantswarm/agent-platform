#!/usr/bin/env python3
"""Assert every network policy names the owning Gateway of the Envoy pods it selects.

Envoy Gateway runs one proxy Deployment per Gateway and labels its pods with
the Gateway it serves (gateway.envoyproxy.io/owning-gateway-name and
-namespace). A policy that selects `app.kubernetes.io/name: envoy` alone
admits, or reaches, the proxy of every Gateway of that namespace — the
internal Gateway's next to the public one's (giantswarm/agent-platform#1292).

Over the shapes below, in both flavours, every NetworkPolicy and
CiliumNetworkPolicy of the connectivity chart is read:

- every selector (matchLabels) that selects Envoy pods carries both owning
  labels, a selector with one owning label carries the other, and the
  namespace it looks for the pods in is where Envoy Gateway runs the proxy
  (giantswarm/agent-platform#1393): networkPolicy.envoyGateway.proxyNamespace,
  envoy-gateway-system by default (Envoy Gateway's ControllerNamespace deploy
  mode, whatever namespace the Gateway is in), the owning Gateway's own
  namespace when the value is empty (the GatewayNamespace deploy mode);
- each shape's policies select exactly the Gateways the routes they follow
  attach to: the values the chart attaches the routes with
  (global.gatewayApi.parentRefs, ingress.parentRefs, backstage.parentRefs,
  kagent.uiRoute.parentRef, kagent.controllerRoute.parentRef,
  workspaceManager.route.parentRefs), so a policy
  cannot pass by selecting nothing. In the cilium flavour the identity
  provider egress of the managers and the portal follows muster's route
  (ingress.parentRefs, giantswarm/agent-platform#1383), and so does the
  portal's egress to the app-config's hostnames.

Usage: verify-envoy-peers.py CONNECTIVITY_CHART. Needs PyYAML. HELM selects the binary.
"""
import os
import subprocess
import sys

import yaml

from render_model_manager_policy import run as render_with_component_policy

HELM = os.environ.get("HELM", "helm")
ENVOY = "app.kubernetes.io/name"
OWNER = "gateway.envoyproxy.io/owning-gateway-name"
OWNER_NS = "gateway.envoyproxy.io/owning-gateway-namespace"
POLICY_KINDS = ("NetworkPolicy", "CiliumNetworkPolicy")
PREFIX = "agent-platform-connectivity-"

FLEET_APIS = [
    "--api-versions", "kyverno.io/v1",
    "--api-versions", "cilium.io/v2",
    "--api-versions", "monitoring.coreos.com/v1",
    "--api-versions", "gateway.networking.k8s.io/v1",
    "--api-versions", "gateway.envoyproxy.io/v1alpha1",
]
# Makefile.custom.mk's VM, in the release namespace agent-platform.
VM = ["--namespace", "agent-platform", "--set", "kagent.harness.snapshotLocation=s3://ci-agent-snapshots/agents",
      "--set", "kagent.database.postgres.readWriteConnectionStringSecretRef.name=kagent-db", "--set", "substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-db", *FLEET_APIS]
IDENTITY = [
    "--set", "global.domain=ci.example.com", "--set", "global.identity.issuerUrl=https://dex.ci.example.com",
    "--set", "global.identity.clientId=agent-platform", "--set", "global.identity.existingSecret=agent-platform-idp",
]
EG = "envoy-gateway-system"
PUBLIC = ("giantswarm-default", EG)
INTERNAL = ("giantswarm-internal", EG)
# A third Gateway, of a name the fleet does not use: the policies follow the values, not a literal.
CONTROLLER = ("kagent-edge", EG)
# The fleet's two Gateways: the public one is the platform's default parent,
# muster's route sits on the internal one (a private installation).
GATEWAYS = [
    "--set", f"global.gatewayApi.parentRefs[0].name={PUBLIC[0]}", "--set", f"global.gatewayApi.parentRefs[0].namespace={EG}",
    "--set", f"ingress.parentRefs[0].name={INTERNAL[0]}", "--set", f"ingress.parentRefs[0].namespace={EG}",
]
# The cilium identity provider egress of a manager on by default: muster's Gateway (ingress.parentRefs).
IDP = {"model-manager": {INTERNAL}}
SUBSTRATE = ["--set", "components.substrate.enabled=true", "--set", "components.substrate-crds.enabled=true",
             "--set", "components.kagent.enabled=true", "--set", "muster.enabled=true"]
KAGENT_UI = ["--set", "components.kagent.enabled=true", "--set", "kagent.namespaceOverride=kagent",
             "--set", "kagent.oauth2-proxy.enabled=true", "--set", "kagent.uiRoute.enabled=true"]
WORKSPACES = ["--set", "components.workspace-manager.enabled=true", "-f", "tests/fixtures/workspaces-values.yaml"]
# A Gateway outside the Envoy Gateway controller's namespace, every route on it.
EDGE = ("edge", "edge-system")
ON_EDGE = [*VM, *IDENTITY, *SUBSTRATE, *KAGENT_UI, *WORKSPACES, "--set", "components.backstage.enabled=true",
           "--set", "kagent.uiRoute.hostname=kagent.ci.example.com",
           "--set", f"kagent.uiRoute.parentRef.name={EDGE[0]}", "--set", f"kagent.uiRoute.parentRef.namespace={EDGE[1]}",
           "--set", f"global.gatewayApi.parentRefs[0].name={EDGE[0]}", "--set", f"global.gatewayApi.parentRefs[0].namespace={EDGE[1]}"]
ON_EDGE_WANT = {"cilium": {"backstage": {EDGE}, "substrate-atenet-egress": {EDGE}, "oauth2-proxy-ingress": {EDGE},
                           "workspace-manager-ingress": {EDGE}, "model-manager": {EDGE},
                           "workspace-manager-egress": {EDGE}},
                "kubernetes": {"backstage": {EDGE}, "backstage-egress": {EDGE}, "substrate-atenet-egress-egress": {EDGE},
                               "workspace-manager-ingress": {EDGE}}}

# name, flags, flavours, {policy name (less the prefix): {(gateway, namespace), ...}}[, the namespace
# the proxy pods are selected in: EG unless the shape names one, None for the Gateway's own]
SHAPES = [
    ("the portal: its own route on the public Gateway, the app-config's hostnames on muster's internal one",
     [*VM, *IDENTITY, *GATEWAYS, "--set", "components.backstage.enabled=true"],
     {"cilium": {"backstage": {PUBLIC, INTERNAL}, **IDP},
      "kubernetes": {"backstage": {PUBLIC}, "backstage-egress": {INTERNAL}}}),
    ("the portal pinned to the internal Gateway (backstage.parentRefs)",
     [*VM, *IDENTITY, *GATEWAYS, "--set", "components.backstage.enabled=true",
      "--set", f"backstage.parentRefs[0].name={INTERNAL[0]}", "--set", f"backstage.parentRefs[0].namespace={EG}"],
     {"cilium": {"backstage": {INTERNAL}, **IDP},
      "kubernetes": {"backstage": {INTERNAL}, "backstage-egress": {INTERNAL}}}),
    ("the portal's egress to the kagent controller's route on a Gateway of its own (kagent.controllerRoute.parentRef)",
     [*VM, *IDENTITY, *GATEWAYS, "--set", "components.backstage.enabled=true", "--set", "components.kagent.enabled=true",
      "--set", "kagent.controllerRoute.enabled=true", "--set", "kagent.controllerRoute.jwtAuthentication.enabled=false",
      "--set", "kagent.controllerRoute.hostname=agentgateway.ci.example.com",
      "--set", f"kagent.controllerRoute.parentRef.name={CONTROLLER[0]}", "--set", f"kagent.controllerRoute.parentRef.namespace={EG}"],
     {"cilium": {"backstage": {PUBLIC, INTERNAL, CONTROLLER}, **IDP},
      "kubernetes": {"backstage": {PUBLIC}, "backstage-egress": {INTERNAL, CONTROLLER}}}),
    ("the actors' egress gateway: muster's route on the internal Gateway",
     [*VM, *IDENTITY, *GATEWAYS, *SUBSTRATE],
     {"cilium": {"substrate-atenet-egress": {INTERNAL}, **IDP},
      "kubernetes": {"substrate-atenet-egress-egress": {INTERNAL}}}),
    ("the actors' egress gateway: muster's route on a Gateway of another name",
     [*VM, *IDENTITY, *SUBSTRATE, "--set", "ingress.parentRefs[0].name=edge", "--set", f"ingress.parentRefs[0].namespace={EG}"],
     {"cilium": {"substrate-atenet-egress": {("edge", EG)}, "model-manager": {("edge", EG)}},
      "kubernetes": {"substrate-atenet-egress-egress": {("edge", EG)}}}),
    ("kagent's UI: oauth2-proxy behind the UI route's Gateway (kagent.uiRoute.parentRef)",
     [*VM, *IDENTITY, *GATEWAYS, *KAGENT_UI, "--set", "kagent.uiRoute.hostname=kagent.ci.example.com"],
     {"cilium": {"oauth2-proxy-ingress": {PUBLIC}, **IDP}}),
    ("kagent's UI on the internal Gateway",
     [*VM, *IDENTITY, *GATEWAYS, *KAGENT_UI, "--set", "kagent.uiRoute.hostname=kagent.ci.example.com",
      "--set", f"kagent.uiRoute.parentRef.name={INTERNAL[0]}"],
     {"cilium": {"oauth2-proxy-ingress": {INTERNAL}, **IDP}}),
    ("the workspace manager's key-set route on muster's Gateway",
     [*VM, *IDENTITY, *GATEWAYS, *WORKSPACES],
     {"cilium": {"workspace-manager-ingress": {INTERNAL}, "workspace-manager-egress": {INTERNAL}, **IDP},
      "kubernetes": {"workspace-manager-ingress": {INTERNAL}}}),
    ("the workspace manager's key-set route pinned to the public Gateway",
     [*VM, *IDENTITY, *GATEWAYS, *WORKSPACES,
      "--set", f"workspaceManager.route.parentRefs[0].name={PUBLIC[0]}", "--set", f"workspaceManager.route.parentRefs[0].namespace={EG}"],
     {"cilium": {"workspace-manager-ingress": {PUBLIC}, "workspace-manager-egress": {INTERNAL}, **IDP},
      "kubernetes": {"workspace-manager-ingress": {PUBLIC}}}),
    ("every route on a Gateway in edge-system, Envoy Gateway's default deploy mode: the proxy runs in envoy-gateway-system",
     ON_EDGE, ON_EDGE_WANT, EG),
    ("every route on a Gateway in edge-system, the GatewayNamespace deploy mode (proxyNamespace empty): the proxy runs in edge-system",
     [*ON_EDGE, "--set", "networkPolicy.envoyGateway.proxyNamespace="], ON_EDGE_WANT, None),
    ("every route on a Gateway in edge-system, Envoy Gateway run in a namespace of its own (proxyNamespace gateways)",
     [*ON_EDGE, "--set", "networkPolicy.envoyGateway.proxyNamespace=gateways"], ON_EDGE_WANT, "gateways"),
]


def fail(msg: str) -> None:
    sys.exit(f"FAIL: {msg}")


def ok(msg: str) -> None:
    print(f"ok: {msg}")


def render(chart: str, flags: list) -> list:
    result = render_with_component_policy([HELM, "template", "t", chart, *flags], capture_output=True, text=True, check=False)
    if result.returncode != 0:
        fail(f"render of {' '.join(flags)} failed\n{result.stderr}")
    return [d for d in yaml.safe_load_all(result.stdout) if d]


def selectors(node, own_namespace):
    """Every pod selector under node, with the namespace its pods are selected in.

    A NetworkPolicy peer is {namespaceSelector, podSelector}: the namespace is
    the namespaceSelector's kubernetes.io/metadata.name, the policy's own
    without one (None for a namespaceSelector that names no single namespace).
    A Cilium endpoint selector carries its namespace as io.kubernetes.pod.namespace,
    the policy's own without it.
    """
    if isinstance(node, dict):
        if isinstance(node.get("podSelector"), dict) and "matchLabels" in node["podSelector"]:
            namespace = own_namespace
            if "namespaceSelector" in node:
                namespace = ((node["namespaceSelector"] or {}).get("matchLabels") or {}).get("kubernetes.io/metadata.name")
            yield node["podSelector"]["matchLabels"] or {}, namespace
            return
        for key, value in node.items():
            if key == "matchLabels" and isinstance(value, dict):
                yield value, value.get("io.kubernetes.pod.namespace", own_namespace)
            elif key != "namespaceSelector":
                yield from selectors(value, own_namespace)
    elif isinstance(node, list):
        for item in node:
            yield from selectors(item, own_namespace)


def envoy_gateways(policy: dict, where: str, proxy_namespace) -> set:
    """The owning Gateways a policy selects Envoy pods of; fails on a selector without its owner,
    or one that looks for the pods in another namespace than proxy_namespace (the owning
    Gateway's own when None)."""
    found = set()
    # The rules' peers; the policy's own subject (podSelector, endpointSelector) is not a peer.
    rules = {k: v for k, v in (policy.get("spec") or {}).items() if k not in ("podSelector", "endpointSelector")}
    for labels, namespace in selectors(rules, policy["metadata"].get("namespace")):
        owned = OWNER in labels or OWNER_NS in labels
        if labels.get(ENVOY) == "envoy" or owned:
            if not (labels.get(OWNER) and labels.get(OWNER_NS)):
                fail(f"{where}: a selector picks Envoy pods without naming their Gateway "
                     f"({OWNER} and {OWNER_NS}): {labels}")
            expected = proxy_namespace or labels[OWNER_NS]
            if namespace != expected:
                fail(f"{where}: a selector looks for the proxy pods of {labels[OWNER_NS]}/{labels[OWNER]} "
                     f"in the namespace {namespace}, not in {expected}: {labels}")
            found.add((str(labels[OWNER]), str(labels[OWNER_NS])))
    return found


def main(argv: list) -> int:
    if len(argv) != 1:
        sys.exit(__doc__)
    chart = argv[0]
    for name, flags, flavours, *rest in SHAPES:
        proxy_namespace = rest[0] if rest else EG
        for flavour, want in flavours.items():
            docs = render(chart, [*flags, "--set", f"networkPolicy.flavor={flavour}"])
            got = {}
            for doc in docs:
                if doc.get("kind") not in POLICY_KINDS:
                    continue
                where = f"{name}, {flavour}: {doc['kind']} {doc['metadata']['name']}"
                gateways = envoy_gateways(doc, where, proxy_namespace)
                if gateways:
                    got[doc["metadata"]["name"].removeprefix(PREFIX)] = gateways
            if flavour == "cilium" and "model-manager" in want:
                want = {**want, "model-manager-egress": want["model-manager"]}
            if got != want:
                fail(f"{name}, {flavour}: the policies select the Envoy pods of {got}, want {want}")
        ok(f"{name}: " + "; ".join(f"{fl} {sorted(w)}" for fl, w in flavours.items()))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
