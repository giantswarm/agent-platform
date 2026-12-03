#!/usr/bin/env python3
"""Assert that no route reaches the kagent controller's A2A HTTP paths.

The controller serves A2A JSON-RPC at POST /agents/<namespace>/<name> and the
agent card at GET /agents/<namespace>/<name>/.well-known/agent-card.json on its
API port. Outside A2A clients reach agents through klaus-gateway's A2A server
instead, so the connectivity release renders no HTTPRoute on /agents/, no
policy for one and no BackendTrafficPolicy target naming one, whatever the
data plane, the edge or the JWT policy.

Usage:
  verify-kagent-a2a-route.py [--edge|--no-jwt] <render>
"""

import sys

import yaml

RETIRED = {"kagent-a2a", "kagent-a2a-public", "kagent-a2a-jwt"}


def fail(msg: str) -> None:
    sys.exit(f"FAIL: {msg}")


def ok(msg: str) -> None:
    print(f"ok: {msg}")


def load(path: str) -> list:
    with open(path, encoding="utf-8") as f:
        return [d for d in yaml.safe_load_all(f) if d]


def serves_agents(route: dict) -> bool:
    for rule in route.get("spec", {}).get("rules", []):
        for match in rule.get("matches", []):
            if match.get("path", {}).get("value", "").startswith("/agents"):
                return True
    return False


def main() -> None:
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    if len(args) != 1:
        fail("usage: verify-kagent-a2a-route.py [--edge|--no-jwt] <render>")
    docs = load(args[0])
    named = sorted(d["metadata"]["name"] for d in docs if d.get("metadata", {}).get("name") in RETIRED)
    if named:
        fail(f"retired kagent A2A HTTP objects render: {named}")
    routes = sorted(d["metadata"]["name"] for d in docs if d.get("kind") == "HTTPRoute" and serves_agents(d))
    if routes:
        fail(f"HTTPRoutes serve the controller's /agents/ paths: {routes}")
    for d in docs:
        if d.get("kind") != "BackendTrafficPolicy":
            continue
        targets = [t.get("name") for t in d.get("spec", {}).get("targetRefs", []) if t.get("name") in RETIRED]
        if targets:
            fail(f"BackendTrafficPolicy {d['metadata']['name']} targets retired routes {targets}")
    ok("no route, policy or BackendTrafficPolicy target reaches the controller's /agents/ paths")


if __name__ == "__main__":
    main()
