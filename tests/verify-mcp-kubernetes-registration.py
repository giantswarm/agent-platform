#!/usr/bin/env python3
"""Assert the three shapes of the bundled mcp-kubernetes registration (giantswarm/agent-platform#403).

The connectivity chart registers the bundled mcp-kubernetes with muster
(templates/mcp-kubernetes/mcpserver.yaml); mcp-kubernetes.mcpServer picks the shape:
  - default: the family-less singleton mcp-kubernetes, no management-cluster label,
    no spec.family (unchanged);
  - managementCluster: <name>: a member of muster's kubernetes family, exactly as
    agent-platform-mcps renders one — <name>-mcp-kubernetes, the
    muster.giantswarm.io/management-cluster label, spec.family {name: kubernetes,
    instanceArg: management_cluster}, url and auth unchanged;
  - enabled: false: no MCPServer;
  - displayName (default Kubernetes, the kubernetes family's in agent-platform-mcps)
    is the ui.giantswarm.io/display-name annotation of either shape; empty renders none;
  - description is spec.description of either shape; empty renders none; one over the
    MCPServer CRD's 500 characters fails the render naming the key;
  - a managementCluster that is not a DNS label fails the render naming the key;
  - with the component or muster off nothing renders, whatever the block says;
  - the meta chart forwards the block to the connectivity release and drops it from
    the mcp-kubernetes release's values (the chart validates strictly).

Usage: verify-mcp-kubernetes-registration.py <meta chart dir> <connectivity chart dir>
"""
import subprocess
import sys

import yaml

CONN_BASE = ["--set", "ingress.parentRefs[0].name=x", "--set", "components.mcp-kubernetes.enabled=true", "--set", "components.muster.enabled=true"]
CLUSTER_LABEL = "muster.giantswarm.io/management-cluster"
TIER_LABEL = "agent-platform.giantswarm.io/tool-group"
DISPLAY_NAME = "ui.giantswarm.io/display-name"


def display_name(cr: dict) -> str | None:
    return (cr["metadata"].get("annotations") or {}).get(DISPLAY_NAME)


def fail(msg: str) -> None:
    sys.exit(f"FAIL: {msg}")


def render(chart: str, args: list[str], expect_fail: bool = False) -> list[dict] | str:
    r = subprocess.run(["helm", "template", "t", chart, *args], capture_output=True, text=True)
    if expect_fail:
        if r.returncode == 0:
            fail(f"render with {args} succeeded, want a failure")
        return r.stderr
    if r.returncode != 0:
        fail(f"render with {args} failed:\n{r.stderr}")
    return [d for d in yaml.safe_load_all(r.stdout) if d]


def mcpservers(docs: list[dict]) -> list[dict]:
    return [d for d in docs if d.get("kind") == "MCPServer" and d["metadata"].get("labels", {}).get("muster.giantswarm.io/type") == "mcp-kubernetes"]


def main() -> None:
    meta, conn = sys.argv[1], sys.argv[2]

    default = mcpservers(render(conn, CONN_BASE))
    if len(default) != 1:
        fail(f"default: want one mcp-kubernetes MCPServer, got {len(default)}")
    single = default[0]
    if single["spec"].get("auth", {}).get("forwardToken") is not False:
        fail("OAuth registration must explicitly disable ID-token forwarding")
    if single["metadata"]["name"] != "mcp-kubernetes" or CLUSTER_LABEL in single["metadata"]["labels"] or "family" in single["spec"]:
        fail(f"default: want the family-less singleton mcp-kubernetes, got {single['metadata']} {single['spec']}")
    if single["metadata"]["labels"].get(TIER_LABEL) != "infrastructure":
        fail("default: the singleton lost its infrastructure tool-group label")
    if display_name(single) != "Kubernetes":
        fail(f"default: the singleton's {DISPLAY_NAME} is {display_name(single)!r}, want 'Kubernetes'")

    member = mcpservers(render(conn, CONN_BASE + ["--set", "mcp-kubernetes.mcpServer.managementCluster=agentlab"]))
    if len(member) != 1:
        fail(f"member: want one MCPServer, got {len(member)}")
    m = member[0]
    if m["metadata"]["name"] != "agentlab-mcp-kubernetes":
        fail(f"member: name {m['metadata']['name']}, want agentlab-mcp-kubernetes")
    if m["metadata"]["labels"].get(CLUSTER_LABEL) != "agentlab" or m["metadata"]["labels"].get(TIER_LABEL) != "infrastructure":
        fail(f"member: labels {m['metadata']['labels']}")
    if m["spec"].get("family") != {"name": "kubernetes", "instanceArg": "management_cluster"}:
        fail(f"member: spec.family {m['spec'].get('family')}")
    rest = {k: v for k, v in m["spec"].items() if k != "family"}
    if rest != single["spec"]:
        fail(f"member: spec differs from the singleton's beyond family:\n{rest}\n{single['spec']}")
    if display_name(m) != "Kubernetes":
        fail(f"member: {DISPLAY_NAME} is {display_name(m)!r}, want the kubernetes family's 'Kubernetes'")

    named = mcpservers(render(conn, CONN_BASE + ["--set", "mcp-kubernetes.mcpServer.displayName=Kubernetes (agentlab)"]))
    if len(named) != 1 or display_name(named[0]) != "Kubernetes (agentlab)":
        fail(f"displayName set: want {DISPLAY_NAME} 'Kubernetes (agentlab)', got {[display_name(d) for d in named]}")
    unnamed = mcpservers(render(conn, CONN_BASE + ["--set", "mcp-kubernetes.mcpServer.displayName="]))
    if len(unnamed) != 1 or "annotations" in unnamed[0]["metadata"]:
        fail(f"displayName empty: want no annotations, got {[d['metadata'].get('annotations') for d in unnamed]}")

    if not single["spec"].get("description") or single["spec"].get("description") != m["spec"].get("description"):
        fail(f"description: want the default on both shapes, got {single['spec'].get('description')!r} and {m['spec'].get('description')!r}")
    described = mcpservers(render(conn, CONN_BASE + ["--set", "mcp-kubernetes.mcpServer.description=Probe: resources"]))
    if len(described) != 1 or described[0]["spec"].get("description") != "Probe: resources":
        fail(f"description set: want spec.description 'Probe: resources', got {[d['spec'].get('description') for d in described]}")
    undescribed = mcpservers(render(conn, CONN_BASE + ["--set", "mcp-kubernetes.mcpServer.description="]))
    if len(undescribed) != 1 or "description" in undescribed[0]["spec"]:
        fail(f"description empty: want no spec.description, got {[d['spec'].get('description') for d in undescribed]}")
    err = render(conn, CONN_BASE + ["--set", "mcp-kubernetes.mcpServer.description=" + "x" * 501], expect_fail=True)
    if "mcp-kubernetes.mcpServer.description: 501 characters, want at most 500" not in err:
        fail(f"a 501-character description: the failure does not name the key and the limit:\n{err}")

    if mcpservers(render(conn, CONN_BASE + ["--set", "mcp-kubernetes.mcpServer.enabled=false"])):
        fail("enabled=false: an mcp-kubernetes MCPServer rendered")
    for off in ("components.mcp-kubernetes.enabled=false", "components.muster.enabled=false"):
        if mcpservers(render(conn, CONN_BASE + ["--set", off, "--set", "mcp-kubernetes.mcpServer.managementCluster=agentlab"])):
            fail(f"{off}: an mcp-kubernetes MCPServer rendered")

    err = render(conn, CONN_BASE + ["--set", "mcp-kubernetes.mcpServer.managementCluster=Not_A_Label"], expect_fail=True)
    if "mcp-kubernetes.mcpServer.managementCluster" not in err:
        fail(f"a bad managementCluster: the failure does not name the key:\n{err}")

    docs = render(meta, ["-f", f"{meta}/ci/ci-values.yaml", "--set", "components.flux.enabled=false", "--set", "components.mcp-kubernetes.enabled=true", "--set", "global.domain=example.com", "--set", "ingress.parentRefs[0].name=x", "--set", "mcp-kubernetes.mcpServer.managementCluster=agentlab"])
    releases = {d["metadata"]["name"]: d for d in docs if d.get("kind") == "HelmRelease"}
    if "mcpServer" in releases["mcp-kubernetes"]["spec"].get("values", {}):
        fail("meta: mcp-kubernetes.mcpServer reaches the mcp-kubernetes release")
    oauth = releases["mcp-kubernetes"]["spec"]["values"]["mcpKubernetes"]["oauth"]
    if oauth.get("encryptionKey") is not True or oauth.get("storage", {}).get("type") != "valkey":
        fail("OAuth must default to encrypted shared storage")
    if oauth["storage"]["valkey"].get("url") != "mcp-kubernetes-valkey:6379":
        fail("OAuth must use its isolated Valkey")
    if oauth.get("dex", {}).get("kubernetesAuthenticatorClientID") != "dex-k8s-authenticator":
        fail("OAuth must request the configured Kubernetes audience upstream")
    route = releases["mcp-kubernetes"]["spec"]["values"]["gatewayAPI"]
    if route.get("enabled") is not True or not route.get("httpRoute", {}).get("parentRefs"):
        fail("OAuth must publish its browser endpoints through the public Gateway")
    arguments = ["-f", f"{meta}/ci/ci-values.yaml", "--set", "components.flux.enabled=false", "--set", "components.mcp-kubernetes.enabled=true", "--set", "global.domain=example.com", "--set", "ingress.parentRefs[0].name=x"]
    edge_docs = render(meta, arguments + ["--set", "gatewayApi.gateway.create=true", "--set", "gatewayApi.gateway.tls.secretName=tls", "--set", "ingress.parentRefs=null", "--set", "mcp-kubernetes.mcpKubernetes.oauth.baseURL=https://kubernetes.example.com:8443"])
    edge = next(d["spec"]["values"] for d in edge_docs if d.get("kind") == "HelmRelease" and d["metadata"]["name"] == "mcp-kubernetes")
    if edge["gatewayAPI"]["httpRoute"]["hostnames"] != ["kubernetes.example.com"]:
        fail("the public route must match the issuer hostname without its port")
    if edge["gatewayAPI"]["httpRoute"]["parentRefs"][0].get("sectionName") != "https":
        fail("the chart-owned edge must publish OAuth on its HTTPS listener")
    if not any(peer.get("matchLabels", {}).get("gateway.networking.k8s.io/gateway-name") == "agentgateway" for peer in edge["ciliumNetworkPolicy"]["ingress"]["gatewayPeers"]):
        fail("the Kubernetes MCP must admit its Gateway's data plane")
    own_docs = render(meta, arguments + ["--set", "mcp-kubernetes.gatewayAPI.enabled=false", "--set", "mcp-kubernetes.mcpKubernetes.oauth.storage.valkey.url=external:6379", "--set", "mcp-kubernetes.mcpKubernetes.oauth.storage.valkey.keyPrefix=own:", "--set", "mcp-kubernetes.mcpKubernetes.oauth.dex.kubernetesAuthenticatorClientID=own-audience"])
    own = next(d["spec"]["values"] for d in own_docs if d.get("kind") == "HelmRelease" and d["metadata"]["name"] == "mcp-kubernetes")
    if own["gatewayAPI"]["enabled"] is not False or own["mcpKubernetes"]["oauth"]["storage"]["valkey"]["url"] != "external:6379" or own["mcpKubernetes"]["oauth"]["storage"]["valkey"]["keyPrefix"] != "own:" or own["mcpKubernetes"]["oauth"]["dex"]["kubernetesAuthenticatorClientID"] != "own-audience":
        fail("explicit route, store and Kubernetes audience values must remain effective")
    error = render(meta, arguments + ["--set", "components.mcp-kubernetes-valkey.enabled=false"], expect_fail=True)
    if "mcp-kubernetes OAuth needs shared storage" not in error:
        fail("a missing shared store must fail the render")
    store = releases["mcp-kubernetes-valkey"]["spec"]
    assert store["releaseName"] == "mcp-kubernetes-valkey"
    assert store["values"]["valkey"]["auth"]["usersExistingSecret"] == "mcp-kubernetes-valkey-auth"
    assert oauth["existingSecret"] == "mcp-kubernetes-oauth-credentials"
    assert oauth["storage"]["valkey"]["existingSecret"] == "mcp-kubernetes-valkey-auth"
    assert oauth["storage"]["valkey"]["secretKeyPassword"] == "default"
    readers = store["values"]["ciliumNetworkPolicy"]["ingress"]["clients"]
    assert readers == [{"namespace": "", "matchLabels": {"app.kubernetes.io/name": "mcp-kubernetes"}}]
    assert all(reader.get("matchLabels", {}).get("app.kubernetes.io/name") != "mcp-kubernetes"
               for reader in releases["valkey"]["spec"]["values"]["ciliumNetworkPolicy"]["ingress"]["clients"])
    rotated = render(meta, arguments + ["--set", "mcp-kubernetes-valkey.valkey.auth.usersExistingSecretChecksum=revision-2",
                                        "--set", "mcp-kubernetes.mcpKubernetes.oauth.existingSecretChecksum=revision-2"])
    rotated_values = next(d["spec"]["values"] for d in rotated if d.get("kind") == "HelmRelease" and d["metadata"]["name"] == "mcp-kubernetes")
    assert rotated_values["mcpKubernetes"]["oauth"]["storage"]["valkey"]["existingSecretChecksum"] == "revision-2"
    assert rotated_values["mcpKubernetes"]["oauth"]["existingSecretChecksum"] == "revision-2"
    assert not any(d.get("kind") == "HelmRelease" and d["metadata"]["name"] == "mcp-kubernetes-valkey" for d in own_docs)
    independent = render(meta, arguments + ["--set", "components.valkey.enabled=false"])
    assert any(d.get("kind") == "HelmRelease" and d["metadata"]["name"] == "mcp-kubernetes-valkey" for d in independent)
    store_policy = render(conn, CONN_BASE + ["--set", "components.mcp-kubernetes-valkey.enabled=true",
                                               "--set", "networkPolicy.flavor=kubernetes"])
    policy = next(d for d in store_policy if d.get("kind") == "NetworkPolicy" and d["metadata"]["name"] == "mcp-kubernetes-valkey")
    assert policy["spec"]["podSelector"]["matchLabels"]["app.kubernetes.io/instance"] == "mcp-kubernetes-valkey"
    assert policy["spec"]["ingress"] == [{"from": [{"podSelector": {"matchLabels": {"app.kubernetes.io/name": "mcp-kubernetes"}}}],
                                          "ports": [{"protocol": "TCP", "port": 6379}]}]
    engine = render(meta, arguments + ["--set", "components.flux.enabled=true"])
    teardown = next(d for d in engine if d.get("kind") == "Job" and d["metadata"]["name"].endswith("-teardown-releases"))
    script = teardown["spec"]["template"]["spec"]["containers"][0]["args"][0]
    waves = [line.split()[8:] for line in script.splitlines() if line.startswith("kubectl delete helmreleases.")]
    wave_of = {name: index for index, wave in enumerate(waves) for name in wave}
    assert wave_of["mcp-kubernetes"] < wave_of["mcp-kubernetes-valkey"]
    assert "valkey" in wave_of, "teardown must retain both independent Valkey releases"
    forwarded = releases["agent-platform-connectivity"]["spec"]["values"].get("mcp-kubernetes", {}).get("mcpServer")
    if forwarded != {"managementCluster": "agentlab"}:
        fail(f"meta: the connectivity release carries mcp-kubernetes.mcpServer {forwarded}")

    print("ok: singleton by default, family member with managementCluster, none with enabled=false; the display name and description on both shapes, none when empty; the guards; the meta chart forwards and omits the block")


if __name__ == "__main__":
    main()
