#!/usr/bin/env python3
"""Assert the roster entries of the standalone chart's extras.

Backstage, mcp-kubernetes, the CloudNativePG operator and the four KServe charts
joined `components.*` off by default. Each case below pins one property of that
roster that the fleet, the quick-start values or the connectivity wiring rely on:

- off by default: no release, no dangling `dependsOn`, the roster forwarded to
  the connectivity release says `enabled: false`, and the connectivity render is
  the same as before they existed;
- on: one OCIRepository + one HelmRelease each, at the documented OCI source and
  version range, with `global` injected, the standalone's defaults forwarded, no
  `crds:` policy (none of them ships a crds/ dir), and the CRD-before-CR
  order in `dependsOn` — kserve-llmisvc-crd before the llm-d controller, the operator
  and control plane before their CR consumers (connectivity, model-manager);
- the customer BOM pins every one of them exactly, and does not pin the wiring
  chart: agent-platform-connectivity is released off the meta chart's tag and
  its OCIRepository carries the meta chart's own exact version
  (components.<name>.releasedWithChart — a packaged 4.99.0-test.1+abc renders
  4.99.0-test.1: pre-release kept, build metadata dropped), the two Chart.yaml
  versions are one, a pin at the chart's repository is refused, and the two
  development shapes (a semverFilter, another repository) are admitted;
- the values tree the meta chart forwards to the connectivity release validates
  against the connectivity chart's schema with the extras off and on. The
  connectivity root schema is additionalProperties: false, so a top-level block
  the meta chart forwards but the connectivity chart does not declare fails the
  connectivity release on every installation — for as long as the fleet's
  connectivity OCIRepository has not re-resolved to a chart that declares it;
- the extras' blocks REACH the connectivity release (nothing is held back any
  more: the connectivity chart reads them for the wiring it renders — the
  Backstage app-config and route, the mcp-kubernetes MCPServer, the model
  serving objects, the KServe controllers' network policies), off and on;
- the wiring's own keys under backstage: / mcp-kubernetes: (the keys the
  standalone kept under components.<name>) never reach the component chart's
  release (components.<name>.omitKeys — both charts validate strictly);
- components.modelServing is a feature switch: no chart, so no release when on,
  but its answer is in the roster forwarded to connectivity, and its values
  block (modelServing:) travels only while the switch is on;
- every top-level key of the meta chart's schema except gitops is a key of the
  connectivity chart's schema, for the same reason;
- components.<name>.semverFilter reaches OCIRepository.spec.ref.semverFilter
  (a dev channel: the tags a branch's dev builds carry, matched before the range
  is evaluated), for exactly the components the defaults put on a dev channel
  (DEV_CHANNEL) and for a component given one, and for no other; the dead
  ImagePolicy-shaped `filterTags` block never renders.

Deliberately stdlib-only: the CI image has no PyYAML.
"""

import json
import re
import subprocess
import sys
import tempfile

import yaml

import floors
import fluxsemver

GSOCI = "oci://gsoci.azurecr.io/charts/giantswarm"

# component -> (repository, dependsOn, a line only the standalone's defaults put
# into the forwarded values, or None when the block is empty). Every range is
# values.yaml's (tests/floors.py), the one place a range or floor is declared.
NEW = {
    "backstage": (GSOCI, ["agent-platform-connectivity", "cloudnative-pg"], "configMapRef: agent-platform-backstage-app-config"),
    "mcp-kubernetes": (GSOCI, [], "fullnameOverride: mcp-kubernetes"),
    "cloudnative-pg": ("oci://gsoci.azurecr.io/giantswarm/cloudnative-pg/charts", [], "repository: gsoci.azurecr.io/giantswarm/cloudnative-pg"),
    "kserve-llmisvc-crd": (GSOCI, [], None),
    # The one KServe controller: it renders the control plane's shared objects
    # itself, since the classic controller (kserve-resources) is gone.
    "kserve-llmisvc-resources": (GSOCI, ["kserve-llmisvc-crd"], "createSharedResources: true"),
}

# The wiring chart has no range of its own: released off the same tag as the
# meta chart, it is rendered at the meta chart's exact version
# (components.agent-platform-connectivity.releasedWithChart), so the pair an
# installation runs is the pair of one commit and the next major's wiring
# reaches an installation only with the meta chart's next major.
CONNECTIVITY = "agent-platform-connectivity"

# The components whose ranges the kagent API v2 line changed (component ->
# repository, dependsOn with every component on): the kagent line's two charts
# on one range (one build, kagent after its CRDs), the managers on the lines
# that speak v1alpha3, klaus-gateway on the line that speaks A2A v1 over gRPC.
# kagent-crds follows components.kagent and takes no `global` (a chart of two
# subchart switches).
KAGENT_LINE = "oci://gsoci.azurecr.io/giantswarm/kagent/helm"
# Agent Substrate, kagent API v2's runtime, from the Giant Swarm Substrate line
# (giantswarm/substrate): two roster entries in the kagent-crds shape, one
# range, both landing in ate-system, both following components.kagent. The
# range's floor is the BOM pin AND the worker image's tag — the meta chart
# derives the kagent WorkerPool's ateworker-gvisor image from it, never from the
# kagent chart's stamp (#466; tests/verify-worker-image.py holds the derivation
# and its guards).
SUBSTRATE_LINE = "oci://gsoci.azurecr.io/giantswarm/substrate/helm"
WORKER_IMAGE_REPOSITORY = "gsoci.azurecr.io/giantswarm/substrate/ateworker-gvisor"  # the line's releases, published there
SUBSTRATE_NAMESPACE = "ate-system"
LINE = {
    "kagent": (KAGENT_LINE, ["kagent-crds", "substrate-crds", "substrate", "agent-platform-connectivity"]),
    "kagent-crds": (KAGENT_LINE, []),
    "substrate": (SUBSTRATE_LINE, ["substrate-crds", "agent-platform-connectivity"]),
    "substrate-crds": (SUBSTRATE_LINE, []),
    "agent-manager": (GSOCI, ["muster", "kagent"]),
    # The Google access-token credential provider plugin beside Substrate
    # (giantswarm/substrate-credential-providers): 0.1.0 is its first release.
    "google-access-token-credential-provider": (GSOCI, ["substrate"]),
    # The ceiling admits model-manager 1.0.0, the release that composes
    # LLMInferenceServices only: nothing the meta chart forwards names the
    # values it drops (kserve.servingKind, kserve.runtime).
    "model-manager": (GSOCI, ["muster", "kagent", "kserve-llmisvc-resources"]),
    # 0.22.0 carries serviceMonitor.enabled / .labels (giantswarm/vm-manager#73,
    # giantswarm/giantswarm#36711); 0.20.2 was the first vm-manager release
    # from the generated CircleCI pipeline with its guest image artifact
    # (gsoci, the catalog). muster alone: the MCPServer CR. 0.30.0 has no
    # anonymous mode (giantswarm/vm-manager#155): the meta chart forwards no
    # oauth.enabled.
    "vm-manager": (GSOCI, ["muster", "agent-platform-connectivity"]),
    # 0.4.2 is the first cluster-manager release with the muster registration and
    # the identity contract the meta chart forwards that also tolerates a cluster
    # without the Cluster API group. muster alone: the MCPServer CR.
    "cluster-manager": (GSOCI, ["muster"]),
    # Swarmgeist on the line: the line speaks A2A v1 over gRPC to the controller
    # GRPCRoute (giantswarm/klaus-gateway#234); 0.x is the 0.10 REST client and
    # belongs to the 3.x meta chart. The floor is 2.0.0, the Slack-only line
    # (giantswarm/klaus-gateway#319): the klausGateway block forwards no
    # lifecycle.driver, and a 1.x gateway without one falls back to operator
    # with no operatorMCPURL and does not start. 3.3.0 names a turn's failure
    # class in the thread, the turn record and the turn metric
    # (giantswarm/klaus-gateway#329). 4.3.0 starts every Slack Session through
    # agent-manager's start_session (giantswarm/klaus-gateway#446).
    "klaus-gateway": (GSOCI, []),
}

# The kagent.dev API version the 4.x line serves, pinned into both managers'
# release values (`kagent.apiVersion`; their charts render it as the container's
# `--kagent-api-version`). `auto` discovers it once at start-up, and a pod that
# started under kagent 0.10 keeps v1alpha2 across the in-place upgrade because
# nothing in its values changes (giantswarm/agent-platform#401); the pin is that
# change, and it rolls both Deployments after kagent-crds.
KAGENT_API_VERSION = "v1alpha3"
MANAGERS = ["model-manager", "agent-manager"]
# Blocks a component gates behind its own switch (components.<name>.gatedValues).
GATED = {"vm-manager": ["vm-manager", "vmManager"], "cluster-manager": ["cluster-manager", "clusterManager"]}

# CR consumers that come after the operator / control plane when those are on.
# The connectivity release renders no serving.kserve.io CR (model-manager
# composes the LLMInferenceServices at run time), so it waits for no kserve
# component; model-manager waits for the llm-d controller.
CONSUMERS = {
    "agent-platform-connectivity": ["muster", "cloudnative-pg", "substrate-crds", "kagent-crds"],
    "model-manager": ["kserve-llmisvc-resources"],
}
# Releases a consumer must NOT wait for: the connectivity release's hooks mint
# what kagent's and Substrate's pods start against (the CNPG connection
# Secrets, the Substrate pools), so those two depend on connectivity — a
# dependency the other way deadlocks every install and the 3.x → 4.0 upgrade.
NOT_CONSUMED = {
    "agent-platform-connectivity": ["kagent", "substrate"],
}
# Roster entries without their own switch that follow components.kagent.
FOLLOW_KAGENT = ["kagent-crds", "substrate", "substrate-crds", "google-access-token-credential-provider"]

# The wiring's own keys that live in a component chart's block and must be
# dropped from the values forwarded to that chart (components.<name>.omitKeys).
WIRING_KEYS = {
    "backstage": [
        "hostname", "parentRefs", "installationName", "extraScopes", "startUrlSearchParams",
        "enabledExtensions", "disabledExtensions", "skillsRepositories", "skillPullRequests", "metaAgents",
        "configReload",
    ],
    "mcp-kubernetes": ["kubernetesAudience"],
}

# Feature switches of the roster: an entry without chart:, no release, forwarded
# like every other flag.
SWITCHES = ["modelServing"]

# component -> the semverFilter its default source carries (a dev channel). Every
# other component's OCIRepository renders none. Empty on the stable line.
DEV_CHANNEL: dict[str, str] = {}
# A filter handed to a component that has none by default; the value carries
# the backslashes a real filter has (`\.`), so the quoting is exercised.
PROBE_FILTER = ".*-dev\\.x\\..*"
# agent-platform.releaseTagFilter: stable releases and release candidates.
RELEASE_TAG_FILTER = "^v?[0-9]+\\.[0-9]+\\.[0-9]+(-rc\\.[0-9]+)?$"
# A range bound that carries a pre-release (templates/components.yaml's test).
PRERELEASE_BOUND = re.compile(r"(^|[ ,])[<>=~^]+v?[0-9]+(\.[0-9]+){0,2}-")

ON = [f"--set=components.{n}.enabled=true" for n in (*NEW, "klaus-gateway", "cluster-manager")]
PARENT_REF = ["--set", "ingress.parentRefs[0].name=x"]
# The bundled Flux engine (components.flux.enabled, default true) adds its own
# objects to the render; its two shapes are tests/verify-engine.py's. The roster
# assertions here look at the platform objects, so they render with it off.
ENGINE_OFF = ["--set", "components.flux.enabled=false"]


def render(chart: str, flags: list[str]) -> str:
    result = subprocess.run(["helm", "template", "t", chart, *flags], capture_output=True, text=True, check=False)
    if result.returncode != 0:
        sys.exit(f"FAIL: render of {chart} {' '.join(flags)} failed\n{result.stderr}")
    return result.stdout


def docs(manifest: str) -> dict[tuple[str, str], str]:
    out = {}
    for d in manifest.split("\n---\n"):
        kind = re.search(r"^kind: (\S+)", d, re.M)
        name = re.search(r"^  name: (\S+)", d, re.M)
        if kind and name:
            out[(kind.group(1), name.group(1))] = d
    return out


def depends_on(doc: str) -> list[str]:
    m = re.search(r"^  dependsOn:\n((?:    - name: \S+\n)+)", doc, re.M)
    return re.findall(r"- name: (\S+)", m.group(1)) if m else []


def hr_values(doc: str) -> str:
    body = doc[doc.index("\n  values:\n") + len("\n  values:\n"):]
    return "\n".join(line[4:] if line.startswith("    ") else line for line in body.splitlines())


def roster(conn_values: str) -> dict[str, bool]:
    m = re.search(r"^components:\n((?:  .*\n)+)", conn_values + "\n", re.M)
    if not m:
        sys.exit("FAIL: the connectivity release carries no components roster")
    return {k: v == "true" for k, v in re.findall(r"^  (\S+):\n    enabled: (true|false)$", m.group(1), re.M)}


def render_fails(chart: str, flags: list[str], fragment: str, what: str) -> None:
    r = subprocess.run(["helm", "template", "t", chart, *flags], capture_output=True, text=True, check=False)
    if r.returncode == 0:
        fail(f"{what}: the render succeeded")
    if fragment not in r.stderr:
        fail(f"{what}: the render failed for the wrong reason:\n{r.stderr}")


def fail(msg: str) -> None:
    sys.exit(f"FAIL: {msg}")


def semver_filters(manifest: str) -> dict[str, str]:
    """OCIRepository name -> its spec.ref.semverFilter, for the ones that carry one."""
    out = {}
    for (kind, name), d in docs(manifest).items():
        if kind != "OCIRepository":
            continue
        if "filterTags" in d:
            fail(f"{name} OCIRepository renders filterTags — an ImagePolicy field, not an OCIRepository one; the key is semverFilter")
        m = re.search(r'^    semverFilter: (".*")$', d, re.M)
        if m:
            out[name] = json.loads(m.group(1))  # Go %q quoting == JSON for these strings
    return out


def check_semver_filters(meta: str, ci: list[str]) -> None:
    every = [*ci, *ON, *[f"--set=components.{n}.enabled=true" for n in SWITCHES]]
    got = semver_filters(render(meta, every))
    # A release candidate's floor renders the release tag filter (Flux evaluates
    # every pre-release tag against it, the line's branch builds included):
    # every rendered component whose values.yaml range has one.
    rendered = {n for (k, n) in docs(render(meta, every)) if k == "OCIRepository"}
    rc = {n: RELEASE_TAG_FILTER for n, r in floors.ranges(meta).items() if n in rendered and PRERELEASE_BOUND.search(r)}
    want = {**DEV_CHANNEL, **rc}
    if got != want:
        fail(f"OCIRepository semverFilters differ from the dev-channel and release-candidate defaults: rendered {got}, expected {want}")
    probe = render(meta, [*every, "--set-json", f"components.muster.semverFilter={json.dumps(PROBE_FILTER)}"])
    if semver_filters(probe) != {**want, "muster": PROBE_FILTER}:
        fail(f"components.muster.semverFilter did not reach the muster OCIRepository alone: {semver_filters(probe)}")
    if f"semverFilter: {json.dumps(PROBE_FILTER)}" not in probe:
        fail("the semverFilter is not rendered as a double-quoted string with its backslashes escaped (Flux reads it as a Go regexp)")
    print(f"ok: semverFilter — the dev-channel and release-candidate defaults {sorted(want) or 'none'} and no other component; a component given one renders it verbatim; no filterTags")


def check_gateway_api_crds(meta: str, ci: list[str]) -> None:
    """components.gateway-api-crds: the Gateway API CRDs for a cluster without
    them (cluster-manager turns it on in a workload cluster's slice). Off by
    default with nothing waiting on it; on, the fleet's chart into kube-system
    without the platform's global, and connectivity (the models Gateway and its
    routes) and agentgateway (it watches the kinds) ordered after it."""
    name = "gateway-api-crds"
    off = docs(render(meta, ci))
    if ("HelmRelease", name) in off:
        fail(f"components.{name} is not off by default: its HelmRelease rendered with the CI values")
    waiting = [n for (k, n), d in off.items() if k == "HelmRelease" and name in depends_on(d)]
    if waiting:
        fail(f"{waiting} dependsOn {name} while it is off (would block forever)")
    on = docs(render(meta, [*ci, f"--set=components.{name}.enabled=true"]))
    src, hr = on.get(("OCIRepository", name)), on.get(("HelmRelease", name))
    if not src or not hr:
        fail(f"components.{name} on rendered no OCIRepository and HelmRelease")
    rng = floors.range_of(name, meta)
    if f"url: {GSOCI}/{name}\n" not in src or f'semver: "{rng}"' not in src:
        fail(f"the {name} OCIRepository is not the fleet's chart at components.{name}.versionRange {rng!r}")
    if fluxsemver.Version(floors.floor(name, meta)) < fluxsemver.Version("1.9.1"):
        fail(f"components.{name}.versionRange {rng!r} floors below 1.9.1, the chart of Gateway API v1.6.1")
    if "\n  targetNamespace: kube-system\n" not in hr:
        fail(f"the {name} release does not install into kube-system, where the app runs its installer Job")
    if "global" in (yaml.safe_load(hr_values(hr)) or {}):
        fail(f"the {name} release carries the platform's global; the chart reads none of it")
    for consumer in ("agent-platform-connectivity", "agentgateway"):
        if name not in depends_on(on[("HelmRelease", consumer)]):
            fail(f"{consumer} does not dependsOn {name}: the Gateway API kinds would be missing when it installs")
    print(f"ok: components.{name} off by default with nothing waiting on it; on, the fleet's chart into kube-system before connectivity and agentgateway")


def main(meta: str, connectivity: str) -> int:
    ci = ["-f", f"{meta}/ci/ci-values.yaml", *ENGINE_OFF]

    # --- off by default -------------------------------------------------------
    off = docs(render(meta, ci))
    conn_off = hr_values(off[("HelmRelease", "agent-platform-connectivity")])
    ro = roster(conn_off)
    for name in NEW:
        for kind in ("OCIRepository", "HelmRelease"):
            if (kind, name) in off:
                fail(f"components.{name} is not off by default: its {kind} rendered with the CI values")
        if ro.get(name) is not False:
            fail(f"the roster forwarded to connectivity lacks {name}: enabled: false (got {ro.get(name)!r})")
        if not re.search(rf"^{re.escape(name)}:", conn_off, re.M):
            fail(f"the {name} block did not reach the connectivity release (held back by omitKeys?); its wiring reads it")
    for name in SWITCHES:
        if ro.get(name) is not False:
            fail(f"the roster forwarded to connectivity lacks the switch {name}: enabled: false (got {ro.get(name)!r})")
        if re.search(rf"^{re.escape(name)}:", conn_off, re.M):
            fail(f"the {name} block reached the connectivity release while the switch is off (a live chart that predates the block would reject it)")
    # --- gated blocks: a component's blocks travel only while it is on ---------------
    # (components.<name>.gatedValues; vm-manager's two blocks — a connectivity
    # chart before 4.11 refuses them, and nothing reads them while it is off.)
    for component, blocks in GATED.items():
        without = docs(render(meta, [*ci, f"--set=components.{component}.enabled=false"]))
        conn_without = hr_values(without[("HelmRelease", "agent-platform-connectivity")])
        with_it = docs(render(meta, [*ci, f"--set=components.{component}.enabled=true"]))
        conn_with = hr_values(with_it[("HelmRelease", "agent-platform-connectivity")])
        for name in blocks:
            if re.search(rf"^{re.escape(name)}:", conn_without, re.M):
                fail(f"the {name} block reached the connectivity release while components.{component} is off (gatedValues)")
            if not re.search(rf"^{re.escape(name)}:", conn_with, re.M):
                fail(f"the {name} block did not reach the connectivity release with components.{component} on; its wiring reads it")
    for (kind, name), d in off.items():
        if kind == "HelmRelease":
            dangling = [x for x in depends_on(d) if x in NEW]
            if dangling:
                fail(f"{name} dependsOn {dangling} while those components are off (would block forever)")
    print("ok: the standalone's extras are off by default — no release, no dangling dependsOn, roster says false, blocks forwarded")

    # --- kagent-crds, substrate and substrate-crds follow components.kagent ---------
    no_kagent = docs(render(meta, [*ci, "--set", "components.kagent.enabled=false"]))
    no_ro = roster(hr_values(no_kagent[("HelmRelease", "agent-platform-connectivity")]))
    for name in FOLLOW_KAGENT:
        for kind in ("OCIRepository", "HelmRelease"):
            if (kind, name) in no_kagent:
                fail(f"components.kagent off still rendered the {name} {kind}; without its own switch it follows kagent")
        if no_ro.get(name) is not False:
            fail(f"the roster forwarded to connectivity does not say {name}: enabled: false while kagent is off")
        if ro.get(name) is not True:
            fail(f"the roster forwarded to connectivity does not say {name}: enabled: true while kagent is on (got {ro.get(name)!r})")
    # model-manager is on by default with no backend (#329), so the meta chart
    # derives what its release must not do without its peers
    # (agent-platform.componentDerivedValues): kagent off → kagent.disableWiring:
    # true (no ModelConfigs wired into a kagent the installation does not run);
    # muster off → muster.mcpServer.enabled: false (the MCPServer CRD ships with
    # muster). With the peer on the block's own value stands.
    def mm_values(manifest: dict) -> dict:
        return yaml.safe_load(hr_values(manifest[("HelmRelease", "model-manager")]))

    # Likewise muster's OAuth server off (the platform's one login, the lab shape of
    # examples/kind-lab-dex.yaml) → oauth.enabled: false: no issuer to trust.
    no_muster = docs(render(meta, [*ci, "--set", "components.muster.enabled=false"]))
    no_login = docs(render(meta, [*ci, "--set", "muster.muster.oauth.server.enabled=false"]))
    for peer, manifest, path, derived, own in (
        ("components.kagent", no_kagent, "kagent.disableWiring", True, False),
        ("components.muster", no_muster, "muster.mcpServer.enabled", False, True),
        ("muster.muster.oauth.server.enabled", no_login, "oauth.enabled", False, True),
    ):
        got_off = mm_values(manifest)
        got_on = mm_values(off)
        for key in path.split("."):
            got_off, got_on = got_off[key], got_on[key]
        if got_off is not derived:
            fail(f"{peer} off: the model-manager release carries {path}: {got_off!r}, expected the derived {derived!r}")
        if got_on is not own:
            fail(f"{peer} on: the model-manager release carries {path}: {got_on!r}, expected the block's own {own!r} (nothing derived)")
    print("ok: kagent off derives kagent.disableWiring: true, muster off muster.mcpServer.enabled: false, muster's OAuth server off oauth.enabled: false for model-manager; with the peer on the block's own value stands")
    for name in ("substrate", "substrate-crds", "google-access-token-credential-provider"):
        hr = off.get(("HelmRelease", name))
        if not hr or f"\n  targetNamespace: {SUBSTRATE_NAMESPACE}\n" not in hr:
            fail(f"the {name} release does not target {SUBSTRATE_NAMESPACE} (components.{name}.targetNamespace; the substrate chart's Roles and Services name it)")
        if f"\n  storageNamespace: {SUBSTRATE_NAMESPACE}\n" not in hr:
            fail(f"the {name} release history is not stored in {SUBSTRATE_NAMESPACE} (a release installed there by hand — `helm -n {SUBSTRATE_NAMESPACE}` — must be adopted by name, not re-installed beside it)")
    render_fails(meta, [*ci, "--set", "components.substrate.enabled=false"], "components.substrate.enabled or components.substrate-crds.enabled is not",
                 "kagent on with substrate off")
    render_fails(meta, [*ci, "--set", "components.substrate-crds.enabled=false"], "components.substrate.enabled or components.substrate-crds.enabled is not",
                 "kagent on with substrate-crds off")
    render_fails(meta, [*ci, "--set", "kagent.harness.snapshotLocation="], "kagent.harness.snapshotLocation is required",
                 "kagent on without a snapshot location")
    # The credential provider plugin takes Substrate's grants (derived) and the
    # Substrate release that may call it; a copy of the grants that disagrees fails.
    grants = ["--set", "substrate.credentialProvider.namespacePolicies[0].atespace=team-a",
              "--set", "substrate.credentialProvider.namespacePolicies[0].allowedNamespaces[0]=team-a-secrets"]
    gatp = yaml.safe_load(hr_values(docs(render(meta, [*ci, *grants]))[("HelmRelease", "google-access-token-credential-provider")]))
    if gatp.get("namespacePolicies") != [{"atespace": "team-a", "allowedNamespaces": ["team-a-secrets"]}]:
        fail(f"the google-access-token-credential-provider release does not carry Substrate's grants (got {gatp.get('namespacePolicies')!r})")
    if gatp.get("substrate") != {"releaseName": "substrate", "namespace": SUBSTRATE_NAMESPACE}:
        fail(f"the google-access-token-credential-provider release does not name the Substrate release and namespace (got {gatp.get('substrate')!r})")
    render_fails(meta, [*ci, *grants, "--set", "google-access-token-credential-provider.namespacePolicies[0].atespace=team-b",
                        "--set", "google-access-token-credential-provider.namespacePolicies[0].allowedNamespaces[0]=other"],
                 "differs from substrate.credentialProvider.namespacePolicies", "a copy of the grants that disagrees")
    # The Substrate release routes the plugin's class to the plugin's Service, the
    # name its serving certificate carries: the component's release name in its
    # targetNamespace, port 50051.
    plugin = yaml.safe_load(docs(render(meta, ci))[("HelmRelease", "google-access-token-credential-provider")])
    plugin_host = f"{plugin['metadata']['name']}.{plugin['spec']['targetNamespace']}.svc:50051"
    routes = yaml.safe_load(hr_values(docs(render(meta, ci))[("HelmRelease", "substrate")])).get("atenetEgress", {}).get("extraCredentialProviders") or []
    if {"name": "google-access-token.k8s.io", "address": plugin_host} not in routes:
        fail(f"the substrate release does not route google-access-token.k8s.io to {plugin_host} (got {routes!r})")
    print("ok: the google-access-token credential provider follows components.kagent, lands in ate-system, takes Substrate's grants and names its release; the Substrate release routes its class to its Service")
    print("ok: kagent-crds, substrate and substrate-crds follow components.kagent — on with it, off without it, the roster says which; the Substrate releases land in ate-system; the guards refuse kagent without its runtime or a snapshot location")

    # --- atelet's pinned images come from the kagent release's ConfigMap; an own list travels only when set ---
    def pinned_images(flags: list[str]) -> list[str]:
        values = hr_values(docs(render(meta, [*ci, *flags]))[("HelmRelease", "substrate-atelet")])
        m = re.search(r"^    pinnedImages:\n((?:    - .*\n)+)", values, re.M)
        return re.findall(r"^    - (\S+)$", m.group(1), re.M) if m else []
    substrate_hr = docs(render(meta, ci))[("HelmRelease", "substrate-atelet")]
    if "\n  valuesFrom:\n    - kind: ConfigMap\n      name: kagent-images\n      optional: true\n      valuesKey: substrate-values.yaml\n" not in substrate_hr:
        fail("the substrate-atelet release does not read atelet.imageCache.pinnedImages from the kagent release's ConfigMap kagent-images (valuesFrom, key substrate-values.yaml, optional)")
    if pinned_images([]):
        fail(f"the substrate-atelet release carries pinnedImages in spec.values by default ({pinned_images([])}); Flux lets spec.values win, so they would shadow the ConfigMap's set")
    if "imageCache" in hr_values(substrate_hr):
        fail("an empty atelet.imageCache is forwarded to the substrate-atelet release; omitEmptyKeys must prune the parent too")
    extra = "docker.io/example/tool:1"
    if pinned_images(["--set", f"substrate.atelet.imageCache.pinnedImages[0]={extra}"]) != [extra]:
        fail("an installation's own substrate.atelet.imageCache.pinnedImages is not forwarded verbatim")
    print("ok: the substrate-atelet release pins atelet's runtime images from the kagent release's ConfigMap, an installation's own list only when set")
    # --- atelet gets its node back (#993) ------------------------------------------
    if re.search(r"^atelet:\n(?:  .*\n)*?  priorityClass", hr_values(substrate_hr), re.M):
        fail("the substrate-atelet release carries atelet.priorityClass; the chart's system-cluster-critical preempts lower-priority pods (#993)")
    if not re.search(r"^atelet:\n(?:  .*\n)*?  resources:\n(?:    .*\n)*?    requests:\n      cpu: 50m\n      memory: 128Mi$", hr_values(substrate_hr), re.M):
        fail("the substrate-atelet release does not carry atelet.resources.requests {cpu: 50m, memory: 128Mi}; a larger request evicts a pod on every full node at the roll (#993)")
    print("ok: the substrate-atelet release runs atelet on the chart's preempting PriorityClass, at 50m / 128Mi")

    # --- the wiring chart is released with the meta chart: one version --------------
    # The OCIRepository carries the meta chart's own exact version, never a range
    # or a pin of its own: a connectivity behind the meta chart refuses the keys
    # the meta chart forwards (its root schema is additionalProperties: false) and
    # fails on every installation until the pin moves (#431, #441, #339).
    chart_version = lambda d: re.search(r"^version: (\S+)$", open(f"{d}/Chart.yaml").read(), re.M).group(1).strip("'\"")
    if chart_version(meta) != chart_version(connectivity):
        fail(f"the two charts of this repository carry different Chart.yaml versions: agent-platform {chart_version(meta)}, {CONNECTIVITY} {chart_version(connectivity)} — they are published off one tag as one version")
    conn_oci = off.get(("OCIRepository", f"{CONNECTIVITY}-{chart_version(meta)}"))
    if not conn_oci or f'semver: "{chart_version(meta)}"' not in conn_oci:
        fail(f"the connectivity OCIRepository {CONNECTIVITY}-{chart_version(meta)} does not carry the meta chart's own version {chart_version(meta)!r} (components.{CONNECTIVITY}.releasedWithChart, agent-platform.sourceName)")
    # The step's values and its chart version change in ONE HelmRelease spec
    # change: Helm applies the HelmRelease before the OCIRepository (kind order),
    # so with one source name for every version helm-controller applied a step's
    # new values to the previous chart, whose closed schema refused the key the
    # step added (#1019). The chartRef names the source of exactly this version.
    if f"chartRef:\n    kind: OCIRepository\n    name: {CONNECTIVITY}-{chart_version(meta)}\n" not in off[("HelmRelease", CONNECTIVITY)]:
        fail(f"the connectivity HelmRelease's chartRef does not name the OCIRepository of its exact version {CONNECTIVITY}-{chart_version(meta)}; new values would reach the previous chart (#1019)")
    # A published build: a pre-release stays (a dev build is one version for the two
    # charts), build metadata goes (helm-controller renders <version>+<oci digest>).
    with tempfile.TemporaryDirectory() as d:
        r = subprocess.run(["helm", "package", meta, "--version", "4.99.0-test.1+abc123", "-d", d], capture_output=True, text=True, check=False)
        if r.returncode != 0:
            fail(f"helm package of the meta chart failed:\n{r.stderr}")
        packaged = docs(render(f"{d}/agent-platform-4.99.0-test.1+abc123.tgz", ci))
        if 'semver: "4.99.0-test.1"' not in packaged.get(("OCIRepository", f"{CONNECTIVITY}-4.99.0-test.1"), ""):
            fail("the connectivity OCIRepository of a chart packaged as 4.99.0-test.1+abc123 is not named for and does not carry 4.99.0-test.1 (pre-release kept, build metadata dropped)")
        if f"name: {CONNECTIVITY}-4.99.0-test.1\n" not in packaged[("HelmRelease", CONNECTIVITY)]:
            fail("the connectivity HelmRelease of a chart packaged as 4.99.0-test.1+abc123 does not name the OCIRepository of 4.99.0-test.1")
        if ("OCIRepository", f"{CONNECTIVITY}-{chart_version(meta)}") in packaged:
            fail("a chart packaged at another version still renders the previous version's connectivity OCIRepository; the step would apply new values to it")
        if 'semver: ">=4.99.0-test.1 <5.0.0"' not in docs(render(f"{d}/agent-platform-4.99.0-test.1+abc123.tgz", ["--set", "gitops.self.enabled=true"]))[("OCIRepository", "t")]:
            fail("the self OCIRepository's derived range no longer floors at the chart's own version (agent-platform.chartVersion)")
    # A pin at the chart's own repository is the lagging pin; refused. The two
    # development shapes keep their knobs.
    pin = ["--set", f"components.{CONNECTIVITY}.versionRange=4.11.0"]
    render_fails(meta, [*ci, *pin], "released with this chart", "a versionRange on the connectivity component")
    if 'semver: "4.11.0"' not in docs(render(meta, [*ci, *pin, "--set", f"components.{CONNECTIVITY}.semverFilter=.*-dev\\.x\\..*"]))[("OCIRepository", f"{CONNECTIVITY}-4.11.0")]:
        fail("a connectivity versionRange together with a semverFilter (a dev channel) is not admitted")
    if 'semver: "4.11.0"' not in docs(render(meta, [*ci, *pin, "--set", f"components.{CONNECTIVITY}.repository=oci://registry.lab.svc:5000/charts"]))[("OCIRepository", f"{CONNECTIVITY}-4.11.0")]:
        fail("a connectivity versionRange together with another repository (a chart pushed by hand) is not admitted")
    print(f"ok: the connectivity OCIRepository carries the meta chart's own version and is named for it, the HelmRelease's chartRef naming that source ({chart_version(meta)} here; 4.99.0-test.1 for a build packaged as 4.99.0-test.1+abc123), the two Chart.yaml versions are one, a pin at the chart's repository is refused, a dev channel and another repository are admitted")

    # --- all on ---------------------------------------------------------------
    on_manifest = render(meta, [*ci, *ON, *[f"--set=components.{n}.enabled=true" for n in SWITCHES]])
    # the release objects only: a Helm hook (the serving teardown's, with the slice on) is no release object
    kinds = {m.group(1) for d in on_manifest.split("\n---\n") if "helm.sh/hook:" not in d for m in [re.search(r"^kind: (\S+)$", d, re.M)] if m}
    if kinds - {"OCIRepository", "HelmRelease"}:
        fail(f"the extras-on render is not a pure app-of-apps render: {sorted(kinds)}")
    on = docs(on_manifest)
    conn_on_values = hr_values(on[("HelmRelease", "agent-platform-connectivity")])
    ron = roster(conn_on_values)
    for name, (repo, deps, marker) in NEW.items():
        rng = floors.range_of(name, meta)
        oci = on.get(("OCIRepository", name))
        hr = on.get(("HelmRelease", name))
        if not oci or not hr:
            fail(f"components.{name}.enabled=true did not render one OCIRepository + one HelmRelease")
        if f"\n  url: {repo}/{name}\n" not in oci:
            fail(f"{name} OCIRepository url is not {repo}/{name}")
        if f'semver: "{rng}"' not in oci:
            fail(f"{name} OCIRepository does not carry versionRange {rng!r} as a value")
        if sorted(depends_on(hr)) != sorted(deps):
            fail(f"{name} dependsOn {depends_on(hr)}, expected {deps}")
        if "crds: " in hr:
            fail(f"{name} carries a crds: policy, but none of them ships a crds/ dir (CRDs are templates)")
        vals = hr_values(hr)
        if not re.search(r"^global:$", vals, re.M):
            fail(f"{name} release values carry no injected global (every one of their charts accepts it)")
        if marker and marker not in vals:
            fail(f"{name} release values lack the standalone default {marker!r}")
        if ron.get(name) is not True:
            fail(f"the roster forwarded to connectivity does not say {name}: enabled: true")
        if not re.search(rf"^{re.escape(name)}:", conn_on_values, re.M):
            fail(f"the {name} block did not reach the connectivity release (held back by omitKeys?); its wiring reads it")
        for key in WIRING_KEYS.get(name, []):
            if re.search(rf"^{re.escape(key)}:", vals, re.M):
                fail(f"{name} release values carry the wiring key {key}, which the {name} chart rejects; add it to components.{name}.omitKeys")
    for name in SWITCHES:
        for kind in ("OCIRepository", "HelmRelease"):
            if (kind, name) in on:
                fail(f"components.{name} is a feature switch (no chart:) but rendered a {kind}")
        if ron.get(name) is not True:
            fail(f"the roster forwarded to connectivity does not say {name}: enabled: true (a switch is forwarded like a component)")
        if not re.search(rf"^{re.escape(name)}:", conn_on_values, re.M):
            fail(f"the {name} block did not reach the connectivity release with the switch on; its wiring reads it")
    for consumer, deps in CONSUMERS.items():
        have = depends_on(on[("HelmRelease", consumer)])
        missing = [d for d in deps if d not in have]
        if missing:
            fail(f"{consumer} does not dependsOn {missing} with those components on (got {have})")
        forbidden = [d for d in NOT_CONSUMED.get(consumer, []) if d in have]
        if forbidden:
            fail(f"{consumer} dependsOn {forbidden}, which depend on it (their pods start against what its hooks mint) — a cycle helm-controller resolves into a deadlock")
    for name, (repo, deps) in LINE.items():
        rng = floors.range_of(name, meta)
        oci, hr = on.get(("OCIRepository", name)), on.get(("HelmRelease", name))
        if not oci or not hr:
            fail(f"components.{name} did not render one OCIRepository + one HelmRelease with the CI values")
        if f"\n  url: {repo}/{name}\n" not in oci:
            fail(f"{name} OCIRepository url is not {repo}/{name}")
        if f'semver: "{rng}"' not in oci:
            fail(f"{name} OCIRepository does not carry versionRange {rng!r} (the kagent API v2 line's range)")
    for pair in (("kagent", "kagent-crds"), ("substrate", "substrate-crds")):
        if len({floors.range_of(n, meta) for n in pair}) != 1:
            fail(f"components.{pair[0]} and components.{pair[1]} carry different ranges {[floors.range_of(n, meta) for n in pair]}; the two charts are one build of the line")
        if sorted(depends_on(hr)) != sorted(deps):
            fail(f"{name} dependsOn {depends_on(hr)}, expected {deps}")
    for name in MANAGERS:
        vals = hr_values(on[("HelmRelease", name)]) + "\n"
        if not re.search(rf"^kagent:\n(?:  .*\n)*?  apiVersion: {KAGENT_API_VERSION}$", vals, re.M):
            fail(f"{name} release values do not pin kagent.apiVersion: {KAGENT_API_VERSION} — left to `auto`, a pod that started under kagent 0.10 keeps v1alpha2 across the upgrade (giantswarm/agent-platform#401)")
    for (kind, name), doc in ((k, d) for k, d in on.items() if k[0] in ("OCIRepository", "HelmRelease")):
        want = "1m" if kind == "OCIRepository" else "10m"
        if f"\n  interval: {want}\n" not in doc:
            fail(f"{kind} {name} does not reconcile on {want} (gitops.sourceInterval for sources, gitops.interval for releases)")
    knobs = docs(render(meta, [*ci, "--set", "gitops.sourceInterval=30s", "--set", "gitops.interval=5m"]))
    for (kind, name), doc in ((k, d) for k, d in knobs.items() if k[0] in ("OCIRepository", "HelmRelease")):
        want = "30s" if kind == "OCIRepository" else "5m"
        if f"\n  interval: {want}\n" not in doc:
            fail(f"{kind} {name} does not follow {'gitops.sourceInterval' if kind == 'OCIRepository' else 'gitops.interval'}={want}")
    print(f"ok: the extras on — one OCIRepository + HelmRelease each, sources, ranges, defaults, global, CRD-before-CR dependsOn, blocks forwarded, wiring keys omitted, the switch renders no release; the kagent line and the managers on their ranges, the managers pinned to kagent.dev/{KAGENT_API_VERSION}; sources poll on gitops.sourceInterval, releases on gitops.interval")

    # --- the dev channel: semverFilter ----------------------------------------------
    check_semver_filters(meta, ci)
    check_gateway_api_crds(meta, ci)

    # --- the s3proxy façade's image (kagent.harness.snapshotStore.s3proxy) --------
    # An image, not a chart: the gsoci mirror of gaul/s3proxy, the same default in
    # both charts (the connectivity chart runs it, the meta chart forwards the
    # block), pinned by the BOM like a component.
    s3proxy_meta = yaml.safe_load(open(f"{meta}/values.yaml"))["kagent"]["harness"]["snapshotStore"]["s3proxy"]["image"]
    s3proxy_conn = yaml.safe_load(open(f"{connectivity}/values.yaml"))["kagent"]["harness"]["snapshotStore"]["s3proxy"]["image"]
    if s3proxy_meta != s3proxy_conn:
        fail(f"kagent.harness.snapshotStore.s3proxy.image differs between the charts: meta {s3proxy_meta}, connectivity {s3proxy_conn}")
    if not s3proxy_meta["repository"].startswith("gsoci.azurecr.io/giantswarm/"):
        fail(f"kagent.harness.snapshotStore.s3proxy.image.repository {s3proxy_meta['repository']!r} is not the gsoci mirror (gsoci.azurecr.io/giantswarm/s3proxy, giantswarm/retagger)")
    bom_s3proxy = yaml.safe_load(open(f"{meta}/examples/customer-bom.yaml"))
    for k in ("kagent", "harness", "snapshotStore", "s3proxy", "image", "tag"):
        bom_s3proxy = (bom_s3proxy or {}).get(k)
    if bom_s3proxy != s3proxy_meta["tag"]:
        fail(f"examples/customer-bom.yaml pins kagent.harness.snapshotStore.s3proxy.image.tag {bom_s3proxy!r}; the chart's default is {s3proxy_meta['tag']!r} — the BOM pins the façade's image like a component")
    # The façade's resources too: the connectivity chart's render refuses a block
    # without ephemeral-storage requests and limits (the emptyDirs' sizeLimit
    # follows the limit; Kyverno's require-emptydir-requests-and-limits, #438),
    # so the default the meta chart forwards must carry both, the same as the
    # connectivity chart's own.
    res_meta = yaml.safe_load(open(f"{meta}/values.yaml"))["kagent"]["harness"]["snapshotStore"]["s3proxy"]["resources"]
    res_conn = yaml.safe_load(open(f"{connectivity}/values.yaml"))["kagent"]["harness"]["snapshotStore"]["s3proxy"]["resources"]
    if res_meta != res_conn:
        fail(f"kagent.harness.snapshotStore.s3proxy.resources differs between the charts: meta {res_meta}, connectivity {res_conn}")
    for kind in ("requests", "limits"):
        if "ephemeral-storage" not in res_meta.get(kind, {}):
            fail(f"kagent.harness.snapshotStore.s3proxy.resources.{kind} carries no ephemeral-storage — the façade mounts emptyDirs, Kyverno's require-emptydir-requests-and-limits reports the pod without it (#438)")
    print("ok: the s3proxy façade's image is the gsoci mirror, the same default in both charts, pinned by the BOM; its resources the same default in both charts, ephemeral-storage requested and limited")

    # --- the BOM pins every one exactly ------------------------------------------
    bom_file = open(f"{meta}/examples/customer-bom.yaml").read()
    bom = docs(render(meta, [*ci, "-f", f"{meta}/examples/customer-bom.yaml", *ON]))
    if re.search(rf"^\s*{re.escape(CONNECTIVITY)}:", bom_file, re.M):
        fail(f"examples/customer-bom.yaml pins components.{CONNECTIVITY}: the wiring chart is released with the meta chart and follows its version (releasedWithChart) — a pin here lags the moment the meta chart moves")
    for name in (*NEW, *LINE):
        m = re.search(rf"^\s*{re.escape(name)}:\s*\{{\s*versionRange:\s*\"([^\"]+)\"\s*\}}", bom_file, re.M)
        if not m:
            fail(f"examples/customer-bom.yaml does not pin components.{name}.versionRange")
        pin = m.group(1)
        # Exact: X.Y.Z — the kagent and Substrate lines release stable semver of
        # their own — or a release candidate X.Y.Z-rc.N while the range's floor
        # is one; a dogfooding BOM may pin a line's dev build instead:
        # gitsemver 3's X.Y.Z-r<branch-hash>t<YYYYMMDDHHMMSS>h<sha7>, or the
        # superseded X.Y.Z-dev.<branch>.<date>.<time>.h<sha7> of a build made
        # before architect-orb 10.10.0, which the registry still holds.
        if not re.fullmatch(r"\d+\.\d+\.\d+(-rc\.\d+|-r[0-9a-f]{8}t\d{14}h[0-9a-f]{7}|-dev\.[a-z0-9-]+\.\d{4}-\d{2}-\d{2}\.\d{2}-\d{2}-\d{2}\.h[0-9a-f]{7})?", pin):
            fail(f"the BOM pin for {name} is not an exact version: {pin!r}")
        if f'semver: "{pin}"' not in bom[("OCIRepository", name)]:
            fail(f"the BOM pin {pin} for {name} did not reach its OCIRepository")
    kagent_pins = {re.search(rf"^\s*{n}:\s*\{{\s*versionRange:\s*\"([^\"]+)\"", bom_file, re.M).group(1) for n in ("kagent", "kagent-crds")}
    if len(kagent_pins) != 1:
        fail(f"the BOM pins kagent and kagent-crds to different releases {sorted(kagent_pins)}; the two charts are one build of the line")
    substrate_pins = {re.search(rf"^\s*{n}:\s*\{{\s*versionRange:\s*\"([^\"]+)\"", bom_file, re.M).group(1) for n in ("substrate", "substrate-crds")}
    if len(substrate_pins) != 1:
        fail(f"the BOM pins substrate and substrate-crds to different builds {sorted(substrate_pins)}; the two charts are one build of the Substrate line")
    substrate_pin = floors.floor("substrate", meta)
    worker_image = f"{WORKER_IMAGE_REPOSITORY}:{substrate_pin}"
    if re.search(r"^\s*workerImage:\s*(?!\"\"$|''$)\S+$", open(f"{meta}/values.yaml").read(), re.M):
        fail("kagent.substrateWorkerPool.workerImage is set in values.yaml; the chart derives the worker from components.substrate.versionRange's floor, the key stays empty here (#466)")
    if not re.search(rf"^  workerImage: {re.escape(worker_image)}$", hr_values(on[("HelmRelease", "kagent")]), re.M):
        fail(f"the kagent release does not carry substrateWorkerPool.workerImage {worker_image!r}, the worker of the Substrate release the chart pins (the floor of components.substrate.versionRange) — the worker and the atelet are one Substrate release (#466)")
    if not re.search(r"^  backupNamespace: kagent$", hr_values(on[("HelmRelease", "kagent-crds")]), re.M):
        fail("the kagent-crds release does not carry conversion.backupNamespace kagent, the kagent namespace: in the release namespace muster's Secret admission policy refuses the CR backup")
    own = docs(render(meta, [*ci, *ON, "--set", "kagent-crds.conversion.backupNamespace=elsewhere"]))
    if not re.search(r"^  backupNamespace: elsewhere$", hr_values(own[("HelmRelease", "kagent-crds")]), re.M):
        fail("an own kagent-crds.conversion.backupNamespace does not reach the kagent-crds release")
    if substrate_pins != {substrate_pin}:
        fail(f"the Substrate pin is not one version: the floor of components.substrate.versionRange {substrate_pin!r}, the BOM {sorted(substrate_pins)} — the two Substrate charts and the derived worker image are one release of the line")
    print(f"ok: the customer BOM pins the extras, the kagent line and the managers exactly, and not the wiring chart; the kagent release's worker image is {worker_image}, the chart's own Substrate pin")

    # --- the forwarded tree validates against the connectivity chart --------------
    # The meta chart's defaults plus the one input every render needs; the CI
    # values would trip connectivity's ingress guards, which is not the point.
    # With the extras (and the modelServing switch) on, the wiring needs the
    # quick-start inputs Backstage takes by design: global.domain, global.identity
    # and a public Gateway for its route.
    quickstart = [
        "--set", "global.domain=example.com",
        "--set", "global.identity.issuerUrl=https://dex.example.com",
        "--set", "global.identity.clientId=agent-platform",
        "--set", "global.identity.existingSecret=agent-platform-idp",
        "--set", "global.gatewayApi.parentRefs[0].name=gw",
        "--set", "global.gatewayApi.parentRefs[0].namespace=gw-system",
    ]
    switches_on = [f"--set=components.{n}.enabled=true" for n in SWITCHES]
    for label, extra in (("off", []), ("on", [*ON, *switches_on, *quickstart])):
        tree = hr_values(docs(render(meta, [*PARENT_REF, *extra]))[("HelmRelease", "agent-platform-connectivity")])
        with tempfile.NamedTemporaryFile("w", suffix=".yaml", delete=False) as f:
            f.write(tree)
        render(connectivity, ["-f", f.name])
    print("ok: the forwarded values tree (roster included) validates against the connectivity chart, the extras off and on (with the wiring's quick-start inputs)")

    # --- schema symmetry ------------------------------------------------------------
    # gitops is never forwarded; a block named in the connectivity entry's omitKeys
    # is held back (the flux-engine subchart's values; the extras' blocks of the
    # standalone's extras are forwarded — the connectivity chart reads them).
    omit = re.search(r"^    omitKeys:\n((?:      .*\n)+)", open(f"{meta}/values.yaml").read()[open(f"{meta}/values.yaml").read().index("  agent-platform-connectivity:"):], re.M)
    held = set(re.findall(r"^      - (\S+)$", omit.group(1), re.M)) if omit else set()
    meta_keys = set(json.load(open(f"{meta}/values.schema.json"))["properties"]) - {"gitops"} - held
    conn_keys = set(json.load(open(f"{connectivity}/values.schema.json"))["properties"])
    extra = sorted(meta_keys - conn_keys)
    if extra:
        fail(
            "meta-chart top-level keys the connectivity schema does not declare: "
            + ", ".join(extra)
            + ". forwardAllValues hands them to the connectivity release, whose root schema is "
            "additionalProperties: false — declare them in the connectivity values.yaml (skipProperties) "
            "or hold them back with components.agent-platform-connectivity.omitKeys"
        )
    for name in NEW:
        if name not in conn_keys:
            fail(f"connectivity values.yaml does not declare the {name} block")
    print("ok: every meta top-level key is declared by the connectivity schema; the extras' blocks included")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1], sys.argv[2]))
