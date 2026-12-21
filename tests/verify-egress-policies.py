#!/usr/bin/env python3
"""Assert the platform's EgressPolicies (egressPolicies).

The meta chart derives a map of EgressPolicy specs keyed by name and hands it to
the connectivity release, which renders one EgressPolicy per entry in the kagent
namespace. This test asserts:
  - with the ChatGPT login on, the map carries chatgpt, the login's spec;
  - an installation's entry replaces the derived one of its name whole, an own
    name is added beside it, and false removes a derived entry;
  - the installation's input never reaches the connectivity release (omitKeys):
    only the derived map does;
  - true, a key that is no object name, a value that is no object, a value with
    a template expression and egressPolicies with kagent off fail the render,
    each naming the key;
  - models keeps its own checks on the shared validation;
  - the connectivity chart renders each object entry in the kagent namespace,
    labelled curated (agent-platform-operator copies it into every
    organization namespace), nothing for false, and nothing with kagent off.
The workspaces fixture's github instance has sign-in, so the meta chart also
derives its forge policy github (tests/verify-forge-egress-policies.py); this
test leaves it out of its comparisons.
"""

import json
import os
import subprocess
import sys

import yaml

HELM = os.environ.get("HELM", "helm")
CI = ["--set", "components.flux.enabled=false"]
LOGIN_ON = ["-f", "tests/fixtures/workspaces-values.yaml", "-f", "tests/fixtures/workspaces-agents-values.yaml",
            "--set", "components.substrate.enabled=true", "-f", "tests/fixtures/chatgpt-personal-login-values.yaml",
            "--set", "global.domain=ci.example.com",
            "--set", "global.identity.issuerUrl=https://dex.ci.example.com",
            "--set", "global.identity.clientId=platform",
            "--set", "global.identity.existingSecret=platform-oauth",
            "--set", "muster.muster.oauth.server.existingSecret=platform-oauth"]
CONN_DIR = "helm/agent-platform-connectivity"
CONN_BASE = ["-f", f"{CONN_DIR}/ci/ci-values.yaml", "--set", "components.kagent.enabled=true"]
CHATGPT = {"destinations": [{"origin": "https://chatgpt.com", "overrides": [{
    "match": {"path": {"prefix": "/backend-api/codex/"}}, "authentication": {"header": "Authorization", "prefix": "Bearer ",
    "credentialProvider": {"name": "muster.giantswarm.io", "path": "chatgpt/api"}}}]}]}
REGISTRY = {"destinations": [{"origin": "https://registry.example.com"}]}


def fail(msg: str) -> None:
    sys.exit(f"FAIL: {msg}")


def ok(msg: str) -> None:
    print(f"ok: {msg}")


def run(cmd: list, expect_fail: bool = False) -> str:
    r = subprocess.run(cmd, capture_output=True, text=True)
    if expect_fail:
        if r.returncode == 0:
            fail(f"the render passed but had to fail: {' '.join(cmd)}")
        return r.stderr
    if r.returncode != 0:
        fail(f"the render failed: {' '.join(cmd)}\n{r.stderr}")
    return r.stdout


def meta(chart: str, flags: list, expect_fail: bool = False) -> str:
    return run([HELM, "template", "t", chart, "-f", f"{chart}/ci/ci-values.yaml", *CI, *flags], expect_fail)


def connectivity_values(render: str) -> dict:
    for doc in yaml.safe_load_all(render):
        if doc and doc.get("kind") == "HelmRelease" and doc["metadata"]["name"] == "agent-platform-connectivity":
            return doc["spec"].get("values") or {}
    fail("no HelmRelease agent-platform-connectivity in the render")
    return {}


FORGE = "github"


def without_forge(policies: dict) -> dict:
    return {k: v for k, v in (policies or {}).items() if k != FORGE}


def derived(chart: str, flags: list) -> dict:
    return without_forge(connectivity_values(meta(chart, flags)).get("egressPolicies"))


def own(policies: dict) -> list:
    return ["--set-json", f"egressPolicies={json.dumps(policies)}"]


def policies_of(render: str) -> dict:
    return {d["metadata"]["name"]: d for d in yaml.safe_load_all(render) if d and d.get("kind") == "EgressPolicy"}


def main(chart: str) -> int:
    print("--> the meta chart derives the map")
    if derived(chart, []):
        fail("without the ChatGPT login and without egressPolicies the connectivity release carries egressPolicies")
    if derived(chart, LOGIN_ON) != {"chatgpt": CHATGPT}:
        fail(f"with the ChatGPT login on, egressPolicies is {derived(chart, LOGIN_ON)}, want chatgpt alone")
    ok("nothing by default; chatgpt, the login's spec, with the ChatGPT login on")

    replaced = derived(chart, [*LOGIN_ON, *own({"chatgpt": REGISTRY})])
    if replaced != {"chatgpt": REGISTRY}:
        fail(f"an own chatgpt does not replace the derived one whole: {replaced}")
    added = derived(chart, [*LOGIN_ON, *own({"registry": REGISTRY})])
    if added != {"chatgpt": CHATGPT, "registry": REGISTRY}:
        fail(f"an own entry is not added beside the derived ones: {added}")
    removed = connectivity_values(meta(chart, [*LOGIN_ON, *own({"chatgpt": False, "registry": REGISTRY})]))
    if without_forge(removed.get("egressPolicies")) != {"registry": REGISTRY}:
        fail(f"false does not remove the derived chatgpt, or the input reaches the connectivity release: {removed.get('egressPolicies')}")
    gone = connectivity_values(meta(chart, [*LOGIN_ON, *own({"chatgpt": False, FORGE: False})]))
    if "egressPolicies" in gone:
        fail(f"with every policy removed the connectivity release still gets egressPolicies (the input is forwarded): {gone['egressPolicies']}")
    ok("an own entry replaces the derived one whole, an own name is added, false removes a derived one, and only the derived map is forwarded")

    print("--> the meta chart refuses what is no EgressPolicy spec")
    for policies, needle, what in (
        ({"chatgpt": True}, "egressPolicies.chatgpt is true", "true"),
        ({"Bad_Name": REGISTRY}, 'egressPolicies key "Bad_Name" must be a valid EgressPolicy name', "a key that is no object name"),
        ({"registry": ["https://registry.example.com"]}, "egressPolicies.registry must be an object", "a value that is no object"),
        ({"registry": {"destinations": [{"origin": "{{ .Values.x }}"}]}}, "egressPolicies.registry must contain literal values", "a template expression"),
    ):
        err = meta(chart, [*LOGIN_ON, *own(policies)], expect_fail=True)
        if needle not in err:
            fail(f"{what} failed for another reason (expected {needle!r}):\n{err}")
    err = meta(chart, ["--set", "components.kagent.enabled=false", "--set", "components.substrate.enabled=false",
                       "--set", "workspaces.enabled=false", *own({"registry": REGISTRY})], expect_fail=True)
    if "egressPolicies requires the kagent component" not in err:
        fail(f"egressPolicies with kagent off failed for another reason:\n{err}")
    err = meta(chart, ["--set-json", 'models={"Bad_Name":{"provider":"OpenAI","model":"m"}}'], expect_fail=True)
    if 'models key "Bad_Name" must be a valid ModelConfig name' not in err:
        fail(f"models lost its name check on the shared validation:\n{err}")
    ok("true, an invalid name, a non-object, a template expression and kagent off fail naming the key; models keeps its check")

    print("--> the connectivity chart renders each entry")
    out = run([HELM, "template", "t", CONN_DIR, *CONN_BASE, "--set", "kagent.namespaceOverride=kagent",
               *own({"chatgpt": CHATGPT, "registry": REGISTRY, "removed": False})])
    rendered = policies_of(out)
    if set(rendered) != {"chatgpt", "registry"}:
        fail(f"the connectivity chart renders EgressPolicies {sorted(rendered)}, want chatgpt and registry")
    for name, spec in (("chatgpt", CHATGPT), ("registry", REGISTRY)):
        doc = rendered[name]
        if doc["metadata"]["namespace"] != "kagent" or doc["spec"] != spec or doc["apiVersion"] != "api.kagent.dev/v1alpha3":
            fail(f"the EgressPolicy {name} is not its entry's spec in the kagent namespace:\n{yaml.safe_dump(doc)}")
        if doc["metadata"].get("labels", {}).get("agent-platform.giantswarm.io/curated") != "true":
            fail(f"the EgressPolicy {name} is not curated: agent-platform-operator copies no other into organization namespaces")
    off = run([HELM, "template", "t", CONN_DIR, "-f", f"{CONN_DIR}/ci/ci-values.yaml", "--set", "components.kagent.enabled=false",
               *own({"registry": REGISTRY})])
    if policies_of(off):
        fail("with kagent off the connectivity chart renders an EgressPolicy")
    ok("one curated EgressPolicy per object entry in the kagent namespace, none for false, none with kagent off")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
