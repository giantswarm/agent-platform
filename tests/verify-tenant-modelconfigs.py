#!/usr/bin/env python3
"""Assert the render of an organization's own ModelConfig (giantswarm/agent-platform#759, #1268).

What the policies' CEL decides for a listener and a direct base URL, an
unserved provider, a Secret outside the prefix from a requester who may not
read it, and a typed tenant credential is proven on a local API server by
verify-organization-namespaces.py; this script pins what the connectivity
chart renders:

- with agentPlatformOrganizations.enabled off, neither
  agent-platform-tenant-model-routing nor agent-platform-tenant-secret-creation
  renders, and each modelconfig-llm-routing MutatingAdmissionPolicy selects
  and binds the kagent namespace only;
- on, both policies render (Fail, bound with Deny) for every namespace
  labelled agent-platform.giantswarm.io/organization but the kagent
  namespace: the model routing one over modelconfigs.api.kagent.dev of every
  version, created or updated, with each listener provider's block and
  listener URL (an OpenAI model's ends in /v1); the Secret one over Secret
  creation only, for names outside the tenant-credential- prefix, with the
  authorizer's check; agent-platform-tenant-model-credentials excepts no
  writer. Each modelconfig-llm-routing policy (Ignore) selects no namespace
  itself and gets a binding for those namespaces, beside its kagent one and
  one for the platform public namespace public-agents by name
  (giantswarm/giantswarm#39639), which is routed as the kagent namespace;
- with a serving model-manager (giantswarm/giantswarm#39175) and
  llmRouting.models naming Anthropic only, the model routing policy also
  serves OpenAI at the listener's /v1, the format model-manager's models are
  called in, and a modelconfig-llm-routing-openai policy fills it in, bound
  to the Organizations' namespaces only: the kagent namespace and public-agents
  keep today's routing. With llmRouting.models naming OpenAI too, OpenAI is served once and
  its policy keeps both bindings; with organizations off, model-manager adds
  no policy;
- on, the render fails, naming the key, with llmRouting off and without the
  modelconfig-llm-routing policy (llmRouting.modelConfigPolicy.enabled off, or
  MutatingAdmissionPolicy not served).

Needs PyYAML. HELM selects the binary.

Usage: verify-tenant-modelconfigs.py CONNECTIVITY_CHART
"""

import os
import subprocess
import sys

import yaml

HELM = os.environ.get("HELM", "helm")
BASE = [
    "--namespace", "agent-platform",
    "--set", "ingress.parentRefs[0].name=x",
    "--set", "kagent.harness.snapshotLocation=s3://ci-agent-snapshots/agents",
    "--set", "kagent.namespaceOverride=kagent",
    "--set", "components.kagent.enabled=true",
    "--set", "components.agent-manager.enabled=true",
    "--set", "global.domain=ci.example.com",
    "--set", "global.identity.issuerUrl=https://dex.ci.example.com",
    "--set", "global.identity.clientId=platform",
    "--set", "global.identity.existingSecret=platform-oauth",
    "--set", "llmRouting.enabled=true",
    # The operator's names, which the meta chart derives onto this release.
    "-f", os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixtures", "organizations-operator-values.yaml"),
]
ORGS = ["--set", "agentPlatformOrganizations.enabled=true", "--set", "kagent.fluxServiceAccountName=kagent-flux",
        "--set", "global.domain=ci.example.com"]
LISTENER = "http://agentgateway.agent-platform.svc.cluster.local:8081"
MAP = ["--api-versions", "admissionregistration.k8s.io/v1/MutatingAdmissionPolicy"]
ON = ORGS + MAP
OPENAI = ["--set", "llmRouting.models[0].name=anthropic", "--set", "llmRouting.models[0].provider=Anthropic",
          "--set", "llmRouting.models[0].baseURL=https://api.anthropic.com/v1",
          "--set", "llmRouting.models[1].name=openai", "--set", "llmRouting.models[1].provider=OpenAI",
          "--set", "llmRouting.models[1].baseURL=https://api.openai.com/v1"]
ANTHROPIC = ["--set", "llmRouting.models[0].name=anthropic", "--set", "llmRouting.models[0].provider=Anthropic",
             "--set", "llmRouting.models[0].baseURL=https://api.anthropic.com/v1"]
MODEL_MANAGER = ["--set", "components.model-manager.enabled=true", "--set", "components.modelServing.enabled=true",
                 "--api-versions", "serving.kserve.io/v1alpha2"]
NEW = ["agent-platform-tenant-model-routing", "agent-platform-tenant-secret-creation"]
ORG_NS = [{"key": "agent-platform.giantswarm.io/organization", "operator": "Exists"},
          {"key": "kubernetes.io/metadata.name", "operator": "NotIn", "values": ["kagent"]}]
ROUTING = "agent-platform-connectivity-modelconfig-llm-routing"
# The kagent namespace and the platform public namespace, each bound by name.
PLATFORM = [{"matchLabels": {"kubernetes.io/metadata.name": "kagent"}}, {"matchLabels": {"kubernetes.io/metadata.name": "public-agents"}}]


def fail(msg: str) -> None:
    sys.exit(f"FAIL: {msg}")


def ok(msg: str) -> None:
    print(f"ok: {msg}")


def helm(chart: str, args: list):
    return subprocess.run([HELM, "template", "t", chart, *BASE, *args], capture_output=True, text=True)


def render(chart: str, args: list) -> list:
    r = helm(chart, args)
    if r.returncode != 0:
        fail(f"helm template {' '.join(args)}:\n{r.stderr}")
    return [d for d in yaml.safe_load_all(r.stdout) if d]


def refused(chart: str, args: list, needles: list, what: str) -> None:
    r = helm(chart, args)
    if r.returncode == 0 or not all(n in r.stderr for n in needles):
        fail(f"{what}: want a failed render naming {needles}, got rc {r.returncode}:\n{r.stderr}")
    ok(what)


def find(docs: list, kind: str, name: str):
    return next((d for d in docs if d.get("kind") == kind and d["metadata"]["name"] == name), None)


def credentials_exception(docs: list) -> str:
    vap = find(docs, "ValidatingAdmissionPolicy", "agent-platform-tenant-model-credentials")
    return vap["spec"]["validations"][0]["expression"]


def routing_policies(docs: list, count: int = 2) -> dict:
    """Each modelconfig-llm-routing policy -> (its namespaceSelector, its bindings' namespaceSelectors)."""
    out = {}
    for d in docs:
        if d.get("kind") == "MutatingAdmissionPolicy" and d["metadata"]["name"].startswith(ROUTING):
            out[d["metadata"]["name"]] = (d["spec"]["matchConstraints"].get("namespaceSelector"), [])
    for d in docs:
        if d.get("kind") == "MutatingAdmissionPolicyBinding" and d["spec"]["policyName"] in out:
            out[d["spec"]["policyName"]][1].append(d["spec"].get("matchResources", {}).get("namespaceSelector"))
    if len(out) != count:
        fail(f"want a modelconfig-llm-routing policy per listener provider ({count}), got {sorted(out)}")
    return out


def check_off(chart: str) -> None:
    docs = render(chart, MAP + OPENAI)
    present = [n for n in NEW if find(docs, "ValidatingAdmissionPolicy", n) or find(docs, "ValidatingAdmissionPolicyBinding", n)]
    if present:
        fail(f"off, the chart renders {present}")
    kagent = {"matchLabels": {"kubernetes.io/metadata.name": "kagent"}}
    for name, (selector, bindings) in routing_policies(docs).items():
        if selector != kagent or bindings != [kagent]:
            fail(f"off, {name} selects {selector} and binds {bindings}, want the kagent namespace only")
    ok("off, no tenant ModelConfig policy renders and the modelconfig-llm-routing policies act in the kagent namespace only")


def check_on(chart: str) -> None:
    docs = render(chart, ON + OPENAI)
    for name in NEW:
        vap = find(docs, "ValidatingAdmissionPolicy", name)
        vapb = find(docs, "ValidatingAdmissionPolicyBinding", name)
        if vap is None or vapb is None:
            fail(f"on, {name} or its binding is missing")
        if vap["spec"].get("failurePolicy") != "Fail":
            fail(f"{name} failurePolicy is {vap['spec'].get('failurePolicy')}, want Fail")
        if vapb["spec"].get("policyName") != name or vapb["spec"].get("validationActions") != ["Deny"]:
            fail(f"{name}'s binding is {vapb['spec']}, want the policy with Deny")
        if vap["spec"]["matchConstraints"].get("namespaceSelector", {}).get("matchExpressions") != ORG_NS:
            fail(f"{name} selects {vap['spec']['matchConstraints'].get('namespaceSelector')}, want the Organizations' namespaces but kagent")
    routing = find(docs, "ValidatingAdmissionPolicy", NEW[0])["spec"]
    want = [{"apiGroups": ["api.kagent.dev"], "apiVersions": ["*"], "operations": ["CREATE", "UPDATE"], "resources": ["modelconfigs"]}]
    if routing["matchConstraints"]["resourceRules"] != want:
        fail(f"{NEW[0]} matches {routing['matchConstraints']['resourceRules']}, want {want}")
    served = next(v["expression"] for v in routing["variables"] if v["name"] == "served")
    want_served = f"{{'anthropic': ['anthropic', '{LISTENER}'], 'openai': ['openAI', '{LISTENER}/v1']}}"
    if served != want_served:
        fail(f"{NEW[0]} serves {served}, want {want_served}")
    ok(f"{NEW[0]} holds every ModelConfig of the Organizations' namespaces to the listener's providers and URLs")
    secrets = find(docs, "ValidatingAdmissionPolicy", NEW[1])["spec"]
    want = [{"apiGroups": [""], "apiVersions": ["v1"], "operations": ["CREATE"], "resources": ["secrets"]}]
    if secrets["matchConstraints"]["resourceRules"] != want:
        fail(f"{NEW[1]} matches {secrets['matchConstraints']['resourceRules']}, want {want}")
    if "'tenant-credential-'" not in secrets["matchConditions"][0]["expression"] or "authorizer" not in secrets["validations"][0]["expression"]:
        fail(f"{NEW[1]} does not ask the authorizer for Secrets outside the prefix: {secrets}")
    ok(f"{NEW[1]} asks the authorizer on the creation of a Secret outside the tenant-credential- prefix")
    exception = credentials_exception(docs)
    if "system:serviceaccount" in exception or "default-model-config" in exception:
        fail(f"on, a writer is excepted from the key rule: {exception}")
    ok("on, no ModelConfig of an organization namespace names the platform's key, for any writer")
    kagent = {"matchLabels": {"kubernetes.io/metadata.name": "kagent"}}
    for name, (selector, bindings) in routing_policies(docs).items():
        policy = find(docs, "MutatingAdmissionPolicy", name)
        if policy["spec"]["failurePolicy"] != "Ignore":
            fail(f"{name} failurePolicy is {policy['spec']['failurePolicy']}, want Ignore (the validating policy refuses an empty baseUrl)")
        if selector is not None or sorted(bindings, key=str) != sorted([*PLATFORM, {"matchExpressions": ORG_NS}], key=str):
            fail(f"on, {name} selects {selector} and binds {bindings}, want the kagent namespace, public-agents and the Organizations' namespaces")
    ok("on, each modelconfig-llm-routing policy (Ignore) fills in the listener in the kagent namespace, public-agents and the Organizations' namespaces")


def served(docs: list) -> str:
    routing = find(docs, "ValidatingAdmissionPolicy", NEW[0])["spec"]
    return next(v["expression"] for v in routing["variables"] if v["name"] == "served")


def check_model_manager(chart: str) -> None:
    kagent = {"matchLabels": {"kubernetes.io/metadata.name": "kagent"}}
    org = {"matchExpressions": ORG_NS}
    both = sorted([*PLATFORM, org], key=str)
    openai = f"{ROUTING}-openai"

    docs = render(chart, ON + ANTHROPIC + MODEL_MANAGER)
    want = f"{{'anthropic': ['anthropic', '{LISTENER}'], 'openai': ['openAI', '{LISTENER}/v1']}}"
    if served(docs) != want:
        fail(f"anthropic-only with model-manager serving, {NEW[0]} serves {served(docs)}, want {want}")
    policies = routing_policies(docs)
    if sorted(policies[ROUTING][1], key=str) != both:
        fail(f"anthropic-only with model-manager serving, {ROUTING} binds {policies[ROUTING][1]}, want the kagent namespace, public-agents and the Organizations' namespaces")
    if openai not in policies or policies[openai] != (None, [org]):
        fail(f"anthropic-only with model-manager serving, {openai} is {policies.get(openai)}, want no selector and the Organizations' binding only")
    ok("with model-manager serving, an Organization's OpenAI ModelConfig is held to and filled in with the listener's /v1, in the Organizations' namespaces only")

    docs = render(chart, ON + ANTHROPIC)
    want = f"{{'anthropic': ['anthropic', '{LISTENER}']}}"
    if served(docs) != want:
        fail(f"anthropic-only without model-manager, {NEW[0]} serves {served(docs)}, want {want}")
    routing_policies(docs, 1)
    ok("without model-manager, the Organizations are served llmRouting.models' providers only")

    docs = render(chart, ON + OPENAI + MODEL_MANAGER)
    want = f"{{'anthropic': ['anthropic', '{LISTENER}'], 'openai': ['openAI', '{LISTENER}/v1']}}"
    if served(docs) != want:
        fail(f"OpenAI in llmRouting.models with model-manager serving, {NEW[0]} serves {served(docs)}, want {want}")
    for name, (_, bindings) in routing_policies(docs).items():
        if sorted(bindings, key=str) != both:
            fail(f"OpenAI in llmRouting.models with model-manager serving, {name} binds {bindings}, want the kagent namespace, public-agents and the Organizations' namespaces")
    ok("with OpenAI in llmRouting.models and model-manager serving, OpenAI is served once and filled in in both")

    docs = render(chart, MAP + ANTHROPIC + MODEL_MANAGER)
    if find(docs, "ValidatingAdmissionPolicy", NEW[0]) is not None:
        fail(f"organizations off, {NEW[0]} renders")
    policies = routing_policies(docs, 1)
    if policies[ROUTING] != (kagent, [kagent]):
        fail(f"organizations off with model-manager serving, {ROUTING} is {policies[ROUTING]}, want the kagent namespace only")
    ok("organizations off, model-manager serving adds no modelconfig-llm-routing policy")


def main() -> None:
    chart = sys.argv[1]
    check_off(chart)
    check_on(chart)
    check_model_manager(chart)
    refused(chart, ["--set", "llmRouting.enabled=false"] + ON, ["agentPlatformOrganizations.enabled needs llmRouting.enabled"],
            "with llmRouting off the render fails")
    refused(chart, ORGS, ["agentPlatformOrganizations.enabled needs the modelconfig-llm-routing MutatingAdmissionPolicy", "admissionregistration.k8s.io/v1"],
            "without MutatingAdmissionPolicy served the render fails")
    refused(chart, ON + ["--set", "llmRouting.modelConfigPolicy.enabled=false"],
            ["agentPlatformOrganizations.enabled needs the modelconfig-llm-routing MutatingAdmissionPolicy", "llmRouting.modelConfigPolicy.enabled"],
            "with llmRouting.modelConfigPolicy.enabled off the render fails")

if __name__ == "__main__":
    main()
