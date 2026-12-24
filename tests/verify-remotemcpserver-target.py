#!/usr/bin/env python3
"""Assert agent-platform-tenant-remotemcpserver-target on a local API server
(connector-manager plan, slice 10; giantswarm/giantswarm#39276).

The connectivity chart renders the policy with kagent and
agentPlatformOrganizations.enabled, and none with the organizations off. With
muster in the kagent namespace (components.muster.inKagentNamespace), the
meta chart gives the connectivity release (muster.mcpUrl) the muster URL that
agent-manager gives every agent, and the policy compares with it. On a local API server
(tests/apiserver.py, with kagent's RemoteMCPServer CRD at the floor of
components.kagent-crds.versionRange):

- in an organization namespace, a RemoteMCPServer at muster's URL with a
  literal X-Muster-Toolset header is admitted, with spec.actorJwt too;
- one at another URL (an external host, muster's host on another port or
  scheme, a URL without a scheme) or with a headersFrom value from a Secret or
  a ConfigMap is refused with the policy's own message, never an evaluation
  error; so is one that sends the Actor's token (spec.actorJwt) elsewhere;
- in the kagent namespace, labelled as an organization's too, the kagent
  controller's endpoint is admitted;
- an update that moves a RemoteMCPServer at muster to another URL is refused;
- one written before the policy can be moved to muster and deleted; while it
  is being deleted its finalizer can be removed, and a change of its spec.url
  is refused.

Needs helm (gsoci.azurecr.io), openssl, PyYAML and github.com on the first
run (the envtest binaries). HELM selects the binary.

Usage: verify-remotemcpserver-target.py META_CHART CONNECTIVITY_CHART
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
POLICY = "agent-platform-tenant-remotemcpserver-target"
KAGENT = "kagent"
ORG = "agents-acme"
LABEL = "agent-platform.giantswarm.io/organization"
MUSTER = "http://muster.agent-platform.svc.cluster.local:8090/mcp"
TOOLSET = [{"name": "X-Muster-Toolset", "value": "default"}]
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


def server(name, ns, url, headers=None, finalizers=None, **fields):
    meta = {"name": name, "namespace": ns}
    if finalizers:
        meta["finalizers"] = finalizers
    spec = {"description": "d", "url": url, **fields}
    if headers is not None:
        spec["headersFrom"] = headers
    return {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "RemoteMCPServer", "metadata": meta, "spec": spec}


def case(name, rc_out, refused):
    rc, out = rc_out
    denied = f"ValidatingAdmissionPolicy '{POLICY}'" in out and "denied request" in out
    clean = "failed expression" not in out and "resulted in error" not in out and "Written by" in out if refused else True
    ok = (rc != 0) == refused and denied == refused and clean
    results.append((ok, name))
    last = out.strip().splitlines()[-1] if out.strip() else ""
    print(("ok:  " if ok else "FAIL:"), name, f"| rc={rc} denied={denied} |", last)


def create(name, obj, refused):
    case(name, kubectl(["create", "--dry-run=server", "-f", "-"], yaml.safe_dump(obj), as_="alice", groups=("system:masters",)), refused)


def patch(name, obj_name, body, refused, kind="merge", dry_run=True):
    case(name, kubectl(["patch", CRD, obj_name, "-n", ORG, f"--type={kind}", *(["--dry-run=server"] if dry_run else []),
                        "-p", json.dumps(body)]), refused)


def fixtures():
    for ns in (ORG, KAGENT):
        # kagent carries the organization label too: the policy leaves it out by name.
        apply({"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": ns, "labels": {LABEL: ns}}})


def before():
    """RemoteMCPServers at an external URL, written before the policy."""
    for name, finalizers in (("old", None), ("leaving", ["example.com/hold"]), ("leaving-changed", ["example.com/hold"])):
        must(kubectl(["create", "-f", "-"], yaml.safe_dump(server(name, ORG, "https://mcp.example.com/mcp", finalizers=finalizers))),
             f"create the RemoteMCPServer {name}")


def install(objs):
    for d in objs:
        apply(d)
    API.settle(objs)


def prove():
    create("an organization's RemoteMCPServer at muster with a literal toolset header is admitted",
           server("muster", ORG, MUSTER, TOOLSET), refused=False)
    create("an organization's RemoteMCPServer at muster with the Actor's token is admitted",
           server("actor", ORG, MUSTER, TOOLSET, actorJwt={"audiences": ["muster"]}), refused=False)
    create("an organization's RemoteMCPServer that sends the Actor's token elsewhere is refused",
           server("actor-elsewhere", ORG, "https://mcp.example.com/mcp", actorJwt={"audiences": ["muster"]}), refused=True)
    for n, url in enumerate(["https://mcp.example.com/mcp", "http://muster.agent-platform.svc.cluster.local:8091/mcp",
                             "https://muster.agent-platform.svc.cluster.local:8090/mcp",
                             "http://muster.agent-platform.svc:8090/mcp", "muster.agent-platform.svc.cluster.local:8090/mcp"]):
        create(f"an organization's RemoteMCPServer at {url} is refused", server(f"url-{n}", ORG, url, TOOLSET), refused=True)
    for kind in ("Secret", "ConfigMap"):
        headers = TOOLSET + [{"name": "Authorization", "valueFrom": {"type": kind, "name": "tenant-credential-x", "key": "k"}}]
        create(f"an organization's RemoteMCPServer at muster with a headersFrom {kind} is refused",
               server(f"from-{kind.lower()}", ORG, MUSTER, headers), refused=True)
    create("the kagent controller's endpoint in the kagent namespace is admitted",
           server("kagent-tools", KAGENT, "http://kagent-controller.kagent.svc:8083/mcp"), refused=False)

    elsewhere = {"spec": {"url": "https://other.example.com/mcp"}}
    must(kubectl(["create", "-f", "-"], yaml.safe_dump(server("moving", ORG, MUSTER, TOOLSET))), "create a RemoteMCPServer at muster")
    patch("an update that moves a RemoteMCPServer at muster to another URL is refused", "moving", elsewhere, refused=True)
    patch("one written before the policy is refused another external URL", "old", elsewhere, refused=True)
    patch("one written before the policy can be moved to muster", "old", {"spec": {"url": MUSTER}}, refused=False)
    case("one written before the policy can be deleted", kubectl(["delete", CRD, "old", "-n", ORG]), refused=False)

    for name in ("leaving", "leaving-changed"):
        must(kubectl(["delete", CRD, name, "-n", ORG, "--wait=false"]), f"delete {name}")
    patch("one being deleted is refused a change of its spec.url", "leaving-changed", elsewhere, refused=True)
    patch("one being deleted has its finalizer removed", "leaving", [{"op": "remove", "path": "/metadata/finalizers"}],
          refused=False, kind="json", dry_run=False)


def main():
    global API
    meta, chart = sys.argv[1:3]
    objs = check_render(chart)
    check_meta(meta, chart)
    crd = kagent_crd(meta)
    API = APIServer()
    try:
        apply(crd)
        must(kubectl(["wait", "--for=condition=Established", f"crd/{CRD}", "--timeout=60s"]), "wait for the CRD")
        fixtures()
        before()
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
