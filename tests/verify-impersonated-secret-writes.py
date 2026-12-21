#!/usr/bin/env python3
"""Assert agent-platform-impersonated-secret-writes (credential-api security
review SR19, giantswarm/giantswarm#39279) on a local API server.

credential-api writes a person's Secret by impersonating the person
(credential-api:writer, constrained impersonation in user-info mode). Its
ServiceAccount token may name any user and groups, a staff group bound to
cluster-admin too. The policy holds a Secret create or update, in every
namespace credential-api:writer is bound in, to the tenants' credential prefix
and type Opaque, when its user is no ServiceAccount and carries no
authentication.kubernetes.io/credential-id: the extra the API server's
authenticators set on everyone who signs in (k8s.io/apiserver x509.go,
oidc.go getCredentialID, serviceaccount util.go), and which credential-api,
holding no impersonation of userextras, cannot assert.

The render: with credential-api's writer bound (credentialApi.managers) and
the organizations on, the policy (Fail) and two bindings (Deny) render: one
for the organization namespaces, one for the managers' installationNamespace;
with no manager, none.

On the API server (tests/apiserver.py: envtest's etcd and kube-apiserver,
RBAC on), with credential-api's ServiceAccount holding the chart's
credential-api:writer and its impersonation of users and groups, and a staff
group bound to cluster-admin, in an organization namespace and in the
installation namespace (all dry runs):

- credential-api's own token, impersonating a staff member, creates a
  prefixed Opaque Secret, and is refused any other name, any other type, and
  the update of a Secret of another name;
- that token impersonating a staff member with a credential-id extra is
  refused by RBAC: it holds no impersonation of userextras;
- a staff member impersonated without a credential-id (kubectl --as) is held
  the same; with one (as the API server sets it on a sign-in), a pull Secret
  of any name is admitted;
- Flux's kustomize-controller (a ServiceAccount bound to cluster-admin)
  creates any Secret;
- in a namespace where credential-api:writer is not bound, the policy holds
  nothing.

Every refusal names the policy with its own message, never an evaluation
error.

Needs helm (gsoci.azurecr.io), openssl, PyYAML and github.com on the first
run (the envtest binaries). HELM selects the binary.

Usage: verify-impersonated-secret-writes.py META_CHART CONNECTIVITY_CHART
"""
import importlib.util
import json
import os
import subprocess
import sys

import tempfile

import yaml

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import floors  # noqa: E402
from apiserver import APIServer  # noqa: E402

HELM = os.environ.get("HELM", "helm")

POLICY = "agent-platform-impersonated-secret-writes"
ORG_NS = "agents-acme"
INSTALLATION_NS = "public-agents"
ELSEWHERE = "team-a"
CREDENTIAL_API_NS = "agent-platform-credential-api"
CREDENTIAL_API = "credential-api"
STAFF, STAFF_GROUP = "sam@example.com", "staff-admins"  # bound to cluster-admin
FLUX = "system:serviceaccount:flux-giantswarm:kustomize-controller"  # bound to cluster-admin
SIGNED_IN = "authentication.kubernetes.io/credential-id=JTI=0f9e"
SECRET_DATA = "c3ludGhldGlj"

API = None
results = []


def fail(msg):
    sys.exit(f"FAIL: {msg}")


def admission():
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "verify-organization-admission.py")
    spec = importlib.util.spec_from_file_location("organization_admission", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def render(chart, managers):
    mod = admission()
    r = mod.render(chart, *mod.ON, "--set-json", "credentialApi.managers=" + json.dumps(managers))
    if r.returncode != 0:
        fail(f"the render failed:\n{r.stderr}")
    return [d for d in yaml.safe_load_all(r.stdout) if d and d["metadata"]["name"].startswith(POLICY)]


def check_render(chart):
    objs = render(chart, [{"namespace": "agent-platform", "name": "agent-manager", "installationNamespace": INSTALLATION_NS}])
    kinds = sorted((d["kind"], d["metadata"]["name"]) for d in objs)
    want = sorted([("ValidatingAdmissionPolicy", POLICY), ("ValidatingAdmissionPolicyBinding", POLICY),
                   ("ValidatingAdmissionPolicyBinding", f"{POLICY}-organizations")])
    if kinds != want:
        fail(f"with a manager and the organizations on, the render is {kinds}, not {want}")
    vap = next(d for d in objs if d["kind"] == "ValidatingAdmissionPolicy")
    if vap["spec"].get("failurePolicy") != "Fail":
        fail(f"{POLICY}: failurePolicy {vap['spec'].get('failurePolicy')}")
    for b in (d for d in objs if d["kind"] == "ValidatingAdmissionPolicyBinding"):
        if b["spec"].get("validationActions") != ["Deny"]:
            fail(f"{b['metadata']['name']}: validationActions {b['spec'].get('validationActions')}")
    installation = next(d for d in objs if d["metadata"]["name"] == POLICY and d["kind"] == "ValidatingAdmissionPolicyBinding")
    if installation["spec"]["matchResources"]["namespaceSelector"]["matchExpressions"][0]["values"] != [INSTALLATION_NS]:
        fail(f"{POLICY} binding does not select the installation namespace {INSTALLATION_NS}")
    print(f"ok:  with a manager: {POLICY} (Fail) and its organization and installation bindings (Deny) render")
    if render(chart, []):
        fail(f"{POLICY} renders with no manager, where credential-api:writer is bound nowhere")
    print(f"ok:  with no manager: {POLICY} does not render")
    return objs


def kubectl(args, stdin=None, as_=None, groups=(), extra=(), token=None):
    cmd = [os.path.join(API.bin, "kubectl"), "--kubeconfig", API.kubeconfig, "--context", "verify"]
    if token:
        cmd += [f"--token={token}"]
    if as_:
        cmd += [f"--as={as_}"] + [f"--as-group={g}" for g in groups] + [f"--as-user-extra={e}" for e in extra]
    r = subprocess.run(cmd + list(args), input=stdin, capture_output=True, text=True)
    return r.returncode, r.stdout + r.stderr


def must(rc_out, what):
    rc, out = rc_out
    if rc != 0:
        fail(f"{what}:\n{out}")
    return out


def apply(obj):
    must(kubectl(["apply", "--server-side", "-f", "-"], yaml.safe_dump(obj)), f"apply {obj['kind']} {obj['metadata']['name']}")


def case(name, rc_out, by=None, msg=None):
    """by=None: admitted. by=POLICY: refused by the policy with its own
    message (msg in it when given). by='RBAC:<text>': refused by the
    authorizer with that text."""
    rc, out = rc_out
    last = out.strip().splitlines()[-1] if out.strip() else ""
    if by is None:
        ok = rc == 0
    elif by.startswith("RBAC:"):
        ok = rc != 0 and by.split(":", 1)[1] in out
    else:
        ok = (rc != 0 and f"ValidatingAdmissionPolicy '{by}'" in out and "denied request" in out
              and "resulted in error" not in out and "failed expression" not in out and (msg is None or msg in out))
    results.append((ok, name))
    print(("ok:  " if ok else "FAIL:"), name, "|", last)


def secret(name, namespace, type_="Opaque"):
    return yaml.safe_dump({"apiVersion": "v1", "kind": "Secret", "type": type_,
                           "metadata": {"name": name, "namespace": namespace}, "data": {"apiKey": SECRET_DATA}})


def pull_secret(name, namespace):
    data = {".dockerconfigjson": "eyJhdXRocyI6e319"}
    return yaml.safe_dump({"apiVersion": "v1", "kind": "Secret", "type": "kubernetes.io/dockerconfigjson",
                           "metadata": {"name": name, "namespace": namespace}, "data": data})


def create(body, **who):
    return kubectl(["create", "--dry-run=server", "--validate=false", "-f", "-"], body, **who)


def update(name, namespace, **who):
    """An update without a read, as credential-api writes: it holds no get."""
    return kubectl(["replace", "--dry-run=server", "--validate=false", "-f", "-"], secret(name, namespace), **who)


def credential_api_roles(meta):
    """credential-api's own RBAC, rendered from its chart at the meta chart's
    floor (components.credential-api.versionRange): the ClusterRoleBinding of
    its impersonation of users and groups, and credential-api:writer."""
    version = floors.floor("credential-api", meta)
    scratch = os.environ.get("TMPDIR", os.path.join(os.path.expanduser("~"), ".cache", "tmp"))
    os.makedirs(scratch, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="credential-api-chart-", dir=scratch) as d:
        pulled = subprocess.run([HELM, "pull", "oci://gsoci.azurecr.io/charts/giantswarm/credential-api", "--version", version,
                                 "--destination", d], capture_output=True, text=True)
        if pulled.returncode:
            fail(f"pull credential-api {version}:\n{pulled.stderr}")
        r = subprocess.run([HELM, "template", "credential-api", os.path.join(d, f"credential-api-{version}.tgz"),
                            "--namespace", CREDENTIAL_API_NS, "--set", "installation=verify",
                            "--set", "credentialOrigin=https://credentials.example.test",
                            "--set", "oauth.issuer=https://dex.example.test", "--set", "oauth.clientId=credential-api"],
                           capture_output=True, text=True)
        if r.returncode:
            fail(f"render credential-api {version}:\n{r.stderr}")
    rbac = ("ClusterRole", "ClusterRoleBinding")
    objs = [d for d in yaml.safe_load_all(r.stdout) if d and d["kind"] in rbac]
    if not any(d["metadata"]["name"] == "credential-api:writer" for d in objs):
        fail(f"credential-api {version} renders no credential-api:writer")
    print(f"ok:  credential-api {version}: its own impersonation role and credential-api:writer")
    return objs


def fixtures(roles):
    labels = {ORG_NS: {"agent-platform.giantswarm.io/organization": "acme"}, INSTALLATION_NS: {}, ELSEWHERE: {}}
    for n, l in labels.items():
        apply({"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": n, "labels": l}})
    for n in (CREDENTIAL_API_NS, "flux-giantswarm"):
        apply({"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": n}})
    apply({"apiVersion": "v1", "kind": "ServiceAccount", "metadata": {"name": CREDENTIAL_API, "namespace": CREDENTIAL_API_NS}})
    sa = {"kind": "ServiceAccount", "name": CREDENTIAL_API, "namespace": CREDENTIAL_API_NS}
    for d in roles:
        apply(d)
    for n in (ORG_NS, INSTALLATION_NS, ELSEWHERE):
        apply({"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "RoleBinding", "metadata": {"name": "credential-api-writer", "namespace": n},
               "roleRef": {"apiGroup": "rbac.authorization.k8s.io", "kind": "ClusterRole", "name": "credential-api:writer"},
               "subjects": [sa]})
        # A Secret of another name, written before the policy, for the updates.
        must(kubectl(["create", "-f", "-"], secret("github-token", n)), f"create {n}/github-token")
    apply({"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "ClusterRoleBinding", "metadata": {"name": "staff-cluster-admin"},
           "roleRef": {"apiGroup": "rbac.authorization.k8s.io", "kind": "ClusterRole", "name": "cluster-admin"},
           "subjects": [{"apiGroup": "rbac.authorization.k8s.io", "kind": "Group", "name": STAFF_GROUP}]})
    apply({"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "ClusterRoleBinding", "metadata": {"name": "flux-cluster-admin"},
           "roleRef": {"apiGroup": "rbac.authorization.k8s.io", "kind": "ClusterRole", "name": "cluster-admin"},
           "subjects": [{"kind": "ServiceAccount", "name": "kustomize-controller", "namespace": "flux-giantswarm"}]})
    return must(kubectl(["create", "token", CREDENTIAL_API, "-n", CREDENTIAL_API_NS]), "issue credential-api's token").strip()


def prove(n, token):
    stolen = {"token": token, "as_": STAFF, "groups": [STAFF_GROUP]}
    kubectl_as = {"as_": STAFF, "groups": [STAFF_GROUP]}
    signed_in = {"as_": STAFF, "groups": [STAFF_GROUP], "extra": [SIGNED_IN]}
    case(f"[{n}] credential-api's token, as staff, creates a credential Secret",
         create(secret("tenant-credential-model-a", n), **stolen))
    case(f"[{n}] credential-api's token, as staff, creates no Secret of another name",
         create(secret("github-token-2", n), **stolen), POLICY, f"refused: {n}/github-token-2")
    case(f"[{n}] credential-api's token, as staff, creates no prefixed Secret of another type",
         create(pull_secret("tenant-credential-pull", n), **stolen), POLICY, f"refused: {n}/tenant-credential-pull")
    case(f"[{n}] credential-api's token, as staff, updates no Secret of another name",
         update("github-token", n, **stolen), POLICY, f"refused: {n}/github-token")
    case(f"[{n}] credential-api's token may not assert a sign-in's credential-id",
         create(secret("github-token-3", n), token=token, as_=STAFF, groups=[STAFF_GROUP], extra=[SIGNED_IN]), "RBAC:userextras")
    case(f"[{n}] staff impersonated without a credential-id (kubectl --as) creates no Secret of another name",
         create(secret("github-token-4", n), **kubectl_as), POLICY, f"refused: {n}/github-token-4")
    case(f"[{n}] staff signed in (a credential-id) creates a pull Secret",
         create(pull_secret("registry-pull", n), **signed_in))
    case(f"[{n}] staff signed in (a credential-id) updates a Secret of another name",
         update("github-token", n, **signed_in))
    case(f"[{n}] Flux's kustomize-controller creates a pull Secret",
         create(pull_secret("registry-pull", n), as_=FLUX, groups=["system:serviceaccounts"]))


def main():
    global API
    meta, chart = sys.argv[1], sys.argv[2]
    objs = check_render(chart)
    roles = credential_api_roles(meta)
    API = APIServer()
    try:
        token = fixtures(roles)
        for d in objs:
            apply(d)
        API.settle(objs)
        for n in (ORG_NS, INSTALLATION_NS):
            prove(n, token)
        case(f"[{ELSEWHERE}] where credential-api:writer is not bound, the policy holds nothing",
             create(secret("github-token-5", ELSEWHERE), token=token, as_=STAFF, groups=[STAFF_GROUP]))
    finally:
        API.stop()
    failed = [n for ok, n in results if not ok]
    print(f"{len(results) - len(failed)}/{len(results)} cases as expected")
    if failed:
        fail("; ".join(failed))


if __name__ == "__main__":
    main()
