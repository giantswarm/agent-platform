#!/usr/bin/env python3
"""Assert agent-platform-tenant-remotemcpserver-target on a local API server
(connector-manager plan, slice 10a; giantswarm/giantswarm#39598).

The connectivity chart renders the policy with kagent and
agentPlatformOrganizations.enabled, and none with the organizations off. With
muster in the kagent namespace (components.muster.inKagentNamespace), the
meta chart gives the connectivity release (muster.mcpUrl) the muster URL that
agent-manager gives every agent, and the policy compares with it. On a local API server
(tests/apiserver.py, with the audit log on at Metadata for RemoteMCPServers,
kagent's RemoteMCPServer CRD at the floor of components.kagent-crds.versionRange),
every write below is admitted, since the binding audits and warns only:

- in an organization namespace, a RemoteMCPServer at muster's URL with a
  literal X-Muster-Toolset header gets no warning and no audit annotation;
- one at another URL (an external host, muster's host on another port or
  scheme, a URL without a scheme) or with a headersFrom value from a Secret or
  a ConfigMap gets the policy's warning and its validation_failure audit
  annotation, with the policy's own message, never an evaluation error;
- in the kagent namespace, labelled as an organization's too, the kagent
  controller's endpoint gets no warning;
- an update that moves a RemoteMCPServer at muster to another URL is flagged;
- a flagged RemoteMCPServer being deleted has its finalizer removed with no
  warning, and a change of its spec.url is flagged.

The API server's apiserver_validating_admission_policy_check_total then counts
the policy with enforcement_action "audit", the series an alert reads.

Needs helm (gsoci.azurecr.io), openssl, PyYAML and github.com on the first
run (the envtest binaries). HELM selects the binary.

Usage: verify-remotemcpserver-target.py META_CHART CONNECTIVITY_CHART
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
POLICY = "agent-platform-tenant-remotemcpserver-target"
KAGENT = "kagent"
ORG = "agents-acme"
LABEL = "agent-platform.giantswarm.io/organization"
MUSTER = "http://muster.agent-platform.svc.cluster.local:8090/mcp"
TOOLSET = [{"name": "X-Muster-Toolset", "value": "default"}]
FAILURE = "validation.policy.admission.k8s.io/validation_failure"
CRD = "remotemcpservers.api.kagent.dev"
BASE = [
    "--namespace", "agent-platform",
    "--set", "ingress.parentRefs[0].name=x",
    "--set", "kagent.harness.snapshotLocation=s3://a/b",
    "--set", f"kagent.namespaceOverride={KAGENT}",
    "--set", "components.kagent.enabled=true",
    "--set", "global.domain=ci.example.com",
    "--set", "global.identity.issuerUrl=https://dex.ci.example.com",
    "--set", "global.identity.clientId=platform",
    "--set", "global.identity.existingSecret=platform-oauth",
    "--set", "llmRouting.enabled=true",
    "--api-versions", "admissionregistration.k8s.io/v1/MutatingAdmissionPolicy",
    "-f", os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixtures", "organizations-operator-values.yaml"),
]
ORGS = ["--set", "agentPlatformOrganizations.enabled=true", "--set", "kagent.fluxServiceAccountName=kagent-flux"]
AUDIT_POLICY = {"apiVersion": "audit.k8s.io/v1", "kind": "Policy", "omitStages": ["RequestReceived"],
                "rules": [{"level": "Metadata", "resources": [{"group": "api.kagent.dev", "resources": ["remotemcpservers"]}]},
                          {"level": "None"}]}

API = None
results = []


def fail(msg):
    sys.exit(f"FAIL: {msg}")


def render(chart, *extra):
    r = subprocess.run([HELM, "template", "t", chart, *BASE, *extra], capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"helm template {' '.join(extra)}:\n{r.stderr}")
    return [d for d in yaml.safe_load_all(r.stdout) if d and d["metadata"]["name"] == POLICY]


def check_render(chart):
    if render(chart):
        fail(f"with the organizations off, {POLICY} renders")
    print(f"ok:   with the organizations off, {POLICY} does not render")
    objs = render(chart, *ORGS)
    if sorted(d["kind"] for d in objs) != ["ValidatingAdmissionPolicy", "ValidatingAdmissionPolicyBinding"]:
        fail(f"with the organizations on, {POLICY} and its binding do not render: {[d['kind'] for d in objs]}")
    return objs


def meta_render(meta, *extra):
    r = subprocess.run([HELM, "template", "t", meta, "-n", "agent-platform", "-f", os.path.join(meta, "ci", "ci-values.yaml"),
                        "--set", "kagent.fluxServiceAccountName=kagent-flux", "--set", "llmRouting.enabled=true",
                        "--set", "global.domain=ci.example.com", "--set", "agentPlatformOrganizations.enabled=true",
                        "--set", "agentPlatformOrganizations.fluxNamespace=flux-giantswarm",
                        "--set", "agentPlatformOrganizations.fluxSource.name=giantswarm-config",
                        "--api-versions", "admissionregistration.k8s.io/v1/MutatingAdmissionPolicy", *extra],
                       capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"helm template {meta} {' '.join(extra)}:\n{r.stderr}")
    return {d["metadata"]["name"]: d["spec"] for d in yaml.safe_load_all(r.stdout) if d and d.get("kind") == "HelmRelease"}


def check_meta(meta, chart):
    """The meta chart hands the connectivity release the muster URL that
    agent-manager gives the agents, also with muster in the kagent namespace,
    where the connectivity chart alone cannot tell; the policy compares with
    that value."""
    releases = meta_render(meta, "--set", "components.muster.inKagentNamespace=true")
    agents = releases["agent-manager"]["values"]["muster"]["url"]
    given = releases["agent-platform-connectivity"]["values"].get("muster", {}).get("mcpUrl")
    if ".kagent.svc" not in agents or given != agents:
        fail(f"with muster in the kagent namespace, the connectivity release gets muster.mcpUrl {given}, agent-manager gives the agents {agents}")
    vap = next(d for d in render(chart, *ORGS, "--set", f"muster.mcpUrl={given}") if d["kind"] == "ValidatingAdmissionPolicy")
    muster = next(v["expression"] for v in vap["spec"]["variables"] if v["name"] == "muster")
    if muster != f"url('{given}')":
        fail(f"with muster.mcpUrl {given}, {POLICY} compares with {muster}")
    print(f"ok:   with muster in the kagent namespace, {POLICY} compares with the agents' muster URL {agents}")


def kagent_crd(meta):
    component = yaml.safe_load(open(os.path.join(meta, "values.yaml")))["components"]["kagent-crds"]
    floor = re.match(r"^>=\s*(\S+)", component["versionRange"]).group(1)
    r = subprocess.run([HELM, "template", "t", f"{component['repository']}/kagent-crds", "--version", floor],
                       capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"helm template kagent-crds {floor}:\n{r.stderr}")
    crd = next((d for d in yaml.safe_load_all(r.stdout) if d and d.get("metadata", {}).get("name") == CRD), None)
    if crd is None:
        fail(f"kagent-crds {floor} carries no {CRD}")
    return crd


# ---- writes ------------------------------------------------------------------

def kubectl(args, stdin=None, as_=None, groups=("system:masters",)):
    return API.kubectl(args, stdin=stdin, as_=as_, groups=groups)


def must(rc_out, what):
    rc, out = rc_out
    if rc != 0:
        fail(f"{what}:\n{out}")
    return out


def apply(obj):
    must(kubectl(["apply", "--server-side", "-f", "-"], yaml.safe_dump(obj)), f"apply {obj['kind']} {obj['metadata']['name']}")


def server(name, ns, url, headers=None, finalizers=None):
    meta = {"name": name, "namespace": ns}
    if finalizers:
        meta["finalizers"] = finalizers
    spec = {"description": "d", "url": url}
    if headers is not None:
        spec["headersFrom"] = headers
    return {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "RemoteMCPServer", "metadata": meta, "spec": spec}


def annotations(ns, name, verb):
    """The audit annotations of the request's events (the log is written as
    the request completes: wait for the event a short while)."""
    deadline = time.time() + 10
    while True:
        events = [e for e in API.audit_events()
                  if e.get("verb") == verb and e.get("stage") == "ResponseComplete"
                  and e.get("objectRef", {}).get("namespace") == ns and e.get("objectRef", {}).get("name") == name]
        if events or time.time() > deadline:
            return [e.get("annotations") or {} for e in events]
        time.sleep(0.2)


def case(name, ns, obj_name, verb, rc_out, flagged):
    rc, out = rc_out
    warned = f"Validation failed for ValidatingAdmissionPolicy '{POLICY}'" in out
    audited = [a for a in annotations(ns, obj_name, verb) if f'"policy":"{POLICY}"' in a.get(FAILURE, "")]
    clean = "failed expression" not in out and "resulted in error" not in out and "Written by" in out if flagged else True
    ok = rc == 0 and warned == flagged and bool(audited) == flagged and clean
    results.append((ok, name))
    last = out.strip().splitlines()[-1] if out.strip() else ""
    print(("ok:  " if ok else "FAIL:"), name, f"| rc={rc} warned={warned} audited={bool(audited)} |", last)


def create(name, obj, flagged):
    case(name, obj["metadata"]["namespace"], obj["metadata"]["name"], "create",
         kubectl(["create", "--dry-run=server", "-f", "-"], yaml.safe_dump(obj), as_="alice", groups=("system:masters",)),
         flagged)


def fixtures():
    for ns in (ORG, KAGENT):
        # kagent carries the organization label too: the policy leaves it out by name.
        apply({"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": ns, "labels": {LABEL: ns}}})


def install(objs):
    for d in objs:
        apply(d)
    API.settle(objs)


def prove():
    create("an organization's RemoteMCPServer at muster with a literal toolset header passes",
           server("muster", ORG, MUSTER, TOOLSET), flagged=False)
    for n, url in enumerate(["https://mcp.example.com/mcp", "http://muster.agent-platform.svc.cluster.local:8091/mcp",
                             "https://muster.agent-platform.svc.cluster.local:8090/mcp",
                             "http://muster.agent-platform.svc:8090/mcp", "muster.agent-platform.svc.cluster.local:8090/mcp"]):
        create(f"an organization's RemoteMCPServer at {url} is flagged", server(f"url-{n}", ORG, url, TOOLSET), flagged=True)
    for kind in ("Secret", "ConfigMap"):
        headers = TOOLSET + [{"name": "Authorization", "valueFrom": {"type": kind, "name": "tenant-credential-x", "key": "k"}}]
        create(f"an organization's RemoteMCPServer at muster with a headersFrom {kind} is flagged",
               server(f"from-{kind.lower()}", ORG, MUSTER, headers), flagged=True)
    must(kubectl(["create", "-f", "-"], yaml.safe_dump(server("moving", ORG, MUSTER, TOOLSET))), "create a RemoteMCPServer at muster")
    case("an update that moves a RemoteMCPServer at muster to another URL is flagged", ORG, "moving", "patch",
         kubectl(["patch", "remotemcpservers.api.kagent.dev", "moving", "-n", ORG, "--type=merge", "--dry-run=server",
                  "-p", json.dumps({"spec": {"url": "https://mcp.example.com/mcp"}})]), flagged=True)
    create("the kagent controller's endpoint in the kagent namespace passes",
           server("kagent-tools", KAGENT, "http://kagent-controller.kagent.svc:8083/mcp"), flagged=False)

    # A flagged object is admitted; once deleted, its finalizer goes without a
    # warning, and a spec change is still flagged. One object each: the audit
    # events are told apart by object and verb.
    for name in ("leaving", "leaving-changed"):
        must(kubectl(["create", "-f", "-"], yaml.safe_dump(server(name, ORG, "https://mcp.example.com/mcp", finalizers=["example.com/hold"]))),
             f"create the deleting RemoteMCPServer {name}")
        must(kubectl(["delete", "remotemcpservers.api.kagent.dev", name, "-n", ORG, "--wait=false"]), f"delete {name}")
    case("a flagged RemoteMCPServer being deleted is flagged when its spec.url changes", ORG, "leaving-changed", "patch",
         kubectl(["patch", "remotemcpservers.api.kagent.dev", "leaving-changed", "-n", ORG, "--type=merge", "--dry-run=server",
                  "-p", json.dumps({"spec": {"url": "https://other.example.com/mcp"}})]), flagged=True)
    case("a flagged RemoteMCPServer being deleted has its finalizer removed with no warning", ORG, "leaving", "patch",
         kubectl(["patch", "remotemcpservers.api.kagent.dev", "leaving", "-n", ORG, "--type=json",
                  "-p", json.dumps([{"op": "remove", "path": "/metadata/finalizers"}])]), flagged=False)

    metrics = must(kubectl(["get", "--raw", "/metrics"]), "read the API server's metrics")
    series = [line for line in metrics.splitlines() if line.startswith("apiserver_validating_admission_policy_check_total{")
              and f'policy="{POLICY}"' in line and 'enforcement_action="audit"' in line]
    ok = bool(series) and not any(f'enforcement_action="deny"' in line and f'policy="{POLICY}"' in line for line in metrics.splitlines())
    results.append((ok, "the check counter counts the policy's audits and no denial"))
    print(("ok:  " if ok else "FAIL:"), "the check counter counts the policy's audits and no denial |", series[:1])


def main():
    global API
    meta, chart = sys.argv[1:3]
    objs = check_render(chart)
    check_meta(meta, chart)
    crd = kagent_crd(meta)
    API = APIServer(audit_policy=AUDIT_POLICY)
    try:
        apply(crd)
        must(kubectl(["wait", "--for=condition=Established", f"crd/{CRD}", "--timeout=60s"]), "wait for the CRD")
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
