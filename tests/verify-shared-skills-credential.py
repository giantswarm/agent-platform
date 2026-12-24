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

import importlib.util
import json
import os
import re
import subprocess
import sys
import tempfile

import yaml

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from apiserver import APIServer  # noqa: E402
from chart_line_floors import line_floor_copy  # noqa: E402

_spec = importlib.util.spec_from_file_location("components_charts", os.path.join(HERE, "verify-components-charts.py"))
cc = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(cc)

HELM = os.environ.get("HELM", "helm")
REFS = "agent-platform-tenant-credential-refs"
WRITES = "agent-platform-shared-skills-credential"
CREATOR = "agent-platform-shared-skills-creator"
CONSUMERS = "agent-platform-shared-skills-consumers"
PODS = "agent-platform-shared-skills-pods"
POLICIES = (REFS, WRITES, CREATOR, CONSUMERS, PODS)
# Both policies protect shared references in Organization namespaces. The API
# server does not promise which denial it reports first.
SHARED_REFUSAL = (REFS, CONSUMERS)
KAGENT = "kagent"
ORG_NS = "agents-team"
EDITOR = "alice"
ADMIN = "ada"
SHARED = "agent-platform-shared-skills-token"
INSTALLATION = "agent-manager-skills-token"
AGENT_MANAGER = "system:serviceaccount:agent-platform:agent-manager"
LISTED = "https://github.com/giantswarm/claude-code"
CRDS = ("agents.api.kagent.dev", "agenttemplates.api.kagent.dev", "remotemcpservers.api.kagent.dev", "egresspolicies.api.kagent.dev",
        "modelconfigs.api.kagent.dev", "modelproviderconfigs.api.kagent.dev")
API = None
results = []


def fail(msg):
    sys.exit(f"FAIL: {msg}")


def render(chart, enabled=True, repository=LISTED):
    cmd = [HELM, "template", "t", chart, "--namespace", "agent-platform",
                        "--set", "ingress.parentRefs[0].name=x", "--set", "kagent.harness.snapshotLocation=s3://a/b",
                        "--set", "kagent.database.postgres.urlFile=/etc/kagent-db/uri",
                        "--set", "components.kagent.enabled=true", "--set", f"kagent.namespaceOverride={KAGENT}",
                        "--set", "agent-manager.fullnameOverride=agent-manager",
                        "--set", "agent-manager.skills.mintGitAuthSecret=true"]
    if enabled:
        cmd += [
                        "--set", f"agentManager.skills.sharedCredential.secretName={SHARED}",
                        "--set", f"agentManager.skills.sharedCredential.repositories[0]={repository}",
                        "--set", "agentManager.skills.sharedCredential.repositories[1]=https://github.com/giantswarm/Agent-Skills-Internal.git"]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"the render failed:\n{r.stderr}")
    docs = [d for d in yaml.safe_load_all(r.stdout) if d]
    objs = [d for d in docs if d["metadata"]["name"] in POLICIES
            or (d["kind"] == "ClusterRole" and d["metadata"]["name"] in ("agent-platform:user", "agent-platform:editor", "agent-platform:admin"))]
    kinds = sorted(d["kind"] for d in objs)
    count = len(POLICIES) if enabled else 1
    want = sorted(["ClusterRole"] * 3 + ["ValidatingAdmissionPolicy", "ValidatingAdmissionPolicyBinding"] * count)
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


def muster_crd(meta):
    component = yaml.safe_load(open(os.path.join(meta, "values.yaml")))["components"]["muster"]
    url = f"{component['repository']}/{component['chart']}"
    floor = cc.floor_chart("muster", url, component["versionRange"])
    r = subprocess.run([HELM, "show", "crds", url, "--version", floor],
                       capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"helm show crds muster {floor}:\n{r.stderr}")
    name = "mcpservers.muster.giantswarm.io"
    for doc in yaml.safe_load_all(r.stdout):
        if isinstance(doc, dict) and doc.get("kind") == "CustomResourceDefinition":
            metadata = doc.get("metadata")
            if isinstance(metadata, dict) and metadata.get("name") == name:
                return doc
    fail(f"muster {floor} does not carry the {name} CRD")


def chart_agent(meta):
    """Use the existing agent chart and its escape hatch, without copying its schema."""
    component = yaml.safe_load(open(os.path.join(meta, "values.yaml")))["components"]["default-agent"]
    floor = re.match(r"^>=\s*(\S+)", component["versionRange"]).group(1)
    private = {"name": "private", "source": {"path": "s", **source(LISTED, SHARED)}}
    public = {"name": "public", "source": {"path": "s", "git": {
        "url": "https://github.com/giantswarm/agent-skills", "commit": "0" * 40}}}
    values = {"agent": {"description": "Shared private skill with a public source"},
              "extraAgentSpec": {"skills": [private, public], "plugins": [{"source": source(LISTED, SHARED)}]}}
    r = subprocess.run([HELM, "template", "shared-test", f"{component['repository']}/agent", "--version", floor,
                        "--namespace", ORG_NS, "-f", "-"], input=yaml.safe_dump(values), capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"helm template agent {floor}:\n{r.stderr}")
    obj = next(d for d in yaml.safe_load_all(r.stdout) if d and d.get("kind") == "Agent")
    template = obj["spec"]["template"]
    skills = template.get("inline", template)["skills"]
    results.append(("credentialRef" not in skills[1]["source"]["git"], "the rendered public source has no shared credential"))
    return obj


MAP_API = ["--api-versions", "admissionregistration.k8s.io/v1/MutatingAdmissionPolicy"]
SOURCES = ["--set-json", "skillManager.sources=" + json.dumps([
    "https://github.com/giantswarm/agent-skills", {"url": LISTED}])]
ON = ["--set", "agentPlatformOrganizations.enabled=true", "--set", "skillManager.sharedCredential.enabled=true",
      "--set", "components.agent-manager.versionRange=>=5.0.0-rc.50 <6.0.0", *SOURCES]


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


def meta_checks(chart):
    # The shared credential's floor is below the agent chart line's.
    meta = line_floor_copy(chart)
    want = {"secretName": SHARED, "repositories": ["https://github.com/giantswarm/agent-skills", LISTED]}
    am, conn = derived(meta_render(meta, *ON))
    results.append((am == want and conn == want, "the meta chart hands both releases the shared credential"))
    print(("ok:  " if results[-1][0] else "FAIL:"), results[-1][1], "|", am, conn)
    am, conn = derived(meta_render(meta, "--set", "agentPlatformOrganizations.enabled=true", *SOURCES))
    results.append((am is None and conn is None, "off, neither release carries it"))
    print(("ok:  " if results[-1][0] else "FAIL:"), results[-1][1], "|", am, conn)
    for version in (">=5.0.0-rc.50 <6.0.0", ">=5.0.0-rc.51 <6.0.0", ">=5.0.0 <6.0.0"):
        am, conn = derived(meta_render(meta, *ON, "--set", f"components.agent-manager.versionRange={version}"))
        results.append((am == want and conn == want, f"the verified floor and later versions work: {version}"))
    for version in (">=4.9.0 <5.0.0", ">=5.0.0-rc.49 <6.0.0", ">=5.0.0-0 <6.0.0",
                    ">=5.0.0-rc.50 <6.0.0 || >=4.9.0 <5.0.0"):
        r = meta_render(meta, *ON, "--set", f"components.agent-manager.versionRange={version}")
        results.append((r.returncode != 0 and "floor of 5.0.0-rc.50" in r.stderr,
                        f"a range that admits an unimplemented version is refused: {version}"))
    # The agent chart line's guard rejects an unbounded range before the
    # shared-credential helper is reached. Require that concrete refusal.
    r = meta_render(meta, *ON, "--set", "components.agent-manager.versionRange=<6.0.0")
    results.append((r.returncode != 0 and 'components.agent-manager.versionRange "<6.0.0" admits a release below' in r.stderr,
                    "the agent chart line's guard refuses an unbounded range"))
    manager_chart(meta)
    for what, extra, message in (
            ("the organizations off", ["--set", "agentPlatformOrganizations.enabled=false"], "needs agentPlatformOrganizations.enabled"),
            ("the manager off", ["--set", "components.agent-manager.enabled=false"], "needs components.agent-manager"),
            ("no sources", ["--set-json", "skillManager.sources=[]"], "needs skillManager.sources"),
            ("a different reserved name", ["--set", "skillManager.sharedCredential.secretName=custom"], "must be agent-platform-shared-skills-token"),
            ("mixed GitHub accounts", ["--set", "skillManager.sources[2]=https://github.com/another/skills"], "one GitHub account"),
            ("501 sources", ["--set-json", "skillManager.sources=" + json.dumps([
                f"https://github.com/giantswarm/skills-{i}" for i in range(501)])], "at most 500 repositories"),
            ("a source off github.com", ["--set", "skillManager.sources[2]=https://gitlab.example.com/a/b"], "canonical HTTPS github.com repository URL")):
        r = meta_render(meta, *ON, *extra)
        ok = r.returncode != 0 and message in r.stderr
        results.append((ok, f"it fails the render with {what}"))
        print(("ok:  " if ok else "FAIL:"), results[-1][1], "|", (r.stderr.strip().splitlines() or [""])[-1][:200])
    limit_sources = [f"https://github.com/giantswarm/skills-{i}" for i in range(500)]
    am, conn = derived(meta_render(meta, *ON, "--set-json", "skillManager.sources=" + json.dumps(limit_sources)))
    results.append((am == conn and am["repositories"] == limit_sources, "exactly 500 sources reach both releases"))


def manager_chart(meta):
    """The actual published implementation chart must accept the derived values."""
    # Installation credentials normally arrive through valuesFrom. Use names
    # of fixture Secrets, without creating or reading any real credentials.
    # connector-manager is off: this agent-manager release does not take the
    # tenants.connectors it derives.
    r = meta_render(meta, *ON, "--set", "components.connector-manager.enabled=false",
                    "--set", "global.identity.clientId=fixture-manager",
                    "--set", "global.identity.existingSecret=fixture-oauth",
                    "--set", "agent-manager.skills.github.app.secretName=fixture-skills-app")
    if r.returncode != 0:
        fail(r.stderr)
    values = next(d["spec"]["values"] for d in yaml.safe_load_all(r.stdout)
                  if d and d.get("kind") == "HelmRelease" and d["metadata"]["name"] == "agent-manager")
    with tempfile.NamedTemporaryFile(mode="w", suffix=".yaml") as f:
        yaml.safe_dump(values, f)
        f.flush()
        r = subprocess.run([HELM, "template", "agent-manager", "oci://gsoci.azurecr.io/charts/giantswarm/agent-manager",
                            "--version", "5.0.0-rc.50", "-n", "agent-platform", "-f", f.name], capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"the published manager chart refuses the derived values:\n{r.stderr}")
    deployment = next(d for d in yaml.safe_load_all(r.stdout) if d and d.get("kind") == "Deployment")
    container = deployment["spec"]["template"]["spec"]["containers"][0]
    required = {f"--skills-shared-secret-name={SHARED}", "--skills-shared-revision=1",
                f"--skills-shared-repositories=https://github.com/giantswarm/agent-skills,{LISTED}"}
    results.append((required <= set(container["args"]) and deployment["spec"]["replicas"] == 1
                    and deployment["spec"]["strategy"]["type"] == "Recreate"
                    and container["image"] == "gsoci.azurecr.io/giantswarm/agent-manager:5.0.0-rc.50",
                    "the published manager chart wires the shared issuer, its revision and implementation image"))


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
        policies = (refused_by,) if isinstance(refused_by, str) else refused_by
        ok = (rc != 0 and any(f"ValidatingAdmissionPolicy '{p}'" in out for p in policies) and "denied request" in out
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
            "spec": {"harnessRef": {"name": "kagent"}, "template": {"inline": template}}}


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


def other_consumer(kind, spec, namespace=ORG_NS):
    return {"apiVersion": "api.kagent.dev/v1alpha3", "kind": kind,
            "metadata": {"name": "consumer", "namespace": namespace}, "spec": spec}


def pod_with(spec):
    return {"apiVersion": "v1", "kind": "Pod", "metadata": {"name": "consumer", "namespace": ORG_NS},
            "spec": {"containers": [{"name": "main", "image": "example.invalid/test:1"}], **spec}}


def prove(rendered_agent):
    case("the published agent chart admits selective skill and plugin references", create(rendered_agent))
    for url in (LISTED, LISTED + ".git", LISTED + "/", "https://GitHub.com/GiantSwarm/Claude-Code.git/",
                "https://github.com/giantswarm/agent-skills-internal"):
        case(f"an Agent naming the shared credential on {url} is admitted", create(agent(url)))
    case("an AgentTemplate naming it on a listed repository is admitted", create(agent_template(LISTED)))
    case("a plugin naming it on a listed repository is admitted", create(agent(LISTED, plugin=True)))
    case("an admin's Agent naming it on a listed repository is admitted", create(agent(LISTED), as_=ADMIN))
    for url in ("https://evil.example.com/giantswarm/claude-code", "https://github.com/giantswarm/claude-code-evil",
                "https://github.com/someone/claude-code", "https://github.com/giantswarm/claude-code/../other",
                "https://github.com.evil.example/giantswarm/claude-code"):
        case(f"an Agent naming it on {url} is refused", create(agent(url)), refused_by=SHARED_REFUSAL)
    rc, out = create(agent("http://github.com/giantswarm/claude-code"))
    ok = rc != 0 and "credentialRef requires an https URL" in out
    results.append((ok, "an Agent naming it on an http URL is refused by the CRD"))
    print(("ok:  " if ok else "FAIL:"), "an Agent naming it on an http URL is refused by the CRD |", out.strip().splitlines()[-1] if out.strip() else "")
    case("a plugin naming it on another repository is refused",
         create(agent("https://github.com/giantswarm/other", plugin=True)), refused_by=SHARED_REFUSAL)
    case("a cluster-admin's Agent naming it on another host is refused",
         create(agent("https://evil.example.com/x"), as_="jose", groups=("system:masters",)), refused_by=SHARED_REFUSAL)
    case("a RemoteMCPServer naming it as a header is refused", create(remote_mcp_server(SHARED)), refused_by=SHARED_REFUSAL)
    case("the installation's skills credential on a listed repository is still refused",
         create(agent(LISTED, credential=INSTALLATION)), refused_by=REFS)
    case("a tenant credential on any repository is still admitted",
         create(agent("https://gitlab.example.com/x", credential="tenant-credential-own")))

    for kind, spec in (
        ("EgressPolicy", {"destinations": [{"origin": "https://example.invalid", "authentication": {
            "header": "Authorization", "secretKeyRef": {"name": SHARED, "key": "token"}}}]}),
        ("EgressPolicy", {"destinations": [{"origin": "https://example.invalid", "overrides": [{
            "match": {"path": {"prefix": "/api/"}}, "authentication": {
                "header": "Authorization", "secretKeyRef": {"name": SHARED, "key": "token"}}}]}]}),
        ("ModelConfig", {"provider": "OpenAI", "model": "test-model", "apiKeySecret": SHARED, "apiKeySecretKey": "token"}),
        ("ModelProviderConfig", {"type": "OpenAI", "discoveryAuth": {"secretRef": {"name": SHARED, "key": "token"}}}),
        ("ModelProviderConfig", {"type": "OpenAI", "modelConfigTemplate": {"auth": {"secretRef": {"name": SHARED, "key": "token"}}}}),
    ):
        for ns in (ORG_NS, KAGENT):
            case(kind + " cannot use the shared credential in " + ns,
                 create(other_consumer(kind, spec, ns), as_="root", groups=("system:masters",)), refused_by=CONSUMERS)
    for spec in (
        {"headersFrom": [{"name": "Authorization", "valueFrom": {"type": "Secret", "name": SHARED, "key": "token"}}]},
        {"auth": {"type": "oauth", "authorizationServer": {
            "issuer": "https://identity.example.invalid", "clientCredentialsSecretRef": {"name": SHARED}}}},
        {"auth": {"type": "oauth", "tokenExchange": {"enabled": True,
            "clientCredentialsSecretRef": {"name": SHARED, "namespace": ORG_NS}}}},
    ):
        obj = {"apiVersion": "muster.giantswarm.io/v1alpha1", "kind": "MCPServer",
               "metadata": {"name": "consumer", "namespace": KAGENT},
               "spec": {"type": "streamable-http", "url": "https://mcp.example.invalid/mcp", **spec}}
        case("muster cannot use the shared credential for " + next(iter(spec)),
             create(obj, as_="root", groups=("system:masters",)), refused_by=CONSUMERS)
    wrong_key = agent(LISTED)
    wrong_key["spec"]["template"]["inline"]["skills"][0]["source"]["git"]["credentialRef"]["key"] = "history.json"
    case("the protected retirement history cannot be an artifact credential", create(wrong_key), refused_by=SHARED_REFUSAL)
    case("the shared credential is refused outside Organization namespaces",
         create(agent(LISTED, ns=KAGENT), as_="root", groups=("system:masters",)), refused_by=CONSUMERS)
    for url in (LISTED + "?redirect=https://example.invalid", LISTED + "#fragment",
                LISTED.replace("github.com", "github.com:443"),
                LISTED.replace("github.com", "user@github.com"),
                LISTED.replace("/claude-code", "/%63laude-code"), LISTED + "//"):
        case("noncanonical artifact URL is refused: " + url, create(agent(url)), refused_by=SHARED_REFUSAL)
    for field in ("containers", "initContainers", "ephemeralContainers"):
        container = {"name": "reader", "image": "example.invalid/test:1",
                     "env": [{"name": "TOKEN", "valueFrom": {"secretKeyRef": {"name": SHARED, "key": "token"}}}]}
        if field == "ephemeralContainers":
            # Ephemeral containers use their own UPDATE subresource below.
            continue
        case("the shared credential is refused in " + field,
             create(pod_with({field: [container]}), as_="root", groups=("system:masters",)), refused_by=PODS)
    case("envFrom cannot expose the retirement history", create(pod_with({"containers": [{"name": "reader", "image": "example.invalid/test:1",
         "envFrom": [{"secretRef": {"name": SHARED}}]}]}), as_="root", groups=("system:masters",)), refused_by=PODS)
    for volume in ({"secret": {"secretName": SHARED}},
                   {"projected": {"sources": [{"secret": {"name": SHARED}}]}},
                   {"csi": {"driver": "example.invalid", "nodePublishSecretRef": {"name": SHARED}}}):
        case("the shared credential cannot be consumed through " + next(iter(volume)),
             create(pod_with({"volumes": [{"name": "secret", **volume}]}), as_="root", groups=("system:masters",)), refused_by=PODS)
    case("an unrelated workload is unchanged", create(pod_with({}), as_="root", groups=("system:masters",)))
    deployment = {"apiVersion": "apps/v1", "kind": "Deployment", "metadata": {"name": "consumer", "namespace": ORG_NS},
                  "spec": {"selector": {"matchLabels": {"app": "test"}}, "template": {"metadata": {"labels": {"app": "test"}},
                           "spec": pod_with({"volumes": [{"name": "secret", "secret": {"secretName": SHARED}}]})["spec"]}}}
    case("a controller cannot mount the shared credential", create(deployment, as_="root", groups=("system:masters",)), refused_by=PODS)
    # The ephemeralcontainers subresource is UPDATE, and must not bypass the guard.
    must(kubectl(["create", "-f", "-"], yaml.safe_dump(pod_with({}))), "create harmless test Pod")
    ephemeral = pod_with({"ephemeralContainers": [{"name": "debug", "image": "example.invalid/test:1",
                         "envFrom": [{"secretRef": {"name": SHARED}}]}]})
    case("ephemeral containers cannot expose history", kubectl(["replace", "--raw", "/api/v1/namespaces/" + ORG_NS +
         "/pods/consumer/ephemeralcontainers", "-f", "-"], json.dumps(ephemeral), as_="root"), refused_by=PODS)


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
    # Store only a test value. Exercise actual DELETE admission, whose body
    # can otherwise reveal Secret data to a delete-only tenant administrator.
    must(kubectl(["create", "-f", "-"], yaml.safe_dump(secret(SHARED)), AGENT_MANAGER), "create protected test Secret")
    stored = json.loads(must(kubectl(["get", "secret", SHARED, "-n", ORG_NS, "-o", "json"]), "read test Secret"))
    replacement = secret(SHARED)
    replacement["metadata"]["resourceVersion"] = stored["metadata"]["resourceVersion"]
    replacement["stringData"]["token"] = "test-update"
    case("a tenant admin cannot replace the shared credential",
         kubectl(["replace", "-f", "-"], yaml.safe_dump(replacement), as_=ADMIN, groups=()), refused_by=WRITES)
    current = json.loads(must(kubectl(["get", "secret", SHARED, "-n", ORG_NS, "-o", "json"]), "read test Secret after refusal"))
    results.append((current["data"] == stored["data"], "the refused tenant update leaves the token unchanged"))
    case("the manager can replace the shared credential",
         kubectl(["replace", "-f", "-"], yaml.safe_dump(replacement), as_=AGENT_MANAGER))
    for args in (["delete", "secret", SHARED, "-n", ORG_NS, "--dry-run=server"],
                 ["delete", "secret", SHARED, "-n", ORG_NS, "--cascade=orphan", "--dry-run=server"]):
        case("a tenant cannot delete protected token history", kubectl(args, as_=ADMIN, groups=()), refused_by=WRITES)
    case("even an elevated deletecollection cannot erase protected history",
         kubectl(["delete", "--raw", "/api/v1/namespaces/" + ORG_NS + "/secrets?dryRun=All"], as_="root"), refused_by=WRITES)
    for verb in ("get", "list", "watch", "patch"):
        rc, out = kubectl(["auth", "can-i", verb, "secrets/" + SHARED, "-n", ORG_NS], as_=ADMIN, groups=())
        results.append((rc != 0 and out.strip() == "no", "tenant admin has no " + verb + " on the shared credential"))


def legacy_workload_fixtures():
    pod = pod_with({"volumes": [{"name": "secret", "secret": {"secretName": SHARED}}]})
    pod["metadata"].update({"name": "legacy", "finalizers": ["test.giantswarm.io/cleanup"]})
    deployment = {"apiVersion": "apps/v1", "kind": "Deployment", "metadata": dict(pod["metadata"]),
                  "spec": {"replicas": 1, "selector": {"matchLabels": {"test": "legacy"}},
                           "template": {"metadata": {"labels": {"test": "legacy"}}, "spec": pod["spec"]}}}
    for obj in (pod, deployment):
        must(kubectl(["create", "-f", "-"], yaml.safe_dump(obj)), "create pre-admission " + obj["kind"])


def prove_legacy_workload_cleanup():
    for kind in ("Pod", "Deployment"):
        args = [kind, "legacy", "-n", ORG_NS]
        case(kind + " with a legacy credential reference cannot be updated before deletion",
             kubectl(["patch", *args, "--type=merge", "-p", '{"metadata":{"annotations":{"test":"before"}}}']),
             refused_by=PODS)
        must(kubectl(["delete", *args, "--wait=false"]), "start legacy " + kind + " deletion")
        changed = {"containers": [{"name": "main", "image": "example.invalid/test:2"}]}
        changed = {"spec": changed} if kind == "Pod" else {"spec": {"template": {"spec": changed}}}
        case(kind + " cannot change spec while terminating with a legacy credential reference",
             kubectl(["patch", *args, "--type=merge", "-p", json.dumps(changed)]), refused_by=PODS)
        case(kind + " can clear its finalizer without changing its spec",
             kubectl(["patch", *args, "--type=merge", "-p", '{"metadata":{"finalizers":[]}}']))
        rc, out = kubectl(["get", *args])
        results.append((rc != 0 and "NotFound" in out, "legacy " + kind + " finishes deletion"))


def prove_removed_source_cleanup(chart, objs):
    resources = []
    for obj in (agent(LISTED), agent_template(LISTED)):
        obj["metadata"].update({"name": "removed-source", "finalizers": ["test.giantswarm.io/cleanup"]})
        must(kubectl(["create", "-f", "-"], yaml.safe_dump(obj), as_=EDITOR, groups=()),
             "create existing " + obj["kind"])
        resources.append(obj["kind"])
    install(render(chart, repository="https://github.com/giantswarm/replacement"))
    for kind in resources:
        args = [kind, "removed-source", "-n", ORG_NS]
        case(kind + " with a removed source cannot be updated before deletion",
             kubectl(["patch", *args, "--type=merge", "-p", '{"metadata":{"annotations":{"test":"before"}}}'],
                     as_=EDITOR, groups=()), refused_by=SHARED_REFUSAL)
        must(kubectl(["delete", *args, "--wait=false"], as_=EDITOR, groups=()), "start " + kind + " deletion")
        changed = {"spec": {"template": {"inline": {"description": "changed"}}}} if kind == "Agent" else {"spec": {"description": "changed"}}
        case(kind + " cannot change spec while terminating with a removed source",
             kubectl(["patch", *args, "--type=merge", "-p", json.dumps(changed)], as_=EDITOR, groups=()),
             refused_by=SHARED_REFUSAL)
        case(kind + " can clear its finalizer after source removal",
             kubectl(["patch", *args, "--type=merge", "-p", '{"metadata":{"finalizers":[]}}'], as_=EDITOR, groups=()))
        rc, out = kubectl(["get", *args])
        results.append((rc != 0 and "NotFound" in out, kind + " with a removed source finishes deletion"))
    install(objs)


def prove_disablement(chart, objs):
    # Exercise Helm's actual removal behavior against the same disposable API
    # server, using the rendered policies, not copies of their admission rules.
    guards = [d for d in objs if d["metadata"]["name"] in (WRITES, CONSUMERS, PODS)]
    if len(guards) != 6 or any(d["metadata"].get("annotations", {}).get("helm.sh/resource-policy") != "keep" for d in guards):
        fail("the Secret and consumer guards and bindings must survive disablement")
    for d in guards:
        d["metadata"]["labels"]["app.kubernetes.io/managed-by"] = "Helm"
        d["metadata"]["annotations"].update({"meta.helm.sh/release-name": "shared-guards", "meta.helm.sh/release-namespace": KAGENT})
        # Replace these local test fixtures under Helm ownership. The earlier
        # kubectl field manager would otherwise conflict with Helm 4's SSA.
        must(kubectl(["delete", d["kind"], d["metadata"]["name"]]), "replace local guard fixture")
    with tempfile.TemporaryDirectory() as tmp:
        os.mkdir(os.path.join(tmp, "templates"))
        with open(os.path.join(tmp, "Chart.yaml"), "w") as f:
            yaml.safe_dump({"apiVersion": "v2", "name": "shared-guards", "version": "0.1.0"}, f)
        with open(os.path.join(tmp, "templates", "guards.yaml"), "w") as f:
            f.write("{{ if .Values.enabled }}\n" + yaml.safe_dump_all(guards) + "\n{{ end }}\n")
        for enabled in (True, False):
            r = subprocess.run([HELM, "upgrade", "--install", "shared-guards", tmp, "--namespace", KAGENT,
                                "--kubeconfig", API.kubeconfig, "--kube-context", "verify",
                                "--set", f"enabled={str(enabled).lower()}"], capture_output=True, text=True)
            if r.returncode != 0:
                fail(f"local Helm upgrade with enabled={enabled}:\n{r.stderr}")
        for d in guards:
            rc, _ = kubectl(["get", d["kind"], d["metadata"]["name"]])
            results.append((rc == 0, "Helm retains " + d["kind"] + "/" + d["metadata"]["name"]))
        # The ordinary tenant policy changes to the chart's real disabled
        # render; the retained consumer/Secret guards still protect history.
        disabled = render(chart, enabled=False)
        install(disabled)
        API.settle(guards)
        case("disabled mode refuses the artifact reference", create(agent(LISTED)), refused_by=REFS)
        case("disabled mode still protects Secret deletion",
             kubectl(["delete", "secret", SHARED, "-n", ORG_NS, "--dry-run=server"], as_=ADMIN, groups=()), refused_by=WRITES)
        after_disable = pod_with({"volumes": [{"name": "secret", "secret": {"secretName": SHARED}}]})
        after_disable["metadata"]["name"] = "after-disable"
        case("disabled mode still protects the token history from Pods",
             create(after_disable, as_="root", groups=("system:masters",)), refused_by=PODS)
        # Re-enable, then remove the release while its manifest still contains
        # the guards. The private Secret data must remain protected here too.
        for args in (["upgrade", "shared-guards", tmp, "--set", "enabled=true"], ["uninstall", "shared-guards"]):
            r = subprocess.run([HELM, *args, "--namespace", KAGENT,
                                "--kubeconfig", API.kubeconfig, "--kube-context", "verify"], capture_output=True, text=True)
            if r.returncode != 0:
                fail(f"local Helm {args[0]}:\n{r.stderr}")
        for d in guards:
            rc, _ = kubectl(["get", d["kind"], d["metadata"]["name"]])
            results.append((rc == 0, "Helm uninstall retains " + d["kind"] + "/" + d["metadata"]["name"]))
        API.settle(guards)
        case("removing the release still protects Secret deletion",
             kubectl(["delete", "secret", SHARED, "-n", ORG_NS, "--dry-run=server"], as_=ADMIN, groups=()), refused_by=WRITES)
        controller = "system:serviceaccount:kube-system:namespace-controller"
        case("namespace cleanup cannot delete history before termination",
             kubectl(["delete", "secret", SHARED, "-n", ORG_NS, "--dry-run=server"], as_=controller), refused_by=WRITES)
        must(kubectl(["delete", "namespace", ORG_NS, "--wait=false"]), "terminate the local test namespace")
        API.settle(guards)
        case("namespace cleanup can delete history during termination",
             kubectl(["delete", "secret", SHARED, "-n", ORG_NS, "--dry-run=server"], as_=controller))



def main():
    global API
    meta, chart = sys.argv[1:3]
    meta_checks(meta)
    objs = render(chart)
    crds = [*kagent_crds(meta), muster_crd(meta)]
    rendered_agent = chart_agent(meta)
    API = APIServer()
    try:
        for d in crds:
            apply(d)
        must(kubectl(["wait", "--for=condition=Established", "crd", "--all", "--timeout=60s"]), "wait for the CRDs")
        fixtures()
        legacy_workload_fixtures()
        install(objs)
        prove(rendered_agent)
        prove_legacy_workload_cleanup()
        prove_removed_source_cleanup(chart, objs)
        prove_disablement(chart, objs)
    finally:
        API.stop()
    failed = [n for ok, n in results if not ok]
    if failed:
        fail(f"{len(failed)} of {len(results)} cases: " + "; ".join(failed))
    print(f"ok: {len(results)} cases")


if __name__ == "__main__":
    main()
