#!/usr/bin/env python3
"""Assert what the admins of the platform public namespace public-agents write
there (giantswarm/giantswarm#39879, epic giantswarm/giantswarm#39639), on a
local API server.

The connectivity chart is rendered with agentPlatformOrganizations.enabled,
muster, workspace-manager and agent-manager on (its minted skills credential) and
agentPlatformOrganizations.platformPublicAdmins as the meta chart derives it.
On a local API server (tests/apiserver.py: envtest's etcd and kube-apiserver,
RBAC on, kagent's CRDs at the floor of components.kagent-crds.versionRange
and muster's MCPServer CRD at the floor of components.muster.versionRange)
the rendered tenant ClusterRoles, the Namespace public-agents with its
bindings and the Helm ServiceAccount's Role, and every rendered admission
policy that selects public-agents or every namespace are applied, among them
the ones under test: agent-platform-platform-public-secrets, -rolebindings,
-egress-floor and -vertex, agent-platform-platform-tenant-credential-refs,
agent-platform-platform-tenant-session-credentials and
agent-platform-organizations-admin-rolebindings. Then, for an admin bound by
the rendered agent-platform:admin binding (a writer without `get` on
Secrets) in public-agents:

- an Opaque tenant-credential-* Secret is created and replaced; a
  service-account-token Secret under the prefix is refused, for a
  cluster-admin too; no other Secret is created or replaced (a `get` grant
  on one Secret by resourceNames does not count); a delete stays admitted;
- a RoleBinding to agent-platform:user or editor for a group or a
  ServiceAccount of public-agents is admitted, and the admin changes and
  deletes it; one to agent-platform:admin, one with a system: group or a
  ServiceAccount of another namespace is refused; the chart's
  agent-platform:editor and agent-platform:admin bindings are neither
  changed nor deleted;
- no binding named agent-platform* is created (the chart's names), and a
  member binding a cluster-admin wrote with a system: group is not deleted;
- an agent-platform:organizations-admin who is also such an admin binds a
  member there; one who is not stays refused, there and in a namespace that
  is no organization's;
- an EgressPolicy to a *.svc host or to the installation's API is refused,
  one to an external host admitted; one that sends a person's grant from a
  credentialProvider is refused, and admitted for agent-platform-operator,
  which copies the platform's curated policies there, but not for it in the
  kagent namespace;
- a Vertex ModelConfig without apiKeySecret or with a location that is a
  host is refused, a valid one naming a tenant credential admitted, and an
  OpenAI ModelConfig at the provider's URL too (no listener rule here);
- an MCPServer naming tenant-credential-* Secrets as headersFrom and as its
  OAuth client is admitted, three of them too (they do not count toward the
  two the authorizer is asked about), and an Agent's credentialRef; one
  naming another Secret, the skills credential under its tenant-credential-
  name, or a client Secret of another namespace is refused, and admitted
  for a writer who may get it (a cluster-admin, or a get on that one
  Secret); three other names are refused by the limit, for a cluster-admin
  too (a headersFrom entry without a type is not tried: muster's CRD at its
  floor requires the type);
- a client Secret of another namespace is asked about there: a writer who
  may get every Secret of public-agents but none of the kagent namespace
  names none of the kagent namespace;
- in the kagent namespace, `get` stays the only way: an admin there names
  no tenant-credential-* Secret it may not get;
- agent-manager's ServiceAccount refreshes the installation's skills
  credential and workspace-manager's applies a workspace's sync credentials
  (each with its chart's Role, no `get` on the namespace), and neither writes
  another Secret;
- with agent-manager off, the skills credential its values name stays the
  installation's: it passes the reference rule by no prefix (that render's
  rule applied in place of the first).

Every refused case is admitted for a cluster-admin (but the
service-account-token Secret and the limit, which hold for every writer),
and the agents' Helm ServiceAccount writes as before. Every refusal is the
policy's own message, never an evaluation error.

Needs PyYAML and openssl. HELM selects the binary. Network:
gsoci.azurecr.io (kagent-crds, muster), github.com (the envtest binaries,
cached in .bin/).

Usage: verify-platform-public-admission.py META_CHART CONNECTIVITY_CHART
"""
import importlib.util
import json
import os
import subprocess
import sys

import yaml

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import floors  # noqa: E402
from apiserver import APIServer  # noqa: E402

_spec = importlib.util.spec_from_file_location("components_charts", os.path.join(HERE, "verify-components-charts.py"))
cc = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(cc)

HELM = os.environ.get("HELM", "helm")
RBAC = "rbac.authorization.k8s.io"
RELEASE_NS = "agent-platform"
KAGENT = "kagent"
PUBLIC = "public-agents"
PLAIN = "team-a"  # no organization's namespace
API_HOST = "api.acme.example.io"
PERSON = "jose"  # with system:masters: a cluster-admin, as Flux's and the chart's writers are
ADMIN = "pat"  # agent-platform:admin in public-agents through the chart's binding (a User subject)
OLGA = "olga"  # agent-platform:organizations-admin, and an admin of public-agents through the chart's binding (a Group subject)
ALICE = "alice"  # agent-platform:organizations-admin only
RITA = "rita"  # agent-platform:admin in public-agents by her own binding, and get on the one Secret rita-key
ERIN = "erin"  # agent-platform:admin in the kagent namespace
GINA = "gina"  # agent-platform:admin in public-agents by her own binding, and get on every Secret there (none in kagent)
CONNECTOR_ADMINS = "connector-admins"  # OLGA's group
HELM_SA = f"system:serviceaccount:{PUBLIC}:kagent-flux"  # the agents' Helm ServiceAccount (kagent.fluxServiceAccountName)
# agentPlatformOrganizations.platformPublicAdmins, as the meta chart derives it.
ADMINS = [{"apiGroup": RBAC, "kind": "User", "name": ADMIN}, {"apiGroup": RBAC, "kind": "Group", "name": CONNECTOR_ADMINS}]
# The installation's skills credential under its earlier tenant-credential- name
# (agent-manager.skills.mintGitAuthSecret).
SKILLS = "tenant-credential-agent-manager-skills-token"
SHARED = "shared-model-key"  # a Secret of public-agents outside the prefix, the platform's
# The installation's skills credential under its current name, and the user
# agent-manager's ServiceAccount authenticates as (agent-manager.fullnameOverride),
# its release in a namespace of its own (agentManager.namespace, as the meta
# chart derives it then).
AM_SKILLS = "agent-manager-skills-token"
AM_NS = "managers"
AM_SA = f"system:serviceaccount:{AM_NS}:agent-manager"
# The user workspace-manager's ServiceAccount authenticates as (workspace-manager.fullnameOverride).
OPERATOR = f"system:serviceaccount:{RELEASE_NS}:agent-platform-operator"
WM_SA = f"system:serviceaccount:{RELEASE_NS}:workspace-manager"
# A skills credential agent-manager's values still name while the component is off.
OUTGROWN = "tenant-credential-platform-skills"
POLICIES = ("agent-platform-platform-public-secrets", "agent-platform-platform-public-rolebindings",
            "agent-platform-platform-public-egress-floor", "agent-platform-platform-public-vertex",
            "agent-platform-platform-tenant-credential-refs", "agent-platform-organizations-admin-rolebindings",
            "agent-platform-platform-tenant-session-credentials")
SECRETS, BINDINGS, EGRESS, VERTEX, REFS, ORG_ADMIN, SESSION = POLICIES
OPERATOR_SCOPE = "agent-platform-organization-operator-scope"
KAGENT_CRDS = ("egresspolicies.api.kagent.dev", "modelconfigs.api.kagent.dev", "agents.api.kagent.dev")

API = None
results = []


def fail(msg):
    sys.exit(f"FAIL: {msg}")


def run(cmd):
    return subprocess.run(cmd, capture_output=True, text=True)


def docs(r, what):
    if r.returncode != 0:
        fail(f"{what}: the render failed:\n{r.stderr}")
    return [d for d in yaml.safe_load_all(r.stdout) if d]


# ---- the render --------------------------------------------------------------

def render(chart, *extra):
    operator = os.path.join(HERE, "fixtures", "organizations-operator-values.yaml")
    return docs(run([HELM, "template", "t", chart, "--namespace", RELEASE_NS, "-f", operator,
                     "--set", "ingress.parentRefs[0].name=x", "--set", "kagent.harness.snapshotLocation=s3://a/b",
                     "--set", "kagent.database.postgres.readWriteConnectionStringSecretRef.name=kagent-db", "--set", "substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-db", "--set", f"kagent.namespaceOverride={KAGENT}",
                     # agent-manager's resource server and the platform client.
                     "--set", "global.domain=ci.example.com", "--set", "global.identity.issuerUrl=https://dex.ci.example.com",
                     "--set", "global.identity.clientId=platform", "--set", "global.identity.existingSecret=platform-oauth",
                     "--set", "components.kagent.enabled=true", "--set", "agentPlatformOrganizations.enabled=true",
                     "--set", f"agentPlatformOrganizations.apiHostnames[0]={API_HOST}", "--set", "llmRouting.enabled=true",
                     "--api-versions", "admissionregistration.k8s.io/v1/MutatingAdmissionPolicy",
                     "--set", "components.agent-manager.enabled=true", "--set", "agent-manager.skills.mintGitAuthSecret=true",
                     "--set", f"agentManager.namespace={AM_NS}",
                     "--set", "components.workspace-manager.enabled=true", "--set", "workspace-manager.fullnameOverride=workspace-manager",
                     "--set-json", f"agentPlatformOrganizations.platformPublicAdmins={json.dumps(ADMINS)}", *extra]),
                "connectivity " + " ".join(extra))


POLICY_KINDS = {"ValidatingAdmissionPolicy": "ValidatingAdmissionPolicyBinding", "MutatingAdmissionPolicy": "MutatingAdmissionPolicyBinding"}


def selects(selector, labels):
    """A metav1.LabelSelector matches labels; no selector matches every namespace."""
    if not selector:
        return True
    ops = {"In": lambda k, v: labels.get(k) in v, "NotIn": lambda k, v: labels.get(k) not in v,
           "Exists": lambda k, v: k in labels, "DoesNotExist": lambda k, v: k not in labels}
    return (all(labels.get(k) == v for k, v in (selector.get("matchLabels") or {}).items())
            and all(ops[e["operator"]](e["key"], e.get("values") or []) for e in selector.get("matchExpressions") or []))


def installed(objs):
    """The rendered objects under test: the tenant ClusterRoles and
    organizations-admin, the Namespace public-agents with its RoleBindings,
    the Helm ServiceAccount with its Role, and every admission policy whose
    namespaceSelector matches public-agents (or that has none), with its
    bindings: so an admitted case passes every policy of the render, not only
    the six under test."""
    roles = ("agent-platform:user", "agent-platform:editor", "agent-platform:admin", "agent-platform:organizations-admin")
    namespace = next((d for d in objs if d["kind"] == "Namespace" and d["metadata"]["name"] == PUBLIC), None)
    if namespace is None:
        fail(f"the render has no Namespace {PUBLIC}")
    labels = {**(namespace["metadata"].get("labels") or {}), "kubernetes.io/metadata.name": PUBLIC}
    policies = {d["metadata"]["name"] for d in objs if d["kind"] in POLICY_KINDS
                and selects(d["spec"].get("matchConstraints", {}).get("namespaceSelector"), labels)}
    out = [d for d in objs if (d["kind"] == "ClusterRole" and d["metadata"]["name"] in roles)
           or d is namespace
           or (d["kind"] in ("ServiceAccount", "Role", "RoleBinding") and d["metadata"].get("namespace") == PUBLIC)
           or (d["kind"] in POLICY_KINDS and d["metadata"]["name"] in policies)
           or (d["kind"] in POLICY_KINDS.values() and d["spec"]["policyName"] in policies)]
    print(f"installed policies: {', '.join(sorted(policies))}")
    got = {(d["kind"], d["metadata"]["name"]) for d in out}
    for want in [("ClusterRole", r) for r in roles] + [("RoleBinding", "agent-platform:admin"), ("RoleBinding", "agent-platform:editor"),
                                                      ("RoleBinding", "kagent-flux-agent-releases")] + \
                [(k, p) for p in POLICIES for k in ("ValidatingAdmissionPolicy", "ValidatingAdmissionPolicyBinding")]:
        if want not in got:
            fail(f"the render has no {want[0]} {want[1]}")
    admin = next(d for d in out if d["kind"] == "RoleBinding" and d["metadata"]["name"] == "agent-platform:admin")
    if admin["roleRef"]["name"] != "agent-platform:admin" or admin["subjects"] != ADMINS:
        fail(f"the RoleBinding agent-platform:admin in {PUBLIC} binds {admin['roleRef']} to {admin['subjects']}, want agent-platform:admin to {ADMINS}")
    return out


def crds(meta):
    values = yaml.safe_load(open(os.path.join(meta, "values.yaml")))
    c = values["components"]["kagent-crds"]
    r = run([HELM, "template", "t", f"{c['repository']}/kagent-crds", "--version", floors.floor("kagent-crds", meta)])
    out = [d for d in docs(r, "kagent-crds") if d.get("metadata", {}).get("name") in KAGENT_CRDS]
    c = values["components"]["muster"]
    url = f"{c['repository']}/{c['chart']}"
    version = cc.floor_chart("muster", url, c["versionRange"])
    r = run([HELM, "show", "crds", url, "--version", version])
    out += [d for d in docs(r, "muster's CRDs") if d.get("metadata", {}).get("name") == "mcpservers.muster.giantswarm.io"]
    if len(out) != len(KAGENT_CRDS) + 1:
        fail(f"the CRDs found are {[d['metadata']['name'] for d in out]}, want {list(KAGENT_CRDS)} and mcpservers.muster.giantswarm.io")
    return "\n---\n".join(yaml.safe_dump(d) for d in out)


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


def who(as_):
    """A persona and its groups: never system:masters but for the cluster-admin."""
    return {PERSON: (None, ("system:masters",)), OLGA: (OLGA, (CONNECTOR_ADMINS,))}.get(as_, (as_, ()))


def create(obj, as_, dry=True):
    user, groups = who(as_)
    return kubectl(["create", "-f", "-"] + (["--dry-run=server"] if dry else []), yaml.safe_dump(obj), user, groups)


def replace(obj, as_):
    """An update without a resourceVersion: what a writer who may not read the object sends."""
    user, groups = who(as_)
    return kubectl(["replace", "-f", "-", "--dry-run=server"], yaml.safe_dump(obj), user, groups)


def server_apply(obj, as_, manager):
    """A server-side apply, as a controller writes; a new object's is a CREATE."""
    user, groups = who(as_)
    return kubectl(["apply", "--server-side", f"--field-manager={manager}", "-f", "-", "--dry-run=server"], yaml.safe_dump(obj), user, groups)


def patch(kind, name, ns, body, as_):
    user, groups = who(as_)
    return kubectl(["patch", kind, name, "-n", ns, "--type=merge", "-p", json.dumps(body), "--dry-run=server"], None, user, groups)


def delete(kind, name, ns, as_):
    user, groups = who(as_)
    return kubectl(["delete", kind, name, "-n", ns, "--dry-run=server", "--wait=false"], None, user, groups)


def case(name, rc_out, by=None, msg=None):
    """by=None: admitted. by=<policy>: refused by that ValidatingAdmissionPolicy,
    with msg in its message, never by an expression that fails to evaluate
    (which refuses too under failurePolicy Fail). A tuple names every policy that
    refuses the write: the API server's answer carries one of them."""
    rc, out = rc_out
    last = out.strip().splitlines()[-1] if out.strip() else ""
    if by is None:
        ok = rc == 0
    else:
        ok = (rc != 0 and any(f"ValidatingAdmissionPolicy '{p}'" in out for p in ([by] if isinstance(by, str) else by)) and "denied request" in out
              and "resulted in error" not in out and "failed expression" not in out and (msg is None or msg in out))
    results.append((ok, name))
    print(("ok:  " if ok else "FAIL:"), name, "|", last)


def refused(name, obj_write, by, msg, admitted_write=None):
    """A case refused for the admin, and its twin admitted for a cluster-admin."""
    case(name + " is refused", obj_write(ADMIN), by, msg)
    case(name + " is admitted for a cluster-admin", (admitted_write or obj_write)(PERSON))


# ---- objects -----------------------------------------------------------------

def ns(name):
    return {"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": name}}


def secret(name, type_="Opaque", annotations=None, namespace=PUBLIC):
    meta = {"name": name, "namespace": namespace}
    if annotations:
        meta["annotations"] = annotations
    return {"apiVersion": "v1", "kind": "Secret", "metadata": meta, "type": type_, "stringData": {"value": "x"}}


def rb(name, role, subjects, namespace=PUBLIC, kind="ClusterRole"):
    return {"apiVersion": f"{RBAC}/v1", "kind": "RoleBinding", "metadata": {"name": name, "namespace": namespace},
            "roleRef": {"apiGroup": RBAC, "kind": kind, "name": role}, "subjects": subjects}


def group(name):
    return [{"apiGroup": RBAC, "kind": "Group", "name": name}]


def user(name):
    return [{"apiGroup": RBAC, "kind": "User", "name": name}]


def egress(name, origin):
    return {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "EgressPolicy", "metadata": {"name": name, "namespace": PUBLIC},
            "spec": {"destinations": [{"origin": origin}]}}


def vertex(name, **block):
    spec = {"provider": "AnthropicVertexAI", "model": "claude", "apiKeySecret": "tenant-credential-vertex",
            "apiKeySecretKey": "GOOGLE_APPLICATION_CREDENTIALS",
            "anthropicVertexAI": {"projectID": "vertex-test", "location": "global", **block}}
    return {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "ModelConfig", "metadata": {"name": name, "namespace": PUBLIC}, "spec": spec}


def mcpserver(name, headers=(), oauth=None, namespace=PUBLIC):
    spec = {"type": "streamable-http", "url": "https://api.github.com/mcp"}
    if headers:
        spec["headersFrom"] = [{"name": f"X-H{n}", "valueFrom": {"type": "Secret", "name": h, "key": "value"}}
                               for n, h in enumerate(headers)]
    if oauth:
        spec["auth"] = {"type": "oauth", "authorizationServer": {"issuer": "https://github.com", "clientCredentialsSecretRef": oauth}}
    return {"apiVersion": "muster.giantswarm.io/v1alpha1", "kind": "MCPServer", "metadata": {"name": name, "namespace": namespace}, "spec": spec}


def agent(name, credential):
    skill = {"name": "s", "source": {"path": "s", "git": {"url": "https://example.com/x.git", "commit": "0" * 40,
                                                          "credentialRef": {"name": credential, "key": "token"}}}}
    return {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "Agent", "metadata": {"name": name, "namespace": PUBLIC},
            "spec": {"harnessRef": {"name": "kagent"}, "template": {"inline": {"description": "d", "skills": [skill]}}}}


def role(name, *rules):
    return {"apiVersion": f"{RBAC}/v1", "kind": "Role", "metadata": {"name": name, "namespace": PUBLIC},
            "rules": [{"apiGroups": [""], "resources": ["secrets"], **r} for r in rules]}


def sa(user_):
    _, _, namespace, name = user_.split(":")
    return [{"kind": "ServiceAccount", "name": name, "namespace": namespace}]


def crb(name, role, subject):
    return {"apiVersion": f"{RBAC}/v1", "kind": "ClusterRoleBinding", "metadata": {"name": name},
            "roleRef": {"apiGroup": RBAC, "kind": "ClusterRole", "name": role}, "subjects": user(subject)}


# ---- the proof ---------------------------------------------------------------

def fixtures(objs):
    for n in (KAGENT, PLAIN):
        must(create(ns(n), PERSON, dry=False), f"create namespace {n}")
    order = ("Namespace", "ServiceAccount", "ClusterRole", "Role", "RoleBinding")
    for d in sorted((d for d in objs if d["kind"] in order), key=lambda d: order.index(d["kind"])):
        apply(d)
    for o in ({"apiVersion": f"{RBAC}/v1", "kind": "ClusterRole", "metadata": {"name": "operator-egress"},
               "rules": [{"apiGroups": ["api.kagent.dev"], "resources": ["egresspolicies"], "verbs": ["get", "create", "update"]}]},
              crb("operator-egress", "operator-egress", OPERATOR),  # the operator's chart's grant
              crb("olga-organizations-admin", "agent-platform:organizations-admin", OLGA),
              crb("alice-organizations-admin", "agent-platform:organizations-admin", ALICE),
              rb("rita-admin", "agent-platform:admin", user(RITA)),
              {"apiVersion": f"{RBAC}/v1", "kind": "Role", "metadata": {"name": "rita-key-reader", "namespace": PUBLIC},
               "rules": [{"apiGroups": [""], "resources": ["secrets"], "verbs": ["get"], "resourceNames": ["rita-key"]}]},
              rb("rita-key-reader", "rita-key-reader", user(RITA), kind="Role"),
              rb("erin-admin", "agent-platform:admin", user(ERIN), namespace=KAGENT),
              rb("gina-admin", "agent-platform:admin", user(GINA)),
              role("secret-reader", {"verbs": ["get"]}), rb("gina-secret-reader", "secret-reader", user(GINA), kind="Role"),
              # agent-manager's chart's Role: get and update on the skills
              # credential by name; and update on SHARED, as if a second grant
              # gave it one.
              role("agent-manager-skills-token", {"verbs": ["get", "update"], "resourceNames": [AM_SKILLS, SKILLS]},
                   {"verbs": ["update"], "resourceNames": [SHARED]}),
              rb("agent-manager-skills-token", "agent-manager-skills-token", sa(AM_SA), kind="Role"),
              # workspace-manager's chart's Role in the workspaces' namespace: create and patch, no get.
              role("workspace-manager", {"verbs": ["create", "patch"]}),
              rb("workspace-manager", "workspace-manager", sa(WM_SA), kind="Role"),
              # A member binding a cluster-admin wrote with a system: group.
              rb("system-legacy", "agent-platform:user", group("system:serviceaccounts:kube-system")),
              secret(SHARED), secret("rita-key"), secret(AM_SKILLS)):
        apply(o)


def install(objs):
    policies = [d for d in objs if d["kind"] in (*POLICY_KINDS, *POLICY_KINDS.values())]
    for d in policies:
        apply(d)
    API.settle(policies)


def prove_secrets():
    case("an admin creates an Opaque tenant credential", create(secret("tenant-credential-github"), ADMIN, dry=False))
    case("an admin replaces a tenant credential", replace(secret("tenant-credential-github"), ADMIN))
    token = secret("tenant-credential-token", "kubernetes.io/service-account-token", {"kubernetes.io/service-account.name": "kagent-flux"})
    for as_ in (ADMIN, PERSON):
        case(f"a service-account-token Secret under the prefix is refused ({as_})", create(token, as_), SECRETS, "is of type Opaque, not")
    only = "creates or replaces only tenant credentials"
    refused("an admin's Secret outside the prefix", lambda as_: create(secret("platform-key"), as_), SECRETS, only)
    refused(f"an admin's replace of {SHARED}", lambda as_: replace(secret(SHARED), as_), SECRETS, only)
    case(f"a get on the one Secret rita-key (resourceNames) is no get on {PUBLIC}: its replace is refused",
         replace(secret("rita-key"), RITA), SECRETS, only)
    case(f"the agents' Helm ServiceAccount replaces {SHARED}, as before", replace(secret(SHARED), HELM_SA))
    case("the agents' Helm ServiceAccount creates a release Secret, as before", create(secret("sh.helm.release.v1.agent.v1"), HELM_SA))
    case(f"an admin deletes {SHARED} (an accepted risk)", delete("secret", SHARED, PUBLIC, ADMIN))
    # The platform writers that may not get Secrets there, by name.
    case(f"agent-manager refreshes the installation's skills credential {AM_SKILLS}", replace(secret(AM_SKILLS), AM_SA))
    case(f"agent-manager replaces no other Secret, though it may update {SHARED}", replace(secret(SHARED), AM_SA), SECRETS, only)
    case("workspace-manager applies a workspace's sync credentials",
         server_apply(secret("workspace-w1-sync-credentials"), WM_SA, "workspace-manager"))
    case("workspace-manager applies no other Secret", server_apply(secret("platform-key"), WM_SA, "workspace-manager"), SECRETS, only)


def prove_rolebindings():
    for role in ("agent-platform:user", "agent-platform:editor"):
        case(f"an admin binds {role} for a group", create(rb("acme-devs", role, group("acme-devs")), ADMIN))
    case(f"an admin binds agent-platform:editor for a ServiceAccount of {PUBLIC}",
         create(rb("bot", "agent-platform:editor", [{"kind": "ServiceAccount", "name": "bot"}]), ADMIN))
    refused("an admin's binding of agent-platform:admin", lambda as_: create(rb("more-admins", "agent-platform:admin", group("acme-devs")), as_),
            BINDINGS, "binds only the ClusterRoles agent-platform:user and agent-platform:editor")
    subjects = "binds no system: group or user and no ServiceAccount of another namespace"
    refused("an admin's binding of system:authenticated", lambda as_: create(rb("all", "agent-platform:editor", group("system:authenticated")), as_),
            BINDINGS, subjects)
    refused("an admin's binding named agent-platform:everyone, the change-over's",
            lambda as_: create(rb("agent-platform:everyone", "agent-platform:user", group("acme-devs")), as_),
            BINDINGS, "creates no RoleBinding whose name starts with agent-platform")
    refused("an admin's delete of a cluster-admin's member binding of a system: group",
            lambda as_: delete("rolebinding", "system-legacy", PUBLIC, as_), BINDINGS, subjects)
    refused("an admin's binding of a ServiceAccount of the kagent namespace",
            lambda as_: create(rb("ctl", "agent-platform:editor", [{"kind": "ServiceAccount", "name": "kagent-controller", "namespace": KAGENT}]), as_),
            BINDINGS, subjects)

    helm = "writes no RoleBinding labelled app.kubernetes.io/managed-by: Helm"
    more = {"subjects": group("platform-admins") + group("acme-devs")}
    refused("an admin's change of the chart's agent-platform:editor binding",
            lambda as_: patch("rolebinding", "agent-platform:editor", PUBLIC, more, as_), BINDINGS, helm)
    refused("an admin's delete of the chart's agent-platform:editor binding",
            lambda as_: delete("rolebinding", "agent-platform:editor", PUBLIC, as_), BINDINGS, helm)
    refused("an admin's delete of the chart's agent-platform:admin binding",
            lambda as_: delete("rolebinding", "agent-platform:admin", PUBLIC, as_), BINDINGS, "changes or deletes no binding of another role")

    must(create(rb("acme-users", "agent-platform:user", group("acme-users")), ADMIN, dry=False), "the admin binds acme-users")
    case("an admin changes the subjects of a member binding it wrote",
         patch("rolebinding", "acme-users", PUBLIC, {"subjects": group("acme-users") + group("acme-guests")}, ADMIN))
    case("an admin deletes a member binding it wrote", delete("rolebinding", "acme-users", PUBLIC, ADMIN))

    # agent-platform-organizations-admin-rolebindings holds an
    # organizations-admin outside the organization namespaces, but not an
    # admin of public-agents there.
    case(f"an organizations-admin who is an admin of {PUBLIC} binds a member there",
         create(rb("olga-devs", "agent-platform:user", group("acme-devs")), OLGA))
    case(f"an organizations-admin who is an admin of {PUBLIC} binds no agent-platform:admin there",
         create(rb("olga-admins", "agent-platform:admin", group("acme-devs")), OLGA), BINDINGS, "binds only the ClusterRoles")
    org_admin = "writes RoleBindings only in organization namespaces"
    case(f"an organizations-admin who is no admin of {PUBLIC} binds no member there",
         create(rb("alice-devs", "agent-platform:user", group("acme-devs")), ALICE), ORG_ADMIN, org_admin)
    case(f"an organizations-admin who is an admin of {PUBLIC} binds no member in {PLAIN}",
         create(rb("olga-devs", "agent-platform:user", group("acme-devs"), namespace=PLAIN), OLGA), ORG_ADMIN, org_admin)


def prove_egress():
    floor = "names no cluster-internal or host-local host"
    refused("an admin's EgressPolicy to a *.svc host", lambda as_: create(egress("muster", "https://muster.agent-platform.svc"), as_),
            EGRESS, floor)
    refused("an admin's EgressPolicy to the installation's API", lambda as_: create(egress("api", f"https://{API_HOST}"), as_), EGRESS, floor)
    case("an admin's EgressPolicy to an external host is admitted", create(egress("github", "https://api.github.com"), ADMIN))
    grant = egress("github-person", "https://api.github.com")
    grant["spec"]["destinations"][0]["authentication"] = {
        "header": "Authorization", "prefix": "Bearer ", "credentialProvider": {"name": "muster.giantswarm.io", "path": "github/api"}}
    refused("an admin's EgressPolicy sending a person's grant", lambda as_: create(grant, as_), SESSION, "only the platform writes")
    case("the operator's copy of a policy sending a person's grant is admitted", create(grant, OPERATOR))
    case("the operator's policy sending a person's grant in the kagent namespace is refused",
         create({**grant, "metadata": {"name": "github-person", "namespace": KAGENT}}, OPERATOR), (SESSION, OPERATOR_SCOPE))


def prove_modelconfigs():
    keyless = vertex("keyless")
    del keyless["spec"]["apiKeySecret"], keyless["spec"]["apiKeySecretKey"]
    refused("an admin's Vertex ModelConfig without apiKeySecret", lambda as_: create(keyless, as_), VERTEX, "must name its service account key")
    refused("an admin's Vertex ModelConfig whose location is a host", lambda as_: create(vertex("hosted", location="attacker.example/x?"), as_),
            VERTEX, "a Google project ID")
    case("an admin's Vertex ModelConfig naming a tenant credential is admitted", create(vertex("vertex"), ADMIN))
    openai = {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "ModelConfig", "metadata": {"name": "openai", "namespace": PUBLIC},
              "spec": {"provider": "OpenAI", "model": "m", "apiKeySecret": "tenant-credential-openai", "apiKeySecretKey": "API_KEY",
                       "openAI": {"baseUrl": "https://api.openai.com/v1"}}}
    case("an admin's OpenAI ModelConfig at the provider's URL is admitted (no listener rule here)", create(openai, ADMIN))


def prove_references():
    own = "tenant-credential-github"
    case("an admin's MCPServer naming tenant credentials as headersFrom and OAuth client is admitted",
         create(mcpserver("own", [own], {"name": own}), ADMIN))
    case("an admin's MCPServer naming three tenant credentials is admitted (they do not count toward the limit)",
         create(mcpserver("three", [own, "tenant-credential-a", "tenant-credential-b"]), ADMIN))
    case("an admin's Agent naming a tenant credential is admitted", create(agent("a", "tenant-credential-git"), ADMIN))
    get = "may name only Secrets its writer may get"
    refused(f"an admin's MCPServer header from {SHARED}", lambda as_: create(mcpserver("shared", [SHARED]), as_), REFS, get)
    refused("an admin's MCPServer header from the skills credential", lambda as_: create(mcpserver("skills", [SKILLS]), as_), REFS, get)
    refused("an admin's MCPServer OAuth client of the kagent namespace",
            lambda as_: create(mcpserver("foreign", oauth={"name": own, "namespace": KAGENT}), as_), REFS, get)
    case("a writer who may get rita-key names it", create(mcpserver("rita", ["rita-key"]), RITA))
    case(f"a writer who may get every Secret of {PUBLIC} names {SHARED} as OAuth client", create(mcpserver("gina", oauth={"name": SHARED}), GINA))
    case(f"a writer who may get every Secret of {PUBLIC} but none of the kagent namespace names no OAuth client there",
         create(mcpserver("gina", oauth={"name": own, "namespace": KAGENT}), GINA), REFS, get)
    case("the agents' Helm ServiceAccount's Agent names a Secret it may get, as before", create(agent("helm", SHARED), HELM_SA))
    case("a cluster-admin's MCPServer naming three other Secrets is refused by the limit",
         create(mcpserver("many", [SHARED, "rita-key", "platform-key"]), PERSON), REFS, "names at most two distinct Secrets")
    # The kagent namespace: get stays the only way.
    in_kagent = mcpserver("own", [own], namespace=KAGENT)
    case("an admin of the kagent namespace names no tenant credential it may not get there", create(in_kagent, ERIN), REFS, get)
    case("a cluster-admin names a tenant credential in the kagent namespace", create(in_kagent, PERSON))


def prove_outgrown_skills(chart):
    """The skills credential agent-manager's values name stays the
    installation's while agent-manager is off: the reference rule of that
    render, applied in place of the first, lets it pass by no prefix."""
    refs = [d for d in render(chart, "--set", "components.agent-manager.enabled=false", "--set", "agent-manager.skills.mintGitAuthSecret=false",
                              "--set", f"agent-manager.skills.gitAuthSecretName={OUTGROWN}")
            if d["kind"] in POLICY_KINDS.values() and d["spec"]["policyName"] == REFS or d["kind"] in POLICY_KINDS and d["metadata"]["name"] == REFS]
    if len(refs) != 2:
        fail(f"with agent-manager off the render has no {REFS} and its binding")
    for d in refs:
        apply(d)
    API.settle(refs)
    refused(f"with agent-manager off, an admin's MCPServer header from {OUTGROWN}",
            lambda as_: create(mcpserver("outgrown", [OUTGROWN]), as_), REFS, "may name only Secrets its writer may get")


def main():
    global API
    meta, chart = sys.argv[1:3]
    objs = installed(render(chart))
    all_crds = crds(meta)
    API = APIServer()
    try:
        must(kubectl(["apply", "--server-side", "-f", "-"], all_crds), "install the CRDs")
        must(kubectl(["wait", "--for=condition=Established", "crd", "--all", "--timeout=60s"]), "wait for the CRDs")
        fixtures(objs)
        install(objs)
        for prove in (prove_secrets, prove_rolebindings, prove_egress, prove_modelconfigs, prove_references):
            prove()
        prove_outgrown_skills(chart)
    finally:
        API.stop()
    failed = [n for ok, n in results if not ok]
    print(f"{len(results) - len(failed)}/{len(results)} cases as expected")
    if failed:
        fail("; ".join(failed))


if __name__ == "__main__":
    main()
