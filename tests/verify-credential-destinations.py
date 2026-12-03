#!/usr/bin/env python3
"""Assert agent-platform-credential-destinations (giantswarm/giantswarm#39475)
on a local API server.

The connectivity chart renders the policy and its binding with
credentialDestinations.enabled and muster or kagent: muster's MCPServers with
muster on, kagent's EgressPolicies and ModelConfigs with kagent on, none with
both off or the switch off. The binding takes the labelled Secrets of the
admitted object's namespace as params (no namespace,
parameterNotFoundAction Allow) and carries credentialDestinations.validationActions,
[Warn, Audit] by default; Deny together with Warn, an empty list or another
action fails the render.

On a local API server (tests/apiserver.py, muster's MCPServer CRD at the floor
of components.muster.versionRange, kagent's EgressPolicy and ModelConfig CRDs
at the floor of components.kagent-crds.versionRange), with the binding at
[Deny, Audit]:

- a reference to a labelled Secret is admitted when its destination is on the
  Secret's credential.giantswarm.io/allowed-destinations list, after the
  origin is normalized (case, :443), and refused with the policy's own message
  when it is not (another host, http, another provider or endpoint);
- an MCPServer's headersFrom goes to spec.url; an authorization server's
  client Secret to its issuer, tokenEndpoint and revocationEndpoint; a token
  exchange's client Secret to dexTokenEndpoint;
- an EgressPolicy's secretKeyRef goes to its destination's origin; a
  ModelConfig's apiKeySecret to provider:<provider>, or endpoint:<org> for an
  <org>/ model;
- an unlabelled Secret, a namespace without labelled Secrets and a
  clientCredentialsSecretRef of another namespace pass;
- a same-named Secret of another namespace that allows the destination is not
  a param: the consumer's own namespace decides;
- an object being deleted has its finalizer removed, a spec change of it is
  refused.

Then, at the default [Warn, Audit], an off-list reference is admitted with the
policy's warning.

Needs helm (gsoci.azurecr.io), openssl, PyYAML and github.com on the first
run (the envtest binaries). HELM selects the binary.

Usage: verify-credential-destinations.py META_CHART CONNECTIVITY_CHART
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
LABEL = "credential.giantswarm.io/credential"
ANNOTATION = "credential.giantswarm.io/allowed-destinations"
ORG = "agents-acme"
OTHER = "agents-other"
EMPTY = "agents-empty"
MESSAGE = "sends the credential"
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
MUSTER_RULE = {"apiGroups": ["muster.giantswarm.io"], "apiVersions": ["*"], "operations": ["CREATE", "UPDATE"], "resources": ["mcpservers"]}
KAGENT_RULE = {"apiGroups": ["api.kagent.dev"], "apiVersions": ["*"], "operations": ["CREATE", "UPDATE"],
               "resources": ["egresspolicies", "modelconfigs"]}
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
    return [d for d in yaml.safe_load_all(r.stdout) if d and d["metadata"]["name"] == POLICY]


def split(objs):
    vap = next((d for d in objs if d["kind"] == "ValidatingAdmissionPolicy"), None)
    binding = next((d for d in objs if d["kind"] == "ValidatingAdmissionPolicyBinding"), None)
    return vap, binding


def check_render(chart):
    for what, extra, rules in (("muster on, kagent off (the default)", (), [MUSTER_RULE]),
                               ("muster and kagent on", KAGENT, [MUSTER_RULE, KAGENT_RULE]),
                               ("muster off, kagent on", (*KAGENT, *NO_MUSTER), [KAGENT_RULE])):
        vap, binding = split(render(chart, *extra))
        if not vap or not binding:
            fail(f"with {what}, {POLICY} and its binding do not render")
        got = vap["spec"]["matchConstraints"]["resourceRules"]
        if got != rules:
            fail(f"with {what}, {POLICY} matches {got}, not {rules}")
        if vap["spec"].get("paramKind") != {"apiVersion": "v1", "kind": "Secret"} or vap["spec"]["failurePolicy"] != "Fail":
            fail(f"{POLICY} does not take Secrets as params with failurePolicy Fail: {vap['spec'].get('paramKind')}")
        if "namespaceSelector" in vap["spec"]["matchConstraints"]:
            fail(f"{POLICY} selects namespaces: the contract is on the Secret, in every namespace")
        ref = binding["spec"]["paramRef"]
        if ref != {"selector": {"matchLabels": {LABEL: "true"}}, "parameterNotFoundAction": "Allow"}:
            fail(f"{POLICY}'s binding paramRef is {ref}: it selects the labelled Secrets of the object's namespace, Allow without one")
        if binding["spec"]["validationActions"] != ["Warn", "Audit"]:
            fail(f"{POLICY}'s binding acts {binding['spec']['validationActions']} by default, not [Warn, Audit]")
        print(f"ok:   with {what}, {POLICY} matches {[r['apiGroups'][0] for r in rules]}, Secrets of the object's namespace as params, [Warn, Audit]")
    for what, extra in (("muster and kagent off", NO_MUSTER),
                        ("credentialDestinations.enabled off", ("--set", "credentialDestinations.enabled=false", *KAGENT))):
        if render(chart, *extra):
            fail(f"with {what}, {POLICY} renders")
        print(f"ok:   with {what}, {POLICY} does not render")
    _, binding = split(render(chart, "--set", "credentialDestinations.validationActions={Deny,Audit}"))
    if binding["spec"]["validationActions"] != ["Deny", "Audit"]:
        fail(f"credentialDestinations.validationActions [Deny, Audit] renders {binding['spec']['validationActions']}")
    print("ok:   credentialDestinations.validationActions [Deny, Audit] reaches the binding")
    for value, needle in (("{Deny,Warn}", "Deny and Warn"), ("{Block}", "validationActions"), ("null", "at least one")):
        r = helm(chart, "--set", f"credentialDestinations.validationActions={value}")
        if r.returncode == 0 or needle not in r.stderr:
            fail(f"credentialDestinations.validationActions={value} does not fail the render naming {needle!r}:\n{r.stderr}")
        print(f"ok:   credentialDestinations.validationActions={value} fails the render")
    return render(chart, *KAGENT, "--set", "credentialDestinations.validationActions={Deny,Audit}")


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

def kubectl(args, stdin=None):
    return API.kubectl(args, stdin=stdin, as_="alice")


def must(rc_out, what):
    rc, out = rc_out
    if rc != 0:
        fail(f"{what}:\n{out}")
    return out


def apply(obj):
    must(API.kubectl(["apply", "--server-side", "-f", "-"], yaml.safe_dump(obj)), f"apply {obj['kind']} {obj['metadata']['name']}")


def secret(name, ns, allowed=None, labelled=True):
    meta = {"name": name, "namespace": ns}
    if labelled:
        meta["labels"] = {LABEL: "true"}
    if allowed is not None:
        meta["annotations"] = {ANNOTATION: allowed}
    return {"apiVersion": "v1", "kind": "Secret", "metadata": meta, "type": "Opaque", "stringData": {"value": "x"}}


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


def egress(name, origin, ref):
    return {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "EgressPolicy", "metadata": {"name": name, "namespace": ORG},
            "spec": {"destinations": [{"origin": "https://docs.example.com"},
                                      {"origin": origin, "authentication": {"header": "Authorization", "secretKeyRef": {"name": ref, "key": "value"}}}]}}


def model(name, provider, model_name, key):
    return {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "ModelConfig", "metadata": {"name": name, "namespace": ORG},
            "spec": {"provider": provider, "model": model_name, "apiKeySecret": key, "apiKeySecretKey": "value"}}


def case(name, rc_out, admitted, warned=False):
    rc, out = rc_out
    own = MESSAGE in out and "failed expression" not in out and "resulted in error" not in out
    if admitted:
        ok = rc == 0 and (own if warned else MESSAGE not in out)
    else:
        ok = rc != 0 and own and f"ValidatingAdmissionPolicy '{POLICY}'" in out
    results.append((ok, name))
    last = out.strip().splitlines()[-1] if out.strip() else ""
    print(("ok:  " if ok else "FAIL:"), name, f"| rc={rc} |", last[:300])


def create(name, obj, admitted, warned=False):
    case(name, kubectl(["create", "--dry-run=server", "-f", "-"], yaml.safe_dump(obj)), admitted, warned)


def fixtures():
    for ns in (ORG, OTHER, EMPTY):
        apply({"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": ns}})
    for s in (secret("tenant-credential-gh", ORG, "https://api.github.com,https://github.com"),
              secret("tenant-credential-anthropic", ORG, "provider:Anthropic"),
              secret("tenant-credential-endpoint", ORG, " endpoint:acme , provider:OpenAI"),
              secret("tenant-credential-port", ORG, "https://mcp.example.com:8443"),
              secret("tenant-credential-unlisted", ORG),
              secret("tenant-credential-plain", ORG, "https://nowhere.example.com", labelled=False),
              secret("tenant-credential-shared", ORG, "https://mcp.example.com"),
              secret("tenant-credential-shared", OTHER, "https://evil.example.com")):
        apply(s)


def install(objs):
    for d in objs:
        apply(d)
    API.settle(objs)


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
    create("a credential without the annotation is refused for every destination",
           mcpserver("h-unlisted", "https://api.github.com/mcp", ["tenant-credential-unlisted"]), False)
    create("an unlabelled Secret passes",
           mcpserver("h-plain", "https://evil.example.com/mcp", ["tenant-credential-plain"]), True)
    create("a second, unlabelled header next to an allowed credential passes",
           mcpserver("h-mixed", "https://api.github.com/mcp", [gh, "tenant-credential-plain"]), True)
    create("in a namespace without labelled Secrets, every header passes",
           mcpserver("h-empty", "https://evil.example.com/mcp", [gh], ns=EMPTY), True)
    create("another namespace's Secret of the same name, which allows the host, is not a param",
           mcpserver("h-shared", "https://evil.example.com/mcp", ["tenant-credential-shared"]), False)
    create("in that other namespace, its own Secret decides",
           mcpserver("h-shared-other", "https://evil.example.com/mcp", ["tenant-credential-shared"], ns=OTHER), True)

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
    create("an OAuth client Secret of another namespace is not checked here",
           mcpserver("as-foreign", "https://api.github.com/mcp", auth=oauth({**ref, "namespace": OTHER}, "https://evil.example.com")), True)
    create("an OAuth client Secret naming its own namespace is checked",
           mcpserver("as-own", "https://api.github.com/mcp", auth=oauth({**ref, "namespace": ORG}, "https://evil.example.com")), False)

    # Token exchange: dexTokenEndpoint.
    def exchange(endpoint):
        return {"type": "none", "tokenExchange": {"enabled": True, "dexTokenEndpoint": endpoint, "connectorId": "c", "clientCredentialsSecretRef": ref}}
    create("a token exchange client Secret to an allowed token endpoint is admitted",
           mcpserver("te-allowed", "https://mcp.example.com/mcp", auth=exchange("https://github.com/token")), True)
    create("a token exchange client Secret to another token endpoint is refused",
           mcpserver("te-other", "https://api.github.com/mcp", auth=exchange("https://evil.example.com/token")), False)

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

    # An object being deleted keeps its finalizers releasable.
    for name in ("leaving", "leaving-changed"):
        must(kubectl(["create", "-f", "-"], yaml.safe_dump(mcpserver(name, "https://evil.example.com/mcp", ["tenant-credential-late"],
                                                                     finalizers=["example.com/hold"]))), f"create {name}")
        must(kubectl(["delete", "mcpservers.muster.giantswarm.io", name, "-n", ORG, "--wait=false"]), f"delete {name}")
    apply(secret("tenant-credential-late", ORG, "https://api.github.com"))
    # The params informer sees the new Secret on its own time.
    deadline = time.time() + 30
    while True:
        rc_out = kubectl(["patch", "mcpservers.muster.giantswarm.io", "leaving-changed", "-n", ORG, "--type=merge", "--dry-run=server",
                          "-p", json.dumps({"spec": {"url": "https://evil2.example.com/mcp"}})])
        if rc_out[0] != 0 or time.time() > deadline:
            break
        time.sleep(0.5)
    case("a spec change of an object being deleted is refused", rc_out, False)
    case("an object being deleted has its finalizer removed",
         kubectl(["patch", "mcpservers.muster.giantswarm.io", "leaving", "-n", ORG, "--type=json",
                  "-p", json.dumps([{"op": "remove", "path": "/metadata/finalizers"}])]), True)


def prove_warn(chart):
    _, binding = split(render(chart, *KAGENT))
    apply(binding)
    deadline = time.time() + 30
    while True:
        rc_out = kubectl(["create", "--dry-run=server", "-f", "-"],
                         yaml.safe_dump(mcpserver("w-other", "https://evil.example.com/mcp", ["tenant-credential-gh"])))
        if rc_out[0] == 0 or time.time() > deadline:
            break
        time.sleep(0.5)
    case("at the default [Warn, Audit] an off-list credential is admitted with the policy's warning", rc_out, True, warned=True)


def main():
    global API
    meta, chart = sys.argv[1:3]
    objs = check_render(chart)
    definitions = crds(meta)
    API = APIServer()
    try:
        for crd in definitions:
            apply(crd)
            must(API.kubectl(["wait", "--for=condition=Established", f"crd/{crd['metadata']['name']}", "--timeout=60s"]), "wait for the CRD")
        fixtures()
        install(objs)
        prove()
        prove_warn(chart)
    finally:
        API.stop()
    failed = [n for ok, n in results if not ok]
    print(f"{len(results) - len(failed)}/{len(results)} cases as expected")
    if failed:
        fail("; ".join(failed))


if __name__ == "__main__":
    main()
