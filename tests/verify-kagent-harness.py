#!/usr/bin/env python3
"""Assert the platform Harness is the kagent chart's since 4.8.0 (giantswarm/agent-platform#406)
and that the meta chart forwards its policy alone.

On kagent API v2 how an agent runs is a Harness (giantswarm/agent-platform#344,
bumblebee-plans#51 D5): a digest-pinned Go ADK runtime image, the environment
with no KAGENT_PROPAGATE_TOKEN (a Session reaches muster with its Actor's JWT), and the
Substrate policy (a WorkerPool, a snapshot location). An Agent names its Harness
by spec.harnessRef; the Harness has no admission selector. This test asserts:
  - the connectivity chart renders NO Harness and reads no kagent.harness key;
  - the meta chart forwards kagent.harness with create: true, the snapshot
    location, the env and the compaction policy — no image, no workerPoolRef
    (the chart's defaults: its stamped digest, the WorkerPool
    substrateWorkerPool.name) and no allowedAgentTemplates;
  - the env follows the kagent OTel exporters the way the controller's tenant
    header does: empty with both off; with an exporter on,
    OTEL_EXPORTER_OTLP_HEADERS (the tenant). Both exporters resolve off without
    the monitoring API (auto) or explicitly. The controller compiles every other
    telemetry setting into the actors from kagent.otel, whose export timeout
    (500 ms) is the cap of the Go ADK's flush before a turn's response
    (giantswarm/agent-platform#456);
  - the kagent release's values carry no null anywhere (a null is removed, not
    stored, by the merge patch of a HelmRelease that already exists, #418);
  - an override kagent.harness.image (a dev loop's locally built image, by
    digest) reaches the kagent release's harness.image verbatim;
  - kagent.substrateWorkerPool.name follows an override (the Harness's
    workerPoolRef defaults to it in the chart);
  - kagent.harnesses (a coding agent's claude, codex and omp Harnesses,
    ci/test-coding-agents-values.yaml) reaches the kagent release's harnesses
    unchanged, with no null, a codex entry and a BYO omp entry (its own image,
    command and displayName) beside the claude one; by default
    the release carries no further Harness (harnesses empty or absent) and
    the agent-manager release no harness.egress of the chart's own;
  - agent-manager.harness.egress reaches the agent-manager release with an
    entry for every coding Harness of kagent.harnesses: agent-manager refuses
    an agent on a coding Harness without one, and writes the entry's origins
    into the Agent's spec.egress, the only origins the Substrate egress gate
    lets it reach;
  - with workspaces, all git settings travel in one GIT_CONFIG_PARAMETERS that
    git itself reads back, and the chart's variables leave every Harness room
    below Substrate's 32 per actor, the ones kagent adds counted in: an Agent
    over the limit is not Ready and stays on its last revision
    (docs/cli-environment.md);
  - kagent off forwards nothing.

The rendered objects are the kagent chart's: verify-components-charts renders
the chart the range resolves to with these values, the coding-agents block
included, and asserts every Harness it emits against the pinned Harness CRD.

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
CONN_BASE = ["--set", "ingress.parentRefs[0].name=x", "--set", "components.kagent.enabled=true", "--set", "kagent.database.postgres.urlFile=/etc/kagent-db/uri"]
MONITORING_API = ["--api-versions", "monitoring.coreos.com/v1"]  # the observability platform: the auto knobs resolve on
ENV_HEADERS = {"name": "OTEL_EXPORTER_OTLP_HEADERS", "value": "X-Scope-OrgID=giantswarm"}
EXPORT_TIMEOUT = "500"  # kagent.otel.exporter.otlp.timeout, milliseconds (#456)

# Container.env in Substrate's ateapi.proto (maxItems); kagent refuses a runtime
# revision above it.
SUBSTRATE_MAX_ENV = 32
# What kagent 1.34 adds itself per runtime with telemetry on and one model key:
# identity, telemetry, egress trust, configuration. Count them again when
# components.kagent.versionRange selects a new line: the variables of an
# ActorTemplate less those of its Harness.
KAGENT_ENV = {"kagent": 25, "claude": 26, "codex": 23, "byo": 23}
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
        fail("the connectivity chart still renders a Harness; since 4.8.0 the kagent chart renders the platform Harness (kagent.harness.create)")
    reads = [str(p) for p in pathlib.Path(connectivity, "templates").rglob("*") if p.is_file() and re.search(r"\.Values\.kagent\.harness\b", p.read_text())]
    if reads:
        fail(f"the connectivity chart reads kagent.harness ({', '.join(reads)}); the key is the kagent chart's now")
    print("ok: the connectivity chart renders no Harness and reads no kagent.harness key")

    base = ["-f", f"{meta}/ci/ci-values.yaml", *CONN_BASE, "--set", f"kagent.harness.snapshotLocation={SNAPSHOT}"]
    values = kagent_values(render(meta, base))
    harness = values.get("harness")
    if not harness:
        fail("the meta chart forwards no kagent.harness block to the kagent release")
    # No --api-versions: the observability knobs resolve off (auto), so the env
    # carries no exporter entry — the shape of a lab or a cluster without the
    # observability platform.
    expected = {
        "create": True,
        "snapshotLocation": SNAPSHOT,
        "env": [],
        "compaction": {"tokenThreshold": 600000, "eventRetentionSize": 4},
    }
    if harness != expected:
        fail(f"the forwarded kagent.harness is not the GS policy alone:\n  got      {harness}\n  expected {expected}\n"
             "(no image by default — the chart's stamped digest is the Harness image; no workerPoolRef — the chart defaults it to "
             "substrateWorkerPool.name; no allowedAgentTemplates — an Agent names its Harness by spec.harnessRef; with both "
             "OTel exporters resolved off the env is empty, no KAGENT_PROPAGATE_TOKEN: a runtime never re-emits the caller's token, giantswarm/giantswarm#38993)")
    print("ok: the meta chart forwards the platform Harness policy — create, the snapshot location, an empty env "
          "(exporters off, no KAGENT_PROPAGATE_TOKEN), the compaction; no image, no workerPoolRef, no selector")

    # The actors' tenant header follows the exporters; the signals reach the
    # kagent chart resolved, in its SDK-spec shape.
    for label, args, want, signals in (
        ("both exporters on (auto, monitoring API served)", [*MONITORING_API], [ENV_HEADERS], (True, True)),
        ("traces on, logs off", [*MONITORING_API, "--set", "kagent.otel.logs.enabled=false"], [ENV_HEADERS], (True, False)),
        ("logs on alone (explicit, no monitoring API)", ["--set", "kagent.otel.logs.enabled=true"], [ENV_HEADERS], (False, True)),
        ("both off explicitly with the monitoring API served", [*MONITORING_API, "--set", "kagent.otel.traces.enabled=false", "--set", "kagent.otel.logs.enabled=false"], [], (False, False)),
    ):
        values = kagent_values(render(meta, [*base, *args]))
        got = values["harness"]["env"]
        if got != want:
            fail(f"Harness env with {label}:\n  got      {got}\n  expected {want}\n(OTEL_EXPORTER_OTLP_HEADERS travels with "
                 "either exporter)")
        otel = values.get("otel", {})
        resolved = (otel.get("traces", {}).get("enabled"), otel.get("logs", {}).get("enabled"))
        if resolved != signals:
            fail(f"kagent.otel traces/logs enabled with {label}: got {resolved}, expected {signals} (booleans: the kagent "
                 "chart renders OTEL_<SIGNAL>_EXPORTER from them with ternary, which takes any non-empty string as true)")
        timeout = otel.get("exporter", {}).get("otlp", {}).get("timeout")
        if timeout != EXPORT_TIMEOUT:
            fail(f"kagent.otel.exporter.otlp.timeout with {label}: got {timeout!r}, expected {EXPORT_TIMEOUT!r} (the flush cap — #456)")
    ctrl_env = kagent_values(render(meta, [*base, *MONITORING_API]))["controller"]["env"]
    if ENV_HEADERS not in ctrl_env:
        fail(f"the controller's tenant header is gone with the exporters on: {ctrl_env}")
    ctrl_env = kagent_values(render(meta, base))["controller"]["env"]
    if ENV_HEADERS in ctrl_env:
        fail(f"the controller's tenant header stays with both exporters off: {ctrl_env}")
    print("ok: the Harness env follows the exporters — the tenant header with either; kagent.otel reaches the chart with "
          f"resolved booleans and the {EXPORT_TIMEOUT} ms export timeout; the controller's header as before")

    # A null is removed, not stored, by the merge patch of a kagent HelmRelease
    # that already exists (#418), so whatever it was meant to delete comes back.
    if paths := nulls(values):
        fail(f"the kagent release's values carry a null at {', '.join(paths)}; a null is removed — not stored — by the merge patch "
             "of a HelmRelease that already exists, so whatever it was meant to delete comes back on that installation (#418)")
    print("ok: the kagent release's values carry no null")

    if values.get("harnesses"):
        fail(f"the kagent release carries harnesses {values['harnesses']} by default; an empty kagent.harnesses renders no further Harness")
    coding = f"{meta}/ci/test-coding-agents-values.yaml"
    entries = yaml.safe_load(open(coding))["kagent"]["harnesses"]
    values = kagent_values(render(meta, [*base, "-f", coding]))
    if values.get("harnesses") != entries:
        fail(f"kagent.harnesses does not reach the kagent release unchanged:\n  got      {values.get('harnesses')}\n  expected {entries}")
    if paths := nulls(values):
        fail(f"the kagent release's values carry a null at {', '.join(paths)} with kagent.harnesses set (#418)")
    runtimes = {e.get("runtime", "claude") for e in entries}
    if not {"claude", "codex", "byo"} <= runtimes:
        fail(f"{coding} carries the runtimes {sorted(runtimes)}; the coding-agents values render a codex entry and a BYO omp entry beside the claude one")
    if incomplete := [e["name"] for e in entries if e.get("runtime") == "byo" and not all(e.get(k) for k in ("image", "command", "displayName"))]:
        fail(f"{coding}: the BYO entries {incomplete} lack an image, a command or a displayName; the kagent chart requires all three on a BYO entry")
    print("ok: kagent.harnesses (claude, codex and a BYO omp) reaches the kagent release unchanged, with no null; by default the release carries no further Harness")

    workspace_args = [*base, "-f", "tests/fixtures/workspaces-values.yaml", "-f", coding]
    workspace_values = kagent_values(render(meta, workspace_args))
    harnesses = [workspace_values["harness"], *workspace_values["harnesses"]]
    required = {"GH_TOKEN", "GITLAB_TOKEN", "GLAB_IS_OAUTH2", "GITLAB_HOST", "GIT_CONFIG_PARAMETERS"}
    for harness in harnesses:
        environment = {entry["name"]: entry["value"] for entry in harness["env"]}
        if len(environment) != len(harness["env"]) or not required <= environment.keys():
            fail(f"workspace Harness {harness.get('name', 'kagent')} lacks distinct CLI literals")
        if environment["GLAB_IS_OAUTH2"] != "true" or environment["GITLAB_HOST"] != "gitlab.example.com:8443":
            fail("workspace glab requires OAuth mode and a declared host")
        if environment.get("GLAB_GIT_PROTOCOL") != "https":
            fail("workspace glab must clone through HTTPS")
        if list(git_environment(harness)) != ["GIT_CONFIG_PARAMETERS"]:
            fail(f"workspace git settings must share the one variable GIT_CONFIG_PARAMETERS, got {sorted(git_environment(harness))}")
        settings = git_settings(harness)
        if settings.keys() != {"credential.helper", "hook.agent-trailers.event", "hook.agent-trailers.command"}:
            fail(f"git reads {sorted(settings)} from a workspace Harness, expected the credential helper and the agent-trailers hook")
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
    providers = yaml.safe_load(pathlib.Path("tests/fixtures/workspaces-values.yaml").read_text())["workspace-manager"]["providers"]
    github_providers = [provider for provider in providers if provider["kind"] == "github"]
    github_values = kagent_values(render(meta, [*workspace_args, "--set-json", "workspace-manager.providers=" + json.dumps(github_providers)]))
    for harness in [github_values["harness"], *github_values["harnesses"]]:
        names = {entry["name"] for entry in harness["env"]}
        if "GH_TOKEN" not in names or names & {"GITLAB_TOKEN", "GITLAB_HOST", "GLAB_IS_OAUTH2", "GLAB_GIT_PROTOCOL", "GLAB_CHECK_UPDATE"}:
            fail("a GitHub-only installation must not spend its runtime environment on GitLab defaults")
    budget_values = kagent_values(render(meta, [*workspace_args, *MONITORING_API, "--set-json", "workspace-manager.providers=" + json.dumps(github_providers)]))
    room = []
    for harness in [{"runtime": "kagent", **budget_values["harness"]}, *budget_values["harnesses"]]:
        name, runtime = harness.get("name", "kagent"), harness.get("runtime", "claude")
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
    for harness in [gitlab_values["harness"], *gitlab_values["harnesses"]]:
        names = {entry["name"] for entry in harness["env"]}
        if "GH_TOKEN" in names or not {"GITLAB_TOKEN", "GITLAB_HOST", "GLAB_IS_OAUTH2", "GLAB_GIT_PROTOCOL", "GLAB_CHECK_UPDATE"} <= names:
            fail("a GitLab-only installation must receive its CLI defaults without GitHub defaults")
    explicit = [{"name": "GH_TOKEN", "value": ""}, {"name": "GITLAB_HOST", "value": "gitlab.example.com:8443"}, {"name": "SENTINEL", "value": "a=b"}]
    overrides = ["--set-json", "kagent.harness.env=" + json.dumps(explicit), "--set-json", "kagent.harnesses[0].env=" + json.dumps(explicit)]
    overridden = kagent_values(render(meta, [*workspace_args, *overrides]))
    for harness in [overridden["harness"], overridden["harnesses"][0]]:
        environment = {entry["name"]: entry["value"] for entry in harness["env"]}
        if len(environment) != len(harness["env"]) or any(environment.get(entry["name"]) != entry["value"] for entry in explicit):
            fail("explicit Harness literals, including empty values, must override CLI defaults")
    providers = yaml.safe_load(pathlib.Path("tests/fixtures/workspaces-values.yaml").read_text())["workspace-manager"]["providers"]
    providers.append({"name": "gitlab-other", "kind": "gitlab", "values": {"url": "https://other.example.com", "token": {"name": "other-token", "key": "token"}}})
    multiple = [*workspace_args, "--set-json", "workspace-manager.providers=" + json.dumps(providers)]
    refused = subprocess.run(["helm", "template", "t", meta, *multiple], capture_output=True, text=True)
    if refused.returncode == 0 or "explicit GITLAB_HOST" not in refused.stderr:
        fail("multiple GitLab hosts must require explicit Harness host selection")
    selected = [*multiple, *overrides, "--set-json", "kagent.harnesses[1].env=" + json.dumps(explicit), "--set-json", "kagent.harnesses[2].env=" + json.dumps(explicit)]
    selected_values = kagent_values(render(meta, selected))
    for harness in [selected_values["harness"], *selected_values["harnesses"]]:
        if not any(entry == {"name": "GITLAB_HOST", "value": "gitlab.example.com:8443"} for entry in harness["env"]):
            fail("explicit GitLab host selection did not reach every Harness")
    for harness in [workspace_values["harness"], *workspace_values["harnesses"]]:
        if any(entry["name"] == "GLAB_API_PROTOCOL" for entry in harness["env"]):
            fail("an HTTPS GitLab host must keep glab's default API protocol")
    custom_git = [{"name": "GIT_CONFIG_COUNT", "value": "1"}, {"name": "GIT_CONFIG_KEY_0", "value": "core.autocrlf"}, {"name": "GIT_CONFIG_VALUE_0", "value": "false"}]
    partial_git = [{"name": "GIT_CONFIG_COUNT", "value": "0"}]
    git_values = kagent_values(render(meta, [*workspace_args, "--set-json", "kagent.harness.env=" + json.dumps(custom_git), "--set-json", "kagent.harnesses[0].env=" + json.dumps(partial_git)]))
    for harness, expected in [(git_values["harness"], custom_git), (git_values["harnesses"][0], partial_git)]:
        git_entries = [entry for entry in harness["env"] if entry["name"].startswith("GIT_CONFIG_")]
        if git_entries != expected:
            fail("explicit GIT_CONFIG_* entries must replace every git default")
        if not any(entry["name"] == "GH_TOKEN" for entry in harness["env"]):
            fail("explicit git configuration must keep the forge CLI defaults")
    http_providers = yaml.safe_load(pathlib.Path("tests/fixtures/workspaces-values.yaml").read_text())["workspace-manager"]["providers"]
    for provider in http_providers:
        if provider["kind"] == "gitlab":
            provider["values"]["url"] = "http://gitlab.example.com:8080"
    http_values = kagent_values(render(meta, [*workspace_args, "--set-json", "workspace-manager.providers=" + json.dumps(http_providers)]))
    for harness in [http_values["harness"], *http_values["harnesses"]]:
        environment = {entry["name"]: entry["value"] for entry in harness["env"]}
        if environment.get("GITLAB_HOST") != "gitlab.example.com:8080" or environment.get("GLAB_API_PROTOCOL") != "http":
            fail("an HTTP GitLab host must select glab's HTTP API protocol")
    email = "41898282+ci-agents[bot]@users.noreply.github.com"
    attributed = kagent_values(render(meta, [*workspace_args, "--set", f"git.trailers.coAuthorEmail={email}"]))
    for harness in [attributed["harness"], *attributed["harnesses"]]:
        command = git_settings(harness)["hook.agent-trailers.command"]
        name = harness.get("name", "kagent")
        if f"Co-authored-by: {name} <{email}>" not in command or "Agent-Session: $s" not in command:
            fail(f"git.trailers.coAuthorEmail must reach Harness {name}'s commit-msg hook as the Co-authored-by email, named {name}")
    for bad in ['a"b@example.com', "a$(id)@example.com", "a b@example.com"]:
        refused = subprocess.run(["helm", "template", "t", meta, *workspace_args, "--skip-schema-validation", "--set", f"git.trailers.coAuthorEmail={bad}"], capture_output=True, text=True)
        if refused.returncode == 0 or "git.trailers.coAuthorEmail" not in refused.stderr:
            fail(f"git.trailers.coAuthorEmail {bad!r} must fail the render: the hook runs it in a shell")
    off = kagent_values(render(meta, [*workspace_args, "--set", "git.trailers.enabled=false", "--set", f"git.trailers.coAuthorEmail={email}"]))
    for harness in [off["harness"], *off["harnesses"]]:
        if git_settings(harness) != {"credential.helper": settings["credential.helper"]}:
            fail(f"git.trailers.enabled false must leave only the credential helper, got {sorted(git_settings(harness))}")
    moved = subprocess.run(["helm", "template", "t", meta, *workspace_args, "--set", f"workspaces.coAuthorEmail={email}"], capture_output=True, text=True)
    if moved.returncode == 0 or "coAuthorEmail" not in moved.stderr:
        fail("the old workspaces.coAuthorEmail must fail the render")
    print("ok: workspace CLI configuration reaches all four Harnesses, git's in one variable that git reads back; explicit host, empty, git and sentinel values override defaults without duplicates; HTTP GitLab selects its API protocol; the commit-msg hook writes Agent-Session, and Co-authored-by with git.trailers.coAuthorEmail, which must be an email, naming the Harness; git.trailers.enabled false renders no hook; workspaces.coAuthorEmail is refused")

    am_on = ["--set", "components.agent-manager.enabled=true"]
    egress = yaml.safe_load(open(coding))["agent-manager"]["harness"]["egress"]
    am = release_values(render(meta, [*base, *am_on, "-f", coding]), "agent-manager")
    if am is None or am.get("harness", {}).get("egress") != egress:
        fail(f"agent-manager.harness.egress does not reach the agent-manager release unchanged:\n  got      {(am or {}).get('harness', {}).get('egress')}\n  expected {egress}")
    coding_harnesses = [e["name"] for e in entries if e.get("runtime", "claude") != "kagent"]
    if missing := [n for n in coding_harnesses if not egress.get(n)]:
        fail(f"the coding-agents values give the Harnesses {missing} no agent-manager.harness.egress entry; agent-manager refuses an agent on a coding Harness without one")
    am = release_values(render(meta, [*base, *am_on]), "agent-manager")
    if am is None or "egress" in am.get("harness", {}):
        fail("an empty agent-manager.harness.egress reaches the agent-manager release; unset, the agent-manager chart's own list applies")
    print(f"ok: agent-manager.harness.egress reaches the agent-manager release with an entry for every coding Harness ({', '.join(coding_harnesses)}); empty, none is forwarded")

    values = kagent_values(render(meta, [*base, "--set", f"kagent.harness.image={DIGEST}", "--set", "kagent.substrateWorkerPool.name=pool-b"]))
    if values["harness"].get("image") != DIGEST:
        fail(f"a set kagent.harness.image does not reach the kagent release's harness.image (got {values['harness'].get('image')!r})")
    if values["substrateWorkerPool"].get("name") != "pool-b":
        fail("kagent.substrateWorkerPool.name does not follow an override (the Harness's workerPoolRef defaults to it in the chart)")
    print("ok: an override kagent.harness.image reaches the kagent release verbatim; the WorkerPool name follows an override")

    if kagent_values(render(meta, ["-f", f"{meta}/ci/ci-values.yaml", "--set", "ingress.parentRefs[0].name=x", "--set", "components.kagent.enabled=false"])) is not None:
        fail("a kagent release renders while components.kagent is off")
    print("ok: no kagent release (and so no Harness) while components.kagent is off")
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    sys.exit(main(sys.argv[1], sys.argv[2]))
