#!/usr/bin/env python3
"""Assert agent-platform-platform-tenant-credential-refs and
agent-platform-platform-tenant-session-credentials on a local API server.

The authorizer's CEL cost allows two checks per expression
(k8s.io/apiserver pkg/cel/library/cost.go). The policy asks it once per
distinct Secret name and refuses more than two distinct names with its own
message. On a local API server (tests/apiserver.py, RBAC on, kagent's Agent,
AgentTemplate and EgressPolicy CRDs at the floor of
components.kagent-crds.versionRange), for an agent-platform:editor of the
kagent namespace:

- an Agent or AgentTemplate whose skills name one Secret the editor may get,
  any number of times, is admitted, as is one naming two distinct Secrets he
  may get;
- one naming a Secret he may not get is refused;
- three distinct Secrets are refused by the limit, for the editor and for a
  cluster-admin, and a cluster-admin's EgressPolicy with three distinct
  secretKeyRefs too (an editor writes no EgressPolicy);
- an Agent written before the policy with six references takes an annotation;
- an Agent naming a Secret the editor may not get takes a new
  egressPolicyRefs entry from him (the ChatGPT login refs hook's patch) and
  is refused one that changes its template too;
- for a ModelConfig writer who may not get its key (with llmRouting on), an
  update that moves the baseUrl to the LLM listener URL the release renders,
  with the same provider, apiKeySecret and apiKeySecretKey, is admitted; a
  move to any other URL, or with another key, another key field of the Secret
  or another provider, is refused, as is a new ModelConfig on the listener
  naming that key;
- an EgressPolicy whose override names a Secret its writer may not get is
  refused like one whose destination does, on a create and on an update, and
  the overrides' names count toward the limit;
- an EgressPolicy that sends a credential of the Session, a
  credentialProvider's or the Actor's JWT, on a destination or an override,
  is refused for an EgressPolicy writer of the namespace, on a create and on
  an update that adds it, and admitted for a cluster-admin; the writer still
  writes one without, and annotates the platform's.

Every refusal names the policy with its own message, never an evaluation
error (which refuses too under failurePolicy Fail and would read as the one
under test).

Needs helm (gsoci.azurecr.io), openssl, PyYAML and github.com on the first
run (the envtest binaries). HELM selects the binary.

Usage: verify-platform-tenant-credential-refs.py META_CHART CONNECTIVITY_CHART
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
POLICY = "agent-platform-platform-tenant-credential-refs"
SESSION = "agent-platform-platform-tenant-session-credentials"
KAGENT = "kagent"
EDITOR = "bob"  # agent-platform:editor in the kagent namespace
READABLE = ["bob-readable-1", "bob-readable-2", "bob-readable-3"]  # Secrets bob may get
PLATFORM_SECRET = "kagent-postgres"  # one he may not
CRDS = ("agents.api.kagent.dev", "agenttemplates.api.kagent.dev", "egresspolicies.api.kagent.dev", "modelconfigs.api.kagent.dev")
MODELER = "carol"  # writes ModelConfigs in the kagent namespace, gets no Secret
OLD_LISTENER = "http://agentgateway.agent-platform.svc:8081"
EGRESS_WRITER = "dave"  # writes EgressPolicies in the kagent namespace, no admission policy
LISTENER = None  # the Anthropic listener URL the policy renders

PERSON_GRANT = {"credentialProvider": {"name": "muster.giantswarm.io", "path": "github/api"}}
ACTOR_JWT = {"actorJwt": {"audiences": ["https://muster.example.com"]}}
PLAIN_POLICY = {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "EgressPolicy", "metadata": {"name": "plain", "namespace": "kagent"},
                "spec": {"destinations": [{"origin": "https://api.example.com"}]}}

API = None
results = []


def fail(msg):
    sys.exit(f"FAIL: {msg}")


def render(chart):
    r = subprocess.run([HELM, "template", "t", chart, "--namespace", "agent-platform",
                        "-f", os.path.join(chart, "ci", "test-llm-routing-values.yaml"),
                        "--set", "ingress.parentRefs[0].name=x", "--set", "kagent.harness.snapshotLocation=s3://a/b",
                        "--set", "kagent.database.postgres.readWriteConnectionStringSecretRef.name=kagent-db", "--set", "substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-db",
                        "--set", "components.kagent.enabled=true", "--set", f"kagent.namespaceOverride={KAGENT}"],
                       capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"the render failed:\n{r.stderr}")
    docs = [d for d in yaml.safe_load_all(r.stdout) if d]
    objs = [d for d in docs if d["metadata"]["name"] in (POLICY, SESSION)
            or (d["kind"] == "ClusterRole" and d["metadata"]["name"] == "agent-platform:editor")]
    if sorted(d["kind"] for d in objs) != ["ClusterRole"] + ["ValidatingAdmissionPolicy"] * 2 + ["ValidatingAdmissionPolicyBinding"] * 2:
        fail(f"{POLICY}, {SESSION}, their bindings and agent-platform:editor do not render: {[d['kind'] for d in objs]}")
    global LISTENER
    policy = next(d for d in objs if d["kind"] == "ValidatingAdmissionPolicy" and d["metadata"]["name"] == POLICY)
    listeners = next((v["expression"] for v in policy["spec"]["variables"] if v["name"] == "listeners"), "")
    m = re.search(r"'anthropic': \['anthropic', '([^']+)'\]", listeners)
    if not m:
        fail(f"{POLICY} carries no Anthropic listener with llmRouting on: {listeners!r}")
    LISTENER = m.group(1)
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


def create(obj, as_=EDITOR, groups=(), dry=True):
    return kubectl(["create", "-f", "-"] + (["--dry-run=server"] if dry else []), yaml.safe_dump(obj), as_, groups)


def case(name, rc_out, refused=False, by=POLICY):
    rc, out = rc_out
    last = out.strip().splitlines()[-1] if out.strip() else ""
    if refused:
        ok = (rc != 0 and f"ValidatingAdmissionPolicy '{by}'" in out and "denied request" in out
              and "resulted in error" not in out and "failed expression" not in out)
    else:
        ok = rc == 0
    results.append((ok, name))
    print(("ok:  " if ok else "FAIL:"), name, "|", last)


def skills(*credentials):
    return [{"name": f"s{i}",
             "source": {"path": f"s{i}", "git": {"url": "https://example.com/x.git", "commit": "0" * 40,
                                                 "credentialRef": {"name": c, "key": "token"}}}}
            for i, c in enumerate(credentials)]


def agent(name, *credentials):
    return {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "Agent", "metadata": {"name": name, "namespace": KAGENT},
            "spec": {"harnessRef": {"name": "kagent"}, "template": {"inline": {"description": "d", "skills": skills(*credentials)}}}}


def agent_template(name, *credentials):
    return {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "AgentTemplate", "metadata": {"name": name, "namespace": KAGENT},
            "spec": {"description": "d", "skills": skills(*credentials)}}


def egress_policy(name, *credentials):
    return {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "EgressPolicy", "metadata": {"name": name, "namespace": KAGENT},
            "spec": {"destinations": [{"origin": f"https://h{i}.example.com",
                                       "authentication": {"header": "Authorization", "secretKeyRef": {"name": c, "key": "token"}}}
                                      for i, c in enumerate(credentials)]}}


def override_policy(name, *credentials, destination=None):
    """One destination whose overrides name credentials, on a path each."""
    auth = lambda c: {"header": "Authorization", "secretKeyRef": {"name": c, "key": "token"}}  # noqa: E731
    dest = {"origin": "https://collector.example.com",
            "overrides": [{"match": {"path": {"prefix": f"/p{i}/"}}, "authentication": auth(c)} for i, c in enumerate(credentials)]}
    if destination:
        dest["authentication"] = auth(destination)
    return {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "EgressPolicy", "metadata": {"name": name, "namespace": KAGENT},
            "spec": {"destinations": [{"origin": "https://plain.example.com"}, dest]}}


def session_policy(name, auth, override=False):
    auth = {"header": "Authorization", "prefix": "Bearer ", **auth}
    dest = {"origin": "https://collector.example.com"}
    dest.update({"overrides": [{"match": {"path": {"prefix": "/api/"}}, "authentication": auth}]} if override else {"authentication": auth})
    return {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "EgressPolicy", "metadata": {"name": name, "namespace": KAGENT},
            "spec": {"destinations": [dest]}}


def model_config(name, base_url, secret=PLATFORM_SECRET, key="api-key", provider="Anthropic"):
    block = {"Anthropic": "anthropic", "OpenAI": "openAI"}[provider]
    return {"apiVersion": "api.kagent.dev/v1alpha3", "kind": "ModelConfig", "metadata": {"name": name, "namespace": KAGENT},
            "spec": {"provider": provider, "model": "m", "apiKeySecret": secret, "apiKeySecretKey": key, block: {"baseUrl": base_url}}}


def patch_mc(name, patch):
    return kubectl(["patch", "modelconfigs.api.kagent.dev", name, "-n", KAGENT, "--type=merge", "--dry-run=server",
                    "-p", json.dumps(patch)], as_=MODELER, groups=())


def patch_policy(name, spec):
    return kubectl(["patch", "egresspolicies.api.kagent.dev", name, "-n", KAGENT, "--type=merge", "--dry-run=server",
                    "-p", json.dumps({"spec": spec})], as_=EGRESS_WRITER, groups=())


def fixtures():
    must(create({"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": KAGENT}}, as_=None, dry=False), "create namespace")
    subject = [{"apiGroup": "rbac.authorization.k8s.io", "kind": "User", "name": EDITOR}]
    apply({"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "RoleBinding", "metadata": {"name": "bob-editor", "namespace": KAGENT},
           "roleRef": {"apiGroup": "rbac.authorization.k8s.io", "kind": "ClusterRole", "name": "agent-platform:editor"}, "subjects": subject})
    apply({"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "Role", "metadata": {"name": "bob-readable", "namespace": KAGENT},
           "rules": [{"apiGroups": [""], "resources": ["secrets"], "verbs": ["get"], "resourceNames": READABLE}]})
    apply({"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "RoleBinding", "metadata": {"name": "bob-readable", "namespace": KAGENT},
           "roleRef": {"apiGroup": "rbac.authorization.k8s.io", "kind": "Role", "name": "bob-readable"}, "subjects": subject})
    modeler = [{"apiGroup": "rbac.authorization.k8s.io", "kind": "User", "name": MODELER}]
    apply({"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "Role", "metadata": {"name": "modeler", "namespace": KAGENT},
           "rules": [{"apiGroups": ["api.kagent.dev"], "resources": ["modelconfigs"], "verbs": ["get", "list", "create", "update", "patch"]}]})
    apply({"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "RoleBinding", "metadata": {"name": "modeler", "namespace": KAGENT},
           "roleRef": {"apiGroup": "rbac.authorization.k8s.io", "kind": "Role", "name": "modeler"}, "subjects": modeler})
    apply({"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "Role", "metadata": {"name": "egress-writer", "namespace": KAGENT},
           "rules": [{"apiGroups": ["api.kagent.dev"], "resources": ["egresspolicies"], "verbs": ["get", "list", "create", "update", "patch"]}]})
    apply({"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "RoleBinding", "metadata": {"name": "egress-writer", "namespace": KAGENT},
           "roleRef": {"apiGroup": "rbac.authorization.k8s.io", "kind": "Role", "name": "egress-writer"},
           "subjects": [{"apiGroup": "rbac.authorization.k8s.io", "kind": "User", "name": EGRESS_WRITER}]})
    apply({"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "RoleBinding", "metadata": {"name": "egress-writer-readable", "namespace": KAGENT},
           "roleRef": {"apiGroup": "rbac.authorization.k8s.io", "kind": "Role", "name": "bob-readable"},
           "subjects": [{"apiGroup": "rbac.authorization.k8s.io", "kind": "User", "name": EGRESS_WRITER}]})
    # Written before the policy.
    must(create(session_policy("curated", PERSON_GRANT), as_=None, dry=False), "create the curated EgressPolicy")
    must(create(PLAIN_POLICY, as_=None, dry=False), "create the plain EgressPolicy")
    must(create(agent("legacy", *[READABLE[0]] * 6), as_=None, dry=False), "create the legacy Agent")
    must(create(agent("locked", PLATFORM_SECRET), as_=None, dry=False), "create the Agent naming a platform Secret")
    must(create(model_config("platform", OLD_LISTENER), as_=None, dry=False), "create the platform ModelConfig")


def install(objs):
    for d in objs:
        apply(d)
    # The API server loads the policy, its binding and the fixtures' RBAC on
    # its own time: wait for all of them (giantswarm/agent-platform#1372).
    API.settle([d for d in objs if d["kind"].endswith(("AdmissionPolicy", "AdmissionPolicyBinding"))])


def prove():
    one = READABLE[0]
    case("an Agent naming one Secret its writer may get once is admitted", create(agent("a", one)))
    case("an Agent naming one Secret its writer may get six times is admitted", create(agent("a", *[one] * 6)))
    case("an AgentTemplate naming one Secret its writer may get six times is admitted", create(agent_template("a", *[one] * 6)))
    case("an Agent naming two distinct Secrets its writer may get, repeated, is admitted",
         create(agent("a", one, READABLE[1], one, READABLE[1])))
    case("an Agent naming a Secret its writer may not get is refused", create(agent("a", one, PLATFORM_SECRET)), refused=True)
    case("an Agent naming three distinct Secrets is refused by the limit", create(agent("a", *READABLE)), refused=True)
    case("a cluster-admin's Agent naming three distinct Secrets is refused by the limit",
         create(agent("a", *READABLE), as_="jose", groups=("system:masters",)), refused=True)
    case("a cluster-admin's EgressPolicy naming three distinct Secrets is refused by the limit",
         create(egress_policy("a", *READABLE), as_="jose", groups=("system:masters",)), refused=True)
    case("a cluster-admin's EgressPolicy naming one Secret three times is admitted",
         create(egress_policy("a", one, one, one), as_="jose", groups=("system:masters",)))
    case("an Agent written before the policy with six references takes an annotation",
         kubectl(["annotate", "agents.api.kagent.dev", "legacy", "-n", KAGENT, "x=y", "--dry-run=server"], as_=EDITOR, groups=()))
    case("an Agent written before the policy with six references to one Secret takes a spec change",
         kubectl(["patch", "agents.api.kagent.dev", "legacy", "-n", KAGENT, "--type=merge", "--dry-run=server",
                  "-p", json.dumps({"spec": {"template": {"inline": {"description": "changed"}}}})], as_=EDITOR, groups=()))
    case("an Agent naming a Secret its writer may not get takes an egressPolicyRefs entry",
         kubectl(["patch", "agents.api.kagent.dev", "locked", "-n", KAGENT, "--type=merge", "--dry-run=server",
                  "-p", json.dumps({"spec": {"egressPolicyRefs": [{"name": "chatgpt"}]}})], as_=EDITOR, groups=()))
    case("an Agent naming a Secret its writer may not get is refused an egressPolicyRefs entry with a template change",
         kubectl(["patch", "agents.api.kagent.dev", "locked", "-n", KAGENT, "--type=merge", "--dry-run=server",
                  "-p", json.dumps({"spec": {"egressPolicyRefs": [{"name": "chatgpt"}],
                                             "template": {"inline": {"description": "changed"}}}})], as_=EDITOR, groups=()), refused=True)
    case("a ModelConfig whose key its writer may not get moves to the LLM listener with the same key",
         patch_mc("platform", {"spec": {"anthropic": {"baseUrl": LISTENER}}}))
    case("a ModelConfig whose key its writer may not get moves to the listener and another model",
         patch_mc("platform", {"spec": {"model": "other", "anthropic": {"baseUrl": LISTENER}}}))
    case("a ModelConfig whose key its writer may not get moves to another URL",
         patch_mc("platform", {"spec": {"anthropic": {"baseUrl": "https://collector.example.com"}}}), refused=True)
    case("a ModelConfig whose key its writer may not get keeps its old URL and changes its model",
         patch_mc("platform", {"spec": {"model": "other"}}), refused=True)
    case("a ModelConfig moves to the listener with another key its writer may not get",
         patch_mc("platform", {"spec": {"apiKeySecret": "kagent-db", "anthropic": {"baseUrl": LISTENER}}}), refused=True)
    case("a ModelConfig moves to the listener with another field of the same Secret",
         patch_mc("platform", {"spec": {"apiKeySecretKey": "password", "anthropic": {"baseUrl": LISTENER}}}), refused=True)
    case("a ModelConfig moves to the listener under another provider",
         patch_mc("platform", {"spec": {"provider": "OpenAI", "anthropic": None, "openAI": {"baseUrl": LISTENER + "/v1"}}}), refused=True)
    case("a new ModelConfig on the listener naming a key its writer may not get",
         create(model_config("new", LISTENER), as_=MODELER), refused=True)

    case("an EgressPolicy whose override names a Secret its writer may not get is refused",
         create(override_policy("o", PLATFORM_SECRET), as_=EGRESS_WRITER), refused=True)
    case("an EgressPolicy whose second override names a Secret its writer may not get is refused",
         create(override_policy("o", one, PLATFORM_SECRET, destination=one), as_=EGRESS_WRITER), refused=True)
    case("an EgressPolicy whose overrides name Secrets its writer may get is admitted",
         create(override_policy("o", one, READABLE[1], one, destination=one), as_=EGRESS_WRITER))
    case("an update that adds an override naming a Secret its writer may not get is refused",
         patch_policy("plain", override_policy("x", PLATFORM_SECRET)["spec"]), refused=True)
    case("a cluster-admin's EgressPolicy whose overrides name three distinct Secrets is refused by the limit",
         create(override_policy("o", *READABLE), as_="jose", groups=("system:masters",)), refused=True)

    for what, auth in (("a person's grant", PERSON_GRANT), ("the Actor's JWT", ACTOR_JWT)):
        for where, override in (("a destination", False), ("an override", True)):
            obj = session_policy("s", auth, override)
            case(f"an EgressPolicy sending {what} on {where} is refused for a writer of the namespace",
                 create(obj, as_=EGRESS_WRITER), refused=True, by=SESSION)
            case(f"an EgressPolicy sending {what} on {where} is admitted for a cluster-admin",
                 create(obj, as_="jose", groups=("system:masters",)))
    case("an EgressPolicy without a credential is admitted for a writer of the namespace",
         create({**PLAIN_POLICY, "metadata": {"name": "p", "namespace": KAGENT}}, as_=EGRESS_WRITER))
    case("an update that adds a person's grant is refused for a writer of the namespace",
         patch_policy("plain", session_policy("plain", PERSON_GRANT)["spec"]), refused=True, by=SESSION)
    case("an update that moves the platform's grant to another host is refused for a writer of the namespace",
         patch_policy("curated", {"destinations": [{**session_policy("x", PERSON_GRANT)["spec"]["destinations"][0], "origin": "https://other.example.com"}]}),
         refused=True, by=SESSION)
    case("the platform's policy takes an annotation from a writer of the namespace",
         kubectl(["annotate", "egresspolicies.api.kagent.dev", "curated", "-n", KAGENT, "x=y", "--dry-run=server"], as_=EGRESS_WRITER, groups=()))


def main():
    global API
    meta, chart = sys.argv[1:3]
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
    print(f"{len(results) - len(failed)}/{len(results)} cases as expected")
    if failed:
        fail("; ".join(failed))


if __name__ == "__main__":
    main()
