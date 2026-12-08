#!/usr/bin/env python3
"""Check literal backend addresses for discovery and actor inference policies."""

import ipaddress
import sys

import yaml

from render_model_manager_policy import run

for flavor in ("cilium", "kubernetes"):
    for address in ("192.0.2.10", "fd00::10"):
        authority = f"[{address}]" if ":" in address else address
        cidr = str(ipaddress.ip_network(address))
        for scheme, suffix, port in (("http", ":11434", 11434), ("http", "", 80), ("https", "", 443)):
            endpoint = f"{scheme}://{authority}{suffix}"
            result = run([*sys.argv[1:], "--set", f"networkPolicy.flavor={flavor}", "--set", f"model-manager.ollama.endpoint={endpoint}"], capture_output=True, text=True, check=True)
            policies = {document["metadata"]["name"]: document for document in yaml.safe_load_all(result.stdout) if document and document.get("kind") in ("CiliumNetworkPolicy", "NetworkPolicy")}
            actor = "substrate-atenet-egress" + ("-egress" if flavor == "kubernetes" else "")
            for name in ("model-manager", actor):
                rules = policies[name]["spec"]["egress"]
                if flavor == "cilium":
                    matched = any(cidr in rule.get("toCIDR", []) and any(str(entry["port"]) == str(port) for group in rule.get("toPorts", []) for entry in group.get("ports", [])) for rule in rules)
                    assert not any(peer.get("matchName") in (address, authority) for rule in rules for peer in rule.get("toFQDNs", [])), (name, endpoint)
                else:
                    matched = any(any(peer.get("ipBlock", {}).get("cidr") == cidr for peer in rule.get("to", [])) and any(entry["port"] == port for entry in rule.get("ports", [])) for rule in rules)
                assert matched, (name, flavor, endpoint, cidr, port)
            print(f"ok: {flavor}: {endpoint} reaches {cidr} on {port}")
    for port in (0, 65536):
        result = run([*sys.argv[1:], "--set", f"networkPolicy.flavor={flavor}", "--set", f"model-manager.ollama.endpoint=http://[fd00::10]:{port}"], capture_output=True, text=True)
        assert result.returncode and "backend endpoint port" in result.stderr, result.stderr
