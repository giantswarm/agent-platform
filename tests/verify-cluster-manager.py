#!/usr/bin/env python3
"""Assert the cluster-manager component (components.cluster-manager, giantswarm/agent-platform#316).

cluster-manager is the Agent Platform's cluster write surface (giantswarm/giantswarm#37637;
bumblebee-plans#42 and #46): the clusters and GPU node pools of an installation, MCP only,
every write as the person. The meta chart carries it in model-manager's mold — a
component release with the chart's own MCPServer CR, the identity contract forwarded from
global.*, and the network policies the connectivity chart renders. Each case below pins
one property of that:

- off by default: no release, the roster forwarded to connectivity says
  `cluster-manager: enabled: false`, the two blocks (`cluster-manager:`, `clusterManager:`)
  are held back from the connectivity release (gatedValues), and the connectivity chart
  renders nothing named cluster-manager;
- on: ONE OCIRepository (the catalog's cluster-manager chart on components.cluster-manager.versionRange) and ONE
  HelmRelease that dependsOn muster, with the block forwarded — the pinned Service name,
  oauth on with downstream, the muster registration with forwardToken and the audience
  the kube-apiserver trusts, global injected, modelManager.namespace derived from the
  platform's namespace; the two blocks reach connectivity; nothing else of the render
  moves but the roster entry and the blocks;
- the derived namespace: an own value that agrees passes, one that differs fails naming
  the key; gitops.targetNamespace moves it;
- the connectivity chart on, cilium: the ingress (muster + the kubelet's probes), the
  egress (DNS with the proxy clause, the kube-apiserver entity, the Dex issuer by name,
  the workload clusters' API servers by name and address on their ports, the extra names
  and blocks on 443) and the muster-to policy; kubernetes: the same three as
  NetworkPolicy — the apiserver CIDR, every public destination on the workload ports,
  a narrowed list when cidrs are set;
- the prewarm placeholder's PriorityClass (giantswarm/agent-platform#539): with the
  component on the connectivity chart renders agent-platform-prewarm-placeholder — value
  -1000, preemptionPolicy Never, globalDefault false, the component label, its description
  naming the pool chart's pool.prewarm.priorityClassName — and no other PriorityClass; the
  meta chart forwards the mirrored block; clusterManager.prewarmPriorityClass.enabled:
  false renders none, name and value reach the object; while the component is off no
  PriorityClass renders at all;
- the guards: muster off with the MCPServer on, a missing identity input, a bad CIDR,
  an empty port list, Flux required without the API, a placeholder class at or above
  priority 0 or with a fractional value, a reserved (system-) or malformed class name;
- the target knob stamps spec.kubeConfig.secretRef onto the release like every other;
- the schema refuses a non-boolean toggle;
- examples/customer-bom.yaml pins the exact version and the pin reaches the OCIRepository.

Needs PyYAML. HELM selects the binary.
"""

import json
import os
import re
import subprocess
import sys

import yaml

import floors

from render_model_manager_policy import run as render_with_component_policy

HELM = os.environ.get("HELM", "helm")
NAME = "cluster-manager"
WIRING = "clusterManager"
REPOSITORY = "oci://gsoci.azurecr.io/charts/giantswarm"
CI = ["--set", "components.flux.enabled=false"]
ON = ["--set", f"components.{NAME}.enabled=true"]
IDENTITY = [
    "--set", "global.domain=ci.example.com",
    "--set", "global.identity.issuerUrl=https://dex.ci.example.com",
    "--set", "global.identity.clientId=platform",
    "--set", "global.identity.existingSecret=platform-oauth",
]
# The connectivity chart's minimal on-state: muster on (the default), the
# component on, the identity contract set so the OAuth guard is satisfied.
CONN = ["--set", "ingress.parentRefs[0].name=x", *ON, *IDENTITY]
FLUX_APIS = ["--api-versions", "helm.toolkit.fluxcd.io/v2", "--api-versions", "source.toolkit.fluxcd.io/v1"]
POLICIES = ("ingress", "egress")
# The prewarm placeholder's PriorityClass — the gpu-node-pool chart's default pool.prewarm.priorityClassName (#539).
PRIORITY_CLASS = ("PriorityClass", "agent-platform-prewarm-placeholder")


def fail(msg: str) -> None:
    sys.exit(f"FAIL: {msg}")


def ok(msg: str) -> None:
    print(f"ok: {msg}")


def helm(chart: str, flags: list, expect_fail: bool = False, ci_values: bool = True) -> str:
    cmd = [HELM, "template", "t", chart]
    if ci_values:
        cmd += ["-f", f"{chart}/ci/ci-values.yaml", *CI]
    cmd += flags
    r = render_with_component_policy(cmd, capture_output=True, text=True)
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


def must_have(doc: str, lines: tuple, what: str) -> None:
    for line in lines:
        if line not in doc:
            fail(f"{what} lacks {line!r}:\n{doc}")


def main(meta: str, connectivity: str) -> int:
    rng = floors.range_of(NAME, meta)  # values.yaml's, the one place it is declared
    # --- off by default -------------------------------------------------------
    off = helm(meta, [])
    off_docs = documents(off)
    for kind in ("OCIRepository", "HelmRelease"):
        if (kind, NAME) in off_docs:
            fail(f"components.{NAME} is not off by default: its {kind} rendered")
    conn = off_docs[("HelmRelease", "agent-platform-connectivity")]
    if f"\n      {NAME}:\n        enabled: false\n" not in conn:
        fail(f"the roster forwarded to connectivity does not say {NAME}: enabled: false")
    for block in (NAME, WIRING):
        if re.search(rf"^    {re.escape(block)}:", conn, re.M):
            fail(f"the {block} block reached the connectivity release while the component is off (components.{NAME}.gatedValues)")
    conn_off = helm(connectivity, ["--set", "ingress.parentRefs[0].name=x"], ci_values=False)
    if NAME in conn_off:
        fail(f"the connectivity chart renders something named {NAME} while the component is off")
    if any(kind == "PriorityClass" for kind, _ in documents(conn_off)):
        fail("the connectivity chart renders a PriorityClass while the component is off; the prewarm placeholder's class is the pool releases' dependency and goes with the component (#539)")
    ok("off by default: no release, the roster says so, the two blocks are held back, connectivity renders nothing of it (no PriorityClass either)")

    # --- on --------------------------------------------------------------------
    on_docs = documents(helm(meta, ON))
    for kind in ("OCIRepository", "HelmRelease"):
        if (kind, NAME) not in on_docs:
            fail(f"components.{NAME}.enabled=true rendered no {kind} named {NAME}")
    oci = on_docs[("OCIRepository", NAME)]
    must_have(oci, (f"url: {REPOSITORY}/{NAME}", f'semver: "{rng}"'), "the OCIRepository")
    release_filter = r"^v?[0-9]+\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?$" if "-" in floors.floor(NAME, meta) else ""
    rendered_filter = re.search(r'^    semverFilter: (".*")$', oci, re.M)
    if (json.loads(rendered_filter.group(1)) if rendered_filter else "") != release_filter:
        fail("the OCIRepository must filter release candidates to release tags and stable ranges to no filter")
    if "insecure" in oci:
        fail("the OCIRepository disables registry TLS by default")
    hr = on_docs[("HelmRelease", NAME)]
    must_have(hr, (
        f"releaseName: {NAME}",
        "  dependsOn:\n    - name: muster\n",
        f"    fullnameOverride: {NAME}\n",
        "    installation:\n      name: \"\"\n",
        "    modelManager:\n      namespace: default\n",
        "    oauth:\n      downstream:\n        enabled: true\n      enabled: true\n",
        "    muster:\n      mcpServer:\n        auth:\n          forwardToken: true\n          requiredAudiences:\n          - dex-k8s-authenticator\n        enabled: true\n",
        "\n    global:\n",
    ), "the HelmRelease")
    # No networkPolicy key: cluster-manager 0.4.x's schema is closed and has none (the umbrella renders the policies).
    for absent in ("kubeConfig", "crds:", "postRenderers", "targetNamespace: kube-system", "\n    networkPolicy:"):
        if absent in hr:
            fail(f"the HelmRelease carries {absent.strip()!r}")
    conn_on = on_docs[("HelmRelease", "agent-platform-connectivity")]
    for block in (NAME, WIRING):
        if not re.search(rf"^    {re.escape(block)}:", conn_on, re.M):
            fail(f"the {block} block did not reach the connectivity release with the component on; its wiring reads it")
    must_have(conn_on, ("      prewarmPriorityClass:\n        enabled: true\n        name: agent-platform-prewarm-placeholder\n        value: -1000\n",),
              "the clusterManager block forwarded to the connectivity release (the mirrored prewarm PriorityClass, #539)")
    added = set(on_docs) - set(off_docs)
    if added != {("OCIRepository", NAME), ("HelmRelease", NAME)}:
        fail(f"switching the component on added documents other than its two: {sorted(added)}")
    if set(off_docs) - set(on_docs):
        fail(f"switching the component on removed documents: {sorted(set(off_docs) - set(on_docs))}")
    # muster governs the component's server (muster.governance.governedServers,
    # tests/verify-tool-approval.py): the one entry it gains.
    governed = re.compile(r"^        - role: clusterManager\n(?:          .*\n)*", re.M)
    for key, doc in off_docs.items():
        if key == ("HelmRelease", "agent-platform-connectivity"):
            continue
        on_doc = on_docs[key]
        if key == ("HelmRelease", "model-manager"):
            policies = re.compile(r"^    (?:ciliumNetworkPolicy|networkPolicy):\n(?:      .*\n|\n)*", re.M)
            doc = policies.sub("", doc)
            on_doc = policies.sub("", on_doc)
        if key == ("HelmRelease", "muster"):
            if len(governed.findall(on_doc)) != 1 or governed.search(doc):
                fail("switching the component on must add one governedServers entry for its server to muster's release")
            on_doc = governed.sub("", on_doc)
        if on_doc != doc:
            fail(f"switching the component on changed {key}")
    ok(f"on: one OCIRepository ({rng}) + one HelmRelease dependsOn muster, the block forwarded (Service name, OAuth as the caller, the muster registration, global), the namespace derived, the two blocks reach connectivity; nothing else moved")

    # --- the derived namespace ------------------------------------------------------
    moved = documents(helm(meta, [*ON, "--set", "gitops.targetNamespace=agent-platform"]))[("HelmRelease", NAME)]
    must_have(moved, ("    modelManager:\n      namespace: agent-platform\n",), "the HelmRelease with gitops.targetNamespace")
    helm(meta, [*ON, "--set", f"{NAME}.modelManager.namespace=default"])
    err = helm(meta, [*ON, "--set", f"{NAME}.modelManager.namespace=elsewhere"], expect_fail=True)
    if f"{NAME}.modelManager.namespace (elsewhere) differs" not in err:
        fail(f"a disagreeing {NAME}.modelManager.namespace failed for another reason:\n{err}")
    ok("modelManager.namespace follows the platform's namespace; an own value must agree")

    # --- the target knob ------------------------------------------------------------
    target = documents(helm(meta, [*ON, "--set", "gitops.target.kubeConfig.secretRef.name=wc1-kubeconfig"]))[("HelmRelease", f"t-{NAME}")]
    if "  kubeConfig:\n    secretRef:\n      name: wc1-kubeconfig\n" not in target:
        fail("the target knob did not stamp spec.kubeConfig.secretRef onto the release")
    ok("the target knob stamps kubeConfig.secretRef on the release")

    # --- the schema -----------------------------------------------------------------------
    err = helm(meta, ["--set", f"components.{NAME}.enabled=maybe"], expect_fail=True)
    if NAME not in err:
        fail(f"a non-boolean toggle failed for another reason:\n{err}")
    ok("the schema refuses a non-boolean toggle")

    # --- the BOM ----------------------------------------------------------------------------
    bom_file = f"{meta}/examples/customer-bom.yaml"
    with open(bom_file, encoding="utf-8") as f:
        bom = f.read()
    m = re.search(rf'^\s*{re.escape(NAME)}:\s*\{{\s*versionRange:\s*"(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)"\s*\}}', bom, re.M)
    if not m:
        fail(f"{bom_file} does not pin components.{NAME}.versionRange to an exact version")
    pinned = documents(helm(meta, [*ON, "-f", bom_file]))[("OCIRepository", NAME)]
    if f'semver: "{m.group(1)}"' not in pinned:
        fail(f"the BOM pin {m.group(1)} did not reach the OCIRepository")
    ok(f"the BOM pins {m.group(1)} and the pin reaches the OCIRepository")

    # --- connectivity, cilium -------------------------------------------------------------
    prefix = f"agent-platform-connectivity-{NAME}"
    cilium = documents(helm(connectivity, [*CONN, "--set", "networkPolicy.flavor=cilium",
                                           "--set", f"{WIRING}.networkPolicy.workloadClusters.fqdns[0].matchPattern=api.*.example.com",
                                           "--set", f"{WIRING}.networkPolicy.workloadClusters.cidrs[0]=198.51.100.0/24",
                                           "--set", f"{WIRING}.networkPolicy.egress.fqdns[0].matchName=dex.private.example",
                                           "--set", f"{WIRING}.networkPolicy.egress.cidrs[0]=203.0.113.0/24"], ci_values=False))
    for pol in POLICIES:
        if ("CiliumNetworkPolicy", f"{prefix}-{pol}") not in cilium:
            fail(f"cilium: CiliumNetworkPolicy {prefix}-{pol} missing")
    if ("CiliumNetworkPolicy", f"agent-platform-connectivity-muster-to-{NAME}") not in cilium:
        fail(f"cilium: CiliumNetworkPolicy agent-platform-connectivity-muster-to-{NAME} missing")
    ingress = cilium[("CiliumNetworkPolicy", f"{prefix}-ingress")]
    must_have(ingress, (f"app.kubernetes.io/name: {NAME}\n", "app.kubernetes.io/name: muster\n", "        - host\n        - remote-node\n", '- port: "8080"\n'), "the cilium ingress policy")
    egress = cilium[("CiliumNetworkPolicy", f"{prefix}-egress")]
    must_have(egress, (
        "        - kube-apiserver\n",
        "matchName: dex.ci.example.com\n",
        "matchPattern: api.*.example.com\n",
        "- 198.51.100.0/24\n",
        "matchName: dex.private.example\n",
        "- 203.0.113.0/24\n",
        '- port: "6443"\n',
        "rules:\n            dns:\n",
    ), "the cilium egress policy")
    if egress.count('- port: "443"') < 3:
        fail("cilium egress: the IdP, the workload ports and the extra egress do not all open 443")
    ok("cilium: ingress (muster + probes), egress (DNS proxy, kube-apiserver, the Dex issuer, the workload clusters by name and address on 443/6443, the extra names and blocks), muster-to")

    # --- the provider preset of the workload clusters' API servers (#487) ----------------------
    aws = documents(helm(connectivity, [*CONN, "--set", "networkPolicy.flavor=cilium",
                                        "--set", f"{WIRING}.networkPolicy.workloadClusters.provider=aws"], ci_values=False))
    for pol in (f"{prefix}-egress", "model-manager"):
        must_have(aws[("CiliumNetworkPolicy", pol)], ("matchPattern: '*.*.elb.amazonaws.com'\n", '- port: "6443"\n'), f"{pol} with provider aws")
    if "elb.amazonaws.com" in cilium[("CiliumNetworkPolicy", f"{prefix}-egress")]:
        fail("without a provider the egress names the AWS load balancers")
    bad = helm(connectivity, [*CONN, "--set", "networkPolicy.flavor=cilium", "--set", f"{WIRING}.networkPolicy.workloadClusters.provider=gcp"], expect_fail=True, ci_values=False)
    if "clusterManager.networkPolicy.workloadClusters.provider \"gcp\": want one of aws" not in bad:
        fail(f"an unknown provider is not refused naming the presets: {bad[-400:]}")
    ok("provider aws adds the CAPA API server load balancers (*.*.elb.amazonaws.com) to cluster-manager's and model-manager's egress on 443/6443; none without it; an unknown provider is refused naming the presets")

    # --- the prewarm placeholder's PriorityClass (#539) ---------------------------------------
    pc = cilium.get(PRIORITY_CLASS)
    if not pc:
        fail(f"no PriorityClass {PRIORITY_CLASS[1]} with the component on; the gpu-node-pool chart's prewarm placeholder names it (pool.prewarm.priorityClassName)")
    must_have(pc, ("value: -1000\n", "globalDefault: false\n", "preemptionPolicy: Never\n", f"app.kubernetes.io/component: {NAME}\n", "pool.prewarm.priorityClassName"),
              "the prewarm placeholder's PriorityClass")
    if sum(1 for kind, _ in cilium if kind == "PriorityClass") != 1:
        fail(f"more than one PriorityClass with the component on: {sorted(name for kind, name in cilium if kind == 'PriorityClass')}")
    none = documents(helm(connectivity, [*CONN, "--set", f"{WIRING}.prewarmPriorityClass.enabled=false"], ci_values=False))
    if any(kind == "PriorityClass" for kind, _ in none):
        fail(f"{WIRING}.prewarmPriorityClass.enabled: false still renders a PriorityClass")
    renamed = documents(helm(connectivity, [*CONN, "--set", f"{WIRING}.prewarmPriorityClass.name=lab-placeholder", "--set", f"{WIRING}.prewarmPriorityClass.value=-7"], ci_values=False))
    lab = renamed.get(("PriorityClass", "lab-placeholder"))
    if not lab or PRIORITY_CLASS in renamed:
        fail(f"{WIRING}.prewarmPriorityClass.name should rename the class: {sorted(name for kind, name in renamed if kind == 'PriorityClass')}")
    must_have(lab, ("value: -7\n", "preemptionPolicy: Never\n"), "the renamed PriorityClass")
    ok(f"the prewarm placeholder's PriorityClass {PRIORITY_CLASS[1]}: -1000, Never, not the global default, the component label, the pool chart's value named; the only PriorityClass; enabled: false renders none; name and value reach the object")

    # --- model-manager reaches the Hugging Face Hub for the kserve backend cluster-manager registers (#494) ---
    mm_egress = cilium.get(("CiliumNetworkPolicy", "model-manager"))
    if not mm_egress:
        fail("cilium: model-manager's egress policy missing")
    must_have(mm_egress, ("matchName: huggingface.co\n",), "model-manager's egress with cluster-manager on (the runtime-registered kserve backend needs the hub)")
    mm_off = documents(conn_off).get(("CiliumNetworkPolicy", "model-manager"), "")
    if "huggingface.co" in mm_off:
        fail("model-manager's egress opens the Hugging Face Hub with neither a static kserve backend nor cluster-manager")
    ok("model-manager's egress: the Hugging Face Hub by name with cluster-manager on, not without a kserve backend")

    # --- model-manager reads model images for the fit check of an oci:// preset (#871) ---
    must_have(mm_egress, ("matchName: gsoci.azurecr.io\n", "matchPattern: '*.blob.core.windows.net'\n"),
              "model-manager's egress with cluster-manager on (check_fit reads the model image's manifest, config and config.json)")
    if "gsoci.azurecr.io" in mm_off or "blob.core.windows.net" in mm_off:
        fail("model-manager's egress opens the model registry with neither a static kserve backend nor cluster-manager")
    mirror = documents(helm(connectivity, [*CONN, "--set", "networkPolicy.flavor=cilium",
                                           "--set", "modelManager.networkPolicy.registry.fqdns[0].matchName=registry.mirror.example",
                                           "--set", "modelManager.networkPolicy.registry.cidrs[0]=203.0.113.0/24",
                                           "--set", "modelManager.networkPolicy.registry.ports={5000}"], ci_values=False))
    mm_mirror = mirror[("CiliumNetworkPolicy", "model-manager")]
    must_have(mm_mirror, ("matchName: registry.mirror.example\n", "- 203.0.113.0/24\n"), "model-manager's egress with a registry mirror")
    # registry.ports: the mirror's own port on both the names and the blocks (gitops.mirror host:port).
    reg_rules = re.findall(r"(?:matchName: registry\.mirror\.example|- 203\.0\.113\.0/24)\n(?:.*\n)*?\s+- port: \"(\d+)\"", mm_mirror)
    if reg_rules != ["5000", "5000"]:
        fail(f"modelManager.networkPolicy.registry.ports does not open the registry's names and blocks on its port: {reg_rules}")
    if "gsoci.azurecr.io" in mm_mirror or "blob.core.windows.net" in mm_mirror:
        fail("a modelManager.networkPolicy.registry.fqdns mirror does not replace the gsoci list")
    ok("model-manager's egress: gsoci.azurecr.io and its blob storage by name on 443 with cluster-manager on, not without a kserve backend; a mirror replaces the list, on registry.ports")

    # --- model-manager reaches the workload clusters' API servers its kserve backends target (#687) ---
    # Nothing set on model-manager: its egress follows clusterManager.networkPolicy.workloadClusters (the
    # cilium render above sets fqdns api.*.example.com and cidrs 198.51.100.0/24), on the same ports.
    must_have(mm_egress, ("matchPattern: api.*.example.com\n", "- 198.51.100.0/24\n", '- port: "6443"\n'),
              "model-manager's egress: the workload clusters derived from cluster-manager's")
    if "api.*.example.com" in mm_off or "198.51.100.0/24" in mm_off:
        fail("model-manager's egress opens the workload clusters with neither a static kserve backend nor cluster-manager")
    own = documents(helm(connectivity, [*CONN, "--set", "networkPolicy.flavor=cilium",
                                        "--set", f"{WIRING}.networkPolicy.workloadClusters.fqdns[0].matchPattern=api.*.example.com",
                                        "--set", "modelManager.networkPolicy.workloadClusters.fqdns[0].matchName=api.override.example",
                                        "--set", "modelManager.networkPolicy.workloadClusters.ports[0]=8443"], ci_values=False))
    mm_own = own[("CiliumNetworkPolicy", "model-manager")]
    must_have(mm_own, ("matchName: api.override.example\n", '- port: "8443"\n'), "model-manager's egress with its own workloadClusters")
    if "api.*.example.com" in mm_own:
        fail("an explicit modelManager.networkPolicy.workloadClusters does not replace cluster-manager's value")
    must_have(own[("CiliumNetworkPolicy", f"{prefix}-egress")], ("matchPattern: api.*.example.com\n",), "cluster-manager's egress, untouched by model-manager's value")
    ok("model-manager's egress: the workload clusters' API servers by name and address on 443/6443, derived from cluster-manager's; an explicit value replaces it; none without a kserve backend")

    # --- connectivity, kubernetes -----------------------------------------------------
    k8s = documents(helm(connectivity, [*CONN, "--set", "networkPolicy.flavor=kubernetes"], ci_values=False))
    for pol in POLICIES:
        if ("NetworkPolicy", f"{prefix}-{pol}") not in k8s:
            fail(f"kubernetes: NetworkPolicy {prefix}-{pol} missing")
    if ("NetworkPolicy", f"agent-platform-connectivity-muster-to-{NAME}") not in k8s:
        fail(f"kubernetes: NetworkPolicy agent-platform-connectivity-muster-to-{NAME} missing")
    egress = k8s[("NetworkPolicy", f"{prefix}-egress")]
    must_have(egress, ("cidr: 0.0.0.0/0\n", "- port: 6443\n", "k8s-app\n"), "the kubernetes egress policy")
    if egress.count("cidr: 0.0.0.0/0") != 2:
        fail("kubernetes egress: expected every public destination twice (the workload ports, the IdP on 443)")
    narrowed = documents(helm(connectivity, [*CONN, "--set", "networkPolicy.flavor=kubernetes",
                                             "--set", f"{WIRING}.networkPolicy.workloadClusters.cidrs[0]=198.51.100.0/24"], ci_values=False))[("NetworkPolicy", f"{prefix}-egress")]
    must_have(narrowed, ('cidr: "198.51.100.0/24"\n',), "the narrowed kubernetes egress policy")
    if narrowed.count("cidr: 0.0.0.0/0") != 1:
        fail("kubernetes egress with workload cidrs: the workload rule still opens every public destination")
    mm_narrowed = documents(helm(connectivity, [*CONN, "--set", "networkPolicy.flavor=kubernetes",
                                                "--set", f"{WIRING}.networkPolicy.workloadClusters.cidrs[0]=198.51.100.0/24"], ci_values=False))[("NetworkPolicy", "model-manager")]
    must_have(mm_narrowed, ('cidr: 198.51.100.0/24\n', "- port: 6443\n"), "model-manager's kubernetes egress with cluster-manager's workload cidrs")
    # The registry follows the Hugging Face cidrs convention (#871): the world on 443 stays open until both
    # lists narrow it; with registry.cidrs set its blocks render on 443.
    def mm_k8s(*flags: str) -> str:
        return documents(helm(connectivity, [*CONN, "--set", "networkPolicy.flavor=kubernetes", "--set", "model-manager.oauth.enabled=false", *flags],
                              ci_values=False))[("NetworkPolicy", "model-manager")]
    # The world rule on 443 is the unquoted 0.0.0.0/0 (the workload clusters' rule quotes its block); without
    # oauth only the hub and the registry hold it open.
    def public_hub_access(policy):
        return any(any(peer.get("ipBlock", {}).get("cidr") == "0.0.0.0/0" for peer in rule.get("to", []))
                   and {port["port"] for port in rule.get("ports", [])} == {443}
                   for rule in yaml.safe_load(policy)["spec"]["egress"])
    hf_only = mm_k8s("--set", "modelManager.networkPolicy.huggingFace.cidrs[0]=192.0.2.0/24")
    if not public_hub_access(hf_only):
        fail("kubernetes: model-manager's egress with only huggingFace.cidrs no longer opens every public destination on 443 for the registry")
    both = mm_k8s("--set", "modelManager.networkPolicy.huggingFace.cidrs[0]=192.0.2.0/24",
                  "--set", "modelManager.networkPolicy.registry.cidrs[0]=203.0.113.0/24")
    must_have(both, ('cidr: 203.0.113.0/24\n', 'cidr: 192.0.2.0/24\n'), "model-manager's kubernetes egress with hub and registry cidrs")
    if public_hub_access(both):
        fail("kubernetes: model-manager's egress with hub and registry cidrs still opens every public destination on 443")
    ok("kubernetes: model-manager's registry egress is every public destination on 443 until registry.cidrs and huggingFace.cidrs both narrow it")
    ok("kubernetes: the three policies; the apiserver CIDR; every public destination on the workload ports, narrowed by cidrs; the IdP on 443; model-manager follows the workload cidrs")

    # --- the guards -------------------------------------------------------------------------
    for what, flags, fragment in (
        ("muster off with the MCPServer on", ["--set", "components.muster.enabled=false"], f"{NAME}.muster.mcpServer.enabled is true but components.muster.enabled is false"),
        ("a missing issuer", ["--set", "global.identity.issuerUrl="], f"{NAME}.oauth.authorizationServer.upstream.issuer (or its deprecated {NAME}.oauth.dex.issuerURL) is empty and global.identity.issuerUrl is not set"),
        ("a missing domain", ["--set", "global.domain="], f"{NAME}.oauth.authorizationServer.issuer (or its deprecated {NAME}.oauth.baseURL) is empty and global.domain is not set"),
        ("a bad CIDR", ["--set", f"{WIRING}.networkPolicy.workloadClusters.cidrs[0]=not-a-cidr"], "is not an IPv4 CIDR"),
        ("no workload ports", ["--set", f"{WIRING}.networkPolicy.workloadClusters.ports=null"], f"{WIRING}.networkPolicy.workloadClusters.ports is empty"),
        ("Flux required without the API", ["--set", f"{WIRING}.flux.requireApi=true"], "helm.toolkit.fluxcd.io/v2 API (HelmRelease) is not on the cluster"),
        ("a placeholder class at priority 0", ["--set", f"{WIRING}.prewarmPriorityClass.value=0"], f"{WIRING}.prewarmPriorityClass.value must be a whole number below 0 (got 0)"),
        ("a fractional placeholder priority", ["--set", f"{WIRING}.prewarmPriorityClass.value=-1.5"], f"{WIRING}.prewarmPriorityClass.value must be a whole number below 0 (got -1.5)"),
        ("a reserved class name", ["--set", f"{WIRING}.prewarmPriorityClass.name=system-placeholder"], "the system- prefix is reserved"),
        ("a malformed class name", ["--set", f"{WIRING}.prewarmPriorityClass.name=Bad_Name"], "is not a DNS-1123 subdomain"),
    ):
        err = helm(connectivity, [*CONN, *flags], expect_fail=True, ci_values=False)
        if fragment not in err:
            fail(f"{what}: failed for another reason:\n{err}")
    helm(connectivity, [*CONN, "--set", f"{WIRING}.flux.requireApi=true", *FLUX_APIS], ci_values=False)
    ok("the guards: muster off, a missing identity input, a bad CIDR, no ports, Flux required, a placeholder priority at or above 0 or fractional, a reserved or malformed class name; Flux served passes")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1] if len(sys.argv) > 1 else "helm/agent-platform",
                  sys.argv[2] if len(sys.argv) > 2 else "helm/agent-platform-connectivity"))
