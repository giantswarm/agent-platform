#!/usr/bin/env python3
"""Assert agent-platform-tenant-credential-kind-names and its -warn twin on a
local API server (giantswarm/giantswarm#40002).

A key whose name does not say which kind uses it (tenant-credential-<name>,
not tenant-credential-<kind>-) may not be taken up by anything new, and every
write of an object that still names one warns. On a local API server
(tests/apiserver.py; kagent's ModelConfig, EgressPolicy and RemoteMCPServer CRDs
at the floor of components.kagent-crds.versionRange, muster's MCPServer CRD at
the floor of components.muster.versionRange), in an organization namespace:

- a ModelConfig, EgressPolicy, RemoteMCPServer or muster MCPServer created
  naming such a key is refused with the policy's own message; one naming a key
  of its kind is admitted without a warning;
- a muster MCPServer's headersFrom Secret and its authorization server's
  clientCredentialsSecretRef count, a RemoteMCPServer header from a ConfigMap
  does not;
- an object written before the policy that names such a key takes a change
  that keeps it, with the -warn policy's warning, and is refused when the
  change adds another;
- an update from a key of its kind to such a key is refused;
- in a namespace no organization owns, nothing is refused or warned.

Every refusal names the policy, never an evaluation error.

Needs helm (gsoci.azurecr.io), openssl, PyYAML and github.com on the first run
(the envtest binaries). HELM selects the binary.

Usage: verify-tenant-credential-kind-names.py META_CHART CONNECTIVITY_CHART
"""
import json
import os
import re
import subprocess
import sys

import yaml

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from apiserver import APIServer  # noqa: E402

HELM = os.environ.get("HELM", "helm")
POLICY = "agent-platform-tenant-credential-kind-names"
WARN = POLICY + "-warn"
ORG = "agents-acme"
OTHER = "elsewhere"
OLD = "tenant-credential-acme-key"
KAGENT_CRDS = ("modelconfigs.api.kagent.dev", "egresspolicies.api.kagent.dev", "remotemcpservers.api.kagent.dev")
FIXTURES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixtures", "organizations-operator-values.yaml")

API = None
results = []


def fail(msg):
    sys.exit(f"FAIL: {msg}")


def run(args):
    return subprocess.run(args, capture_output=True, text=True)


def render(chart):
    r = run([HELM, "template", "t", chart, "--namespace", "agent-platform",
             "--set", "ingress.parentRefs[0].name=x", "--set", "kagent.harness.snapshotLocation=s3://a/b",
             "--set", "components.kagent.enabled=true", "--set", "components.muster.enabled=true",
             "--set", "kagent.namespaceOverride=kagent", "--set", "llmRouting.enabled=true",
             "--set", "global.domain=ci.example.com", "--set", "global.identity.issuerUrl=https://dex.ci.example.com",
             "--set", "global.identity.clientId=platform", "--set", "global.identity.existingSecret=platform-oauth",
             "-f", FIXTURES, "--set", "agentPlatformOrganizations.enabled=true",
             "--api-versions", "admissionregistration.k8s.io/v1/MutatingAdmissionPolicy"])
    if r.returncode != 0:
        fail(f"the render failed:\n{r.stderr}")
    objs = [d for d in yaml.safe_load_all(r.stdout) if d and d["metadata"]["name"] in (POLICY, WARN)]
    if sorted(d["kind"] for d in objs) != ["ValidatingAdmissionPolicy"] * 2 + ["ValidatingAdmissionPolicyBinding"] * 2:
        fail(f"{POLICY}, {WARN} and their bindings do not render: {[d['kind'] for d in objs]}")
    actions = {d["spec"]["policyName"]: d["spec"]["validationActions"] for d in objs if d["kind"].endswith("Binding")}
    if actions != {POLICY: ["Deny"], WARN: ["Warn", "Audit"]}:
        fail(f"the bindings' actions are {actions}")
    return objs


def floor(component):
    return re.match(r"^>=\s*(\S+)", component["versionRange"]).group(1)


def crds(meta):
    components = yaml.safe_load(open(os.path.join(meta, "values.yaml")))["components"]
    kagent = components["kagent-crds"]
    r = run([HELM, "template", "t", f"{kagent['repository']}/kagent-crds", "--version", floor(kagent)])
    if r.returncode != 0:
        fail(f"helm template kagent-crds:\n{r.stderr}")
    out = [d for d in yaml.safe_load_all(r.stdout) if d and d.get("metadata", {}).get("name") in KAGENT_CRDS]
    muster = components["muster"]
    r = run([HELM, "show", "crds", f"{muster['repository']}/{muster['chart']}", "--version", floor(muster)])
    if r.returncode != 0:
        fail(f"helm show crds muster:\n{r.stderr}")
    out += [d for d in yaml.safe_load_all(r.stdout) if d and d.get("metadata", {}).get("name") == "mcpservers.muster.giantswarm.io"]
    if len(out) != len(KAGENT_CRDS) + 1:
        fail(f"want {KAGENT_CRDS} and mcpservers.muster.giantswarm.io, got {[d['metadata']['name'] for d in out]}")
    return out


# ---- writes ------------------------------------------------------------------

def kubectl(args, stdin=None):
    return API.kubectl(args, stdin=stdin, as_=None, groups=("system:masters",))


def must(rc_out, what):
    rc, out = rc_out
    if rc != 0:
        fail(f"{what}:\n{out}")
    return out


def apply(obj, dry=False):
    return kubectl(["apply", "--server-side", "--force-conflicts", "-f", "-"] + (["--dry-run=server"] if dry else []),
                   yaml.safe_dump(obj))


def create(obj, dry=True):
    return kubectl(["create", "-f", "-"] + (["--dry-run=server"] if dry else []), yaml.safe_dump(obj))


def case(name, rc_out, refused=False, warned=False):
    rc, out = rc_out
    clean = "resulted in error" not in out and "failed expression" not in out
    if refused:
        ok = rc != 0 and f"ValidatingAdmissionPolicy '{POLICY}'" in out and "denied request" in out and clean
    else:
        ok = rc == 0 and clean and ((f"'{WARN}'" in out) == warned) and f"'{POLICY}'" not in out
    results.append((ok, name))
    last = out.strip().splitlines()[-1] if out.strip() else ""
    print(("ok:  " if ok else "FAIL:"), name, "|", last[:200] if ok else out.strip())


def model(name, secret, ns=ORG):
    return {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "ModelConfig", "metadata": {"name": name, "namespace": ns},
            "spec": {"provider": "Anthropic", "model": "claude-sonnet-4-6", "apiKeySecret": secret, "apiKeySecretKey": "apiKey"}}


def egress(name, secret):
    return {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "EgressPolicy", "metadata": {"name": name, "namespace": ORG},
            "spec": {"destinations": [{"origin": "https://api.example.com",
                                       "authentication": {"header": "Authorization", "secretKeyRef": {"name": secret, "key": "token"}}}]}}


def egress_override(name, secret):
    obj = egress(name, "tenant-credential-egresspolicy-a-x1")
    obj["spec"]["destinations"][0]["overrides"] = [
        {"match": {"path": {"prefix": "/api/"}}, "authentication": {"header": "Authorization", "secretKeyRef": {"name": secret, "key": "token"}}}]
    return obj


def remote(name, value_from):
    return {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "RemoteMCPServer", "metadata": {"name": name, "namespace": ORG},
            "spec": {"description": "d", "url": "https://mcp.example.com/mcp",
                     "headersFrom": [{"name": "Authorization", "valueFrom": value_from}]}}


def mcpserver(name, header=None, client=None):
    spec = {"type": "streamable-http", "url": "https://mcp.example.com/mcp", "autoStart": False}
    if header:
        spec["headersFrom"] = [{"name": "Authorization", "valueFrom": {"type": "Secret", "name": header, "key": "api-key"}}]
    if client:
        spec["auth"] = {"type": "oauth", "authorizationServer": {"issuer": "https://auth.example.com", "clientCredentialsSecretRef": {"name": client}}}
    return {"apiVersion": "muster.giantswarm.io/v1alpha1", "kind": "MCPServer", "metadata": {"name": name, "namespace": ORG}, "spec": spec}


def fixtures():
    for ns, labels in ((ORG, {"agent-platform.giantswarm.io/organization": "acme"}), (OTHER, {})):
        must(create({"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": ns, "labels": labels}}, dry=False), f"namespace {ns}")
    # Written before the policy.
    must(create(model("legacy", OLD), dry=False), "the legacy ModelConfig")
    must(create(model("current", "tenant-credential-model-current-x1"), dry=False), "the current ModelConfig")


def install(objs):
    for d in objs:
        must(apply(d), f"apply {d['kind']} {d['metadata']['name']}")
    API.settle([d for d in objs if d["kind"].endswith(("AdmissionPolicy", "AdmissionPolicyBinding"))])


def patch(kind, name, body):
    return kubectl(["patch", kind, name, "-n", ORG, "--type=merge", "--dry-run=server", "-p", json.dumps(body)])


def prove():
    case("a ModelConfig naming a model key is admitted", create(model("a", "tenant-credential-model-a-x1")))
    case("a ModelConfig naming agent-manager's modelconfig key is admitted", create(model("a", "tenant-credential-modelconfig-a-x1")))
    case("a ModelConfig naming a key without its kind is refused", create(model("a", OLD)), refused=True)
    case("an EgressPolicy naming an egresspolicy key is admitted", create(egress("a", "tenant-credential-egresspolicy-a-x1")))
    case("an EgressPolicy naming a key without its kind is refused", create(egress("a", OLD)), refused=True)
    case("an EgressPolicy whose override names an egresspolicy key is admitted",
         create(egress_override("a", "tenant-credential-egresspolicy-b-x1")))
    case("an EgressPolicy whose override names a key without its kind is refused", create(egress_override("a", OLD)), refused=True)
    case("a RemoteMCPServer header from a key without its kind is refused",
         create(remote("a", {"type": "Secret", "name": OLD, "key": "k"})), refused=True)
    case("a RemoteMCPServer header from a ConfigMap is not a key",
         create(remote("a", {"type": "ConfigMap", "name": OLD, "key": "k"})))
    case("a muster MCPServer naming a connector key is admitted", create(mcpserver("a", header="tenant-credential-connector-a-x1")))
    case("a muster MCPServer header from a key without its kind is refused",
         create(mcpserver("a", header=OLD)), refused=True)
    case("a muster MCPServer OAuth client from a key without its kind is refused",
         create(mcpserver("a", client=OLD)), refused=True)
    case("a Secret outside the prefix is not this policy's", create(model("a", "platform-secret")))
    case("a ModelConfig written before the policy keeps its key, with a warning",
         patch("modelconfigs.api.kagent.dev", "legacy", {"spec": {"model": "claude-opus-4-6"}}), warned=True)
    case("an update from a model key to a key without its kind is refused",
         patch("modelconfigs.api.kagent.dev", "current", {"spec": {"apiKeySecret": OLD}}), refused=True)
    case("in a namespace no organization owns nothing is refused", create(model("a", OLD, ns=OTHER)))


def main():
    global API
    meta, chart = sys.argv[1:3]
    objs = render(chart)
    definitions = crds(meta)
    API = APIServer()
    try:
        for d in definitions:
            must(apply(d), f"apply CRD {d['metadata']['name']}")
        must(kubectl(["wait", "--for=condition=Established", "crd", "--all", "--timeout=60s"]), "wait for the CRDs")
        fixtures()
        install(objs)
        prove()
    finally:
        API.stop()
    failed = [n for ok, n in results if not ok]
    print(f"{len(results) - len(failed)}/{len(results)} cases as expected")
    if failed:
        fail("; ".join(failed))


if __name__ == "__main__":
    main()
