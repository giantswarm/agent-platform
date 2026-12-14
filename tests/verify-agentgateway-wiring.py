#!/usr/bin/env python3
"""Assert the agentgateway component's forwarded values match the 2.x chart.

agentgateway 2.0.0 flattened the upstream chart onto its chart root, so the
meta-package forwards the block un-nested. Two mistakes are easy to make and
both fail only at reconcile time, in the child HelmRelease:

  * putting `valuesKey: agentgateway` back, which hands the chart a block it
    rejects as an unknown property;
  * forwarding `enabled`, which is this umbrella's toggle and not one of the
    chart's keys. The chart validates values with additionalProperties: false.

It also holds the controller at two or more replicas (controller.replicaCount):
the data plane fetches its config over xDS, and a data-plane pod rescheduled
onto a rebooted node waits for a controller to answer. And it holds the two
pods apart: the chart root's topologySpreadConstraints spread them across
kubernetes.io/hostname, selected by the controller's own
`agentgateway: agentgateway` label (the data-plane pods share its name and
instance labels) and the pod-template-hash. More constraints (a zone one) may
sit beside it; each is held to the same selector. And it holds the controller's
budget (controller.podDisruptionBudget, the PDB's spec as the packaging chart
renders it, with the controller's own selector added there): maxUnavailable 1
and no minAvailable, so a drain evicts one pod at a time and the budget never
refuses every eviction, unhealthyPodEvictionPolicy AlwaysAllow, so a pod that
is not Ready never holds its node, no selector of its own, which would
replace the chart's, and no `enabled`: the meta chart builds the spec from its
switch and forwards no block while it is off.

And it holds the images: the block names the agentgateway line's release IN
FULL — controller.image and proxy.image at the line's nested repositories
(giantswarm/agentgateway-upstream/{controller,agentgateway}) with one bare
X.Y.Z tag for both — so the packaging chart's defaults cannot move them (a
value wins over a chart default; giantswarm/agent-platform#608).

Reads a rendered meta-package manifest. Deliberately stdlib-only: the CI image
has no PyYAML.
"""

import re
import sys

VALUES_INDENT = "    "
# One YAML nesting step inside the forwarded block (`toYaml | nindent 4`).
NEST = "  "


def helm_release(manifest: str, name: str) -> list[str]:
    for doc in manifest.split("\n---\n"):
        lines = doc.split("\n")
        if "kind: HelmRelease" in lines and f"  name: {name}" in lines:
            return lines
    sys.exit(f"FAIL: no {name} HelmRelease in the render")


def forwarded_values(lines: list[str]) -> dict[str, list[str]]:
    """The spec.values block, as top-level key -> its nested lines, indentation kept."""
    values: dict[str, list[str]] = {}
    key = None
    for line in lines[lines.index("  values:") + 1 :]:
        if line and not line.startswith(VALUES_INDENT):
            break
        # A sequence under a top-level key is not indented further (toYaml
        # writes `- ` at the key's own column): it belongs to that key.
        if line.startswith(VALUES_INDENT) and not line[len(VALUES_INDENT)].isspace() and not line.startswith(VALUES_INDENT + "- "):
            key = line.strip().rstrip(":").split(":")[0]
            values[key] = []
        elif key:
            values[key].append(line)
    return values


def direct_child(block: list[str], name: str) -> str | None:
    """The scalar value of a DIRECT child of one forwarded top-level key.

    Anchored on that child's own indentation, so a same-named key nested
    deeper -- a `replicaCount` under `controller.horizontalPodAutoscaler`,
    say -- cannot answer for it. Quotes are stripped: a YAML `"2"` is the
    same replica count as a bare 2.
    """
    prefix = VALUES_INDENT + NEST + name + ":"
    for line in block:
        if line.startswith(prefix):
            return line[len(prefix) :].strip().strip("\"'")
    return None


def nested_children(block: list[str], name: str) -> dict[str, str] | None:
    """The scalar children of a DIRECT child map of one forwarded top-level key
    (`controller.podDisruptionBudget`, say), or None when the map is absent.
    A child that is itself a map (a `selector`) maps to an empty string."""
    head = VALUES_INDENT + NEST + name + ":"
    child = VALUES_INDENT + NEST + NEST
    out: dict[str, str] | None = None
    for line in block:
        if out is None:
            if line.rstrip() == head:
                out = {}
            elif line.startswith(head):
                # An inline value: `{}` or a scalar, not a map of keys.
                return {} if line[len(head) :].strip() == "{}" else None
            continue
        if not line.startswith(child):
            break
        if not line[len(child)].isspace():
            key, _, value = line[len(child) :].partition(":")
            out[key] = value.strip().strip("\"'")
    return out


def main(path: str) -> int:
    values = forwarded_values(helm_release(open(path, encoding="utf-8").read(), "agentgateway"))

    if "agentgateway" in values:
        sys.exit("FAIL: agentgateway values still nested under an agentgateway key; the 2.x chart is flat")
    if "enabled" in values:
        sys.exit("FAIL: `enabled` forwarded to the agentgateway chart, whose schema is additionalProperties:false")
    controller = values.get("controller", [])
    images = {}
    for name, block in (("controller", controller), ("proxy", values.get("proxy", []))):
        stripped = [l.strip() for l in block]
        repo = next((l.split(": ", 1)[1] for l in stripped if l.startswith("repository: ")), None)
        tag = next((l.split(": ", 1)[1].strip("\"'") for l in stripped if l.startswith("tag: ")), None)
        images[name] = (repo, tag)
    for name, want in (("controller", "giantswarm/agentgateway-upstream/controller"), ("proxy", "giantswarm/agentgateway-upstream/agentgateway")):
        repo, tag = images[name]
        if repo != want:
            sys.exit(f"FAIL: agentgateway {name}.image.repository is {repo!r}, not {want!r}: the agentgateway line's image under its nested name (giantswarm/agent-platform#608)")
        if not tag or not re.fullmatch(r"\d+\.\d+\.\d+", tag):
            sys.exit(f"FAIL: agentgateway {name}.image.tag is {tag!r}, not a release of the line's stable semver (a bare X.Y.Z — no v, no -gs.N): the meta chart names the release in full so the packaging chart's defaults cannot move it (giantswarm/agent-platform#608)")
    if images["controller"][1] != images["proxy"][1]:
        sys.exit(f"FAIL: the controller ({images['controller'][1]}) and the data plane ({images['proxy'][1]}) name different releases of the line; they move together")
    replicas = direct_child(controller, "replicaCount")
    if replicas is None or not replicas.isdigit() or int(replicas) < 2:
        sys.exit(
            "FAIL: controller.replicaCount is not forwarded at 2 or more (got "
            f"{replicas if replicas is not None else 'nothing'}); a lone controller pod leaves a data-plane pod that "
            "starts on a rebooted node without an xDS server until the controller is rescheduled"
        )
    pdb = nested_children(controller, "podDisruptionBudget")
    if not pdb:
        sys.exit("FAIL: no controller.podDisruptionBudget forwarded to the agentgateway chart; a drain may evict both controller pods at once")
    if "enabled" in pdb:
        sys.exit("FAIL: controller.podDisruptionBudget forwards `enabled`; the packaging chart renders the block as the PodDisruptionBudget's spec, which has no such field, and the apply is refused")
    if "selector" in pdb:
        sys.exit("FAIL: controller.podDisruptionBudget sets a selector; the packaging chart adds the controller's own selector labels, and a second one replaces them")
    if "minAvailable" in pdb or pdb.get("maxUnavailable") != "1":
        sys.exit(
            f"FAIL: controller.podDisruptionBudget is {pdb}, not maxUnavailable: 1 without minAvailable; a drain evicts "
            "one controller pod at a time, and the budget must not refuse every eviction"
        )
    if pdb.get("unhealthyPodEvictionPolicy") != "AlwaysAllow":
        sys.exit(
            f"FAIL: controller.podDisruptionBudget.unhealthyPodEvictionPolicy is {pdb.get('unhealthyPodEvictionPolicy')!r}, "
            "not AlwaysAllow; a controller pod that is not Ready would hold its node's drain"
        )
    spread = values.get("topologySpreadConstraints", [])
    # One entry per list item at the block's own level; a nested list
    # (matchLabelKeys) stays inside its item.
    item_prefix = VALUES_INDENT + "- "
    constraints: list[list[str]] = []
    for line in spread:
        if line.startswith(item_prefix):
            constraints.append([line[len(item_prefix) :].strip()])
        elif constraints and line.strip():
            constraints[-1].append(line.strip())
    keys = set()
    for c in constraints:
        key = next((l.split(": ", 1)[1] for l in c if l.startswith("topologyKey: ")), None)
        if "agentgateway: agentgateway" not in c:
            sys.exit(f"FAIL: the controller spread on {key} does not select the controller's own label agentgateway: agentgateway; name and instance labels also match the data-plane pods")
        if "- pod-template-hash" not in c:
            sys.exit(f"FAIL: the controller spread on {key} has no matchLabelKeys pod-template-hash; a rollout would be spread against the pods it replaces")
        keys.add(key)
    if "kubernetes.io/hostname" not in keys:
        sys.exit("FAIL: no topologySpreadConstraints entry on kubernetes.io/hostname forwarded to the agentgateway chart; both controller pods can land on one node")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
