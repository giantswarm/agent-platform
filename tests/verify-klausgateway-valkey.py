#!/usr/bin/env python3
"""Assert the gateway's Valkey routing-store defaults (giantswarm/klaus-gateway#252).

With klausGateway.routing.store: valkey the meta chart fills the klaus-gateway
release's routing.valkey block from the platform's own Valkey: url from the
valkey release's Service, existingSecret and passwordKey from the Secret and
key its default user authenticates with. An operator's own value wins, and
with any other store nothing about Valkey is forwarded (the live klaus-gateway
chart of an installation still on 1.5.x would refuse the key).

Reads a rendered meta-package manifest (stdout of `helm template`, PyYAML).
Modes: --memory (no routing.valkey forwarded), --defaults (all three filled),
--own (the operator's url and Secret kept, the key filled).

With Slack on the Valkey routing store and the Secret link store, the pods
share their state, and the meta chart derives replicaCount: 2
(giantswarm/klaus-gateway#651). Modes: --replicas-2 (derived), --replicas-3
(an own replicaCount kept), --replicas-none (no replicaCount forwarded).
Multiple replicas are excluded from kube-downscaler without replacing custom post-renderers.
"""

import sys

import yaml


def gateway_release(path: str) -> dict:
    with open(path, encoding="utf-8") as f:
        for doc in yaml.safe_load_all(f):
            if not doc or doc.get("kind") != "HelmRelease":
                continue
            if doc["metadata"]["name"] == "klaus-gateway":
                return doc["spec"]
    sys.exit("FAIL: no klaus-gateway HelmRelease in the render")


def gateway_values(path: str) -> dict:
    return gateway_release(path).get("values", {})


def main() -> None:
    mode, path = sys.argv[1], sys.argv[2]
    if mode.startswith("--replicas-"):
        got = gateway_values(path).get("replicaCount")
        want = {"--replicas-1": 1, "--replicas-2": 2, "--replicas-3": 3, "--replicas-none": None}[mode]
        if got != want:
            sys.exit(f"FAIL: replicaCount {got!r}, want {want!r}")
        post_renderers = gateway_release(path).get("postRenderers", [])
        custom = {"kustomize": {"images": [{"name": "fixture", "newTag": "preserved"}]}}
        if not post_renderers or post_renderers[0] != custom:
            sys.exit("FAIL: custom post-renderer was replaced")
        patches = [
            patch
            for renderer in post_renderers
            for patch in renderer.get("kustomize", {}).get("patches", [])
            if "downscaler/exclude" in patch.get("patch", "")
        ]
        if len(patches) != (1 if want is not None and want > 1 else 0):
            sys.exit(f"FAIL: downscaler exclusion patches {patches!r}, replicas {want!r}")
        if patches:
            target = patches[0]["target"]
            if target != {"group": "apps", "version": "v1", "kind": "Deployment", "labelSelector": "app.kubernetes.io/instance=klaus-gateway"}:
                sys.exit(f"FAIL: downscaler exclusion target {target!r}")
            patch = yaml.safe_load(patches[0]["patch"])
            if patch["metadata"]["annotations"] != {"downscaler/exclude": "true"}:
                sys.exit(f"FAIL: downscaler exclusion annotation {patch!r}")
        print(f"ok: replicaCount = {got!r}")
        return
    routing = gateway_values(path).get("routing", {})
    valkey = routing.get("valkey")
    if mode == "--memory":
        if valkey is not None:
            sys.exit(f"FAIL: routing.store memory must forward no routing.valkey, got {valkey!r}")
        print("ok: memory store forwards no routing.valkey")
        return
    if valkey is None:
        sys.exit("FAIL: routing.store valkey without a routing.valkey block")
    want = {
        "--defaults": {"url": "valkey:6379", "existingSecret": "platform-secrets", "passwordKey": "valkey-password"},
        "--own": {"url": "cache.example.internal:6380", "existingSecret": "my-valkey", "passwordKey": "valkey-password"},
    }[mode]
    got = {k: valkey.get(k) for k in want}
    if got != want:
        sys.exit(f"FAIL: routing.valkey {got!r}, want {want!r}")
    print(f"ok: routing.valkey = {got}")


if __name__ == "__main__":
    main()
