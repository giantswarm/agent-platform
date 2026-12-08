#!/usr/bin/env python3
"""Check collector access and tenant routing for manager metrics."""

import sys

import yaml

if sys.argv[1] == "--monitors":
    documents = [document for document in yaml.safe_load_all(open(sys.argv[2])) if document]
    for name in ("model-manager", "agent-manager", "cluster-manager"):
        release = next(document for document in documents if document.get("kind") == "HelmRelease" and document["metadata"]["name"] == name)
        values = release["spec"]["values"]
        monitor = values["observability"]["metrics"]["serviceMonitor"] if name == "model-manager" else values["serviceMonitor"]
        assert monitor["enabled"] is True, (name, monitor)
        assert monitor["labels"]["observability.giantswarm.io/tenant"] == "giantswarm", (name, monitor)
else:
    for filename in sys.argv[1:]:
        policy = next(document for document in yaml.safe_load_all(open(filename)) if document and document.get("kind") in ("CiliumNetworkPolicy", "NetworkPolicy") and document["metadata"]["name"] == "model-manager")
        rules = policy["spec"]["ingress"]
        if policy["kind"] == "CiliumNetworkPolicy":
            metrics = [rule for rule in rules if any(port["port"] == "metrics" for entry in rule.get("toPorts", []) for port in entry["ports"])]
            assert len(metrics) == 1, metrics
            assert metrics[0]["fromEndpoints"] == [{"matchLabels": {"io.kubernetes.pod.namespace": "kube-system", "app.kubernetes.io/name": "alloy", "app.kubernetes.io/instance": "alloy-metrics"}}], metrics
            assert not any(rule.get("fromEntities") == ["cluster"] for rule in rules), rules
        else:
            metrics = [rule for rule in rules if any(port["port"] == "metrics" for port in rule.get("ports", []))]
            assert len(metrics) == 1, metrics
            assert metrics[0]["from"] == [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "kube-system"}}, "podSelector": {"matchLabels": {"app.kubernetes.io/name": "alloy", "app.kubernetes.io/instance": "alloy-metrics"}}}], metrics
print("ok: manager metrics collector access and tenant routing")
