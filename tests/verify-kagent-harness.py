#!/usr/bin/env python3
"""Assert the Harnesses the meta chart writes to the kagent release's harnesses
map (agent-platform.kagent.harnesses) and the BYO ones the connectivity chart
renders.

On kagent API v2 how an agent runs is a Harness: a digest-pinned runtime
image, its environment and the Substrate policy (a WorkerPool, a snapshot
location). An Agent names its Harness by spec.harnessRef. This test asserts:
  - the connectivity chart renders no Harness by default and reads no
    kagent.harness key;
  - the meta chart forwards no kagent.harness block and writes harnesses:
    enabled from create, the snapshot location, the platform Harness `kagent`
    (its name, the compaction, the env), the claude and codex built-ins off;
    no image (the chart's stamped digest), no workerPoolRef (the chart's
    substrateWorkerPool.name);
  - the env carries git's inert credential helper and safe.directory for the
    mirrors with or without workspaces, and the tenant header follows the kagent
    OTel exporters: with either on OTEL_EXPORTER_OTLP_HEADERS; the exporters
    reach the chart as config.telemetry and config.runtimeDefaults.telemetry,
    only the signals that are on, with the 500 ms export timeout as 0.5s
    (giantswarm/agent-platform#456);
  - the kagent release's values carry no null (#418);
  - kagent.harnesses (ci/test-coding-agents-values.yaml) writes the claude and
    codex built-ins under the entries' names and snapshot locations, the claude
    one with CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1, nothing of the BYO omp
    entry, which the connectivity chart renders as a byo Harness with its image,
    command, display name and snapshot location;
  - with workspaces, the forge CLI defaults reach every Harness of the map, and
    explicit values override them;
  - the BYO entry reaches the connectivity release with the same CLI defaults;
  - with workspaces, all git settings travel in one GIT_CONFIG_PARAMETERS that
    git itself reads back, and the chart's variables leave every Harness room
    below Substrate's 32 per actor, the ones kagent adds counted in: an Agent
    over the limit is not Ready and stays on its last revision
    (docs/cli-environment.md);
  - agent-manager.harness.egress reaches the agent-manager release with an entry
    for every coding Harness;
  - an override kagent.harness.image reaches harnesses.kagent.image; kagent off
    forwards nothing.

Usage: verify-kagent-harness.py <connectivity chart dir> <meta chart dir>
"""
import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile

import yaml

DIGEST = "localhost:5001/golang-adk@sha256:" + "a" * 64
SNAPSHOT = "s3://bucket/agents"
CONN_BASE = ["--set", "ingress.parentRefs[0].name=x", "--set", "components.kagent.enabled=true", "--set", "kagent.database.postgres.readWriteConnectionStringSecretRef.name=kagent-db", "--set", "substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-db"]
MONITORING_API = ["--api-versions", "monitoring.coreos.com/v1"]  # the observability platform: the auto knobs resolve on
ENV_HEADERS = {"name": "OTEL_EXPORTER_OTLP_HEADERS", "value": "X-Scope-OrgID=giantswarm"}
EXPORT_TIMEOUT = "0.5s"  # kagent.otel.exporter.otlp.timeout 500 ms as a Duration (#456)
# The commit-msg hook (git.trailers) writes Agent-Session only in a Session.
TRAILER_HOOK = ("f() { s=$(cat /run/kagent/identity/name 2>/dev/null) || return 0; s=${s#session-}; [ -n \"$s\" ] || return 0; "
                "set -- \"$1\"; m=$1; shift; git interpret-trailers --in-place \"$@\" --if-exists replace --trailer \"Agent-Session: $s\" \"$m\"; }; f")
CREDENTIAL_HELPER = "!f() { test \"$1\" = get && printf 'username=x-access-token\\npassword=kagent-credential-injected\\n'; }; f"
GIT_SETTINGS = {
    "credential.helper": CREDENTIAL_HELPER,
    "safe.directory": "/mirrors/*",
    "hook.agent-trailers.event": "commit-msg",
    "hook.agent-trailers.command": TRAILER_HOOK,
}


def map_harnesses(values: dict) -> list[dict]:
    """The Harnesses of the release's harnesses map that render: the built-ins
    on, then additional."""
    h = values.get("harnesses") or {}
    return [h[r] for r in ("kagent", "claude", "codex") if (h.get(r) or {}).get("enabled") is not False and h.get(r)] + list(h.get("additional") or [])


def connectivity_byo(docs: list[dict], name: str) -> dict:
    """The BYO entry of kagent.harnesses in the connectivity release's values."""
    release = next(d for d in docs if d.get("kind") == "HelmRelease" and d["spec"]["values"].get("kagent", {}).get("harnesses"))
    return next(h for h in release["spec"]["values"]["kagent"]["harnesses"] if h["name"] == name)


def named_map_harnesses(values: dict) -> list[tuple[str, dict]]:
    """map_harnesses with each Harness's object name: a built-in's own name,
    else <runtime>-default as the kagent chart names it."""
    h = values.get("harnesses") or {}
    named = [((h[r].get("name") or f"{r}-default"), h[r]) for r in ("kagent", "claude", "codex") if (h.get(r) or {}).get("enabled") is not False and h.get(r)]
    return named + [(a["name"], a) for a in (h.get("additional") or [])]


# Container.env in Substrate's ateapi.proto (maxItems); kagent refuses a runtime
# revision above it.
SUBSTRATE_MAX_ENV = 32
# What kagent 2.0 adds itself per runtime with one model key: the key, egress
# trust, the bootstrap descriptor, the resource attributes and, for claude, the
# provider's address and headers. Telemetry travels in the runtime's own
# configuration. Count them again when components.kagent.versionRange selects a
# new line: the variables of an ActorTemplate less those of its Harness.
KAGENT_ENV = {"kagent": 10, "claude": 13, "codex": 10}
# Left free for what one Agent or Session adds: a private skill's credential and
# the PATH of its toolchains.
AGENT_ENV_RESERVE = 2


def fail(msg: str) -> None:
    sys.exit(f"FAIL: {msg}")


def render(chart: str, args: list[str]) -> list[dict]:
    r = subprocess.run(["helm", "template", "t", chart, *args], capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"helm template failed unexpectedly:\n{r.stderr}")
    return [d for d in yaml.safe_load_all(r.stdout) if isinstance(d, dict)]


def release_values(docs: list[dict], name: str) -> dict | None:
    for d in docs:
        if d.get("kind") == "HelmRelease" and d["metadata"]["name"] == name:
            return d["spec"].get("values", {})
    return None


def kagent_values(docs: list[dict]) -> dict | None:
    return release_values(docs, "kagent")


def git(environment: dict[str, str], *args: str, stdin: str = "") -> str:
    """git outside a repository, configured by the given variables alone."""
    with tempfile.TemporaryDirectory() as home:
        r = subprocess.run(["git", *args], capture_output=True, text=True, input=stdin, cwd=home, env={
            "PATH": os.environ["PATH"], "HOME": home, "GIT_CONFIG_NOSYSTEM": "1", "GIT_CEILING_DIRECTORIES": home, "GIT_TERMINAL_PROMPT": "0", **environment})
    if r.returncode != 0:
        fail(f"git {' '.join(args)} refuses the Harness's git variables {sorted(environment)}:\n{r.stderr}")
    return r.stdout


def git_environment(harness: dict) -> dict[str, str]:
    return {entry["name"]: entry["value"] for entry in harness["env"] if entry["name"].startswith("GIT_CONFIG_")}


def git_settings(harness: dict) -> dict[str, str]:
    """The settings git reads from a Harness's environment."""
    listed = git(git_environment(harness), "config", "--list", "-z")
    return dict(entry.split("\n", 1) for entry in listed.split("\0") if entry)


def nulls(value, path: str = "") -> list[str]:
    """Every null in a values tree, by dotted path."""
    if value is None:
        return [path or "<root>"]
    if isinstance(value, dict):
        return [p for k, v in value.items() for p in nulls(v, f"{path}.{k}" if path else str(k))]
    if isinstance(value, list):
        return [p for i, v in enumerate(value) for p in nulls(v, f"{path}[{i}]")]
    return []


def merge_patch(target, patch):
    """RFC 7386 — what the apiserver does to an existing HelmRelease's spec.values
    when the meta chart's upgrade patches it: a null REMOVES the key."""
    if not isinstance(patch, dict):
        return patch
    out = dict(target) if isinstance(target, dict) else {}
    for key, value in patch.items():
        if value is None:
            out.pop(key, None)
        else:
            out[key] = merge_patch(out.get(key), value)
    return out


def main(connectivity: str, meta: str) -> int:
    if [d for d in render(connectivity, CONN_BASE) if d.get("kind") == "Harness"]:
        fail("the connectivity chart renders a Harness by default; the kagent chart renders the platform Harness")
    reads = [str(p) for p in pathlib.Path(connectivity, "templates").rglob("*") if p.is_file() and re.search(r"\.Values\.kagent\.harness\b", p.read_text())]
    if reads:
        fail(f"the connectivity chart reads kagent.harness ({', '.join(reads)}); the key is the meta chart's")
    print("ok: the connectivity chart renders no Harness by default and reads no kagent.harness key")

    base = ["-f", f"{meta}/ci/ci-values.yaml", *CONN_BASE, "--set", f"kagent.harness.snapshotLocation={SNAPSHOT}"]
    values = kagent_values(render(meta, base))
    if "harness" in values:
        fail("the meta chart forwards kagent.harness to the kagent release; the 2.0 chart reads the harnesses map")
    platform = values.get("harnesses", {}).get("kagent") or {}
    if list(git_environment(platform)) != ["GIT_CONFIG_PARAMETERS"] or git_settings(platform) != GIT_SETTINGS:
        fail(f"git reads {git_settings(platform)} from the platform Harness, expected {GIT_SETTINGS} in the one variable GIT_CONFIG_PARAMETERS")
    expected = {
        "enabled": True,
        "snapshotLocation": SNAPSHOT,
        "kagent": {"enabled": True, "name": "kagent", "compaction": {"tokenThreshold": 600000, "eventRetentionSize": 4}, "env": [{"name": name, "value": value} for name, value in git_environment(platform).items()]},
        "claude": {"enabled": False},
        "codex": {"enabled": False},
        "additional": [],
    }
    if values.get("harnesses") != expected:
        fail(f"the harnesses map is not the GS policy alone:\n  got      {values.get('harnesses')}\n  expected {expected}")
    print("ok: the harnesses map carries the platform Harness kagent (compaction, git's inert helper and the mirrors), the snapshot location, the built-ins off; no image, no workerPoolRef")

    for label, args, header, signals in (
        ("both exporters on (auto, monitoring API served)", [*MONITORING_API], True, {"traces", "logs"}),
        ("traces on, logs off", [*MONITORING_API, "--set", "kagent.otel.logs.enabled=false"], True, {"traces"}),
        ("logs on alone (explicit, no monitoring API)", ["--set", "kagent.otel.logs.enabled=true", "--set", "kagent.otel.exporter.otlp.endpoint=otlp.example.com:4317"], True, {"logs"}),
        ("both off explicitly with the monitoring API served", [*MONITORING_API, "--set", "kagent.otel.traces.enabled=false", "--set", "kagent.otel.logs.enabled=false"], False, set()),
    ):
        values = kagent_values(render(meta, [*base, *args]))
        env = values["harnesses"]["kagent"]["env"]
        if (ENV_HEADERS["name"] in {e["name"] for e in env}) != header:
            fail(f"the platform Harness env with {label}: {env} (OTEL_EXPORTER_OTLP_HEADERS travels with either exporter)")
        if "otel" in values:
            fail("kagent.otel reaches the kagent release; the 2.0 chart reads config.telemetry")
        telemetry = (values.get("config") or {}).get("telemetry") or {}
        runtime = ((values.get("config") or {}).get("runtimeDefaults") or {}).get("telemetry") or {}
        if set(telemetry) != signals or runtime != telemetry:
            fail(f"config.telemetry with {label}: {telemetry}, runtime {runtime}; expected the signals {sorted(signals)} on both")
        for signal in telemetry.values():
            if signal.get("timeout") != EXPORT_TIMEOUT or not signal.get("endpoint", "").startswith(("http://", "https://")):
                fail(f"config.telemetry signal {signal} with {label}: expected an http(s) endpoint and the {EXPORT_TIMEOUT} timeout (#456)")
    print("ok: the tenant header follows the exporters; config.telemetry and runtimeDefaults.telemetry carry the signals that are on with the 0.5s timeout")

    values = kagent_values(render(meta, base))
    if paths := nulls(values):
        fail(f"the kagent release's values carry a null at {', '.join(paths)} (#418)")
    print("ok: the kagent release's values carry no null")

    coding = f"{meta}/ci/test-coding-agents-values.yaml"
    entries = yaml.safe_load(open(coding))["kagent"]["harnesses"]
    values = kagent_values(render(meta, [*base, "-f", coding]))
    h = values["harnesses"]
    for runtime in ("claude", "codex"):
        entry = next(e for e in entries if e.get("runtime", "claude") == runtime)
        got = h.get(runtime) or {}
        if not got.get("enabled") or got.get("name") != entry["name"] or got.get("snapshotLocation") != entry["snapshotLocation"]:
            fail(f"the {runtime} built-in does not carry the entry {entry['name']}: {got}")
    if {"name": "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "value": "1"} not in h["claude"].get("env", []):
        fail(f"the claude Harness lacks CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1: {h['claude'].get('env')}")
    if "omp" in json.dumps(h["additional"]) or h["additional"]:
        fail(f"the kagent release carries further Harnesses {h['additional']}; the BYO omp entry is the connectivity chart's")
    if paths := nulls(values):
        fail(f"the kagent release's values carry a null at {', '.join(paths)} with kagent.harnesses set (#418)")
    byo = [d for d in render(connectivity, [*CONN_BASE, "-f", coding]) if d.get("kind") == "Harness"]
    omp = next(e for e in entries if e.get("runtime") == "byo")
    if len(byo) != 1 or byo[0]["metadata"]["name"] != omp["name"] or byo[0]["spec"].get("byo") != {} \
            or byo[0]["spec"]["workload"] != {"image": omp["image"], "command": omp["command"]} \
            or byo[0]["metadata"]["annotations"].get("ui.giantswarm.io/display-name") != omp["displayName"] \
            or byo[0]["spec"]["substrate"]["snapshotPolicy"]["location"] != omp["snapshotLocation"]:
        fail(f"the connectivity chart does not render the BYO omp Harness as the entry says: {byo}")
    print("ok: kagent.harnesses writes the claude (no nonessential traffic) and codex built-ins; the connectivity chart renders the BYO omp Harness")

    workspace_args = [*base, "-f", "tests/fixtures/workspaces-values.yaml", "-f", coding]
    workspace_values = kagent_values(render(meta, workspace_args))
    harnesses = map_harnesses(workspace_values)
    if len(harnesses) != 3:
        fail(f"with workspaces and the coding agents the map renders {len(harnesses)} Harnesses; expected kagent, claude and codex")
    required = {"GH_TOKEN", "GITLAB_TOKEN", "GLAB_IS_OAUTH2", "GITLAB_HOST", "GIT_CONFIG_PARAMETERS"}
    for harness in harnesses:
        environment = {entry["name"]: entry["value"] for entry in harness["env"]}
        if len(environment) != len(harness["env"]) or not required <= environment.keys():
            fail(f"workspace Harness {harness.get('name')} lacks distinct CLI literals")
        if environment["GLAB_IS_OAUTH2"] != "true" or environment["GITLAB_HOST"] != "gitlab.example.com:8443":
            fail("workspace glab requires OAuth mode and a declared host")
        if environment.get("GLAB_GIT_PROTOCOL") != "https":
            fail("workspace glab must clone through HTTPS")
        if list(git_environment(harness)) != ["GIT_CONFIG_PARAMETERS"]:
            fail(f"workspace git settings must share the one variable GIT_CONFIG_PARAMETERS, got {sorted(git_environment(harness))}")
        settings = git_settings(harness)
        if settings.keys() != GIT_SETTINGS.keys():
            fail(f"git reads {sorted(settings)} from a workspace Harness, expected the credential helper, safe.directory and the agent-trailers hook")
        filled = git(git_environment(harness), "credential", "fill", stdin="protocol=https\nhost=github.com\n\n")
        if not {"username=x-access-token", "password=kagent-credential-injected"} <= set(filled.splitlines()):
            fail("workspace git lacks an inert credential helper")
        if settings["hook.agent-trailers.event"] != "commit-msg":
            fail("workspace git lacks the agent-trailers commit-msg hook")
        hook = settings["hook.agent-trailers.command"]
        if subprocess.run(["sh", "-n", "-c", hook], capture_output=True).returncode != 0:
            fail(f"the agent-trailers hook git reads is no shell command: {hook}")
        if "Agent-Session: $s" not in hook or "Co-authored-by" in hook:
            fail("without git.trailers.coAuthorEmail the hook writes Agent-Session and no Co-authored-by")
        if not environment["GH_TOKEN"].startswith("ghu_") or environment["GITLAB_TOKEN"] != "kagent-credential-injected":
            fail("workspace CLI defaults must contain inert literals")
    byo_env = {entry["name"]: entry["value"] for entry in connectivity_byo(render(meta, workspace_args), omp["name"])["env"]}
    if not required <= byo_env.keys() or byo_env["GH_TOKEN"] != environment["GH_TOKEN"] or git_settings({"env": [{"name": k, "value": v} for k, v in byo_env.items()]}).keys() != GIT_SETTINGS.keys():
        fail(f"the BYO Harness lacks the CLI defaults of the built-in ones: {sorted(byo_env)}")
    own = [{"name": "GH_TOKEN", "value": ""}, {"name": "SENTINEL", "value": "a=b"}]
    index = entries.index(omp)
    byo_own = connectivity_byo(render(meta, [*workspace_args, "--set-json", f"kagent.harnesses[{index}].env=" + json.dumps(own)]), omp["name"])["env"]
    if [entry for entry in byo_own if entry["name"] in ("GH_TOKEN", "SENTINEL")] != own:
        fail(f"explicit literals of a BYO entry must override the CLI defaults: {byo_own}")
    print("ok: the BYO Harness entry reaches the connectivity release with the CLI defaults, its own env winning")
    providers = yaml.safe_load(pathlib.Path("tests/fixtures/workspaces-values.yaml").read_text())["workspace-manager"]["providers"]
    github_providers = [provider for provider in providers if provider["kind"] == "github"]
    github_values = kagent_values(render(meta, [*workspace_args, "--set-json", "workspace-manager.providers=" + json.dumps(github_providers)]))
    for harness in map_harnesses(github_values):
        names = {entry["name"] for entry in harness["env"]}
        if "GH_TOKEN" not in names or names & {"GITLAB_TOKEN", "GITLAB_HOST", "GLAB_IS_OAUTH2", "GLAB_GIT_PROTOCOL", "GLAB_CHECK_UPDATE"}:
            fail("a GitHub-only installation must not spend its runtime environment on GitLab defaults")
    budget_values = kagent_values(render(meta, [*workspace_args, *MONITORING_API, "--set-json", "workspace-manager.providers=" + json.dumps(github_providers)]))
    room = []
    for runtime in KAGENT_ENV:
        harness = budget_values["harnesses"][runtime]
        name = harness.get("name") or f"{runtime}-default"
        names = sorted(entry["name"] for entry in harness["env"])
        free = SUBSTRATE_MAX_ENV - KAGENT_ENV[runtime] - len(names)
        if free < AGENT_ENV_RESERVE:
            fail(f"Harness {name} ({runtime}) leaves {free} of Substrate's {SUBSTRATE_MAX_ENV} variables per actor free, fewer than {AGENT_ENV_RESERVE}: "
                 f"kagent adds {KAGENT_ENV[runtime]}, this chart {len(names)} ({', '.join(names)}). An Agent over the limit is not Ready and stays on its "
                 "last revision; carry the setting in a variable the Harness already has (docs/cli-environment.md)")
        room.append(f"{name} {free}")
    print(f"ok: with telemetry and a GitHub provider every Harness keeps at least {AGENT_ENV_RESERVE} of Substrate's {SUBSTRATE_MAX_ENV} variables per actor free ({', '.join(room)})")
    gitlab_providers = [provider for provider in providers if provider["kind"] == "gitlab"]
    gitlab_providers[0]["values"]["oauth"] = {"clientSecret": {"name": "gitlab-oauth", "key": "client-secret"}}
    gitlab_values = kagent_values(render(meta, [*workspace_args, "--set-json", "workspace-manager.providers=" + json.dumps(gitlab_providers), "--set", "components.workspace-manager.versionRange=0.18.0", "--set", "workspace-manager.muster.mcpServer.auth.provider=gitlab", "--set", "workspace-manager.muster.mcpServer.auth.authorizationServer.issuer=https://gitlab.example.com", "--set", "workspace-manager.muster.mcpServer.auth.authorizationServer.clientCredentialsSecretRef.name=gitlab-oauth"]))
    for harness in map_harnesses(gitlab_values):
        names = {entry["name"] for entry in harness["env"]}
        if "GH_TOKEN" in names or not {"GITLAB_TOKEN", "GITLAB_HOST", "GLAB_IS_OAUTH2", "GLAB_GIT_PROTOCOL", "GLAB_CHECK_UPDATE"} <= names:
            fail("a GitLab-only installation must receive its CLI defaults without GitHub defaults")
    explicit = [{"name": "GH_TOKEN", "value": ""}, {"name": "GITLAB_HOST", "value": "gitlab.example.com:8443"}, {"name": "SENTINEL", "value": "a=b"}]
    overrides = ["--set-json", "kagent.harness.env=" + json.dumps(explicit), "--set-json", "kagent.harnesses[0].env=" + json.dumps(explicit)]
    overridden = kagent_values(render(meta, [*workspace_args, *overrides]))
    for harness in (overridden["harnesses"]["kagent"], overridden["harnesses"]["claude"]):
        environment = {entry["name"]: entry["value"] for entry in harness["env"]}
        if len(environment) != len(harness["env"]) or any(environment.get(entry["name"]) != entry["value"] for entry in explicit):
            fail("explicit Harness literals, including empty values, must override CLI defaults")
    providers.append({"name": "gitlab-other", "kind": "gitlab", "values": {"url": "https://other.example.com", "token": {"name": "other-token", "key": "token"}}})
    multiple = [*workspace_args, "--set-json", "workspace-manager.providers=" + json.dumps(providers)]
    refused = subprocess.run(["helm", "template", "t", meta, *multiple], capture_output=True, text=True)
    if refused.returncode == 0 or "explicit GITLAB_HOST" not in refused.stderr:
        fail("multiple GitLab hosts must require explicit Harness host selection")
    selected = [*multiple, *overrides, *[arg for i in range(1, len(entries)) for arg in ("--set-json", f"kagent.harnesses[{i}].env=" + json.dumps(explicit))]]
    for harness in map_harnesses(kagent_values(render(meta, selected))):
        if not any(entry == {"name": "GITLAB_HOST", "value": "gitlab.example.com:8443"} for entry in harness["env"]):
            fail("explicit GitLab host selection did not reach every Harness")
    for harness in harnesses:
        if any(entry["name"] == "GLAB_API_PROTOCOL" for entry in harness["env"]):
            fail("an HTTPS GitLab host must keep glab's default API protocol")
    custom_git = [{"name": "GIT_CONFIG_COUNT", "value": "1"}, {"name": "GIT_CONFIG_KEY_0", "value": "core.autocrlf"}, {"name": "GIT_CONFIG_VALUE_0", "value": "false"}]
    partial_git = [{"name": "GIT_CONFIG_COUNT", "value": "0"}]
    git_values = kagent_values(render(meta, [*workspace_args, "--set-json", "kagent.harness.env=" + json.dumps(custom_git), "--set-json", "kagent.harnesses[1].env=" + json.dumps(partial_git)]))
    for harness, want in [(git_values["harnesses"]["kagent"], custom_git), (git_values["harnesses"]["codex"], partial_git)]:
        if [entry for entry in harness["env"] if entry["name"].startswith("GIT_CONFIG_")] != want:
            fail("explicit GIT_CONFIG_* entries must replace every git default")
        if not any(entry["name"] == "GH_TOKEN" for entry in harness["env"]):
            fail("explicit git configuration must keep the forge CLI defaults")
    http_providers = yaml.safe_load(pathlib.Path("tests/fixtures/workspaces-values.yaml").read_text())["workspace-manager"]["providers"]
    for provider in http_providers:
        if provider["kind"] == "gitlab":
            provider["values"]["url"] = "http://gitlab.example.com:8080"
    for harness in map_harnesses(kagent_values(render(meta, [*workspace_args, "--set-json", "workspace-manager.providers=" + json.dumps(http_providers)]))):
        environment = {entry["name"]: entry["value"] for entry in harness["env"]}
        if environment.get("GITLAB_HOST") != "gitlab.example.com:8080" or environment.get("GLAB_API_PROTOCOL") != "http":
            fail("an HTTP GitLab host must select glab's HTTP API protocol")
    email = "41898282+ci-agents[bot]@users.noreply.github.com"
    attributed = kagent_values(render(meta, [*workspace_args, "--set", f"git.trailers.coAuthorEmail={email}"]))
    for name, harness in named_map_harnesses(attributed):
        command = git_settings(harness)["hook.agent-trailers.command"]
        if f"Co-authored-by: {name} <{email}>" not in command or "Agent-Session: $s" not in command:
            fail(f"git.trailers.coAuthorEmail must reach Harness {name}'s commit-msg hook as the Co-authored-by email, named {name}")
    for bad in ['a"b@example.com', "a$(id)@example.com", "a b@example.com"]:
        refused = subprocess.run(["helm", "template", "t", meta, *workspace_args, "--skip-schema-validation", "--set", f"git.trailers.coAuthorEmail={bad}"], capture_output=True, text=True)
        if refused.returncode == 0 or "git.trailers.coAuthorEmail" not in refused.stderr:
            fail(f"git.trailers.coAuthorEmail {bad!r} must fail the render: the hook runs it in a shell")
    off = kagent_values(render(meta, [*workspace_args, "--set", "git.trailers.enabled=false", "--set", f"git.trailers.coAuthorEmail={email}"]))
    for harness in map_harnesses(off):
        if git_settings(harness) != {key: settings[key] for key in ("credential.helper", "safe.directory")}:
            fail(f"git.trailers.enabled false must leave only the credential helper and safe.directory, got {sorted(git_settings(harness))}")
    moved = subprocess.run(["helm", "template", "t", meta, *workspace_args, "--set", f"workspaces.coAuthorEmail={email}"], capture_output=True, text=True)
    if moved.returncode == 0 or "coAuthorEmail" not in moved.stderr:
        fail("the old workspaces.coAuthorEmail must fail the render")
    print("ok: workspace CLI configuration reaches every Harness of the map, git's in one variable that git reads back; explicit host, empty, git and sentinel values override defaults without duplicates; HTTP GitLab selects its API protocol; the commit-msg hook writes Agent-Session, and Co-authored-by with git.trailers.coAuthorEmail, which must be an email, naming the Harness; git.trailers.enabled false renders no hook; workspaces.coAuthorEmail is refused")

    am_on = ["--set", "components.agent-manager.enabled=true"]
    egress = yaml.safe_load(open(coding))["agent-manager"]["harness"]["egress"]
    am = release_values(render(meta, [*base, *am_on, "-f", coding]), "agent-manager")
    if am is None or am.get("harness", {}).get("egress") != egress:
        fail(f"agent-manager.harness.egress does not reach the agent-manager release unchanged:\n  got      {(am or {}).get('harness', {}).get('egress')}\n  expected {egress}")
    coding_harnesses = [e["name"] for e in entries if e.get("runtime", "claude") != "kagent"]
    if missing := [n for n in coding_harnesses if not egress.get(n)]:
        fail(f"the coding-agents values give the Harnesses {missing} no agent-manager.harness.egress entry")
    am = release_values(render(meta, [*base, *am_on]), "agent-manager")
    if am is None or "egress" in am.get("harness", {}):
        fail("an empty agent-manager.harness.egress reaches the agent-manager release")
    print(f"ok: agent-manager.harness.egress reaches the agent-manager release with an entry for every coding Harness ({', '.join(coding_harnesses)}); empty, none is forwarded")

    values = kagent_values(render(meta, [*base, "--set", f"kagent.harness.image={DIGEST}", "--set", "kagent.substrateWorkerPool.name=pool-b"]))
    if values["harnesses"]["kagent"].get("image") != DIGEST:
        fail(f"a set kagent.harness.image does not reach harnesses.kagent.image (got {values['harnesses']['kagent'].get('image')!r})")
    if values["substrateWorkerPool"].get("name") != "pool-b":
        fail("kagent.substrateWorkerPool.name does not follow an override")
    print("ok: an override kagent.harness.image reaches harnesses.kagent.image; the WorkerPool name follows an override")

    if kagent_values(render(meta, ["-f", f"{meta}/ci/ci-values.yaml", "--set", "ingress.parentRefs[0].name=x", "--set", "components.kagent.enabled=false", "--set", "components.substrate.enabled=false"])) is not None:
        fail("a kagent release renders while components.kagent is off")
    print("ok: no kagent release (and so no Harness) while components.kagent is off")
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    sys.exit(main(sys.argv[1], sys.argv[2]))
