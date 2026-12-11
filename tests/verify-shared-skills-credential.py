#!/usr/bin/env python3
"""Assert the shared skills credential's admission on a local API server
(giantswarm/giantswarm#39247).

The connectivity chart, given agentManager.skills.sharedCredential (which the
meta chart derives from skillManager.sharedCredential), admits the Secret
agent-platform-shared-skills-token in an organization namespace only as the
git credentialRef of a skill or plugin from a listed repository
(agent-platform-tenant-credential-refs), lets only agent-manager's
ServiceAccount write it there (agent-platform-shared-skills-credential) and
lets agent-manager's ServiceAccount create no other Secret
(agent-platform-shared-skills-creator). On a local API server
(tests/apiserver.py, RBAC on, kagent's CRDs at the floor of
components.kagent-crds.versionRange), in an organization namespace, for an
agent-platform:editor and an agent-platform:admin:
- an Agent, AgentTemplate or plugin naming it on a listed repository, in any
  of its spellings, is admitted; on another host, another repository or as a
  RemoteMCPServer header it is refused, and so is the installation's skills
  credential on a listed repository; a tenant credential is still admitted;
- an admin's create of a Secret of that name is refused, agent-manager's is
  admitted; agent-manager's create of another Secret, or of that one in the
  kagent namespace, is refused; an admin's tenant credential is admitted.
Every refusal names the policy that refuses it with its own message, never an
evaluation error.

Render checks on the meta chart (CI shape, the organizations on):
- skillManager.sharedCredential.enabled with an agent-manager floor of
  agent-platform.agentManager.sharedSkillsFloor hands agent-manager's release
  skills.sharedCredential (the Secret name and the URLs of
  skillManager.sources) and the connectivity release the same under
  agentManager.skills.sharedCredential; off, neither carries it;
- it fails the render with the organizations off, with a lower agent-manager
  floor and with a skill source off github.com.

Needs helm (gsoci.azurecr.io), openssl, PyYAML and github.com on the first
run (the envtest binaries). HELM selects the binary.

Usage: verify-shared-skills-credential.py META_CHART CONNECTIVITY_CHART
"""

import os
import re
import subprocess
import sys

import yaml

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from apiserver import APIServer  # noqa: E402

HELM = os.environ.get("HELM", "helm")
REFS = "agent-platform-tenant-credential-refs"
WRITES = "agent-platform-shared-skills-credential"
CREATOR = "agent-platform-shared-skills-creator"
POLICIES = (REFS, WRITES, CREATOR)
KAGENT = "kagent"
ORG_NS = "agents-team"
EDITOR = "alice"
ADMIN = "ada"
SHARED = "agent-platform-shared-skills-token"
INSTALLATION = "agent-manager-skills-token"
AGENT_MANAGER = "system:serviceaccount:agent-platform:agent-manager"
LISTED = "https://github.com/giantswarm/claude-code"
CRDS = ("agents.api.kagent.dev", "agenttemplates.api.kagent.dev", "remotemcpservers.api.kagent.dev")
API = None
results = []


def fail(msg):
    sys.exit(f"FAIL: {msg}")


def render(chart):
    r = subprocess.run([HELM, "template", "t", chart, "--namespace", "agent-platform",
                        "--set", "ingress.parentRefs[0].name=x", "--set", "kagent.harness.snapshotLocation=s3://a/b",
                        "--set", "kagent.database.postgres.urlFile=/etc/kagent-db/uri",
                        "--set", "components.kagent.enabled=true", "--set", f"kagent.namespaceOverride={KAGENT}",
                        "--set", "agent-manager.fullnameOverride=agent-manager",
                        "--set", "agent-manager.skills.mintGitAuthSecret=true",
                        "--set", f"agentManager.skills.sharedCredential.secretName={SHARED}",
                        "--set", f"agentManager.skills.sharedCredential.repositories[0]={LISTED}",
                        "--set", "agentManager.skills.sharedCredential.repositories[1]=https://github.com/giantswarm/Agent-Skills-Internal.git"],
                       capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"the render failed:\n{r.stderr}")
    docs = [d for d in yaml.safe_load_all(r.stdout) if d]
    objs = [d for d in docs if d["metadata"]["name"] in POLICIES
            or (d["kind"] == "ClusterRole" and d["metadata"]["name"] in ("agent-platform:user", "agent-platform:editor", "agent-platform:admin"))]
    kinds = sorted(d["kind"] for d in objs)
    want = sorted(["ClusterRole"] * 3 + ["ValidatingAdmissionPolicy", "ValidatingAdmissionPolicyBinding"] * 3)
    if kinds != want:
        fail(f"the policies, their bindings and the tenant roles do not render: {kinds}")
    return objs


def kagent_crds(meta):
    component = yaml.safe_load(open(os.path.join(meta, "values.yaml")))["components"]["kagent-crds"]
    floor = re.match(r"^>=\s*(\S+)", component["versionRange"]).group(1)
    r = subprocess.run([HELM, "template", "t", f"{component['repository']}/kagent-crds", "--version", floor],
                       capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"helm template kagent-crds {floor}:\n{r.stderr}")
    crds = [d for d in yaml.safe_load_all(r.stdout) if d and d.get("metadata", {}).get("name") in CRDS]
    if len(crds) != len(CRDS):
        fail(f"kagent-crds {floor} carries {[d['metadata']['name'] for d in crds]}, want {CRDS}")
    return crds


MAP_API = ["--api-versions", "admissionregistration.k8s.io/v1/MutatingAdmissionPolicy"]
SOURCES = ["--set", "skillManager.sources[0]=https://github.com/giantswarm/agent-skills",
           "--set", f"skillManager.sources[1].url={LISTED}"]
ON = ["--set", "agentPlatformOrganizations.enabled=true", "--set", "skillManager.sharedCredential.enabled=true",
      "--set", "components.agent-manager.versionRange=>=4.9.0 <5.0.0", *SOURCES]


def meta_render(meta, *extra):
    return subprocess.run([HELM, "template", "t", meta, "-n", "agent-platform", "-f", f"{meta}/ci/ci-values.yaml",
                           "--set", "kagent.fluxServiceAccountName=kagent-flux", "--set", "llmRouting.enabled=true",
                           "--set", "global.domain=ci.example.com", *MAP_API, *extra], capture_output=True, text=True)


def derived(r):
    if r.returncode != 0:
        fail(f"the meta render failed:\n{r.stderr}")
    rel = {d["metadata"]["name"]: d["spec"].get("values") or {} for d in yaml.safe_load_all(r.stdout)
           if isinstance(d, dict) and d.get("kind") == "HelmRelease"}
    am = ((rel.get("agent-manager") or {}).get("skills") or {}).get("sharedCredential")
    conn = (((rel.get("agent-platform-connectivity") or {}).get("agentManager") or {}).get("skills") or {}).get("sharedCredential")
    return am, conn


def meta_checks(meta):
    want = {"secretName": SHARED, "repositories": ["https://github.com/giantswarm/agent-skills", LISTED]}
    am, conn = derived(meta_render(meta, *ON))
    results.append((am == want and conn == want, "the meta chart hands both releases the shared credential"))
    print(("ok:  " if results[-1][0] else "FAIL:"), results[-1][1], "|", am, conn)
    am, conn = derived(meta_render(meta, "--set", "agentPlatformOrganizations.enabled=true", *SOURCES))
    results.append((am is None and conn is None, "off, neither release carries it"))
    print(("ok:  " if results[-1][0] else "FAIL:"), results[-1][1], "|", am, conn)
    for what, extra, message in (
            ("the organizations off", ["--set", "agentPlatformOrganizations.enabled=false"], "needs agentPlatformOrganizations.enabled"),
            ("an agent-manager floor below 4.9.0", ["--set", "components.agent-manager.versionRange=>=4.8.0 <5.0.0"], "floor of 4.9.0"),
            ("a source off github.com", ["--set", "skillManager.sources[2]=https://gitlab.example.com/a/b"], "is not on github.com")):
        r = meta_render(meta, *ON, *extra)
        ok = r.returncode != 0 and message in r.stderr
        results.append((ok, f"it fails the render with {what}"))
        print(("ok:  " if ok else "FAIL:"), results[-1][1], "|", (r.stderr.strip().splitlines() or [""])[-1][:200])


def kubectl(args, stdin=None, as_=None, groups=("system:masters",)):
    return API.kubectl(args, stdin=stdin, as_=as_, groups=groups)


def must(rc_out, what):
    rc, out = rc_out
    if rc != 0:
        fail(f"{what}:\n{out}")
    return out


def apply(obj):
    must(kubectl(["apply", "--server-side", "-f", "-"], yaml.safe_dump(obj)), f"apply {obj['kind']} {obj['metadata']['name']}")


def create(obj, as_=EDITOR, groups=()):
    return kubectl(["create", "-f", "-", "--dry-run=server"], yaml.safe_dump(obj), as_, groups)


def case(name, rc_out, refused_by=None):
    rc, out = rc_out
    last = out.strip().splitlines()[-1] if out.strip() else ""
    if refused_by:
        ok = (rc != 0 and f"ValidatingAdmissionPolicy '{refused_by}'" in out and "denied request" in out
              and "resulted in error" not in out and "failed expression" not in out)
    else:
        ok = rc == 0
    results.append((ok, name))
    print(("ok:  " if ok else "FAIL:"), name, "|", last)


def source(url, credential):
    return {"git": {"url": url, "commit": "0" * 40, "credentialRef": {"name": credential, "key": "token"}}}


def agent(url, credential=SHARED, ns=ORG_NS, plugin=False):
    template = {"description": "d"}
    if plugin:
        template["plugins"] = [{"source": source(url, credential)}]
    else:
        template["skills"] = [{"name": "s", "source": {"path": "s", **source(url, credential)}}]
    return {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "Agent", "metadata": {"name": "a", "namespace": ns},
            "spec": {"harnessRef": {"name": "kagent"}, "template": template}}


def agent_template(url, credential=SHARED):
    return {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "AgentTemplate", "metadata": {"name": "a", "namespace": ORG_NS},
            "spec": {"description": "d", "skills": [{"name": "s", "source": {"path": "s", **source(url, credential)}}]}}


def remote_mcp_server(credential):
    return {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "RemoteMCPServer", "metadata": {"name": "m", "namespace": ORG_NS},
            "spec": {"description": "d", "url": "https://mcp.example.com/mcp", "protocol": "STREAMABLE_HTTP",
                     "headersFrom": [{"name": "Authorization", "valueFrom": {"type": "Secret", "name": credential, "key": "token"}}]}}


def secret(name, ns=ORG_NS):
    return {"apiVersion": "v1", "kind": "Secret", "metadata": {"name": name, "namespace": ns}, "type": "Opaque",
            "stringData": {"token": "x"}}


def fixtures():
    for ns, labels in ((KAGENT, {}), (ORG_NS, {"agent-platform.giantswarm.io/organization": "team"})):
        must(kubectl(["create", "-f", "-"], yaml.safe_dump({"apiVersion": "v1", "kind": "Namespace",
                                                          "metadata": {"name": ns, "labels": labels}})), f"create namespace {ns}")
    for user, role in ((EDITOR, "agent-platform:editor"), (ADMIN, "agent-platform:admin")):
        apply({"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "RoleBinding", "metadata": {"name": user, "namespace": ORG_NS},
               "roleRef": {"apiGroup": "rbac.authorization.k8s.io", "kind": "ClusterRole", "name": role},
               "subjects": [{"apiGroup": "rbac.authorization.k8s.io", "kind": "User", "name": user}]})


def install(objs):
    for d in objs:
        apply(d)
    API.settle([d for d in objs if d["kind"].endswith(("AdmissionPolicy", "AdmissionPolicyBinding"))])


def prove():
    for url in (LISTED, LISTED + ".git", LISTED + "/", "https://GitHub.com/GiantSwarm/Claude-Code.git/",
                "https://github.com/giantswarm/agent-skills-internal"):
        case(f"an Agent naming the shared credential on {url} is admitted", create(agent(url)))
    case("an AgentTemplate naming it on a listed repository is admitted", create(agent_template(LISTED)))
    case("a plugin naming it on a listed repository is admitted", create(agent(LISTED, plugin=True)))
    case("an admin's Agent naming it on a listed repository is admitted", create(agent(LISTED), as_=ADMIN))
    for url in ("https://evil.example.com/giantswarm/claude-code", "https://github.com/giantswarm/claude-code-evil",
                "https://github.com/someone/claude-code", "https://github.com/giantswarm/claude-code/../other",
                "https://github.com.evil.example/giantswarm/claude-code"):
        case(f"an Agent naming it on {url} is refused", create(agent(url)), refused_by=REFS)
    rc, out = create(agent("http://github.com/giantswarm/claude-code"))
    ok = rc != 0 and "credentialRef requires an https URL" in out
    results.append((ok, "an Agent naming it on an http URL is refused by the CRD"))
    print(("ok:  " if ok else "FAIL:"), "an Agent naming it on an http URL is refused by the CRD |", out.strip().splitlines()[-1] if out.strip() else "")
    case("a plugin naming it on another repository is refused",
         create(agent("https://github.com/giantswarm/other", plugin=True)), refused_by=REFS)
    case("a cluster-admin's Agent naming it on another host is refused",
         create(agent("https://evil.example.com/x"), as_="jose", groups=("system:masters",)), refused_by=REFS)
    case("a RemoteMCPServer naming it as a header is refused", create(remote_mcp_server(SHARED)), refused_by=REFS)
    case("the installation's skills credential on a listed repository is still refused",
         create(agent(LISTED, credential=INSTALLATION)), refused_by=REFS)
    case("a tenant credential on any repository is still admitted",
         create(agent("https://gitlab.example.com/x", credential="tenant-credential-own")))

    case("an admin's create of the shared credential is refused", create(secret(SHARED), as_=ADMIN), refused_by=WRITES)
    case("a cluster-admin's create of the shared credential is refused",
         create(secret(SHARED), as_="jose", groups=("system:masters",)), refused_by=WRITES)
    case("agent-manager's create of the shared credential is admitted",
         create(secret(SHARED), as_=AGENT_MANAGER, groups=("system:masters",)))
    case("agent-manager's create of another Secret there is refused",
         create(secret("tenant-credential-mine"), as_=AGENT_MANAGER, groups=("system:masters",)), refused_by=CREATOR)
    case("agent-manager's create of the shared credential in the kagent namespace is refused",
         create(secret(SHARED, ns=KAGENT), as_=AGENT_MANAGER, groups=("system:masters",)), refused_by=CREATOR)
    case("an admin's tenant credential is still admitted", create(secret("tenant-credential-mine"), as_=ADMIN))


def main():
    global API
    meta, chart = sys.argv[1:3]
    meta_checks(meta)
    objs = render(chart)
    crds = kagent_crds(meta)
    API = APIServer()
    try:
        for d in crds:
            apply(d)
        must(kubectl(["wait", "--for=condition=Established", "crd", "--all", "--timeout=60s"]), "wait for the CRDs")
        fixtures()
        install(objs)
        prove()
    finally:
        API.stop()
    failed = [n for ok, n in results if not ok]
    if failed:
        fail(f"{len(failed)} of {len(results)} cases: " + "; ".join(failed))
    print(f"ok: {len(results)} cases")


if __name__ == "__main__":
    main()
