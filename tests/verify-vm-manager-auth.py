#!/usr/bin/env python3
"""Assert the connectivity chart's wiring of vm-manager 0.30, an OAuth resource server, always.

vm-manager has no anonymous mode and no `oauth.enabled` (giantswarm/vm-manager#155):

- the egress policy opens the identity provider in both flavours, whatever the
  block says, and a block that still carries `vm-manager.oauth.enabled` fails
  the render naming the key, which the vm-manager chart's schema refuses;
- GET /metrics answers only a token: the chart's ServiceMonitor scrapes with
  its own scrape token, and the ingress policy admits the platform's metrics
  agent (networkPolicy.mcpBackendScrapers) on the Service port while the
  ServiceMonitor renders, never otherwise, and never an empty `from` (which
  would admit every source).

Usage: verify-vm-manager-auth.py <connectivity chart dir>
Deliberately stdlib-only: the CI image has no PyYAML.
"""

import os
import subprocess
import sys

HELM = os.environ.get("HELM", "helm")
BASE = [
    "--set", "ingress.parentRefs[0].name=x",
    "--set", "components.vm-manager.enabled=true",
    "--set", "global.domain=ci.example.com",
    "--set", "global.identity.issuerUrl=https://dex.ci.example.com",
    "--set", "global.identity.clientId=ci-platform",
    "--set", "global.identity.existingSecret=ci-oauth",
    "--set", "networkPolicy.enabled=true",
]
CILIUM = ["--set", "networkPolicy.flavor=cilium"]
VANILLA = ["--set", "networkPolicy.flavor=kubernetes"]
MONITORED = ["--set", "vm-manager.serviceMonitor.enabled=true"]
INGRESS = "agent-platform-connectivity-vm-manager-ingress"
EGRESS = "agent-platform-connectivity-vm-manager-egress"


def render(chart: str, flags: list[str], fail_ok: bool = False) -> subprocess.CompletedProcess:
    result = subprocess.run([HELM, "template", "t", chart, *BASE, *flags], capture_output=True, text=True, check=False)
    if result.returncode != 0 and not fail_ok:
        sys.exit(f"FAIL: render of {chart} {' '.join(flags)} failed\n{result.stderr}")
    return result


def document(manifest: str, name: str) -> str:
    for doc in manifest.split("\n---"):
        if f"\n  name: {name}\n" in doc:
            return doc
    sys.exit(f"FAIL: no {name} in the render")


def expect(label: str, ok: bool, doc: str = "") -> None:
    if not ok:
        sys.exit(f"FAIL: {label}\n{doc}")
    print(f"ok: {label}")


def main(chart: str) -> int:
    for flavor, flags, idp in (
        ("cilium", CILIUM, "matchName: dex.ci.example.com"),
        ("kubernetes", VANILLA, "cidr: 0.0.0.0/0"),
    ):
        egress = document(render(chart, flags).stdout, EGRESS)
        expect(f"{flavor}: the egress policy opens the identity provider", idp in egress, egress)

        ingress = document(render(chart, flags).stdout, INGRESS)
        expect(f"{flavor}: no metrics agent without the ServiceMonitor", "alloy-metrics" not in ingress, ingress)

        ingress = document(render(chart, [*flags, *MONITORED]).stdout, INGRESS)
        expect(f"{flavor}: the metrics agent with the ServiceMonitor", "app.kubernetes.io/instance: alloy-metrics" in ingress, ingress)
        if flavor == "cilium":
            expect("cilium: the agent in its namespace", "io.kubernetes.pod.namespace: kube-system" in ingress, ingress)
        else:
            expect("kubernetes: the agent in its namespace", "kubernetes.io/metadata.name: kube-system" in ingress, ingress)
        expect(f"{flavor}: the agent on the Service port only", ingress.count("8080") >= 2 and "port: 9" not in ingress, ingress)

        ingress = document(render(chart, [*flags, *MONITORED, "--set-json", "networkPolicy.mcpBackendScrapers=[]"]).stdout, INGRESS)
        expect(f"{flavor}: no scraper list, no scraper rule (never an empty source list)",
               "from: []" not in ingress and "fromEndpoints: []" not in ingress and "The metrics agent: GET" not in ingress, ingress)

        custom = ["--set-json", 'networkPolicy.mcpBackendScrapers=[{"namespace":"monitoring","matchLabels":{"app.kubernetes.io/name":"prometheus"}}]']
        ingress = document(render(chart, [*flags, *MONITORED, *custom]).stdout, INGRESS)
        expect(f"{flavor}: an installation's own scraper", "app.kubernetes.io/name: prometheus" in ingress and "monitoring" in ingress, ingress)

    refused = render(chart, [*CILIUM, "--set", "vm-manager.oauth.enabled=false"], fail_ok=True)
    expect("a block with vm-manager.oauth.enabled fails the render",
           refused.returncode != 0 and "vm-manager.oauth.enabled is gone" in refused.stderr, refused.stderr)
    refused = render(chart, [*CILIUM, "--set", "vm-manager.oauth.enabled=true"], fail_ok=True)
    expect("also with true: the key is gone, not its off value",
           refused.returncode != 0 and "vm-manager.oauth.enabled is gone" in refused.stderr, refused.stderr)
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: verify-vm-manager-auth.py <connectivity chart dir>")
    sys.exit(main(sys.argv[1]))
