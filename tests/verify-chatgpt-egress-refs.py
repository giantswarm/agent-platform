#!/usr/bin/env python3
"""Assert the ChatGPT login refs hook of the connectivity chart.

An Agent on a person's ChatGPT login (a ModelConfig whose openAI.baseUrl is
the Codex backend) names the EgressPolicy chatgpt in spec.egressPolicyRefs;
one converted from kagent 1.x does not. The hook <release>-chatgpt-egress-refs
adds it. This test asserts:
  - with egressPolicies.chatgpt the hook renders post-install and post-upgrade,
    and the hook identity gets a Role in the kagent namespace with get and
    list on modelconfigs and agenttemplates and get, list and patch on agents,
    and no api.kagent.dev rule in its ClusterRole; without egressPolicies.chatgpt
    or with kagent off neither the EgressPolicy, the hook nor the Role
    renders;
  - the script, run against a stub kubectl over a fixture namespace, patches
    an Agent whose AgentTemplate or inline template names a Codex ModelConfig
    of the namespace (no namespace, or the kagent namespace, trailing slash on
    the baseUrl or not), appending the ref to the ones it has, preconditioned
    on its resourceVersion; it leaves an Agent that names the policy, one on
    another model, one whose template names a Codex ModelConfig of another
    namespace and one naming an AgentTemplate that is not there;
  - a second run on the result changes nothing; without
    api.kagent.dev/v1alpha3 it exits 0 and reads nothing;
  - agent-platform-platform-tenant-credential-refs skips an Agent update that
    changes egressPolicyRefs alone (its matchCondition), and no other.

Usage: verify-chatgpt-egress-refs.py <connectivity chart dir>
"""
import json
import os
import pathlib
import subprocess
import sys
import tempfile

import yaml

HELM = os.environ.get("HELM", "helm")
KAGENT = "kagent"
HOOK = "t-chatgpt-egress-refs"
ROLE = "t-hooks-chatgpt-egress-refs"
CODEX = "https://chatgpt.com/backend-api/codex"
LOGIN = json.dumps({"chatgpt": {"destinations": [{"origin": "https://chatgpt.com", "overrides": [{
    "match": {"path": {"prefix": "/backend-api/codex/"}}, "authentication": {"header": "Authorization", "prefix": "Bearer ",
    "credentialProvider": {"name": "muster.giantswarm.io", "path": "chatgpt/api"}}}]}]}})
BASE = ["--set", "components.kagent.enabled=true", "--set", f"kagent.namespaceOverride={KAGENT}",
        "--set", "ingress.parentRefs[0].name=x", "--set", "kagent.harness.snapshotLocation=s3://a/b",
        "--set", "kagent.database.postgres.readWriteConnectionStringSecretRef.name=kagent-db",
        "--set", "substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-db"]

STUB_KUBECTL = """#!/bin/sh
case " $* " in
  *" api-versions "*) cat "$STUB/api-versions" ;;
  *" get "*)
    echo "$*" >>"$STUB/read"
    case "$4" in
      modelconfigs.v1alpha3.api.kagent.dev) cat "$STUB/modelconfigs.json" ;;
      agenttemplates.v1alpha3.api.kagent.dev) cat "$STUB/agenttemplates.json" ;;
      agents.v1alpha3.api.kagent.dev) cat "$STUB/agents.json" ;;
      *) echo "stub kubectl: unexpected $*" >&2; exit 2 ;;
    esac ;;
  *" patch agents.v1alpha3.api.kagent.dev "*)
    for a in "$@"; do case "$a" in --patch-file=*) f=${a#--patch-file=} ;; esac; done
    printf '%s %s %s\\n' "$2" "$5" "$(cat "$f")" >>"$STUB/patched" ;;
  *) echo "stub kubectl: unexpected $*" >&2; exit 2 ;;
esac
"""


def fail(msg):
    print(f"FAIL: {msg}")
    sys.exit(1)


def render(chart, *args):
    out = subprocess.run([HELM, "template", "t", chart, "-n", "agent-platform", *BASE, *args], capture_output=True, text=True)
    if out.returncode:
        fail(f"render {' '.join(args)}: {out.stderr.strip()}")
    return [d for d in yaml.safe_load_all(out.stdout) if d]


def find(docs, kind, name):
    return next((d for d in docs if d["kind"] == kind and d["metadata"]["name"] == name), None)


def model(name, base_url=None):
    spec = {"provider": "OpenAI", "model": "gpt-5"}
    if base_url:
        spec["openAI"] = {"baseUrl": base_url}
    return {"metadata": {"name": name}, "spec": spec}


def template(name, model_ref):
    return {"metadata": {"name": name}, "spec": {"modelConfig": model_ref}}


def agent(name, ref=None, inline=None, refs=None):
    spec = {"harnessRef": {"name": "codex"}, "template": {"ref": {"name": ref}} if ref else {"inline": {"modelConfig": inline}}}
    if refs is not None:
        spec["egressPolicyRefs"] = [{"name": r} for r in refs]
    return {"metadata": {"name": name, "resourceVersion": str(len(name))}, "spec": spec}


MODELS = [model("chatgpt-subscription", CODEX), model("codex-slash", CODEX + "/"), model("openai", "https://api.openai.com/v1"),
          model("bare")]
TEMPLATES = [template("s7-codex", {"name": "chatgpt-subscription"}), template("other", {"name": "openai"}),
             template("elsewhere", {"name": "chatgpt-subscription", "namespace": "org-a"})]
AGENTS = [
    agent("s7-codex", ref="s7-codex"),
    agent("with-refs", ref="s7-codex", refs=["github"]),
    agent("inline", inline={"name": "codex-slash", "namespace": KAGENT}),
    agent("named", ref="s7-codex", refs=["github", "chatgpt"]),
    agent("other-model", ref="other"),
    agent("inline-other", inline={"name": "bare"}),
    agent("elsewhere", ref="elsewhere"),
    agent("inline-elsewhere", inline={"name": "chatgpt-subscription", "namespace": "org-a"}),
    agent("missing-template", ref="gone"),
]
WANT = {"s7-codex": ["chatgpt"], "with-refs": ["github", "chatgpt"], "inline": ["chatgpt"]}


def run_hook(script, agents, api=True):
    with tempfile.TemporaryDirectory() as stub:
        s = pathlib.Path(stub)
        (s / "bin").mkdir()
        k = s / "bin" / "kubectl"
        k.write_text(STUB_KUBECTL)
        k.chmod(0o755)
        (s / "api-versions").write_text("api.kagent.dev/v1alpha3\nv1\n" if api else "v1\n")
        (s / "modelconfigs.json").write_text(json.dumps({"items": MODELS}))
        (s / "agenttemplates.json").write_text(json.dumps({"items": TEMPLATES}))
        (s / "agents.json").write_text(json.dumps({"items": agents}))
        env = dict(os.environ, STUB=stub, PATH=f"{s / 'bin'}:{os.environ['PATH']}", TMPDIR=stub)
        out = subprocess.run(["sh", "-eu", "-c", script], capture_output=True, text=True, env=env)
        if out.returncode:
            fail(f"hook script exited {out.returncode}: {out.stderr.strip()}")
        patched = {}
        if (s / "patched").exists():
            for line in (s / "patched").read_text().splitlines():
                ns, name, patch = line.split(" ", 2)
                if ns != KAGENT:
                    fail(f"patched {name} in {ns}, want {KAGENT}")
                patched[name] = json.loads(patch)
        read = (s / "read").read_text() if (s / "read").exists() else ""
        return patched, read, out.stdout


def main():
    chart = sys.argv[1]

    print("--> the hook and its Role render with egressPolicies.chatgpt, nothing without")
    on = render(chart, "--set-json", f"egressPolicies={LOGIN}")
    job = find(on, "Job", HOOK)
    if not job or job["metadata"]["annotations"]["helm.sh/hook"] != "post-install,post-upgrade":
        fail(f"no post-install,post-upgrade hook Job {HOOK}")
    script = job["spec"]["template"]["spec"]["containers"][0]["args"][0]
    role = find(on, "Role", ROLE)
    want_rules = [{"apiGroups": ["api.kagent.dev"], "resources": ["modelconfigs"], "verbs": ["get", "list"]},
                  {"apiGroups": ["api.kagent.dev"], "resources": ["agenttemplates"], "verbs": ["get", "list"]},
                  {"apiGroups": ["api.kagent.dev"], "resources": ["agents"], "verbs": ["get", "list", "patch"]}]
    if not role or role["metadata"]["namespace"] != KAGENT or role["rules"] != want_rules:
        fail(f"the hook identity's Role {ROLE} is {role}")
    if role["metadata"]["annotations"]["helm.sh/hook"] != "post-install,post-upgrade":
        fail(f"the Role {ROLE} is created at {role['metadata']['annotations']['helm.sh/hook']}")
    if not find(on, "RoleBinding", ROLE):
        fail(f"no RoleBinding {ROLE}")
    cluster_role = find(on, "ClusterRole", "t-hooks")
    if not cluster_role or "post-install" not in cluster_role["metadata"]["annotations"]["helm.sh/hook"]:
        fail("the hook identity is not created at post-install")
    if any("agents" in r["resources"] for r in cluster_role["rules"]):
        fail(f"the hook identity's ClusterRole carries agents: {cluster_role['rules']}")
    for args, why in (([], "without egressPolicies.chatgpt"),
                      (["--set-json", f"egressPolicies={LOGIN}", "--set", "components.kagent.enabled=false"], "with kagent off")):
        docs = render(chart, *args)
        for kind, name in (("Job", HOOK), ("Role", ROLE), ("EgressPolicy", "chatgpt")):
            if find(docs, kind, name):
                fail(f"the {kind} {name} renders {why}")

    print("--> the Agents on the login get the ref appended, nothing else changes")
    patched, read, log = run_hook(script, AGENTS)
    if set(patched) != set(WANT):
        fail(f"patched {sorted(patched)}, want {sorted(WANT)}")
    for name, patch in patched.items():
        rv = next(a for a in AGENTS if a["metadata"]["name"] == name)["metadata"]["resourceVersion"]
        if patch != {"metadata": {"resourceVersion": rv}, "spec": {"egressPolicyRefs": [{"name": r} for r in WANT[name]]}}:
            fail(f"{name}: patch {patch}")
    if f"-n {KAGENT} get agents.v1alpha3.api.kagent.dev" not in read:
        fail(f"the hook does not read the Agents of {KAGENT}: {read!r}")
    if "3 changed" not in log:
        fail(f"the log does not count the changes: {log}")

    print("--> a second run changes nothing")
    after = []
    for a in json.loads(json.dumps(AGENTS)):
        if a["metadata"]["name"] in patched:
            a["spec"]["egressPolicyRefs"] = patched[a["metadata"]["name"]]["spec"]["egressPolicyRefs"]
        after.append(a)
    again, _, _ = run_hook(script, after)
    if again:
        fail(f"a second run patches {sorted(again)}")

    print("--> without api.kagent.dev/v1alpha3 it exits 0 and reads nothing")
    none, read, _ = run_hook(script, AGENTS, api=False)
    if none or read:
        fail(f"without the API it read {read!r} and patched {sorted(none)}")

    print("--> the credential refs policy skips an update of egressPolicyRefs alone")
    policy = find(on, "ValidatingAdmissionPolicy", "agent-platform-platform-tenant-credential-refs")
    if not policy:
        fail("agent-platform-platform-tenant-credential-refs does not render")
    cond = next((c for c in policy["spec"]["matchConditions"] if c["name"] == "not-egress-policy-refs-alone"), None)
    if not cond or "k != 'egressPolicyRefs'" not in cond["expression"] or "request.resource.resource != 'agents'" not in cond["expression"]:
        fail(f"no matchCondition not-egress-policy-refs-alone limited to Agents: {cond}")
    print("ok: the ChatGPT login refs hook")


if __name__ == "__main__":
    main()
