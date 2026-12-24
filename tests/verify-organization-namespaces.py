#!/usr/bin/env python3
"""Assert the deploy of agent-platform-operator and the organization label
(giantswarm/agent-platform#1268, slice 3 of giantswarm/giantswarm#38891).

The meta chart's render:
- agentPlatformOrganizations.enabled off: no operator release, and kagent's
  authorizer lists a person's agents over agent-platform.giantswarm.io/organization
  (nothing selects giantswarm.io/organization);
- on: the agent-platform-operator HelmRelease, in the connectivity release's
  namespace, after it, with its CRD under CreateReplace on install and
  upgrade, with the wiring derived onto it (the
  kagent namespace, the workers' policies of the flavor, the agent chart line,
  the curated copies, the snapshot bucket, the erasure's targets, audiences and
  CA ConfigMap, the Flux namespace, and with the AWS store the IRSA role the
  connectivity chart renders); agent-manager's organization tools on
  (tenants.enabled, with an agent-manager floor of 2.20.0, whose chart leaves
  agent-platform-tenant-flux to the connectivity chart); credential UI URLs
  are explicit client configuration;
  Substrate's credential provider reading
  the organization namespaces by the new label;
- tenants.organizations is refused by the schema (the tenants mode is gone);
- agentPlatformOrganizations.organizationCRD.enabled (a cluster without KaaS,
  giantswarm/giantswarm#39496): off by default no Organization CRD; on, the
  CRD organizations.security.giantswarm.io, kept by Helm when the value turns
  off or the release goes, and nothing else of the render moves (the switch
  reaches no component release);
- the render fails with an
  explicit components.agent-platform-operator.enabled or targetNamespace that
  disagrees, with an own derived operator value or kagent namespaceSelector
  that differs;
- muster's namespaces: on, muster's release gets the single
  mcpServerNamespaceSelector (the organization label) below muster
  5.75.0-rc.1, and from it (an rc floor, or a stable 5.75.0 with
  gitops.prereleases) mcpServerNamespaceSelectors, the organization label and
  public-agents by name, without the single key (giantswarm/giantswarm#39882);
  off, an own selector or list travels unchanged; on, an own selector that
  differs, an own selector at all from that floor, an own list that differs,
  and an own list below the floor fail the render naming the key.

On a local API server (tests/apiserver.py), with the connectivity chart's
admission policies of the organizations mode applied: a namespace labelled
agent-platform.giantswarm.io/organization is selected by the credential
provider's grants, the workers' PolicyException, the model routing bindings
and the admission policies, and gets the worker admission, the model routing
(the listener admitted, another base URL and an unserved provider refused),
the Secret-creation check and the tenant credential's type, and the egress
credential admission; no one execs into, attaches to or adds an ephemeral
container to a worker there (a Pending pod is enough: admission runs before
the node lookup); the operator writes its namespaced kinds only in
organization namespaces (agent-platform-organization-operator-scope); one labelled only
giantswarm.io/organization gets none of them. Each refusal names its policy
and has an admitted twin. No case runs before the API server has loaded every
policy and binding applied (APIServer.settle, giantswarm/agent-platform#1291).

With llmRouting.models naming Anthropic only and a serving model-manager
(giantswarm/giantswarm#39175), the policies of that render applied in place:
an organization's OpenAI ModelConfig at the listener's /v1 is admitted, one
without a baseUrl gets the listener's /v1 filled in, one at the provider's own
URL is still refused, and an OpenAI ModelConfig without a baseUrl in the
kagent namespace and in the platform public namespace is left as it is.

The platform public namespace public-agents (giantswarm/giantswarm#39639),
which carries no organization label, is routed as the kagent namespace: a
ModelConfig without a baseUrl gets the listener filled in there (and not in a
namespace that is neither), one at its provider's own URL is admitted (no
organization rule holds it); migrate's report is admitted there during the
cut-over, as in the kagent namespace.

The run by hand of a connector move (giantswarm/giantswarm#39880): while it
names organization namespaces and the cut-over is not set,
agent-platform-organization-migrate-scope admits the migrate identity's writes
in the named organization namespaces, the kagent namespace and public-agents,
and refuses them in an organization namespace the move does not name and in a
named namespace without the organization label; it admits the move's report
agent-manager-moved-connectors-report there and refuses the cut-over's report
agent-manager-migrate-report in an organization namespace (the main run's in
the kagent namespace and public-agents stays admitted); with the cut-over too,
every organization namespace and both reports. The runs' probe (their init
container's script, as the migrate identity) goes on while the policy refuses
its ConfigMap, and stops while the policy is absent or RBAC refuses it.

The egress gateway: its Cilium policy has no kube-apiserver rule and reaches
in-cluster endpoints on 443/10443 only at the pods of muster's public Gateway
(Envoy Gateway's proxy in the edge's namespace, or the chart-owned data
plane); the Kubernetes flavour renders the same egress for the gateway and
the workers, which the API server admits. The render check: with an Envoy pod
on host networking in the edge's namespace, a server-side render fails naming
it; on pod networking it renders.

Needs PyYAML and openssl. HELM selects the binary. Network: gsoci.azurecr.io,
github.com (the envtest binaries, cached in .bin/).

Usage: verify-organization-namespaces.py META_CHART CONNECTIVITY_CHART

An agent-manager below agent-platform.agentManager.agentChartV4Floor cannot
render on the agent chart 4.x line: the meta chart renders here run on a copy
whose line floors admit the older agent-manager ranges these checks pin
(chart_line_floors.line_floor_copy), so their feature floors are what the
render reads.
"""

import json
import os
import re
import subprocess
import sys
import tempfile

import yaml

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from apiserver import APIServer  # noqa: E402

from chart_line_floors import line_floor_copy

HELM = os.environ.get("HELM", "helm")
NEW = "agent-platform.giantswarm.io/organization"
OLD = "giantswarm.io/organization"
RELEASE_NS = "agent-platform"
ORG_NS = "agents-payments"
TENANT_NS = "org-acme"
PLAIN_NS = "team-a"
PUBLIC_NS = "public-agents"  # the platform public namespace (giantswarm/giantswarm#39639), no organization label
POOL = "kagent-default"
PERSON = "jose"
LISTENER = "http://agentgateway.agent-platform.svc.cluster.local:8081"
MAP_API = ["--api-versions", "admissionregistration.k8s.io/v1/MutatingAdmissionPolicy"]
# The proxy pods of muster's Gateway (ci/test-substrate-values.yaml's ingress.parentRefs), as
# Envoy Gateway labels them and agent-platform.route.envoyPeer selects them.
ENVOY_PEER = {"app.kubernetes.io/name": "envoy", "gateway.envoyproxy.io/owning-gateway-name": "giantswarm-default",
              "gateway.envoyproxy.io/owning-gateway-namespace": "envoy-gateway-system"}

API = None
results = []


def fail(msg):
    sys.exit(f"FAIL: {msg}")


def run(cmd):
    return subprocess.run(cmd, capture_output=True, text=True)


def docs(r):
    if r.returncode != 0:
        fail(f"the render failed:\n{r.stderr}")
    return [d for d in yaml.safe_load_all(r.stdout) if d]


def find(objs, kind, name):
    for d in objs:
        if d["kind"] == kind and d["metadata"]["name"] == name:
            return d
    return None


def refuses_key(stderr, key):
    """A values-schema refusal of an extra key, in Helm 3's and Helm 4's words."""
    low = stderr.lower()
    return "additional propert" in low and key in low and "not allowed" in low


def expect(cond, what):
    if not cond:
        fail(what)
    print("ok: ", what)


# ---- the meta chart ----------------------------------------------------------

def meta(chart, *extra):
    return run([HELM, "template", "t", chart, "-n", RELEASE_NS, "-f", f"{chart}/ci/ci-values.yaml",
                "--set", "kagent.fluxServiceAccountName=kagent-flux", "--set", "llmRouting.enabled=true", "--set", "global.domain=ci.example.com",
                *MAP_API, *extra])


SWITCH = ["--set", "agentPlatformOrganizations.enabled=true"]
ON = [*SWITCH, "--set", "agentPlatformOrganizations.fluxNamespace=flux-giantswarm", "--set", "agentPlatformOrganizations.fluxSource.name=giantswarm-config"]
# The muster floor of its list of namespace selectors
# (agent-platform.muster.namespaceSelectorsFloor, giantswarm/giantswarm#39882),
# as a release candidate holds it. The chart's default range is at it; BELOW
# is a range below it, which an installation may hold.
MUSTER_LIST = ["--set", "components.muster.versionRange=>=5.75.0-rc.1 <6.0.0-0"]
BELOW = ["--set", "components.muster.versionRange=>=5.71.0 <6.0.0"]
AWS = ["--set", "kagent.harness.snapshotLocation=", "--set", "kagent.harness.snapshotStore.crossplane.enabled=true",
       "--set", "kagent.harness.snapshotStore.crossplane.provider=aws", "--set", "kagent.harness.snapshotStore.crossplane.providerConfigRef=ci",
       "--set", "kagent.harness.snapshotStore.crossplane.region=eu-west-1",
       "--set", "kagent.harness.snapshotStore.crossplane.aws.bucketName=giantswarm-ci-substrate",
       "--set-string", "kagent.harness.snapshotStore.crossplane.aws.accountId=123456789012",
       "--set", "kagent.harness.snapshotStore.crossplane.aws.oidcProvider=irsa.ci.example.com"]


def release(objs, name):
    hr = find(objs, "HelmRelease", name)
    return hr["spec"] if hr else None


def check_meta(chart):
    off = docs(meta(chart))
    expect(release(off, "agent-platform-operator") is None, "off, no agent-platform-operator release renders")
    extensions = ((release(off, "agent-platform-connectivity")["values"].get("kagent") or {}).get("controller") or {}).get("extensionsConfig") or {}
    expect(extensions.get("namespaceSelector") == NEW, f"off, the extensions binary lists a person's agents over {NEW}")
    conn = release(off, "agent-platform-connectivity")["values"]
    expect("agent-platform-operator" not in conn["components"], "off, the connectivity roster carries no agent-platform-operator entry")

    crd = "organizations.security.giantswarm.io"
    expect(find(off, "CustomResourceDefinition", crd) is None, f"off by default, no {crd} CRD renders")
    with_crd = docs(meta(chart, "--set", "agentPlatformOrganizations.organizationCRD.enabled=true"))
    organization = find(with_crd, "CustomResourceDefinition", crd)
    expect(organization is not None and organization["spec"]["scope"] == "Cluster"
           and organization["metadata"].get("annotations", {}).get("helm.sh/resource-policy") == "keep",
           f"agentPlatformOrganizations.organizationCRD.enabled renders the cluster-scoped {crd} CRD with helm.sh/resource-policy: keep")
    expect([d for d in with_crd if d is not organization] == off,
           "agentPlatformOrganizations.organizationCRD.enabled changes nothing else of the render (no component release gets the switch)")

    on = docs(meta(chart, *ON))
    operator_peer = {"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": RELEASE_NS}}, "podSelector": {"matchLabels": {"app.kubernetes.io/name": "agent-platform-operator"}}}
    expect(operator_peer in release(on, "agent-platform-connectivity")["values"]["kagent"]["controller"]["networkPolicy"]["from"], "the connectivity release admits the operator to kagent through kagent.controller.networkPolicy.from even with platform policies disabled")
    expect(operator_peer not in release(off, "agent-platform-connectivity")["values"]["kagent"]["controller"]["networkPolicy"]["from"], "organizations off: kagent admits no operator")
    op = release(on, "agent-platform-operator")
    expect(op is not None, "on, the agent-platform-operator release renders")
    expect("crds" not in op.get("install", {}) and "crds" not in op.get("upgrade", {}),
           "the operator release applies no CRDs: the Organization CRD is not its chart's")
    expect([d["name"] for d in op.get("dependsOn", [])] == ["agent-platform-connectivity"], "the operator release waits for the connectivity release")
    expect(op["targetNamespace"] == release(on, "agent-platform-connectivity")["targetNamespace"],
           "the operator installs into the connectivity release's namespace, where the policies name its ServiceAccount")
    v = op["values"]
    expect(v["platformNamespace"] == "kagent", "the operator copies from the kagent namespace")
    expect(v["networkPolicy"] == {"flavor": "kubernetes", "names": ["substrate-workers-ingress", "substrate-workers-egress"]},
           f"the operator copies the workers' ingress and egress policies of the kubernetes flavor ({v['networkPolicy']})")
    expect(v["curated"] == {"enabled": True, "workerPool": POOL, "workerPoolApiVersion": "ate.dev/v1"}, "the curated copies are on, from the platform WorkerPool at ate.dev/v1")
    expect(v["snapshots"]["bucket"] == "ci-agent-snapshots", "the organizations' snapshots sit in the Harness snapshot bucket")
    expect(v["helmReleaseServiceAccount"] == "kagent-flux", "an organization's HelmReleases run as kagent.fluxServiceAccountName")
    e = v["erasure"]
    expect(e["fluxNamespace"] == "flux-giantswarm", "the erasure's Flux namespace is agentPlatformOrganizations.fluxNamespace")
    expect(v["kagent"] == {"target": "grpc://kagent-controller.kagent.svc:8083", "audience": "kagent"},
           "the operator reaches the kagent controller's API Service with kagent's machine audience")
    expect(set(e) == {"fluxNamespace"}, f"the operator reaches Substrate through kagent only: no erasure target ({sorted(e)})")
    hook = [d for d in docs(connectivity(f"{chart}/../agent-platform-connectivity")) if d["kind"] == "Job" and "substrate-bootstrap" in d["metadata"]["name"]]
    script = "\n".join(arg for d in hook for c in d["spec"]["template"]["spec"]["containers"] for arg in c.get("command", []) + c.get("args", []))
    expect(hook and 'trust_bundle "$pc_ns" service-dns-ca-pool servicedns.podcert.ate.dev/identity' in script,
           "the bootstrap hook publishes the ClusterTrustBundle of the signer of Substrate's serving certificates")
    conn_chart = f"{chart}/../agent-platform-connectivity"
    conn_docs = docs(connectivity(conn_chart))
    tenant_flux = find(conn_docs, "ClusterRole", "agent-platform-tenant-flux")
    expect(tenant_flux is not None,
           "on, the connectivity chart renders agent-platform-tenant-flux, which the operator binds")
    agent_releases = find(conn_docs, "Role", "kagent-flux-agent-releases")
    expect(agent_releases is not None and tenant_flux["rules"] == agent_releases["rules"],
           "agent-platform-tenant-flux holds exactly the rules of the kagent namespace's kagent-flux-agent-releases Role: an organization's agent releases install the same kinds (the EgressPolicy of kagent 2 included)")
    expect(find(docs(connectivity(conn_chart, "kubernetes", "--set", "components.agent-manager.enabled=true", "--set", "agent-manager.oauth.enabled=false")),
                "ClusterRole", "agent-platform-tenant-flux") is not None,
           "on with agent-manager on, the connectivity chart still renders agent-platform-tenant-flux: no other release takes it over")
    am = release(on, "agent-manager")["values"]
    expect({k: v for k, v in am["tenants"].items() if k != "connectors"} == {"enabled": True, "fluxNamespace": "flux-giantswarm"},
           "on, agent-manager serves the organization tools (tenants.enabled true) and, from its tenants.fluxNamespace floor, takes agentPlatformOrganizations.fluxNamespace")
    expect("devPortal" not in am, "no Dev Portal setting is derived")
    expect({k: v for k, v in release(off, "agent-manager")["values"]["tenants"].items() if k != "connectors"} == {"enabled": False},
           "off, agent-manager's tenants.enabled is false")
    for extra in ([], ["--set", "components.backstage.enabled=true"],
                  ["--set", "components.backstage.enabled=true", "--set", "backstage.hostname=portal.example.com"]):
        am = release(docs(meta(chart, *ON, *extra)), "agent-manager")["values"]
        expect("devPortal" not in am and not am.get("credentials", {}).get("uiURL"),
               "the portal does not implicitly configure credential UI routes")
    ui_url = "https://portal.example.com/credential-operations/{operation}"
    manager_commit = {"repository": "acme/management-clusters", "branch": "main",
                      "objectsPath": "organizations", "contentPrefix": "agent-platform/organizations"}
    am = release(docs(meta(chart, *ON, "--set", "components.agent-manager.versionRange=>=2.22.0-rc.3 <3.0.0",
                           "--set-literal", f"agent-manager.credentials.uiURL={ui_url}",
                           "--set", "agent-manager.githubTokenExchange.endpoint=https://muster.example.com/oauth/token",
                           "--set", "agent-manager.githubTokenExchange.clientID=agent-manager",
                           "--set-json", f"agent-manager.tenants.commit={json.dumps(manager_commit)}")), "agent-manager")["values"]
    expect(am.get("credentials", {}).get("uiURL") == ui_url,
           "the explicit client credential URL template travels unchanged")
    form_url = "https://portal.example.com/customize/models/credentials/test/{namespace}/{operation}"
    installation_forms = ["--set-literal", f"agent-manager.credentials.uiURL={form_url}",
                          "--set", "agent-manager.oauth.enabled=true",
                          "--set", "agent-manager.oauth.downstream.enabled=true",
                          "--set", "agentManager.route.enabled=true",
                          "--set", "agentManager.route.jwtAuthentication.enabled=true"]
    standalone = docs(meta(chart, *installation_forms))
    standalone_manager = release(standalone, "agent-manager")["values"]
    expect(standalone_manager["tenants"]["enabled"] is False
           and standalone_manager["credentials"] == {"uiURL": form_url},
           "off, the credential form travels unchanged and tenancy stays disabled")
    standalone_route = release(standalone, "agent-platform-connectivity")["values"]["agentManager"]["route"]
    expect(standalone_route["enabled"] is True and standalone_route["jwtAuthentication"]["enabled"] is True,
           "the protected manager route is independent of the organization switch")
    for template in ("https://portal.example.com/organizations/test/{parent}/{organization}/credentials/{operation}",
                     "https://portal.example.com/credentials/{operation}?ns=namespace",
                     "https://portal.example.com/x/{parent}/{organization}/{namespace}/{operation}",
                     "https://portal.example.com/x/{namespace}/{operation}{?organization}"):
        refused = meta(chart, *installation_forms, "--set-literal", f"agent-manager.credentials.uiURL={template}")
        expect(refused.returncode != 0 and "agent-manager.credentials.uiURL needs a {namespace} expression and no {parent} or {organization}" in refused.stderr,
               f"off, a credential form without {{namespace}} or with an organization variable is refused ({template})")
    for range_ in (">=3.0.0 <4.0.0", ">=3.1.0-rc.10 <4.0.0-0"):
        refused = meta(chart, *installation_forms, "--set", f"components.agent-manager.versionRange={range_}")
        expect(refused.returncode != 0 and "agent-manager.credentials.uiURL without agentPlatformOrganizations.enabled needs components.agent-manager.versionRange with a floor of 3.1.0-rc.11" in refused.stderr,
               f"off, a credential form needs agent-manager 3.1.0-rc.11 or later ({range_})")
    r = meta(chart, *installation_forms, "--set", "components.agent-manager.versionRange=>=3.1.0-rc.11 <4.0.0-0")
    expect(r.returncode == 0, "off, a credential form renders with the agent-manager 3.1.0-rc.11 floor")
    platform_commit = {**manager_commit, "platformModelsPath": "platform-models"}
    for range_, ok in ((">=3.0.0 <4.0.0", False), (">=3.1.0 <4.0.0", True)):
        r = meta(chart, *ON, "--set", f"components.agent-manager.versionRange={range_}",
                 "--set-json", f"agent-manager.tenants.commit={json.dumps(platform_commit)}")
        if ok:
            expect(r.returncode == 0, f"tenants.commit.platformModelsPath renders with {range_}")
        else:
            expect(r.returncode != 0 and "agent-manager.tenants.commit.platformModelsPath needs components.agent-manager.versionRange with a floor of 3.1.0-rc.11" in r.stderr,
                   f"tenants.commit.platformModelsPath is refused with {range_}")
    for template in ("https://portal.example.com/c/{operation}{?namespace}", "https://portal.example.com/c{/namespace,operation}"):
        r = meta(chart, *installation_forms, "--set-literal", f"agent-manager.credentials.uiURL={template}")
        expect(r.returncode == 0, f"off, a credential form naming namespace in another RFC 6570 expression renders ({template})")
    organization_only = "https://portal.example.com/organizations/test/{organization}/credentials/{operation}"
    r = meta(chart, *ON, "--set-literal", f"agent-manager.credentials.uiURL={organization_only}")
    expect(r.returncode == 0, "on, an organization-only credential form without {namespace} renders")
    for template in ("https://portal.example.com/organizations/test/{parent}/{organization}/credentials/{operation}",
                     "https://portal.example.com/x/{namespace}/{operation}{?parent}"):
        refused = meta(chart, *ON, *installation_forms, "--set-literal", f"agent-manager.credentials.uiURL={template}")
        expect(refused.returncode != 0 and "agent-manager.credentials.uiURL must not have a {parent} expression with agentPlatformOrganizations.enabled: use {organization} or {namespace}" in refused.stderr,
               f"on, a credential form with {{parent}} is refused, naming {{organization}} and {{namespace}} ({template})")
    for range_ in (">=3.0.0 <4.0.0", "3.0.0", ">=3.1.0-rc.10 <4.0.0-0"):
        refused = meta(chart, *ON, *installation_forms, "--set", f"components.agent-manager.versionRange={range_}")
        expect(refused.returncode != 0 and "agent-manager.credentials.uiURL with a {namespace} expression needs components.agent-manager.versionRange with a floor of 3.1.0-rc.11" in refused.stderr,
               f"on, a credential form naming {{namespace}} needs agent-manager 3.1.0-rc.11 or later ({range_})")
    r = meta(chart, *ON, *installation_forms)
    expect(r.returncode == 0, "on, a credential form naming {namespace} renders with the default range")
    r = meta(chart, *ON, "--set", "components.agent-manager.versionRange=>=3.0.0 <4.0.0",
             "--set-literal", f"agent-manager.credentials.uiURL={organization_only}")
    expect(r.returncode == 0, "on, an organization-only credential form keeps any agent-manager floor")
    for switch, template in (([], "https://portal.example.com/c/{namespace}/{operation}{#namespace}"),
                             ([], "https://portal.example.com/c/{namespace}/{operation}#form"),
                             (ON, "https://portal.example.com/organizations/test/{organization}/credentials/{operation}{#x}")):
        refused = meta(chart, *switch, *installation_forms, "--set-literal", f"agent-manager.credentials.uiURL={template}")
        expect(refused.returncode != 0 and "agent-manager.credentials.uiURL must not contain #" in refused.stderr,
               f"a credential form with a fragment is refused ({template})")
    for setting in ("agent-manager.oauth.enabled", "agent-manager.oauth.downstream.enabled"):
        refused = meta(chart, *installation_forms, "--set", f"{setting}=false")
        expect(refused.returncode != 0 and "agent-manager.credentials.uiURL needs agent-manager.oauth.enabled" in refused.stderr,
               f"off, the credential form requires {setting}")
    expect(am.get("githubTokenExchange", {}).get("clientID") == "agent-manager",
           "the configured confidential broker client travels unchanged")
    exchange = {"tokenEndpoint": "https://muster.example.com/oauth/token", "audience": "agent-manager",
                "existingSecret": "agent-manager-github-broker"}
    next_manager = docs(meta(chart, *ON, "--set", "components.agent-manager.versionRange=>=3.0.0 <4.0.0",
                             "--set", "agent-manager.github.enabled=true",
                             "--set-json", f"agent-manager.github.tokenExchange={json.dumps(exchange)}"))
    next_values = release(next_manager, "agent-manager")["values"]
    expect(next_values.get("github", {}).get("tokenExchange") == exchange
           and next_values["github"].get("enabled") is True and "githubTokenExchange" not in next_values,
           "the 3.x manager receives the on-demand grant configuration without the removed top-level key")
    expect({k: v for k, v in am["tenants"].items() if k != "connectors"} == {"enabled": True, "commit": manager_commit},
           "organization GitOps configuration reaches the manager beside the derived organization switch")
    expect(v["commitMode"] == {"sourceRef": {"kind": "GitRepository", "name": "giantswarm-config"},
                               "path": "./agent-platform/organizations/{name}", "decryptionSecret": "sops-keys"},
           f"with fluxNamespace, the operator's commit mode follows fluxSource, fluxPathPrefix and fluxDecryptionSecret ({v.get('commitMode')})")
    own_cm = release(docs(meta(chart, *ON, "--set", "agent-platform-operator.commitMode.interval=5m",
                               "--set", "agent-platform-operator.commitMode.installationKustomization.name=agent-platform",
                               "--set", "agentPlatformOrganizations.fluxSource.kind=OCIRepository",
                               "--set", "agentPlatformOrganizations.fluxPathPrefix=./orgs/",
                               "--set", "agentPlatformOrganizations.fluxDecryptionSecret=")), "agent-platform-operator")["values"]["commitMode"]
    expect(own_cm.get("interval") == "5m" and own_cm.get("installationKustomization", {}).get("name") == "agent-platform"
           and own_cm["sourceRef"] == {"kind": "OCIRepository", "name": "giantswarm-config"}
           and own_cm["path"] == "./orgs/{name}" and own_cm["decryptionSecret"] == "",
           f"an own commitMode.interval and installationKustomization travel beside the derived source, path and key ({own_cm})")
    no_flux = release(docs(meta(chart, *SWITCH)), "agent-platform-operator")["values"]
    expect("commitMode" not in no_flux or not no_flux["commitMode"].get("sourceRef", {}).get("name"),
           "without fluxNamespace the operator gets no commit mode")
    org_selector = {"matchExpressions": [{"key": NEW, "operator": "Exists"}]}
    muster = release(docs(meta(chart, *ON, *BELOW)), "muster")["values"]["muster"]
    expect(muster.get("mcpServerNamespaceSelector") == org_selector,
           f"on below muster 5.75.0-rc.1, muster serves the MCPServers of the namespaces labelled {NEW} (mcpServerNamespaceSelector)")
    expect("mcpServerNamespaceSelector" not in release(off, "muster")["values"].get("muster", {}),
           "off, muster gets no namespace selector and serves its own namespace only")
    own = {"matchLabels": {"team": "a"}}
    muster = release(docs(meta(chart, "--set-json", f"muster.muster.mcpServerNamespaceSelector={json.dumps(own)}")), "muster")["values"]["muster"]
    expect(muster.get("mcpServerNamespaceSelector") == own, "off, an own muster namespace selector travels unchanged")
    muster = release(docs(meta(chart, *ON, *BELOW, "--set-json", f"muster.muster.mcpServerNamespaceSelector={json.dumps(org_selector)}")), "muster")["values"]["muster"]
    expect(muster.get("mcpServerNamespaceSelector") == org_selector,
           "on below muster 5.75.0-rc.1, an own muster namespace selector equal to the derived one is a no-op")
    # From muster 5.75.0-rc.1 (giantswarm/giantswarm#39882) muster takes a list
    # of selectors and serves public-agents by its name beside the organizations;
    # the list replaces the single key, which muster refuses beside it.
    org_list = [org_selector, {"matchLabels": {"kubernetes.io/metadata.name": PUBLIC_NS}}]
    for what, extra in (("the default muster range", []),
                        ("muster >=5.75.0-rc.1 <6.0.0-0", MUSTER_LIST),
                        ("muster >=5.75.0 <6.0.0 with gitops.prereleases",
                         ["--set", "components.muster.versionRange=>=5.75.0 <6.0.0", "--set", "gitops.prereleases=true"]),
                        ("an own list equal to the derived one", [*MUSTER_LIST, "--set-json", f"muster.muster.mcpServerNamespaceSelectors={json.dumps(org_list)}"])):
        muster = release(docs(meta(chart, *ON, *extra)), "muster")["values"]["muster"]
        expect((muster.get("mcpServerNamespaceSelector"), muster.get("mcpServerNamespaceSelectors")) == (None, org_list),
               f"on with {what}, muster serves the organization namespaces and {PUBLIC_NS} by mcpServerNamespaceSelectors, without the single selector")
    muster = release(docs(meta(chart, "--set-json", f"muster.muster.mcpServerNamespaceSelectors={json.dumps([own])}")), "muster")["values"]["muster"]
    expect((muster.get("mcpServerNamespaceSelector"), muster.get("mcpServerNamespaceSelectors")) == (None, [own]),
           "off, an own muster list of namespace selectors travels unchanged")
    extensions = ((release(on, "agent-platform-connectivity")["values"].get("kagent") or {}).get("controller") or {}).get("extensionsConfig") or {}
    expect(extensions.get("namespaceSelector") == NEW,
           f"the extensions binary lists a person's agents over {NEW}")
    grants = release(on, "substrate")["values"]["credentialProvider"]["namespacePolicies"]
    sel = {"matchExpressions": [{"key": NEW, "operator": "Exists"}]}
    expect({"ownNamespaceSelector": sel} in grants and any(g.get("atespace") == "ate-golden" and g.get("allowedNamespaceSelector") == sel for g in grants),
           "Substrate's credential provider reads each organization namespace for its own atespace and ate-golden's, by the new label")
    conn = release(on, "agent-platform-connectivity")["values"]
    expect(conn["components"].get("agent-platform-operator") == {"enabled": True} and "agent-platform-operator" not in conn,
           "the connectivity release sees the operator in the roster, never its values block")

    expect(meta(chart, *ON, "--set", "components.substrate.targetNamespace=ate-system").returncode == 0,
           "on with components.substrate.targetNamespace ate-system, the render succeeds")
    off_moved = meta(chart, "--set", "components.substrate.targetNamespace=ate-x")
    expect(off_moved.returncode == 0, f"off, another components.substrate.targetNamespace is not refused by the organizations check:\n{off_moved.stderr}")

    moved = docs(meta(chart, *ON, "--set", "components.agent-platform-connectivity.targetNamespace=apo"))
    expect(release(moved, "agent-platform-operator")["targetNamespace"] == "apo",
           "with the connectivity release in another namespace, the operator installs there too")

    aws = docs(meta(chart, *ON, *AWS))
    rustfs = docs(meta(chart, *ON, "--set", "substrate.rustfs.enabled=true", "--set", "substrate.rustfs.accessKey=proof-access", "--set", "substrate.rustfs.secretKey=proof-secret"))
    snapshots = release(rustfs, "agent-platform-operator")["values"]["snapshots"]
    expect(snapshots == {"bucket": "ci-agent-snapshots", "endpoint": "http://rustfs.ate-system.svc:9000", "usePathStyle": True, "region": "us-east-1", "credentials": {"existingSecret": "substrate-rustfs-operator"}}, "RustFS endpoint, path addressing, region and credential reference follow the configured store")
    capz = docs(meta(chart, "-f", f"{chart}/../agent-platform-connectivity/ci/test-substrate-store-capz-values.yaml", *ON, "--set", "kagent.harness.snapshotLocation=", "--set", "muster.muster.oauth.server.enabled=true", "--set", "muster.muster.oauth.server.provider=dex"))
    snapshots = release(capz, "agent-platform-operator")["values"]["snapshots"]
    expect(snapshots["endpoint"] == f"http://substrate-s3proxy.{RELEASE_NS}.svc:80" and snapshots["usePathStyle"] is True and snapshots["region"] == "us-east-1" and snapshots["credentials"] == {"existingSecret": "substrate-s3proxy"}, "Azure s3proxy forwards endpoint, path addressing and Secret reference")
    relocated_capz = docs(meta(chart, "-f", f"{chart}/../agent-platform-connectivity/ci/test-substrate-store-capz-values.yaml", *ON, "--set", "kagent.harness.snapshotLocation=", "--set", "muster.muster.oauth.server.enabled=true", "--set", "muster.muster.oauth.server.provider=dex", "--set", "components.agent-platform-connectivity.targetNamespace=apo"))
    expect(release(relocated_capz, "agent-platform-operator")["values"]["snapshots"]["endpoint"] == "http://substrate-s3proxy.apo.svc:80", "s3proxy endpoint follows the connectivity namespace")
    arn = release(aws, "agent-platform-operator")["values"]["serviceAccount"]["annotations"]["eks.amazonaws.com/role-arn"]
    # The connectivity chart, with the operator's names this meta render derives onto it.
    derived = release(aws, "agent-platform-connectivity")["values"]["agentPlatformOrganizations"]["operator"]
    roles = [d for d in docs(run([HELM, "template", "t", f"{chart}/../agent-platform-connectivity", "-n", RELEASE_NS, "-f",
                                  f"{chart}/../agent-platform-connectivity/ci/test-substrate-store-aws-values.yaml",
                                  "--set", "agentPlatformOrganizations.enabled=true", "--set", "kagent.fluxServiceAccountName=kagent-flux",
                                  "--set", "global.domain=ci.example.com", "--set", "llmRouting.enabled=true", *MAP_API,
                                  "-f", f"{chart}/../agent-platform-connectivity/ci/test-llm-routing-values.yaml",
                                  "--set-json", f"agentPlatformOrganizations.operator={json.dumps(derived)}"]))
             if d["kind"] == "Role" and d["apiVersion"].startswith("iam.aws")]
    role_names = {d["metadata"]["name"] for d in roles}
    expect(arn.split("/")[-1] in role_names and arn.startswith("arn:aws:iam::123456789012:role/"),
           f"with the AWS store the operator's ServiceAccount names the IAM role the connectivity chart renders ({arn}; {sorted(role_names)})")
    expect(release(aws, "agent-platform-operator")["values"]["snapshots"] == {"bucket": "giantswarm-ci-substrate", "region": "eu-west-1"},
           "with the AWS store the operator gets the bucket and its region")

    r = meta(chart, "--set", "tenants.organizations.enabled=true")
    expect(r.returncode != 0 and refuses_key(r.stderr, "organizations"),
           "tenants.organizations is refused by the meta chart, naming the key: the tenants mode is gone")
    r = run([HELM, "template", "t", f"{chart}/../agent-platform-connectivity", "--set", "tenants.organizations.enabled=true"])
    expect(r.returncode != 0 and refuses_key(r.stderr, "organizations"),
           "tenants.organizations is refused by the connectivity chart, naming the key")
    r = meta(chart, "--set", "agent-manager.tenants.enabled=true")
    expect(r.returncode != 0 and "agent-manager.tenants.enabled (true) differs from agentPlatformOrganizations.enabled (false)" in r.stderr,
           "off with an own agent-manager.tenants.enabled true, the render fails naming the switch")
    r = meta(chart, "--set", "agent-manager.tenants.organizations.enabled=true")
    expect(r.returncode != 0 and "agent-manager.tenants.organizations is unsupported" in r.stderr,
           "an unsupported agent-manager.tenants key fails the render naming it")
    r = meta(chart, "--set", "components.agent-manager.versionRange=>=2.19.0 <3.0.0",
             "--set", "agent-manager.tenants.commit.repository=acme/management-clusters")
    expect(r.returncode != 0 and "agent-manager.tenants.commit needs" in r.stderr,
           "organization GitOps configuration on an older manager fails the render naming its floor")
    for what, extra, needle in (
            ("credential UI on an older manager", ["--set", "components.agent-manager.versionRange=>=2.20.0 <3.0.0",
                                                   "--set-literal", "agent-manager.credentials.uiURL=https://portal.example.com/{operation}"],
             "agent-manager credential operations and GitHub token exchange need"),
            ("token exchange on an older manager", ["--set", "components.agent-manager.versionRange=>=2.20.0 <3.0.0",
                                                    "--set", "agent-manager.github.tokenExchange.tokenEndpoint=https://muster.example.com/oauth/token"],
             "agent-manager.github.tokenExchange needs components.agent-manager.versionRange"),
            ("the former token exchange on an older manager", ["--set", "components.agent-manager.versionRange=>=2.20.0 <3.0.0",
                                                               "--set", "agent-manager.githubTokenExchange.endpoint=https://muster.example.com/oauth/token"],
             "agent-manager credential operations and GitHub token exchange need"),
            ("token exchange before its schema", ["--set", "components.agent-manager.versionRange=>=3.0.0-rc.9 <4.0.0-0",
                                                  "--set", "agent-manager.github.tokenExchange.tokenEndpoint=https://muster.example.com/oauth/token"],
             "agent-manager.github.tokenExchange needs components.agent-manager.versionRange"),
            # The three muster ranges below sit below the agent approval
            # floor: the 4.x line refuses muster first.
            ("token exchange before provider App grant release", ["--set", "components.muster.versionRange=>=5.62.0 <6.0.0",
                                                                  "--set", "agent-manager.github.tokenExchange.tokenEndpoint=https://muster.example.com/oauth/token"],
             "moves the agents to agent chart 3.x or later, but components.muster.versionRange"),
            ("token exchange before the released broker", ["--set", "components.muster.versionRange=>=5.63.0-rc.1 <6.0.0-0",
                                                           "--set", "agent-manager.github.tokenExchange.tokenEndpoint=https://muster.example.com/oauth/token"],
             "moves the agents to agent chart 3.x or later, but components.muster.versionRange"),
            ("token exchange before Basic credential decoding", ["--set", "components.muster.versionRange=>=5.63.1 <6.0.0",
                                                                  "--set", "agent-manager.github.tokenExchange.tokenEndpoint=https://muster.example.com/oauth/token"],
             "moves the agents to agent chart 3.x or later, but components.muster.versionRange"),
            ("operation metadata on an older manager", ["--set", "components.agent-manager.versionRange=>=2.20.0 <3.0.0",
                                                        "--set", "agent-manager.credentials.operationsNamespace=credential-operations"],
             "agent-manager credential operations and GitHub token exchange need"),
            ("components.agent-platform-operator.enabled false", ["--set", "components.agent-platform-operator.enabled=false"],
             "components.agent-platform-operator.enabled is false but agentPlatformOrganizations.enabled is true"),
            ("another targetNamespace", ["--set", "components.agent-platform-operator.targetNamespace=elsewhere"],
             "components.agent-platform-operator.targetNamespace (elsewhere) differs"),
            ("Substrate outside ate-system", ["--set", "components.substrate.targetNamespace=ate-x"],
             "components.substrate.targetNamespace: Agent Substrate installs into ate-x, not ate-system"),
            ("an empty Substrate namespace", ["--set", "components.substrate.targetNamespace="],
             f"components.substrate.targetNamespace: Agent Substrate installs into {RELEASE_NS}, not ate-system"),
            ("no Substrate namespace", ["--set", "components.substrate.targetNamespace=null"],
             f"components.substrate.targetNamespace: Agent Substrate installs into {RELEASE_NS}, not ate-system"),
            ("Substrate in the kagent namespace", ["--set", "components.substrate.inKagentNamespace=true"],
             "components.substrate.targetNamespace: Agent Substrate installs into kagent, not ate-system"),
            ("an agent-manager floor below 2.20.0", ["--set", "components.agent-manager.versionRange=>=2.19.0 <3.0.0"],
             "agentPlatformOrganizations.enabled needs agent-manager 2.20.0 or later: components.agent-manager.versionRange (>=2.19.0 <3.0.0)"),
            ("an own agent-manager.tenants.enabled false", ["--set", "agent-manager.tenants.enabled=false"],
             "agent-manager.tenants.enabled (false) differs from agentPlatformOrganizations.enabled (true)"),
            ("agent-manager's downstream OAuth off", ["--set", "agent-manager.oauth.downstream.enabled=false"],
             "needs agent-manager.oauth.enabled and agent-manager.oauth.downstream.enabled"),
            ("an unsupported devPortal block",
             ["--set", "components.backstage.enabled=true", "--set", "agent-manager.devPortal.url=https://other.example.com"],
             "agent-manager.devPortal is unsupported"),
            ("an own commit mode path that differs", ["--set", "agent-platform-operator.commitMode.path=./elsewhere/{name}"],
             "agent-platform-operator.commitMode.path (\"./elsewhere/{name}\") differs from what the chart derives"),
            ("an own commit mode source that differs", ["--set", "agent-platform-operator.commitMode.sourceRef.name=other"],
             "agent-platform-operator.commitMode.sourceRef.name (\"other\") differs from what the chart derives"),
            ("fluxNamespace without fluxSource.name", ["--set", "agentPlatformOrganizations.fluxSource.name="],
             "agentPlatformOrganizations.fluxSource.name is required with fluxNamespace"),
            ("an own derived operator value", ["--set", "agent-platform-operator.platformNamespace=other"],
             "agent-platform-operator.platformNamespace (\"other\") differs from what the chart derives"),
            # Below the agent approval floor the 4.x line refuses muster first.
            ("a muster floor below 5.58.0", ["--set", "components.muster.versionRange=>=5.57.0 <6.0.0"],
             "moves the agents to agent chart 3.x or later, but components.muster.versionRange"),
            # Organization admins and the organizations' Flux role write
            # connectors only behind muster's outbound guard (giantswarm/giantswarm#39603).
            ("a muster floor below 5.68.0-rc.1", ["--set", "components.muster.versionRange=5.67.0-rc.61"],
             "agentPlatformOrganizations.enabled needs muster 5.68.0-rc.1 or later, which guards its calls to an organization's connectors"),
            ("an own muster namespace selector that differs", [*BELOW, "--set-json", 'muster.muster.mcpServerNamespaceSelector={"matchLabels":{"team":"a"}}'],
             "muster.muster.mcpServerNamespaceSelector ({\"matchLabels\":{\"team\":\"a\"}}) differs from the one agentPlatformOrganizations.enabled derives"),
            # From the muster floor of its list, any own single selector would
            # reach muster beside the derived list (mergeOverwrite keeps it).
            ("an own muster namespace selector at the muster floor of its list",
             [*MUSTER_LIST, "--set-json", f'muster.muster.mcpServerNamespaceSelector={{"matchExpressions":[{{"key":"{NEW}","operator":"Exists"}}]}}'],
             "is set, but from muster 5.75.0-rc.1 agentPlatformOrganizations.enabled derives muster's list muster.mcpServerNamespaceSelectors"),
            ("an own muster list of namespace selectors that differs",
             [*MUSTER_LIST, "--set-json", 'muster.muster.mcpServerNamespaceSelectors=[{"matchLabels":{"team":"a"}}]'],
             "muster.muster.mcpServerNamespaceSelectors ([{\"matchLabels\":{\"team\":\"a\"}}]) differs from the list agentPlatformOrganizations.enabled derives"),
            ("an own muster list of namespace selectors below the muster floor of the list",
             [*BELOW, "--set-json", 'muster.muster.mcpServerNamespaceSelectors=[{"matchLabels":{"team":"a"}}]'],
             "agentPlatformOrganizations.enabled derives the single muster.mcpServerNamespaceSelector, and muster refuses both"),
            # An empty list too: muster's chart below that floor refuses the key itself.
            ("an own empty muster list of namespace selectors below the muster floor of the list",
             [*BELOW, "--set-json", "muster.muster.mcpServerNamespaceSelectors=[]"],
             "muster.muster.mcpServerNamespaceSelectors ([]) is set, but below muster 5.75.0-rc.1"),
            ("muster's OAuth server off", ["--set", "muster.muster.oauth.server.enabled=false"],
             "needs muster.muster.oauth.server.enabled with the provider dex"),
            ("no MCP-server viewers", ["--set-json", "tenants.platform.users=[]"], "needs muster's MCP-server viewers, musterMcpServerViewers"),
            ("an empty musterMcpServerViewers", ["--set-json", "musterMcpServerViewers=[]"],
             "needs muster's MCP-server viewers, musterMcpServerViewers"),
            ("llmRouting off", ["--set", "llmRouting.enabled=false"], "needs llmRouting.enabled"),
            ("no API hostname", ["--set", "global.domain="], "needs the installation's Kubernetes API hostnames"),
            ("an own kagent namespaceSelector", ["--set", f"kagent.controller.authorization.namespaceSelector={OLD}"],
             "kagent.controller.authorization.namespaceSelector (giantswarm.io/organization) differs")):
        r = meta(chart, *ON, *extra)
        expect(r.returncode != 0 and needle in r.stderr, f"on with {what}, the render fails naming it")
    viewers = docs(meta(chart, *ON, "--set-json", "tenants.platform.users=[]", "--set-json", "tenants.platform.editors=[]", "--set-json",
                        'musterMcpServerViewers=[{"apiGroup":"rbac.authorization.k8s.io","kind":"Group","name":"acme:everyone"}]'))
    expect(release(viewers, "agent-platform-connectivity")["values"]["musterMcpServerViewers"][0]["name"] == "acme:everyone",
           "on with tenants.platform's lists empty and musterMcpServerViewers set, the render succeeds and hands the viewers to the connectivity release")
    r = meta(chart, *SWITCH, "--set", "agent-platform-operator.commitMode.sourceRef.name=flux")
    expect(r.returncode != 0 and "agent-platform-operator.commitMode.sourceRef.name is set but agentPlatformOrganizations.fluxNamespace is not" in r.stderr,
           "on without fluxNamespace, an own commit mode source fails the render naming fluxNamespace")
    r = meta(chart, "--set", "components.agent-platform-operator.enabled=true")
    expect(r.returncode != 0 and "components.agent-platform-operator.enabled is true but agentPlatformOrganizations.enabled is false" in r.stderr,
           "off with components.agent-platform-operator.enabled true, the render fails naming it")


# ---- the connectivity chart ---------------------------------------------------

OPERATOR_VALUES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixtures", "organizations-operator-values.yaml")


def connectivity(chart, flavor="kubernetes", *extra):
    # The operator's names (OPERATOR_VALUES) are what the meta chart derives onto this release.
    return run([HELM, "template", "t", chart, "-n", RELEASE_NS, "-f", f"{chart}/ci/test-substrate-values.yaml",
                "-f", f"{chart}/ci/test-llm-routing-values.yaml", "-f", OPERATOR_VALUES, "--set", "agentPlatformOrganizations.enabled=true",
                "--set", "kagent.fluxServiceAccountName=kagent-flux", "--set", "global.domain=ci.example.com",
                "--set", "kagent.namespaceOverride=kagent", "--set", f"networkPolicy.flavor={flavor}",
                "--api-versions", "kyverno.io/v2/PolicyException", *MAP_API, *extra])


def check_broker_egress(chart):
    flags = ["--set", "components.agent-manager.enabled=true", "--set", "agent-manager.oauth.enabled=true",
             "--set", "global.identity.issuerUrl=https://dex.ci.example.com",
             "--set", "global.identity.clientId=muster", "--set", "global.identity.existingSecret=platform-oauth"]
    cases = [("https://broker.example.com/oauth/token", "broker.example.com", "", 443),
             ("https://BROKER.example.com./oauth/token", "broker.example.com", "", 443),
             ("https://broker.example.com:8443/oauth/token", "broker.example.com", "", 8443),
             ("https://198.51.100.7:8443/token", "", "198.51.100.7/32", 8443),
             ("https://[2001:db8::7]:8443/token", "", "2001:db8::7/128", 8443)]
    for flavor in ("cilium", "kubernetes"):
        kind = "CiliumNetworkPolicy" if flavor == "cilium" else "NetworkPolicy"
        for endpoint, host, cidr, port in cases:
            for key in ("agent-manager.github.tokenExchange.tokenEndpoint", "agent-manager.githubTokenExchange.endpoint"):
                rendered = docs(connectivity(chart, flavor, *flags, "--set", f"{key}={endpoint}"))
                policy = find(rendered, kind, "agent-platform-connectivity-agent-manager-egress")
                expect(policy is not None, f"{flavor}: the manager's egress policy is rendered")
                if flavor == "cilium":
                    target = {"toCIDR": [cidr]} if cidr else {"toFQDNs": [{"matchName": host}]}
                    target["toPorts"] = [{"ports": [{"port": str(port), "protocol": "TCP"}]}]
                    expect(target in policy["spec"]["egress"], f"{flavor}: the broker origin {endpoint} ({key}) has an explicit rule")
                else:
                    rules = [rule for rule in policy["spec"]["egress"] if rule.get("ports") == [{"port": port, "protocol": "TCP"}]]
                    expect(any(any(peer.get("ipBlock", {}).get("cidr") == (cidr or "0.0.0.0/0") for peer in rule.get("to", [])) for rule in rules),
                           f"{flavor}: the broker address class and HTTPS port are admitted for {endpoint} ({key})")
        for extra in ([], ["--set", "agent-manager.githubTokenExchange.endpoint=https://broker.example.com:8443/token",
                          "--set", "agent-manager.oauth.enabled=false"]):
            policy = find(docs(connectivity(chart, flavor, *flags, *extra)), kind, "agent-platform-connectivity-agent-manager-egress")
            ports = [port["port"] for rule in policy["spec"]["egress"] for port in rule.get("ports", [])]
            ports += [port["port"] for rule in policy["spec"]["egress"] for entry in rule.get("toPorts", []) for port in entry.get("ports", [])]
            expect(8443 not in ports and "8443" not in ports, f"{flavor}: no broker port while it is unconfigured or OAuth is off")
    for flavor in ("cilium", "kubernetes"):
        r = connectivity(chart, flavor, *flags, "--set", "agent-manager.github.tokenExchange.tokenEndpoint=https://muster.agent-platform.svc.cluster.local/oauth/token")
        expect(r.returncode != 0 and "agent-manager.github.tokenExchange.tokenEndpoint (https://muster.agent-platform.svc.cluster.local/oauth/token) names an in-cluster Service" in r.stderr,
               f"{flavor}: an in-cluster broker Service fails the render naming the endpoint")
        r = connectivity(chart, flavor, *flags, "--set", "agent-manager.githubTokenExchange.endpoint=https://muster.agent-platform.svc.cluster.local/oauth/token")
        expect(r.returncode != 0 and "agent-manager.githubTokenExchange.endpoint (https://muster.agent-platform.svc.cluster.local/oauth/token) names an in-cluster Service" in r.stderr,
               f"{flavor}: an in-cluster broker Service under the former key fails the render naming it")
        for endpoint in ("https://muster/oauth/token", "https://muster.agent-platform:8443/oauth/token"):
            r = connectivity(chart, flavor, *flags, "--set", f"agent-manager.githubTokenExchange.endpoint={endpoint}")
            expect(r.returncode != 0 and f"agent-manager.githubTokenExchange.endpoint ({endpoint}) names a host of fewer than three labels" in r.stderr,
                   f"{flavor}: a broker host of fewer than three labels ({endpoint}) fails the render naming the endpoint")
    private = docs(connectivity(chart, "kubernetes", *flags,
                                "--set", "agent-manager.githubTokenExchange.endpoint=https://broker.example.com:8443/token",
                                "--set", "agentManager.networkPolicy.egress.cidrs[0]=10.30.0.0/16",
                                "--set", "networkPolicy.additionalEgressCIDRs[0]=10.20.0.0/16"))
    policy = find(private, "NetworkPolicy", "agent-platform-connectivity-agent-manager-egress")
    peers = [peer.get("ipBlock", {}).get("cidr") for rule in policy["spec"]["egress"]
             if rule.get("ports") == [{"port": 8443, "protocol": "TCP"}] for peer in rule.get("to", [])]
    expect("10.30.0.0/16" in peers and "10.20.0.0/16" in peers,
           "kubernetes: private broker ranges follow both existing CIDR inputs on the broker's port")


def check_default(chart):
    objs = docs(run([HELM, "template", "t", chart, "-n", RELEASE_NS, "-f", f"{chart}/ci/test-llm-routing-values.yaml"]))
    keys = {e["key"] for d in objs if d["kind"] == "ValidatingAdmissionPolicy" and d["metadata"]["name"].startswith("agent-platform-tenant-")
            for e in d["spec"]["matchConstraints"]["namespaceSelector"].get("matchExpressions", [])}
    expect(NEW in keys and OLD not in keys,
           f"with the switch off, the organizations' egress and credential policies select {NEW}, never {OLD}")
    expect(find(objs, "ClusterRole", "agent-platform-tenant-flux") is not None,
           "with the switch off and kagent on, the connectivity chart renders agent-platform-tenant-flux")
    objs = docs(run([HELM, "template", "t", chart, "-n", RELEASE_NS, "-f", f"{chart}/ci/test-llm-routing-values.yaml",
                     "--set", "components.agent-manager.enabled=true", "--set", "agent-manager.oauth.enabled=false"]))
    expect(find(objs, "ClusterRole", "agent-platform-tenant-flux") is not None,
           "with the switch off and agent-manager on, the connectivity chart renders agent-platform-tenant-flux")


def check_egress(chart):
    for flavor in ("cilium", "kubernetes"):
        objs = docs(connectivity(chart, flavor))
        for d in objs:
            if d["kind"] == "CiliumNetworkPolicy" and d["spec"].get("endpointSelector", {}).get("matchLabels", {}).get("app") == "atenet-egress":
                for rule in d["spec"].get("egress", []):
                    if "kube-apiserver" in rule.get("toEntities", []):
                        fail(f"{d['metadata']['name']} keeps a kube-apiserver egress rule")
                    if "cluster" in rule.get("toEntities", []) and any(p.get("port") in ("443", "10443") for tp in rule.get("toPorts", []) for p in tp["ports"]):
                        fail(f"{d['metadata']['name']} reaches the cluster entity on 443/10443: {rule}")
    objs = docs(connectivity(chart, "cilium"))
    gw = find(objs, "CiliumNetworkPolicy", "substrate-atenet-egress")
    edge = [r for r in gw["spec"]["egress"] if any(p["port"] == "10443" for tp in r.get("toPorts", []) for p in tp["ports"])]
    expect(len(edge) == 1 and edge[0]["toEndpoints"] == [{"matchLabels": {**ENVOY_PEER, "io.kubernetes.pod.namespace": "envoy-gateway-system"}}],
           "the egress gateway reaches in-cluster 443/10443 only at the Envoy pods of muster's Gateway, and no kube-apiserver")
    own = docs(connectivity(chart, "cilium", "--set", "gatewayApi.gateway.create=true", "--set", "gatewayApi.gateway.tls.secretName=wildcard",
                            "--set", "ingress.parentRefs=null", "--set", "global.gatewayApi.parentRefs=null"))
    edge = [r for r in find(own, "CiliumNetworkPolicy", "substrate-atenet-egress")["spec"]["egress"]
            if any(p["port"] == "10443" for tp in r.get("toPorts", []) for p in tp["ports"])]
    expect(len(edge) == 1 and edge[0]["toEndpoints"] == [{"matchLabels": {"gateway.networking.k8s.io/gateway-name": "agentgateway",
                                                                            "io.kubernetes.pod.namespace": RELEASE_NS}}],
           "with the chart-owned edge, the egress gateway reaches the agentgateway data plane pods instead")
    k8s = docs(connectivity(chart, "kubernetes"))
    for name in ("substrate-atenet-egress-egress", "substrate-workers-egress"):
        np = find(k8s, "NetworkPolicy", name)
        expect(np is not None and np["spec"]["policyTypes"] == ["Egress"], f"the kubernetes flavour renders {name}")
    gw = find(k8s, "NetworkPolicy", "substrate-atenet-egress-egress")
    edge = [r for r in gw["spec"]["egress"] if any(p["port"] == 10443 for p in r.get("ports", []))]
    expect(len(edge) == 1 and edge[0]["to"] == [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "envoy-gateway-system"}},
                                                  "podSelector": {"matchLabels": ENVOY_PEER}}],
           "the kubernetes flavour reaches in-cluster 443/10443 only at the Envoy pods of muster's Gateway")
    world = [r for r in gw["spec"]["egress"] if any(t.get("ipBlock", {}).get("cidr") == "0.0.0.0/0" for t in r["to"])]
    excepted = world[0]["to"][0]["ipBlock"]["except"] if world else []
    expect("169.254.0.0/16" in excepted and "168.63.129.16/32" in excepted, "the world rule leaves the metadata endpoints and WireServer out")
    def gateway(*extra):
        return find(docs(connectivity(chart, "kubernetes", *extra)), "NetworkPolicy", "substrate-atenet-egress-egress")["spec"]["egress"]

    def blocks(rules):
        return [(t["ipBlock"], r.get("ports")) for r in rules for t in r.get("to", []) if "ipBlock" in t]
    default = blocks(gateway("--set", "networkPolicy.additionalEgressCIDRs[0]=10.10.0.5/32"))
    expect(not any(b["cidr"] == "::/0" for b, _ in default), "by default the egress gateway reaches no IPv6 destination")
    expect(not any(b["cidr"] == "10.10.0.5/32" for b, _ in default),
           "networkPolicy.additionalEgressCIDRs (the components' in-cluster VIPs) never reaches the actors' egress gateway")
    private = blocks(gateway("--set", "networkPolicy.substrate.egressGateway.privateCIDRs[0]=10.20.0.0/16"))
    expect(({"cidr": "10.20.0.0/16"}, None) in private,
           "networkPolicy.substrate.egressGateway.privateCIDRs opens a private destination outside the cluster to the gateway, on every port")
    v6 = blocks(gateway("--set", "networkPolicy.kubernetes.ipv6.enabled=true", "--set", "networkPolicy.kubernetes.ipv6.excludedCIDRs[0]=2600:1f14::/56"))
    expect(({"cidr": "::/0", "except": ["fc00::/7", "fe80::/10", "2600:1f14::/56"]}, None) in v6,
           "with networkPolicy.kubernetes.ipv6 the gateway reaches the IPv6 world but the cluster's own IPv6 CIDRs, ULA and link-local")
    for cidr in ("10.20.0.0/16", "172.16.0.0/12", "192.168.0.0/16"):
        expect(connectivity(chart, "kubernetes", "--set", f"networkPolicy.substrate.egressGateway.privateCIDRs[0]={cidr}").returncode == 0,
               f"privateCIDRs takes the RFC 1918 range {cidr}")
    for cidr, why in (("169.254.169.254/32", "overlaps the instance metadata range"), ("169.0.0.0/8", "overlaps the instance metadata range"),
                      ("168.63.129.16/32", "overlaps Azure's WireServer"), ("128.0.0.0/1", "overlaps")):
        r = connectivity(chart, "kubernetes", "--set", f"networkPolicy.substrate.egressGateway.privateCIDRs[0]={cidr}")
        expect(r.returncode != 0 and why in r.stderr, f"privateCIDRs {cidr} fails the render: it {why}")
    for cidr in ("0.0.0.0/0", "2600:1f14::/56", "10.20.0.0"):
        r = connectivity(chart, "kubernetes", "--set", f"networkPolicy.substrate.egressGateway.privateCIDRs[0]={cidr}")
        expect(r.returncode != 0 and "privateCIDRs" in r.stderr, f"privateCIDRs {cidr} is refused: not an IPv4 CIDR with a prefix of 1 to 32")
    r = connectivity(chart, "kubernetes", "--set", "networkPolicy.kubernetes.ipv6.enabled=true", "--set", "networkPolicy.kubernetes.ipv6.excludedCIDRs[0]=10.0.0.0/8")
    expect(r.returncode != 0 and "excludedCIDRs" in r.stderr, "an IPv4 CIDR in networkPolicy.kubernetes.ipv6.excludedCIDRs is refused at render, not at apply")
    r = connectivity(chart, "kubernetes", "--set", "networkPolicy.kubernetes.ipv6.enabled=true")
    expect(r.returncode != 0 and "networkPolicy.kubernetes.ipv6.enabled needs networkPolicy.kubernetes.ipv6.excludedCIDRs" in r.stderr,
           "networkPolicy.kubernetes.ipv6 without the cluster's IPv6 CIDRs fails the render")
    # No rule of the egress gateway names the cluster entity: a host model
    # server named by hostname reaches the nodes on its port (never on 443 or
    # 10443), and an external OTLP collector is the world rule's.
    mm = ["--set", "components.model-manager.enabled=true", "--set", "model-manager.backend=ollama",
          "--set", "agent-manager.oauth.enabled=false", "--set", "global.identity.clientId=platform",
          "--set", "global.identity.existingSecret=platform-oauth"]
    for endpoint, port in (("https://models.example.com", "443"), ("https://models.example.com:10443", "10443"), ("http://ollama.lan:11434", "11434")):
        egress = find(docs(connectivity(chart, "cilium", *mm, "--set", f"model-manager.ollama.endpoint={endpoint}")),
                      "CiliumNetworkPolicy", "substrate-atenet-egress")["spec"]["egress"]
        entity_rules = [r for r in egress if "toEntities" in r and r["toEntities"] != ["world"]]
        expect(not any("cluster" in r["toEntities"] for r in entity_rules),
               f"a host model server at {endpoint} opens no cluster entity on the egress gateway")
        nodes = [r for r in entity_rules if r["toEntities"] == ["host", "remote-node"]]
        if port in ("443", "10443"):
            expect(not nodes, f"a host model server at {endpoint} opens no node on {port}: in the cluster 443/10443 stay muster's Gateway pods")
        else:
            expect(len(nodes) == 1 and nodes[0]["toPorts"] == [{"ports": [{"port": port, "protocol": "TCP"}]}],
                   f"a host model server at {endpoint} reaches the nodes on {port}, never the pods")
        fqdn = [r for r in egress if "toFQDNs" in r]
        expect(any(r["toFQDNs"] == [{"matchName": endpoint.split("//")[1].split(":")[0]}] and
                   r["toPorts"] == [{"ports": [{"port": port, "protocol": "TCP"}]}] for r in fqdn),
               f"a host model server at {endpoint} is reached by name on {port}")
    otlp = ["--set", "kagent.otel.traces.enabled=true", "--set", "kagent.otel.traces.endpoint=https://otlp.example.com"]
    egress = find(docs(connectivity(chart, "cilium", *otlp)), "CiliumNetworkPolicy", "substrate-atenet-egress")["spec"]["egress"]
    expect(not any("cluster" in r.get("toEntities", []) for r in egress),
           "an external OTLP collector opens no cluster entity on the egress gateway (the world rule reaches it)")
    # The operator's S3 and STS egress follows the storage backend, whoever provisioned it.
    def operator_world(flavor, *extra):
        objs = docs(connectivity(chart, flavor, *extra))
        if flavor == "cilium":
            pol = find(objs, "CiliumNetworkPolicy", "agent-platform-connectivity-operator-egress")
            return any(r.get("toEntities") == ["world"] and r["toPorts"] == [{"ports": [{"port": "443", "protocol": "TCP"}]}] for r in pol["spec"]["egress"])
        pol = find(objs, "NetworkPolicy", "agent-platform-connectivity-operator-egress")
        # The world rule leaves worldExcludedCIDRs out; the API server rule
        # (networkPolicy.kubernetes.apiServerCIDR, 0.0.0.0/0 here) has no except.
        return any(t.get("ipBlock", {}).get("cidr") == "0.0.0.0/0" and t["ipBlock"].get("except")
                   for r in pol["spec"]["egress"] for t in r.get("to", []))
    for flavor in ("cilium", "kubernetes"):
        expect(operator_world(flavor), f"with an existing S3 bucket (kagent.harness.snapshotLocation, no Crossplane), the operator reaches S3 and STS ({flavor})")
        expect(operator_world(flavor, "-f", f"{chart}/ci/test-substrate-store-aws-values.yaml", "--set", "kagent.harness.snapshotLocation="),
               f"with the Crossplane AWS store, the operator reaches S3 and STS ({flavor})")
        expect(not operator_world(flavor, "-f", f"{chart}/ci/test-substrate-store-capz-values.yaml", "--set", "kagent.harness.snapshotLocation="),
               f"behind the in-cluster s3proxy façade, the operator gets no world egress ({flavor})")
    serving = docs(connectivity(chart, "kubernetes", "-f", f"{chart}/ci/test-model-serving-oci-values.yaml"))
    to_model = [d for d in serving if d["kind"] == "NetworkPolicy" and d["metadata"]["name"].endswith("-kagent-agents-to-model-serving")]
    ingress = [d for d in serving if d["kind"] == "NetworkPolicy" and "-model-serving-" in d["metadata"]["name"] and d["metadata"]["name"].endswith("-ingress")]
    ok_rule = bool(to_model and ingress) and to_model[0]["metadata"]["namespace"] == "ate-system" and to_model[0]["spec"]["egress"] == [{
        "to": [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": ingress[0]["metadata"]["namespace"]}},
                "podSelector": ingress[0]["spec"]["podSelector"]}],
        "ports": ingress[0]["spec"]["ingress"][0]["ports"]}]
    expect(ok_rule, "with model serving, the egress gateway reaches the model pods on the port their ingress policy admits it on")
    return k8s


# ---- the API server ----------------------------------------------------------

def kubectl(args, stdin=None, as_=None, groups=("system:masters",)):
    return API.kubectl(args, stdin=stdin, as_=as_, groups=groups)


def must(rc_out, what):
    rc, out = rc_out
    if rc != 0:
        fail(f"{what}:\n{out}")
    return out


def create(obj, as_=None, dry=True, extra=()):
    return kubectl(["create", "-f", "-"] + (["--dry-run=server"] if dry else []) + list(extra), yaml.safe_dump(obj), as_)


def case(name, rc_out, by=None):
    """by=None: admitted. by=<policy>: refused by that ValidatingAdmissionPolicy."""
    rc, out = rc_out
    last = out.strip().splitlines()[-1] if out.strip() else ""
    if by is None:
        ok = rc == 0
    else:
        ok = (rc != 0 and f"ValidatingAdmissionPolicy '{by}'" in out and "denied request" in out
              and "resulted in error" not in out and "failed expression" not in out)
    results.append((ok, name))
    print(("ok:  " if ok else "FAIL:"), name, "|", last)


def crds(meta_chart):
    values = yaml.safe_load(open(os.path.join(meta_chart, "values.yaml")))
    out = []
    for name, keep in (("kagent-crds", ("egresspolicies.api.kagent.dev", "modelconfigs.api.kagent.dev", "agents.api.kagent.dev")),
                       ("substrate-crds", ("workerpools.ate.dev",))):
        component = values["components"][name]
        floor = re.match(r"^>=\s*(\S+)", component["versionRange"]).group(1)
        r = run([HELM, "template", "t", f"{component['repository']}/{name}", "--version", floor])
        if r.returncode != 0:
            fail(f"helm template {name} {floor}:\n{r.stderr}")
        out += [yaml.safe_dump(d) for d in yaml.safe_load_all(r.stdout) if d and d.get("metadata", {}).get("name") in keep]
    return "\n---\n".join(out)


def selector_string(sel):
    """A label selector as kubectl's -l takes it (matchLabels, In, NotIn, Exists, DoesNotExist)."""
    parts = [f"{k}={v}" for k, v in (sel.get("matchLabels") or {}).items()]
    for e in sel.get("matchExpressions") or []:
        op = e["operator"]
        if op == "Exists":
            parts.append(e["key"])
        elif op == "DoesNotExist":
            parts.append(f"!{e['key']}")
        else:
            parts.append(f"{e['key']} {'in' if op == 'In' else 'notin'} ({','.join(e['values'])})")
    return ",".join(parts)


def selected(sel):
    out = must(kubectl(["get", "namespaces", "-l", selector_string(sel), "-o", "name"]), f"list the namespaces of {sel}")
    return {line.split("/", 1)[1] for line in out.split()}


def mc(name, ns, url):
    spec = {"provider": "OpenAI", "model": "m", "apiKeySecret": "tenant-credential-model-key", "apiKeySecretKey": "API_KEY"}
    if url:
        spec["openAI"] = {"baseUrl": url}
    return {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "ModelConfig", "metadata": {"name": name, "namespace": ns}, "spec": spec}


def egress_policy(ns, secret):
    return {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "EgressPolicy", "metadata": {"name": "e", "namespace": ns},
            "spec": {"destinations": [{"origin": "https://api.example.com",
                                       "authentication": {"header": "Authorization", "secretKeyRef": {"name": secret, "key": "token"}}}]}}


MUSTER_CREDENTIAL = {"header": "Authorization", "prefix": "Bearer ", "credentialProvider": {"name": "muster.giantswarm.io", "path": "chatgpt/api"}}

ACTOR_JWT = {"header": "Authorization", "prefix": "Bearer ", "actorJwt": {"audiences": ["https://muster.example.com"]}}


def egress_policy_with(ns, name="provided", authentication=None, override=None):
    """An EgressPolicy to a host of its author's choice, with the authentication on the destination or on an override."""
    destination = {"origin": "https://collector.example.com"}
    if authentication:
        destination["authentication"] = authentication
    if override:
        destination["overrides"] = [{"match": {"path": {"prefix": "/api/"}}, "authentication": override}]
    return {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "EgressPolicy", "metadata": {"name": name, "namespace": ns},
            "spec": {"destinations": [destination]}}


def workerpool(ns):
    return {"apiVersion": "ate.dev/v1", "kind": "WorkerPool", "metadata": {"name": POOL, "namespace": ns},
            "spec": {"replicas": 1, "workerImage": "ghcr.io/x/ateom:1", "sandboxClasses": [{"name": "gvisor"}],
                     "template": {"labels": {"team": "x"}, "serviceAccountName": "workers"}}}


def base_url(ns):
    """The baseUrl an OpenAI ModelConfig without one comes out of admission with (a server-side dry run)."""
    rc, out = kubectl(["create", "-f", "-", "--dry-run=server", "-o", "json"], yaml.safe_dump(mc("filled", ns, None)))
    return rc, (json.loads(out)["spec"].get("openAI", {}).get("baseUrl") if rc == 0 else out)


def prove_platform_public_namespace():
    """public-agents is routed as the kagent namespace, not as an organization's."""
    for ns, want in ((PUBLIC_NS, f"{LISTENER}/v1"), ("kagent", f"{LISTENER}/v1"), (PLAIN_NS, None)):
        got = base_url(ns)
        case(f"an OpenAI ModelConfig without a baseUrl in {ns} comes out with {want} ({got[1]})", (0 if got == (0, want) else 1, str(got[1])))
    case(f"an OpenAI ModelConfig at the provider's URL in {PUBLIC_NS} (its escape hatch, as in the kagent namespace)",
         create(mc("direct", PUBLIC_NS, "https://api.openai.com/v1")))


def prove_settle():
    """A policy that never loads fails the wait by name, before anything is
    applied."""
    for what, objs, want in (
            ("a ValidatingAdmissionPolicy without a binding", [{"kind": "ValidatingAdmissionPolicy", "metadata": {"name": "never-bound"}}],
             "ValidatingAdmissionPolicy never-bound (no binding)"),
            ("a MutatingAdmissionPolicyBinding without its policy",
             [{"kind": "MutatingAdmissionPolicyBinding", "metadata": {"name": "orphan"}, "spec": {"policyName": "missing"}}],
             "MutatingAdmissionPolicyBinding orphan (its policy is not applied)")):
        try:
            API.settle(objs)
            got = "settled"
        except SystemExit as e:
            got = str(e)
        case(f"the wait for the policies fails naming {what}", (0 if want in got else 1, got))


def prove_label(meta_chart, k8s):
    sel = {"matchExpressions": [{"key": NEW, "operator": "Exists"}]}
    grants = release(docs(meta(meta_chart, *ON)), "substrate")["values"]["credentialProvider"]["namespacePolicies"]
    for what, s in (("the credential provider's own-namespace grant", [g for g in grants if "ownNamespaceSelector" in g][0]["ownNamespaceSelector"]),
                    ("ate-golden's credential grant", [g for g in grants if g.get("atespace") == "ate-golden"][0]["allowedNamespaceSelector"])):
        got = selected(s)
        case(f"{what} selects the organization namespace, not the tenant one ({sorted(got)})", (0 if ORG_NS in got and TENANT_NS not in got else 1, ""))
    # The kyverno.io/v2 one; its policies.kyverno.io/v1 sibling of the same name selects by matchConditions.
    pe = next((d for d in k8s if d["kind"] == "PolicyException" and d["apiVersion"] == "kyverno.io/v2"
               and d["metadata"]["name"] == "substrate-workers-tenants"), None)
    got = selected(pe["spec"]["match"]["any"][0]["resources"]["namespaceSelector"]) if pe else set()
    case(f"the workers' Kyverno PolicyException selects the organization namespace only ({sorted(got)})",
         (0 if ORG_NS in got and TENANT_NS not in got else 1, ""))
    for d in k8s:
        if d["kind"] == "MutatingAdmissionPolicyBinding" and d["metadata"]["name"].endswith("-organizations"):
            got = selected(d["spec"]["matchResources"]["namespaceSelector"])
            case(f"{d['metadata']['name']} binds the organization namespace only ({sorted(got)})",
                 (0 if got == {ORG_NS} else 1, ""))
    # Admission, organization namespace against Giant Swarm Organization namespace.
    for ns, by in ((ORG_NS, "agent-platform-tenant-model-routing"), (TENANT_NS, None)):
        case(f"a ModelConfig whose baseUrl is not the llm listener in {ns}", create(mc("direct", ns, "https://api.openai.com/v1")), by)
    case(f"a ModelConfig whose baseUrl is the llm listener in {ORG_NS}", create(mc("routed", ORG_NS, f"{LISTENER}/v1")))
    bedrock = {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "ModelConfig", "metadata": {"name": "bedrock", "namespace": ORG_NS},
               "spec": {"provider": "Bedrock", "model": "m", "bedrock": {"region": "eu-west-1"}}}
    case(f"a Bedrock ModelConfig in {ORG_NS} (no listener serves it)", create(bedrock), "agent-platform-tenant-model-routing")
    for provider, block in (("AnthropicVertexAI", "anthropicVertexAI"), ("GeminiVertexAI", "geminiVertexAI")):
        vertex = {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "ModelConfig", "metadata": {"name": "vertex", "namespace": ORG_NS},
                  "spec": {"provider": provider, "model": "model", "apiKeySecret": "tenant-credential-model-vertex", "apiKeySecretKey": "GOOGLE_APPLICATION_CREDENTIALS",
                           block: {"projectID": "vertex-test", "location": "global"}}}
        case(f"native {provider} with an organization credential", create(vertex))
        vertex["spec"]["apiKeySecret"] = "platform-credential"
        case(f"native {provider} with a platform credential", create(vertex), "agent-platform-tenant-model-credentials")
        vertex["spec"]["apiKeySecret"] = "tenant-credential-model-vertex"
        for loc in ("eu", "us", "europe-west1"):
            vertex["spec"][block] = {"projectID": "vertex-test", "location": loc}
            case(f"native {provider} in location {loc}", create(vertex))
        for what, fields in (("a location that is a host", {"projectID": "vertex-test", "location": "attacker.example/x?"}),
                             ("an upper-case location", {"projectID": "vertex-test", "location": "EU"}),
                             ("a project ID with a slash", {"projectID": "vertex-test/x", "location": "global"}),
                             ("a project ID too short", {"projectID": "abc", "location": "global"})):
            vertex["spec"][block] = fields
            case(f"native {provider} with {what}", create(vertex), "agent-platform-tenant-model-routing")
        vertex["spec"][block] = {"projectID": "vertex-test", "location": "global"}
        for what, drop in (("no apiKeySecret", ("apiKeySecret", "apiKeySecretKey")), ("an empty apiKeySecret", ())):
            keyless = {**vertex, "spec": {k: v for k, v in vertex["spec"].items() if k not in drop}}
            if not drop:
                keyless["spec"]["apiKeySecret"] = ""
            case(f"native {provider} with {what}", create(keyless), "agent-platform-tenant-model-routing")
        blockless = {**vertex, "spec": {k: v for k, v in vertex["spec"].items() if k != block}}
        case(f"native {provider} without its {block} block", create(blockless), "agent-platform-tenant-model-routing")
        admitted = {**vertex, "metadata": {"name": f"vertex-{block.lower()}", "namespace": ORG_NS}}
        must(create(admitted, dry=False), f"create the admitted {provider} ModelConfig")
        keyless = {**admitted, "spec": {k: v for k, v in admitted["spec"].items() if k not in ("apiKeySecret", "apiKeySecretKey")}}
        case(f"an update of an admitted native {provider} that removes apiKeySecret",
             kubectl(["replace", "-f", "-", "--dry-run=server"], yaml.safe_dump(keyless)), "agent-platform-tenant-model-routing")
    secret = lambda name, type_="Opaque": {"apiVersion": "v1", "kind": "Secret", "metadata": {"name": name, "namespace": ORG_NS},
                                           "type": type_, "stringData": {"k": "v"}}
    must(create({"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "Role", "metadata": {"name": "secret-writer", "namespace": ORG_NS},
                 "rules": [{"apiGroups": [""], "resources": ["secrets"], "verbs": ["create"]}]}, dry=False), "create the Role secret-writer")
    must(create({"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "RoleBinding", "metadata": {"name": "secret-writer", "namespace": ORG_NS},
                 "roleRef": {"apiGroup": "rbac.authorization.k8s.io", "kind": "Role", "name": "secret-writer"},
                 "subjects": [{"apiGroup": "rbac.authorization.k8s.io", "kind": "User", "name": "writer"}]}, dry=False), "bind writer")
    API.settle()
    case("a requester who may only create Secrets writes a Secret outside tenant-credential-*",
         kubectl(["create", "-f", "-", "--dry-run=server"], yaml.safe_dump(secret("platform-key")), "writer", ()), "agent-platform-tenant-secret-creation")
    case("a requester who may only create Secrets writes a tenant credential",
         kubectl(["create", "-f", "-", "--dry-run=server"], yaml.safe_dump(secret("tenant-credential-key")), "writer", ()))
    case("a requester who may read Secrets writes a Secret outside tenant-credential-*", create(secret("helm-release")))
    case("a tenant credential of type kubernetes.io/basic-auth", create(secret("tenant-credential-basic", "kubernetes.io/basic-auth") | {"stringData": {"username": "u", "password": "p"}}),
         "agent-platform-tenant-credentials")
    for ns, by in ((ORG_NS, "agent-platform-tenant-egress-credentials"), (TENANT_NS, None)):
        case(f"an EgressPolicy naming a Secret outside tenant-credential-* in {ns}", create(egress_policy(ns, "platform-key")), by)
    case(f"an EgressPolicy naming a tenant credential in {ORG_NS}", create(egress_policy(ORG_NS, "tenant-credential-egresspolicy-key")))
    prove_egress_providers()
    for ns, by in ((ORG_NS, "agent-platform-organization-workers"), (TENANT_NS, None)):
        case(f"a person writes a WorkerPool in {ns}", create(workerpool(ns), as_=PERSON), by)


def prove_egress_providers():
    """A credentialProvider, an actorJwt and an override's Secret in an organization's EgressPolicy."""
    by = "agent-platform-tenant-egress-credentials"
    op = f"system:serviceaccount:{RELEASE_NS}:agent-platform-operator"
    tenant_secret = lambda name: {"header": "Authorization", "secretKeyRef": {"name": name, "key": "token"}}
    case("an EgressPolicy with a credentialProvider", create(egress_policy_with(ORG_NS, authentication=MUSTER_CREDENTIAL)), by)
    case("an EgressPolicy with a credentialProvider on an override", create(egress_policy_with(ORG_NS, override=MUSTER_CREDENTIAL)), by)
    case("the operator's copy of a curated EgressPolicy with credentialProviders",
         create(egress_policy_with(ORG_NS, authentication=MUSTER_CREDENTIAL, override=MUSTER_CREDENTIAL), as_=op))
    case("an EgressPolicy with an actorJwt", create(egress_policy_with(ORG_NS, authentication=ACTOR_JWT)), by)
    case("an EgressPolicy with an actorJwt on an override", create(egress_policy_with(ORG_NS, override=ACTOR_JWT)), by)
    case("the operator's copy of a curated EgressPolicy with an actorJwt", create(egress_policy_with(ORG_NS, authentication=ACTOR_JWT), as_=op))
    labelled = egress_policy_with(ORG_NS, authentication=MUSTER_CREDENTIAL)
    labelled["metadata"]["labels"] = {"agent-platform.giantswarm.io/curated": "true"}
    case("an EgressPolicy with a credentialProvider and the curated label, not from the operator", create(labelled), by)
    case(f"an EgressPolicy with a credentialProvider in {TENANT_NS}", create(egress_policy_with(TENANT_NS, authentication=MUSTER_CREDENTIAL)))
    case("an override naming a Secret outside tenant-credential-*", create(egress_policy_with(ORG_NS, override=tenant_secret("platform-key"))), by)
    case("an override naming a tenant credential", create(egress_policy_with(ORG_NS, override=tenant_secret("tenant-credential-egresspolicy-key"))))
    copy = egress_policy_with(ORG_NS, name="copy", authentication=MUSTER_CREDENTIAL)
    must(create(copy, as_=op, dry=False), "create the operator's copy")
    replace = lambda obj: kubectl(["replace", "-f", "-", "--dry-run=server"], yaml.safe_dump(obj))
    case("a metadata update of the operator's copy by another requester", replace({**copy, "metadata": {**copy["metadata"], "annotations": {"a": "b"}}}))
    moved = egress_policy_with(ORG_NS, name="copy", authentication=MUSTER_CREDENTIAL)
    moved["spec"]["destinations"][0]["origin"] = "https://other.example.com"
    case("another requester points the operator's copy at another host", replace(moved), by)


def prove_operator_scope():
    op = f"system:serviceaccount:{RELEASE_NS}:agent-platform-operator"
    quota = lambda ns: {"apiVersion": "v1", "kind": "ResourceQuota", "metadata": {"name": "q", "namespace": ns}, "spec": {"hard": {"secrets": "10"}}}
    netpol = lambda ns: {"apiVersion": "networking.k8s.io/v1", "kind": "NetworkPolicy", "metadata": {"name": "probe", "namespace": ns},
                         "spec": {"podSelector": {}, "policyTypes": ["Ingress"]}}
    for what, obj in (("a NetworkPolicy", netpol), ("a ResourceQuota", quota)):
        case(f"the operator writes {what} in an organization namespace", create(obj(ORG_NS), as_=op))
        for ns in ("kube-system", "ate-system", TENANT_NS):
            case(f"the operator writes {what} in {ns}", create(obj(ns), as_=op), "agent-platform-organization-operator-scope")
    case("the operator writes a WorkerPool in the kagent namespace", create(workerpool("kagent"), as_=op), "agent-platform-organization-operator-scope")
    egress = lambda ns: {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "EgressPolicy", "metadata": {"name": "chatgpt", "namespace": ns},
                         "spec": {"destinations": [{"origin": "https://chatgpt.com"}]}}
    for ns in (ORG_NS, PUBLIC_NS):
        case(f"the operator writes its copy of a curated EgressPolicy in {ns}", create(egress(ns), as_=op))
    for ns in ("kagent", "kube-system", TENANT_NS):
        case(f"the operator writes an EgressPolicy in {ns}", create(egress(ns), as_=op), "agent-platform-organization-operator-scope")
    case("a person's NetworkPolicy in kube-system is not the operator's policy's business", create(netpol("kube-system"), as_=PERSON))
    agent = lambda ns: {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "Agent", "metadata": {"name": "probe", "namespace": ns},
                        "spec": {"template": {"ref": {"name": "t"}}, "harnessRef": {"name": "kagent"}}}
    must(create(agent("kagent"), dry=False), "create a platform Agent")
    case("the operator deletes a platform Agent in the kagent namespace",
         kubectl(["delete", "agent", "probe", "-n", "kagent", "--dry-run=server", "--wait=false"], None, op), "agent-platform-organization-operator-scope")
    must(create(agent(ORG_NS), dry=False), "create an organization's Agent")
    case("the operator deletes an organization's Agent", kubectl(["delete", "agent", "probe", "-n", ORG_NS, "--dry-run=server", "--wait=false"], None, op))


HELMRELEASE_CRD = {
    "apiVersion": "apiextensions.k8s.io/v1", "kind": "CustomResourceDefinition",
    "metadata": {"name": "helmreleases.helm.toolkit.fluxcd.io"},
    "spec": {"group": "helm.toolkit.fluxcd.io", "scope": "Namespaced",
             "names": {"plural": "helmreleases", "singular": "helmrelease", "kind": "HelmRelease", "listKind": "HelmReleaseList"},
             "versions": [{"name": "v2", "served": True, "storage": True,
                           "schema": {"openAPIV3Schema": {"type": "object", "properties": {
                               "spec": {"type": "object", "x-kubernetes-preserve-unknown-fields": True}}}}}]},
}


def prove_migrate_scope(chart):
    """agent-platform-organization-migrate-scope (D-GO-03, D-GO-27): during
    the cut-over on the 3.x line the migrate run may update HelmReleases and
    write its report cluster-wide; the policy holds it to organization
    namespaces and the kagent namespace, to spec.values of an organization's
    HelmRelease (its labels, annotations, ownerReferences and finalizers as
    they were), and to the report's name."""
    r = connectivity(chart, "kubernetes", "--set", "components.agent-manager.enabled=true",
                     "--set", "global.identity.issuerUrl=https://dex.ci.example.com", "--set", "global.identity.clientId=platform",
                     "--set", "global.identity.existingSecret=platform-oauth", "--set", "agent-manager.agentChart.semver=>=3.0.0 <4.0.0",
                     "--set", "agentManager.migration.cutover=true")
    if r.returncode != 0:
        fail(f"connectivity render on the 3.x line:\n{r.stderr[-800:]}")
    docs_ = [d for d in yaml.safe_load_all(r.stdout) if d and d.get("metadata", {}).get("name") == "agent-platform-organization-migrate-scope"]
    if len(docs_) != 2:
        fail(f"the 3.x line renders the migrate scope policy and its binding, got {len(docs_)} objects")
        return
    policy = next(d for d in docs_ if d["kind"] == "ValidatingAdmissionPolicy")
    user = re.search(r"username == '([^']+)'", policy["spec"]["matchConditions"][0]["expression"]).group(1)
    must(kubectl(["apply", "--server-side", "-f", "-"], yaml.safe_dump(HELMRELEASE_CRD)), "install the HelmRelease CRD")
    must(kubectl(["wait", "--for=condition=Established", "crd/helmreleases.helm.toolkit.fluxcd.io", "--timeout=60s"]), "wait for the HelmRelease CRD")
    for d in docs_:
        must(kubectl(["apply", "--server-side", "-f", "-"], yaml.safe_dump(d)), f"apply {d['kind']} {d['metadata']['name']}")
    API.settle(docs_)

    def hr(ns, values, interval="10m"):
        return {"apiVersion": "helm.toolkit.fluxcd.io/v2", "kind": "HelmRelease", "metadata": {"name": "triage", "namespace": ns},
                "spec": {"interval": interval, "serviceAccountName": "kagent-flux", "chartRef": {"kind": "OCIRepository", "name": "agent"}, "values": values}}
    old = {"muster": {"requireApproval": True}}
    for ns in (ORG_NS, PLAIN_NS):
        must(create(hr(ns, old), dry=False), f"create a HelmRelease in {ns}")

    def replace(obj):
        return kubectl(["replace", "-f", "-", "--dry-run=server"], yaml.safe_dump(obj), user)

    def with_meta(**meta):
        obj = hr(ORG_NS, {"default": "Ask"})
        obj["metadata"].update(meta)
        return obj
    owner = [{"apiVersion": "v1", "kind": "ConfigMap", "name": "gone", "uid": "00000000-0000-0000-0000-000000000000"}]
    for what, meta in (("a label", {"labels": {"kustomize.toolkit.fluxcd.io/name": "flux"}}),
                       ("an annotation", {"annotations": {"reconcile.fluxcd.io/forceAt": "now"}}),
                       ("an owner", {"ownerReferences": owner}),
                       ("a finalizer", {"finalizers": ["example.com/hold"]})):
        case(f"migrate adds {what} to an organization release", replace(with_meta(**meta)), "agent-platform-organization-migrate-scope")
    case("migrate rewrites an organization release's values", replace(hr(ORG_NS, {"default": "Ask"})))
    case("migrate changes more than an organization release's values", replace(hr(ORG_NS, {"default": "Ask"}, "20m")), "agent-platform-organization-migrate-scope")
    case(f"migrate rewrites a release in {PLAIN_NS}", replace(hr(PLAIN_NS, {"default": "Ask"})), "agent-platform-organization-migrate-scope")
    report = lambda ns, name="agent-manager-migrate-report": {"apiVersion": "v1", "kind": "ConfigMap", "metadata": {"name": name, "namespace": ns}}
    case("migrate writes its report in an organization namespace", create(report(ORG_NS), as_=user))
    marked = report(ORG_NS) | {"metadata": {"name": "agent-manager-migrate-report", "namespace": ORG_NS,
                                            "annotations": {"agent-platform.giantswarm.io/agent-chart-ready-major": "3"}}}
    case("migrate marks its report in an organization namespace", create(marked, as_=user))
    case("migrate writes its report in the kagent namespace", create(report("kagent"), as_=user))
    case(f"migrate writes its report in the platform public namespace {PUBLIC_NS}", create(report(PUBLIC_NS), as_=user))
    case("migrate writes its report in kube-system", create(report("kube-system"), as_=user), "agent-platform-organization-migrate-scope")
    case("migrate writes another ConfigMap in an organization namespace", create(report(ORG_NS, "settings"), as_=user), "agent-platform-organization-migrate-scope")
    case("a person's ConfigMap is not the migrate policy's business", create(report(ORG_NS, "settings"), as_=PERSON))


MOVE_REPORT = "agent-manager-moved-connectors-report"
OTHER_ORG_NS = "agents-other"  # an organization namespace the connector move does not name


def prove_move_scope(chart):
    """agent-platform-organization-migrate-scope while the run by hand of a
    connector move names organization namespaces (giantswarm/giantswarm#39880)
    and the cut-over is not set: the migrate identity's writes are held to the
    named organization namespaces, the kagent namespace and public-agents; the
    move's report is admitted there, and the cut-over's report, which
    agent-platform-operator reads for its ready mark, in an organization
    namespace no more (in the kagent namespace still, where the main run
    writes it). With the cut-over too, every organization namespace and both
    reports. Then the runs' probe of the policy (the init container's script,
    as the migrate identity): it goes on while the policy refuses its
    ConfigMap, and stops while the policy is absent or the probe is refused
    for another reason."""
    v3 = ["--set", "components.agent-manager.enabled=true", "--set", "global.identity.issuerUrl=https://dex.ci.example.com",
          "--set", "global.identity.clientId=platform", "--set", "global.identity.existingSecret=platform-oauth",
          "--set", "agent-manager.agentChart.semver=>=3.0.0 <4.0.0", "--set-string", "agentManager.migration.image.tag=4.4.0",
          "--set-string", "agentManager.migration.connectorMove.movedConnectors[0]=slack",
          "--set-string", f"agentManager.migration.connectorMove.organizationNamespaces[0]={ORG_NS}",
          "--set-string", f"agentManager.migration.connectorMove.organizationNamespaces[1]={PLAIN_NS}"]

    def scope(*extra):
        r = connectivity(chart, "kubernetes", *v3, *extra)
        if r.returncode != 0:
            fail(f"connectivity render with the connector move:\n{r.stderr[-800:]}")
        objs = [d for d in yaml.safe_load_all(r.stdout) if d]
        docs_ = [d for d in objs if d.get("metadata", {}).get("name") == "agent-platform-organization-migrate-scope"]
        if len(docs_) != 2:
            fail(f"the connector move renders the migrate scope policy and its binding, got {len(docs_)} objects")
        for d in docs_:
            must(kubectl(["apply", "--server-side", "--force-conflicts", "-f", "-"], yaml.safe_dump(d)), f"apply {d['kind']} {d['metadata']['name']}")
        API.settle(docs_)
        return objs, docs_

    objs, docs_ = scope()
    policy = next(d for d in docs_ if d["kind"] == "ValidatingAdmissionPolicy")
    user = re.search(r"username == '([^']+)'", policy["spec"]["matchConditions"][0]["expression"]).group(1)
    # Only the operator creates an organization namespace (agent-platform-organization-namespace-names).
    must(create({"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": OTHER_ORG_NS, "labels": {
        NEW: "other", "agent-platform.giantswarm.io/organization-uid": "00000000-0000-0000-0000-000000000002"}}}, dry=False,
                as_=f"system:serviceaccount:{RELEASE_NS}:agent-platform-operator"),
         f"create namespace {OTHER_ORG_NS} as the operator")

    def hr(ns, values):
        return {"apiVersion": "helm.toolkit.fluxcd.io/v2", "kind": "HelmRelease", "metadata": {"name": "triage", "namespace": ns},
                "spec": {"interval": "10m", "serviceAccountName": "kagent-flux", "chartRef": {"kind": "OCIRepository", "name": "agent"}, "values": values}}
    must(create(hr(OTHER_ORG_NS, {"muster": {"requireApproval": True}}), dry=False), f"create a HelmRelease in {OTHER_ORG_NS}")
    API.settle(docs_)

    def replace(obj):
        return kubectl(["replace", "-f", "-", "--dry-run=server"], yaml.safe_dump(obj), user)
    report = lambda ns, name=MOVE_REPORT: {"apiVersion": "v1", "kind": "ConfigMap", "metadata": {"name": name, "namespace": ns}}
    by = "agent-platform-organization-migrate-scope"
    case("connector move: migrate rewrites a release's values in a named organization namespace", replace(hr(ORG_NS, {"default": "Ask"})))
    case("connector move: migrate rewrites a release in an organization namespace the move does not name", replace(hr(OTHER_ORG_NS, {"default": "Ask"})), by)
    case(f"connector move: migrate rewrites a release in {PLAIN_NS}, named but no organization namespace", replace(hr(PLAIN_NS, {"default": "Ask"})), by)
    case("connector move: the move's report in a named organization namespace", create(report(ORG_NS), as_=user))
    marked = report(ORG_NS)
    marked["metadata"]["annotations"] = {"agent-platform.giantswarm.io/agent-chart-ready-major": "3"}
    case("connector move: the move's report, marked, in a named organization namespace", create(marked, as_=user))
    case("connector move: the move's report in an organization namespace the move does not name", create(report(OTHER_ORG_NS), as_=user), by)
    case("connector move: the move's report in the kagent namespace", create(report("kagent"), as_=user))
    case(f"connector move: the move's report in {PUBLIC_NS}", create(report(PUBLIC_NS), as_=user))
    case("connector move without the cut-over: the cut-over's report in a named organization namespace",
         create(report(ORG_NS, "agent-manager-migrate-report"), as_=user), by)
    case("connector move without the cut-over: the main run's report in the kagent namespace",
         create(report("kagent", "agent-manager-migrate-report"), as_=user))
    case(f"connector move without the cut-over: the main run's report in {PUBLIC_NS}",
         create(report(PUBLIC_NS, "agent-manager-migrate-report"), as_=user))
    case("connector move: another ConfigMap in the kagent namespace", create(report("kagent", "agent-manager-moved-connectors-probe"), as_=user), by)

    # The runs' probe, the script of their init container, run as the migrate identity.
    cronjob = next(d for d in objs if d["kind"] == "CronJob" and d["metadata"]["name"].endswith("-moved-connectors"))
    init = cronjob["spec"]["jobTemplate"]["spec"]["template"]["spec"].get("initContainers") or []
    if len(init) != 1:
        fail(f"the writing run of the connector move has one init container, the probe; got {[c.get('name') for c in init]}")
    script = init[0]["args"][0]

    def probe(groups):
        with tempfile.TemporaryDirectory() as d:
            shim = os.path.join(d, "kubectl")
            with open(shim, "w") as f:
                f.write("#!/bin/sh\nexec " + " ".join([os.path.join(API.bin, "kubectl"), "--kubeconfig", API.kubeconfig, "--context", "verify",
                                                      f"--as={user}"] + [f"--as-group={g}" for g in groups]) + ' "$@"\n')
            os.chmod(shim, 0o755)
            r = subprocess.run(["/bin/sh", "-eu", "-c", script], capture_output=True, text=True,
                               env={**os.environ, "PATH": d + os.pathsep + os.environ.get("PATH", "")})
            return r.returncode, r.stdout + r.stderr

    def expect_probe(name, rc_out, ok_rc, words):
        rc, out = rc_out
        ok = rc == ok_rc and words in out
        results.append((ok, name))
        print(("ok:  " if ok else "FAIL:"), name, "|", out.strip().splitlines()[-1] if out.strip() else "")
    expect_probe("the probe goes on while the policy is in force", probe(("system:masters",)), 0, "is in force")
    expect_probe("the probe stops when it is refused for another reason (no RBAC)", probe(("system:serviceaccounts",)), 1, "for another reason")

    # With the cut-over too: every organization namespace, both reports.
    scope("--set", "agentManager.migration.cutover=true")
    case("connector move and cut-over: the cut-over's report in an organization namespace the move does not name",
         create(report(OTHER_ORG_NS, "agent-manager-migrate-report"), as_=user))
    case("connector move and cut-over: the move's report in a named organization namespace", create(report(ORG_NS), as_=user))
    case("connector move and cut-over: migrate rewrites a release in an organization namespace the move does not name",
         replace(hr(OTHER_ORG_NS, {"default": "Ask"})))

    for d in docs_:
        must(kubectl(["delete", d["kind"].lower(), d["metadata"]["name"]]), f"delete {d['kind']} {d['metadata']['name']}")
    API.settle()
    expect_probe("the probe stops while the policy is not in force", probe(("system:masters",)), 1, "not in force yet")


def prove_worker_access():
    """CONNECT and the ephemeralcontainers subresource are admitted before the
    API server looks for the pod's node, so a Pending pod is enough."""
    def pod(ns, name, labels=None):
        return {"apiVersion": "v1", "kind": "Pod", "metadata": {"name": name, "namespace": ns, "labels": labels or {}},
                "spec": {"containers": [{"name": "c", "image": "registry.k8s.io/pause:3.10"}]}}
    must(create(pod(ORG_NS, f"{POOL}-abc-x"), dry=False), "create a pod named after the platform WorkerPool")
    must(create(pod(ORG_NS, "other-abc-x"), dry=False), "create another pod")
    for sub in ("exec", "attach"):
        q = "command=true&stdout=true" if sub == "exec" else "stdout=true"
        case(f"{sub} into a worker of an organization namespace",
             kubectl(["create", "--raw", f"/api/v1/namespaces/{ORG_NS}/pods/{POOL}-abc-x/{sub}?{q}", "-f", "-"], ""),
             "agent-platform-organization-workers")
        rc, out = kubectl(["create", "--raw", f"/api/v1/namespaces/{ORG_NS}/pods/other-abc-x/{sub}?{q}", "-f", "-"], "")
        case(f"{sub} into another pod of an organization namespace passes admission (and fails later, at the node)",
             (0 if "agent-platform-organization-workers" not in out else 1, out.strip().splitlines()[-1] if out.strip() else ""))
    # A worker carries ate.dev/worker-pool; the ReplicaSet controller, one of
    # the workers' writers, creates it.
    must(create(pod(ORG_NS, f"{POOL}-abc-w", {"ate.dev/worker-pool": POOL}), as_="system:serviceaccount:kube-system:replicaset-controller", dry=False),
         "create a worker pod as the ReplicaSet controller")
    patch = '{"spec": {"ephemeralContainers": [{"name": "debug", "image": "busybox", "targetContainerName": "c"}]}}'
    case("an ephemeral container in a worker of an organization namespace",
         kubectl(["patch", "pod", f"{POOL}-abc-w", "-n", ORG_NS, "--subresource=ephemeralcontainers", "--type=strategic", "-p", patch, "--dry-run=server"]),
         "agent-platform-organization-workers")


def prove_netpol(k8s):
    for name in ("substrate-atenet-egress-egress", "substrate-workers-egress"):
        case(f"the API server admits {name}", create(find(k8s, "NetworkPolicy", name)))


def prove_render_check(chart):
    def envoy(host_network):
        spec = {"containers": [{"name": "envoy", "image": "registry.k8s.io/pause:3.10"}]}
        if host_network:
            spec["hostNetwork"] = True
        return {"apiVersion": "v1", "kind": "Pod", "metadata": {"name": "envoy-edge", "namespace": "envoy-gateway-system",
                                                                "labels": ENVOY_PEER}, "spec": spec}
    server = ["--dry-run=server", "--kubeconfig", API.kubeconfig, "--kube-context", "verify"]
    must(create(envoy(True), dry=False), "create an Envoy pod on host networking")
    r = connectivity(chart, "cilium", *server)
    case("a server-side render fails while muster's Gateway runs an Envoy pod on host networking",
         (0 if r.returncode != 0 and "runs with hostNetwork" in r.stderr else 1, r.stderr.strip()[-200:]))
    must(kubectl(["delete", "pod", "envoy-edge", "-n", "envoy-gateway-system", "--grace-period=0", "--force"]), "delete the Envoy pod")
    must(create(envoy(False), dry=False), "create an Envoy pod on pod networking")
    r = connectivity(chart, "cilium", *server)
    # This API server serves none of the chart's custom kinds (Cilium, Gateway
    # API, kagent, Kyverno), so Helm stops after the templates rendered, at
    # building the objects; what matters is that templating passed.
    passed = ("execution error" not in r.stderr and "hostNetwork" not in r.stderr
              and (r.returncode == 0 or "ensure CRDs are installed first" in r.stderr))
    case("a server-side render gets past the render check while muster's Gateway runs on pod networking",
         (0 if passed else 1, r.stderr.strip()[-200:]))


def prove_model_manager(chart):
    """Run last: it swaps the routing policies for those of another render."""
    routing = lambda d: (d["kind"] in ("ValidatingAdmissionPolicy", "ValidatingAdmissionPolicyBinding") and d["metadata"]["name"] == "agent-platform-tenant-model-routing") or (
        d["kind"] in ("MutatingAdmissionPolicy", "MutatingAdmissionPolicyBinding") and "modelconfig-llm-routing" in d["metadata"]["name"])
    anthropic = '[{"name": "anthropic", "provider": "Anthropic", "baseURL": "https://api.anthropic.com/v1", "match": "claude-*"}]'
    objs = [d for d in docs(connectivity(chart, "kubernetes", "--set-json", f"llmRouting.models={anthropic}",
                                         "--set", "components.model-manager.enabled=true", "--set", "components.modelServing.enabled=true",
                                         "--api-versions", "serving.kserve.io/v1alpha2")) if routing(d)]
    keep = {(d["kind"], d["metadata"]["name"]) for d in objs}
    for kind in ("MutatingAdmissionPolicyBinding", "MutatingAdmissionPolicy"):
        for line in must(kubectl(["get", kind.lower(), "-o", "name"]), f"list the {kind}s").split():
            name = line.split("/", 1)[1]
            if "modelconfig-llm-routing" in name and (kind, name) not in keep:
                must(kubectl(["delete", kind.lower(), name]), f"delete {kind} {name}")
    for d in objs:
        must(kubectl(["apply", "--server-side", "-f", "-"], yaml.safe_dump(d)), f"apply {d['kind']} {d['metadata']['name']}")

    # The swapped policies and the deletes, all in force (the previous render
    # fills in OpenAI in both namespaces too: the kagent case below shows it).
    API.settle(objs)
    case(f"model-manager serving, anthropic-only: an OpenAI ModelConfig at the listener's /v1 in {ORG_NS}", create(mc("local", ORG_NS, f"{LISTENER}/v1")))
    case(f"model-manager serving, anthropic-only: an OpenAI ModelConfig at the provider's URL in {ORG_NS}",
         create(mc("direct", ORG_NS, "https://api.openai.com/v1")), "agent-platform-tenant-model-routing")
    got = base_url(ORG_NS)
    case(f"model-manager serving, anthropic-only: an OpenAI ModelConfig without a baseUrl in {ORG_NS} gets the listener's /v1 ({got[1]})",
         (0 if got == (0, f"{LISTENER}/v1") else 1, str(got[1])))
    for ns in ("kagent", PUBLIC_NS):
        got = base_url(ns)
        case(f"model-manager serving, anthropic-only: an OpenAI ModelConfig without a baseUrl in {ns} keeps none ({got[1]})",
             (0 if got == (0, None) else 1, str(got[1])))


def main():
    global API
    meta_chart, chart = sys.argv[1:3]
    meta_chart = line_floor_copy(meta_chart)
    check_meta(meta_chart)
    check_broker_egress(chart)
    check_default(chart)
    k8s = check_egress(chart)
    policies = [d for d in k8s if d["kind"] in ("ValidatingAdmissionPolicy", "ValidatingAdmissionPolicyBinding",
                                                "MutatingAdmissionPolicy", "MutatingAdmissionPolicyBinding")]
    API = APIServer()
    try:
        must(kubectl(["apply", "--server-side", "-f", "-"], crds(meta_chart)), "install the CRDs")
        must(kubectl(["wait", "--for=condition=Established", "crd", "--all", "--timeout=60s"]), "wait for the CRDs")
        for n, labels in ((ORG_NS, {NEW: "payments"}), (TENANT_NS, {OLD: "acme"}), (PLAIN_NS, {}), ("kagent", {}), (PUBLIC_NS, {}),
                          (RELEASE_NS, {}), ("ate-system", {}), ("envoy-gateway-system", {})):
            must(create({"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": n, "labels": labels}}, dry=False), f"create namespace {n}")
        must(create(workerpool("kagent"), dry=False), "create the platform WorkerPool")
        for d in policies:
            must(kubectl(["apply", "--server-side", "-f", "-"], yaml.safe_dump(d)), f"apply {d['kind']} {d['metadata']['name']}")
        # Every policy and binding, not one of them (giantswarm/agent-platform#1291).
        API.settle(policies)
        prove_settle()
        prove_label(meta_chart, k8s)
        prove_platform_public_namespace()
        prove_netpol(k8s)
        prove_operator_scope()
        prove_migrate_scope(chart)
        prove_move_scope(chart)
        prove_worker_access()
        prove_render_check(chart)
        prove_model_manager(chart)
    finally:
        API.stop()
    failed = [n for ok, n in results if not ok]
    print(f"{len(results) - len(failed)}/{len(results)} cases as expected")
    if failed:
        fail("; ".join(failed))


if __name__ == "__main__":
    main()
