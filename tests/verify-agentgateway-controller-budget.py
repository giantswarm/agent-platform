#!/usr/bin/env python3
"""Assert the controller budget the meta chart builds for the agentgateway release.

agentgateway.controller.podDisruptionBudget has the interface of the chart's
other budgets (enabled, minAvailable, maxUnavailable,
unhealthyPodEvictionPolicy). The packaging chart renders the block it receives
as the PodDisruptionBudget's spec as written and checks none of it, so the
meta chart builds that spec (agent-platform.agentgateway.controllerBudget.apply)
and refuses at render time what the API server or the packaging chart's schema
would refuse on apply. Asserted here, with an installation's values file over
the defaults:

- the default forwards maxUnavailable: 1 with AlwaysAllow, and no `enabled`;
- enabled: false forwards no budget (no operator path needs a null: a null in
  inline HelmRelease values does not survive a JSON merge patch,
  giantswarm/agent-platform#418);
- minAvailable alone replaces the default maxUnavailable;
- both bounds, a value Kubernetes rejects, a budget that allows no eviction
  against agentgateway.controller.replicaCount, a block that is not a map, an
  unknown key and a non-boolean `enabled` are refused, each naming the fix;
- a components.agentgateway.versionRange floor below 2.8.25 is refused while
  the budget is on and accepted while it is off.

Stdlib only, like the other render checks (the CI image has no PyYAML).

Usage: verify-agentgateway-controller-budget.py <chart dir>   (HELM selects the binary)
"""

from __future__ import annotations

import os
import subprocess
import sys
import tempfile

P = "agentgateway.controller.podDisruptionBudget"


def overlay(body: str) -> str:
    """An installation's values for the budget block, indented under it."""
    return "agentgateway:\n  controller:\n    podDisruptionBudget:" + body + "\n"


def render(chart: str, values: str | None) -> subprocess.CompletedProcess:
    cmd = [os.environ.get("HELM", "helm"), "template", "t", chart,
           "-f", os.path.join(chart, "ci", "ci-values.yaml"),
           "--set", "components.flux.enabled=false"]
    with tempfile.NamedTemporaryFile("w", suffix=".yaml") as f:
        if values is not None:
            f.write(values)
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


def renders(chart: str, case: str, values: str | None, want: list[str] | None) -> None:
    out = render(chart, values)
    if out.returncode != 0:
        sys.exit(f"FAIL: {case}: the render failed:\n{out.stderr}")
    got = forwarded_budget(out.stdout)
    if got != want:
        sys.exit(f"FAIL: {case}: forwards controller.podDisruptionBudget {got}, not {want}")
    print(f"ok: {case}")


def refused(chart: str, case: str, values: str, message: str) -> None:
    out = render(chart, values)
    if out.returncode == 0:
        sys.exit(f"FAIL: {case} rendered; the agentgateway release would fail on apply or hang a drain")
    if message not in out.stderr:
        sys.exit(f"FAIL: {case} failed for the wrong reason:\n{out.stderr}")
    print(f"ok: {case} is refused")


DEFAULT = ["maxUnavailable: 1", "unhealthyPodEvictionPolicy: AlwaysAllow"]
OLD_RANGE = 'components:\n  agentgateway:\n    versionRange: ">=2.8.0 <3.0.0"\n'
FLOOR = (f"{P}.enabled is true but the floor of components.agentgateway.versionRange (\">=2.8.0 <3.0.0\") is below 2.8.25, "
         "the first agentgateway chart whose values schema admits the budget (giantswarm/agentgateway#139): "
         f"raise the range's floor to 2.8.25, or set {P}.enabled: false")


def main(chart: str) -> int:
    renders(chart, "the default forwards maxUnavailable: 1 with AlwaysAllow and no enabled", None, DEFAULT)
    renders(chart, "enabled: false forwards no budget", overlay("\n      enabled: false"), None)
    renders(chart, "minAvailable: 1 alone replaces the default maxUnavailable", overlay("\n      minAvailable: 1"),
            ["minAvailable: 1", "unhealthyPodEvictionPolicy: AlwaysAllow"])
    renders(chart, 'minAvailable: "50%" of two replicas forwards it', overlay('\n      minAvailable: "50%"'),
            ["minAvailable: 50%", "unhealthyPodEvictionPolicy: AlwaysAllow"])
    renders(chart, "maxUnavailable: 1 set explicitly forwards it", overlay("\n      maxUnavailable: 1"), DEFAULT)
    renders(chart, "a prerelease range on the 2.8.25 floor is accepted",
            'components:\n  agentgateway:\n    versionRange: ">=2.8.25-0 <3.0.0-0"\n', DEFAULT)
    renders(chart, "a range floor below 2.8.25 is accepted with the budget off", OLD_RANGE + overlay("\n      enabled: false"), None)

    refused(chart, "a range floor below 2.8.25 with the budget on", OLD_RANGE, FLOOR)
    refused(chart, "both minAvailable and maxUnavailable", overlay("\n      minAvailable: 1\n      maxUnavailable: 1"),
            f"{P} sets both minAvailable and maxUnavailable; a PodDisruptionBudget takes one of them. "
            "Remove maxUnavailable: with neither set the budget is maxUnavailable: 1")
    for value in ("0", '"0%"'):
        refused(chart, f"maxUnavailable: {value}", overlay(f"\n      maxUnavailable: {value}"),
                "allows no eviction; every node drain would hang on the controller. "
                f"Set 1, or {P}.enabled: false for no budget")
    refused(chart, "minAvailable: 2 of two replicas", overlay("\n      minAvailable: 2"),
            f"{P}.minAvailable=2 is not below agentgateway.controller.replicaCount=2; the budget would allow no eviction")
    for value in ('"100%"', '"60%"'):
        refused(chart, f"minAvailable: {value} of two replicas", overlay(f"\n      minAvailable: {value}"),
                "of agentgateway.controller.replicaCount=2 rounds up to every replica; the budget would allow no eviction")
    refused(chart, "maxUnavailable: 1.5", overlay("\n      maxUnavailable: 1.5"),
            f"{P}.maxUnavailable=1.5 is not a whole number; Kubernetes rejects the budget")
    refused(chart, "maxUnavailable: half", overlay("\n      maxUnavailable: half"),
            f'{P}.maxUnavailable="half" is neither an integer nor a percentage from 0% to 100%')
    refused(chart, "maxUnavailable: -1", overlay("\n      maxUnavailable: -1"),
            f"{P}.maxUnavailable=-1 is negative; Kubernetes rejects the budget")
    refused(chart, "maxUnavailable: true", overlay("\n      maxUnavailable: true"),
            f"{P}.maxUnavailable=true is neither an integer nor a percentage from 0% to 100%")
    for value in ("''", "Never"):
        refused(chart, f"unhealthyPodEvictionPolicy: {value}", overlay(f"\n      unhealthyPodEvictionPolicy: {value}"),
                "is not a PodDisruptionBudget eviction policy (IfHealthyBudget, AlwaysAllow)")
    for value in ("false", "true", '""', "[]"):
        refused(chart, f"podDisruptionBudget: {value}", overlay(f" {value}"),
                f"is not a map; set {P}.enabled: false for no budget")
    refused(chart, "a selector", overlay("\n      selector:\n        matchLabels:\n          app: x"),
            f"{P}.selector is not one of enabled, minAvailable, maxUnavailable, unhealthyPodEvictionPolicy")
    refused(chart, 'enabled: "false"', overlay('\n      enabled: "false"'),
            f"{P}.enabled=false is not true or false; set {P}.enabled: false for no budget")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
