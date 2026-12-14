#!/usr/bin/env python3
"""Assert the meta chart's guard on agentgateway.controller.podDisruptionBudget.

The packaging chart renders that block as the controller PodDisruptionBudget's
spec as written and checks none of it, so a budget the API server refuses
fails the agentgateway release on apply, long after a clean render. The meta
chart refuses those budgets at render time
(agent-platform.validateAgentgatewayControllerBudget). Asserted here, with an
installation's values file over the defaults:

- the default forwards maxUnavailable: 1 with AlwaysAllow;
- minAvailable: 1 alone is refused (the default maxUnavailable stays beside
  it), and the message says to set maxUnavailable: null;
- minAvailable: 1 with maxUnavailable: null forwards the single-field budget;
- enabled: false is refused, and the message names podDisruptionBudget: null;
- podDisruptionBudget: null forwards no budget;
- a selector, neither budget field and a policy outside the API's enum are
  refused.

Stdlib only, like the other render checks (the CI image has no PyYAML).

Usage: verify-agentgateway-controller-budget.py <chart dir>   (HELM selects the binary)
"""

from __future__ import annotations

import os
import subprocess
import sys
import tempfile

PDB = "agentgateway:\n  controller:\n    podDisruptionBudget:"


def render(chart: str, overlay: str | None) -> subprocess.CompletedProcess:
    cmd = [os.environ.get("HELM", "helm"), "template", "t", chart,
           "-f", os.path.join(chart, "ci", "ci-values.yaml"),
           "--set", "components.flux.enabled=false"]
    with tempfile.NamedTemporaryFile("w", suffix=".yaml") as f:
        if overlay is not None:
            f.write(overlay)
            f.flush()
            cmd += ["-f", f.name]
        return subprocess.run(cmd, capture_output=True, text=True)


def forwarded_budget(manifest: str) -> list[str] | None:
    """The lines of controller.podDisruptionBudget in the agentgateway
    HelmRelease's spec.values (six spaces deep), or None when it is absent."""
    for doc in manifest.split("\n---\n"):
        lines = doc.split("\n")
        if "kind: HelmRelease" not in lines or "  name: agentgateway" not in lines:
            continue
        if "      replicaCount: 2" not in lines:
            sys.exit("FAIL: the agentgateway HelmRelease forwards no controller block")
        if "      podDisruptionBudget:" not in lines:
            return None
        i = lines.index("      podDisruptionBudget:") + 1
        block = []
        while i < len(lines) and lines[i].startswith("        "):
            block.append(lines[i].strip())
            i += 1
        return block
    sys.exit("FAIL: no agentgateway HelmRelease in the render")


def renders(chart: str, case: str, overlay: str | None, want: list[str] | None) -> None:
    out = render(chart, overlay)
    if out.returncode != 0:
        sys.exit(f"FAIL: {case}: the render failed:\n{out.stderr}")
    got = forwarded_budget(out.stdout)
    if got != want:
        sys.exit(f"FAIL: {case}: forwards controller.podDisruptionBudget {got}, not {want}")
    print(f"ok: {case}")


def refused(chart: str, case: str, overlay: str, message: str) -> None:
    out = render(chart, overlay)
    if out.returncode == 0:
        sys.exit(f"FAIL: {case} rendered; the agentgateway release would fail on apply")
    if message not in out.stderr:
        sys.exit(f"FAIL: {case} failed for the wrong reason:\n{out.stderr}")
    print(f"ok: {case} is refused")


def main(chart: str) -> int:
    renders(chart, "the default forwards maxUnavailable: 1 with AlwaysAllow", None,
            ["maxUnavailable: 1", "unhealthyPodEvictionPolicy: AlwaysAllow"])
    refused(chart, "minAvailable: 1 alone", f"{PDB}\n      minAvailable: 1\n",
            "agentgateway.controller.podDisruptionBudget sets both minAvailable and maxUnavailable; "
            "a PodDisruptionBudget takes one of them. Set agentgateway.controller.podDisruptionBudget.maxUnavailable: null beside minAvailable")
    renders(chart, "minAvailable: 1 with maxUnavailable: null forwards minAvailable alone",
            f"{PDB}\n      minAvailable: 1\n      maxUnavailable: null\n",
            ["minAvailable: 1", "unhealthyPodEvictionPolicy: AlwaysAllow"])
    refused(chart, "enabled: false", f"{PDB}\n      enabled: false\n",
            "agentgateway.controller.podDisruptionBudget.enabled is not a key of this block: "
            "the packaging chart renders the block as the PodDisruptionBudget's spec, which has no enabled field. "
            "Set agentgateway.controller.podDisruptionBudget: null for no budget")
    renders(chart, "podDisruptionBudget: null forwards no budget", f"{PDB} null\n", None)
    refused(chart, "a selector", f"{PDB}\n      selector:\n        matchLabels:\n          app: x\n",
            "agentgateway.controller.podDisruptionBudget.selector is not one of the PodDisruptionBudget spec fields this block passes through")
    refused(chart, "neither budget field", f"{PDB}\n      maxUnavailable: null\n",
            "agentgateway.controller.podDisruptionBudget sets neither minAvailable nor maxUnavailable")
    refused(chart, "unhealthyPodEvictionPolicy: Never", f"{PDB}\n      unhealthyPodEvictionPolicy: Never\n",
            "is not a PodDisruptionBudget eviction policy (IfHealthyBudget, AlwaysAllow)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
