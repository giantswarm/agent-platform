#!/usr/bin/env python3
"""Assert the forge EgressPolicies derived from workspace-manager.providers.

The meta chart derives one EgressPolicy per provider instance whose grants
muster's credential provider releases (agent-platform.workspaceManager.egressPolicies),
named after the instance, into egressPolicies beside chatgpt. This test asserts:
  - each case of tests/fixtures/workspace-manager-hosts.yaml, rendered as an
    instance with sign-in, gets a policy listing exactly the hosts
    workspace-manager's Hosts() lists for it: the git host Basic with muster's
    <instance>/git, an API host Bearer with <instance>/api, an API under the
    git host as an override of its path prefix; muster's gitUsers carry the
    git user Hosts() names;
  - with WORKSPACE_MANAGER_DIR set, the Go sources the fixture pins have not
    changed (skipped without it);
  - an instance without sign-in, an instance of another kind and kagent off
    derive none; own credentialProvider.authority names the provider;
  - the egressPolicies contract holds: `<instance>: false` removes the derived
    policy, an own entry replaces it whole, and an instance named chatgpt
    beside the ChatGPT login fails the render;
  - the connectivity chart renders the derived policies curated in the kagent
    namespace.
"""

import hashlib
import json
import os
import pathlib
import subprocess
import sys

import yaml

HELM = os.environ.get("HELM", "helm")
FIXTURE = "tests/fixtures/workspace-manager-hosts.yaml"
CONN_DIR = "helm/agent-platform-connectivity"
BASE = ["--set", "components.flux.enabled=false",
        "-f", "tests/fixtures/workspaces-values.yaml", "-f", "tests/fixtures/workspaces-agents-values.yaml",
        "--set", "components.substrate.enabled=true", "--set", "global.domain=ci.example.com",
        # Several GitLab instances need the CLI's host named on every Harness.
        "--set-json", 'kagent.harness.env=[{"name":"GITLAB_HOST","value":"gitlab.com"}]']
AUTHORITY = "muster.giantswarm.io"
REGISTRY = {"destinations": [{"origin": "https://registry.example.com"}]}
# The Go source each fixture hash covers: (start, end) slices, end None for the
# function's closing brace.
SOURCES = {
    "internal/provider/github/github.go": [("func New(", 'api, err := parseBase("apiURL", v.APIURL)'),
                                           ("func (k *Kind) Hosts() provider.Hosts {", None)],
    "internal/provider/gitlab/gitlab.go": [("func New(", 'api, err := parseBase("apiURL", v.APIURL)'),
                                           ("func (k *Kind) Hosts() provider.Hosts {", None),
                                           ("func apiPrefix(", None)],
}


def fail(msg: str) -> None:
    sys.exit(f"FAIL: {msg}")


def ok(msg: str) -> None:
    print(f"ok: {msg}")


def run(cmd: list, expect_fail: bool = False) -> str:
    r = subprocess.run(cmd, capture_output=True, text=True)
    if expect_fail:
        if r.returncode == 0:
            fail(f"the render passed but had to fail: {' '.join(cmd)}")
        return r.stderr
    if r.returncode != 0:
        fail(f"the render failed: {' '.join(cmd)}\n{r.stderr}")
    return r.stdout


def instance(name: str, kind: str, values: dict, sign_in: bool = True) -> dict:
    v = dict(values)
    if kind == "github":
        v["app"] = {"id": "1", "privateKey": {"name": f"{name}-app", "key": "private-key"}}
    else:
        v["token"] = {"name": f"{name}-sync", "key": "token"}
    if sign_in:
        v["oauth"] = {"clientID": "client", "clientSecret": {"name": f"{name}-oauth", "key": "client-secret"}}
    return {"name": name, "kind": kind, "values": v}


def release_values(render: str, name: str) -> dict:
    for doc in yaml.safe_load_all(render):
        if doc and doc.get("kind") == "HelmRelease" and doc["metadata"]["name"] == name:
            return doc["spec"].get("values") or {}
    fail(f"no HelmRelease {name} in the render")
    return {}


def meta(chart: str, providers: list, flags: list = (), expect_fail: bool = False) -> str:
    return run([HELM, "template", "t", chart, "-f", f"{chart}/ci/ci-values.yaml", *BASE,
                "--set-json", f"workspace-manager.providers={json.dumps(providers)}", *flags], expect_fail)


def policies(render: str) -> dict:
    return release_values(render, "agent-platform-connectivity").get("egressPolicies") or {}


def auth(name: str, use: str) -> dict:
    return {"header": "Authorization", "prefix": "Basic " if use == "git" else "Bearer ",
            "credentialProvider": {"name": AUTHORITY, "path": f"{name}/{use}"}}


def hosts_of(name: str, spec: dict, scheme: str) -> tuple:
    """The policy read back as Hosts(): git and API hosts with their path prefixes."""
    git, api = [], []
    for d in spec["destinations"]:
        if not d["origin"].startswith(f"{scheme}://"):
            fail(f"{name}: origin {d['origin']} is not on the instance's scheme {scheme}")
        host = d["origin"][len(scheme) + 3:]
        if d.get("authentication") == auth(name, "git"):
            git.append({"name": host})
        elif d.get("authentication") == auth(name, "api"):
            api.append({"name": host})
        else:
            fail(f"{name}: destination {d['origin']} carries neither {name}/git Basic nor {name}/api Bearer: {d}")
        for o in d.get("overrides") or []:
            if o["authentication"] != auth(name, "api"):
                fail(f"{name}: override {o} of {d['origin']} is not {name}/api Bearer")
            api.append({"name": host, "pathPrefix": o["match"]["path"]["prefix"]})
    return git, api


def check_sources(fixture: dict) -> None:
    root = os.environ.get("WORKSPACE_MANAGER_DIR")
    if not root:
        print(f"skip: WORKSPACE_MANAGER_DIR is unset; the Go sources {FIXTURE} pins are not compared")
        return
    for path, parts in SOURCES.items():
        src = (pathlib.Path(root) / path).read_text()
        text = ""
        for start, end in parts:
            i = src.index(start)
            j = src.index(end, i) + len(end) if end else src.index("\n}\n", i) + 3
            text += src[i:j]
        got = hashlib.sha256(text.encode()).hexdigest()
        if got != fixture["sources"][path]:
            fail(f"workspace-manager {path} changed since {fixture['commit']} ({got}): re-read Hosts() and the "
                 f"url defaults, align agent-platform.workspaceManager.egressPolicies and the cases, then the hash")
    ok(f"the pinned Go sources of {root} are unchanged")


def main(chart: str) -> int:
    fixture = yaml.safe_load(pathlib.Path(FIXTURE).read_text())
    check_sources(fixture)

    print("--> one policy per instance with sign-in, the hosts of workspace-manager's Hosts()")
    cases = fixture["cases"]
    render = meta(chart, [instance(c["name"], c["kind"], c["values"]) for c in cases])
    derived = policies(render)
    if set(derived) - {"chatgpt"} != {c["name"] for c in cases}:
        fail(f"the derived EgressPolicies are {sorted(derived)}, want one per case")
    git_users = release_values(render, "muster")["muster"]["credentialProvider"].get("gitUsers") or {}
    for c in cases:
        git, api = hosts_of(c["name"], derived[c["name"]], c["scheme"])
        want_git = [{"name": h["name"]} for h in c["git"]]
        want_api = [{k: v for k, v in h.items()} for h in c["api"]]
        key = lambda h: (h["name"], h.get("pathPrefix", ""))
        if sorted(git, key=key) != sorted(want_git, key=key) or sorted(api, key=key) != sorted(want_api, key=key):
            fail(f"{c['name']}: the policy lists git {git} and api {api}, Hosts() lists git {want_git} and api {want_api}")
        for h in c["git"]:
            if git_users.get(c["name"], "x-access-token") != h["user"]:
                fail(f"{c['name']}: muster answers git as {git_users.get(c['name'], 'x-access-token')}, Hosts() names {h['user']}")
    ok(f"{len(cases)} instances, each policy exactly its Hosts(), Basic {{instance}}/git and Bearer {{instance}}/api")

    print("--> no policy without sign-in, for another kind, or with kagent off")
    none = policies(meta(chart, [instance("github", "github", {}), instance("gitlab", "gitlab", {"url": "https://gitlab.com"}, sign_in=False)]))
    if "gitlab" in none:
        fail(f"an instance without sign-in derives an EgressPolicy: {none['gitlab']}")
    if "github" not in none:
        fail("the instance with sign-in beside one without derives no EgressPolicy")
    fake = policies(meta(chart, [instance("github", "github", {}), {"name": "other", "kind": "fake", "values": {
        "oauth": {"clientSecret": {"name": "o", "key": "client-secret"}}}}],
        ["--set-json", 'workspace-manager.muster.mcpServer.auth={"providerApps":["github"]}']))
    if "other" in fake:
        fail("an instance of another kind derives an EgressPolicy")
    off = run([HELM, "template", "t", chart, "-f", f"{chart}/ci/ci-values.yaml", "--set", "components.flux.enabled=false",
               "-f", "tests/fixtures/workspaces-values.yaml", "--set", "components.kagent.enabled=false",
               "--set", "workspaces.enabled=false"])
    if policies(off):
        fail(f"with kagent off the connectivity release gets egressPolicies: {policies(off)}")
    own_authority = policies(meta(chart, [instance("github", "github", {})],
                                  ["--set", "muster.muster.credentialProvider.authority=muster.example.org"]))
    if any(d["authentication"]["credentialProvider"]["name"] != "muster.example.org" for d in own_authority["github"]["destinations"]):
        fail(f"an own credentialProvider.authority does not name the provider: {own_authority['github']}")
    ok("only instances muster releases, only github and gitlab, only with kagent; an own authority stands")

    print("--> the egressPolicies contract")
    gh = [instance("github", "github", {})]
    removed = policies(meta(chart, gh, ["--set-json", 'egressPolicies={"github":false}']))
    if "github" in removed:
        fail("github: false does not remove the derived policy")
    replaced = policies(meta(chart, gh, ["--set-json", f'egressPolicies={json.dumps({"github": REGISTRY})}']))
    if replaced.get("github") != REGISTRY:
        fail(f"an own github entry does not replace the derived one whole: {replaced.get('github')}")
    err = meta(chart, [instance("chatgpt", "github", {})], ["-f", "tests/fixtures/chatgpt-personal-login-values.yaml",
               "--set", "global.identity.issuerUrl=https://dex.ci.example.com", "--set", "global.identity.clientId=platform",
               "--set", "global.identity.existingSecret=platform-oauth",
               "--set", "muster.muster.oauth.server.existingSecret=platform-oauth"], expect_fail=True)
    if "workspace-manager.providers instance chatgpt has the name of the derived EgressPolicy chatgpt" not in err:
        fail(f"an instance named chatgpt beside the ChatGPT login failed for another reason:\n{err}")
    ok("false removes, an own entry replaces, an instance named chatgpt beside the login fails")

    print("--> the connectivity chart renders them")
    out = run([HELM, "template", "t", CONN_DIR, "-f", f"{CONN_DIR}/ci/ci-values.yaml", "--set", "components.kagent.enabled=true",
               "--set", "kagent.namespaceOverride=kagent", "--set-json", f"egressPolicies={json.dumps(derived)}"])
    rendered = {d["metadata"]["name"]: d for d in yaml.safe_load_all(out) if d and d.get("kind") == "EgressPolicy"}
    for c in cases:
        doc = rendered.get(c["name"])
        if not doc or doc["spec"] != derived[c["name"]] or doc["metadata"]["namespace"] != "kagent" \
                or doc["metadata"].get("labels", {}).get("agent-platform.giantswarm.io/curated") != "true":
            fail(f"the connectivity chart does not render {c['name']} curated in the kagent namespace:\n{yaml.safe_dump(doc)}")
    ok("each derived policy is a curated EgressPolicy in the kagent namespace")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
