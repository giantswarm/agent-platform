#!/usr/bin/env python3
"""Assert the default agent the meta chart ships (giantswarm/giantswarm#38970).

- components.default-agent renders one HelmRelease of the agent chart,
  named default-agent, into the kagent component's namespace,
  labelled managed-by agent-platform and default "true" (the HelmRelease and
  the Agent), only
  while it, kagent, muster and agent-manager are on, after kagent alone (a
  failed agent-manager or skill-manager never holds it); its range is
  agent-manager's agentChart.semver; its values are
  agents/default-agent/values.yaml with the derived muster.url, iconUrl,
  displayName and description (defaultAgent; the display name also in the
  system message), toolset, labels and modelConfig.name. The range is the
  4.x line, the agent chart that renders the Agent of kagent 2. While
  agent-platform.agentManager.agentChartV4Floor is unset (the agent-manager for
  kagent 2 is not released, so the chart refuses the line) the renders run on
  a copy of the chart with that floor at the floor of
  components.agent-manager.versionRange.
- The model: defaultAgent.modelConfig as modelConfig.name; unset,
  modelConfig.name "" (no follow label), and agent-manager gets
  defaultAgentModel.agent default-agent from
  agent-platform.agentManager.skillManagerFloor on, so it fills the empty name
  once with the installation's default model. No Helm lookup. components.default-agent.labels add
  to managed-by and default on the Agent, never drop them.
- The working tree and a pre-release carry no skills; stamped by
  hack/stamp-release-commit.sh, the packaged chart pins every skill of skills/
  to that commit (the tag pipeline's step, simulated on a copy); a release
  packaged unstamped fails its render. skills.platformSource.ref (a full
  commit id, nothing else) pins the default agent's skills and the platform
  source to it, on a release and a pre-release alike.
- components.skill-manager follows agent-manager (its own switch wins), one
  release from the catalog's skill-manager chart in the platform's namespace,
  after muster, with nothing after it; the connectivity release gets its
  roster entry and MCP backend entry only while it is on, and agent-manager's
  egress policy reaches it.
- skillManager.sources feeds skill-manager.sources and
  backstage.skillsRepositories: the platform's source first (the portal: only
  from its object-form floor), at v<version> on a published release, at the
  h<sha> commit on a dev build, without a ref otherwise, off with skills.platformSource.enabled=false;
  backstage.skillsRepositories replaces skillManager.sources for the portal;
  one entry per url + ref + path; an entry for the platform's repository fails
  the render; an own skill-manager.sources fails. The schema takes URLs and
  objects.
- agent-manager gets skillManager.url (the skill-manager's Service) and no
  skill sources from agent-platform.agentManager.skillManagerFloor on, with
  the skill-manager on; else skills.repositories as URLs, no platform source,
  replaced by its own deprecated list. From the same floor agent-manager gets
  installation (backstage.installationName), which get_info reports for the
  default agent's start links. The deprecated list fails the render while
  agent-manager pins through the skill-manager.
- The connectivity chart wires the portal's meta agents to it while it is on.

usage: verify-default-agent.py <meta chart dir> <connectivity chart dir>
"""
import atexit
import json
import os
import re
import pathlib
import shutil
import subprocess
import sys
import tempfile

import yaml

META, CONN = sys.argv[1], sys.argv[2]
HELM = os.environ.get("HELM") or "helm"
ROOT = pathlib.Path(__file__).resolve().parent.parent
NAME = "default-agent"
LABEL = {"agent-platform.giantswarm.io/managed-by": "agent-platform", "agent-platform.giantswarm.io/default": "true"}
# The agent chart line that renders the Agent of kagent 2.
AGENT_CHART_LINE = ">=4.0.0 <5.0.0"
PLATFORM = "https://github.com/giantswarm/agent-platform"
SHA = "0123456789abcdef0123456789abcdef01234567"
BASE = [
    "--namespace", "agent-platform",
    "--set", "global.domain=example.com",
    "--set", "global.identity.issuerUrl=https://dex.example.com",
    "--set", "global.identity.clientId=agent-platform",
    "--set", "global.identity.existingSecret=agent-platform-idp",
    "--set", "global.gatewayApi.parentRefs[0].name=giantswarm-default",
    "--set", "model-manager.ollama.endpoint=http://ollama.example.com:11434",
    "--set", "kagent.harness.snapshotLocation=s3://ci-agent-snapshots/agents",
    "--set", "kagent.database.postgres.readWriteConnectionStringSecretRef.name=kagent-db", "--set", "substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-db",
    "--set", "postgres.enabled=true",
]
ON = ["--set", "components.kagent.enabled=true", "--set", "components.agent-manager.enabled=true"]
FLOORS = ["--set", "components.agent-manager.versionRange=>=5.99.0 <6.0.0-0", "--set", "components.backstage.versionRange=>=3.99.0 <4.0.0"]
# Below agent-platform.backstage.skillManagerFloor: the portal still gets its own list.
LIST_FLOORS = ["--set", "components.agent-manager.versionRange=>=5.99.0 <6.0.0-0", "--set", "components.backstage.versionRange=>=3.31.0 <3.36.0"]
# Below agent-platform.agentManager.skillManagerFloor: on the 4.x line every
# such agent-manager is below agent-platform.agentManager.agentChartV4Floor too, so
# the render is refused and the paths below that floor are gone.
BELOW = ["--set", "components.agent-manager.versionRange=>=2.23.0 <3.0.0"]
SM_OFF = ["--set", "components.skill-manager.enabled=false"]
SM_URL = "http://skill-manager.agent-platform.svc.cluster.local:8080"
PORTAL = ["--set", "components.backstage.enabled=true"]
# A portal below agent-platform.backstage.skillSourcesFloor (the default range is above it).
PORTAL_BELOW = ["--set", "components.backstage.versionRange=>=3.30.0 <3.31.0"]


def fail(msg: str) -> None:
    print(f"FAIL: {msg}", file=sys.stderr)
    sys.exit(1)


def run(chart: str, *args: str) -> subprocess.CompletedProcess:
    return subprocess.run([HELM, "template", "ap", chart, *BASE, *args], capture_output=True, text=True)


def render(chart: str, *args: str) -> list[dict]:
    r = run(chart, *args)
    if r.returncode != 0:
        fail(f"render of {chart} {' '.join(args)} failed:\n{r.stderr}")
    return [d for d in yaml.safe_load_all(r.stdout) if d]


def refused(chart: str, needle: str, *args: str) -> None:
    r = run(chart, *args)
    if r.returncode == 0 or needle not in r.stderr:
        fail(f"render of {chart} {' '.join(args)} is not refused with {needle!r}:\n{r.stderr}")


def find(docs: list[dict], kind: str, name: str) -> dict | None:
    return next((d for d in docs if d["kind"] == kind and d["metadata"]["name"] == name), None)


def repos(docs: list[dict]) -> tuple[list, list]:
    """The skill-manager's sources and the portal's skillsRepositories."""
    sm = find(docs, "HelmRelease", "skill-manager")["spec"]["values"]["sources"]
    conn = find(docs, "HelmRelease", "agent-platform-connectivity")["spec"]["values"]["backstage"]["skillsRepositories"]
    return sm, conn


def am_skills(docs: list[dict]) -> tuple[list, dict | None]:
    """agent-manager's skills.repositories and skillManager."""
    v = find(docs, "HelmRelease", "agent-manager")["spec"]["values"]
    return v["skills"]["repositories"], v.get("skillManager")


def package(tmp: str, version: str, stamp: bool) -> str:
    """A copy of the chart, stamped or not, packaged at a version (appVersion
    the same, as the pipeline packages it)."""
    chart = f"{tmp}/{version}/agent-platform"
    shutil.copytree(META, chart)
    if stamp:
        r = subprocess.run([str(ROOT / "hack/stamp-release-commit.sh"), SHA, chart], capture_output=True, text=True)
        if r.returncode != 0:
            fail(f"hack/stamp-release-commit.sh failed:\n{r.stderr}")
    p = subprocess.run([HELM, "package", chart, "--version", version, "--app-version", version, "-d", f"{tmp}/{version}"], capture_output=True, text=True)
    if p.returncode != 0:
        fail(f"helm package {version} failed:\n{p.stderr}")
    return f"{tmp}/{version}/agent-platform-{version}.tgz"


values = yaml.safe_load(open(f"{META}/values.yaml"))
_floor_def = re.compile(r'(\{\{- define "agent-platform\.agentManager\.agentChartV4Floor" -\}\})([^{]*)(\{\{- end -\}\})')
_helpers = (pathlib.Path(META) / "templates/_helpers.tpl").read_text()
_m = _floor_def.search(_helpers)
if not _m:
    fail("agent-platform.agentManager.agentChartV4Floor: no one-line define")
elif not _m.group(2):
    _tmp = tempfile.mkdtemp()
    atexit.register(shutil.rmtree, _tmp, True)
    _copy = f"{_tmp}/agent-platform"
    shutil.copytree(META, _copy)
    _am_floor = values["components"]["agent-manager"]["versionRange"].split()[0].lstrip(">=")
    (pathlib.Path(_copy) / "templates/_helpers.tpl").write_text(_floor_def.sub(lambda m: m.group(1) + _am_floor + m.group(3), _helpers, count=1))
    META = _copy
semver = values["agent-manager"]["agentChart"]["semver"]
if values["components"][NAME]["versionRange"] != semver:
    fail(f"components.{NAME}.versionRange {values['components'][NAME]['versionRange']!r} is not agent-manager.agentChart.semver {semver!r}: the default agent runs the agent chart line agent-manager composes")
if semver != AGENT_CHART_LINE:
    fail(f"agent-manager.agentChart.semver {semver!r}: want {AGENT_CHART_LINE!r}, the line that renders the Agent of kagent 2")
helpers = (pathlib.Path(META) / "templates/_helpers.tpl").read_text()
derived = helpers[helpers.index('{{- define "agent-platform.defaultAgent.derived" -}}'):]
derived = derived[:derived.index("\n{{/*")]
if "lookup" in derived or 'define "agent-platform.defaultAgent.modelConfig"' in helpers:
    fail("the default agent's model is looked up at render: agent-manager fills the empty modelConfig.name once")
skills = sorted(p.parent.name for p in (ROOT / "skills").glob("*/SKILL.md"))
installation = values["skillManager"]["sources"]

# Off with kagent, muster, agent-manager or its own switch off.
for what, args in {"kagent off (the default)": ["--set", "components.agent-manager.enabled=true"],
                   "agent-manager off (the default)": ["--set", "components.kagent.enabled=true"],
                   "its switch off": [*ON, "--set", f"components.{NAME}.enabled=false"],
                   "muster off": [*ON, "--set", "components.muster.enabled=false"]}.items():
    docs = render(META, *args)
    if find(docs, "HelmRelease", NAME):
        fail(f"{what}: the {NAME} HelmRelease renders")
    conn = find(docs, "HelmRelease", "agent-platform-connectivity")
    if conn and NAME in conn["spec"]["values"]["components"]:
        fail(f"{what}: the roster forwards {NAME} to the connectivity release (gatedRoster)")
print("ok: no default agent without kagent, muster, agent-manager or its switch")

docs = render(META, *ON, "--set", "dicebear.route.hostnames[0]=avatars.example.org")
hr, oci = find(docs, "HelmRelease", NAME), find(docs, "OCIRepository", NAME)
if not hr or not oci:
    fail(f"{NAME}: no HelmRelease/OCIRepository with kagent, muster and agent-manager on")
spec, v = hr["spec"], hr["spec"]["values"]
checks = {
    "releaseName": (spec["releaseName"], NAME),
    "install/upgrade disableWait": ((spec["install"].get("disableWait"), spec["upgrade"].get("disableWait")), (True, True)),
    "targetNamespace": (spec["targetNamespace"], "kagent"),
    "HelmRelease labels": ({k: hr["metadata"]["labels"].get(k) for k in LABEL}, LABEL),
    "Agent labels (no follow label)": (v.get("labels"), LABEL),
    "chart": (oci["spec"]["url"], "oci://gsoci.azurecr.io/charts/giantswarm/agent"),
    "range": (oci["spec"]["ref"]["semver"], semver),
    "dependsOn (kagent alone)": (sorted(d["name"] for d in spec["dependsOn"]), ["kagent"]),
    "displayName (defaultAgent.displayName's default)": (v["agent"]["displayName"], "General Assistant"),
    "systemMessage names the display name": (v["agent"]["systemMessage"].startswith("Your name is General Assistant. You are the default agent"), True),
    "iconUrl (the route's hostname)": (v["agent"]["iconUrl"], f"https://avatars.example.org/v1/{NAME}.png"),
    "toolset": (v["toolset"], ["preset:full"]),
    "systemMessage carries no installation name": ("this installation is" in v["agent"]["systemMessage"], False),
    "muster.url": (v["muster"]["url"], "http://muster.agent-platform.svc.cluster.local:8090/mcp"),
    "modelConfig (unset: none, agent-manager sets it)": (v.get("modelConfig"), {"name": ""}),
    "no kagent block (the chart major picks the Agent's shape)": ("kagent" in v, False),
    "skills (the working tree is unstamped)": (v["skills"], []),
    "no global": ("global" in v, False),
}
for what, (got, want) in checks.items():
    if got != want:
        fail(f"{NAME}: {what} is {got!r}, want {want!r}")
v = find(render(META, *ON), "HelmRelease", NAME)["spec"]["values"]
if v["agent"].get("iconUrl") != f"https://avatars.example.com/v1/{NAME}.png":
    fail(f"{NAME}: without a route hostname the avatar is not on avatars.<global.domain>: {v['agent']!r}")
v = find(render(META, *ON, "--set", "components.dicebear.enabled=false", "--set", "defaultAgent.modelConfig=claude-opus"), "HelmRelease", NAME)["spec"]["values"]
if v.get("modelConfig") != {"name": "claude-opus"} or v.get("labels") != LABEL or "iconUrl" in v["agent"]:
    fail(f"{NAME}: defaultAgent.modelConfig is not its modelConfig.name with labels beyond managed-by/default, or an iconUrl renders without DiceBear: {v.get('modelConfig')!r}, {v.get('labels')!r}, {v['agent']!r}")
for settings, expected in (
    (["--set", "default.model.name=platform-model"], "platform-model"),
    (["--set", "default.model.name=platform-model", "--set", "default.agent.modelName=assistant-model"], "assistant-model"),
    (["--set", "default.model.name=platform-model", "--set", "defaultAgent.modelConfig=legacy-model"], "legacy-model"),
):
    agent_values = find(render(META, *ON, *settings), "HelmRelease", NAME)["spec"]["values"]
    if agent_values["modelConfig"] != {"name": expected}:
        fail(f"{NAME}: {settings!r} yielded {agent_values['modelConfig']!r}, expected {expected}")
refused(
    META, "default.agent.modelName conflicts", *ON,
    "--set", "default.agent.modelName=assistant-model", "--set", "defaultAgent.modelConfig=legacy-model",
)
MODEL = [
    "--set", "default.model.name=assistant-model",
    "--set", "models.assistant-model.provider=OpenAI",
    "--set", "models.assistant-model.model=example-model",
    "--set", "models.assistant-model.apiKeySecret=external-credentials",
]
docs = render(META, *ON, *MODEL)
kagent_release = find(docs, "HelmRelease", "kagent")
assistant_release = find(docs, "HelmRelease", NAME)
models = [obj for obj in kagent_release["spec"]["values"]["extraObjects"] if obj.get("kind") == "ModelConfig"]
if models != [{
    "apiVersion": "api.kagent.dev/v1alpha3",
    "kind": "ModelConfig",
    "metadata": {
        "name": "assistant-model",
        "namespace": "kagent",
        "labels": {"app.kubernetes.io/managed-by": "Helm"},
        "annotations": {"agent-platform.giantswarm.io/is-default-model-config": "true"},
    },
    "spec": {"provider": "OpenAI", "model": "example-model", "apiKeySecret": "external-credentials"},
}]:
    fail(f"kagent: unexpected bundled models {models!r}")
if assistant_release["spec"]["values"]["modelConfig"] != {"name": "assistant-model"}:
    fail(f"{NAME}: does not reference the bundled platform default")
if "kagent" not in [dep["name"] for dep in assistant_release["spec"]["dependsOn"]]:
    fail(f"{NAME}: the assistant must depend on the kagent release that installs its model")
refused(META, "models requires the kagent component", *MODEL)
refused(META, "models.assistant-model.provider is required", *ON, "--set", "models.assistant-model.model=example")
v = find(render(META, *ON, "--set", f"components.{NAME}.labels.team=x", "--set-string", f"components.{NAME}.labels.agent-platform\\.giantswarm\\.io/default=false",
                "--set", f"components.{NAME}.labels.agent-platform\\.giantswarm\\.io/managed-by=me"), "HelmRelease", NAME)["spec"]["values"]
if v.get("labels") != {**LABEL, "team": "x"}:
    fail(f"{NAME}: components.{NAME}.labels drop or change managed-by/default on the Agent, or add nothing: {v.get('labels')!r}")
# agent-manager fills the default agent's empty model once, from the release that takes the key.
refused(META, "admits a release below", *ON, *BELOW)
for what, args, want in (("the default floor", [*ON], {"agent": NAME}),
                         ("from the floor", [*ON, *FLOORS], {"agent": NAME}),
                         ("the default agent off", [*ON, *FLOORS, "--set", f"components.{NAME}.enabled=false"], None)):
    got = find(render(META, *args), "HelmRelease", "agent-manager")["spec"]["values"].get("defaultAgentModel")
    if got != want:
        fail(f"agent-manager, {what}: defaultAgentModel {got!r}, want {want!r}")
v = find(render(META, *ON, "--set", "defaultAgent.displayName=Swarmy", "--set", "defaultAgent.description=Ask me."), "HelmRelease", NAME)["spec"]["values"]
if (v["agent"]["displayName"], v["agent"]["description"]) != ("Swarmy", "Ask me.") or "[[" in v["agent"]["systemMessage"] or not v["agent"]["systemMessage"].startswith("Your name is Swarmy. "):
    fail(f"{NAME}: defaultAgent.displayName/description are not its agent.displayName/description and the system message's name: {v['agent']!r}")
refused(META, "displayName", *ON, "--set", "defaultAgent.displayName=")
# agent-manager reports the portal's installation name (get_info installation) from its floor on.
for what, args, want in (("the default floor", [*ON], "agent-platform"),
                         ("from the floor", [*ON, *FLOORS], "agent-platform"),
                         ("backstage.installationName=lab", [*ON, *FLOORS, "--set", "backstage.installationName=lab"], "lab")):
    got = find(render(META, *args), "HelmRelease", "agent-manager")["spec"]["values"].get("installation")
    if got != want:
        fail(f"agent-manager, {what}: installation {got!r}, want {want!r}")
# Slack's agent picker preselects the default agent (klausGateway.a2a.defaultAgent derived), an
# own value wins, and nothing is derived while the default agent is off.
KG = ["--set", "components.klaus-gateway.enabled=true"]
for what, args, want in (("derived", [*ON, *KG], "kagent/default-agent"),
                         ("kagent.namespaceOverride=agents", [*ON, *KG, "--set", "kagent.namespaceOverride=agents"], "agents/default-agent"),
                         ("an own value", [*ON, *KG, "--set", "klausGateway.a2a.defaultAgent=sre-agent"], "sre-agent"),
                         ("the default agent off", [*ON, *KG, "--set", "components.default-agent.enabled=false"], "")):
    got = find(render(META, *args), "HelmRelease", "klaus-gateway")["spec"]["values"]["a2a"].get("defaultAgent")
    if got != want:
        fail(f"klaus-gateway, {what}: a2a.defaultAgent {got!r}, want {want!r}")
hr = find(render(META, *ON, "--set", "kagent.namespaceOverride=agents"), "HelmRelease", NAME)
if hr["spec"]["targetNamespace"] != "agents":
    fail(f"{NAME}: targetNamespace {hr['spec']['targetNamespace']!r} does not follow kagent.namespaceOverride=agents")
print(f"ok: {NAME} renders the agent chart into the kagent namespace with the derived values, no skills unstamped; unpinned agent-manager fills its model once, no lookup")

# The release pipeline's stamp, on copies of the chart, packaged as the pipeline packages them.
with tempfile.TemporaryDirectory() as tmp:
    bad = subprocess.run([str(ROOT / "hack/stamp-release-commit.sh"), "v1.2.3", META], capture_output=True, text=True)
    if bad.returncode == 0:
        fail("hack/stamp-release-commit.sh accepts a tag in place of a commit id")
    release = package(tmp, "9.9.9", stamp=True)
    again = subprocess.run([str(ROOT / "hack/stamp-release-commit.sh"), SHA, f"{tmp}/9.9.9/agent-platform"], capture_output=True, text=True)
    if again.returncode == 0:
        fail("hack/stamp-release-commit.sh passes on a chart with nothing to stamp")
    docs = render(release, *ON, *LIST_FLOORS, *PORTAL)
    v = find(docs, "HelmRelease", NAME)["spec"]["values"]
    want = [{"name": s, "path": f"skills/{s}", "git": {"url": PLATFORM, "commit": SHA}} for s in skills]
    if sorted(v["skills"], key=lambda e: e["name"]) != want:
        fail(f"the stamped release's {NAME} skills are {v['skills']!r}, want every skill of skills/ at {SHA}: {want!r}")
    sm, conn = repos(docs)
    if sm[0] != {"url": PLATFORM, "ref": "v9.9.9", "path": "skills", "readOnly": True} or conn[0] != sm[0]:
        fail(f"release 9.9.9: the platform source is {sm[0]!r} (portal {conn[0]!r}), want it at ref v9.9.9")
    refused(package(tmp, "9.9.8", stamp=False), "[[ .SHA ]] placeholder", *ON)
    dev = package(tmp, "9.9.9-dev.1", stamp=False)
    docs = render(dev, *ON, *LIST_FLOORS, *PORTAL)
    if find(docs, "HelmRelease", NAME)["spec"]["values"]["skills"] != []:
        fail("a pre-release carries the unstamped skills")
    sm, _ = repos(docs)
    if sm[0] != {"url": PLATFORM, "path": "skills", "readOnly": True}:
        fail(f"a pre-release of no dev build shape: the platform source is {sm[0]!r}, want it without a ref (the default branch)")
    # A dev build (gitsemver 3) reads the platform source at the commit it was built from.
    sm, _ = repos(render(package(tmp, "9.9.9-r588f3d76t20261111120000ha6c12a3", stamp=False), *ON))
    if sm[0] != {"url": PLATFORM, "ref": "a6c12a3", "path": "skills", "readOnly": True}:
        fail(f"a dev build's platform source is {sm[0]!r}, want it at its h<sha> commit a6c12a3")
    # skills.platformSource.ref wins over both, on the source and the default agent's pins.
    REF = "fedcba9876543210fedcba9876543210fedcba98"
    for what, chart in (("release 9.9.9", release), ("dev build", dev)):
        docs = render(chart, *ON, "--set", f"skills.platformSource.ref={REF}")
        got = sorted(find(docs, "HelmRelease", NAME)["spec"]["values"]["skills"], key=lambda e: e["name"])
        want = [{"name": s, "path": f"skills/{s}", "git": {"url": PLATFORM, "commit": REF}} for s in skills]
        sm, _ = repos(docs)
        if got != want or sm[0] != {"url": PLATFORM, "ref": REF, "path": "skills", "readOnly": True}:
            fail(f"{what}, skills.platformSource.ref={REF}: {NAME} skills {got!r}, platform source {sm[0]!r}; want both at {REF}")
    for bad in ("main", "v1.2.3", "a6c12a3"):
        refused(META, "skills.platformSource.ref", *ON, "--set", f"skills.platformSource.ref={bad}")
print(f"ok: a stamped release pins the {len(skills)} skills of skills/ to its commit, an unstamped release fails, a pre-release carries none; a dev build reads its commit; skills.platformSource.ref pins both, a commit only")

# The skill-manager component: on with agent-manager, its own switch wins.
for what, args, want in (("agent-manager off (the default)", [], False), ("agent-manager on", ON, True),
                         ("its switch off", [*ON, *SM_OFF], False),
                         ("its switch on, agent-manager off", ["--set", "components.skill-manager.enabled=true"], True)):
    docs = render(META, *args)
    hr, oci = find(docs, "HelmRelease", "skill-manager"), find(docs, "OCIRepository", "skill-manager")
    conn = find(docs, "HelmRelease", "agent-platform-connectivity")["spec"]["values"]
    backend = conn["networkPolicy"].get("mcpBackends", {}).get("skill-manager")
    if bool(hr) != want or bool(oci) != want or ("skill-manager" in conn["components"]) != want or bool(backend) != want:
        fail(f"skill-manager, {what}: HelmRelease {bool(hr)}, OCIRepository {bool(oci)}, roster entry {'skill-manager' in conn['components']}, MCP backend {backend!r}; want {want} for each")
    if "skill-manager" in conn or set(conn.get("skillManager", {})) - {"route"}:
        fail(f"skill-manager, {what}: the skill-manager block or skillManager.sources reach the connectivity release, which takes skillManager.route alone")
docs = render(META, *ON)
hr, oci = find(docs, "HelmRelease", "skill-manager"), find(docs, "OCIRepository", "skill-manager")
v = hr["spec"]["values"]
checks = {
    "chart": (oci["spec"]["url"], "oci://gsoci.azurecr.io/charts/giantswarm/skill-manager"),
    "range": (oci["spec"]["ref"]["semver"], values["components"]["skill-manager"]["versionRange"]),
    "targetNamespace": (hr["spec"]["targetNamespace"], "agent-platform"),
    "dependsOn": ([d["name"] for d in hr["spec"]["dependsOn"]], ["muster"]),
    "agent-manager dependsOn (no skill-manager)": ([d["name"] for d in find(docs, "HelmRelease", "agent-manager")["spec"]["dependsOn"]], ["muster", "kagent"]),
    # muster signs in at its authorization server: the chart's own auth.
    "muster.mcpServer": (v["muster"]["mcpServer"], {"enabled": True}),
    "oauth.enabled": (v["oauth"]["enabled"], True),
    "MCP backend": (find(docs, "HelmRelease", "agent-platform-connectivity")["spec"]["values"]["networkPolicy"]["mcpBackends"]["skill-manager"],
                    # The metrics port, with the collectors admitted there.
                    {"namespace": "agent-platform", "ports": [8080, 9464], "metrics": True, "podSelector": {"app.kubernetes.io/name": "skill-manager"},
                     # Its login, for its identity-provider egress (verify-managers pins the issuer order).
                     "identityProvider": {"provider": "dex", "issuerUrl": "https://dex.example.com"}}),
}
for what, (got, want) in checks.items():
    if got != want:
        fail(f"skill-manager: {what} is {got!r}, want {want!r}")
refused(META, "skill-manager.sources", *ON, "--set", "skill-manager.sources[0]=https://github.com/acme/skills")
for flavor, extra in (("kubernetes", []), ("cilium", ["--api-versions", "cilium.io/v2"])):
    conn = find(render(META, *ON, *extra), "HelmRelease", "agent-platform-connectivity")["spec"]["values"]
    with tempfile.NamedTemporaryFile("w", suffix=".yaml") as f:
        yaml.safe_dump(conn, f)
        f.flush()
        kind = "CiliumNetworkPolicy" if flavor == "cilium" else "NetworkPolicy"
        cdocs = render(CONN, "-f", f.name, *extra)
        egress = find(cdocs, kind, "ap-agent-manager-egress") or find(cdocs, kind, "agent-platform-connectivity-agent-manager-egress")
        if not egress or "skill-manager" not in json.dumps(egress):
            fail(f"agent-manager's {flavor} egress policy does not reach the skill-manager: {egress and json.dumps(egress)[:300]!r}")
        ingress = next((d for d in cdocs if d["kind"] == kind and d["metadata"]["name"].endswith("mcp-backend-skill-manager")), None)
        if not ingress:
            fail(f"no {flavor} ingress policy for the skill-manager's MCP backend")
print("ok: skill-manager follows agent-manager, after muster, nothing waits for it, muster and agent-manager admitted to it")

# One skill source value: the skill-manager and the portal.
# The working tree is no published release (appVersion is not its version): no ref, as on a pre-release.
own = {"url": PLATFORM, "path": "skills", "readOnly": True}
sm, conn = repos(render(META, *ON, *PORTAL, *PORTAL_BELOW))
if sm != [own, *installation] or conn != installation:
    fail(f"below the portal's object-form floor: skill-manager {sm!r}, portal {conn!r}; want the platform source, then skillManager.sources, and the portal URLs only")
sm, conn = repos(render(META, *ON, *PORTAL, *LIST_FLOORS))
if sm != [own, *installation] or conn != [own, *installation]:
    fail(f"at the portal's object-form floor: skill-manager {sm!r}, portal {conn!r}; want the platform source, then skillManager.sources")
sm, conn = repos(render(META, *ON, *PORTAL, *LIST_FLOORS, "--set", "skills.platformSource.enabled=false"))
if sm != installation or conn != installation:
    fail(f"skills.platformSource.enabled=false: skill-manager {sm!r}, portal {conn!r}; want no platform source")
sm, conn = repos(render(META, *ON, *PORTAL, *LIST_FLOORS,
                       "--set", "skillManager.sources[0]=https://github.com/acme/skills",
                       "--set", "skillManager.sources[1].url=https://github.com/acme/skills.git",
                       "--set", "skillManager.sources[1].ref=v1",
                       "--set", "skillManager.sources[1].path=skills/",
                       "--set", "skillManager.sources[1].readOnly=true",
                       "--set", "skillManager.sources[2].url=https://github.com/acme/skills/",
                       "--set", "backstage.skillsRepositories[0]=https://github.com/acme/more.git",
                       "--set", "backstage.skillsRepositories[1]=https://github.com/acme/more/",
                       "--set", "backstage.skillsRepositories[2].url=https://github.com/acme/more",
                       "--set", "backstage.skillsRepositories[2].ref=main"))
if sm != [own, "https://github.com/acme/skills", {"url": "https://github.com/acme/skills.git", "ref": "v1", "path": "skills/", "readOnly": True}] \
        or conn != [own, "https://github.com/acme/more.git", {"url": "https://github.com/acme/more", "ref": "main"}]:
    fail(f"skillManager.sources and the portal's deprecated list: skill-manager {sm!r}, portal {conn!r}; want the entries as written, the portal's list replacing them, one entry per url + ref + path")
refused(META, "names the platform's own repository", *ON, "--set", f"skillManager.sources[0]={PLATFORM}.git")

# The portal through the skill-manager from agent-platform.backstage.skillManagerFloor on:
# no list of its own, GitHub egress kept for its skill pull requests.
def portal(docs: list[dict]) -> dict:
    return find(docs, "HelmRelease", "agent-platform-connectivity")["spec"]["values"]["backstage"]
p = portal(render(META, *ON, *PORTAL, *FLOORS))
if p.get("skillsRepositories") != [] or p.get("skillPullRequests") is not True:
    fail(f"at the portal's skill-manager floor: {p!r}; want skillsRepositories [] (over the connectivity default) and skillPullRequests: true")
p = portal(render(META, *ON, *PORTAL, *FLOORS, *SM_OFF))
if p.get("skillsRepositories") != [own, *installation] or "skillPullRequests" in p:
    fail(f"the skill-manager off: {p!r}; want the portal's own list")
refused(META, "the portal reads its skills from the skill-manager", *ON, *PORTAL, *FLOORS,
        "--set", "backstage.skillsRepositories[0]=https://github.com/acme/more")
docs = render(META, *ON, *PORTAL, *FLOORS, "--set", "backstage.skillPullRequests=true")
if "skillPullRequests" in find(docs, "HelmRelease", "backstage")["spec"].get("values", {}):
    fail("backstage.skillPullRequests reaches the backstage release, whose schema rejects it; add it to components.backstage.omitKeys")
print("ok: the portal reads skills from the skill-manager from its floor on, with no list of its own")
sm, _ = repos(render(META, *ON, "--set", "skills.platformSource.enabled=false", "--set", f"skillManager.sources[0].url={PLATFORM}", "--set", "skillManager.sources[0].path=skills"))
if sm != [{"url": PLATFORM, "path": "skills"}]:
    fail(f"with the platform source off an installation lists the repository itself: {sm!r}")

# agent-manager: through the skill-manager from its floor on, else the deprecated URL list.
objs = ["--set", "skillManager.sources[0].url=https://github.com/acme/skills", "--set", "skillManager.sources[0].ref=v1",
        "--set", "skillManager.sources[1].url=https://github.com/acme/skills", "--set", "skillManager.sources[1].path=x"]
for what, args in (("the skill-manager off", [*ON, *FLOORS, *SM_OFF, *objs]),):
    repositories, smv = am_skills(render(META, *args))
    if repositories != ["https://github.com/acme/skills"] or smv is not None:
        fail(f"agent-manager, {what}: skills.repositories {repositories!r}, skillManager {smv!r}; want skillManager.sources as URLs, once, no platform source, no skillManager")
for what, args in (("at the default floor", [*ON]), ("above the floor", [*ON, *FLOORS])):
    repositories, smv = am_skills(render(META, *args))
    if repositories != [] or smv != {"url": SM_URL}:
        fail(f"agent-manager {what}: skills.repositories {repositories!r}, skillManager {smv!r}; want none and {{'url': {SM_URL!r}}}")
_, smv = am_skills(render(META, *ON, *FLOORS, "--set", "skill-manager.fullnameOverride=skills", "--set", "skill-manager.service.port=9090",
                          "--set", "components.skill-manager.targetNamespace=skills"))
if smv != {"url": "http://skills.skills.svc.cluster.local:9090"}:
    fail(f"agent-manager's skillManager.url does not follow the skill-manager's name, port and namespace: {smv!r}")
refused(META, "move the list to skillManager.sources", *ON, *FLOORS, "--set", "agent-manager.skills.repositories[0]=https://github.com/acme/own")

# The skill-manager's callers and the platform's bearer for agent-manager's migrate run.
def sm_values(docs: list[dict]) -> dict:
    return find(docs, "HelmRelease", "skill-manager")["spec"]["values"]


CHART_PEERS = [{"podSelector": {"matchLabels": {"app.kubernetes.io/name": app}}} for app in ("muster", "agentgateway", "agent-manager")]


def ns_peers(*names: str) -> list[dict]:
    return [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": n}}} for n in names]


METRICS_RULE = {"from": [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "kube-system"}},
                           "podSelector": {"matchLabels": {"app.kubernetes.io/name": "alloy", "app.kubernetes.io/instance": "alloy-metrics"}}}],
                "ports": [{"port": "metrics", "protocol": "TCP"}]}


def http_rule(*peers: dict) -> dict:
    return {"from": [*CHART_PEERS, *peers], "ports": [{"port": "http", "protocol": "TCP"}]}


docs = render(META, *ON, *FLOORS, *PORTAL, "--set", "components.backstage.targetNamespace=portal")
v = sm_values(docs)
if v["networkPolicy"] != {"ingress": [http_rule(*ns_peers("portal")), METRICS_RULE]} or "serviceToken" in v:
    fail(f"skill-manager at agent-manager's floor: networkPolicy {v['networkPolicy']!r}, serviceToken {v.get('serviceToken')!r}; want the chart's rules with the portal's namespace on http, and no token")
own = [{"from": [{"podSelector": {"matchLabels": {"app": "gateway"}}}]}]
v = sm_values(render(META, *ON, *FLOORS, "--set-json", "skill-manager.networkPolicy.ingress=" + json.dumps(own)))
if v["networkPolicy"] != {"ingress": own}:
    fail(f"skill-manager's own networkPolicy.ingress is not kept as it is: {v['networkPolicy']!r}")
conn = find(docs, "HelmRelease", "agent-platform-connectivity")["spec"]["values"]
if "skillManager" in conn.get("agentManager", {}):
    fail(f"the connectivity release still gets agentManager.skillManager: {conn['agentManager']['skillManager']!r}")
with tempfile.NamedTemporaryFile("w", suffix=".yaml") as f:
    yaml.safe_dump(conn, f)
    f.flush()
    cdocs = render(CONN, "-f", f.name)
if any(d["kind"] == "Secret" and d["metadata"]["name"] == "skill-manager-service-token" for d in cdocs):
    fail("the connectivity release still renders the skill-manager's service token")
cron = next((d for d in cdocs if d["kind"] == "CronJob" and "migrate" in d["metadata"]["name"]), None)
env = cron["spec"]["jobTemplate"]["spec"]["template"]["spec"]["containers"][0]["env"] if cron else []
if any(e["name"] in ("AGENT_MANAGER_SKILL_MANAGER_URL", "SKILL_MANAGER_TOKEN") for e in env):
    fail(f"agent-manager's migrate run still calls the skill-manager: {env!r}")
print("ok: the skill-manager's ingress admits its callers' namespaces; agent-manager's migrate run does not call it and no service token renders")

# Its OAuth on helm-mcp-lib's layout, from the platform's login.
LOGIN = ["--set", "global.identity.issuerUrl=https://dex.example.io:32000", "--set", "global.identity.clientId=muster-client",
         "--set", "global.domain=example.io"]
v = sm_values(render(META, *ON, *FLOORS, *LOGIN))
want = {"enabled": True,
        "authorizationServer": {"openIDProvider": {"issuer": "https://dex.example.io:32000",
                                                   "client": {"id": "skill-manager", "secretKeyRef": {"name": "skill-manager-dex-client", "key": "dex-client-secret"}}}},
        "resourceServer": {"requireResourceAccessTokens": False, "trustedIssuers": [{"issuer": "https://dex.example.io:32000", "jwksURI": "https://dex.example.io:32000/keys", "audiences": ["muster-client"],
                                               "openIDProvider": True, "acceptedTypHeaders": ["", "JWT"], "allowPrivateIPJWKSHosts": ["dex.example.io"]}]}}
if v["oauth"] != want:
    fail(f"skill-manager's OAuth from muster's login is {v['oauth']!r}, want {want!r}")
v = sm_values(render(META, *ON, *FLOORS, *LOGIN, "--set", "skill-manager.oauth.authorizationServer.openIDProvider.client.id=own",
                     "--set-json", 'skill-manager.oauth.resourceServer.trustedIssuers=[{"issuer":"https://other.example.io"}]'))
if v["oauth"]["authorizationServer"]["openIDProvider"]["client"]["id"] != "own" or v["oauth"]["resourceServer"]["trustedIssuers"] != [{"issuer": "https://other.example.io"}]:
    fail(f"skill-manager's own client and trusted issuers are not kept: {v['oauth']!r}")
refused(META, "differs from global.identity.issuerUrl", *ON, *FLOORS, *LOGIN,
        "--set", "skill-manager.oauth.authorizationServer.openIDProvider.issuer=https://elsewhere.example.io")
refused(META, "global.domain is not set", *ON, *FLOORS, "--set", "global.domain=", "--set", "muster.muster.oauth.server.dex.issuerUrl=https://dex.example.io:32000")
print("ok: the skill-manager signs people in as its own Dex client and trusts the ID tokens of muster's client; its own keys are kept")

# Its authorization server on its own host, through the data plane.
docs = render(META, *ON, *FLOORS, *LOGIN)
conn = find(docs, "HelmRelease", "agent-platform-connectivity")["spec"]["values"]
route = {"hostname": "skill-manager.example.io", "namespace": "agent-platform", "service": "skill-manager", "port": 8080, "name": "skill-manager"}
if conn.get("skillManager") != {"route": route}:
    fail(f"the connectivity release's skillManager is {conn.get('skillManager')!r}, want the route {route!r}")
docs = render(META, *ON, *FLOORS, *LOGIN, "--set", "skill-manager.oauth.authorizationServer.issuer=https://sm.example.io:8443")
conn = find(docs, "HelmRelease", "agent-platform-connectivity")["spec"]["values"]
if conn.get("skillManager", {}).get("route", {}).get("hostname") != "sm.example.io":
    fail(f"the route's host does not follow the skill-manager's issuer without its port: {conn.get('skillManager')!r}")
for args in (["--set", "skill-manager.oauth.enabled=false"], ["--set", "skill-manager.oauth.authorizationServer.enabled=false"], SM_OFF):
    conn = find(render(META, *ON, *FLOORS, *LOGIN, *args), "HelmRelease", "agent-platform-connectivity")["spec"]["values"]
    if "skillManager" in conn:
        fail(f"skill-manager's route with {args}: {conn['skillManager']!r}, want none")
with tempfile.NamedTemporaryFile("w", suffix=".yaml") as f:
    yaml.safe_dump({"skillManager": {"route": route}, "global": {"domain": "example.io"}, "ingress": {"parentRefs": [{"name": "edge"}]}}, f)
    f.flush()
    cdocs = render(CONN, "-f", f.name)
inner, public = find(cdocs, "HTTPRoute", "ap-skill-manager"), find(cdocs, "HTTPRoute", "ap-skill-manager-public")
if find(cdocs, "HTTPRoute", "skill-manager"):
    fail("the connectivity chart uses the skill-manager release's HTTPRoute name")
if not inner or inner["spec"]["hostnames"] != ["skill-manager.example.io"] or inner["spec"]["rules"][0]["backendRefs"] != [{"name": "skill-manager", "port": 8080}]:
    fail(f"the data plane's route to the skill-manager is {inner!r}")
if not public or public["spec"]["parentRefs"] != [{"name": "edge"}] or public["spec"]["rules"][0]["backendRefs"] != [{"name": "agentgateway", "port": 8080}]:
    fail(f"the edge's route to the data plane for the skill-manager is {public!r}")
if find(cdocs, "ReferenceGrant", "ap-skill-manager"):
    fail("the skill-manager route in its Service namespace needs no ReferenceGrant")
with tempfile.NamedTemporaryFile("w", suffix=".yaml") as f:
    yaml.safe_dump({"skillManager": {"route": {**route, "namespace": "skills"}}}, f)
    f.flush()
    cross = render(CONN, "-f", f.name)
backend = find(cross, "HTTPRoute", "ap-skill-manager")["spec"]["rules"][0]["backendRefs"]
if backend != [{"name": "skill-manager", "namespace": "skills", "port": 8080}]:
    fail(f"the cross-namespace skill-manager route has backends {backend!r}")
grant = find(cross, "ReferenceGrant", "ap-skill-manager")
if not grant or grant["metadata"]["namespace"] != "skills" or grant["spec"] != {
    "from": [{"group": "gateway.networking.k8s.io", "kind": "HTTPRoute", "namespace": "agent-platform"}],
    "to": [{"group": "", "kind": "Service", "name": "skill-manager"}],
}:
    fail(f"the cross-namespace ReferenceGrant does not target only skill-manager: {grant!r}")
egress = find(cdocs, "NetworkPolicy", "agentgateway-dataplane") or next((d for d in cdocs if d["kind"] == "NetworkPolicy" and "dataplane" in d["metadata"]["name"]), None)
if egress and not any(r.get("to", [{}])[0].get("podSelector", {}).get("matchLabels") == {"app.kubernetes.io/name": "skill-manager"} for r in egress["spec"].get("egress", [])):
    fail("the data plane's NetworkPolicy does not reach the skill-manager")
print("ok: the skill-manager's authorization server is routed on its own host through the data plane, the data plane reaches it")

# Its storage on the platform Valkey as its own user, once the installation declares that user.
USER = ["--set", "valkey.valkey.auth.usersExistingSecret=valkey-credentials", "--set", "valkey.valkey.auth.aclUsers.skill-manager.passwordKey=skill-manager-password"]
docs = render(META, *ON, *FLOORS, *USER)
v = sm_values(docs)
want = {"type": "valkey", "valkey": {"address": "valkey:6379", "keyPrefix": "agent-platform:skill-manager:", "username": "skill-manager", "tls": False,
                                     "password": {"secretKeyRef": {"name": "valkey-credentials", "key": "skill-manager-password"}}}}
if v["oauth"].get("authorizationServer", {}).get("storage") != want:
    fail(f"skill-manager's storage with its Valkey user is {v['oauth'].get('authorizationServer', {}).get('storage')!r}, want {want!r}")
if {"to": [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "agent-platform"}}, "podSelector": {"matchLabels": {"app.kubernetes.io/name": "valkey"}}}],
        "ports": [{"port": 6379, "protocol": "TCP"}]} not in v["networkPolicy"].get("egress", []):
    fail(f"skill-manager's egress does not reach the Valkey: {v['networkPolicy'].get('egress')!r}")
valkey = find(docs, "HelmRelease", "valkey")["spec"]["values"]
user = valkey["valkey"]["auth"]["aclUsers"]["skill-manager"]
if user.get("passwordKey") != "skill-manager-password" or not user.get("permissions", "").startswith("resetchannels -@all ~agent-platform:skill-manager:* ") or "+@all" in user["permissions"]:
    fail(f"the Valkey's skill-manager user is {user!r}, want its passwordKey and only its prefix's keys")
if {"namespace": "", "matchLabels": {"app.kubernetes.io/name": "skill-manager"}} not in valkey["ciliumNetworkPolicy"]["ingress"]["clients"]:
    fail(f"the Valkey does not admit the skill-manager: {valkey['ciliumNetworkPolicy']['ingress']['clients']!r}")
v = sm_values(render(META, *ON, *FLOORS))
if "storage" in v["oauth"].get("authorizationServer", {}) or "egress" in v["networkPolicy"]:
    fail(f"skill-manager without a declared Valkey user gets storage or egress: {v['oauth']!r} {v['networkPolicy']!r}")
if "skill-manager" in find(render(META, *ON, *FLOORS), "HelmRelease", "valkey")["spec"]["values"]["valkey"]["auth"].get("aclUsers", {}):
    fail("the Valkey gets a skill-manager user the installation did not declare")
v = sm_values(render(META, *ON, *FLOORS, *USER, "--set", "skill-manager.oauth.authorizationServer.storage.type=memory"))
if v["oauth"]["authorizationServer"]["storage"] != {"type": "memory"}:
    fail(f"skill-manager's own storage type is not kept: {v['oauth']['authorizationServer']['storage']!r}")
refused(META, "passwordKey is required", *ON, *FLOORS, "--set", "valkey.valkey.auth.usersExistingSecret=valkey-credentials", "--set-json", "valkey.valkey.auth.aclUsers.skill-manager={}")
refused(META, "different namespaces", *ON, *FLOORS, *USER, "--set", "components.skill-manager.targetNamespace=skills")
dedicated = [
    "--set-string", "valkey.valkey.auth.aclUsers.skill-manager.permissions=resetchannels -@all",
    "--set-json", 'components.valkey.valuesFromRefs=[{"kind":"Secret","name":"skill-manager-valkey","valuesKey":"password","targetPath":"valkey.auth.aclUsers.skill-manager.password"}]',
]
docs = render(META, *ON, *FLOORS, *dedicated)
valkey = find(docs, "HelmRelease", "valkey")["spec"]
if valkey["values"]["valkey"]["auth"]["aclUsers"]["skill-manager"]["permissions"] != user["permissions"]:
    fail("the skill-manager's dedicated password changes its Valkey permissions")
secret_ref = sm_values(docs)["oauth"]["authorizationServer"]["storage"]["valkey"]["password"]["secretKeyRef"]
if secret_ref != {"name": "skill-manager-valkey", "key": "password"}:
    fail(f"the skill-manager's dedicated password reference is {secret_ref!r}")
print("ok: with its Valkey user declared, the skill-manager keeps its OAuth state on the platform Valkey under its own prefix, as its own ACL user")

model_user = [
    "--set", "components.model-manager.enabled=true",
    "--set", "valkey.valkey.auth.usersExistingSecret=valkey-credentials",
    "--set", "valkey.valkey.auth.aclUsers.model-manager.passwordKey=model-manager-password",
]
docs = render(META, *ON, *FLOORS, *model_user)
model = find(docs, "HelmRelease", "model-manager")["spec"]["values"]
want_storage = {"type": "valkey", "valkey": {
    "address": "valkey:6379", "username": "model-manager", "tls": False,
    "keyPrefix": "agent-platform:model-manager:",
    "password": {"secretKeyRef": {"name": "valkey-credentials", "key": "model-manager-password"}},
}}
if model["oauth"].get("storage") != want_storage or "storage" in model["oauth"].get("authorizationServer", {}):
    fail(f"model-manager's OAuth storage is {model['oauth']!r}")
# A range that admits releases below 2.2.0-rc.13 gets the earlier key.
older = find(render(META, *ON, *FLOORS, *model_user, "--set", "components.model-manager.versionRange=>=2.0.0 <2.2.0"),
             "HelmRelease", "model-manager")["spec"]["values"]["oauth"]
if older.get("authorizationServer", {}).get("storage") != want_storage or "storage" in older:
    fail(f"model-manager's OAuth storage below 2.2.0-rc.13 is {older!r}")
valkey = find(docs, "HelmRelease", "valkey")["spec"]["values"]
model_acl = valkey["valkey"]["auth"]["aclUsers"]["model-manager"]
if model_acl["passwordKey"] != "model-manager-password" or model_acl["permissions"] != user["permissions"].replace(":skill-manager:", ":model-manager:"):
    fail(f"model-manager's Valkey ACL is {model_acl!r}")
if {"namespace": "", "matchLabels": {"app.kubernetes.io/name": "model-manager"}} not in valkey["ciliumNetworkPolicy"]["ingress"]["clients"]:
    fail("Valkey ingress omits model-manager")
connectivity = find(docs, "HelmRelease", "agent-platform-connectivity")["spec"]["values"]
with tempfile.NamedTemporaryFile("w", suffix=".yaml") as f:
    yaml.safe_dump(connectivity, f)
    f.flush()
    for flavor, kind in (("cilium", "CiliumNetworkPolicy"), ("kubernetes", "NetworkPolicy")):
        candidate = render(CONN, "-f", f.name, "--set", f"networkPolicy.flavor={flavor}")
        policy = find(candidate, kind, "agent-platform-connectivity-model-manager-egress")
        if flavor == "cilium":
            expected = {"toEndpoints": [{"matchLabels": {
                "io.kubernetes.pod.namespace": "agent-platform",
                "app.kubernetes.io/name": "valkey", "app.kubernetes.io/instance": "valkey",
            }}], "toPorts": [{"ports": [{"port": "6379", "protocol": "TCP"}]}]}
        else:
            expected = {"to": [{
                "namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "agent-platform"}},
                "podSelector": {"matchLabels": {"app.kubernetes.io/name": "valkey", "app.kubernetes.io/instance": "valkey"}},
            }], "ports": [{"port": 6379, "protocol": "TCP"}]}
        if not policy or expected not in policy["spec"]["egress"]:
            fail(f"model-manager's {flavor} egress does not reach Valkey")
model = find(render(META, *ON, *FLOORS, *model_user, "--set", "model-manager.oauth.storage.type=memory"), "HelmRelease", "model-manager")["spec"]["values"]
if model["oauth"]["storage"] != {"type": "memory"}:
    fail("model-manager's explicit storage is not kept")
print("ok: model-manager's declared Valkey user gets dedicated OAuth storage and network access")

direct = render(META, *ON, *FLOORS, *model_user,
                "--set", "model-manager.github.oauth.client.id=fixture-id",
                "--set", "model-manager.github.oauth.client.secretKeyRef.name=model-manager-app")
model = find(direct, "HelmRelease", "model-manager")["spec"]["values"]
if model["oauth"]["authorizationServer"]["issuer"] != "https://model-manager.example.com":
    fail("model-manager's GitHub connect route and OAuth issuer must use the same host")
if model["observability"]["metrics"]["serviceMonitor"]["labels"]["observability.giantswarm.io/tenant"] != "giantswarm":
    fail("model-manager's ServiceMonitor lost its tenant")
connectivity = find(direct, "HelmRelease", "agent-platform-connectivity")["spec"]["values"]
with tempfile.NamedTemporaryFile("w", suffix=".yaml") as f:
    yaml.safe_dump(connectivity, f)
    f.flush()
    rendered = render(CONN, "-f", f.name, "--set", "networkPolicy.flavor=cilium")
    route = find(rendered, "HTTPRoute", "ap-model-manager")["spec"]
    expected = {"path": {"type": "PathPrefix", "value": "/connect/github"}}
    if route["hostnames"] != ["model-manager.example.com"] or route["rules"][0]["matches"] != [expected]:
        fail("model-manager's GitHub connect route must include the callbacks and exclude the API")
    policy = find(rendered, "CiliumNetworkPolicy", "agent-platform-connectivity-model-manager-egress")
    if not any({"matchName": "github.com"} in rule.get("toFQDNs", [])
               and {"matchName": "api.github.com"} in rule.get("toFQDNs", [])
               for rule in policy["spec"]["egress"]):
        fail("model-manager's outbound policy must allow GitHub OAuth and API calls")
print("ok: model-manager mounts its own App, with a matching browser route and GitHub egress")

docs = render(META, *ON, *FLOORS, "--set", "components.model-manager.enabled=true",
              "--set", "model-manager.oauth.resourceServer.requireResourceAccessTokens=true",
              "--set", "model-manager.oauth.authorizationServer.openIDProvider.client.id=model-manager",
              "--set", "model-manager.oauth.authorizationServer.openIDProvider.client.secretKeyRef.name=model-manager-dex-client",
              "--set", "model-manager.oauth.authorizationServer.openIDProvider.client.secretKeyRef.key=dex-client-secret",
              "--set", "global.identity.kubernetes.audiences={dex-k8s-authenticator}")
model = find(docs, "HelmRelease", "model-manager")["spec"]["values"]
authorization = model["oauth"]["authorizationServer"]
provider = authorization["openIDProvider"]
if authorization["issuer"] != "https://model-manager.example.com" or provider["client"] != {
    "id": "model-manager", "secretKeyRef": {"name": "model-manager-dex-client", "key": "dex-client-secret"},
}:
    fail("Model Manager must use its own issuer and Dex client")
if "audience:server:client_id:dex-k8s-authenticator" not in provider["scopes"]:
    fail("Model Manager's Dex client must request the Kubernetes audience")
auth = model["muster"]["mcpServer"]["auth"]
if auth["forwardToken"] or auth["grantScope"] != "subject" or not model["oauth"]["resourceServer"]["requireResourceAccessTokens"]:
    fail("Model Manager sign-in must use resource-bound access tokens")
connectivity = find(docs, "HelmRelease", "agent-platform-connectivity")["spec"]["values"]
with tempfile.NamedTemporaryFile("w", suffix=".yaml") as f:
    yaml.safe_dump(connectivity, f)
    f.flush()
    routes = render(CONN, "-f", f.name)
    route = find(routes, "HTTPRoute", "ap-model-manager")["spec"]
    if route["hostnames"] != ["model-manager.example.com"] or route["rules"][0]["matches"] != [
        {"path": {"type": "PathPrefix", "value": "/"}},
    ]:
        fail("Model Manager sign-in must expose OAuth discovery and the callback")
print("ok: Model Manager has a dedicated OAuth issuer, Dex client and Kubernetes audience")

schema = json.load(open(f"{META}/values.schema.json"))
try:
    import jsonschema
except ImportError:
    jsonschema = None
for entry in ("https://github.com/acme/skills", {"url": "https://github.com/acme/skills", "ref": "main", "path": "skills", "readOnly": True}):
    if jsonschema and (errors := [e.message for e in jsonschema.Draft202012Validator(schema).iter_errors({"skillManager": {"sources": [entry]}})]):
        fail(f"values.schema.json (draft 2020-12) refuses the skill source {entry!r}: {errors}")
if jsonschema and not list(jsonschema.Draft202012Validator(schema).iter_errors({"skillManager": {"sources": [{"url": "https://x", "branch": "main"}]}})):
    fail("values.schema.json takes a skill source with an unknown key")
if jsonschema and not list(jsonschema.Draft202012Validator(schema).iter_errors({"skills": {"repositories": ["https://github.com/acme/skills"]}})):
    fail("values.schema.json still takes skills.repositories")
print(f"ok: skillManager.sources feeds the skill-manager and the portal, agent-manager through skillManager.url from its floor; the platform source, the deprecated lists, dedup and the schema ({'draft 2020-12 checked' if jsonschema else 'helm only, jsonschema missing'})")


# The portal's meta agents: every role the portal reads
# (giantswarm/backstage plugins/agent-platform/config.d.ts, agentPlatform.metaAgents).
ROLES = ("generalInformation", "agentManagement", "workflowManagement", "platformOperations", "skillEvaluation", "skillCreation")
def app_config(docs: list[dict]) -> dict:
    vals = find(docs, "HelmRelease", "agent-platform-connectivity")["spec"]["values"]
    with tempfile.NamedTemporaryFile("w", suffix=".yaml") as f:
        yaml.safe_dump(vals, f)
        f.flush()
        cm = find(render(CONN, "-f", f.name), "ConfigMap", "agent-platform-backstage-app-config")
    return yaml.safe_load(cm["data"]["app-config.agent-platform.yaml"])["agentPlatform"]


for ns, args in {"kagent": [], "agents": ["--set", "kagent.namespaceOverride=agents", "--set", "model-manager.kagent.namespace=agents", "--set", "agent-manager.kagent.namespace=agents", "--set", "postgres.namespace=agents"]}.items():
    ref = f"agent-platform/{ns}/{NAME}"
    meta = app_config(render(META, *ON, *PORTAL, *args)).get("metaAgents")
    if meta != {k: ref for k in ROLES}:
        fail(f"agentPlatform.metaAgents is {meta!r}, want every role on {ref}")
meta = app_config(render(META, *ON, *PORTAL, "--set", "backstage.metaAgents.generalInformation=agent-platform/kagent/swarmgeist")).get("metaAgents")
if meta != {**{k: f"agent-platform/kagent/{NAME}" for k in ROLES}, "generalInformation": "agent-platform/kagent/swarmgeist"}:
    fail(f"backstage.metaAgents.generalInformation does not point that role elsewhere: {meta!r}")
meta = app_config(render(META, *ON, *PORTAL, "--set", f"components.{NAME}.enabled=false", "--set", "backstage.metaAgents.skillCreation=agent-platform/kagent/writer")).get("metaAgents")
if meta != {"skillCreation": "agent-platform/kagent/writer"}:
    fail(f"with the default agent off, an installation's role does not render alone: {meta!r}")
if "metaAgents" in app_config(render(META, *ON, *PORTAL, "--set", f"components.{NAME}.enabled=false")):
    fail(f"agentPlatform.metaAgents renders with components.{NAME} off")
if "metaAgents" in app_config(render(META, "--set", "components.kagent.enabled=true", *PORTAL)):
    fail("agentPlatform.metaAgents renders with agent-manager off")
print("ok: the portal's meta agents are the default agent while it is on, in the kagent namespace")
