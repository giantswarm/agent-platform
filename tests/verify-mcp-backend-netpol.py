#!/usr/bin/env python3
"""Assert the ingress policies of the in-cluster MCP backends (networkPolicy.mcpBackends).

A backend muster registers is reachable only through muster: each entry of
tests/fixtures/mcp-backends-values.yaml renders one policy in the backend's
namespace, named agent-platform-connectivity-mcp-backend-<key>, that admits on
the entry's ports exactly muster from the release namespace, plus the scrapers
(metrics: true) and the entry's additionalPeers; the namespace's own pods on
every port; in the cilium flavour the kubelet's probes (the host entity) on
every port, since a backend may probe on another port than it serves. Nothing renders without entries or with
networkPolicy.enabled off. An entry with ingressPolicy: false (OWN: a backend whose own chart admits its
callers) renders in the cilium flavour a policy of the same name that admits the kubelet's probes (the host
entity) and the entry's additionalPeers on its ports, nothing else: not muster (CLOSED admits the probes
alone, so its own chart's policy stays the only gate for its callers), not the namespace's pods, not the
scrapers of metrics: true (FENCED); and nothing in the kubernetes one. With kubernetesAPI its pods' egress to
the kube-apiserver entity renders in the cilium flavour (-apiserver-egress), and nothing in the kubernetes one.

--cilium also asserts muster's egress there: the union of the policies selecting muster reaches each OWN
entry on its port (8081 and 8082, which musterInClusterMcpPorts does not name), and the other entries on the
ports musterInClusterMcpPorts names and no other (pro's 9090 stays closed, as it was before OWN's kind existed).

--muster-egress asserts the other direction on a kubernetes-flavour render with
agent-manager's MCP endpoint on: every NetworkPolicy that selects muster makes
its egress default-deny beyond their union, so that union must reach
agent-manager on its port, each backend on its ports and DNS — without the
cilium-only supplement and whatever muster's own chart policy opens.

Usage: verify-mcp-backend-netpol.py {--cilium|--kubernetes|--off|--muster-egress} RENDER
"""
import sys

import yaml

RELEASE_NS = "agent-platform"
PREFIX = "agent-platform-connectivity-mcp-backend-"
MUSTER = (RELEASE_NS, {"app.kubernetes.io/name": "muster"})
SCRAPER = ("kube-system", {"app.kubernetes.io/instance": "alloy-metrics"})
ENVOY = ("envoy-gateway-system", {"app.kubernetes.io/name": "envoy"})
# key: (namespace, pod selector, ports, callers besides the namespace's own pods)
WANT = {
    "pagerduty": ("mcp-pagerduty", {}, ["8080"], [MUSTER]),
    "runbooks": ("mcp-runbooks", {"app.kubernetes.io/name": "mcp-runbooks"}, ["8080"], [MUSTER, SCRAPER]),
    "pro": ("mcp-pro", {}, ["8080", "9090"], [MUSTER, ENVOY]),
}
# The entries whose own chart admits their callers (ingressPolicy: false): key, namespace, pod selector,
# ports, additionalPeers (the only callers the connectivity chart admits, beside the kubelet's probes).
CLOSED = ("closed", "mcp-closed", {"app.kubernetes.io/name": "mcp-closed"}, ["8081"], [])
FENCED = ("fenced", "mcp-fenced", {"app.kubernetes.io/name": "mcp-fenced"}, ["8082"], [("kagent", {"app.kubernetes.io/name": "muster"})])
OWN = [CLOSED, FENCED]
APISERVER = f"{PREFIX}{CLOSED[0]}-apiserver-egress"


def fail(msg):
    print(f"FAIL: {msg}")
    sys.exit(1)


def policies(path, egress=False):
    """The entries' ingress policies by name, or with egress their egress policies."""
    with open(path) as f:
        docs = [d for d in yaml.safe_load_all(f) if d]
    return {
        d["metadata"]["name"]: d
        for d in docs
        if d.get("kind") in ("CiliumNetworkPolicy", "NetworkPolicy")
        and d["metadata"]["name"].startswith(PREFIX)
        and d["metadata"]["name"].endswith("-egress") == egress
    }


def cilium_reaches(pols, ns, labels, port):
    """Whether a cilium egress rule of these policies reaches a pod (ns, labels) on a TCP port."""
    for pol in pols:
        for rule in pol["spec"].get("egress") or []:
            ports = [p["port"] for tp in rule.get("toPorts") or [] for p in tp["ports"] if p.get("protocol", "TCP") == "TCP"]
            if rule.get("toPorts") and str(port) not in ports:
                continue
            if "cluster" in (rule.get("toEntities") or []):
                return True
            for sel in rule.get("toEndpoints") or []:
                want = dict(sel.get("matchLabels") or {})
                if want.pop("io.kubernetes.pod.namespace", ns) == ns and all(labels.get(k) == v for k, v in want.items()):
                    return True
    return False


def check_cilium_muster_egress(path):
    """The union of the CiliumNetworkPolicies selecting muster reaches each OWN entry on its ports, the others on 8080 only."""
    with open(path) as f:
        docs = [d for d in yaml.safe_load_all(f) if d]
    pols = [d for d in docs if d.get("kind") == "CiliumNetworkPolicy" and d["metadata"]["namespace"] == RELEASE_NS
            and (d["spec"].get("endpointSelector") or {}).get("matchLabels") == {"app.kubernetes.io/name": "muster"}]
    names = sorted(p["metadata"]["name"] for p in pols)
    for key, ns, selector, ports, _ in OWN:
        for port in ports:
            if not cilium_reaches(pols, ns, selector, port):
                fail(f"muster's cilium egress ({names}) does not reach the {key} backend in {ns} on {port}")
        if cilium_reaches(pols, ns, selector, 9999):
            fail(f"muster's cilium egress ({names}) reaches the {key} backend on a port its entry does not name")
    for key, (ns, selector, ports, _) in WANT.items():
        for port in ports:
            if cilium_reaches(pols, ns, selector, port) != (port == "8080"):
                fail(f"muster's cilium egress ({names}) {'does not reach' if port == '8080' else 'reaches'} the {key} backend in {ns} on {port}: "
                     "an entry with its own ingress policy is reached on musterInClusterMcpPorts (8080) alone")


def check_apiserver(path, flavor):
    """kubernetesAPI: the cilium flavour opens the kube-apiserver entity to CLOSED's pods alone; the kubernetes one renders nothing."""
    pols = policies(path, egress=True)
    if flavor == "kubernetes":
        if pols:
            fail(f"the kubernetes flavour renders {sorted(pols)}, want no egress policy for an entry")
        return
    if sorted(pols) != [APISERVER]:
        fail(f"rendered egress policies {sorted(pols)}, want [{APISERVER}] (kubernetesAPI on {CLOSED[0]} alone)")
    spec = pols[APISERVER]["spec"]
    if pols[APISERVER]["metadata"]["namespace"] != CLOSED[1] or spec["endpointSelector"] != {"matchLabels": CLOSED[2]}:
        fail(f"{APISERVER} selects {spec['endpointSelector']} in {pols[APISERVER]['metadata']['namespace']}, want {CLOSED[2]} in {CLOSED[1]}")
    if spec["egress"] != [{"toEntities": ["kube-apiserver"]}]:
        fail(f"{APISERVER} opens {spec['egress']}, want the kube-apiserver entity alone")


def cilium_peer(sel):
    labels = dict(sel["matchLabels"])
    return labels.pop("io.kubernetes.pod.namespace"), labels


def check_cilium(name, pol, ns, selector, ports, callers):
    spec = pol["spec"]
    if (spec["endpointSelector"] or {}).get("matchLabels", {}) != selector:
        fail(f"{name} selects {spec['endpointSelector']}, want {selector or 'every pod'}")
    rules = spec["ingress"]
    if len(rules) != 3:
        fail(f"{name} carries {len(rules)} ingress rules, want 3 (callers, namespace, probes)")
    callers_rule, own_rule, probe_rule = rules
    got = [cilium_peer(e) for e in callers_rule["fromEndpoints"]]
    if got != callers:
        fail(f"{name} admits {got} on its ports, want {callers}")
    got_ports = [p["port"] for tp in callers_rule["toPorts"] for p in tp["ports"]]
    if got_ports != ports:
        fail(f"{name}: the callers rule opens {got_ports}, want {ports}")
    if own_rule != {"fromEndpoints": [{"matchLabels": {"io.kubernetes.pod.namespace": ns}}]}:
        fail(f"{name}: the namespace rule is {own_rule}, want the namespace's own pods on every port")
    if probe_rule != {"fromEntities": ["host"]}:
        fail(f"{name}: the probe rule is {probe_rule}, want the host entity on every port")


def check_kubernetes(name, pol, ns, selector, ports, callers):
    spec = pol["spec"]
    if (spec["podSelector"] or {}).get("matchLabels", {}) != selector:
        fail(f"{name} selects {spec['podSelector']}, want {selector or 'every pod'}")
    if spec.get("policyTypes") != ["Ingress"]:
        fail(f"{name} has policyTypes {spec.get('policyTypes')}, want [Ingress]")
    rules = spec["ingress"]
    if len(rules) != 2:
        fail(f"{name} carries {len(rules)} ingress rules, want 2 (callers, namespace)")
    callers_rule, own_rule = rules
    got = [
        (p["namespaceSelector"]["matchLabels"]["kubernetes.io/metadata.name"], p["podSelector"]["matchLabels"])
        for p in callers_rule["from"]
    ]
    if got != callers:
        fail(f"{name} admits {got} on its ports, want {callers}")
    got_ports = [str(p["port"]) for p in callers_rule["ports"]]
    if got_ports != ports:
        fail(f"{name}: the callers rule opens {got_ports}, want {ports}")
    if own_rule != {"from": [{"podSelector": {}}]}:
        fail(f"{name}: the namespace rule is {own_rule}, want the namespace's own pods on every port")


def selects(selector, labels):
    """A label selector (matchLabels, matchExpressions with In) against a pod's labels."""
    if any(labels.get(k) != v for k, v in (selector.get("matchLabels") or {}).items()):
        return False
    for e in selector.get("matchExpressions") or []:
        if e["operator"] != "In" or labels.get(e["key"]) not in e["values"]:
            fail(f"the evaluator only reads In expressions, got {e}")
    return True


def peer_admits(peer, ns, labels):
    """One egress `to` peer of a policy in RELEASE_NS against a pod (ns, labels)."""
    if "ipBlock" in peer:
        return False  # an address block is not a pod selection: in-cluster reach is asserted by selector
    nsel = peer.get("namespaceSelector")
    if nsel is None:
        if ns != RELEASE_NS:
            return False
    elif not selects(nsel, {"kubernetes.io/metadata.name": ns}):
        return False
    return selects(peer.get("podSelector") or {}, labels)


def egress_allows(pols, ns, labels, port, protocol="TCP"):
    for pol in pols:
        for rule in pol["spec"].get("egress") or []:
            ports = rule.get("ports")
            if ports and not any(str(p.get("port")) == str(port) and p.get("protocol", "TCP") == protocol for p in ports):
                continue
            peers = rule.get("to")
            if not peers or any(peer_admits(p, ns, labels) for p in peers):
                return True
    return False


def check_muster_egress(path):
    with open(path) as f:
        docs = [d for d in yaml.safe_load_all(f) if d]
    if any(d.get("kind") == "CiliumNetworkPolicy" for d in docs):
        fail("the kubernetes-flavour render carries a CiliumNetworkPolicy")
    muster = {"app.kubernetes.io/name": "muster"}
    pols = [
        d for d in docs
        if d.get("kind") == "NetworkPolicy"
        and d["metadata"]["namespace"] == RELEASE_NS
        and "Egress" in d["spec"].get("policyTypes", [])
        and selects(d["spec"]["podSelector"], muster)
    ]
    names = sorted(p["metadata"]["name"] for p in pols)
    if "agent-platform-connectivity-muster-to-agent-manager" not in names:
        fail(f"the policies selecting muster for egress are {names}: the fixture lost agent-manager's MCP endpoint")
    am = next(d for d in docs if d["metadata"]["name"] == "agent-platform-connectivity-agent-manager-ingress")
    am_labels = am["spec"]["podSelector"]["matchLabels"]
    am_port = am["spec"]["ingress"][0]["ports"][0]["port"]
    if not egress_allows(pols, RELEASE_NS, am_labels, am_port):
        fail(f"muster's egress ({names}) does not reach agent-manager {am_labels} on {am_port}")
    for key, (ns, selector, ports, _) in WANT.items():
        for port in ports:
            if not egress_allows(pols, ns, selector, port):
                fail(f"muster's egress ({names}) does not reach the {key} backend in {ns} on {port}")
    dns = {"k8s-app": "kube-dns"}
    for protocol in ("UDP", "TCP"):
        if not egress_allows(pols, "kube-system", dns, 53, protocol):
            fail(f"muster's egress ({names}) does not reach kube-dns on 53/{protocol}")
    for key, ns, selector, ports, _ in OWN:
        for port in ports:
            if not egress_allows(pols, ns, selector, port):
                fail(f"muster's egress ({names}) does not reach the {key} backend in {ns} on {port}")
    if egress_allows(pols, "mcp-pagerduty", {}, 9999):
        fail(f"muster's egress ({names}) reaches a backend on a port no entry names")
    print(f"OK: muster's kubernetes-flavour egress ({len(pols)} policies) reaches agent-manager, {len(WANT) + len(OWN)} MCP backends and DNS")


def main():
    mode, path = sys.argv[1], sys.argv[2]
    if mode == "--muster-egress":
        check_muster_egress(path)
        return
    pols = policies(path)
    if mode == "--off":
        if pols or policies(path, egress=True):
            fail(f"{sorted(pols) + sorted(policies(path, egress=True))} render, want none")
        print("OK: no MCP backend policy renders")
        return
    kind, check = {
        "--cilium": ("CiliumNetworkPolicy", check_cilium),
        "--kubernetes": ("NetworkPolicy", check_kubernetes),
    }[mode]
    check_apiserver(path, mode[2:])
    if mode == "--cilium":
        check_cilium_muster_egress(path)
    own = [PREFIX + o[0] for o in OWN]
    want = sorted([PREFIX + k for k in WANT] + (own if mode == "--cilium" else []))
    if sorted(pols) != want:
        fail(f"rendered {sorted(pols)}, want {want}")
    if mode == "--cilium":
        for key, ns, selector, ports, peers in OWN:
            name = PREFIX + key
            pol = pols[name]
            rules = []
            if peers:
                rules.append({"fromEndpoints": [{"matchLabels": {**labels, "io.kubernetes.pod.namespace": pns}} for pns, labels in peers],
                              "toPorts": [{"ports": [{"port": p, "protocol": "TCP"} for p in ports]}]})
            rules.append({"fromEntities": ["host"]})
            if (pol["metadata"]["namespace"], pol["spec"]["endpointSelector"], pol["spec"]["ingress"]) != (
                    ns, {"matchLabels": selector}, rules):
                fail(f"{name} is {pol['metadata']['namespace']} {pol['spec']}, want {peers or 'no caller'} on {ports} and the host entity into {selector} in {ns}")
    for key, (ns, selector, ports, callers) in WANT.items():
        name = PREFIX + key
        pol = pols[name]
        if pol["kind"] != kind:
            fail(f"{name} is a {pol['kind']}, not a {kind}")
        if pol["metadata"]["namespace"] != ns:
            fail(f"{name} is in {pol['metadata']['namespace']}, not {ns}")
        check(name, pol, ns, selector, ports, callers)
    cilium = mode == "--cilium"
    print(f"OK: {len(WANT)} MCP backends admit only muster, their namespace and their named callers, "
          f"{CLOSED[0]} {'the kubelet probes alone' if cilium else 'nothing'}, "
          f"{FENCED[0]} {'its additionalPeers and the kubelet probes alone' if cilium else 'nothing'}; "
          f"the kube-apiserver egress {'of ' + CLOSED[0] + ' alone' if cilium else 'none'}"
          f"{f', muster reaches {CLOSED[0]} and {FENCED[0]} on their ports and the others on 8080 alone' if cilium else ''} ({kind})")


if __name__ == "__main__":
    main()
