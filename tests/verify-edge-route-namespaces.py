#!/usr/bin/env python3
"""Assert the namespaces the chart-owned edge's HTTPS listener admits routes from.

The listener selects namespaces by the API server's kubernetes.io/metadata.name
label: the release namespace, the kagent namespace while the kagent UI route
renders there, and gatewayApi.gateway.routeNamespaces. No namespace selector
other than that one, and never `from: All`.

Usage:
  verify-edge-route-namespaces.py <render> <namespace>...
"""

import sys

import yaml


def fail(msg: str) -> None:
    sys.exit(f"FAIL: {msg}")


def main() -> None:
    path, want = sys.argv[1], sys.argv[2:]
    with open(path, encoding="utf-8") as f:
        docs = [d for d in yaml.safe_load_all(f) if isinstance(d, dict)]
    gateways = [d for d in docs if d.get("kind") == "Gateway"]
    listeners = [
        listener
        for gateway in gateways
        for listener in gateway["spec"]["listeners"]
        if listener.get("name") == "https"
    ]
    if len(listeners) != 1:
        fail(f"{len(listeners)} HTTPS listeners in the render, want 1")
    namespaces = listeners[0].get("allowedRoutes", {}).get("namespaces", {})
    if namespaces.get("from") != "Selector":
        fail(f"the HTTPS listener admits routes from {namespaces.get('from')!r}, want Selector")
    selector = namespaces.get("selector", {})
    if selector.get("matchLabels"):
        fail(f"the HTTPS listener's selector has matchLabels {selector['matchLabels']}")
    expressions = selector.get("matchExpressions", [])
    if len(expressions) != 1:
        fail(f"the HTTPS listener's selector has {len(expressions)} expressions, want 1")
    expression = expressions[0]
    if expression.get("key") != "kubernetes.io/metadata.name" or expression.get("operator") != "In":
        fail(f"the HTTPS listener's selector is {expression}, want kubernetes.io/metadata.name In")
    if expression.get("values") != want:
        fail(f"the HTTPS listener admits {expression.get('values')}, want {want}")
    print(f"ok: the HTTPS listener admits routes from {', '.join(want)} only")


if __name__ == "__main__":
    main()
