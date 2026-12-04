#!/usr/bin/env python3
"""Verify credential destination admission and writer authorization on a real API server.

CRDs come from the component chart floors. No credential Secret is read.
Run through make verify-credential-destinations, or pass both chart directories.
"""
import json
import os
import re
import subprocess
import sys
import time

import yaml

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from apiserver import APIServer  # noqa: E402

HELM = os.environ.get("HELM", "helm")
POLICY = "agent-platform-credential-destinations"
WRITERS = "agent-platform-credential-destinations-writers"
REFS = "agent-platform-tenant-credential-refs"
OPERATOR_CONFIGMAPS = "agent-platform-organization-operator-configmaps"
OPERATOR_NAMESPACES = "agent-platform-organization-operator-namespaces"
OPERATOR = "system:serviceaccount:agent-platform:agent-platform-operator"
PUBLIC = "public-agents"
KAGENT_NS = "kagent"
AGENTS_LABEL = "agent-platform.giantswarm.io/agents"
OPERATOR_CONFIGMAPS_MESSAGE = "creates only the ConfigMap credential-destinations"
LIST = "credential-destinations"
ORG_LABEL = "agent-platform.giantswarm.io/organization"
ORG = "agents-acme"
OTHER = "agents-other"
EMPTY = "agents-empty"
PLAIN = "not-an-organization"
FLUX_NS = "org-flux"
CREDENTIAL_API = "system:serviceaccount:agent-platform-credential-api:credential-api"
MESSAGE = "list does not allow"
NOT_FOUND = "no params found"
WRITERS_MESSAGE = "is written by credential-api"
REFS_MESSAGE = "may name only tenant credentials"
BASE = [
    "--namespace", "agent-platform",
    "--set", "ingress.parentRefs[0].name=x",
    "--set", "kagent.harness.snapshotLocation=s3://a/b",
    "--set", "global.domain=ci.example.com",
    "--set", "global.identity.issuerUrl=https://dex.ci.example.com",
    "--set", "global.identity.clientId=platform",
    "--set", "global.identity.existingSecret=platform-oauth",
]
KAGENT = ["--set", "components.kagent.enabled=true"]
NO_MUSTER = ["--set", "components.muster.enabled=false", "--set", "components.agent-platform-mcps.enabled=false"]
FLUX = ["--set", f"agentPlatformOrganizations.fluxNamespace={FLUX_NS}", "--set", "agentPlatformOrganizations.fluxSource.name=fleet"]
DENY = ["--set", "credentialDestinations.validationActions={Deny,Audit}"]
ORGS = ["-f", os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixtures", "organizations-operator-values.yaml"),
        "--set", "agentPlatformOrganizations.enabled=true", "--set", "llmRouting.enabled=true",
        "--api-versions", "admissionregistration.k8s.io/v1/MutatingAdmissionPolicy"]
MUSTER_RULE = {"apiGroups": ["muster.giantswarm.io"], "apiVersions": ["*"], "operations": ["CREATE", "UPDATE"], "resources": ["mcpservers"]}
KAGENT_RULE = {"apiGroups": ["api.kagent.dev"], "apiVersions": ["*"], "operations": ["CREATE", "UPDATE"],
               "resources": ["egresspolicies", "modelconfigs"]}
EGRESS_RULE = {**KAGENT_RULE, "resources": ["egresspolicies"]}
MODEL_ROUTING = "agent-platform-tenant-model-routing"
MODEL_DESTINATION_MESSAGE = "model name matches a listener route outside"
MUSTER_CRD = "mcpservers.muster.giantswarm.io"
KAGENT_CRDS = ("egresspolicies.api.kagent.dev", "modelconfigs.api.kagent.dev")

API = None
results = []


def fail(msg):
    sys.exit(f"FAIL: {msg}")


def helm(chart, *extra):
    return subprocess.run([HELM, "template", "t", chart, *BASE, *extra], capture_output=True, text=True)


def render(chart, *extra):
    r = helm(chart, *extra)
    if r.returncode != 0:
        fail(f"helm template {' '.join(extra)}:\n{r.stderr}")
    return [d for d in yaml.safe_load_all(r.stdout) if d and d["metadata"]["name"] in (POLICY, WRITERS, REFS, MODEL_ROUTING, OPERATOR_CONFIGMAPS, OPERATOR_NAMESPACES, PUBLIC)]


def split(objs, name=POLICY):
    vap = next((d for d in objs if d["kind"] == "ValidatingAdmissionPolicy" and d["metadata"]["name"] == name), None)
    binding = next((d for d in objs if d["kind"] == "ValidatingAdmissionPolicyBinding" and d["metadata"]["name"] == name), None)
    return vap, binding


def check_render(chart):
    for what, extra, rules in (("muster on, kagent off (the default)", (), [MUSTER_RULE]),
                               ("muster and kagent on", KAGENT, [MUSTER_RULE, EGRESS_RULE]),
                               ("muster off, kagent on", (*KAGENT, *NO_MUSTER), [EGRESS_RULE]),
                               ("muster, kagent and the organizations on", (*KAGENT, *ORGS), [MUSTER_RULE, KAGENT_RULE])):
        objs = render(chart, *extra)
        routing = split(objs, MODEL_ROUTING)[0] is not None
        if routing != (KAGENT_RULE in rules):
            fail(f"with {what}, {POLICY} holds ModelConfigs: {KAGENT_RULE in rules}, but {MODEL_ROUTING}, "
                 f"which pins their baseUrl to the llm listener, renders: {routing}")
        vap, binding = split(objs)
        writers, writers_binding = split(objs, WRITERS)
        if not vap or not binding or not writers or not writers_binding:
            fail(f"with {what}, {POLICY}, {WRITERS} and their bindings do not render")
        got = vap["spec"]["matchConstraints"]["resourceRules"]
        if got != rules:
            fail(f"with {what}, {POLICY} matches {got}, not {rules}")
        if vap["spec"].get("paramKind") != {"apiVersion": "v1", "kind": "ConfigMap"} or vap["spec"]["failurePolicy"] != "Fail":
            fail(f"{POLICY} does not take a ConfigMap as param with failurePolicy Fail: {vap['spec'].get('paramKind')}")
        for v in (vap, writers):
            if ORG_LABEL not in json.dumps(v["spec"]["matchConstraints"].get("namespaceSelector", {})):
                fail(f"{v['metadata']['name']} is not held to the organization namespaces")
        ref = binding["spec"]["paramRef"]
        if ref != {"name": LIST, "parameterNotFoundAction": "Allow"}:
            fail(f"{POLICY}'s binding paramRef is {ref}: it names {LIST}, Allow without one at [Warn, Audit]")
        for b in (binding, writers_binding):
            if b["spec"]["validationActions"] != ["Warn", "Audit"]:
                fail(f"{b['metadata']['name']} acts {b['spec']['validationActions']} by default, not [Warn, Audit]")
        print(f"ok:   with {what}, {POLICY} matches {[r['resources'] for r in rules]} in the organization namespaces, "
              f"{LIST} as param, both bindings [Warn, Audit]; ModelConfigs only beside {MODEL_ROUTING}")
    for what, extra in (("muster and kagent off", NO_MUSTER),
                        ("credentialDestinations.enabled off", ("--set", "credentialDestinations.enabled=false", *KAGENT))):
        if [d for d in render(chart, *extra) if d["metadata"]["name"] in (POLICY, WRITERS)]:
            fail(f"with {what}, {POLICY} or {WRITERS} renders")
        print(f"ok:   with {what}, {POLICY} and {WRITERS} do not render")
    objs = render(chart, *DENY)
    for name in (POLICY, WRITERS):
        _, binding = split(objs, name)
        if binding["spec"]["validationActions"] != ["Deny", "Audit"]:
            fail(f"credentialDestinations.validationActions [Deny, Audit] renders {binding['spec']['validationActions']} on {name}")
    if split(objs)[1]["spec"]["paramRef"]["parameterNotFoundAction"] != "Deny":
        fail(f"at [Deny, Audit], {POLICY} admits a namespace without {LIST}")
    print(f"ok:   [Deny, Audit] reaches both bindings, and {POLICY} refuses a namespace without {LIST}")
    for value, needle in (("{Deny,Warn}", "Deny and Warn"), ("{Block}", "validationActions"), ("null", "at least one")):
        r = helm(chart, "--set", f"credentialDestinations.validationActions={value}")
        if r.returncode == 0 or needle not in r.stderr:
            fail(f"credentialDestinations.validationActions={value} does not fail the render naming {needle!r}:\n{r.stderr}")
        print(f"ok:   credentialDestinations.validationActions={value} fails the render")
    writers, _ = split(render(chart), WRITERS)
    rule = writers["spec"]["validations"][0]["expression"]
    if CREDENTIAL_API not in rule or FLUX_NS in rule:
        fail(f"without fluxNamespace, {WRITERS} admits other than credential-api: {rule}")
    writers, _ = split(render(chart, *FLUX), WRITERS)
    if f"system:serviceaccount:{FLUX_NS}:" not in writers["spec"]["validations"][0]["expression"]:
        fail(f"with fluxNamespace, {WRITERS} does not admit the organization's Flux")
    if OPERATOR in rule or any(d["metadata"]["name"] == OPERATOR_CONFIGMAPS for d in render(chart)):
        fail(f"without the organizations, {WRITERS} admits agent-platform-operator or {OPERATOR_CONFIGMAPS} renders")
    print(f"ok:   {WRITERS} admits credential-api, and the organization's Flux with fluxNamespace")
    objs = render(chart, *KAGENT, *ORGS)
    public = next((d for d in objs if d["kind"] == "Namespace" and d["metadata"]["name"] == PUBLIC), None)
    if not public or public["metadata"]["labels"].get(AGENTS_LABEL) != "true":
        fail(f"with the organizations, the Namespace {PUBLIC} does not carry {AGENTS_LABEL}: \"true\"")
    print(f"ok:   with the organizations, {PUBLIC} carries {AGENTS_LABEL}: \"true\", so the operator's label patch is not sent")
    refs, _ = split(render(chart, *KAGENT), REFS)
    if not refs or MUSTER_RULE not in refs["spec"]["matchConstraints"]["resourceRules"]:
        fail(f"with muster and kagent on, {REFS} does not hold muster's MCPServers")
    refs, _ = split(render(chart, *KAGENT, *NO_MUSTER), REFS)
    if any("muster.giantswarm.io" in r["apiGroups"] for r in refs["spec"]["matchConstraints"]["resourceRules"]):
        fail(f"with muster off, {REFS} still names MCPServers")
    print(f"ok:   {REFS} holds muster's MCPServers with muster on, and not with it off")
    return [d for d in render(chart, *KAGENT, *ORGS, *FLUX, *DENY) if d["metadata"]["name"] != MODEL_ROUTING and d["kind"] != "Namespace"]


def floor(meta, name):
    component = yaml.safe_load(open(os.path.join(meta, "values.yaml")))["components"][name]
    return component, re.match(r"^>=\s*(\S+)", component["versionRange"]).group(1)


def crds(meta):
    component, version = floor(meta, "kagent-crds")
    r = subprocess.run([HELM, "template", "t", f"{component['repository']}/kagent-crds", "--version", version],
                       capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"helm template kagent-crds {version}:\n{r.stderr}")
    out = [d for d in yaml.safe_load_all(r.stdout) if d and d.get("metadata", {}).get("name") in KAGENT_CRDS]
    component, version = floor(meta, "muster")
    r = subprocess.run([HELM, "show", "crds", f"{component['repository']}/{component['chart']}", "--version", version],
                       capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"helm show crds muster {version}:\n{r.stderr}")
    out += [d for d in yaml.safe_load_all(r.stdout) if d and d.get("metadata", {}).get("name") == MUSTER_CRD]
    if len(out) != 3:
        fail(f"the floors carry {[d['metadata']['name'] for d in out]}, not {MUSTER_CRD} and {', '.join(KAGENT_CRDS)}")
    return out


# ---- writes ------------------------------------------------------------------

def kubectl(args, stdin=None, as_="alice"):
    return API.kubectl(args, stdin=stdin, as_=as_)


def must(rc_out, what):
    rc, out = rc_out
    if rc != 0:
        fail(f"{what}:\n{out}")
    return out


def apply(obj):
    must(API.kubectl(["apply", "--server-side", "-f", "-"], yaml.safe_dump(obj)), f"apply {obj['kind']} {obj['metadata']['name']}")


def destinations(ns, entries):
    return {"apiVersion": "v1", "kind": "ConfigMap", "metadata": {"name": LIST, "namespace": ns}, "data": entries}


def mcpserver(name, url, headers=(), auth=None, ns=ORG, finalizers=None):
    meta = {"name": name, "namespace": ns}
    if finalizers:
        meta["finalizers"] = finalizers
    spec = {"type": "streamable-http", "url": url}
    if headers:
        spec["headersFrom"] = [{"name": f"X-H{n}", "valueFrom": {"type": "Secret", "name": s, "key": "value"}} for n, s in enumerate(headers)]
    if auth:
        spec["auth"] = auth
    return {"apiVersion": "muster.giantswarm.io/v1alpha1", "kind": "MCPServer", "metadata": meta, "spec": spec}


def oauth(ref, issuer, **endpoints):
    block = {"issuer": issuer, "clientCredentialsSecretRef": ref, **endpoints}
    return {"type": "oauth", "authorizationServer": block}


def exchange(endpoint, ref, enabled=True):
    return {"type": "none", "tokenExchange": {"enabled": enabled, "dexTokenEndpoint": endpoint, "connectorId": "c", "clientCredentialsSecretRef": ref}}


def egress(name, origin, ref, ns=ORG):
    dest = {"origin": origin}
    if ref:
        dest["authentication"] = {"header": "Authorization", "secretKeyRef": {"name": ref, "key": "value"}}
    return {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "EgressPolicy", "metadata": {"name": name, "namespace": ns},
            "spec": {"destinations": [{"origin": "https://docs.example.com"}, dest]}}


def model(name, provider, model_name, key, ns=ORG):
    spec = {"provider": provider, "model": model_name}
    if key:
        spec.update({"apiKeySecret": key, "apiKeySecretKey": "value"})
    return {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "ModelConfig", "metadata": {"name": name, "namespace": ns}, "spec": spec}


def case(name, rc_out, admitted, warned=False, policy=POLICY, message=MESSAGE):
    rc, out = rc_out
    own = message in out and "failed expression" not in out and "resulted in error" not in out
    if admitted:
        ok = rc == 0 and (own if warned else "ValidatingAdmissionPolicy" not in out)
    else:
        ok = rc != 0 and own and f"ValidatingAdmissionPolicy '{policy}'" in out
    results.append((ok, name))
    last = out.strip().splitlines()[-1] if out.strip() else ""
    print(("ok:  " if ok else "FAIL:"), name, f"| rc={rc} |", last[:300])


def create(name, obj, admitted, warned=False, policy=POLICY, message=MESSAGE, as_="alice"):
    case(name, kubectl(["create", "--dry-run=server", "-f", "-"], yaml.safe_dump(obj), as_), admitted, warned, policy, message)


def refused_ref(name, obj):
    create(name, obj, False, policy=REFS, message=REFS_MESSAGE)


def fixtures():
    for ns in (ORG, OTHER, EMPTY):
        apply({"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": ns, "labels": {ORG_LABEL: ns.removeprefix("agents-")}}})
    apply({"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": PLAIN}})
    apply({"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": PUBLIC, "labels": {AGENTS_LABEL: "true"}}})
    # The kagent namespace carries the organization label too: no list is created there.
    apply({"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": KAGENT_NS, "labels": {ORG_LABEL: "platform"}}})
    apply(destinations(ORG, {
        "tenant-credential-gh": "https://api.github.com,https://github.com",
        "tenant-credential-anthropic": "provider:Anthropic",
        "tenant-credential-endpoint": " endpoint:acme , provider:OpenAI",
        "tenant-credential-port": "https://mcp.example.com:8443",
        "tenant-credential-shared": "https://mcp.example.com",
        "tenant-credential-empty": "",
        # Listed, so only the reference rule refuses them.
        "platform-token": "https://api.github.com",
        "github-oauth-client": "https://github.com",
        "exchange-client": "https://github.com",
    }))
    apply(destinations(OTHER, {"tenant-credential-shared": "https://evil.example.com"}))


def install(objs):
    for d in objs:
        apply(d)
    API.settle(objs)


def update(kind, name, patch, as_="alice"):
    return kubectl(["patch", kind, name, "-n", ORG, "--type=merge", "-p", json.dumps(patch)], as_=as_)


def until(probe, done, timeout=30):
    deadline = time.time() + timeout
    while True:
        rc_out = probe()
        if done(rc_out) or time.time() > deadline:
            return rc_out
        time.sleep(0.5)


def prove():
    gh, ref = "tenant-credential-gh", {"name": "tenant-credential-gh"}
    # MCPServer headersFrom: spec.url's origin.
    create("an MCPServer header from a credential to an allowed origin is admitted",
           mcpserver("h-allowed", "https://api.github.com/mcp", [gh]), True)
    create("the origin is compared after normalization (case, :443)",
           mcpserver("h-normalized", "https://API.GitHub.com:443/mcp", [gh]), True)
    create("an origin with its port on the list is admitted",
           mcpserver("h-port", "https://mcp.example.com:8443/mcp", ["tenant-credential-port"]), True)
    create("the same host without that port is refused",
           mcpserver("h-port-missing", "https://mcp.example.com/mcp", ["tenant-credential-port"]), False)
    create("an MCPServer header from a credential to another host is refused",
           mcpserver("h-other", "https://evil.example.com/mcp", [gh]), False)
    create("an MCPServer header from a credential over http is refused",
           mcpserver("h-http", "http://api.github.com/mcp", [gh]), False)
    create("a credential with an empty entry is refused for every destination",
           mcpserver("h-empty-entry", "https://api.github.com/mcp", ["tenant-credential-empty"]), False)
    create("a credential missing from the list is refused",
           mcpserver("h-unlisted", "https://api.github.com/mcp", ["tenant-credential-unlisted"]), False)
    create("a second header from a credential missing from the list is refused",
           mcpserver("h-mixed", "https://api.github.com/mcp", [gh, "tenant-credential-unlisted"]), False)
    create("in a namespace without the list, a credential is refused",
           mcpserver("h-no-list", "https://api.github.com/mcp", [gh], ns=EMPTY), False, message=NOT_FOUND)
    create("in a namespace without the list, even an MCPServer naming no Secret is refused",
           mcpserver("h-no-secret", "https://api.github.com/mcp", ns=EMPTY), False, message=NOT_FOUND)
    create("with the list, an MCPServer naming no Secret is admitted",
           mcpserver("h-no-secret", "https://evil.example.com/mcp"), True)
    create("with the list, a ModelConfig without a key is admitted",
           model("m-no-key", "Ollama", "llama3", None), True)
    create("another namespace's list, which allows the host, does not count",
           mcpserver("h-shared", "https://evil.example.com/mcp", ["tenant-credential-shared"]), False)
    create("in that other namespace, its own list decides",
           mcpserver("h-shared-other", "https://evil.example.com/mcp", ["tenant-credential-shared"], ns=OTHER), True)
    create("a namespace without the organization label is not held",
           mcpserver("h-plain", "https://evil.example.com/mcp", [gh], ns=PLAIN), True)

    # The OAuth client of an authorization server: every endpoint it authenticates at.
    gh_endpoints = {"authorizationEndpoint": "https://github.com/login/oauth/authorize",
                    "tokenEndpoint": "https://github.com/login/oauth/access_token"}
    create("an OAuth client Secret at an allowed issuer and token endpoint is admitted",
           mcpserver("as-allowed", "https://api.githubcopilot.com/mcp", auth=oauth(ref, "https://github.com", **gh_endpoints)), True)
    create("an OAuth client Secret with its token endpoint on another host is refused",
           mcpserver("as-token", "https://api.githubcopilot.com/mcp",
                     auth=oauth(ref, "https://github.com", authorizationEndpoint="https://github.com/a", tokenEndpoint="https://evil.example.com/token")), False)
    create("an OAuth client Secret with its revocation endpoint on another host is refused",
           mcpserver("as-revoke", "https://api.githubcopilot.com/mcp",
                     auth=oauth(ref, "https://github.com", revocationEndpoint="https://evil.example.com/revoke")), False)
    create("an OAuth client Secret at another issuer is refused",
           mcpserver("as-issuer", "https://api.github.com/mcp", auth=oauth(ref, "https://evil.example.com")), False)
    refused_ref("an OAuth client Secret of another namespace is refused by the reference rule",
                mcpserver("as-foreign", "https://api.github.com/mcp", auth=oauth({**ref, "namespace": OTHER}, "https://github.com")))
    create("an OAuth client Secret naming its own namespace is checked",
           mcpserver("as-own", "https://api.github.com/mcp", auth=oauth({**ref, "namespace": ORG}, "https://evil.example.com")), False)

    # Token exchange: dexTokenEndpoint, while enabled.
    create("a token exchange client Secret to an allowed token endpoint is admitted",
           mcpserver("te-allowed", "https://mcp.example.com/mcp", auth=exchange("https://github.com/token", ref)), True)
    create("a token exchange client Secret to another token endpoint is refused",
           mcpserver("te-other", "https://api.github.com/mcp", auth=exchange("https://evil.example.com/token", ref)), False)
    create("a disabled token exchange sends nothing and is admitted",
           mcpserver("te-disabled", "https://api.github.com/mcp", auth=exchange("https://evil.example.com/token", ref, enabled=False)), True)

    # The reference rule: tenant-credential-* Secrets of the MCPServer's own namespace.
    refused_ref("an MCPServer header from a Secret outside the prefix is refused",
                mcpserver("r-header", "https://api.github.com/mcp", ["platform-token"]))
    refused_ref("an OAuth client Secret outside the prefix is refused",
                mcpserver("r-oauth", "https://api.github.com/mcp", auth=oauth({"name": "github-oauth-client"}, "https://github.com")))
    refused_ref("a token exchange client Secret outside the prefix is refused",
                mcpserver("r-exchange", "https://mcp.example.com/mcp", auth=exchange("https://github.com/token", {"name": "exchange-client"})))

    # EgressPolicy: the destination's origin.
    create("an EgressPolicy credential to an allowed origin is admitted", egress("e-allowed", "https://api.github.com", gh), True)
    create("an EgressPolicy credential to another origin is refused", egress("e-other", "https://evil.example.com", gh), False)

    # ModelConfig: provider:<provider> or endpoint:<org>.
    create("a ModelConfig key allowed for its provider is admitted",
           model("m-allowed", "Anthropic", "claude-sonnet-4", "tenant-credential-anthropic"), True)
    create("a ModelConfig key for another provider is refused",
           model("m-provider", "OpenAI", "gpt-5", "tenant-credential-anthropic"), False)
    create("an organization endpoint model on a key allowed for that endpoint is admitted",
           model("m-endpoint", "OpenAI", "acme/llama", "tenant-credential-endpoint"), True)
    create("an organization endpoint model on a provider's key is refused",
           model("m-endpoint-other", "Anthropic", "acme/llama", "tenant-credential-anthropic"), False)
    create("another organization's endpoint is refused",
           model("m-endpoint-foreign", "OpenAI", "other/llama", "tenant-credential-endpoint"), False)

    # Remove the reference, change the destination, add it back: refused at the last step.
    flux = f"system:serviceaccount:{FLUX_NS}:{ORG}"
    steps = (
        ("mcpservers.muster.giantswarm.io", mcpserver("t-mcp", "https://api.github.com/mcp", [gh]),
         {"spec": {"headersFrom": None}}, {"spec": {"url": "https://evil.example.com/mcp"}},
         {"spec": {"headersFrom": [{"name": "X-H", "valueFrom": {"type": "Secret", "name": gh, "key": "value"}}]}}),
        ("egresspolicies.api.kagent.dev", egress("t-egress", "https://api.github.com", gh),
         {"spec": {"destinations": [{"origin": "https://api.github.com"}]}}, {"spec": {"destinations": [{"origin": "https://evil.example.com"}]}},
         {"spec": {"destinations": [{"origin": "https://evil.example.com", "authentication": {"header": "Authorization",
                                                                                            "secretKeyRef": {"name": gh, "key": "value"}}}]}}),
        ("modelconfigs.api.kagent.dev", model("t-model", "Anthropic", "claude-sonnet-4", "tenant-credential-anthropic"),
         {"spec": {"apiKeySecret": None, "apiKeySecretKey": None}}, {"spec": {"provider": "OpenAI", "model": "gpt-5"}},
         {"spec": {"apiKeySecret": "tenant-credential-anthropic", "apiKeySecretKey": "value"}}),
    )
    for kind, obj, remove, change, back in steps:
        name = obj["metadata"]["name"]
        must(kubectl(["create", "-f", "-"], yaml.safe_dump(obj)), f"create {name}")
        must(update(kind, name, remove), f"{name}: remove the reference")
        must(update(kind, name, change), f"{name}: change the destination")
        for who, as_ in (("kubectl", "alice"), ("the organization's Flux", flux)):
            case(f"{obj['kind']}: adding the reference back after the destination changed is refused for {who}",
                 kubectl(["patch", kind, name, "-n", ORG, "--type=merge", "--dry-run=server", "-p", json.dumps(back)], as_=as_), False)

    # An object being deleted keeps its finalizers releasable.
    for name in ("leaving", "leaving-changed"):
        must(kubectl(["create", "-f", "-"], yaml.safe_dump(mcpserver(name, "https://api.github.com/mcp", [gh],
                                                                     finalizers=["example.com/hold"]))), f"create {name}")
        must(kubectl(["delete", "mcpservers.muster.giantswarm.io", name, "-n", ORG, "--wait=false"]), f"delete {name}")
    case("a spec change of an object being deleted is refused",
         kubectl(["patch", "mcpservers.muster.giantswarm.io", "leaving-changed", "-n", ORG, "--type=merge", "--dry-run=server",
                  "-p", json.dumps({"spec": {"url": "https://evil.example.com/mcp"}})]), False)
    case("an object being deleted has its finalizer removed",
         kubectl(["patch", "mcpservers.muster.giantswarm.io", "leaving", "-n", ORG, "--type=json",
                  "-p", json.dumps([{"op": "remove", "path": "/metadata/finalizers"}])]), True)

    # Who writes the list.
    cm = ["configmap", LIST, "-n", ORG, "--type=merge", "--dry-run=server"]
    add = json.dumps({"data": {"tenant-credential-gh": "https://api.github.com,https://evil.example.com"}})
    case("an admin's kubectl may not add a destination to the list",
         kubectl(["patch", *cm, "-p", add]), False, policy=WRITERS, message=WRITERS_MESSAGE)
    case("an admin's kubectl may not delete the list",
         kubectl(["delete", "configmap", LIST, "-n", ORG, "--dry-run=server"]), False, policy=WRITERS, message=WRITERS_MESSAGE)
    case("another organization's Flux may not write the list",
         kubectl(["patch", *cm, "-p", add], as_=f"system:serviceaccount:{FLUX_NS}:{OTHER}"), False, policy=WRITERS, message=WRITERS_MESSAGE)
    case("credential-api writes the list", kubectl(["patch", *cm, "-p", add], as_=CREDENTIAL_API), True)
    case("the organization's Flux writes the list", kubectl(["patch", *cm, "-p", add], as_=flux), True)
    case("another ConfigMap of the namespace is not held",
         kubectl(["create", "configmap", "other", "-n", ORG, "--dry-run=server"]), True)
    case("a list in a namespace without the organization label is not held",
         kubectl(["create", "configmap", LIST, "-n", PLAIN, "--dry-run=server"]), True)

    # agent-platform-operator creates a missing list, and nothing else.
    case("agent-platform-operator creates the list of an organization namespace",
         kubectl(["create", "configmap", LIST, "-n", EMPTY, "--dry-run=server"], as_=OPERATOR), True)
    case("agent-platform-operator creates the list of the platform public namespace",
         kubectl(["create", "configmap", LIST, "-n", PUBLIC, "--dry-run=server"], as_=OPERATOR), True)
    case("agent-platform-operator may not change the list",
         kubectl(["patch", *cm, "-p", add], as_=OPERATOR), False, policy=WRITERS, message=WRITERS_MESSAGE)
    case("agent-platform-operator may not delete the list",
         kubectl(["delete", "configmap", LIST, "-n", ORG, "--dry-run=server"], as_=OPERATOR), False, policy=WRITERS, message=WRITERS_MESSAGE)
    for what, args in (("another ConfigMap in an organization namespace", ["other", "-n", EMPTY]),
                       ("another ConfigMap in the platform public namespace", ["other", "-n", PUBLIC]),
                       ("the list in a namespace that is no organization's", [LIST, "-n", PLAIN]),
                       ("the list in the kagent namespace", [LIST, "-n", KAGENT_NS])):
        case(f"agent-platform-operator may not create {what}",
             kubectl(["create", "configmap", *args, "--dry-run=server"], as_=OPERATOR), False,
             policy=OPERATOR_CONFIGMAPS, message=OPERATOR_CONFIGMAPS_MESSAGE)
    # A label write on public-agents reaches admission even when it changes nothing and is refused there:
    # the chart sets the label, so the operator, which writes it only when missing, sends none.
    case(f"agent-platform-operator's label write on {PUBLIC} is refused, even when it changes nothing",
         kubectl(["patch", "namespace", PUBLIC, "--type=merge", "--dry-run=server", "-p",
                  json.dumps({"metadata": {"labels": {AGENTS_LABEL: "true"}}})], as_=OPERATOR), False,
         policy=OPERATOR_NAMESPACES, message="writes only organization namespaces")
    case("another requester's ConfigMap is not held by the operator's rule",
         kubectl(["create", "configmap", "other", "-n", PLAIN, "--dry-run=server"]), True)

    # A destination removed from the list is refused at once.
    must(kubectl(["patch", "configmap", LIST, "-n", ORG, "--type=merge", "-p",
                  json.dumps({"data": {"tenant-credential-gh": "https://github.com"}})], as_=CREDENTIAL_API), "credential-api narrows the list")
    probe = lambda: kubectl(["create", "--dry-run=server", "-f", "-"],  # noqa: E731
                            yaml.safe_dump(mcpserver("h-narrowed", "https://api.github.com/mcp", [gh])))
    case("a destination removed from the list is refused", until(probe, lambda r: r[0] != 0), False)


def prove_warn(chart):
    for d in render(chart, *KAGENT, *FLUX):
        if d["kind"] == "ValidatingAdmissionPolicyBinding":
            apply(d)
    probe = lambda: kubectl(["create", "--dry-run=server", "-f", "-"],  # noqa: E731
                            yaml.safe_dump(mcpserver("w-other", "https://evil.example.com/mcp", ["tenant-credential-gh"])))
    case("at the default [Warn, Audit] an off-list credential is admitted with the policy's warning",
         until(probe, lambda r: r[0] == 0), True, warned=True)
    case("at the default [Warn, Audit] a namespace without the list is admitted",
         kubectl(["create", "--dry-run=server", "-f", "-"],
                 yaml.safe_dump(mcpserver("w-no-list", "https://api.github.com/mcp", ["tenant-credential-gh"], ns=EMPTY))), True)


def prove_model_routes(chart):
    routes = ["--set", "llmRouting.models[0].name=anthropic", "--set", "llmRouting.models[0].provider=Anthropic",
              "--set", "llmRouting.models[0].baseURL=https://api.anthropic.com/v1", "--set", "llmRouting.models[0].match=claude-*",
              "--set", "llmRouting.models[1].name=openai", "--set", "llmRouting.models[1].provider=OpenAI",
              "--set", "llmRouting.models[1].baseURL=https://api.openai.com/v1", "--set", "llmRouting.models[1].match=gpt-*"]
    for d in render(chart, *KAGENT, *ORGS, *FLUX, *DENY, *routes):
        if d["metadata"]["name"] == POLICY:
            apply(d)
    mismatch = model("m-route-mismatch", "Anthropic", "gpt-5", "tenant-credential-anthropic")
    probe = lambda: kubectl(["create", "--dry-run=server", "-f", "-"], yaml.safe_dump(mismatch))  # noqa: E731
    case("pinning the listener does not authorize another model provider",
         until(probe, lambda r: MODEL_DESTINATION_MESSAGE in r[1]), False, message=MODEL_DESTINATION_MESSAGE)
    recorded = until(lambda: any(
        event.get("objectRef", {}).get("name") == "m-route-mismatch" and
        event.get("responseStatus", {}).get("code") == 403 and
        POLICY in event.get("annotations", {}).get("validation.policy.admission.k8s.io/validation_failure", "")
        for event in API.audit_events()), bool)
    if not recorded:
        fail("the model destination refusal has no validation failure audit annotation")
    results.append((True, "the model destination refusal is audited"))
    print("ok:   the model destination refusal is audited")
    create("a matching provider and model name are admitted",
           model("m-route-agrees", "OpenAI", "gpt-5", "tenant-credential-endpoint"), True)
    create("changing only the model name cannot send an OpenAI key to Anthropic",
           model("m-route-anthropic", "OpenAI", "claude-sonnet-4", "tenant-credential-endpoint"), False,
           message=MODEL_DESTINATION_MESSAGE)
    create("a slash in a provider route's match does not turn it into an organization endpoint",
           model("m-route-slash", "OpenAI", "gpt-team/model", "tenant-credential-endpoint"), False,
           message=MODEL_DESTINATION_MESSAGE)
    for d in render(chart, *KAGENT, *ORGS, *FLUX, *DENY, *routes, "--set", "llmRouting.models[1].match=*-latest"):
        if d["metadata"]["name"] == POLICY:
            apply(d)
    ambiguous = model("m-route-overlap", "Anthropic", "claude-latest", "tenant-credential-anthropic")
    probe = lambda: kubectl(["create", "--dry-run=server", "-f", "-"], yaml.safe_dump(ambiguous))  # noqa: E731
    case("overlapping provider matches are refused independently of route precedence",
         until(probe, lambda r: MODEL_DESTINATION_MESSAGE in r[1]), False, message=MODEL_DESTINATION_MESSAGE)


def main():
    global API
    meta, chart = sys.argv[1:3]
    objs = check_render(chart)
    definitions = crds(meta)
    API = APIServer(audit_policy={"apiVersion": "audit.k8s.io/v1", "kind": "Policy", "rules": [
        {"level": "Metadata", "resources": [{"group": "api.kagent.dev", "resources": ["modelconfigs"]}]},
    ]})
    try:
        for crd in definitions:
            apply(crd)
            must(API.kubectl(["wait", "--for=condition=Established", f"crd/{crd['metadata']['name']}", "--timeout=60s"]), "wait for the CRD")
        fixtures()
        install(objs)
        prove()
        prove_warn(chart)
        prove_model_routes(chart)
    finally:
        API.stop()
    failed = [n for ok, n in results if not ok]
    print(f"{len(results) - len(failed)}/{len(results)} cases as expected")
    if failed:
        fail("; ".join(failed))


if __name__ == "__main__":
    main()
