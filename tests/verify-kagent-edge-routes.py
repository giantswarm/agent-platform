#!/usr/bin/env python3
"""Assert the kagent controller routes when the data plane is the edge.

The internal GRPCRoute kagent-controller has no hostname, so it attaches to the
internal listener only: on the edge's HTTPS listener it would answer on every
*.<global.domain> host. The public hostname is served by kagent-controller-public
on the HTTPS listener, which reaches the controller's AgentgatewayBackend
directly and carries its own JWT policy.

Usage:
  verify-kagent-edge-routes.py <render>
"""

import sys

import yaml


def fail(msg: str) -> None:
    sys.exit(f"FAIL: {msg}")


def ok(msg: str) -> None:
    print(f"ok: {msg}")


def find(docs: list, kind: str, name: str) -> dict:
    for doc in docs:
        if doc.get("kind") == kind and doc.get("metadata", {}).get("name") == name:
            return doc
    fail(f"no {kind} {name} in the render")
    return {}


def main() -> None:
    with open(sys.argv[1], encoding="utf-8") as f:
        docs = [d for d in yaml.safe_load_all(f) if isinstance(d, dict)]

    inner = find(docs, "GRPCRoute", "kagent-controller")
    if inner["spec"].get("hostnames"):
        fail("the internal kagent-controller route carries hostnames")
    sections = [ref.get("sectionName") for ref in inner["spec"]["parentRefs"]]
    if sections != ["http"]:
        fail(f"the internal kagent-controller route attaches to {sections}, not the internal listener only")
    ok("internal route on the internal listener only")

    public = find(docs, "GRPCRoute", "kagent-controller-public")
    sections = [ref.get("sectionName") for ref in public["spec"]["parentRefs"]]
    if sections != ["https"]:
        fail(f"kagent-controller-public attaches to {sections}, not the HTTPS listener")
    if not public["spec"].get("hostnames"):
        fail("kagent-controller-public has no hostname")
    for rule in public["spec"]["rules"]:
        for ref in rule.get("backendRefs", []):
            if ref.get("kind") != "AgentgatewayBackend" or ref.get("name") != "kagent":
                fail(f"kagent-controller-public reaches {ref}, not the controller's AgentgatewayBackend")
    ok("public route on the HTTPS listener with its hostname, straight to the controller")

    policy = find(docs, "AgentgatewayPolicy", "kagent-controller-public-jwt")
    targets = [(t["kind"], t["name"]) for t in policy["spec"]["targetRefs"]]
    if targets != [("GRPCRoute", "kagent-controller-public")]:
        fail(f"kagent-controller-public-jwt targets {targets}")
    if not policy["spec"].get("traffic", {}).get("jwtAuthentication"):
        fail("kagent-controller-public-jwt has no jwtAuthentication")
    ok("public route under its own JWT policy")


if __name__ == "__main__":
    main()
