#!/usr/bin/env python3
"""Prove what the Agent Platform organizations' role and admission policies decide
(giantswarm/agent-platform#1267), on a local API server.

The connectivity chart renders, with agentPlatformOrganizations.enabled, the
ClusterRole agent-platform:organizations-admin and the
ValidatingAdmissionPolicies of templates/organizations/admission.yaml and
substrate/tenant-workers-admission.yaml. This script renders them, starts an
API server (tests/apiserver.py: envtest's etcd and kube-apiserver, RBAC on,
no controllers), installs the CRDs of what the policies hold
(Organization from the meta chart's agentPlatformOrganizations.organizationCRD,
Flux's HelmRelease, OCIRepository and Kustomization, kagent's EgressPolicy,
Substrate's WorkerPool, muster's MCPServer, Kyverno's PolicyException), the
three tenant roles and
every rendered policy, and writes as the people and controllers involved with
server-side dry runs. Every refusal must name the policy (or RBAC) that
refuses it, and each refusal has a passing twin that differs only in what the
policy holds:

- organizations-admin (by ClusterRoleBinding) creates Organizations and binds
  user and editor in organization namespaces, nothing else there, and
  no RoleBinding elsewhere, nor does one bound by a RoleBinding; a
  cluster-admin is not held; an organization admin binds no
  organizations-admin;
- an Organization with the Agent Platform enabled has a name that makes
  public-agents-<name> a namespace name: at most 49 characters;
- an Organization's Agent Platform, once enabled, is not switched off: no
  write sets spec.capabilities.agentPlatform.enabled to false or removes it,
  spec.capabilities.agentPlatform or spec.capabilities, a cluster-admin's
  neither; an Organization without it is not held;
- an editor reads and never writes the agent chart's OCIRepository;
- an organization admin writes the organization's muster MCPServers (its
  connectors), an editor only reads them, neither in another organization
  (giantswarm/giantswarm#39603);
- the operator's ServiceAccount creates only the namespaces
  agents-<organization> and public-agents-<organization> with the labels,
  space: public on the public one only and no other value, writes its
  objects in the public namespace as in the private one, deletes only
  labelled ones, writes RoleBindings
  only in organization namespaces, and Kustomizations and ServiceAccounts in
  the Flux namespace only when labelled with the organization's UID; a
  Kustomization there is named agents-<organization> or
  public-agents-<organization> of the organization it labels, runs as the
  ServiceAccount of its own name, applies into the namespace of its own name,
  and applies the path that follows its name: the organization's path, or its
  public/ for the public namespace (giantswarm/giantswarm#39707); the
  operator binds a Flux-namespace ServiceAccount only in the namespace of its
  name;
- the operator brings back the organization label of agents-<organization>
  or public-agents-<organization> whose stored object lost it or has it
  empty, with space: public on the public one at once, while the namespace
  keeps the organization's UID label; not a label that does not match the
  name, not a changed UID, not on a namespace without the UID label, and a
  cluster-admin still not (giantswarm/giantswarm#39715);
- agent-platform:organization-flux, bound there, lets the organization's Flux
  ServiceAccount write the organization's kinds (muster MCPServers among
  them) in its namespace only, and
  bind no role but user and editor; the public namespace's Flux
  ServiceAccount is held as the private one;
- a Secret the organization's Kustomization applied is replaced by no one but
  that Kustomization's ServiceAccount; a server-side dry run of the
  replacement, which agent-manager runs as the person before mode commit
  writes git, is admitted (giantswarm/agent-platform#1527);
- only the operator sets, changes or removes the organization labels and
  the space label, through namespaces/status and namespaces/finalize too,
  and creates a namespace named agents-* or public-agents-*;
- on an Organization the operator adds and removes its finalizer and writes
  the status, and changes nothing else of it; the status keeps the public
  namespace it writes (status.capabilities.agentPlatform.publicNamespace, in
  the Organization CRD from organization-operator v2.3.0);
- in an organization namespace only the operator writes a RoleBinding to
  agent-platform:admin (an admin binds user and editor, not admin; a
  cluster-admin is held too), and the namespace controller deletes one in a
  terminating namespace (giantswarm/giantswarm#39501);
- a RoleBinding there binds no system: identity and no ServiceAccount of
  another namespace, but the operator's RoleBinding agent-platform:everyone
  to agent-platform:platform-user, with exactly the installation's
  "everyone" (tenants.platform.users), in a namespace labelled space: public,
  which RBAC lets the operator bind (giantswarm/giantswarm#39641): with the
  default system:authenticated; with an OIDC everyone group, which stays an
  ordinary group (the operator's admins binding, an admin's and git's member
  bindings of it are admitted); with a ServiceAccount everyone, a system:
  identity compared as its User name, which no member binding names in its
  own namespace either; the garbage collector removes the finalizer of a foreground
  deletion of the everyone binding, and changes no subject of it;
- the operator binds each ServiceAccount of its bindings (the binding map)
  to one of its own ClusterRoles, by a RoleBinding named after it, in
  organization namespaces only, and a ClusterRole of the map to its own
  ServiceAccounts only: each credential provider with its Secret reader
  (giantswarm/agent-platform#1269), and agent-manager with its release reader
  (agentPlatformOrganizations.approvalReader, which the meta chart derives
  with tool approval on, giantswarm/giantswarm#39706) and with
  credential-api:manager, each by its own RoleBinding, connector-manager
  with credential-api:manager in the same RoleBinding as agent-manager and
  with no subject of another ClusterRole (credentialApi.managers, which the
  meta chart derives with credential-api on), credential-api's ServiceAccount
  with credential-api:writer alone, and muster with its Secret reader
  (agentPlatformOrganizations.musterSecretReader, which the meta chart
  derives with muster on); a cluster-admin binds
  none of them there, nor does an organization admin, whom RBAC lets bind
  the release reader (the admin holds get on HelmReleases);
- a muster MCPServer in an organization namespace names only
  tenant-credential-* Secrets of its own namespace, as headersFrom and as
  either clientCredentialsSecretRef, for every writer
  (agent-platform-tenant-credential-refs); outside them it is not held;
- the connectivity release's writer (the platform's tenant ServiceAccount, a
  cluster-admin) creates agent-manager's Kustomization reader, a Role and its
  RoleBinding in the Flux namespace (agentPlatformOrganizations.kustomizationReader,
  giantswarm/giantswarm#39600): no organization policy holds them;
- an organization admin's Secret delete is answered with a Status, never the
  Secret: a delete the API server would answer with it (Orphan, Foreground,
  orphanDependents, a finalizer, also one the admin's own update added) is
  refused; the Flux prune, the namespace controller and the garbage
  collector stay admitted (giantswarm/agent-platform#1355), the namespace
  controller's DeleteCollection also while a finalizer holds a Secret, and a
  requester who may not get Secrets deletes no such collection
  (giantswarm/agent-platform#1362);
- the HelmRelease field lock, also for the organization's Flux ServiceAccount;
- an Organization with the Agent Platform enabled is deleted only with
  prune: enabled, and one applied
  from git only once its delete pull request merged (AgentPlatformOrphaned,
  reason DeleteMerged); any other Organization is not held;
- the EgressPolicy floor;
- the operator's copies are the operator's;
- the sandbox shape holds with a Kyverno PolicyException for agents-* in place;
- in the kagent namespace the operator creates and updates (adopts) the agent
  chart's OCIRepository agent, deletes none and writes no other object of its
  scope's kinds there (another OCIRepository, a network policy);
- the platform public namespace public-agents (giantswarm/giantswarm#39639),
  which carries no organization label: a cluster-admin creates it (no
  organization namespace rule holds the name); the HelmRelease lock and the
  credential-reference rule refuse there what they refuse in the kagent
  namespace, and kagent's own release passes in the kagent namespace only;
  the operator writes there its four kinds (Harnesses, WorkerPools, network
  policies, the OCIRepository) and no other kind its scope holds, the
  WorkerPool's ServiceAccount by its name and no other ServiceAccount and no
  RoleBinding; a WorkerPool there is a copy of the platform pool but for
  replicas, for the operator too, only the operator writes one, only
  Substrate's controllers write a worker, and no one execs into a worker;
- Substrate's conversion Job (ate-system:ate-convert, the 1.x to 2.0 upgrade's
  crds prepare and restore) deletes and creates the operator's WorkerPool
  copies in the organization namespaces and public-agents, and no other copy
  or worker; kubernetes-admin stays refused.

Needs helm (gsoci.azurecr.io), openssl, PyYAML and github.com on the first run
(the envtest binaries, the Flux install manifest, the Kyverno CRD). HELM
selects the binary.

Usage: verify-organization-admission.py META_CHART CONNECTIVITY_CHART
"""
import importlib.util
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.request

import yaml

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from apiserver import APIServer  # noqa: E402

_spec = importlib.util.spec_from_file_location("components_charts", os.path.join(HERE, "verify-components-charts.py"))
cc = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(cc)

HELM = os.environ.get("HELM", "helm")
FLUX_INSTALL = "https://github.com/fluxcd/flux2/releases/download/{v}/install.yaml"
KYVERNO_VERSION = "v1.19.1"  # the kyverno CLI CI installs (.circleci/custom.yml)
KYVERNO_CRD = "https://raw.githubusercontent.com/kyverno/kyverno/{v}/config/crds/kyverno/kyverno.io_policyexceptions.yaml"

RELEASE_NS = "agent-platform"
FLUX_NS = "flux-giantswarm"
FLUX_SOURCE = "management-clusters-fleet"  # the installation's GitRepository
SOPS_KEY = "sops-keys"  # the installation's SOPS key Secret, the chart's default
ORG_PATHS = "./agent-platform/organizations/"  # agentPlatformOrganizations.fluxPathPrefix, the chart's default
API_HOST = "api.acme.example.io"
POOL = "kagent-default"
OP = f"system:serviceaccount:{RELEASE_NS}:agent-platform-operator"
FLUX_SA = f"system:serviceaccount:{FLUX_NS}:agents-payments"  # named after ORG, as the operator names it
PUBLIC_FLUX_SA = f"system:serviceaccount:{FLUX_NS}:public-agents-payments"  # named after PUBLIC
SOURCE_CONTROLLER = f"system:serviceaccount:{FLUX_NS}:source-controller"
NS_CONTROLLER = "system:serviceaccount:kube-system:namespace-controller"
PERSON = "jose"  # with system:masters: a cluster-admin
KUBE_ADMIN = "kubernetes-admin"  # the kubeadm admin, with system:masters: a cluster-admin
# Substrate's conversion Job (ate-convert), which moves every WorkerPool to
# ate.dev/v1 in the 1.x to 2.0 upgrade: crds prepare deletes them, crds restore
# creates them again.
CONVERT = "system:serviceaccount:ate-system:ate-convert"
ALICE = "alice"  # organizations-admin by ClusterRoleBinding (platform staff)
CAROL = "carol"  # organizations-admin by a RoleBinding in PLAIN
BOB = "bob"  # agent-platform:editor in the organization namespace

ORG = "agents-payments"
PUBLIC = "public-agents-payments"  # payments' public namespace (giantswarm/giantswarm#39641)
PUBLIC2 = "public-agents-billing"  # billing's, whose everyone binding is being deleted
ORG2 = "agents-billing"
OLD = "agents-old"  # terminating
PLAIN = "team-a"
# The stored namespaces the operator's label repair meets (giantswarm/giantswarm#39715).
LOST = "agents-lost"  # lost its organization label, kept its UID label
LOST_PUBLIC = "public-agents-lost"  # an empty organization label, no space label, its UID label kept
STRAY = "agents-stray"  # an organization's name, neither label: not an organization namespace
NO_UID = "agents-nouid"  # lost its UID label: not the organization's
EMPTY_UID = "agents-emptyuid"  # an empty UID label, no organization label: not the organization's
# The platform public namespace (giantswarm/giantswarm#39639), a fixed name,
# no organization label; ERIN is a platform editor there and in kagent.
PLATFORM_PUBLIC = "public-agents"
ERIN = "erin"
# tenants.platform.kagentRelease: kagent's own HelmRelease in the kagent
# namespace and the group that deploys it.
KAGENT_RELEASE = ["--set", "tenants.platform.kagentRelease.name=kagent", "--set", "tenants.platform.kagentRelease.writers[0].kind=Group",
                  "--set", "tenants.platform.kagentRelease.writers[0].name=fog-deployers"]
# The credential providers in Substrate's namespace and their Secret readers.
SUBSTRATE_NS = "ate-system"
PROVIDER, READER = "k8s-credential-provider", "k8s-credential-provider-secret-reader"
PLUGIN, PLUGIN_READER = "google-access-token-credential-provider", "google-access-token-credential-provider-secret-reader"
# agent-manager's ServiceAccount and its release reader, as the meta chart
# derives the pair with tool approval on (agent-platform.operator.approvalReader).
AGENT_MANAGER, AM_READER = "agent-manager", "agent-manager-helmrelease-reader"
APPROVAL_READER = ["--set-json", "agentPlatformOrganizations.approvalReader=" + json.dumps(
    {"clusterRole": AM_READER, "serviceAccount": {"namespace": RELEASE_NS, "name": AGENT_MANAGER}})]
# The credential-api managers, as the meta chart derives them with
# credential-api, agent-manager and connector-manager on
# (agent-platform.operator.credentialApiManagers): credential-api:manager, a
# second ClusterRole of agent-manager's ServiceAccount, which the operator
# binds to both managers by one RoleBinding.
CREDENTIAL_API_MANAGER = "credential-api:manager"
CONNECTOR_MANAGER = "connector-manager"
CREDENTIAL_API_MANAGERS = ["--set-json", "credentialApi.managers=" + json.dumps(
    [{"namespace": RELEASE_NS, "name": AGENT_MANAGER}, {"namespace": RELEASE_NS, "name": CONNECTOR_MANAGER}])]
# muster's Secret reader, as the meta chart derives it with muster on
# (agent-platform.operator.musterSecretReader): muster reads the key a
# connector of the organization names.
# credential-api's ServiceAccount, which the meta chart binds to
# credential-api:writer beside the managers (credentialApi.serviceAccount.name
# in credentialApi.namespace, their defaults here): it writes the Secret of a
# manager's operation by impersonating the person.
CREDENTIAL_API_NS, CREDENTIAL_API, CREDENTIAL_API_WRITER = "agent-platform-credential-api", "credential-api", "credential-api:writer"
MUSTER, MUSTER_READER = "muster", "muster-secret-reader"
MUSTER_READER_PAIR = ["--set-json", "agentPlatformOrganizations.musterSecretReader=" + json.dumps(
    {"clusterRole": MUSTER_READER, "serviceAccount": {"namespace": RELEASE_NS, "name": MUSTER}})]
# The reference rule of the organization namespaces (tenants/egress-policy-admission.yaml):
# muster's MCPServers name only tenant-credential-* Secrets of their own namespace.
REFS = "agent-platform-tenant-credential-refs"
# agent-manager's Kustomization reader in the Flux namespace, as the meta
# chart derives its ServiceAccount (agent-platform.agentManager.kustomizationReader),
# and the writer of the connectivity release: the tenant ServiceAccount that
# helm-controller impersonates, a cluster-admin.
AM_KUSTOMIZATION_READER = "agent-manager-kustomization-reader"
KUSTOMIZATION_READER = ["--set-json", "agentPlatformOrganizations.kustomizationReader=" + json.dumps(
    {"serviceAccount": {"namespace": RELEASE_NS, "name": AGENT_MANAGER}})]
TENANT = f"system:serviceaccount:{RELEASE_NS}:agent-platform-flux"
UID ="6c1f9a52-0d7e-4b3a-9a51-2f4f0e1a2b3c"
LABELS = {"agent-platform.giantswarm.io/organization": "payments", "agent-platform.giantswarm.io/organization-uid": UID}
SPACE = "agent-platform.giantswarm.io/space"  # public on an organization's public namespace, absent on the private one
# An installation's OIDC everyone groups (tenants.platform.users) in place of
# the default system:authenticated, which the system: rule already refuses.
OIDC_EVERYONE = [{"apiGroup": "rbac.authorization.k8s.io", "kind": "Group", "name": "oidc:everyone"},
                 {"apiGroup": "rbac.authorization.k8s.io", "kind": "Group", "name": "oidc:contractors"}]
# An everyone that is a ServiceAccount of an organization namespace: no
# installation's choice, but the policy compares RBAC identities, and a
# ServiceAccount is also its User name.
SA_EVERYONE = [{"kind": "ServiceAccount", "name": "ci", "namespace": "agents-payments"}]
FINALIZER = "agent-platform.giantswarm.io/erasure"  # the operator's, on an Organization
OBJECT_LABEL = "agent-platform.giantswarm.io/organization-object"

API = None
results = []


def fail(msg):
    sys.exit(f"FAIL: {msg}")


def run(cmd):
    return subprocess.run(cmd, capture_output=True, text=True)


# ---- the render --------------------------------------------------------------

def render(chart, *extra):
    # The operator's names, which the meta chart derives onto this release.
    operator = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixtures", "organizations-operator-values.yaml")
    return run([HELM, "template", "t", chart, "--namespace", RELEASE_NS,
                "--set", "ingress.parentRefs[0].name=x", "--set", "kagent.harness.snapshotLocation=s3://a/b",
                "--set", "kagent.database.postgres.readWriteConnectionStringSecretRef.name=kagent-db", "--set", "substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-db", "--set", "kagent.namespaceOverride=kagent",
                "--set", "components.kagent.enabled=true", "-f", operator, *extra])


ON = ["--set", "agentPlatformOrganizations.enabled=true", "--set", f"agentPlatformOrganizations.fluxNamespace={FLUX_NS}",
      "--set", f"agentPlatformOrganizations.apiHostnames[0]={API_HOST}",
      # An organization's ModelConfigs go through the llm listener (giantswarm/agent-platform#1268).
      "--set", "llmRouting.enabled=true", "--api-versions", "admissionregistration.k8s.io/v1/MutatingAdmissionPolicy",
      "--set", f"agentPlatformOrganizations.fluxSource.name={FLUX_SOURCE}"]  # last: ON[:-2] drops it
SUBSTRATE = ["--set", "components.substrate.enabled=true", "--set", "components.substrate-crds.enabled=true"]


def docs(r):
    if r.returncode != 0:
        fail(f"the render failed:\n{r.stderr}")
    return [d for d in yaml.safe_load_all(r.stdout) if d]


def organization_objects(objs):
    return [d for d in objs if d["metadata"]["name"].startswith(("agent-platform-organization", "agent-platform-organizations-admin",
                                                                  f"agent-platform-{PLATFORM_PUBLIC}-"))
            or d["metadata"]["name"] in ("agent-platform:organizations-admin", "agent-platform:organization-flux", "agent-platform:organization-everyone")]


# The policies of the kagent namespace that hold the platform public namespace
# by name too (tenants/platform-helmreleases.yaml, platform-tenant-credential-refs.yaml,
# platform-tenant-session-credentials.yaml).
PLATFORM_POLICIES = ("agent-platform-platform-helmreleases", "agent-platform-platform-tenant-credential-refs",
                     "agent-platform-platform-tenant-session-credentials")


def check_render(chart):
    off = organization_objects(docs(render(chart, *SUBSTRATE)))
    if off:
        fail(f"agentPlatformOrganizations.enabled off renders {[d['metadata']['name'] for d in off]}")
    print("ok:  off, no organization role or policy renders")
    r = render(chart, *ON, "--set", "components.kagent.enabled=false")
    if r.returncode == 0 or "agentPlatformOrganizations.enabled needs kagent" not in r.stderr:
        fail(f"agentPlatformOrganizations.enabled with kagent off renders, or fails for another reason:\n{r.stderr}")
    print("ok:  on with kagent off, the render fails naming kagent")
    r = render(chart, *ON[:4], *ON[6:])
    if r.returncode == 0 or "agentPlatformOrganizations.enabled needs the installation's Kubernetes API hostnames" not in r.stderr:
        fail(f"agentPlatformOrganizations.enabled without apiHostnames and global.domain renders, or fails for another reason:\n{r.stderr}")
    print("ok:  on without apiHostnames and global.domain, the render fails naming the keys")
    floor = [d for d in docs(render(chart, *ON[:4], *ON[6:], "--set", "global.domain=acme.example.io"))
             if d["kind"] == "ValidatingAdmissionPolicy" and d["metadata"]["name"] == "agent-platform-organization-egress-floor"]
    if not floor or "'api.acme.example.io'" not in yaml.safe_dump(floor[0]):
        fail("with global.domain and no apiHostnames, the EgressPolicy floor does not name api.<global.domain>")
    print("ok:  with global.domain, the EgressPolicy floor names api.<global.domain>")
    no_substrate = {d["metadata"]["name"] for d in organization_objects(docs(render(chart, *ON)))}
    if {"agent-platform-organization-workers", "agent-platform-organization-workerpool-copy"} & no_substrate:
        fail("the organization workers' policies render with Substrate off")
    print("ok:  on with Substrate off, no workers policy renders")
    objs = docs(render(chart, *ON, *SUBSTRATE, *APPROVAL_READER, *CREDENTIAL_API_MANAGERS, *MUSTER_READER_PAIR, *KAGENT_RELEASE, *KUSTOMIZATION_READER))
    # Written in the Flux namespace by the release's writer
    # (prove_kustomization_reader), not installed with the policies.
    kustomization_reader = [d for d in objs if d["metadata"]["name"] == AM_KUSTOMIZATION_READER]
    if sorted(d["kind"] for d in kustomization_reader) != ["Role", "RoleBinding"]:
        fail(f"on with agentPlatformOrganizations.kustomizationReader, the Role and RoleBinding {AM_KUSTOMIZATION_READER} do not render")
    roles = [d for d in objs if d["kind"] == "ClusterRole" and d["metadata"]["name"] in
             ("agent-platform:user", "agent-platform:editor", "agent-platform:admin", "agent-platform:organizations-admin",
              "agent-platform:organization-flux", "agent-platform-tenant-flux", "agent-platform:organization-everyone", AM_READER)]
    if AM_READER not in {d["metadata"]["name"] for d in roles}:
        fail(f"on with agentPlatformOrganizations.approvalReader, {AM_READER} does not render")
    # The operator's `bind` on agent-platform:platform-user, asked of RBAC
    # without the test's system:masters.
    roles += [d for d in objs if d["kind"] == "ClusterRoleBinding" and d["metadata"]["name"] == "agent-platform:organization-everyone"]
    if "agent-platform:organization-flux" not in {d["metadata"]["name"] for d in roles}:
        fail("on with fluxNamespace, agent-platform:organization-flux does not render")
    no_flux = docs(render(chart, *ON[:2], *ON[4:]))
    if any(d["metadata"]["name"] == "agent-platform:organization-flux" for d in no_flux):
        fail("agent-platform:organization-flux renders without fluxNamespace")
    print("ok:  agent-platform:organization-flux renders with fluxNamespace only")
    r = render(chart, *ON[:-2])
    if r.returncode == 0 or "agentPlatformOrganizations.fluxSource.name is required with fluxNamespace" not in r.stderr:
        fail(f"fluxNamespace without fluxSource.name renders, or fails for another reason:\n{r.stderr}")
    print("ok:  fluxNamespace without fluxSource.name: the render fails naming the key")
    for prefix in ("", "./agent-platform/organizations", "agent-platform/organizations/", "./agent-platform/../organizations/", "./agent-platform//organizations/"):
        r = render(chart, *ON, "--set-string", f"agentPlatformOrganizations.fluxPathPrefix={prefix}")
        if r.returncode == 0 or "agentPlatformOrganizations.fluxPathPrefix" not in r.stderr:
            fail(f"fluxPathPrefix {prefix!r} renders, or fails for another reason:\n{r.stderr}")
    print("ok:  a fluxPathPrefix that is not ./<segments>/ fails the render naming the key")
    # Secret deletes are held in every namespace, organizations on or off
    # (tests/verify-secret-deletes.py proves it outside them): installed here
    # for the organization namespaces' cases.
    policies = [d for d in organization_objects(objs) if d["kind"] not in ("ClusterRole", "ClusterRoleBinding")]
    secret_deletes = [d for d in objs if d["metadata"]["name"] == "agent-platform-secret-deletes"]
    if sorted(d["kind"] for d in secret_deletes) != ["ValidatingAdmissionPolicy", "ValidatingAdmissionPolicyBinding"]:
        fail("agent-platform-secret-deletes and its binding do not render with organizations on")
    policies += secret_deletes
    platform = [d for d in objs if d["metadata"]["name"] in PLATFORM_POLICIES]
    if len(platform) != 2 * len(PLATFORM_POLICIES):
        fail(f"the policies {PLATFORM_POLICIES} and their bindings do not render with organizations on: {[d['metadata']['name'] for d in platform]}")
    policies += platform
    refs = [d for d in objs if d["metadata"]["name"] == REFS]
    if sorted(d["kind"] for d in refs) != ["ValidatingAdmissionPolicy", "ValidatingAdmissionPolicyBinding"]:
        fail(f"{REFS} and its binding do not render with organizations on")
    policies += refs
    # The sandbox shape is admission's own object, not Kyverno's: a
    # PolicyException excepts from Kyverno policies only.
    for name in ("agent-platform-organization-workers", "agent-platform-organization-workerpool-copy",
                 f"agent-platform-{PLATFORM_PUBLIC}-workers", f"agent-platform-{PLATFORM_PUBLIC}-workerpool-copy"):
        kinds = {(d["apiVersion"], d["kind"]) for d in policies if d["metadata"]["name"] == name}
        if kinds != {("admissionregistration.k8s.io/v1", "ValidatingAdmissionPolicy"), ("admissionregistration.k8s.io/v1", "ValidatingAdmissionPolicyBinding")}:
            fail(f"{name} renders as {sorted(kinds)}, not a ValidatingAdmissionPolicy and its binding")
    for d in policies:
        if d["kind"] == "ValidatingAdmissionPolicyBinding" and d["spec"].get("validationActions") != ["Deny"]:
            fail(f"{d['metadata']['name']}: validationActions {d['spec'].get('validationActions')}, not [Deny]")
        if d["kind"] == "ValidatingAdmissionPolicy" and d["spec"].get("failurePolicy") != "Fail":
            fail(f"{d['metadata']['name']}: failurePolicy {d['spec'].get('failurePolicy')}, not Fail")
    # The subjects policy and its binding of an installation whose everyone
    # is OIDC groups (prove_everyone_oidc applies them last).
    others = {}
    for what, users in (("oidc", OIDC_EVERYONE), ("sa", SA_EVERYONE)):
        others[what] = [d for d in docs(render(chart, *ON, *SUBSTRATE, *APPROVAL_READER, *CREDENTIAL_API_MANAGERS, *MUSTER_READER_PAIR, "--set-json", f"tenants.platform.users={json.dumps(users)}"))
                        if d["metadata"]["name"] == "agent-platform-organization-rolebinding-subjects"]
        if sorted(d["kind"] for d in others[what]) != ["ValidatingAdmissionPolicy", "ValidatingAdmissionPolicyBinding"]:
            fail(f"agent-platform-organization-rolebinding-subjects does not render with tenants.platform.users {users}")
    # The operator's policies of an installation whose agent-manager runs in
    # the Flux namespace (prove_reader_in_flux_namespace applies them last).
    shared = json.dumps({"clusterRole": AM_READER, "serviceAccount": {"namespace": FLUX_NS, "name": AGENT_MANAGER}})
    others["flux-shared"] = [d for d in docs(render(chart, *ON, *SUBSTRATE, "--set-json", f"agentPlatformOrganizations.approvalReader={shared}"))
                             if d["metadata"]["name"] in ("agent-platform-organization-operator-objects", "agent-platform-organization-rolebinding-subjects")]
    if len(others["flux-shared"]) != 4:
        fail("the operator's policies do not render with agent-manager in the Flux namespace")
    others["kustomization-reader"] = kustomization_reader
    return roles, policies, others


# ---- the CRDs ----------------------------------------------------------------

def fetch(url):
    for attempt in range(3):
        try:
            with urllib.request.urlopen(url, timeout=120) as r:
                return r.read().decode()
        except OSError as e:
            if attempt == 2:
                fail(f"download {url}: {e}")
            time.sleep(5)


def crds(meta, tmp):
    """The CRDs, as one multi-document YAML."""
    # The Organization CRD as the meta chart installs it on a cluster without
    # KaaS (agentPlatformOrganizations.organizationCRD.enabled).
    r = run([HELM, "template", "t", meta, "--set", "agentPlatformOrganizations.organizationCRD.enabled=true"])
    organization = [d for d in docs(r) if d["kind"] == "CustomResourceDefinition" and d["metadata"]["name"] == "organizations.security.giantswarm.io"]
    if len(organization) != 1:
        fail("the meta chart with agentPlatformOrganizations.organizationCRD.enabled renders no Organization CRD")
    out = [yaml.safe_dump(organization[0])]
    flux = open(os.path.join(meta, "charts", "flux-engine", "crds", "flux.yaml")).read()
    out.append(flux)
    version = re.search(r"--version=(v\d+\.\d+\.\d+)", flux).group(1)
    install = [d for d in yaml.safe_load_all(fetch(FLUX_INSTALL.format(v=version))) if d]
    out += [yaml.safe_dump(d) for d in install if d["kind"] == "CustomResourceDefinition" and d["metadata"]["name"] == "kustomizations.kustomize.toolkit.fluxcd.io"]
    values = yaml.safe_load(open(os.path.join(meta, "values.yaml")))
    for name, keep in (("kagent-crds", ("egresspolicies.api.kagent.dev", "harnesses.api.kagent.dev", "agents.api.kagent.dev",
                                        "agenttemplates.api.kagent.dev", "remotemcpservers.api.kagent.dev")),
                       ("substrate-crds", ("workerpools.ate.dev",))):
        component = values["components"][name]
        floor = re.match(r"^>=\s*(\S+)", component["versionRange"]).group(1)
        r = run([HELM, "template", "t", f"{component['repository']}/{name}", "--version", floor])
        if r.returncode != 0:
            fail(f"helm template {name} {floor}:\n{r.stderr}")
        out += [yaml.safe_dump(d) for d in yaml.safe_load_all(r.stdout) if d and d.get("metadata", {}).get("name") in keep]
    component = values["components"]["muster"]
    url = f"{component['repository']}/{component['chart']}"
    floor = cc.floor_chart("muster", url, component["versionRange"])
    r = run([HELM, "show", "crds", url, "--version", floor])
    if r.returncode != 0:
        fail(f"helm show crds muster {floor}:\n{r.stderr}")
    out += [yaml.safe_dump(d) for d in yaml.safe_load_all(r.stdout) if d and d.get("metadata", {}).get("name") == "mcpservers.muster.giantswarm.io"]
    out.append(fetch(KYVERNO_CRD.format(v=KYVERNO_VERSION)))
    return "\n---\n".join(out)


# ---- writes ------------------------------------------------------------------

def kubectl(args, stdin=None, as_=None, groups=("system:masters",)):
    return API.kubectl(args, stdin=stdin, as_=as_, groups=groups)


def must(rc_out, what):
    rc, out = rc_out
    if rc != 0:
        fail(f"{what}:\n{out}")
    return out


def create(obj, as_=None, groups=("system:masters",), dry=True):
    return kubectl(["create", "-f", "-"] + (["--dry-run=server"] if dry else []), yaml.safe_dump(obj), as_, groups)


def patch(kind, name, ns, body, as_=None, groups=("system:masters",)):
    args = ["patch", kind, name, "--type=merge", "-p", json.dumps(body), "--dry-run=server"] + (["-n", ns] if ns else [])
    return kubectl(args, None, as_, groups)


def replace(obj, as_=None, groups=("system:masters",), dry=True):
    """An update without a resourceVersion: what a writer who may not read the object sends."""
    return kubectl(["replace", "-f", "-"] + (["--dry-run=server"] if dry else []), yaml.safe_dump(obj), as_, groups)


def delete(kind, name, ns, as_=None, groups=("system:masters",), cascade=None):
    args = ["delete", kind, name, "--dry-run=server", "--wait=false"] + (["-n", ns] if ns else [])
    args += [f"--cascade={cascade}"] if cascade else []
    return kubectl(args, None, as_, groups)


def can_i(verb, resource, ns, as_):
    """The authorizer's answer (a SubjectAccessReview): "yes" or "no"."""
    rc, out = kubectl(["auth", "can-i", verb, resource, "-n", ns], None, as_, ())
    if rc not in (0, 1):
        fail(f"kubectl auth can-i {verb} {resource} as {as_}:\n{out}")
    return "yes" if rc == 0 else "no"


def sar(user, verb, group, resource, ns, groups=()):
    """The authorizer's answer for a kind the API server need not serve."""
    review = {"apiVersion": "authorization.k8s.io/v1", "kind": "SubjectAccessReview",
              "spec": {"user": user, "groups": list(groups),
                       "resourceAttributes": {"verb": verb, "group": group, "resource": resource, "namespace": ns}}}
    out = must(kubectl(["create", "-f", "-", "-o", "json"], yaml.safe_dump(review)), f"SubjectAccessReview {verb} {resource} as {user}")
    return "yes" if json.loads(out)["status"].get("allowed") else "no"


def case(name, rc_out, by=None, msg=None):
    """by=None: admitted. by=<policy>: refused by that ValidatingAdmissionPolicy,
    with msg in its message when given; by=(<policy>, ...): refused by one of
    them (the API server reports one refusing policy, in no fixed order).
    by='RBAC:<text>': refused by the
    authorizer with that text; by='API:<text>': refused with that text by the
    API server itself (a registry check) or by a policy expression that fails
    to evaluate."""
    rc, out = rc_out
    last = out.strip().splitlines()[-1] if out.strip() else ""
    if by is None:
        ok = rc == 0
    elif isinstance(by, str) and by.startswith(("RBAC:", "API:")):
        ok = rc != 0 and by.split(":", 1)[1] in out
    else:
        # The policy's own message, not an evaluation error: an expression
        # that fails to evaluate refuses too (failurePolicy Fail), naming
        # the policy, and would read as the refusal under test.
        policies = by if isinstance(by, tuple) else (by,)
        ok = (rc != 0 and any(f"ValidatingAdmissionPolicy '{p}'" in out for p in policies) and "denied request" in out
              and "resulted in error" not in out and "failed expression" not in out and (msg is None or msg in out))
    results.append((ok, name))
    print(("ok:  " if ok else "FAIL:"), name, "|", last)


def ns(name, labels=None):
    return {"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": name, "labels": labels or {}}}


def rb(name, namespace, role="agent-platform:editor", subjects=None, kind="ClusterRole"):
    return {"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "RoleBinding", "metadata": {"name": name, "namespace": namespace},
            "roleRef": {"apiGroup": "rbac.authorization.k8s.io", "kind": kind, "name": role},
            "subjects": subjects if subjects is not None else [{"apiGroup": "rbac.authorization.k8s.io", "kind": "Group", "name": "acme-devs"}]}


def crb(name, role, user):
    return {"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "ClusterRoleBinding", "metadata": {"name": name},
            "roleRef": {"apiGroup": "rbac.authorization.k8s.io", "kind": "ClusterRole", "name": role},
            "subjects": [{"apiGroup": "rbac.authorization.k8s.io", "kind": "User", "name": user}]}


def org(name, enabled=True, prune=None, finalizers=None):
    """An Organization (cluster-scoped). enabled=None: no
    spec.capabilities.agentPlatform, a KaaS-only organization."""
    meta = {"name": name}
    if prune:
        meta["annotations"] = {"kustomize.toolkit.fluxcd.io/prune": prune}
    if finalizers:
        meta["finalizers"] = finalizers
    spec = {} if enabled is None else {"capabilities": {"agentPlatform": {"enabled": enabled}}}
    return {"apiVersion": "security.giantswarm.io/v1alpha1", "kind": "Organization", "metadata": meta, "spec": spec}


# The organizations the operator judges applied from git, by the status it
# writes: name -> (AgentPlatformOrphaned status, reason).
ORPHANED = {"in-git": ("False", "InInventory"), "lost": ("True", "MissingFromGit"), "merged": ("True", "DeleteMerged")}


def set_orphaned(name, status, reason):
    condition = {"type": "AgentPlatformOrphaned", "status": status, "reason": reason, "message": "test",
                 "lastTransitionTime": "2026-01-01T00:00:00Z"}
    args = ["patch", "organization", name, "--subresource=status", "--type=merge",
            "-p", json.dumps({"status": {"conditions": [condition]}})]
    must(kubectl(args), f"set AgentPlatformOrphaned {status}/{reason} on {name}")


def helmrelease(name, namespace, **spec_extra):
    spec = {"interval": "10m", "chartRef": {"kind": "OCIRepository", "name": "agent"}, "serviceAccountName": "kagent-flux",
            "values": {"agent": {"name": name}}}
    spec.update(spec_extra)
    return {"apiVersion": "helm.toolkit.fluxcd.io/v2", "kind": "HelmRelease", "metadata": {"name": name, "namespace": namespace},
            "spec": {k: v for k, v in spec.items() if v is not None}}


def kustomization(name, namespace, uid=True, organization=None):
    """An organization's Kustomization as the operator writes it: named after
    one of the organization's namespaces (agents-<organization>, or
    public-agents-<organization> for its public namespace), labelled with the
    organization, running as the Flux ServiceAccount of that name, applying
    the organization's path (its public/ for the public namespace) into that
    namespace. organization: a label other than the name's."""
    public = name.startswith("public-agents-")
    organization = organization or (name.removeprefix("public-agents-") if public else
                                    name.split("-", 1)[1] if name.startswith("agents-") else name)
    meta = {"name": name, "namespace": namespace,
            "labels": {"agent-platform.giantswarm.io/organization": organization}}
    if uid:
        meta["labels"]["agent-platform.giantswarm.io/organization-uid"] = UID
    path = f"{ORG_PATHS}{organization}" + ("/public" if public else "")
    return {"apiVersion": "kustomize.toolkit.fluxcd.io/v1", "kind": "Kustomization", "metadata": meta,
            "spec": {"interval": "10m", "prune": True, "path": path, "serviceAccountName": name, "targetNamespace": name,
                     "sourceRef": {"kind": "GitRepository", "name": FLUX_SOURCE, "namespace": namespace},
                     "decryption": {"provider": "sops", "secretRef": {"name": SOPS_KEY}}}}


def sa(name, namespace, uid=True):
    meta = {"name": name, "namespace": namespace}
    if uid:
        meta["labels"] = {"agent-platform.giantswarm.io/organization-uid": UID}
    return {"apiVersion": "v1", "kind": "ServiceAccount", "metadata": meta}


def egress(name, namespace, *origins):
    return {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "EgressPolicy", "metadata": {"name": name, "namespace": namespace},
            "spec": {"destinations": [{"origin": o} for o in origins]}}


def ocirepository(namespace, labelled=True):
    meta = {"name": "agent", "namespace": namespace}
    if labelled:
        meta["labels"] = {OBJECT_LABEL: "namespace", "app.kubernetes.io/managed-by": "agent-platform-operator"}
    return {"apiVersion": "source.toolkit.fluxcd.io/v1", "kind": "OCIRepository", "metadata": meta,
            "spec": {"interval": "30m", "url": "oci://gsoci.azurecr.io/charts/giantswarm/agent", "ref": {"semver": "2.x"}}}


def workerpool(namespace, sandbox_class="gvisor", name=POOL, replicas=2):
    return {"apiVersion": "ate.dev/v1", "kind": "WorkerPool", "metadata": {"name": name, "namespace": namespace},
            "spec": {"replicas": replicas, "workerImage": "ghcr.io/x/ateom:1", "sandboxClasses": [{"name": sandbox_class}],
                     "template": {"labels": {"team": "x"}, "serviceAccountName": "workers"}}}


# ---- the proof ---------------------------------------------------------------

def fixtures():
    """What exists before the policies: the namespaces, the platform's pool,
    a HelmRelease written before the lock, the objects each case acts on."""
    for n, labels in ((PLAIN, None), (FLUX_NS, None), ("kagent", None), (RELEASE_NS, None),
                      (ORG, LABELS), (PUBLIC, {**LABELS, SPACE: "public"}),
                      (PUBLIC2, {**LABELS, "agent-platform.giantswarm.io/organization": "billing", SPACE: "public"}),
                      (ORG2, {**LABELS, "agent-platform.giantswarm.io/organization": "billing"}), (OLD, LABELS),
                      (LOST, {"agent-platform.giantswarm.io/organization-uid": UID}),
                      (LOST_PUBLIC, {"agent-platform.giantswarm.io/organization": "", "agent-platform.giantswarm.io/organization-uid": UID}),
                      (STRAY, None), (NO_UID, {"agent-platform.giantswarm.io/organization": "nouid"}),
                      (EMPTY_UID, {"agent-platform.giantswarm.io/organization-uid": ""})):
        must(create(ns(n, labels), dry=False), f"create namespace {n}")
    objects = [
        workerpool("kagent", replicas=1),
        org("payments"), org("retired", prune="enabled"), org("kept", prune="disabled"),
        org("kaas", enabled=None), org("off", enabled=False),
        org("finalized", finalizers=[FINALIZER]), org("held", finalizers=["example.com/hold", FINALIZER]),
        org("switched-off", enabled=False, finalizers=[FINALIZER]), org("dotted.io", enabled=None),
        org("enabled.io"),  # enabled before the names policy existed
        *(org(n, prune="enabled") for n in ORPHANED),
        rb("organization-admins", ORG, role="agent-platform:admin"), rb("organization-admins", OLD, role="agent-platform:admin"),
        rb("members", ORG),
        # An admin binding being deleted in the foreground: the garbage
        # collector removes its finalizer.
        {**rb("leaving-admins", ORG, role="agent-platform:admin"),
         "metadata": {"name": "leaving-admins", "namespace": ORG, "finalizers": ["foregroundDeletion"]}},
        # The operator's binding of everyone being deleted in the foreground.
        {**rb("agent-platform:everyone", PUBLIC2, role="agent-platform:platform-user",
              subjects=[{"apiGroup": "rbac.authorization.k8s.io", "kind": "Group", "name": "system:authenticated"}]),
         "metadata": {"name": "agent-platform:everyone", "namespace": PUBLIC2, "finalizers": ["foregroundDeletion"]}},
        # organizations-admin: alice by ClusterRoleBinding; bob an editor of
        # the organization; a binding of a namespace that is no organization's.
        crb("alice-organizations-admin", "agent-platform:organizations-admin", ALICE),
        rb("team-a-devs", PLAIN),
        rb("carol-organizations-admin", PLAIN, role="agent-platform:organizations-admin",
           subjects=[{"apiGroup": "rbac.authorization.k8s.io", "kind": "User", "name": CAROL}]),
        rb("bob-editor", ORG, subjects=[{"apiGroup": "rbac.authorization.k8s.io", "kind": "User", "name": BOB}]),
        # The operator's binding of a ServiceAccount whose pair has left the
        # binding map since (a ClusterRole no longer in its list).
        rb("gone-reader", ORG2, role="gone-reader", subjects=[{"kind": "ServiceAccount", "name": "gone", "namespace": RELEASE_NS}]),
        helmrelease("legacy", ORG, valuesFrom=[{"kind": "Secret", "name": "tenant-credential-x"}]),
        ocirepository(ORG),
        # A curated copy as agent-platform-operator keeps it: the WorkerPool's
        # ServiceAccount, labelled curated, annotated with its source.
        {"apiVersion": "v1", "kind": "ServiceAccount", "metadata": {"name": "workers", "namespace": ORG,
         "labels": {OBJECT_LABEL: "curated"}, "annotations": {"agent-platform.giantswarm.io/copied-from": "kagent/workers"}},
         "automountServiceAccountToken": False},
        kustomization("installation", FLUX_NS, uid=False),
    ]
    for o in objects:
        must(create(o, dry=False), f"create {o['kind']} {o['metadata'].get('namespace', '')}/{o['metadata']['name']}")
    # Only the operator sets spec.targetNamespace to an organization namespace
    # (agent-platform-organization-target-namespaces).
    for o in (kustomization(ORG, FLUX_NS), kustomization(PUBLIC, FLUX_NS)):
        must(create(o, as_=OP, dry=False), f"create Kustomization {FLUX_NS}/{o['metadata']['name']}")
    for n, (status, reason) in ORPHANED.items():
        set_orphaned(n, status, reason)
    must(kubectl(["delete", "namespace", OLD, "--wait=false"]), f"delete namespace {OLD}")


def install(roles, policies):
    for d in roles + policies:
        must(kubectl(["apply", "--server-side", "-f", "-"], yaml.safe_dump(d)), f"apply {d['kind']} {d['metadata']['name']}")
    # The API server loads a policy and its binding on its own time: wait for
    # every one of them, the fixtures' RBAC and the namespaces deleted
    # (giantswarm/agent-platform#1291). No controller manager runs, so no
    # policy gets a type-check status: an expression that does not fit its
    # kind fails to evaluate, which case() tells from a refusal.
    API.settle([d for d in policies if d["kind"].endswith(("AdmissionPolicy", "AdmissionPolicyBinding"))])


def prove_roles():
    case("organizations-admin (ClusterRoleBinding) creates an Organization", create(org("new"), as_=ALICE, groups=()))
    case("organizations-admin binds agent-platform:editor in an organization namespace", create(rb("devs", ORG), as_=ALICE, groups=()))
    case("organizations-admin binds agent-platform:user in an organization namespace", create(rb("devs", ORG, role="agent-platform:user"), as_=ALICE, groups=()))
    case("organizations-admin cannot bind agent-platform:admin (the admins are the Organization's spec.admins)",
         create(rb("devs", ORG, role="agent-platform:admin"), as_=ALICE, groups=()), "RBAC:attempting to grant RBAC permissions not currently held")
    case("organizations-admin cannot bind cluster-admin in an organization namespace",
         create(rb("devs", ORG, role="cluster-admin"), as_=ALICE, groups=()), "RBAC:attempting to grant RBAC permissions not currently held")
    held = [f"{v} {r}" for v, r in (("get", "secrets"), ("create", "helmreleases.helm.toolkit.fluxcd.io"), ("get", "agents.api.kagent.dev"),
                                    ("create", "egresspolicies.api.kagent.dev"), ("get", "sessions.api.kagent.dev")) if can_i(v, r, ORG, ALICE) != "no"]
    case("organizations-admin holds nothing else in an organization namespace (secrets, HelmReleases, agents, egress, sessions)",
         (1 if held else 0, "holds: " + ", ".join(held)))
    case("organizations-admin writes no RoleBinding in a namespace that is no organization's", create(rb("devs", PLAIN), as_=ALICE, groups=()),
         "agent-platform-organizations-admin-rolebindings")
    case("organizations-admin deletes no RoleBinding outside organization namespaces", delete("rolebinding", "team-a-devs", PLAIN, as_=ALICE, groups=()),
         "agent-platform-organizations-admin-rolebindings")
    case("a cluster-admin writes a RoleBinding in a namespace that is no organization's (not held)", create(rb("other", PLAIN), as_=PERSON))
    # The built-in admin role is aggregated by the controller manager, which
    # does not run here: a Role with its RBAC rules stands in for it.
    must(create({"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "Role", "metadata": {"name": "namespace-admin", "namespace": PLAIN},
                 "rules": [{"apiGroups": ["rbac.authorization.k8s.io"], "resources": ["roles", "rolebindings"],
                           "verbs": ["create", "delete", "deletecollection", "get", "list", "patch", "update", "watch"]}]}, dry=False),
         "create the namespace admin Role of team-a")
    must(create(rb("alice-admin", PLAIN, role="namespace-admin", kind="Role",
                   subjects=[{"apiGroup": "rbac.authorization.k8s.io", "kind": "User", "name": ALICE}]), dry=False), "bind alice as admin of team-a")
    API.settle()
    case("organizations-admin who may create Roles in a namespace (its admin) writes RoleBindings there (not held)",
         create(rb("devs", PLAIN, role="namespace-admin", kind="Role"), as_=ALICE, groups=()))
    # A RoleBinding of organizations-admin grants no Organization (cluster-
    # scoped), but its RoleBinding writes in that namespace: held the same.
    case("organizations-admin by a RoleBinding writes no RoleBinding in that namespace",
         create(rb("carol-admin", PLAIN, role="agent-platform:editor",
                   subjects=[{"apiGroup": "rbac.authorization.k8s.io", "kind": "User", "name": CAROL}]), as_=CAROL, groups=()),
         "agent-platform-organizations-admin-rolebindings", "refused for carol in " + PLAIN)
    case("organizations-admin by a RoleBinding deletes no RoleBinding in that namespace",
         delete("rolebinding", "team-a-devs", PLAIN, as_=CAROL, groups=()), "agent-platform-organizations-admin-rolebindings")
    # An organization admin holds neither bind on organizations-admin nor its
    # rules: RBAC refuses the binding.
    case("an organization admin writes no RoleBinding to organizations-admin",
         create(rb("platform-admins", ORG, role="agent-platform:organizations-admin"), *ADMIN), "RBAC:attempting to grant RBAC permissions not currently held")
    answers = {f"{v} ocirepositories": can_i(v, "ocirepositories.source.toolkit.fluxcd.io", ORG, BOB) for v in ("create", "update", "delete", "get")}
    wrong = {k: a for k, a in answers.items() if a != ("yes" if k.startswith("get") else "no")}
    case("an editor reads the agent chart's OCIRepository and never writes it", (1 if wrong else 0, json.dumps(answers)))
    case("an editor creates an agent's HelmRelease (agent-manager's shape)", create(helmrelease("bobs", ORG), as_=BOB, groups=()))
    # Connectors (giantswarm/giantswarm#39603): the organization's admin writes
    # muster's MCPServers there and nowhere else; an editor only reads them, as
    # a connector writer can loosen its approval.
    want = {(who, v, n): ("yes" if who == "admin" and n == ORG else "no") if v in ("create", "update", "patch", "delete") else
            ("yes" if n == ORG else "no")
            for who in ("admin", "editor") for v in ("get", "list", "watch", "create", "update", "patch", "delete") for n in (ORG, ORG2)}
    who_is = {"admin": ADMIN, "editor": (BOB, ())}
    wrong = {f"{who} {v} mcpservers in {n}": a for (who, v, n), w in want.items()
             if (a := sar(who_is[who][0], v, "muster.giantswarm.io", "mcpservers", n, who_is[who][1])) != w}
    case("an organization admin writes its connectors, an editor only reads them, neither in another organization", (1 if wrong else 0, json.dumps(wrong)))


def prove_operator():
    # ledger: an organization whose namespace does not exist yet.
    ledger = {**LABELS, "agent-platform.giantswarm.io/organization": "ledger"}
    namespaces = "agent-platform-organization-operator-namespaces"
    case("the operator creates agents-<organization> with the labels", create(ns("agents-ledger", ledger), as_=OP))
    case("the operator creates no namespace outside agents-*", create(ns("ledger", ledger), as_=OP), namespaces)
    case("the operator creates no agents-* namespace of another organization's name", create(ns("agents-billing2", ledger), as_=OP), namespaces)
    case("the operator creates no agents-<organization>-* namespace (the name is fixed)", create(ns("agents-ledger-x7k2q", ledger), as_=OP), namespaces,
         "creates only the namespaces named agents-<organization> and public-agents-<organization>")
    # The public namespace (giantswarm/giantswarm#39641): space: public on it,
    # on no other, and no other value.
    public = {**ledger, SPACE: "public"}
    only_public = f"labels {SPACE}: public the namespace public-agents-<organization> only, and sets no other value"
    case("the operator creates public-agents-<organization> with the labels and space: public", create(ns("public-agents-ledger", public), as_=OP))
    case("the operator creates no public-agents-<organization> without space: public", create(ns("public-agents-ledger", ledger), as_=OP),
         namespaces, only_public + "; refused: CREATE public-agents-ledger")
    case("the operator creates no agents-<organization> with space: public", create(ns("agents-ledger", public), as_=OP),
         namespaces, only_public + "; refused: CREATE agents-ledger")
    case("the operator sets no other space value", create(ns("agents-ledger", {**ledger, SPACE: "private"}), as_=OP), namespaces, only_public)
    case("the operator creates no public-agents-* namespace of another organization's name", create(ns("public-agents-billing2", ledger), as_=OP),
         namespaces, "creates only the namespaces named agents-<organization> and public-agents-<organization>")
    case("the operator makes no private namespace public", patch("namespace", ORG, None, {"metadata": {"labels": {SPACE: "public"}}}, as_=OP),
         namespaces, only_public + f"; refused: UPDATE {ORG}")
    case("the operator removes no space label from a public namespace", patch("namespace", PUBLIC, None, {"metadata": {"labels": {SPACE: None}}}, as_=OP),
         namespaces, only_public + f"; refused: UPDATE {PUBLIC}")
    case("the operator deletes a public namespace", delete("namespace", PUBLIC, None, as_=OP))
    case("the operator binds the organization's admins in its public namespace",
         create(rb("organization-admins", PUBLIC, role="agent-platform:admin"), as_=OP))
    case("the operator writes a network policy in a public namespace (its scope)",
         create({"apiVersion": "networking.k8s.io/v1", "kind": "NetworkPolicy", "metadata": {"name": "substrate-workers-ingress", "namespace": PUBLIC},
                 "spec": {"podSelector": {}, "policyTypes": ["Ingress"]}}, as_=OP))
    unlabelled = {**ledger}
    del unlabelled["agent-platform.giantswarm.io/organization-uid"]
    case("the operator creates no namespace without the organization-uid label", create(ns("agents-ledger", unlabelled), as_=OP), namespaces)
    case("the operator deletes an organization namespace", delete("namespace", ORG, None, as_=OP))
    case("the operator deletes no other namespace", delete("namespace", PLAIN, None, as_=OP), "agent-platform-organization-operator-namespaces")
    case("the operator updates no other namespace", patch("namespace", PLAIN, None, {"metadata": {"labels": {"x": "y"}}}, as_=OP),
         "agent-platform-organization-operator-namespaces")
    case("the operator writes a RoleBinding in an organization namespace", create(rb("op", ORG), as_=OP))
    case("the operator writes no RoleBinding in a namespace that is no organization's", create(rb("op", PLAIN), as_=OP), "agent-platform-organization-operator-objects")
    case("the operator creates its labelled Kustomization in the Flux namespace", create(kustomization(ORG2, FLUX_NS), as_=OP))
    case("the operator creates no unlabelled Kustomization", create(kustomization(ORG2, FLUX_NS, uid=False), as_=OP),
         "agent-platform-organization-operator-objects", "only Kustomizations labelled")
    pinned = "agent-platform-organization-operator-objects"
    as_sa = "runs as the organization Flux ServiceAccount, spec.serviceAccountName " + ORG2
    into = "applies into the organization namespace, spec.targetNamespace " + ORG2

    def changed(of=ORG2, **spec):
        k = kustomization(of, FLUX_NS)
        for key, value in spec.items():
            if value is None:
                del k["spec"][key]
            else:
                k["spec"][key] = value
        return k
    case("the operator creates no Kustomization that Flux applies with its own identity (no serviceAccountName)",
         create(changed(serviceAccountName=None), as_=OP), pinned, as_sa + "; refused: " + FLUX_NS + "/" + ORG2 + " with none")
    case("the operator creates no Kustomization that runs as a Flux controller",
         create(changed(serviceAccountName="kustomize-controller"), as_=OP), pinned, as_sa)
    case("the operator creates no Kustomization that runs as another organization's Flux ServiceAccount",
         create(changed(serviceAccountName=ORG), as_=OP), pinned, as_sa + "; refused: " + FLUX_NS + "/" + ORG2 + " with " + ORG)
    case("the operator creates no Kustomization that applies into another organization's namespace",
         create(changed(targetNamespace=ORG), as_=OP), pinned, into + "; refused: " + FLUX_NS + "/" + ORG2 + " with " + ORG)
    case("the operator creates no Kustomization without a targetNamespace (its files' own namespaces)",
         create(changed(targetNamespace=None), as_=OP), pinned, into + "; refused: " + FLUX_NS + "/" + ORG2 + " with none")
    other = kustomization("kube-system", FLUX_NS)
    named = "is an organization Kustomization, named agents-<organization> or public-agents-<organization>"
    case("the operator creates no Kustomization outside the agents-* names, its ServiceAccount and target of the same name",
         create(other, as_=OP), pinned, named + f" (the agent-platform.giantswarm.io/organization label); refused: {FLUX_NS}/kube-system")
    # The name is the one of the organization it labels, whose path it applies.
    for what, name, path in (("private", ORG, "billing"), ("public", PUBLIC, "billing/public")):
        case(f"the operator creates no {what} Kustomization named after another organization than its label's (billing's path in payments' namespace)",
             create(kustomization(name, FLUX_NS, organization="billing"), as_=OP), pinned, named + f" (the agent-platform.giantswarm.io/organization label); refused: {FLUX_NS}/{name}")
    case("the operator moves no Kustomization into another organization's namespace",
         patch("kustomization", ORG, FLUX_NS, {"spec": {"targetNamespace": ORG2}}, as_=OP), pinned, "spec.targetNamespace " + ORG + "; refused")
    for field, value in (("kubeConfig", {"secretRef": {"name": "other-cluster"}}),
                         ("postBuild", {"substituteFrom": [{"kind": "Secret", "name": SOPS_KEY}]}),
                         ("patches", [{"patch": "[]", "target": {"kind": "Secret"}}]), ("components", ["../../other"])):
        case(f"the operator creates no Kustomization with {field}", create(changed(**{field: value}), as_=OP), pinned,
             "sets none of spec.kubeConfig, spec.postBuild.substituteFrom, spec.patches and spec.components")
    source = f"applies from the installation source GitRepository {FLUX_NS}/{FLUX_SOURCE}"
    for what, ref in (("another GitRepository", {"kind": "GitRepository", "name": "customer-fleet"}),
                      ("a source of another namespace", {"kind": "GitRepository", "name": FLUX_SOURCE, "namespace": PLAIN}),
                      ("a Bucket", {"kind": "Bucket", "name": FLUX_SOURCE})):
        case(f"the operator creates no Kustomization that applies from {what}", create(changed(sourceRef=ref), as_=OP), pinned, source)
    key = f"decrypts with the installation key {SOPS_KEY} only"
    case("the operator creates no Kustomization that decrypts with another Secret",
         create(changed(decryption={"provider": "sops", "secretRef": {"name": "other-team-age"}}), as_=OP), pinned, key)
    case("the operator creates no Kustomization that decrypts as a ServiceAccount",
         create(changed(decryption={"provider": "sops", "secretRef": {"name": SOPS_KEY}, "serviceAccountName": "kustomize-controller"}), as_=OP), pinned, key)
    case("the operator creates a Kustomization that decrypts nothing", create(changed(decryption=None), as_=OP))
    # ORG2 is billing: its path is ORG_PATHS + billing, PUBLIC2's that path's
    # public/ (giantswarm/giantswarm#39707). The path follows the name.
    own = (f"applies its organization path, {ORG_PATHS}<agent-platform.giantswarm.io/organization> for agents-<organization> and "
           f"{ORG_PATHS}<agent-platform.giantswarm.io/organization>/public for public-agents-<organization>; refused: {FLUX_NS}/")
    for what, path in (("outside the organizations' paths", "./management-clusters/acme"),
                       ("that steps out with ..", f"{ORG_PATHS}billing/../../management-clusters/acme"),
                       ("of the prefix alone", ORG_PATHS),
                       ("of the organizations' root (.)", ORG_PATHS + "."),
                       ("with an empty segment (//)", ORG_PATHS + "/"),
                       ("below its own (a second segment)", f"{ORG_PATHS}acme/billing"),
                       ("of another organization", f"{ORG_PATHS}payments"),
                       ("of its public namespace (its public/)", f"{ORG_PATHS}billing/public")):
        case(f"the operator creates no Kustomization with a path {what}", create(changed(path=path), as_=OP), pinned, own + f"{ORG2} with {path}")
    case("the operator creates its Kustomization with its organization's own path", create(changed(path=f"{ORG_PATHS}billing"), as_=OP))
    case("the operator updates its Kustomization within the pins",
         patch("kustomization", ORG, FLUX_NS, {"spec": {"path": "./agent-platform/organizations/payments"}}, as_=OP))
    # The public namespace's Kustomization, public-agents-<organization>:
    # its organization's public/, as its own ServiceAccount into its own
    # namespace, never the private one's.
    case("the operator creates the public namespace's Kustomization with its organization's public/ path",
         create(changed(of=PUBLIC2), as_=OP))
    for what, path in (("its organization's private path", f"{ORG_PATHS}billing"),
                       ("another organization's public/", f"{ORG_PATHS}payments/public"),
                       ("a path below its public/", f"{ORG_PATHS}billing/public/agents")):
        case(f"the operator creates no public namespace's Kustomization with {what}", create(changed(of=PUBLIC2, path=path), as_=OP), pinned,
             own + f"{PUBLIC2} with {path}")
    case("the operator creates no public namespace's Kustomization that runs as the private namespace's Flux ServiceAccount",
         create(changed(of=PUBLIC2, serviceAccountName=ORG2), as_=OP), pinned,
         f"spec.serviceAccountName {PUBLIC2}; refused: {FLUX_NS}/{PUBLIC2} with {ORG2}")
    case("the operator creates no public namespace's Kustomization that applies into the private namespace",
         create(changed(of=PUBLIC2, targetNamespace=ORG2), as_=OP), pinned,
         f"spec.targetNamespace {PUBLIC2}; refused: {FLUX_NS}/{PUBLIC2} with {ORG2}")
    case("the operator updates its public namespace's Kustomization within the pins",
         patch("kustomization", PUBLIC, FLUX_NS, {"spec": {"interval": "5m"}}, as_=OP))
    case("the operator moves no public namespace's Kustomization to its organization's private path",
         patch("kustomization", PUBLIC, FLUX_NS, {"spec": {"path": f"{ORG_PATHS}payments"}}, as_=OP), pinned,
         own + f"{PUBLIC} with {ORG_PATHS}payments")
    case("the operator creates no Kustomization outside the Flux namespace", create(kustomization(ORG2, PLAIN), as_=OP),
         "agent-platform-organization-operator-objects")
    case("the operator deletes its labelled Kustomization", delete("kustomization", ORG, FLUX_NS, as_=OP))
    case("the operator deletes no Kustomization it does not label", delete("kustomization", "installation", FLUX_NS, as_=OP),
         "agent-platform-organization-operator-objects")
    case("the operator removes no UID label from a Kustomization",
         patch("kustomization", ORG, FLUX_NS, {"metadata": {"labels": {"agent-platform.giantswarm.io/organization-uid": None}}}, as_=OP),
         "agent-platform-organization-operator-objects")
    case("the operator creates its labelled ServiceAccount in the Flux namespace", create(sa(ORG, FLUX_NS), as_=OP))
    case("the operator creates no unlabelled ServiceAccount in the Flux namespace", create(sa("x", FLUX_NS, uid=False), as_=OP),
         "agent-platform-organization-operator-objects")
    case("the operator creates a ServiceAccount in an organization namespace", create(sa("kagent-flux", ORG, uid=False), as_=OP))
    case("the operator creates no ServiceAccount elsewhere", create(sa("x", PLAIN), as_=OP), "agent-platform-organization-operator-objects")
    case("the operator binds no system: group", create(rb("members", ORG,
         subjects=[{"apiGroup": "rbac.authorization.k8s.io", "kind": "Group", "name": "system:authenticated"}]), as_=OP),
         "agent-platform-organization-rolebinding-subjects")
    case("the operator binds no ServiceAccount of a namespace other than the Flux namespace",
         create(rb("x", ORG, subjects=[{"kind": "ServiceAccount", "name": "kagent-controller", "namespace": "kagent"}]), as_=OP),
         "agent-platform-organization-rolebinding-subjects")
    case("a cluster-admin binds no ServiceAccount of the Flux namespace",
         create(rb("x", ORG, subjects=[{"kind": "ServiceAccount", "name": ORG, "namespace": FLUX_NS}]), as_=PERSON),
         "agent-platform-organization-rolebinding-subjects")
    case("the operator binds the organization's Flux ServiceAccount in its namespace",
         create(rb("organization-flux", ORG, role="agent-platform:organization-flux", subjects=[{"kind": "ServiceAccount", "name": ORG, "namespace": FLUX_NS}]), as_=OP))
    case("the operator binds the organization's Flux ServiceAccount to nothing but agent-platform:organization-flux",
         create(rb("organization-flux", ORG, role="agent-platform:admin", subjects=[{"kind": "ServiceAccount", "name": ORG, "namespace": FLUX_NS}]), as_=OP),
         "agent-platform-organization-operator-objects", "to the ClusterRole agent-platform:organization-flux only; refused: " + ORG + "/organization-flux to ClusterRole agent-platform:admin")
    case("the operator binds no other organization's Flux ServiceAccount",
         create(rb("organization-flux", ORG2, role="agent-platform:organization-flux", subjects=[{"kind": "ServiceAccount", "name": ORG, "namespace": FLUX_NS}]), as_=OP),
         "agent-platform-organization-rolebinding-subjects", f"ServiceAccount {FLUX_NS}/{ORG}")
    # The public namespace's Flux ServiceAccount, public-agents-<organization>
    # (giantswarm/giantswarm#39707): bound in the public namespace only, and
    # the private one in the private namespace only.
    case("the operator creates the public namespace's labelled Flux ServiceAccount in the Flux namespace", create(sa(PUBLIC, FLUX_NS), as_=OP))
    flux_sa = {PUBLIC: [{"kind": "ServiceAccount", "name": PUBLIC, "namespace": FLUX_NS}], ORG: [{"kind": "ServiceAccount", "name": ORG, "namespace": FLUX_NS}]}
    case("the operator binds the public namespace's Flux ServiceAccount in the public namespace",
         create(rb("organization-flux", PUBLIC, role="agent-platform:organization-flux", subjects=flux_sa[PUBLIC]), as_=OP))
    for what, bound, into in (("the public namespace's Flux ServiceAccount in the private namespace", PUBLIC, ORG),
                              ("the private namespace's Flux ServiceAccount in the public namespace", ORG, PUBLIC)):
        case(f"the operator does not bind {what}",
             create(rb("organization-flux", into, role="agent-platform:organization-flux", subjects=flux_sa[bound]), as_=OP),
             "agent-platform-organization-rolebinding-subjects", f"ServiceAccount {FLUX_NS}/{bound}")
    # The binding map: the credential providers' Secret readers
    # (giantswarm/agent-platform#1269) and agent-manager's release reader
    # (giantswarm/giantswarm#39706). The operator binds each ServiceAccount
    # alone to its own reader, named after it; nobody else binds it.
    for role, sa_ns, sa_name in ((READER, SUBSTRATE_NS, PROVIDER), (PLUGIN_READER, SUBSTRATE_NS, PLUGIN), (AM_READER, RELEASE_NS, AGENT_MANAGER),
                                 (CREDENTIAL_API_MANAGER, RELEASE_NS, AGENT_MANAGER), (CREDENTIAL_API_MANAGER, RELEASE_NS, CONNECTOR_MANAGER),
                                 (MUSTER_READER, RELEASE_NS, MUSTER)):
        subject = [{"kind": "ServiceAccount", "name": sa_name, "namespace": sa_ns}]
        case(f"the operator binds {sa_name} to {role} in an organization namespace",
             create(rb(role, ORG, role=role, subjects=subject), as_=OP))
        case(f"the operator binds {sa_name} to {role} in a public namespace",
             create(rb(role, PUBLIC, role=role, subjects=subject), as_=OP))
        case(f"the operator binds {sa_name} in no namespace but an organization's",
             create(rb(role, PLAIN, role=role, subjects=subject), as_=OP),
             "agent-platform-organization-operator-objects", "RoleBindings only in organization namespaces")
        case(f"a cluster-admin binds no {sa_name} in an organization namespace",
             create(rb(role, ORG, role=role, subjects=subject), as_=PERSON),
             "agent-platform-organization-rolebinding-subjects", f"ServiceAccount {sa_ns}/{sa_name}")
    # A ClusterRole that left the operator's list (tool approval turned off:
    # the connectivity release rolls first and drops the pair from the map)
    # loses its bindings: the operator deletes them, admitted without the pair.
    case("the operator deletes its binding of a ServiceAccount that left the binding map",
         delete("rolebinding", "gone-reader", ORG2, as_=OP))
    # RBAC lets an identity bind a role whose rules it holds without `bind`:
    # an organization admin holds get on HelmReleases, so only the policy
    # keeps it from binding agent-manager's ServiceAccount.
    am = [{"kind": "ServiceAccount", "name": AGENT_MANAGER, "namespace": RELEASE_NS}]
    case("an organization admin, whom RBAC lets bind the release reader, binds no agent-manager ServiceAccount",
         create(rb(AM_READER, ORG, role=AM_READER, subjects=am), *ADMIN),
         "agent-platform-organization-rolebinding-subjects", f"ServiceAccount {RELEASE_NS}/{AGENT_MANAGER}")
    case("an organization admin binds the release reader to a group (not held: the policy holds the subject, and the admin holds the role's rules)",
         create(rb("members-releases", ORG, role=AM_READER), *ADMIN))
    case("the operator binds agent-manager to nothing but its release reader",
         create(rb(AM_READER, ORG, role="agent-platform:editor", subjects=am), as_=OP),
         "agent-platform-organization-operator-objects", f"to one of its own ClusterRoles, by a RoleBinding named after it; refused: {ORG}/{AM_READER} to ClusterRole agent-platform:editor")
    case("the operator binds agent-manager to no Secret reader",
         create(rb(READER, ORG, role=READER, subjects=am), as_=OP),
         "agent-platform-organization-operator-objects", "to one of its own ClusterRoles")
    case("the operator binds agent-manager to credential-api:manager only by a RoleBinding named after it",
         create(rb(AM_READER, ORG, role=CREDENTIAL_API_MANAGER, subjects=am), as_=OP),
         "agent-platform-organization-operator-objects", f"refused: {ORG}/{AM_READER} to ClusterRole {CREDENTIAL_API_MANAGER}")
    case("the operator binds no credential provider to credential-api:manager",
         create(rb(CREDENTIAL_API_MANAGER, ORG, role=CREDENTIAL_API_MANAGER, subjects=[{"kind": "ServiceAccount", "name": PROVIDER, "namespace": SUBSTRATE_NS}]), as_=OP),
         "agent-platform-organization-operator-objects", "to one of its own ClusterRoles")
    subject = [{"kind": "ServiceAccount", "name": PROVIDER, "namespace": SUBSTRATE_NS}]
    case("the operator binds the credential provider to nothing but its Secret reader",
         create(rb(READER, ORG, role="agent-platform:admin", subjects=subject), as_=OP),
         "agent-platform-organization-operator-objects", f"to one of its own ClusterRoles, by a RoleBinding named after it; refused: {ORG}/{READER} to ClusterRole agent-platform:admin")
    case("the operator binds the credential provider to the plugin's Secret reader not",
         create(rb(PLUGIN_READER, ORG, role=PLUGIN_READER, subjects=subject), as_=OP),
         "agent-platform-organization-operator-objects", "to one of its own ClusterRoles")
    case("the operator binds the credential provider to agent-manager's release reader not",
         create(rb(AM_READER, ORG, role=AM_READER, subjects=subject), as_=OP),
         "agent-platform-organization-operator-objects", "to one of its own ClusterRoles")
    case("the operator binds the credential provider's Secret reader by no other name",
         create(rb("reader", ORG, role=READER, subjects=subject), as_=OP),
         "agent-platform-organization-operator-objects", f"refused: {ORG}/reader to ClusterRole {READER}")
    case("the operator binds the credential provider with no other subject",
         create(rb(READER, ORG, role=READER, subjects=[*subject, {"apiGroup": "rbac.authorization.k8s.io", "kind": "Group", "name": "acme-devs"}]), as_=OP),
         "agent-platform-organization-operator-objects", "to one of its own ClusterRoles")
    muster = [{"kind": "ServiceAccount", "name": MUSTER, "namespace": RELEASE_NS}]
    case("the operator binds muster to nothing but its Secret reader",
         create(rb(MUSTER_READER, ORG, role="agent-platform:editor", subjects=muster), as_=OP),
         "agent-platform-organization-operator-objects", f"to one of its own ClusterRoles, by a RoleBinding named after it; refused: {ORG}/{MUSTER_READER} to ClusterRole agent-platform:editor")
    case("the operator binds muster to no credential provider's Secret reader",
         create(rb(READER, ORG, role=READER, subjects=muster), as_=OP),
         "agent-platform-organization-operator-objects", "to one of its own ClusterRoles")
    case("the operator binds no credential provider to muster's Secret reader",
         create(rb(MUSTER_READER, ORG, role=MUSTER_READER, subjects=subject), as_=OP),
         "agent-platform-organization-operator-objects", "to one of its own ClusterRoles")
    # A ClusterRole of several entries: one RoleBinding with all their
    # ServiceAccounts, as the operator keeps it, and no one else beside them.
    cm = [{"kind": "ServiceAccount", "name": CONNECTOR_MANAGER, "namespace": RELEASE_NS}]
    case("the operator binds agent-manager and connector-manager to credential-api:manager by one RoleBinding",
         create(rb(CREDENTIAL_API_MANAGER, ORG, role=CREDENTIAL_API_MANAGER, subjects=am + cm), as_=OP))
    case("the operator binds connector-manager to credential-api:manager with no ServiceAccount of another ClusterRole",
         create(rb(CREDENTIAL_API_MANAGER, ORG, role=CREDENTIAL_API_MANAGER, subjects=cm + [{"kind": "ServiceAccount", "name": MUSTER, "namespace": RELEASE_NS}]), as_=OP),
         "agent-platform-organization-operator-objects", f"refused: {ORG}/{CREDENTIAL_API_MANAGER} to ClusterRole {CREDENTIAL_API_MANAGER}")
    case("the operator binds agent-manager and connector-manager to credential-api:manager with no group",
         create(rb(CREDENTIAL_API_MANAGER, ORG, role=CREDENTIAL_API_MANAGER, subjects=am + cm + [{"apiGroup": "rbac.authorization.k8s.io", "kind": "Group", "name": "acme-devs"}]), as_=OP),
         "agent-platform-organization-operator-objects", f"refused: {ORG}/{CREDENTIAL_API_MANAGER} to ClusterRole {CREDENTIAL_API_MANAGER}")
    case("the operator binds connector-manager to nothing but credential-api:manager",
         create(rb(AM_READER, ORG, role=AM_READER, subjects=cm), as_=OP),
         "agent-platform-organization-operator-objects", "to one of its own ClusterRoles")
    writer = [{"kind": "ServiceAccount", "name": CREDENTIAL_API, "namespace": CREDENTIAL_API_NS}]
    case("the operator binds credential-api to credential-api:writer by a RoleBinding named after it",
         create(rb(CREDENTIAL_API_WRITER, ORG, role=CREDENTIAL_API_WRITER, subjects=writer), as_=OP))
    case("the operator binds credential-api to nothing but credential-api:writer",
         create(rb(CREDENTIAL_API_MANAGER, ORG, role=CREDENTIAL_API_MANAGER, subjects=writer), as_=OP),
         "agent-platform-organization-operator-objects", "to one of its own ClusterRoles")
    case("the operator binds no manager to credential-api:writer",
         create(rb(CREDENTIAL_API_WRITER, ORG, role=CREDENTIAL_API_WRITER, subjects=am), as_=OP),
         "agent-platform-organization-operator-objects", "to one of its own ClusterRoles")
    case("the operator binds credential-api to credential-api:writer with no manager beside it",
         create(rb(CREDENTIAL_API_WRITER, ORG, role=CREDENTIAL_API_WRITER, subjects=writer + cm), as_=OP),
         "agent-platform-organization-operator-objects", f"refused: {ORG}/{CREDENTIAL_API_WRITER} to ClusterRole {CREDENTIAL_API_WRITER}")
    case("an organization admin, whom RBAC lets bind the release reader, binds no credential-api ServiceAccount",
         create(rb(AM_READER, ORG, role=AM_READER, subjects=writer), *ADMIN),
         "agent-platform-organization-rolebinding-subjects", f"ServiceAccount {CREDENTIAL_API_NS}/{CREDENTIAL_API}")
    case("an organization admin, whom RBAC lets bind the release reader, binds no connector-manager ServiceAccount",
         create(rb(AM_READER, ORG, role=AM_READER, subjects=cm), *ADMIN),
         "agent-platform-organization-rolebinding-subjects", f"ServiceAccount {RELEASE_NS}/{CONNECTOR_MANAGER}")
    for role in (READER, AM_READER, CREDENTIAL_API_MANAGER, CREDENTIAL_API_WRITER, MUSTER_READER):
        case(f"the operator binds {role} to no other subject",
             create(rb(role, ORG, role=role), as_=OP),
             "agent-platform-organization-operator-objects", f"to its own ServiceAccounts only; refused: {ORG}/{role}")


def prove_label_repair():
    """agent-platform-operator brings an organization namespace's labels back
    with one merge patch of the organization and space labels
    (giantswarm/giantswarm#39715): admitted on a namespace whose stored object
    lost the organization label or has it empty, while it keeps the
    organization's UID label and its name follows the label brought back."""
    namespaces = "agent-platform-organization-operator-namespaces"
    labelled = "writes only organization namespaces"  # validation 1
    only_public = f"labels {SPACE}: public the namespace public-agents-<organization> only"  # validation 3
    organization, uid = "agent-platform.giantswarm.io/organization", "agent-platform.giantswarm.io/organization-uid"

    def repair(name, labels, as_=OP):
        return patch("namespace", name, None, {"metadata": {"labels": labels}}, as_=as_)
    case("the operator brings back the organization label of agents-<organization> that lost it",
         repair(LOST, {organization: "lost", SPACE: None}))
    case("the operator brings back the empty organization label of public-agents-<organization> and space: public at once",
         repair(LOST_PUBLIC, {organization: "lost", SPACE: "public"}))
    case("the operator brings back no organization label that the namespace's name does not follow",
         repair(LOST, {organization: "other", SPACE: None}), namespaces, labelled)
    case("the operator changes no UID label in a repair",
         repair(LOST, {organization: "lost", uid: "0b7e4d1c-5a2f-4e8b-9c3d-1f2a3b4c5d6e", SPACE: None}), namespaces, labelled)
    case("the operator makes no private namespace public in a repair",
         repair(LOST, {organization: "lost", SPACE: "public"}), namespaces, only_public)
    case("the operator brings back no organization label of public-agents-<organization> without space: public",
         repair(LOST_PUBLIC, {organization: "lost", SPACE: None}), namespaces, only_public)
    case("the operator labels no namespace that carries neither organization label",
         repair(STRAY, {organization: "stray", uid: UID, SPACE: None}), namespaces, labelled)
    case("the operator brings back no UID label (a namespace that lost it is not the organization's)",
         repair(NO_UID, {uid: UID, SPACE: None}), namespaces, labelled)
    case("the operator brings back no organization label of a namespace whose UID label is empty",
         repair(EMPTY_UID, {organization: "emptyuid", SPACE: None}), namespaces, labelled)
    case("the operator removes no organization label", repair(ORG, {organization: None}), namespaces, labelled)
    case("a cluster-admin brings back no organization label", repair(LOST, {organization: "lost"}, as_=PERSON),
         "agent-platform-organization-labels", f"refused for {PERSON}: {organization}")


def prove_kustomization_reader(objs):
    """agent-manager's Kustomization reader (giantswarm/giantswarm#39600): the
    connectivity release's writer creates its Role and RoleBinding in the Flux
    namespace with every organization policy in place, none holding them."""
    for d in objs:
        case(f"the connectivity release's writer creates the {d['kind']} {AM_KUSTOMIZATION_READER} in the Flux namespace",
             create(d, as_=TENANT))


def prove_flux_role():
    """agent-platform:organization-flux as the operator binds it: the
    organization's Flux ServiceAccount, with no group (what kustomize-controller
    impersonates), applies the organization's kinds into its namespace only."""
    must(create(rb("organization-flux", ORG, role="agent-platform:organization-flux",
                   subjects=[{"kind": "ServiceAccount", "name": ORG, "namespace": FLUX_NS}]), as_=OP, dry=False),
         "bind the organization's Flux ServiceAccount")
    API.settle()
    # kubectl auth can-i resolves only served kinds; of kagent's this API
    # server serves EgressPolicy, the others are asked by a
    # SubjectAccessReview.
    want = {(v, r, n): "yes" if n == ORG else "no" for v, r in (("create", "secrets"), ("create", "helmreleases.helm.toolkit.fluxcd.io"),
            ("create", "egresspolicies.api.kagent.dev"), ("create", "rolebindings")) for n in (ORG, ORG2, FLUX_NS, "kagent")}
    for v, r in (("create", "kustomizations.kustomize.toolkit.fluxcd.io"), ("create", "ocirepositories.source.toolkit.fluxcd.io"),
                 ("create", "workerpools.ate.dev"), ("create", "namespaces")):
        want[(v, r, ORG)] = "no"
    wrong = {f"{v} {r} in {n}": a for (v, r, n), w in want.items() if (a := can_i(v, r, n, FLUX_SA)) != w}
    for r in ("agents", "agenttemplates", "modelconfigs", "remotemcpservers"):
        for n in (ORG, ORG2):
            if (a := sar(FLUX_SA, "create", "api.kagent.dev", r, n)) != ("yes" if n == ORG else "no"):
                wrong[f"create {r}.api.kagent.dev in {n}"] = a
    # A connector committed in commit mode (giantswarm/giantswarm#39603) is
    # applied by this role. The organization's Helm ServiceAccount, bound to
    # agent-platform-tenant-flux as the operator binds it, runs the HelmReleases
    # editors write, and writes no connector: an editor only reads them.
    helm_sa = f"system:serviceaccount:{ORG}:kagent-flux"
    must(create(rb("agent-platform-tenant-flux", ORG, role="agent-platform-tenant-flux",
                   subjects=[{"kind": "ServiceAccount", "name": "kagent-flux", "namespace": ORG}]), dry=False),
         "bind the organization's Helm ServiceAccount")
    API.settle()
    for v in ("create", "update", "patch", "delete"):
        for n in (ORG, ORG2):
            if (a := sar(FLUX_SA, v, "muster.giantswarm.io", "mcpservers", n)) != ("yes" if n == ORG else "no"):
                wrong[f"{FLUX_SA} {v} mcpservers.muster.giantswarm.io in {n}"] = a
            if (a := sar(helm_sa, v, "muster.giantswarm.io", "mcpservers", n)) != "no":
                wrong[f"{helm_sa} {v} mcpservers.muster.giantswarm.io in {n}"] = a
    # The binding grants what it should: the Helm ServiceAccount does write Agents there.
    if (a := sar(helm_sa, "create", "api.kagent.dev", "agents", ORG)) != "yes":
        wrong[f"{helm_sa} create agents.api.kagent.dev in {ORG}"] = a
    case("the organization's Flux ServiceAccount writes the organization's kinds in its namespace and nowhere else", (1 if wrong else 0, json.dumps(wrong)))
    case("a merged Secret lands in the organization namespace", create({"apiVersion": "v1", "kind": "Secret", "metadata": {"name": "tenant-credential-a", "namespace": ORG}},
         as_=FLUX_SA, groups=()))
    case("a merged Secret is refused in another organization's namespace",
         create({"apiVersion": "v1", "kind": "Secret", "metadata": {"name": "tenant-credential-a", "namespace": ORG2}}, as_=FLUX_SA, groups=()),
         "RBAC:cannot create resource \"secrets\"")
    for role in ("agent-platform:user", "agent-platform:editor"):
        case(f"a merged RoleBinding binds {role}", create(rb("members-git", ORG, role=role), as_=FLUX_SA, groups=()))
    case("a merged RoleBinding binds no agent-platform:admin (the admins are the Organization's spec.admins)",
         create(rb("members-git", ORG, role="agent-platform:admin"), as_=FLUX_SA, groups=()),
         "RBAC:attempting to grant RBAC permissions not currently held")
    # What git applied carries kustomize-controller's labels of the
    # organization's Kustomization; members (a fixture written by people)
    # carries none.
    took = "agent-platform-organization-flux-writes"
    def applied_by(name, ks, namespace=ORG):
        b = rb(name, namespace)
        b["metadata"]["labels"] = {"kustomize.toolkit.fluxcd.io/name": ks, "kustomize.toolkit.fluxcd.io/namespace": FLUX_NS}
        must(create(b, as_=PERSON, dry=False), f"create RoleBinding {namespace}/{name}")
    applied_by("members-from-git", ORG)
    applied_by("members-other-git", ORG2)
    more = {"subjects": [{"apiGroup": "rbac.authorization.k8s.io", "kind": "Group", "name": "acme-git"}]}
    case("a file in git takes over no RoleBinding people wrote (members)",
         patch("rolebinding", "members", ORG, more, as_=FLUX_SA, groups=()), took,
         f"changes or deletes only a RoleBinding that git applied; refused: UPDATE {ORG}/members")
    case("prune deletes no RoleBinding people wrote (members)",
         delete("rolebinding", "members", ORG, as_=FLUX_SA, groups=()), took,
         f"changes or deletes only a RoleBinding that git applied; refused: DELETE {ORG}/members")
    case("a file in git changes no RoleBinding another organization's Kustomization applied",
         patch("rolebinding", "members-other-git", ORG, more, as_=FLUX_SA, groups=()), took, f"refused: UPDATE {ORG}/members-other-git")
    case("a file in git changes a RoleBinding its own Kustomization applied",
         patch("rolebinding", "members-from-git", ORG, more, as_=FLUX_SA, groups=()))
    case("prune deletes a RoleBinding its own Kustomization applied",
         delete("rolebinding", "members-from-git", ORG, as_=FLUX_SA, groups=()))
    case("a merged RoleBinding binds no other role", create(rb("members-git", ORG, role="cluster-admin"), as_=FLUX_SA, groups=()),
         "RBAC:attempting to grant RBAC permissions not currently held")
    # RBAC admits a binding of a role whose rules the binder holds, without
    # bind: the policy refuses it.
    for role, kind in (("agent-platform:organization-flux", "ClusterRole"), ("flux-held-subset", "Role")):
        if kind == "Role":
            must(create({"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "Role", "metadata": {"name": role, "namespace": ORG},
                         "rules": [{"apiGroups": [""], "resources": ["secrets"], "verbs": ["get", "list"]}]}, dry=False), "create a Role")
            API.settle()
        case(f"a merged RoleBinding binds no {kind} {role}, whose rules it holds", create(rb("members-git", ORG, role=role, kind=kind), as_=FLUX_SA, groups=()),
             "agent-platform-organization-flux-writes", f"refused: {ORG}/members-git to {kind} {role}")
    token = {"apiVersion": "v1", "kind": "Secret", "type": "kubernetes.io/service-account-token",
             "metadata": {"name": "minted", "namespace": ORG, "annotations": {"kubernetes.io/service-account.name": "kagent-flux"}}}
    case("a merged Secret is no ServiceAccount token", create(token, as_=FLUX_SA, groups=()), "agent-platform-organization-flux-writes",
         f"is no ServiceAccount token; refused: {ORG}/minted")
    # An organization admin (acme-devs, bound by organization-admins) replaces
    # a credential Secret by an update it cannot read back; one git applied
    # stays git's, which admission tells from the stored labels.
    def secret(name, labels=None, namespace=ORG):
        return {"apiVersion": "v1", "kind": "Secret", "type": "Opaque",
                "metadata": {"name": name, "namespace": namespace, **({"labels": labels} if labels else {})},
                "data": {"apiKey": "c3ludGhldGlj"}}
    from_git = {"kustomize.toolkit.fluxcd.io/name": ORG, "kustomize.toolkit.fluxcd.io/namespace": FLUX_NS}
    must(create(secret("tenant-credential-from-git", from_git), dry=False), "create a Secret git applied")
    must(create(secret("tenant-credential-by-people"), dry=False), "create a Secret people wrote")
    admin = ("dana", ("acme-devs",))
    # Real writes: the policy does not hold a dry run (below).
    case("an organization admin replaces no Secret git applied",
         replace(secret("tenant-credential-from-git"), as_=admin[0], groups=admin[1], dry=False), "agent-platform-organization-git-secrets",
         f"is changed in git; refused: {ORG}/tenant-credential-from-git")
    case("an organization admin replaces a Secret people wrote",
         replace(secret("tenant-credential-by-people"), as_=admin[0], groups=admin[1], dry=False))
    case("the organization's Flux ServiceAccount changes a Secret its Kustomization applied",
         replace(secret("tenant-credential-from-git", from_git), as_=FLUX_SA, groups=(), dry=False))
    # agent-manager dry-runs a credential replacement as the person before
    # mode commit writes it to git (giantswarm/agent-platform#1527): a dry run
    # writes nothing, and its answer holds no value the admin did not send.
    case("an organization admin's server-side dry run of a replacement of a Secret git applied is admitted",
         replace(secret("tenant-credential-from-git"), as_=admin[0], groups=admin[1]))
    # A delete answered with the stored Secret reads it: the admin, who may
    # not get Secrets, deletes only with background propagation and only a
    # Secret no finalizer holds.
    held = secret("tenant-credential-held")
    held["metadata"]["finalizers"] = ["example.com/hold"]
    must(create(held, dry=False), "create a Secret a finalizer holds")
    policy = "agent-platform-secret-deletes"
    for cascade in ("orphan", "foreground"):
        case(f"an organization admin deletes no Secret with {cascade} propagation",
             delete("secret", "tenant-credential-by-people", ORG, as_=admin[0], groups=admin[1], cascade=cascade), policy,
             f"refused: {ORG}/tenant-credential-by-people")
    case("an organization admin deletes no Secret a finalizer holds",
         delete("secret", "tenant-credential-held", ORG, as_=admin[0], groups=admin[1], cascade="background"), policy,
         f"refused: {ORG}/tenant-credential-held")
    # The admitted twins, background and no propagation policy (agent-manager's
    # delete), with their answers: prove_secret_deletes.
    case("a requester that may get the Secret deletes it with orphan propagation",
         delete("secret", "tenant-credential-held", ORG, cascade="orphan"))
    # The public namespace's Flux ServiceAccount (public-agents-<organization>,
    # giantswarm/giantswarm#39707), bound as the operator binds it, is held as
    # the private one: RBAC admits each refusal below, the policies refuse it.
    must(create(rb("organization-flux", PUBLIC, role="agent-platform:organization-flux",
                   subjects=[{"kind": "ServiceAccount", "name": PUBLIC, "namespace": FLUX_NS}]), as_=OP, dry=False),
         "bind the public namespace's Flux ServiceAccount")
    API.settle()
    case("a merged RoleBinding of the public namespace binds agent-platform:user",
         create(rb("members-git", PUBLIC, role="agent-platform:user"), as_=PUBLIC_FLUX_SA, groups=()))
    case("a merged RoleBinding of the public namespace binds no ClusterRole agent-platform:organization-flux, whose rules it holds",
         create(rb("members-git", PUBLIC, role="agent-platform:organization-flux"), as_=PUBLIC_FLUX_SA, groups=()), took,
         f"refused: {PUBLIC}/members-git to ClusterRole agent-platform:organization-flux")
    case("a merged Secret of the public namespace is no ServiceAccount token",
         create({**token, "metadata": {**token["metadata"], "namespace": PUBLIC}}, as_=PUBLIC_FLUX_SA, groups=()), took,
         f"is no ServiceAccount token; refused: {PUBLIC}/minted")
    must(create(rb("members", PUBLIC), as_=PERSON, dry=False), f"create RoleBinding {PUBLIC}/members")
    applied_by("members-from-git", PUBLIC, PUBLIC)
    applied_by("members-private-git", ORG, PUBLIC)
    case("a file in git of the public namespace takes over no RoleBinding people wrote",
         patch("rolebinding", "members", PUBLIC, more, as_=PUBLIC_FLUX_SA, groups=()), took, f"refused: UPDATE {PUBLIC}/members")
    case("a file in git of the public namespace changes no RoleBinding the private namespace's Kustomization applied",
         patch("rolebinding", "members-private-git", PUBLIC, more, as_=PUBLIC_FLUX_SA, groups=()), took, f"refused: UPDATE {PUBLIC}/members-private-git")
    case("a file in git of the public namespace changes a RoleBinding its own Kustomization applied",
         patch("rolebinding", "members-from-git", PUBLIC, more, as_=PUBLIC_FLUX_SA, groups=()))
    # agent-platform-organization-git-secrets compares the requester with the
    # Kustomization that applied the Secret, whatever its name.
    public_git = {"kustomize.toolkit.fluxcd.io/name": PUBLIC, "kustomize.toolkit.fluxcd.io/namespace": FLUX_NS}
    must(create(secret("tenant-credential-from-git", public_git, PUBLIC), dry=False), "create a Secret the public namespace's Kustomization applied")
    must(create(secret("tenant-credential-private-git", from_git, PUBLIC), dry=False), "create a Secret of the public namespace the private namespace's Kustomization applied")
    case("the public namespace's Flux ServiceAccount changes a Secret its Kustomization applied",
         replace(secret("tenant-credential-from-git", public_git, PUBLIC), as_=PUBLIC_FLUX_SA, groups=(), dry=False))
    case("the public namespace's Flux ServiceAccount changes no Secret the private namespace's Kustomization applied",
         replace(secret("tenant-credential-private-git", from_git, PUBLIC), as_=PUBLIC_FLUX_SA, groups=(), dry=False),
         "agent-platform-organization-git-secrets", f"is changed in git; refused: {PUBLIC}/tenant-credential-private-git")
    # A Flux controller acting as itself (a platform Kustomization) is not an
    # organization's Flux ServiceAccount.
    case("kustomize-controller as itself is not held as an organization's Flux ServiceAccount",
         create(rb("platform-view", ORG, role="view"), as_=f"system:serviceaccount:{FLUX_NS}:kustomize-controller"))


SECRET_DATA = "c3ludGhldGlj"  # the apiKey of every credential Secret below
GC = "system:serviceaccount:kube-system:generic-garbage-collector"
ADMIN = ("dana", ("acme-devs",))  # agent-platform:admin of ORG by organization-admins: create, update, delete on Secrets, no get


def credential(name, finalizers=None, owner=None):
    meta = {"name": name, "namespace": ORG}
    if finalizers:
        meta["finalizers"] = finalizers
    if owner:
        meta["ownerReferences"] = [owner]
    return {"apiVersion": "v1", "kind": "Secret", "type": "Opaque", "metadata": meta, "data": {"apiKey": SECRET_DATA}}


def delete_secret(name, as_, groups=(), dry=True, query="", **options):
    """A DELETE of a Secret of ORG as a client sends it: DeleteOptions in the
    body (the API server reads the body, not the query, when there is one),
    dryRun=All unless dry is False. no_body=True sends no body (dryRun=All
    in the query)."""
    url = f"/api/v1/namespaces/{ORG}/secrets/{name}{query}"
    if options.pop("no_body", False):
        return kubectl(["delete", "--raw", url + ("&" if "?" in url else "?") + "dryRun=All" if dry else url], None, as_, groups)
    body = {"kind": "DeleteOptions", "apiVersion": "v1", **options, **({"dryRun": ["All"]} if dry else {})}
    return kubectl(["delete", "--raw", url, "-f", "-"], json.dumps(body), as_, groups)


def status_only(rc_out):
    """An admitted delete must be answered with a Status, never with the
    Secret: a requester without get would read it. The case fails on an
    answer that carries the Secret or its data."""
    rc, out = rc_out
    if rc != 0:
        return rc, out
    try:
        answer = json.loads(out)
    except ValueError:
        return 1, f"answered with no JSON: {out}"
    if answer.get("kind") != "Status" or SECRET_DATA in out:
        return 1, f"answered with the {answer.get('kind')}: {out}"
    return 0, f"answered with a Status: {json.dumps(answer.get('details'))}"


def prove_secret_deletes():
    """giantswarm/agent-platform#1355: an organization admin holds create,
    update and delete on Secrets and no get. A DELETE the API server answers
    with the stored object reads the Secret, so
    agent-platform-secret-deletes admits it only for a requester
    that may read it (get, list, watch or patch); every other delete must be
    answered with a Status.

    Every way a Secret DELETE is answered with the object, in k8s.io/apiserver
    v0.36.3 (Kubernetes 1.36) pkg/registry/generic/registry/store.go:
    Store.Delete (1139) takes the update path (1182-1183) when the Secret has
    a finalizer (1173) or the options change its finalizers
    (deletionFinalizersForGarbageCollection, 984-1013: orphanDependents true
    or propagationPolicy Orphan adds orphan, 906-916; Foreground adds
    foregroundDeletion, 952-958), and returns the stored object, data
    included, when finalizers stay (1111-1112, 1196-1197), also on a dry run
    (the update is a dry run, 1105, and returns at 1196-1197). Admission runs on that stored object (1063). Graceful
    deletion never applies to a Secret: rest.BeforeDelete returns not
    graceful for a strategy without CheckGracefulDelete
    (pkg/registry/rest/delete.go:101-106), and the Secret strategy has none
    (k8s.io/kubernetes v1.36.3 pkg/registry/core/secret/strategy.go), so
    gracePeriodSeconds changes nothing. Any other delete goes to storage (1215)
    and finalizeDelete (1394-1418) answers with a Status, as the Secret store
    sets no ReturnDeletedObject (pkg/registry/core/secret/storage/storage.go:37-49).
    Preconditions are checked before any write and refuse with a Conflict
    (pkg/registry/rest/delete.go:84-91)."""
    policy = "agent-platform-secret-deletes"
    for name in ("tenant-credential-plain", "tenant-credential-finalized"):
        must(create(credential(name), dry=False), f"create the Secret {name}")
    must(create(credential("tenant-credential-pinned", finalizers=["example.com/hold"]), dry=False), "create a Secret a finalizer holds")
    refused = f"refused: {ORG}/tenant-credential-plain"
    # The legacy option: orphanDependents true is Orphan (store.go:906-909).
    case("an organization admin deletes no Secret with orphanDependents: true",
         delete_secret("tenant-credential-plain", *ADMIN, orphanDependents=True), policy, refused)
    case("an organization admin deletes no Secret with ?orphanDependents=true and no body",
         delete_secret("tenant-credential-plain", *ADMIN, query="?orphanDependents=true", no_body=True), policy, refused)
    # What is admitted is answered with a Status, dry run or not.
    for what, options in (("no DeleteOptions body (dry run in the query)", {"no_body": True}),
                          ("DeleteOptions without a propagation policy (controller-runtime's)", {}),
                          ("Background propagation", {"propagationPolicy": "Background"}),
                          ("orphanDependents: false", {"orphanDependents": False}),
                          ("gracePeriodSeconds: 30 (a Secret has no graceful deletion)", {"gracePeriodSeconds": 30})):
        case(f"an organization admin's dry-run delete with {what} is answered with a Status, not the Secret",
             status_only(delete_secret("tenant-credential-plain", *ADMIN, **options)))
    for what, options in (("no DeleteOptions body", {"no_body": True}), ("Background propagation", {"propagationPolicy": "Background"})):
        name = "tenant-credential-gone-" + ("raw" if options.get("no_body") else "background")
        must(create(credential(name), dry=False), f"create the Secret {name}")
        case(f"an organization admin's delete with {what} deletes and is answered with a Status, not the Secret",
             status_only(delete_secret(name, *ADMIN, dry=False, **options)))
    case("a delete with a precondition that does not hold is refused with a Conflict before admission",
         delete_secret("tenant-credential-plain", *ADMIN, preconditions={"resourceVersion": "1"}),
         "API:the ResourceVersion in the precondition (1) does not match")
    case("an organization admin deletes no Secret ignoring store read errors",
         delete_secret("tenant-credential-plain", *ADMIN, ignoreStoreReadErrorWithClusterBreakingPotential=True),
         "RBAC:not permitted to do \"unsafe-delete-ignore-read-errors\"")
    case("an organization admin deletes no collection of Secrets (its answer lists them)",
         kubectl(["delete", "--raw", f"/api/v1/namespaces/{ORG}/secrets?dryRun=All"], None, *ADMIN),
         "RBAC:cannot deletecollection resource \"secrets\"")
    # The admin replaces a Secret it wrote with a finalizer (update is its
    # right), then deletes it: the finalizer keeps it, so the delete would be
    # answered with it. The replacement holds only what the admin sent.
    must(kubectl(["replace", "-f", "-"], yaml.safe_dump(credential("tenant-credential-finalized", finalizers=["example.com/mine"])), *ADMIN),
         "an organization admin adds a finalizer to a Secret by an update")
    case("an organization admin deletes no Secret it added a finalizer to by an update",
         delete_secret("tenant-credential-finalized", *ADMIN), policy, f"refused: {ORG}/tenant-credential-finalized")
    # A Secret already being deleted keeps its finalizer: a second delete
    # takes the update path again and would be answered with it.
    must(kubectl(["delete", "secret", "tenant-credential-pinned", "-n", ORG, "--wait=false"]), "start the deletion of the Secret a finalizer holds")
    case("an organization admin deletes no Secret that is being deleted, a finalizer holding it",
         delete_secret("tenant-credential-pinned", *ADMIN, propagationPolicy="Background"), policy, f"refused: {ORG}/tenant-credential-pinned")

    # Who deletes Secrets of an organization namespace and stays admitted.
    # kustomize-controller v1.9.5 (Flux v2.9.5) prunes with Background
    # propagation (internal/controller/kustomization_controller.go:1407-1416)
    # through fluxcd/pkg/ssa v0.76.2, which gets the object first and deletes
    # it with that policy (manager_delete.go:68, 91): as the organization's
    # Flux ServiceAccount, which may get Secrets.
    for name, finalizers in (("tenant-credential-pruned", None), ("tenant-credential-pruned-held", ["example.com/hold"])):
        from_git = credential(name, finalizers=finalizers)
        from_git["metadata"]["labels"] = {"kustomize.toolkit.fluxcd.io/name": ORG, "kustomize.toolkit.fluxcd.io/namespace": FLUX_NS}
        must(create(from_git, dry=False), f"create the Secret {name} git applied")
    case("the organization's Flux ServiceAccount prunes a Secret with Background propagation",
         delete_secret("tenant-credential-pruned", FLUX_SA, propagationPolicy="Background"))
    case("the organization's Flux ServiceAccount, which may get Secrets, prunes a Secret a finalizer holds",
         delete_secret("tenant-credential-pruned-held", FLUX_SA, propagationPolicy="Background"))
    # The namespace controller empties a terminating namespace with a
    # Background DeleteCollection, then item by item
    # (k8s.io/kubernetes v1.36.3 pkg/controller/namespace/deletion/namespaced_resources_deleter.go:325-326, 392-393).
    collection = json.dumps({"kind": "DeleteOptions", "apiVersion": "v1", "propagationPolicy": "Background", "dryRun": ["All"]})
    must(create({**credential("tenant-credential-a"), "metadata": {"name": "tenant-credential-a", "namespace": ORG2}}, dry=False),
         f"create a Secret in {ORG2}, which no finalizer holds")
    # giantswarm/agent-platform#1362: a DeleteCollection runs admission once
    # for each item with the collection request's attributes, which carry no
    # name (request.name is unset), so the policy names each Secret by
    # oldObject, the stored item, and the namespace controller, which may get
    # Secrets, empties the namespace also while a finalizer holds one. A
    # DeleteCollection is answered with the list of its items, data included
    # (store.go:1312-1365), so the policy matches every collection item: a
    # requester who may deletecollection Secrets but not get them is refused
    # at an item, named in the refusal (the items run in parallel, so which
    # one is not fixed).
    must(create({"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "ClusterRole", "metadata": {"name": "secret-collection-deleter"},
                 "rules": [{"apiGroups": [""], "resources": ["secrets"], "verbs": ["deletecollection"]}]}, dry=False),
         "create a ClusterRole that deletes collections of Secrets and reads none")
    must(create(crb("erin-secret-collection-deleter", "secret-collection-deleter", "erin"), dry=False),
         "bind erin to the ClusterRole that deletes collections of Secrets")
    API.settle()
    case("the namespace controller deletes the Secrets of an organization namespace none of which a finalizer holds (DeleteCollection, Background)",
         kubectl(["delete", "--raw", f"/api/v1/namespaces/{ORG2}/secrets", "-f", "-"], collection, NS_CONTROLLER, ()))
    case("a requester who may not get Secrets deletes no collection of Secrets none of which a finalizer holds (DeleteCollection, Background)",
         kubectl(["delete", "--raw", f"/api/v1/namespaces/{ORG2}/secrets", "-f", "-"], collection, "erin", ()), policy,
         f"refused: {ORG2}/tenant-credential-a")
    case("the namespace controller deletes the Secrets of an organization namespace while a finalizer holds some of them (DeleteCollection, Background)",
         kubectl(["delete", "--raw", f"/api/v1/namespaces/{ORG}/secrets", "-f", "-"], collection, NS_CONTROLLER, ()))
    case("a requester who may not get Secrets deletes no collection of Secrets while a finalizer holds one (DeleteCollection, Background)",
         kubectl(["delete", "--raw", f"/api/v1/namespaces/{ORG}/secrets", "-f", "-"], collection, "erin", ()), policy, f"refused: {ORG}/tenant-credential-")
    case("the namespace controller deletes a Secret a finalizer holds (one item, Background)",
         delete_secret("tenant-credential-finalized", NS_CONTROLLER, propagationPolicy="Background"))
    # The garbage collector deletes a dependent with Foreground, Orphan or
    # Background propagation and UID and resourceVersion preconditions
    # (pkg/controller/garbagecollector/garbagecollector.go:627, 638-648;
    # operations.go:53-65); it may get every object.
    owner = json.loads(must(kubectl(["create", "-o", "json", "-f", "-"],
                                    yaml.safe_dump({"apiVersion": "v1", "kind": "ConfigMap", "metadata": {"name": "credential-owner", "namespace": ORG}})),
                            "create the owner of a Secret"))
    owned = json.loads(must(kubectl(["create", "-o", "json", "-f", "-"], yaml.safe_dump(credential("tenant-credential-owned", owner={
        "apiVersion": "v1", "kind": "ConfigMap", "name": "credential-owner", "uid": owner["metadata"]["uid"]}))), "create an owned Secret"))
    pre = {"uid": owned["metadata"]["uid"], "resourceVersion": owned["metadata"]["resourceVersion"]}
    for propagation in ("Foreground", "Orphan", "Background"):
        case(f"the garbage collector deletes an owned Secret with {propagation} propagation and its preconditions",
             delete_secret("tenant-credential-owned", GC, propagationPolicy=propagation, preconditions=pre))


def kept_public_namespace(rc_out):
    """An admitted status write must keep the public namespace the operator
    wrote: agent-platform-operator (0.7 or later) writes it to
    status.capabilities.agentPlatform.publicNamespace, and every reader takes
    it from there. A CRD without the field (organization-operator before
    v2.3.0) has the API server prune it. The case fails on an answer that
    lacks it."""
    rc, out = rc_out
    if rc != 0:
        return rc, out
    try:
        answer = json.JSONDecoder().raw_decode(out)[0]  # stdout's JSON; a warning on stderr follows it
    except ValueError:
        return 1, f"answered with no JSON: {out}"
    got = answer.get("status", {}).get("capabilities", {}).get("agentPlatform", {}).get("publicNamespace")
    if got != PUBLIC:
        return 1, f"the status keeps no public namespace (publicNamespace: {got!r}): the Organization CRD dropped it"
    return 0, f"status.capabilities.agentPlatform.publicNamespace: {got}"


def prove_organizations():
    """The operator's writes of an Organization (the object, not its status):
    its finalizer, nothing else. A finalizer is a write of the whole object,
    which RBAC cannot narrow; a cluster-admin is not held."""
    policy = "agent-platform-organization-operator-organizations"
    only = f"adds or removes its finalizer {FINALIZER} on an Organization and changes nothing else of it"
    case("the operator adds its finalizer to an Organization",
         patch("organization", "payments", None, {"metadata": {"finalizers": [FINALIZER]}}, as_=OP))
    case("the operator removes its finalizer from an Organization",
         patch("organization", "finalized", None, {"metadata": {"finalizers": None}}, as_=OP))
    case("the operator adds no other finalizer to an Organization",
         patch("organization", "payments", None, {"metadata": {"finalizers": [FINALIZER, "example.com/other"]}}, as_=OP), policy, only)
    case("the operator removes no other finalizer from an Organization",
         patch("organization", "held", None, {"metadata": {"finalizers": [FINALIZER]}}, as_=OP), policy, only)
    case("the operator changes no Organization's spec",
         patch("organization", "payments", None, {"spec": {"capabilities": {"agentPlatform": {"harnesses": ["default"]}}}}, as_=OP), policy, only)
    case("the operator changes no Organization's labels",
         patch("organization", "payments", None, {"metadata": {"labels": {"team": "x"}}}, as_=OP), policy, only)
    case("the operator changes no Organization's annotations",
         patch("organization", "payments", None, {"metadata": {"annotations": {"kustomize.toolkit.fluxcd.io/prune": "enabled"}}}, as_=OP), policy, only)
    case("the operator creates no Organization", create(org("minted"), as_=OP), policy, "creates and deletes no Organization")
    case("the operator deletes no Organization", delete("organization", "kaas", None, as_=OP), policy, "creates and deletes no Organization")
    condition = {"type": "AgentPlatformReady", "status": "True", "reason": "Reconciled", "message": "test", "lastTransitionTime": "2026-01-01T00:00:00Z"}
    status = {"namespaces": [{"name": ORG, "capability": "agentPlatform"}],
              "capabilities": {"agentPlatform": {"snapshotPrefix": f"s3://snapshots/{UID}", "publicNamespace": PUBLIC}},
              "conditions": [condition]}
    case("the operator writes an Organization's status, and the status keeps its public namespace",
         kept_public_namespace(kubectl(["patch", "organization", "payments", "--subresource=status", "--type=merge", "--dry-run=server",
                                        "-o", "json", "-p", json.dumps({"status": status})], None, OP)))
    case("a cluster-admin changes an Organization's spec (not held)",
         patch("organization", "payments", None, {"spec": {"capabilities": {"agentPlatform": {"harnesses": ["default"]}}}}, as_=PERSON))


def prove_names():
    """An Organization with the Agent Platform enabled has a name the
    operator can make agents-<name> of; any other is not held."""
    policy = "agent-platform-organization-names"
    long = "a" * 50  # public-agents- + 50 = 64 characters
    case("an Organization with the Agent Platform and a dotted name is refused", create(org("acme.io"), as_=PERSON), policy, "refused: acme.io")
    case("an Organization with the Agent Platform and a name of 50 characters (public-agents-<name> passes 63) is refused",
         create(org(long), as_=PERSON), policy, "a name of at most 49 characters, no dot); refused: " + long)
    case("an Organization with the Agent Platform and a name of 49 characters (public-agents-<name> is 63) is created", create(org("a" * 49), as_=PERSON))
    case("an Organization without the Agent Platform keeps a dotted name (not held)", create(org("acme.io", enabled=None), as_=PERSON))
    case("an Organization of a dotted name gets no Agent Platform",
         patch("organization", "dotted.io", None, {"spec": {"capabilities": {"agentPlatform": {"enabled": True}}}}, as_=PERSON),
         policy, "refused: dotted.io")
    case("an Organization enabled with a dotted name before the policy still takes the prune annotation (only turning it on is held)",
         patch("organization", "enabled.io", None, {"metadata": {"annotations": {"kustomize.toolkit.fluxcd.io/prune": "enabled"}}}, as_=PERSON))


def prove_switch_off():
    """Once enabled, an Organization's Agent Platform stays on: a switch-off
    is refused for every writer, a cluster-admin too."""
    policy = "agent-platform-organization-switch-off"
    off = "the Agent Platform cannot be switched off for an organization yet"
    case("a cluster-admin does not set an enabled Organization's spec.capabilities.agentPlatform.enabled to false",
         patch("organization", "payments", None, {"spec": {"capabilities": {"agentPlatform": {"enabled": False}}}}, as_=PERSON), policy,
         off + ": keep spec.capabilities.agentPlatform.enabled: true; refused: payments")
    case("a cluster-admin does not remove an enabled Organization's spec.capabilities.agentPlatform.enabled",
         patch("organization", "payments", None, {"spec": {"capabilities": {"agentPlatform": {"enabled": None}}}}, as_=PERSON), policy, off)
    case("a cluster-admin does not remove an enabled Organization's spec.capabilities.agentPlatform",
         patch("organization", "payments", None, {"spec": {"capabilities": {"agentPlatform": None}}}, as_=PERSON), policy, off)
    case("a cluster-admin does not remove an enabled Organization's spec.capabilities",
         patch("organization", "payments", None, {"spec": {"capabilities": None}}, as_=PERSON), policy, off)
    case("an Organization without the Agent Platform takes spec.capabilities.agentPlatform.enabled: false (not held)",
         patch("organization", "kaas", None, {"spec": {"capabilities": {"agentPlatform": {"enabled": False}}}}, as_=PERSON))


def prove_labels():
    case("a cluster-admin creates a namespace without the organization labels", create(ns("team-b"), as_=PERSON))
    case("a cluster-admin creates no namespace with them", create(ns("team-b", LABELS), as_=PERSON), "agent-platform-organization-labels")
    names = "agent-platform-organization-namespace-names"
    case("a cluster-admin creates no namespace named agents-* (an organization's fixed name)", create(ns("agents-ledger"), as_=PERSON), names,
         "creates a namespace named agents-* or public-agents-*, an organization namespace; refused for jose: agents-ledger")
    case("a cluster-admin creates no namespace named public-agents-* (an organization's public namespace)", create(ns("public-agents-ledger"), as_=PERSON),
         names, "refused for jose: public-agents-ledger")
    case("a cluster-admin creates a namespace whose name only contains agents", create(ns("team-agents"), as_=PERSON))
    case("a cluster-admin creates the namespace public-agents (no organization's name)", create(ns("public-agents"), as_=PERSON))
    targets = "agent-platform-organization-target-namespaces"

    def into(name, namespace, target):
        k = kustomization(name, namespace, uid=False)
        k["spec"]["targetNamespace"] = target
        return k
    case("a cluster-admin creates no Kustomization into agents-* (an organization namespace)",
         create(into("tenant", PLAIN, ORG), as_=PERSON), targets, f"refused for jose: {PLAIN}/tenant into {ORG}")
    case("a cluster-admin creates no Kustomization into public-agents-*, in the Flux namespace either",
         create(into("tenant", FLUX_NS, PUBLIC), as_=PERSON), targets, f"refused for jose: {FLUX_NS}/tenant into {PUBLIC}")
    case("a cluster-admin creates a Kustomization into a namespace that is no organization's", create(into("tenant", PLAIN, PLAIN), as_=PERSON))
    case("a cluster-admin moves no Kustomization into an organization namespace",
         patch("kustomization", "installation", FLUX_NS, {"spec": {"targetNamespace": ORG2}}, as_=PERSON), targets, f"into {ORG2}")
    case("a cluster-admin changes an organization's Kustomization and keeps its spec.targetNamespace (not held)",
         patch("kustomization", ORG, FLUX_NS, {"metadata": {"finalizers": ["finalizers.fluxcd.io"]}}, as_=PERSON))
    labels = "agent-platform-organization-labels"
    case("a cluster-admin creates no namespace with the space label", create(ns("team-b", {SPACE: "public"}), as_=PERSON), labels,
         f"refused for jose: {SPACE}")
    case("a cluster-admin makes no organization namespace public", patch("namespace", ORG, None, {"metadata": {"labels": {SPACE: "public"}}}, as_=PERSON),
         labels, f"refused for jose: {SPACE}")
    case("a cluster-admin removes no space label", patch("namespace", PUBLIC, None, {"metadata": {"labels": {SPACE: None}}}, as_=PERSON),
         labels, f"refused for jose: {SPACE}")
    case("a cluster-admin changes no space label", patch("namespace", PUBLIC, None, {"metadata": {"labels": {SPACE: "private"}}}, as_=PERSON),
         labels, f"refused for jose: {SPACE}")
    # The namespace's status and finalize subresources keep a change of its
    # labels (the namespace strategies reset only spec or status).
    case("a cluster-admin makes no organization namespace public through namespaces/status",
         kubectl(["patch", "namespace", ORG, "--subresource=status", "--type=merge", "--dry-run=server",
                  "-p", json.dumps({"metadata": {"labels": {SPACE: "public"}}})], None, PERSON), labels, f"refused for jose: {SPACE}")
    current = json.loads(must(kubectl(["get", "namespace", ORG, "-o", "json"]), f"get namespace {ORG}"))

    def finalize(labels, as_):
        body = {**current, "metadata": {**current["metadata"], "labels": labels}}
        return kubectl(["replace", "--raw", f"/api/v1/namespaces/{ORG}/finalize?dryRun=All", "-f", "-"], json.dumps(body), as_)
    case("a cluster-admin makes no organization namespace public through namespaces/finalize",
         finalize({**current["metadata"]["labels"], SPACE: "public"}, PERSON), labels, f"refused for jose: {SPACE}")
    case("the namespace controller finalizes an organization namespace, its labels kept", finalize(current["metadata"]["labels"], NS_CONTROLLER))
    case("a cluster-admin adds no organization label to a namespace",
         patch("namespace", PLAIN, None, {"metadata": {"labels": {"agent-platform.giantswarm.io/organization": "x"}}}, as_=PERSON), "agent-platform-organization-labels")
    case("a cluster-admin changes no organization label",
         patch("namespace", ORG, None, {"metadata": {"labels": {"agent-platform.giantswarm.io/organization": "other"}}}, as_=PERSON), "agent-platform-organization-labels")
    case("a cluster-admin removes no organization label",
         patch("namespace", ORG, None, {"metadata": {"labels": {"agent-platform.giantswarm.io/organization-uid": None}}}, as_=PERSON), "agent-platform-organization-labels")
    case("a cluster-admin changes another label of an organization namespace",
         patch("namespace", ORG, None, {"metadata": {"labels": {"team": "payments"}}}, as_=PERSON))
    case("the operator changes an organization label", patch("namespace", ORG, None, {"metadata": {"labels": {"agent-platform.giantswarm.io/organization": "other"}}}, as_=OP))


def prove_admin_bindings():
    """Only the operator writes a RoleBinding to agent-platform:admin in an
    organization namespace: it derives organization-admins from the
    Organization's spec.admins. An admin holds the role's rules, so RBAC lets
    it bind the role without `bind`; the policy refuses it."""
    policy = "agent-platform-organization-admin-bindings"
    admins = [{"apiGroup": "rbac.authorization.k8s.io", "kind": "Group", "name": "acme-devs"},
              {"apiGroup": "rbac.authorization.k8s.io", "kind": "Group", "name": "acme-leads"}]
    for role in ("agent-platform:user", "agent-platform:editor"):
        case(f"an organization admin binds {role}", create(rb("members-new", ORG, role=role), *ADMIN))
    case("an organization admin binds no agent-platform:admin, whose rules it holds",
         create(rb("admins-new", ORG, role="agent-platform:admin"), *ADMIN), policy,
         f"refused for dana: CREATE {ORG}/admins-new")
    case("an organization admin adds no subject to organization-admins",
         patch("rolebinding", "organization-admins", ORG, {"subjects": admins}, *ADMIN), policy, f"UPDATE {ORG}/organization-admins")
    case("a cluster-admin binds no agent-platform:admin in an organization namespace",
         create(rb("admins-new", ORG, role="agent-platform:admin"), as_=PERSON), policy, f"refused for {PERSON}: CREATE {ORG}/admins-new")
    case("a cluster-admin changes no subject of organization-admins",
         patch("rolebinding", "organization-admins", ORG, {"subjects": admins}, as_=PERSON), policy)
    case("a cluster-admin deletes no organization-admins", delete("rolebinding", "organization-admins", ORG, as_=PERSON), policy,
         f"DELETE {ORG}/organization-admins")
    case("a cluster-admin deletes another binding of an organization namespace", delete("rolebinding", "members", ORG, as_=PERSON))
    case("a cluster-admin binds agent-platform:admin outside organization namespaces (not held)",
         create(rb("admins-new", PLAIN, role="agent-platform:admin"), as_=PERSON))
    case("the operator binds the organization's admins", create(rb("admins-new", ORG2, role="agent-platform:admin"), as_=OP))
    case("the operator changes the admins", patch("rolebinding", "organization-admins", ORG, {"subjects": admins}, as_=OP))
    case("the operator empties the admins", patch("rolebinding", "organization-admins", ORG, {"subjects": []}, as_=OP))
    case("the operator deletes the admins", delete("rolebinding", "organization-admins", ORG, as_=OP))
    case("the namespace controller deletes organization-admins of a terminating namespace",
         delete("rolebinding", "organization-admins", OLD, as_=NS_CONTROLLER))
    case("a cluster-admin deletes no organization-admins of a terminating namespace",
         delete("rolebinding", "organization-admins", OLD, as_=PERSON), policy)
    case("the garbage collector removes the finalizer of an admin binding's foreground deletion",
         patch("rolebinding", "leaving-admins", ORG, {"metadata": {"finalizers": None}}, as_=GC))
    case("the garbage collector changes no subject of an admin binding",
         patch("rolebinding", "leaving-admins", ORG, {"subjects": admins}, as_=GC), policy, f"refused for {GC}: UPDATE {ORG}/leaving-admins")
    case("the namespace controller deletes the RoleBindings of an organization namespace as a collection",
         kubectl(["delete", "--raw", f"/apis/rbac.authorization.k8s.io/v1/namespaces/{ORG}/rolebindings?dryRun=All"], as_=NS_CONTROLLER))
    case("a cluster-admin deletes no collection that holds an admin binding",
         kubectl(["delete", "--raw", f"/apis/rbac.authorization.k8s.io/v1/namespaces/{ORG}/rolebindings?dryRun=All"], as_=PERSON), policy,
         f"refused for {PERSON}: DELETE {ORG}/")


def prove_subjects():
    for kind, name, extra in (("Group", "system:authenticated", {}), ("Group", "system:serviceaccounts", {}),
                              ("User", "system:anonymous", {}), ("User", "system:serviceaccount:kagent:kagent-controller", {}),
                              ("ServiceAccount", "kagent-controller", {"namespace": "kagent"})):
        subject = {"kind": kind, "name": name, **extra, **({} if kind == "ServiceAccount" else {"apiGroup": "rbac.authorization.k8s.io"})}
        case(f"a RoleBinding in an organization namespace binds no {kind} {extra.get('namespace', '') and extra['namespace'] + '/'}{name}",
             create(rb("s", ORG, subjects=[subject]), as_=PERSON), "agent-platform-organization-rolebinding-subjects")
    case("a RoleBinding binds a ServiceAccount of its own namespace",
         create(rb("s", ORG, subjects=[{"kind": "ServiceAccount", "name": "ci", "namespace": ORG}]), as_=PERSON))
    case("a RoleBinding binds the user of a ServiceAccount of its own namespace",
         create(rb("s", ORG, subjects=[{"apiGroup": "rbac.authorization.k8s.io", "kind": "User", "name": f"system:serviceaccount:{ORG}:ci"}]), as_=PERSON))
    case("a RoleBinding outside organization namespaces is not held",
         create(rb("s", PLAIN, subjects=[{"apiGroup": "rbac.authorization.k8s.io", "kind": "Group", "name": "system:authenticated"}]), as_=PERSON))
    # The default everyone, system:authenticated: the operator's binding of it
    # in a public namespace is the one exception to the system: rule.
    policy = "agent-platform-organization-rolebinding-subjects"
    default = [{"apiGroup": "rbac.authorization.k8s.io", "kind": "Group", "name": "system:authenticated"}]
    for what, args, by in (
            ("the operator binds everyone (system:authenticated) to platform-user in a public namespace, by agent-platform:everyone",
             (everyone(PUBLIC, default), OP), None),
            ("the operator binds everyone in no private namespace", (everyone(ORG, default), OP), policy),
            ("a cluster-admin binds everyone in no public namespace", (everyone(PUBLIC, default), PERSON), policy),
            ("the operator binds everyone by no other binding name", (everyone(PUBLIC, default, name="everyone"), OP), policy),
            ("the operator binds everyone to no other role", (everyone(PUBLIC, default, role="agent-platform:user"), OP), policy),
            ("the operator binds everyone with no other subject",
             (everyone(PUBLIC, default + [{"apiGroup": "rbac.authorization.k8s.io", "kind": "Group", "name": "acme-devs"}]), OP), policy)):
        case(what, create(args[0], as_=args[1]), by)
    # RBAC: the operator holds `bind` on agent-platform:platform-user (none of
    # its rules), and on no other role by that grant.
    answers = {r: can_i("bind", f"clusterroles.rbac.authorization.k8s.io/{r}", PUBLIC, OP)
               for r in ("agent-platform:platform-user", "agent-platform:user", "agent-platform:editor")}
    wrong = {r: a for r, a in answers.items() if a != ("yes" if r == "agent-platform:platform-user" else "no")}
    case("the operator may bind agent-platform:platform-user and no other tenant role (agent-platform:organization-everyone)",
         (1 if wrong else 0, json.dumps(answers)))
    case("the garbage collector removes the finalizer of a foreground deletion of the everyone binding",
         patch("rolebinding", "agent-platform:everyone", PUBLIC2, {"metadata": {"finalizers": None}}, as_=GC))
    case("the garbage collector changes no subject of the everyone binding",
         patch("rolebinding", "agent-platform:everyone", PUBLIC2,
               {"subjects": default + [{"apiGroup": "rbac.authorization.k8s.io", "kind": "Group", "name": "acme-devs"}]}, as_=GC), policy)


def everyone(namespace, subjects, name="agent-platform:everyone", role="agent-platform:platform-user"):
    """The operator's binding of the installation's everyone in a public namespace."""
    return rb(name, namespace, role=role, subjects=subjects)


def apply_everyone(policy, what):
    """Replace policies by those of another render (another everyone), in force."""
    for d in policy:
        must(kubectl(["apply", "--server-side", "-f", "-"], yaml.safe_dump(d)), f"apply {d['kind']} {d['metadata']['name']} ({what})")
    API.settle(policy)


def prove_reader_in_flux_namespace(shared):
    """agent-manager installed in the Flux namespace: the rule that binds a
    ServiceAccount of the Flux namespace to agent-platform:organization-flux
    only leaves a ServiceAccount of the binding map to the reader rules, which
    hold it alone to its release reader; the organization's Flux
    ServiceAccount stays held to organization-flux. Applied last: it replaces
    the operator's policies of the default render."""
    apply_everyone(shared, "agent-manager in the Flux namespace")
    am = [{"kind": "ServiceAccount", "name": AGENT_MANAGER, "namespace": FLUX_NS}]
    objects = "agent-platform-organization-operator-objects"
    case("agent-manager in the Flux namespace: the operator binds it to its release reader",
         create(rb(AM_READER, ORG, role=AM_READER, subjects=am), as_=OP))
    case("agent-manager in the Flux namespace: the operator binds it to nothing but its release reader",
         create(rb("agent-platform:organization-flux", ORG, role="agent-platform:organization-flux", subjects=am), as_=OP),
         objects, "to one of its own ClusterRoles")
    case("agent-manager in the Flux namespace: the operator binds the organization's Flux ServiceAccount to the release reader not",
         create(rb(AM_READER, ORG, role=AM_READER, subjects=[{"kind": "ServiceAccount", "name": ORG, "namespace": FLUX_NS}]), as_=OP), objects)
    case("agent-manager in the Flux namespace: a cluster-admin binds no agent-manager in an organization namespace",
         create(rb(AM_READER, ORG, role=AM_READER, subjects=am), as_=PERSON),
         "agent-platform-organization-rolebinding-subjects", f"ServiceAccount {FLUX_NS}/{AGENT_MANAGER}")


def prove_everyone_sa(sa):
    """A ServiceAccount everyone (agents-payments/ci), a system: identity: the
    operator's binding of it in a public namespace passes, spelled as the
    ServiceAccount or as its User name (one RBAC identity); a cluster-admin's
    is refused. In agents-payments, where the system: rule admits a
    ServiceAccount of the namespace, no member binding names it, in any
    spelling; another ServiceAccount of the namespace is not held."""
    apply_everyone(sa, "ServiceAccount everyone")
    policy = "agent-platform-organization-rolebinding-subjects"
    as_user = [{"apiGroup": "rbac.authorization.k8s.io", "kind": "User", "name": "system:serviceaccount:agents-payments:ci"}]
    only = ("a system: subject of the everyone of the installation (tenants.platform.users) is bound in an organization namespace only by the "
            f"agent-platform-operator RoleBinding agent-platform:everyone; refused: {ORG}/members-ci binds User/system:serviceaccount:agents-payments:ci")
    for what, subjects in (("as a ServiceAccount of the namespace", [{"kind": "ServiceAccount", "name": "ci", "namespace": ORG}]),
                           ("as a ServiceAccount without a namespace", [{"kind": "ServiceAccount", "name": "ci"}]),
                           ("by its User name", as_user)):
        case(f"ServiceAccount everyone: an organization admin binds it as members in no spelling: {what}",
             create(rb("members-ci", ORG, role="agent-platform:editor", subjects=subjects), *ADMIN), policy, only)
    case("ServiceAccount everyone: an organization admin binds another ServiceAccount of the namespace as members",
         create(rb("members-ci", ORG, role="agent-platform:editor", subjects=[{"kind": "ServiceAccount", "name": "deploy"}]), *ADMIN))
    case("ServiceAccount everyone: the operator binds it in a public namespace, by agent-platform:everyone",
         create(everyone(PUBLIC, SA_EVERYONE), as_=OP))
    case("ServiceAccount everyone: the operator binds it by its User name, the same identity", create(everyone(PUBLIC, as_user), as_=OP))
    case("ServiceAccount everyone: a cluster-admin binds it in no public namespace", create(everyone(PUBLIC, SA_EVERYONE), as_=PERSON), policy,
         "ServiceAccount agents-payments/ci")


def prove_everyone_oidc(oidc):
    """An installation whose everyone is OIDC groups (no system: subject): the
    operator's binding of them in a public namespace passes, and the groups
    stay ordinary groups (giantswarm/giantswarm#39641, option A): the
    operator binds one as the organization's admins, an admin as members,
    and the organization's files in git as members. system:authenticated,
    no part of everyone here, is refused even in the operator's binding.
    Applied last: it replaces the subjects policy of the default render."""
    apply_everyone(oidc, "OIDC everyone")
    policy = "agent-platform-organization-rolebinding-subjects"
    first = OIDC_EVERYONE[:1]
    case("the operator binds everyone (the OIDC groups) to platform-user in a public namespace, by agent-platform:everyone",
         create(everyone(PUBLIC, OIDC_EVERYONE), as_=OP))
    case("OIDC everyone: the operator binds an everyone group as the organization's admins",
         patch("rolebinding", "organization-admins", ORG, {"subjects": first}, as_=OP))
    case("OIDC everyone: an organization admin binds an everyone group as members",
         create(rb("members-everyone", ORG, role="agent-platform:user", subjects=first), *ADMIN))
    case("OIDC everyone: the organization's files in git bind an everyone group as members",
         create(rb("members-everyone-git", ORG, role="agent-platform:user", subjects=first), as_=FLUX_SA, groups=()))
    case("OIDC everyone: the operator binds no system:authenticated, which is not everyone here",
         create(everyone(PUBLIC, [{"apiGroup": "rbac.authorization.k8s.io", "kind": "Group", "name": "system:authenticated"}]), as_=OP), policy,
         "binds no system: group or user")


def prove_helmreleases():
    case("the organization's Flux ServiceAccount writes agent-manager's shape", create(helmrelease("a", ORG), as_=FLUX_SA))
    case("the organization's Flux ServiceAccount writes no valuesFrom",
         create(helmrelease("a", ORG, valuesFrom=[{"kind": "Secret", "name": "tenant-credential-x"}]), as_=FLUX_SA), "agent-platform-organization-helmreleases")
    case("an editor writes no valuesFrom", create(helmrelease("a", ORG, valuesFrom=[{"kind": "Secret", "name": "tenant-credential-x"}]), as_=BOB, groups=()),
         "agent-platform-organization-helmreleases")
    for field, value in (("postRenderers", [{"kustomize": {"patches": [{"patch": "[]", "target": {"kind": "Deployment"}}]}}]),
                         ("kubeConfig", {"secretRef": {"name": "kubeconfig"}}),
                         ("targetNamespace", "kagent"), ("storageNamespace", "kagent"),
                         ("chart", {"spec": {"chart": "agent", "sourceRef": {"kind": "HelmRepository", "name": "x"}}})):
        extra = {field: value, **({"chartRef": None} if field == "chart" else {})}
        case(f"a HelmRelease sets no {field}", create(helmrelease("a", ORG, **extra), as_=PERSON), "agent-platform-organization-helmreleases")
    case("a HelmRelease installs from no other OCIRepository", create(helmrelease("a", ORG, chartRef={"kind": "OCIRepository", "name": "evil"}), as_=PERSON),
         "agent-platform-organization-helmreleases")
    case("a HelmRelease installs from no OCIRepository of another namespace",
         create(helmrelease("a", ORG, chartRef={"kind": "OCIRepository", "name": "agent", "namespace": "kagent"}), as_=PERSON),
         "agent-platform-organization-helmreleases")
    case("a HelmRelease installs from its namespace's OCIRepository named with the namespace",
         create(helmrelease("a", ORG, chartRef={"kind": "OCIRepository", "name": "agent", "namespace": ORG}), as_=PERSON))
    case("a HelmRelease runs as no other ServiceAccount", create(helmrelease("a", ORG, serviceAccountName="kagent-controller"), as_=PERSON),
         "agent-platform-organization-helmreleases")
    case("a HelmRelease runs as the organization's Helm ServiceAccount, never the controller's default",
         create(helmrelease("a", ORG, serviceAccountName=None), as_=PERSON), "agent-platform-organization-helmreleases")
    case("a HelmRelease written before the lock takes an annotation", patch("helmrelease", "legacy", ORG,
         {"metadata": {"annotations": {"reconcile.fluxcd.io/requestedAt": "now"}}}, as_=PERSON))
    case("a HelmRelease written before the lock changes no spec", patch("helmrelease", "legacy", ORG, {"spec": {"values": {"x": 1}}}, as_=PERSON),
         "agent-platform-organization-helmreleases")
    case("the operator is not held", create(helmrelease("a", ORG, valuesFrom=[{"kind": "Secret", "name": "x"}]), as_=OP))
    case("a HelmRelease outside organization namespaces is not held", create(helmrelease("a", PLAIN, valuesFrom=[{"kind": "Secret", "name": "x"}]), as_=PERSON))


def prove_delete_intent():
    policy = "agent-platform-organization-delete-intent"
    case("an Organization with the Agent Platform and without prune: enabled is not deleted", delete("organization", "payments", None, as_=PERSON),
         policy, "with the Agent Platform enabled erases its Agent Platform: set the annotation kustomize.toolkit.fluxcd.io/prune: enabled on payments first")
    case("an Organization with the Agent Platform and prune: disabled is not deleted", delete("organization", "kept", None, as_=PERSON), policy)
    case("an Organization with the Agent Platform and prune: enabled is deleted", delete("organization", "retired", None, as_=PERSON))
    case("an Organization without spec.capabilities.agentPlatform is deleted (not held)", delete("organization", "kaas", None, as_=PERSON))
    case("an Organization with the Agent Platform disabled is deleted (not held)", delete("organization", "off", None, as_=PERSON))
    case("an Organization with the Agent Platform off that still carries the operator's finalizer is deleted (not held: no hold)",
         delete("organization", "switched-off", None, as_=PERSON))
    in_git = "erased only once its delete pull request merged"
    case("an Organization in git with prune: enabled is not deleted", delete("organization", "in-git", None, as_=PERSON), policy, in_git)
    case("an Organization missing from git with prune: enabled is not deleted", delete("organization", "lost", None, as_=PERSON), policy,
         "set the annotation agent-platform.giantswarm.io/delete-pull-request to the URL of the merged pull request that removed the file")
    case("an Organization whose delete pull request merged is deleted", delete("organization", "merged", None, as_=PERSON))


def prove_egress_floor():
    for origin in ("https://muster.muster.svc", "https://kagent-controller.kagent.svc.cluster.local:8083", "https://kubernetes.default",
                   "http://localhost:8080", "https://app.localhost", "https://metadata.google.internal", "https://muster",
                   f"https://{API_HOST}:6443", "https://*.acme.example.io", "https://*.svc.cluster.local",
                   "tls://postgres.kagent.svc:5432"):
        case(f"an EgressPolicy names no {origin}", create(egress("e", ORG, "https://api.github.com", origin), as_=PERSON),
             "agent-platform-organization-egress-floor")
    case("an EgressPolicy names public origins", create(egress("e", ORG, "https://api.github.com", "https://*.github.com",
                                                                f"https://console.{API_HOST}", "tls://db.example.com:5432"), as_=PERSON))
    case("an EgressPolicy outside organization namespaces is not held", create(egress("e", PLAIN, "https://kubernetes.default"), as_=PERSON))


def prove_copies():
    case("a cluster-admin changes no copy's spec", patch("ocirepository", "agent", ORG, {"spec": {"url": "oci://evil.example.io/agent"}}, as_=PERSON),
         "agent-platform-organization-copies")
    case("a cluster-admin removes no copy's label", patch("ocirepository", "agent", ORG, {"metadata": {"labels": {OBJECT_LABEL: None}}}, as_=PERSON),
         "agent-platform-organization-copies")
    case("a cluster-admin deletes no copy", delete("ocirepository", "agent", ORG, as_=PERSON), "agent-platform-organization-copies")
    case("a cluster-admin creates no object with the copies' label", create(ocirepository(ORG2), as_=PERSON), "agent-platform-organization-copies")
    case("a cluster-admin creates the same object without the label", create(ocirepository(ORG2, labelled=False), as_=PERSON))
    case("source-controller adds its finalizer to a copy", patch("ocirepository", "agent", ORG, {"metadata": {"finalizers": ["finalizers.fluxcd.io"]}},
                                                                  as_=SOURCE_CONTROLLER))
    case("the operator changes its copy", patch("ocirepository", "agent", ORG, {"spec": {"interval": "10m"}}, as_=OP))
    case("a cluster-admin changes no curated copy (a field beside metadata)",
         patch("serviceaccount", "workers", ORG, {"automountServiceAccountToken": True}, as_=PERSON), "agent-platform-organization-copies")
    case("a cluster-admin changes no curated copy's source annotation",
         patch("serviceaccount", "workers", ORG, {"metadata": {"annotations": {"agent-platform.giantswarm.io/copied-from": "kagent/other"}}}, as_=PERSON),
         "agent-platform-organization-copies")
    case("a cluster-admin adds another annotation to a curated copy",
         patch("serviceaccount", "workers", ORG, {"metadata": {"annotations": {"example.com/note": "x"}}}, as_=PERSON))
    case("the namespace controller deletes a copy", delete("ocirepository", "agent", ORG, as_=NS_CONTROLLER))


def prove_sandbox():
    """No Kyverno runs on this API server, so the PolicyException below
    changes nothing here: what it proves is that the refusals come from the
    ValidatingAdmissionPolicies (named in each refusal), which check_render
    shows are admissionregistration.k8s.io objects. A Kyverno
    PolicyException excepts from Kyverno's own policies only; it has no
    field that names a ValidatingAdmissionPolicy."""
    must(create({"apiVersion": "kyverno.io/v2", "kind": "PolicyException", "metadata": {"name": "agents-everything", "namespace": "kagent"},
                 "spec": {"exceptions": [{"policyName": "*", "ruleNames": ["*"]}],
                          "match": {"any": [{"resources": {"namespaces": ["agents-*"], "kinds": ["*"]}}]}}}, dry=False),
         "create a Kyverno PolicyException for agents-*")
    case("the operator writes the organization's copy of the platform WorkerPool", create(workerpool(ORG), as_=OP))
    for what, pool in (("another runtime class", workerpool(ORG, sandbox_class="microvm")),
                       ("another worker template", {**workerpool(ORG), "spec": {**workerpool(ORG)["spec"], "template": {"serviceAccountName": "kagent-controller"}}})):
        case(f"with a PolicyException for agents-*, a WorkerPool with {what} is refused", create(pool, as_=OP),
             "agent-platform-organization-workerpool-copy")
    case("with a PolicyException for agents-*, only the operator writes a WorkerPool", create(workerpool(ORG), as_=PERSON),
         "agent-platform-organization-workers")
    deployment = {"apiVersion": "apps/v1", "kind": "Deployment", "metadata": {"name": f"{POOL}-x", "namespace": ORG, "labels": {"ate.dev/worker-pool": POOL}},
                  "spec": {"selector": {"matchLabels": {"app": "w"}}, "template": {"metadata": {"labels": {"app": "w"}},
                           "spec": {"containers": [{"name": "c", "image": "registry.k8s.io/pause:3.10"}]}}}}
    case("with a PolicyException for agents-*, only Substrate's controllers write a worker Deployment", create(deployment, as_=PERSON),
         "agent-platform-organization-workers")


def prove_conversion():
    """Substrate's conversion Job (ate-system:ate-convert) moves the WorkerPools
    to ate.dev/v1 in the 1.x to 2.0 upgrade: it deletes and creates the
    operator's WorkerPool copies in the organization namespaces and in the
    platform public namespace, and writes nothing else the operator alone
    writes there. A cluster-admin stays refused."""
    workers, copies = "agent-platform-organization-workers", "agent-platform-organization-copies"
    public_workers = f"agent-platform-{PLATFORM_PUBLIC}-workers"

    def copy(namespace):
        pool = workerpool(namespace)
        pool["metadata"]["labels"] = {OBJECT_LABEL: "curated"}
        pool["metadata"]["annotations"] = {"agent-platform.giantswarm.io/copied-from": f"kagent/{POOL}"}
        return pool

    must(create(copy(ORG), as_=OP, dry=False), f"the operator copies the platform WorkerPool into {ORG}")
    case("the conversion Job deletes an organization's WorkerPool copy (crds prepare)", delete("workerpool", POOL, ORG, as_=CONVERT))
    case("the conversion Job creates an organization's WorkerPool copy (crds restore)", create(copy(ORG2), as_=CONVERT))
    case("kubernetes-admin deletes no organization's WorkerPool copy", delete("workerpool", POOL, ORG, as_=KUBE_ADMIN), (workers, copies))
    case("kubernetes-admin creates no organization's WorkerPool copy", create(copy(ORG2), as_=KUBE_ADMIN), (workers, copies))
    case("kubernetes-admin creates no unlabelled WorkerPool in an organization namespace", create(workerpool(ORG2), as_=KUBE_ADMIN), workers,
         "only agent-platform-operator")
    case("the conversion Job deletes no other copy of the operator (WorkerPools only)", delete("ocirepository", "agent", ORG, as_=CONVERT), copies)
    deployment = {"apiVersion": "apps/v1", "kind": "Deployment", "metadata": {"name": f"{POOL}-x", "namespace": ORG, "labels": {"ate.dev/worker-pool": POOL}},
                  "spec": {"selector": {"matchLabels": {"app": "w"}}, "template": {"metadata": {"labels": {"app": "w"}},
                           "spec": {"containers": [{"name": "c", "image": "registry.k8s.io/pause:3.10"}]}}}}
    case("the conversion Job writes no worker Deployment in an organization namespace", create(deployment, as_=CONVERT), workers,
         "only Substrate controllers write deployments")
    case("the conversion Job deletes the WorkerPool copy in public-agents (crds prepare)", delete("workerpool", POOL, PLATFORM_PUBLIC, as_=CONVERT))
    case("kubernetes-admin deletes no WorkerPool copy in public-agents", delete("workerpool", POOL, PLATFORM_PUBLIC, as_=KUBE_ADMIN), public_workers,
         f"in the platform public namespace {PLATFORM_PUBLIC} only agent-platform-operator")


def kagent_object(kind, name, namespace, spec):
    return {"apiVersion": "api.kagent.dev/v1alpha3", "kind": kind, "metadata": {"name": name, "namespace": namespace}, "spec": spec}


def harness(namespace):
    """A copy of the platform Harness, as the operator writes it."""
    return kagent_object("Harness", "kagent", namespace, {
        "substrate": {"snapshotPolicy": {"location": f"s3://snapshots/{namespace}"}, "workerPoolRef": {"name": POOL}},
        "workload": {"image": "ghcr.io/x/adk@sha256:" + "a" * 64}, "kagent": {}})


def remote_mcp_server(namespace, secret=None):
    spec = {"description": "a tool server", "url": "https://tools.example.com/mcp"}
    if secret:
        spec["headersFrom"] = [{"name": "Authorization", "valueFrom": {"type": "Secret", "name": secret, "key": "token"}}]
    return kagent_object("RemoteMCPServer", "tools", namespace, spec)


def mcpserver(name, namespace, headers=(), auth=None):
    spec = {"type": "streamable-http", "url": "https://api.github.com/mcp"}
    if headers:
        spec["headersFrom"] = [{"name": f"X-H{n}", "valueFrom": {"type": "Secret", "name": h, "key": "value"}} for n, h in enumerate(headers)]
    if auth:
        spec["auth"] = auth
    return {"apiVersion": "muster.giantswarm.io/v1alpha1", "kind": "MCPServer", "metadata": {"name": name, "namespace": namespace}, "spec": spec}


def prove_muster_credential_refs():
    """In an organization namespace a muster MCPServer names only
    tenant-credential-* Secrets of its own namespace, as headersFrom and as
    either clientCredentialsSecretRef, for every writer (giantswarm/giantswarm#39475)."""
    message = "may name only tenant credentials"
    oauth = lambda ref: {"type": "oauth", "authorizationServer": {"issuer": "https://github.com", "clientCredentialsSecretRef": ref}}  # noqa: E731
    exchange = lambda ref: {"type": "none", "tokenExchange": {"enabled": True, "dexTokenEndpoint": "https://github.com/token",  # noqa: E731
                                                              "connectorId": "c", "clientCredentialsSecretRef": ref}}
    case("an MCPServer naming tenant credentials of its own namespace is admitted",
         create(mcpserver("own", ORG, ["tenant-credential-gh"], oauth({"name": "tenant-credential-gh", "namespace": ORG})), as_=PERSON))
    case("an MCPServer header from a Secret outside the prefix is refused",
         create(mcpserver("r-header", ORG, ["platform-token"]), as_=PERSON), REFS, message)
    case("an OAuth client Secret outside the prefix is refused",
         create(mcpserver("r-oauth", ORG, auth=oauth({"name": "github-oauth-client"})), as_=PERSON), REFS, message)
    case("an OAuth client Secret of another namespace is refused",
         create(mcpserver("r-foreign", ORG, auth=oauth({"name": "tenant-credential-gh", "namespace": ORG2})), as_=PERSON), REFS, message)
    case("a token exchange client Secret outside the prefix is refused",
         create(mcpserver("r-exchange", ORG, auth=exchange({"name": "exchange-client"})), as_=PERSON), REFS, message)
    case("a token exchange client Secret of another namespace is refused",
         create(mcpserver("r-exchange-foreign", ORG, auth=exchange({"name": "tenant-credential-gh", "namespace": ORG2})), as_=PERSON), REFS, message)
    case("an MCPServer outside the organization namespaces is not held",
         create(mcpserver("plain", PLAIN, ["platform-token"]), as_=PERSON))


def prove_platform_public_namespace():
    """The platform public namespace public-agents (giantswarm/giantswarm#39639):
    a fixed name with no organization label. The kagent namespace's policies
    hold it by name; the operator writes its copies there and nothing else;
    its workers are held as an organization's (SR1)."""
    lock, refs, _ = PLATFORM_POLICIES
    scope, objects = "agent-platform-organization-operator-scope", "agent-platform-organization-operator-objects"
    workers, copy = f"agent-platform-{PLATFORM_PUBLIC}-workers", f"agent-platform-{PLATFORM_PUBLIC}-workerpool-copy"
    case("a cluster-admin creates the namespace public-agents, as the chart does (no organization namespace rule holds the name)",
         create(ns(PLATFORM_PUBLIC), as_=PERSON, dry=False))
    for n in ("kagent", PLATFORM_PUBLIC):
        must(create(rb("platform-editors", n, subjects=[{"apiGroup": "rbac.authorization.k8s.io", "kind": "User", "name": ERIN}]), dry=False),
             f"bind {ERIN} as editor of {n}")
    API.settle()

    # The HelmRelease lock and the credential-reference rule: the same answer
    # in the kagent namespace and in public-agents, none in another namespace.
    for n in ("kagent", PLATFORM_PUBLIC):
        case(f"an editor writes agent-manager's HelmRelease shape in {n}", create(helmrelease("shared", n), as_=ERIN, groups=()))
        case(f"an editor's HelmRelease in {n} sets no valuesFrom",
             create(helmrelease("shared", n, valuesFrom=[{"kind": "Secret", "name": "kagent-db"}]), as_=ERIN, groups=()),
             lock, f"in the namespaces kagent and {PLATFORM_PUBLIC}, a HelmRelease sets none of")
        case(f"an editor's RemoteMCPServer in {n} names no Secret the editor may not get",
             create(remote_mcp_server(n, secret="model-key"), as_=ERIN, groups=()), refs, "may name only Secrets its writer may get")
        case(f"an editor writes a RemoteMCPServer in {n} that names no Secret", create(remote_mcp_server(n), as_=ERIN, groups=()))
    case("a HelmRelease with valuesFrom outside the platform namespaces is not held by the lock",
         create(helmrelease("shared", PLAIN, valuesFrom=[{"kind": "Secret", "name": "x"}]), as_=PERSON))
    kagent_release = helmrelease("kagent", "kagent", chart={"spec": {"chart": "kagent", "sourceRef": {"kind": "HelmRepository", "name": "x"}}}, chartRef=None)
    case("kagent's release writer writes kagent's own HelmRelease in the kagent namespace",
         create(kagent_release, as_="fog", groups=("fog-deployers", "system:masters")))
    case("kagent's release writer writes no HelmRelease of kagent's shape in public-agents",
         create({**kagent_release, "metadata": {"name": "kagent", "namespace": PLATFORM_PUBLIC}}, as_="fog", groups=("fog-deployers", "system:masters")),
         lock, "sets none of spec.chart")

    # The operator's scope: its four kinds, nothing else; in an organization
    # namespace each of the others stays admitted.
    netpol = {"apiVersion": "networking.k8s.io/v1", "kind": "NetworkPolicy", "metadata": {"name": "substrate-workers-ingress", "namespace": PLATFORM_PUBLIC},
              "spec": {"podSelector": {}, "policyTypes": ["Ingress"]}}
    for what, obj in (("a Harness copy", harness(PLATFORM_PUBLIC)), ("the WorkerPool copy", workerpool(PLATFORM_PUBLIC, replicas=4)),
                      ("a network policy copy", netpol), ("the agent chart's OCIRepository", ocirepository(PLATFORM_PUBLIC))):
        case(f"the operator writes {what} in public-agents", create(obj, as_=OP))

    # The kagent namespace: the agent chart's OCIRepository by name, created
    # or adopted (agent-manager created it with the first agent there) and
    # updated, never deleted; no other object of the scope's kinds.
    kagent_scope = "in kagent only the OCIRepository agent (no delete)"
    case("the operator creates the agent chart's OCIRepository in the kagent namespace", create(ocirepository("kagent"), as_=OP))
    agent_managers = ocirepository("kagent", labelled=False)
    agent_managers["metadata"]["labels"] = {"app.kubernetes.io/managed-by": "agent-manager"}
    must(create(agent_managers, dry=False), "create agent-manager's chart source in the kagent namespace")
    case("the operator adopts agent-manager's chart source in the kagent namespace",
         patch("ocirepository", "agent", "kagent", {"metadata": {"labels": {OBJECT_LABEL: "namespace", "app.kubernetes.io/managed-by": "agent-platform-operator"}},
                                                     "spec": {"interval": "30m"}}, as_=OP))
    case("the operator deletes no chart source in the kagent namespace", delete("ocirepository", "agent", "kagent", as_=OP), scope, kagent_scope)
    other_source = ocirepository("kagent", labelled=False)
    other_source["metadata"]["name"] = "dashboards"
    case("the operator creates no other OCIRepository in the kagent namespace", create(other_source, as_=OP), scope, kagent_scope)
    case("the operator writes no network policy in the kagent namespace",
         create({**netpol, "metadata": {**netpol["metadata"], "namespace": "kagent"}}, as_=OP), scope, kagent_scope)
    quota = {"apiVersion": "v1", "kind": "ResourceQuota", "metadata": {"name": "agent-platform-organization-objects"}, "spec": {"hard": {"pods": "10"}}}
    others = (("a ResourceQuota", quota), ("a HelmRelease", helmrelease("shared", None)),
              ("an Agent", kagent_object("Agent", "a", None, {"template": {"ref": {"name": "t"}}, "harnessRef": {"name": "kagent"}})),
              ("an AgentTemplate", kagent_object("AgentTemplate", "t", None, {})), ("a RemoteMCPServer", remote_mcp_server(None)))
    for what, obj in others:
        for n, by in ((PLATFORM_PUBLIC, scope), (ORG, None)):
            o = {**obj, "metadata": {**obj["metadata"], "namespace": n}}
            case(f"the operator writes {'no ' + what.split(' ', 1)[1] if by else what} in {n}", create(o, as_=OP), by,
                 f"in {PLATFORM_PUBLIC} only harnesses, egresspolicies, workerpools, networkpolicies, ciliumnetworkpolicies, ocirepositories" if by else None)

    # Its objects: the WorkerPool's ServiceAccount by name, no other, no RoleBinding.
    case("the operator copies the WorkerPool's ServiceAccount into public-agents", create(sa(POOL, PLATFORM_PUBLIC, uid=False), as_=OP))
    must(create(sa(POOL, PLATFORM_PUBLIC, uid=False), dry=False), "create the pool's ServiceAccount in public-agents")
    case("the operator deletes the WorkerPool's ServiceAccount in public-agents", delete("serviceaccount", POOL, PLATFORM_PUBLIC, as_=OP))
    case("the operator writes no other ServiceAccount in public-agents", create(sa("kagent-flux", PLATFORM_PUBLIC, uid=False), as_=OP),
         objects, f"and in {PLATFORM_PUBLIC} only {POOL}")
    # A renamed pool or ServiceAccount: the operator prunes its earlier copy,
    # labelled curated, and no other ServiceAccount.
    for name, labels in (("old-workers", {OBJECT_LABEL: "curated"}), ("kagent-flux", {})):
        must(create({"apiVersion": "v1", "kind": "ServiceAccount", "metadata": {"name": name, "namespace": PLATFORM_PUBLIC, "labels": labels}},
                    dry=False), f"create the ServiceAccount {name} in public-agents")
    case("the operator deletes its earlier curated ServiceAccount copy in public-agents", delete("serviceaccount", "old-workers", PLATFORM_PUBLIC, as_=OP))
    case("the operator deletes no other ServiceAccount in public-agents", delete("serviceaccount", "kagent-flux", PLATFORM_PUBLIC, as_=OP),
         objects, f"and in {PLATFORM_PUBLIC} only {POOL}")
    case("the operator creates no other ServiceAccount in public-agents, labelled curated or not",
         create({"apiVersion": "v1", "kind": "ServiceAccount", "metadata": {"name": "new-workers", "namespace": PLATFORM_PUBLIC,
                                                                          "labels": {OBJECT_LABEL: "curated"}}}, as_=OP),
         objects, f"and in {PLATFORM_PUBLIC} only {POOL}")
    case("the operator writes no RoleBinding in public-agents", create(rb("op", PLATFORM_PUBLIC), as_=OP), objects,
         "writes RoleBindings only in organization namespaces")

    # The workers, held as an organization's (SR1).
    for what, pool in (("another runtime class", workerpool(PLATFORM_PUBLIC, sandbox_class="microvm")),
                       ("another worker template", {**workerpool(PLATFORM_PUBLIC), "spec": {**workerpool(PLATFORM_PUBLIC)["spec"],
                                                                                             "template": {"serviceAccountName": "kagent-controller"}}}),
                       ("another name", workerpool(PLATFORM_PUBLIC, name="wide"))):
        case(f"the operator writes no WorkerPool with {what} in public-agents", create(pool, as_=OP), copy,
             f"a WorkerPool in the platform public namespace {PLATFORM_PUBLIC} is a copy of the WorkerPool kagent/{POOL}")
    must(create(workerpool(PLATFORM_PUBLIC), as_=OP, dry=False), "the operator copies the platform WorkerPool into public-agents")
    case("the operator changes the replicas of the WorkerPool copy in public-agents",
         patch("workerpool", POOL, PLATFORM_PUBLIC, {"spec": {"replicas": 0}}, as_=OP))
    case("a cluster-admin writes no WorkerPool in public-agents", create(workerpool(PLATFORM_PUBLIC, replicas=4), as_=PERSON), workers,
         f"in the platform public namespace {PLATFORM_PUBLIC} only agent-platform-operator")
    deployment = {"apiVersion": "apps/v1", "kind": "Deployment",
                  "metadata": {"name": f"{POOL}-x", "namespace": PLATFORM_PUBLIC, "labels": {"ate.dev/worker-pool": POOL}},
                  "spec": {"selector": {"matchLabels": {"app": "w"}}, "template": {"metadata": {"labels": {"app": "w"}},
                           "spec": {"containers": [{"name": "c", "image": "registry.k8s.io/pause:3.10"}]}}}}
    case("a cluster-admin writes no worker Deployment in public-agents", create(deployment, as_=PERSON), workers,
         "only Substrate controllers write deployments labelled ate.dev/worker-pool")
    case("ate-controller writes the worker Deployment in public-agents",
         create(deployment, as_=f"system:serviceaccount:{SUBSTRATE_NS}:ate-controller"))
    # A CONNECT names the pod only: no kubelet runs here, so an admitted exec
    # fails after admission, for want of a node.
    for name in (f"{POOL}-6d9f8-abcde", "debug"):
        must(create({"apiVersion": "v1", "kind": "Pod", "metadata": {"name": name, "namespace": PLATFORM_PUBLIC},
                     "spec": {"containers": [{"name": "c", "image": "registry.k8s.io/pause:3.10"}]}}, dry=False), f"create the pod {name}")
    case("no one execs into a worker in public-agents, a cluster-admin neither",
         kubectl(["exec", "-n", PLATFORM_PUBLIC, f"{POOL}-6d9f8-abcde", "--", "true"], as_=PERSON), workers,
         f"no one execs into or attaches to a Substrate worker ({POOL}-*)")
    case("an exec into another pod of public-agents passes admission (the API server then finds no node)",
         kubectl(["exec", "-n", PLATFORM_PUBLIC, "debug", "--", "true"], as_=PERSON), "API:does not have a host assigned")


def main():
    global API
    meta, chart = sys.argv[1:3]
    roles, policies, others = check_render(chart)
    with tempfile.TemporaryDirectory() as tmp:
        all_crds = crds(meta, tmp)
        API = APIServer()
        try:
            must(kubectl(["apply", "--server-side", "-f", "-"], all_crds), "install the CRDs")
            must(kubectl(["wait", "--for=condition=Established", "crd", "--all", "--timeout=60s"]), "wait for the CRDs")
            fixtures()
            install(roles, policies)
            for prove in (prove_roles, prove_operator, prove_label_repair, prove_organizations, prove_names, prove_switch_off, prove_flux_role, prove_secret_deletes, prove_labels, prove_admin_bindings, prove_subjects, prove_helmreleases,
                          prove_delete_intent, prove_egress_floor, prove_copies, prove_sandbox, prove_platform_public_namespace,
                          prove_conversion, prove_muster_credential_refs):
                prove()
            prove_kustomization_reader(others["kustomization-reader"])
            prove_everyone_oidc(others["oidc"])
            prove_everyone_sa(others["sa"])
            prove_reader_in_flux_namespace(others["flux-shared"])
        finally:
            API.stop()
    failed = [n for ok, n in results if not ok]
    print(f"{len(results) - len(failed)}/{len(results)} cases as expected")
    if failed:
        fail("; ".join(failed))


if __name__ == "__main__":
    main()
