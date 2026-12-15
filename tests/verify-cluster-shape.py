#!/usr/bin/env python3
"""Assert the cluster-shape knobs: `auto` resolves by served API group, once.

The knobs that describe what a cluster can admit default to `auto`:
kyvernoPolicies.enabled (kyverno.io/v1), kyvernoPolicyExceptions.cel.enabled
(policies.kyverno.io/v1/PolicyException, while kyvernoPolicies.enabled is auto;
an explicit kyvernoPolicies.enabled forces it), networkPolicy.flavor (cilium.io/v2 ->
cilium, else kubernetes), global.observability.metrics.serviceMonitor.enabled
(monitoring.coreos.com/v1), dicebear.route.enabled (gateway.envoyproxy.io/v1alpha1),
agentSandbox.podSecurity.enabled and modelServing.policies.enabled (both follow
the resolved kyvernoPolicies), kagent.controller.vpa.enabled (autoscaling.k8s.io/v1;
the connectivity chart's VerticalPodAutoscaler on the kagent controller, held
back from the kagent release). The
meta chart resolves them once from .Capabilities.APIVersions and derives the
component copies (muster's flavor and monitors, valkey's Cilium policy and
PodMonitor, kagent's OTel exporters, oauth2-proxy monitor and OTLP header,
agentgateway's own monitoring gate) before
it inlines each component's values. `helm template --api-versions ...` stands in
for a cluster that serves those groups; no flag is the vanilla cluster.

Each case below pins one promise:
  * fleet shape == explicit fleet values, byte for byte (no default flipped);
  * every shape resolves every leaf as expected, in the connectivity values and
    in each component's own release, and no `auto` reaches a child;
  * the connectivity chart rendered on its own with the same served groups
    emits the matching objects, never both network-policy flavors;
  * explicit values win over detection in both directions, on the knob and on a
    component copy; the podSecurity/Kyverno guard still fires on an explicit
    disagreement; a value outside auto|true|false (the booleans, not their
    string forms) fails the render.

Deliberately stdlib-only: the CI image has no PyYAML.
"""

import re
import subprocess
import sys

# The CEL API as discovery lists it: the group version and its PolicyException kind.
CEL_APIS = ["policies.kyverno.io/v1", "policies.kyverno.io/v1/PolicyException"]

FLEET_APIS = [
    "kyverno.io/v1",
    *CEL_APIS,
    "cilium.io/v2",
    "monitoring.coreos.com/v1",
    "gateway.networking.k8s.io/v1",
    "gateway.envoyproxy.io/v1alpha1",
    "autoscaling.k8s.io/v1",
]

# The shapes: the served groups, from the fleet down to a bare kind cluster.
SHAPES = {
    "fleet": FLEET_APIS,
    "cilium-only": ["cilium.io/v2"],
    "kyverno-only": ["kyverno.io/v1"],
    "cel-only": CEL_APIS,
    "kyverno-and-cel": ["kyverno.io/v1", *CEL_APIS],
    "monitoring-only": ["monitoring.coreos.com/v1"],
    "envoy-only": ["gateway.envoyproxy.io/v1alpha1"],
    "vpa-only": ["autoscaling.k8s.io/v1"],
    "vanilla": [],
}

PARENT_REF = ["--set", "ingress.parentRefs[0].name=x"]
# kagent, agent-sandbox and postgres on, so every gated object is reachable.
ON = [
    "--set", "components.kagent.enabled=true", "--set", "kagent.database.postgres.readWriteConnectionStringSecretRef.name=kagent-db", "--set", "substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-db",
    "--set", "kagent.harness.snapshotLocation=s3://ci-agent-snapshots/agents", "--set", "kagent.database.postgres.readWriteConnectionStringSecretRef.name=kagent-db", "--set", "substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-db",
    # Agent Substrate follows kagent in the meta chart's roster; the connectivity
    # chart, rendered on its own below, reads the roster — so both are set. Its
    # four PolicyExceptions are the kyverno.io objects the Kyverno cases count.
    "--set", "components.substrate.enabled=true",
    "--set", "components.substrate-crds.enabled=true",
    "--set", "components.agent-sandbox.enabled=true",
    "--set", "postgres.enabled=true",
    # The modelServing switch with its llm-d prerequisites: its values block
    # (and the policies knob) travels to connectivity only while it is on.
    "--set", "components.modelServing.enabled=true",
    "--set", "components.kserve-llmisvc-crd.enabled=true",
    "--set", "components.kserve-llmisvc-resources.enabled=true",
    # vm-manager has no OAuth switch: it needs its base URL, issuer, client and
    # secret, which no other case here sets; the ServiceMonitor gate this suite
    # exercises does not depend on them.
    "--set", "components.vm-manager.enabled=true",
    "--set", "vm-manager.oauth.baseURL=https://vm-manager.example.test",
    "--set", "vm-manager.oauth.dex.issuerURL=https://dex.example.test",
    "--set", "vm-manager.oauth.dex.clientID=ci-platform",
    "--set", "vm-manager.oauth.existingSecret=ci-oauth",
    "--set", "components.agent-manager.enabled=true",
    "--set", "agent-manager.oauth.enabled=false",
    "--set", "components.cluster-manager.enabled=true",
    "--set", "cluster-manager.oauth.enabled=false",
]
# The components whose chart's own ServiceMonitor follows the monitors.
MANAGER_MONITORS = ["vm-manager", "model-manager", "agent-manager", "cluster-manager"]
KSERVE_MONITOR = ["kserve", "llmisvc", "controller", "serviceMonitor", "enabled"]
# The fleet's values, written out: what `auto` has to resolve to under FLEET_APIS.
EXPLICIT_FLEET_KNOBS = [
    "--set", "kyvernoPolicies.enabled=true",
    "--set", "kyvernoPolicyExceptions.cel.enabled=true",
    "--set", "networkPolicy.flavor=cilium",
    "--set", "global.observability.metrics.serviceMonitor.enabled=true",
    "--set", "agentSandbox.podSecurity.enabled=true",
    "--set", "modelServing.policies.enabled=true",
    "--set", "kagent.controller.vpa.enabled=true",
]
EXPLICIT_FLEET_COPIES = [
    "--set", "dicebear.route.enabled=true",
    "--set", "muster.networkPolicy.flavor=cilium",
    "--set", "muster.muster.observability.metrics.prometheus.serviceMonitor.enabled=true",
    "--set", "muster.muster.observability.metrics.prometheus.prometheusRule.enabled=true",
    "--set", "muster.muster.observability.grafanaDashboard.enabled=true",
    "--set", "valkey.ciliumNetworkPolicy.enabled=true",
    "--set", "kagent.otel.traces.enabled=true",
    "--set", "kagent.otel.logs.enabled=true",
    "--set", "kagent.oauth2-proxy.metrics.serviceMonitor.enabled=true",
    "--set", "agentgateway.monitoring.enabled=true",
    "--set", "vm-manager.serviceMonitor.enabled=true",
    "--set", "model-manager.observability.metrics.serviceMonitor.enabled=true",
    "--set", "agent-manager.serviceMonitor.enabled=true",
    "--set", "cluster-manager.serviceMonitor.enabled=true",
    "--set", "kserve-llmisvc-resources.kserve.llmisvc.controller.serviceMonitor.enabled=true",
]
EXPLICIT_VANILLA_KNOBS = [
    "--set", "kyvernoPolicies.enabled=false",
    "--set", "kyvernoPolicyExceptions.cel.enabled=false",
    "--set", "networkPolicy.flavor=kubernetes",
    "--set", "global.observability.metrics.serviceMonitor.enabled=false",
    "--set", "agentSandbox.podSecurity.enabled=false",
    "--set", "modelServing.policies.enabled=false",
    "--set", "kagent.controller.vpa.enabled=false",
]
OTLP_HEADER = "name: OTEL_EXPORTER_OTLP_HEADERS"


def apis(groups: list[str]) -> list[str]:
    return [flag for group in groups for flag in ("--api-versions", group)]


def render(chart: str, flags: list[str]) -> str:
    result = subprocess.run(
        ["helm", "template", "t", chart, *flags], capture_output=True, text=True, check=False
    )
    if result.returncode != 0:
        sys.exit(f"FAIL: render of {chart} {' '.join(flags)} failed\n{result.stderr}")
    return result.stdout


def render_fails(chart: str, flags: list[str], fragment: str, what: str) -> None:
    result = subprocess.run(
        ["helm", "template", "t", chart, *flags], capture_output=True, text=True, check=False
    )
    if result.returncode == 0:
        sys.exit(f"FAIL: {what}: the render succeeded")
    if fragment not in result.stderr:
        sys.exit(f"FAIL: {what}: failed for the wrong reason\n{result.stderr}")


def helm_releases(manifest: str) -> dict[str, list[str]]:
    """HelmRelease name -> its spec.values lines, dedented by the values indent."""
    releases: dict[str, list[str]] = {}
    for doc in manifest.split("\n---\n"):
        lines = doc.split("\n")
        if "kind: HelmRelease" not in lines or "  values:" not in lines:
            continue
        name = next(l[len("  name: "):] for l in lines if l.startswith("  name: "))
        values = []
        for line in lines[lines.index("  values:") + 1:]:
            if line and not line.startswith("    "):
                break
            values.append(line[4:])
        releases[name] = values
    return releases


def leaf(lines: list[str], path: list[str]) -> str | None:
    """The scalar at a nested map path in toYaml output, None when absent."""
    stack: list[tuple[int, str]] = []
    for line in lines:
        body = line.strip()
        if not body or body.startswith("#") or body.startswith("- "):
            continue
        indent = len(line) - len(line.lstrip(" "))
        while stack and stack[-1][0] >= indent:
            stack.pop()
        key, sep, value = body.partition(":")
        if not sep:
            continue
        stack.append((indent, key.strip()))
        if [k for _, k in stack] == path:
            return value.strip()
    return None


def kinds(manifest: str) -> dict[str, int]:
    counts: dict[str, int] = {}
    for line in manifest.split("\n"):
        if line.startswith("kind: "):
            counts[line[6:]] = counts.get(line[6:], 0) + 1
    return counts


def exceptions(manifest: str) -> dict[str, int]:
    """PolicyException count per apiVersion."""
    counts: dict[str, int] = {}
    for doc in manifest.split("\n---\n"):
        lines = doc.split("\n")
        if "kind: PolicyException" in lines:
            api = next((l[len("apiVersion: "):] for l in lines if l.startswith("apiVersion: ")), "")
            counts[api] = counts.get(api, 0) + 1
    return counts


def expect(condition: bool, message: str) -> None:
    if not condition:
        sys.exit(f"FAIL: {message}")


def yes(flag: bool) -> str:
    return "true" if flag else "false"


def check_shape(meta: str, connectivity: str, ci: list[str], name: str, served: list[str]) -> None:
    kyverno = "kyverno.io/v1" in served
    cel = "policies.kyverno.io/v1/PolicyException" in served
    cilium = "cilium.io/v2" in served
    monitors = "monitoring.coreos.com/v1" in served
    envoy = "gateway.envoyproxy.io/v1alpha1" in served
    vpa = "autoscaling.k8s.io/v1" in served
    flavor = "cilium" if cilium else "kubernetes"
    where = f"[{name}]"

    manifest = render(meta, [*ci, *ON, *apis(served)])
    expect("enabled: auto" not in manifest and "flavor: auto" not in manifest,
           f"{where} an unresolved `auto` reached a child HelmRelease")
    hr = helm_releases(manifest)
    conn = hr["agent-platform-connectivity"]
    for path, want in (
        (["kyvernoPolicies", "enabled"], yes(kyverno)),
        (["kyvernoPolicyExceptions", "cel", "enabled"], yes(cel)),
        (["networkPolicy", "flavor"], flavor),
        (["global", "observability", "metrics", "serviceMonitor", "enabled"], yes(monitors)),
        (["agentSandbox", "podSecurity", "enabled"], yes(kyverno)),
        (["modelServing", "policies", "enabled"], yes(kyverno)),
        (["dicebear", "route", "enabled"], yes(envoy)),
        (["kagent", "controller", "vpa", "enabled"], yes(vpa)),
        (["muster", "networkPolicy", "flavor"], flavor),
        (["valkey", "ciliumNetworkPolicy", "enabled"], yes(cilium)),
    ):
        got = leaf(conn, path)
        expect(got == want, f"{where} connectivity values {'.'.join(path)} = {got!r}, want {want!r}")

    muster = hr["muster"]
    for path, want in (
        (["networkPolicy", "flavor"], flavor),
        (["muster", "observability", "metrics", "prometheus", "serviceMonitor", "enabled"], yes(monitors)),
        (["muster", "observability", "metrics", "prometheus", "prometheusRule", "enabled"], yes(monitors)),
        (["muster", "observability", "grafanaDashboard", "enabled"], yes(monitors)),
    ):
        got = leaf(muster, path)
        expect(got == want, f"{where} muster values {'.'.join(path)} = {got!r}, want {want!r}")

    valkey = hr["valkey"]
    got = leaf(valkey, ["ciliumNetworkPolicy", "enabled"])
    expect(got == yes(cilium), f"{where} valkey ciliumNetworkPolicy.enabled = {got!r}, want {yes(cilium)!r}")
    pod_monitor = leaf(valkey, ["valkey", "metrics", "podMonitor", "enabled"])
    if monitors:
        expect(pod_monitor is None, f"{where} valkey podMonitor.enabled written as {pod_monitor!r}; "
               "the wrapper's own default must be left alone so the fleet's values stay unchanged")
    else:
        expect(pod_monitor == "false", f"{where} valkey podMonitor.enabled = {pod_monitor!r}, want 'false'")

    kagent = hr["kagent"]
    got = leaf(kagent, ["oauth2-proxy", "metrics", "serviceMonitor", "enabled"])
    expect(got == yes(monitors), f"{where} kagent values oauth2-proxy.metrics.serviceMonitor.enabled = {got!r}, want {yes(monitors)!r}")
    # kagent.otel resolves on with the monitors; the kagent release carries it as
    # the controller's telemetry exporters (config.telemetry).
    for signal in ("traces", "logs"):
        got = leaf(kagent, ["config", "telemetry", signal, "endpoint"])
        expect((got is not None) == monitors,
               f"{where} kagent values config.telemetry.{signal}.endpoint = {got!r}, want {'an endpoint' if monitors else 'none'}")
    expect((OTLP_HEADER in "\n".join(kagent)) == monitors,
           f"{where} kagent OTEL_EXPORTER_OTLP_HEADERS env entry present={OTLP_HEADER in chr(10).join(kagent)}, want {monitors}")
    expect((OTLP_HEADER in "\n".join(conn)) == monitors,
           f"{where} the kagent copy forwarded to connectivity disagrees on the OTLP header")
    # The VPA knob is the connectivity chart's: components.kagent.omitKeys holds it back.
    got = leaf(kagent, ["controller", "vpa", "enabled"])
    expect(got is None, f"{where} kagent.controller.vpa reached the kagent HelmRelease ({got!r})")
    expect(leaf(kagent, ["controller", "pdb", "enabled"]) == "true",
           f"{where} the rest of kagent.controller vanished from the kagent HelmRelease with the vpa hold-back")

    got = leaf(hr["dicebear"], ["route", "enabled"])
    expect(got == yes(envoy), f"{where} dicebear route.enabled = {got!r}, want {yes(envoy)!r}")

    for component in MANAGER_MONITORS:
        got = leaf(hr[component], (["observability", "metrics"] if component == "model-manager" else []) + ["serviceMonitor", "enabled"])
        expect(got == yes(monitors), f"{where} {component} values serviceMonitor.enabled = {got!r}, want {yes(monitors)!r}")

    got = leaf(hr["kserve-llmisvc-resources"], KSERVE_MONITOR)
    expect(got == yes(monitors), f"{where} kserve-llmisvc-resources values {'.'.join(KSERVE_MONITOR)} = {got!r}, want {yes(monitors)!r}")

    # The connectivity chart on its own, same served groups: the matching objects.
    # The controller's ServiceMonitor is the kagent chart's own now, so this
    # chart renders none of its own; the gate's own resolution is verify-global's.
    rendered = render(connectivity, [*PARENT_REF, *ON, *apis(served)])
    objects = kinds(rendered)
    cnp, netpol = objects.get("CiliumNetworkPolicy", 0), objects.get("NetworkPolicy", 0)
    expect(not (cnp and netpol), f"{where} connectivity renders both network-policy flavors")
    expect((cnp > 0) == cilium and (netpol > 0) == (not cilium),
           f"{where} connectivity flavor objects: CiliumNetworkPolicy={cnp} NetworkPolicy={netpol}")
    expect((objects.get("ClusterPolicy", 0) > 0) == kyverno,
           f"{where} connectivity ClusterPolicy count={objects.get('ClusterPolicy', 0)}, kyverno served={kyverno}")
    # Each PolicyException API group follows its own detection: kyverno.io/v2
    # with kyverno.io/v1, policies.kyverno.io/v1 with its PolicyException kind.
    polex = exceptions(rendered)
    expect((polex.get("kyverno.io/v2", 0) > 0) == kyverno,
           f"{where} connectivity kyverno.io/v2 PolicyException count={polex.get('kyverno.io/v2', 0)}, kyverno served={kyverno}")
    expect((polex.get("policies.kyverno.io/v1", 0) > 0) == cel,
           f"{where} connectivity policies.kyverno.io/v1 PolicyException count={polex.get('policies.kyverno.io/v1', 0)}, CEL API served={cel}")
    # kagent API v2: no Agent CR, per-agent Deployment or config Secret is left to
    # mutate, so the two kagent declarative-agent ClusterPolicies are gone from
    # every shape; the chart's ClusterPolicy is the agent-sandbox one.
    expect(not re.search(r"kagent-declarative-pod-security|kagent-srt-settings|kagent\.dev/v1alpha2", rendered),
           f"{where} connectivity render carries a kagent v1alpha2 Agent mutation or object")
    # This chart renders no monitor of its own any more: the agentgateway
    # PodMonitor is the packaging chart's (#616) and the kagent controller's
    # ServiceMonitor is the kagent chart's (controller.metrics.serviceMonitor).
    expect(objects.get("ServiceMonitor", 0) == 0,
           f"{where} connectivity renders {objects.get('ServiceMonitor', 0)} ServiceMonitor(s); every monitor belongs to the component's own chart")
    expect(objects.get("VerticalPodAutoscaler", 0) == (1 if vpa else 0),
           f"{where} connectivity VerticalPodAutoscaler count={objects.get('VerticalPodAutoscaler', 0)}, autoscaling served={vpa}")


def main(meta: str, connectivity: str) -> int:
    ci = ["-f", f"{meta}/ci/ci-values.yaml"]
    fleet = apis(FLEET_APIS)

    # 1. No default flipped: the fleet shape IS today's explicit fleet values.
    expect(render(meta, [*ci, *ON, *fleet]) == render(meta, [*ci, *ON, *fleet, *EXPLICIT_FLEET_KNOBS, *EXPLICIT_FLEET_COPIES]),
           "the meta render with the fleet APIs served differs from the render with the fleet values set explicitly")
    expect(render(connectivity, [*PARENT_REF, *ON, *fleet]) == render(connectivity, [*PARENT_REF, *ON, *fleet, *EXPLICIT_FLEET_KNOBS]),
           "the connectivity render with the fleet APIs served differs from the render with the fleet values set explicitly")
    expect(render(connectivity, [*PARENT_REF, *ON]) == render(connectivity, [*PARENT_REF, *ON, *EXPLICIT_VANILLA_KNOBS]),
           "the connectivity render without served APIs differs from the render with the vanilla values set explicitly")

    # 2. Every shape, every leaf, both charts.
    for name, served in SHAPES.items():
        check_shape(meta, connectivity, ci, name, served)

    # 3. Explicit values win over detection, on the knob and on a component copy.
    m = helm_releases(render(meta, [*ci, *ON, *fleet, "--set", "networkPolicy.flavor=kubernetes"]))
    expect(leaf(m["agent-platform-connectivity"], ["networkPolicy", "flavor"]) == "kubernetes"
           and leaf(m["muster"], ["networkPolicy", "flavor"]) == "kubernetes"
           and leaf(m["valkey"], ["ciliumNetworkPolicy", "enabled"]) == "false"
           and leaf(m["agent-platform-connectivity"], ["kyvernoPolicies", "enabled"]) == "true",
           "networkPolicy.flavor=kubernetes with Cilium served did not reach every copy (or touched another knob)")
    c = kinds(render(connectivity, [*PARENT_REF, *ON, *fleet, "--set", "networkPolicy.flavor=kubernetes"]))
    expect(c.get("CiliumNetworkPolicy", 0) == 0 and c.get("NetworkPolicy", 0) > 0,
           "connectivity: networkPolicy.flavor=kubernetes with Cilium served still renders CiliumNetworkPolicy")

    m = helm_releases(render(meta, [*ci, *ON, *fleet, "--set", "kyvernoPolicies.enabled=false"]))
    expect(leaf(m["agent-platform-connectivity"], ["kyvernoPolicies", "enabled"]) == "false"
           and leaf(m["agent-platform-connectivity"], ["kyvernoPolicyExceptions", "cel", "enabled"]) == "false"
           and leaf(m["agent-platform-connectivity"], ["agentSandbox", "podSecurity", "enabled"]) == "false"
           and leaf(m["agent-platform-connectivity"], ["networkPolicy", "flavor"]) == "cilium",
           "kyvernoPolicies.enabled=false with Kyverno served did not switch podSecurity off with it (or touched the flavor)")
    c = kinds(render(connectivity, [*PARENT_REF, *ON, *fleet, "--set", "kyvernoPolicies.enabled=false"]))
    expect(c.get("ClusterPolicy", 0) == 0 and c.get("PolicyException", 0) == 0 and c.get("CiliumNetworkPolicy", 0) > 0,
           "connectivity: kyvernoPolicies.enabled=false with Kyverno served still renders kyverno.io objects")

    m = helm_releases(render(meta, [*ci, *ON, *fleet, "--set", "global.observability.metrics.serviceMonitor.enabled=false"]))
    expect(leaf(m["muster"], ["muster", "observability", "metrics", "prometheus", "serviceMonitor", "enabled"]) == "false"
           and leaf(m["kagent"], ["config", "telemetry", "traces", "endpoint"]) is None
           and OTLP_HEADER not in "\n".join(m["kagent"])
           and leaf(m["agentgateway"], ["monitoring", "enabled"]) == "false"
           and leaf(m["valkey"], ["valkey", "metrics", "podMonitor", "enabled"]) == "false"
           and all(leaf(m[c], (["observability", "metrics"] if c == "model-manager" else []) + ["serviceMonitor", "enabled"]) == "false" for c in MANAGER_MONITORS)
           and leaf(m["kserve-llmisvc-resources"], KSERVE_MONITOR) == "false",
           "global.observability.metrics.serviceMonitor.enabled=false with monitoring served did not reach every copy")
    rendered = render(connectivity, [*PARENT_REF, *ON, *fleet, "--set", "global.observability.metrics.serviceMonitor.enabled=false"])
    expect("kind: ServiceMonitor" not in rendered and "enablePodMonitor" not in rendered,
           "connectivity: serviceMonitor.enabled=false with monitoring served still renders a monitor")

    m = helm_releases(render(meta, [*ci, *ON, *fleet, "--set", "muster.networkPolicy.flavor=kubernetes"]))
    expect(leaf(m["muster"], ["networkPolicy", "flavor"]) == "kubernetes"
           and leaf(m["agent-platform-connectivity"], ["networkPolicy", "flavor"]) == "cilium",
           "an explicit muster.networkPolicy.flavor did not win over the derived copy")

    m = helm_releases(render(meta, [*ci, *ON, *fleet, "--set", "agentSandbox.podSecurity.enabled=false", "--set", "dicebear.route.enabled=false"]))
    expect(leaf(m["agent-platform-connectivity"], ["agentSandbox", "podSecurity", "enabled"]) == "false"
           and leaf(m["agent-platform-connectivity"], ["kyvernoPolicies", "enabled"]) == "true"
           and leaf(m["dicebear"], ["route", "enabled"]) == "false",
           "explicit podSecurity / dicebear route values did not win with their APIs served")

    # ... and the other way: explicit true on a cluster that does not serve the API.
    m = helm_releases(render(meta, [*ci, *ON, "--set", "kyvernoPolicies.enabled=true", "--set", "networkPolicy.flavor=cilium",
                                     "--set", "global.observability.metrics.serviceMonitor.enabled=true"]))
    expect(leaf(m["agent-platform-connectivity"], ["kyvernoPolicies", "enabled"]) == "true"
           and leaf(m["agent-platform-connectivity"], ["kyvernoPolicyExceptions", "cel", "enabled"]) == "true"
           and leaf(m["agent-platform-connectivity"], ["agentSandbox", "podSecurity", "enabled"]) == "true"
           and leaf(m["muster"], ["networkPolicy", "flavor"]) == "cilium"
           and leaf(m["valkey"], ["ciliumNetworkPolicy", "enabled"]) == "true"
           and leaf(m["valkey"], ["valkey", "metrics", "podMonitor", "enabled"]) is None
           and leaf(m["agentgateway"], ["monitoring", "enabled"]) == "true"
           and OTLP_HEADER in "\n".join(m["kagent"]),
           "explicit true values on a vanilla render did not win over detection")
    c = kinds(render(connectivity, [*PARENT_REF, *ON, "--set", "kyvernoPolicies.enabled=true", "--set", "networkPolicy.flavor=cilium"]))
    expect(c.get("ClusterPolicy", 0) > 0 and c.get("CiliumNetworkPolicy", 0) > 0 and c.get("NetworkPolicy", 0) == 0,
           "connectivity: explicit true values on a vanilla render did not render the objects")
    polex = exceptions(render(connectivity, [*PARENT_REF, *ON, "--set", "kyvernoPolicies.enabled=true"]))
    expect(polex.get("kyverno.io/v2", 0) > 0 and polex.get("policies.kyverno.io/v1", 0) > 0,
           f"connectivity: kyvernoPolicies.enabled=true on a vanilla render did not force both PolicyException API groups ({polex})")

    # ... and the CEL gate on its own: explicit cel.enabled wins over its detection
    # either way, and leaves kyvernoPolicies alone.
    m = helm_releases(render(meta, [*ci, *ON, *fleet, "--set", "kyvernoPolicyExceptions.cel.enabled=false"]))
    expect(leaf(m["agent-platform-connectivity"], ["kyvernoPolicyExceptions", "cel", "enabled"]) == "false"
           and leaf(m["agent-platform-connectivity"], ["kyvernoPolicies", "enabled"]) == "true",
           "kyvernoPolicyExceptions.cel.enabled=false with the CEL API served did not reach connectivity (or touched kyvernoPolicies)")
    polex = exceptions(render(connectivity, [*PARENT_REF, *ON, *fleet, "--set", "kyvernoPolicyExceptions.cel.enabled=false"]))
    expect(polex.get("kyverno.io/v2", 0) > 0 and polex.get("policies.kyverno.io/v1", 0) == 0,
           f"connectivity: kyvernoPolicyExceptions.cel.enabled=false with the CEL API served still renders policies.kyverno.io/v1 PolicyExceptions ({polex})")
    m = helm_releases(render(meta, [*ci, *ON, *apis(["kyverno.io/v1"]), "--set", "kyvernoPolicyExceptions.cel.enabled=true"]))
    expect(leaf(m["agent-platform-connectivity"], ["kyvernoPolicyExceptions", "cel", "enabled"]) == "true",
           "kyvernoPolicyExceptions.cel.enabled=true without the CEL API served did not reach connectivity")

    # 4. The guard on an explicit disagreement still fires.
    render_fails(connectivity, [*PARENT_REF, *ON, *fleet, "--set", "kyvernoPolicies.enabled=false", "--set", "agentSandbox.podSecurity.enabled=true"],
                 "requires kyvernoPolicies.enabled", "podSecurity on with kyvernoPolicies off")

    # 5. Anything but auto|true|false (auto|cilium|kubernetes) fails, in both charts —
    #    a string "true" from --set-string included: the schema's enum holds the booleans.
    for chart, base in ((meta, ci), (connectivity, PARENT_REF)):
        render_fails(chart, [*base, "--set", "networkPolicy.flavor=bogus"], "flavor", f"{chart}: bogus flavor")
        render_fails(chart, [*base, "--set", "kyvernoPolicies.enabled=maybe"], "kyvernoPolicies", f"{chart}: bogus kyvernoPolicies.enabled")
        render_fails(chart, [*base, "--set-string", "kyvernoPolicies.enabled=true"], "kyvernoPolicies", f"{chart}: string 'true' for kyvernoPolicies.enabled")
        render_fails(chart, [*base, "--set", "kyvernoPolicyExceptions.cel.enabled=maybe"], "kyvernoPolicyExceptions", f"{chart}: bogus kyvernoPolicyExceptions.cel.enabled")
        render_fails(chart, [*base, "--set", "global.observability.metrics.serviceMonitor.enabled=maybe"], "serviceMonitor", f"{chart}: bogus serviceMonitor.enabled")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1], sys.argv[2]))
