#!/usr/bin/env python3
"""Assert the kagent component's wiring: the kagent line's charts on their release
range, one build of the line, flat forwarded values with no umbrella-only key.

The kagent chart (upstream's, from the line giantswarm/kagent-upstream) takes
its keys at the chart root and validates nothing, so the meta-package forwards
the block un-nested, drops its own keys from it, and names one build of the line
in three places that have to agree. The mistakes below fail only at reconcile
time, in the child HelmRelease or in the running controller:

  * putting `valuesKey: kagent` back, which nests the block under a key the
    chart never reads;
  * forwarding an umbrella-only key, one the connectivity chart reads under
    `.Values.kagent` and the kagent chart does not define (controllerRoute,
    uiRoute, harness, remoteMcpServers, serviceMonitor,
    oauth2ProxyIngress, ...), or the component toggle `enabled` — a chart
    without a schema carries them on silently. The list is derived from the
    connectivity templates, so a new wiring key must be added to
    `components.kagent.omitKeys` before this passes;
  * dropping `fullnameOverride` or `namespaceOverride`, which the chart AND the
    connectivity chart read, so the two would name different objects; or
    anything but `providers: false`, which keeps the chart from rendering its
    own default-model-config;
  * a range that admits the line's dev builds, or upstream's next minor, or
    that Flux (Masterminds semver) would not match the line's stable releases against;
  * a kagent-crds source that differs from kagent's, a kagent release that does
    not come after its CRDs, a `crds:` policy on a chart whose CRDs are
    templates, `global` injected into a chart that reads none;
  * an image tag the chart would fall back to (`.Chart.Version`, which under
    helm-controller is `<version>+<digest>`) — since 4.8.0 nothing here names a
    build: the chart stamps its tag and digests, a forwarded tag, workerImage or
    Harness digest is the fault; a range whose floor predates the stamps, or
    upstream versions of the line;
  * the retired 0.10 keys: the ten bundled example agents (dead keys on the
    line — the chart ships none), the `METRICS_*` controller env and a metrics
    Service to a port the line's controller never serves;
  * a kagent release that opts out of helm-controller's take-ownership default
    (install/upgrade disableTakeOwnership) or carries a `takeOwnership` key the
    HelmRelease CRD does not know: the 4.8.0 upgrade adopts the platform Harness
    the connectivity chart (through 4.7.19) left in place through helm.sh/resource-policy: keep
    (giantswarm/agent-platform#406 step 2);
  * a kagent, muster or kserve-runtime-configs release without drift detection
    (spec.driftDetection.mode: enabled): a plain reconcile of an unchanged release reports "in-sync", so the
    platform Harness a consumer skipping 4.7.19 loses on the 4.8.0 upgrade would
    stay deleted until a values change or a forced reconcile
    (giantswarm/agent-platform#409), and a muster CiliumNetworkPolicy left
    drifted by the agentic-platform -> agent-platform rename would stay drifted
    across every upgrade (giantswarm/agent-platform#287), and a well-known
    LLMInferenceServiceConfig gone missing would stay missing
    (giantswarm/agent-platform#508); or drift detection on
    another release by default — a decision per release, its objects must
    tolerate the re-apply.

Reads a rendered meta-package manifest (the CI values: kagent on). Deliberately
stdlib-only: the CI image has no PyYAML.
"""

import pathlib
import re
import sys

import fluxsemver

VALUES_INDENT = "    "
UMBRELLA_VALUES = pathlib.Path("helm/agent-platform/values.yaml")
CONNECTIVITY_TEMPLATES = pathlib.Path("helm/agent-platform-connectivity/templates")
# Keys the connectivity chart reads under .Values.kagent that ARE upstream kagent
# keys, so they must keep being forwarded. Everything else it reads there is
# umbrella-only and must be in omitKeys.
# `controller` is read for controller.auth.userIdClaim: the claim the kagent
# controller derives the caller from (AUTH_USER_ID_CLAIM) is also the claim the
# gateway's identity transformation copies into x-user-id (ONE value).
# substrateWorkerPool and harness are the kagent chart's: it renders the WorkerPool and,
# since 4.8.0, the platform Harness (harness.create) from them. otel is the kagent
# chart's exporter configuration (the controller ConfigMap); the connectivity chart
# reads the same endpoints for the OTLP egress of the controller and of the actors'
# egress gateway (agent-platform.kagent.otlpTargets, giantswarm/agent-platform#456).
UPSTREAM_KEYS = {"fullnameOverride", "namespaceOverride", "controller", "substrateWorkerPool", "harness", "harnesses", "otel", "config"}
KAGENT_READ = re.compile(r'\.Values\.kagent\.([A-Za-z0-9_-]+)|dig "([A-Za-z0-9_-]+)"[^\n]*\.Values\.kagent\b')

LINE_REPOSITORY = "oci://gsoci.azurecr.io/giantswarm/kagent/helm"
LINE_IMAGES = "giantswarm/kagent"
# What the release range must admit and refuse, by shape: the line's releases
# of the pinned minor — the floor and its patches, which never change a runtime
# contract — and nothing else: not the line's dev builds in gitsemver 3's
# shape (X.Y.Z-r588f3d76t<time>h<sha>, which sorts above the `-gs.N` and
# `-dev.` prereleases of its X.Y.Z) nor in the superseded one (Masterminds skips
# every prerelease while no bound of the range carries one — and evaluates them
# all once one does, so a `-0` anywhere in the range is refused), not the last release
# of the former coupled `-gs.N` scheme, not the next minor (a re-pin onto
# another upstream release) or its release candidates, not the next major.
ADMITTED = ["{floor}", "{floor_patch}", "{floor_patch_tenfold}"]
REFUSED = ["{last_coupled}",
           "{floor_base}-r588f3d76t20260924050320h8e763ab", "{floor_patch}-r588f3d76t20260924050320h8e763ab",
           "{floor_base}-dev.giantswarm.2026-09-19.00-00-00.h0000000", "{floor_patch}-dev.giantswarm.2026-09-19.00-00-00.h0000000",
           "{next_minor}-rc.1", "{next_minor}", "{next_major}"]
STABLE_FLOOR = "1.0.0"  # the line's first release of its own stable semver
# agent-platform.releaseTagFilter: stable releases and release candidates, the
# filter a release candidate's floor renders.
RELEASE_TAG_FILTER = r"^v?[0-9]+\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?$"
LAST_COUPLED = "0.11.0-gs.22"  # the line's last release under the coupled scheme, below every stable range
EXAMPLE_AGENTS = ["k8s-agent", "kgateway-agent", "istio-agent", "promql-agent", "observability-agent",
                  "argo-rollouts-agent", "helm-agent", "cilium-policy-agent", "cilium-manager-agent", "cilium-debug-agent"]


def fail(msg: str) -> None:
    sys.exit(f"FAIL: {msg}")


def documents(manifest: str) -> dict[tuple[str, str], list[str]]:
    out = {}
    for doc in manifest.split("\n---\n"):
        lines = doc.split("\n")
        kind = next((l[len("kind: "):] for l in lines if l.startswith("kind: ")), None)
        name = next((l[len("  name: "):] for l in lines if l.startswith("  name: ")), None)
        if kind and name:
            out[(kind, name)] = lines
    return out


def forwarded_values(lines: list[str]) -> dict[str, list[str]]:
    """The spec.values block, as top-level key -> its nested lines (stripped)."""
    values: dict[str, list[str]] = {}
    key = None
    for line in lines[lines.index("  values:") + 1 :]:
        if line and not line.startswith(VALUES_INDENT):
            break
        if line.startswith(VALUES_INDENT) and not line[len(VALUES_INDENT)].isspace():
            key = line.strip().rstrip(":").split(":")[0]
            values[key] = [line.strip()]
        elif key:
            values[key].append(line.strip())
    return values


def scalar(lines: list[str], key: str) -> str:
    """The value of `key: value` among stripped lines, unquoted; "" when absent."""
    for line in lines:
        m = re.match(rf"^{re.escape(key)}: (.+)$", line)
        if m:
            return m.group(1).strip().strip('"')
    return ""


def source(lines: list[str]) -> tuple[str, str, str]:
    text = "\n".join(lines)
    url = re.search(r"^  url: (\S+)$", text, re.M).group(1)
    semver = re.search(r'^    semver: "([^"]+)"$', text, re.M).group(1)
    flt = re.search(r'^    semverFilter: "(.*)"$', text, re.M)
    return url, semver, flt.group(1).replace("\\\\", "\\") if flt else ""


def depends_on(lines: list[str]) -> list[str]:
    text = "\n".join(lines)
    m = re.search(r"^  dependsOn:\n((?:    - name: \S+\n)+)", text + "\n", re.M)
    return re.findall(r"- name: (\S+)", m.group(1)) if m else []


def connectivity_reads() -> set[str]:
    """Every key the connectivity chart reads under .Values.kagent."""
    keys: set[str] = set()
    for path in CONNECTIVITY_TEMPLATES.rglob("*"):
        if not path.is_file():
            continue
        for direct, dug in KAGENT_READ.findall(path.read_text(encoding="utf-8")):
            keys.add(direct or dug)
    return keys


def omit_keys() -> set[str]:
    """components.kagent.omitKeys, read from the umbrella values without PyYAML."""
    lines = UMBRELLA_VALUES.read_text(encoding="utf-8").split("\n")
    start = lines.index("  kagent:  # @schema additionalProperties: true")
    keys: set[str] = set()
    collecting = False
    for line in lines[start + 1 :]:
        if line.startswith("  ") and not line.startswith("   ") and line.strip():
            break
        if line.strip() == "omitKeys:":
            collecting = True
            continue
        if collecting:
            if line.startswith("      - "):
                keys.add(line.strip()[2:])
            elif line.strip().startswith("#"):
                continue  # a comment between entries
            else:
                collecting = False
    return keys


def connectivity_block(conn: list[str], block: str) -> str:
    """One top-level block of the values forwarded to the connectivity release,
    de-indented to the shape the connectivity chart sees (nested keys keep two
    spaces per level)."""
    lines = conn[conn.index("  values:") + 1 :]
    start = lines.index(f"    {block}:") + 1
    body = []
    for line in lines[start:]:
        if line.startswith("    ") and not line[4].isspace():
            break
        body.append(line[4:])
    return "\n".join(body) + "\n"


def check_forwarded_block(values: dict[str, list[str]], omitted: set[str]) -> None:
    umbrella_only = connectivity_reads() - UPSTREAM_KEYS
    missing = sorted(umbrella_only - omitted)
    if missing:
        fail(f"the connectivity chart reads kagent.{', kagent.'.join(missing)} but components.kagent.omitKeys "
             "does not drop them; the kagent chart has no schema and would carry them on silently")
    if "kagent" in values:
        fail("kagent values still nested under a kagent key; the chart takes its keys at the root")
    # harnesses is omitted as this chart's list and written back as the kagent
    # chart's harnesses map (agent-platform.kagent.harnesses).
    for key in sorted((omitted - {"harnesses"}) | {"enabled"}):
        if key in values:
            fail(f"`{key}` forwarded to the kagent chart, which does not read it (an umbrella-only key)")
    if "fullnameOverride" not in values or "namespaceOverride" not in values:
        fail("kagent values lost fullnameOverride or namespaceOverride, which the connectivity chart also reads")
    if scalar(values.get("providers", []), "providers") != "false":
        fail("kagent values do not carry providers: false; the kagent chart would render its own default-model-config")
    print("ok: forwarded kagent values are flat, carry no umbrella-only key, keep the shared keys")


def check_one_build(values: dict[str, list[str]], kagent_range: str, conn_kagent: str, substrate_range: str) -> None:
    if scalar(values.get("registry", []), "registry") != "gsoci.azurecr.io":
        fail("kagent.registry is not gsoci.azurecr.io (the line's release images are copied under their upstream path, "
             "gsoci.azurecr.io/giantswarm/kagent/<image>, giantswarm/retagger#1229; giantswarm/agent-platform#580)")
    controller = values.get("controller", [])
    # The controller is the kagent-extensions binary the line publishes beside
    # its own controller, from the same build.
    if f"repository: {LINE_IMAGES}/controller-extensions" not in controller:
        fail(f"kagent.controller.image.repository is not {LINE_IMAGES}/controller-extensions (the line's image)")
    if "agentImage:" in controller:
        fail("kagent.controller.agentImage forwarded; the 2.0 chart takes the Harness images from config.harnessImages")
    if "enabled: false" not in values.get("ui", []):
        fail("kagent.ui.enabled is not false; the platform runs no kagent UI")
    migration = values.get("migrationJob", [])
    if "enabled: true" not in migration or f"repository: {LINE_IMAGES}/controller" not in migration:
        fail(f"kagent.migrationJob is not on with {LINE_IMAGES}/controller; the controller-extensions binary refuses --migrate-only")
    if "tag" in values:
        fail("kagent.tag forwarded to the kagent chart; the line stamps the build's image tag into the chart at publish, "
             "an override here would pin every release the range admits to one build")
    if fluxsemver.parse(kagent_range.split()[0].lstrip(">=")) < fluxsemver.parse(STABLE_FLOOR):
        fail(f"components.kagent.versionRange {kagent_range!r} admits a release of the former coupled scheme (vX.Y.Z-gs.N), which the "
             f"line publishes no more; its stable releases begin at {STABLE_FLOOR}, and every one of them carries the stamps (tag, "
             "controller.agentImage.digest, harness.create, the kagent-images ConfigMap) and a Harness template that drops an "
             "empty-valued selector label (giantswarm/agent-platform#418)")
    # The worker image is the meta chart's derivation from its own Substrate pin
    # (giantswarm/agent-platform#466; tests/verify-worker-image.py holds the rule).
    worker = re.search(r"^workerImage: gsoci\.azurecr\.io/giantswarm/substrate/ateworker-gvisor:(\S+)$", "\n".join(values.get("substrateWorkerPool", [])), re.M)
    if not worker:
        fail("kagent.substrateWorkerPool.workerImage is not forwarded as gsoci.azurecr.io/giantswarm/substrate/ateworker-gvisor:<the floor of "
             "components.substrate.versionRange>; the chart derives the worker from its own Substrate pin so the worker and the atelet "
             "are one Substrate release whatever kagent build the range admits (giantswarm/agent-platform#466)")
    if worker.group(1) != substrate_range.split()[0].lstrip(">="):
        fail(f"kagent.substrateWorkerPool.workerImage tag {worker.group(1)!r} is not the floor of the substrate OCIRepository's range "
             f"{substrate_range!r}; the worker follows the chart's Substrate pin (giantswarm/agent-platform#466)")
    if "harness" in values:
        fail("kagent.harness forwarded; the 2.0 chart reads the harnesses map (tests/verify-kagent-harness.py)")
    harnesses = "\n".join(values.get("harnesses", []))
    if "snapshotLocation: " not in harnesses or "name: kagent" not in harnesses:
        fail(f"kagent.harnesses lacks the platform Harness kagent or its snapshot location\n{harnesses}")
    if "KAGENT_PROPAGATE_TOKEN" in harnesses:
        fail(f"a Harness carries KAGENT_PROPAGATE_TOKEN: a runtime re-emits the caller's token on every MCP call (giantswarm/giantswarm#38993)\n{harnesses}")
    pool = scalar(values.get("substrateWorkerPool", []), "name")
    if not pool:
        fail("kagent.substrateWorkerPool.name is empty; the Harness's workerPoolRef defaults to it")
    config = "\n".join(values.get("config", []))
    if "apiEndpoint: dns:///api.ate-system.svc:443" not in config or "routerUrl: https://" not in config:
        fail(f"kagent.config.substrate lacks the ate-api endpoint or the router's https URL; the router admits mTLS clients only\n{config}")
    if "substrate:" in "\n".join(controller).split("substrateClientCertificate")[0]:
        fail("kagent.controller.substrate forwarded; the 2.0 chart reads config.substrate")
    print(f"ok: one build of the line, named by the chart — no tag, no Harness digest forwarded; the harnesses map forwarded; config.substrate on mTLS; WorkerPool {pool}")


def check_sources(docs, kagent_range: str) -> None:
    floor = kagent_range.split()[0].lstrip(">=")
    rc_floor = floor != fluxsemver.base(floor)
    for name in ("kagent", "kagent-crds"):
        url, semver, filtered = source(docs[("OCIRepository", name)])
        if url != f"{LINE_REPOSITORY}/{name}":
            fail(f"{name} OCIRepository url is {url}, not {LINE_REPOSITORY}/{name} (the line's charts)")
        if semver != kagent_range:
            fail(f"{name} OCIRepository range is {semver!r}; kagent and kagent-crds are one build of the line and share {kagent_range!r}")
        if filtered != (RELEASE_TAG_FILTER if rc_floor else ""):
            fail(f"{name} OCIRepository semverFilter is {filtered!r}; the release range selects releases, a filter is a consumer's dev-channel knob — but a release candidate's floor, which renders the release tag filter {RELEASE_TAG_FILTER!r}")
    if not re.fullmatch(r">=\d+\.\d+\.\d+(-rc\.\d+)? <\d+\.\d+\.0(-0)?", kagent_range) or rc_floor != kagent_range.endswith("-0"):
        fail(f"components.kagent.versionRange {kagent_range!r} is not `>=X.Y.Z <X.(Y+1).0` or a release candidate's floor `>=X.Y.Z-rc.N <X.(Y+1).0-0`: Flux's Masterminds semver evaluates every prerelease against a range as soon as one bound carries one, so any other prerelease bound puts installations on the line's dev builds or the next minor's candidates")
    base = fluxsemver.base(floor)
    major, minor, patch = (int(x) for x in base.split("."))
    shapes = {"floor": floor, "floor_base": base, "floor_patch": f"{major}.{minor}.{patch + 7}", "floor_patch_tenfold": f"{major}.{minor}.{patch + 10}",
              "last_coupled": LAST_COUPLED, "next_minor": f"{major}.{minor + 1}.0", "next_major": f"{major + 1}.0.0"}

    def resolves(v: str) -> bool:
        return (not rc_floor or re.search(RELEASE_TAG_FILTER, v) is not None) and fluxsemver.satisfies(v, kagent_range)

    for template in ADMITTED:
        v = template.format(**shapes)
        if not resolves(v):
            fail(f"components.kagent.versionRange {kagent_range!r} does not admit {v} (a release of the line's pinned upstream version)")
    for template in REFUSED:
        v = template.format(**shapes)
        if resolves(v):
            fail(f"components.kagent.versionRange {kagent_range!r} admits {v}; the range must select the line's releases of one upstream version only")
    deps = depends_on(docs[("HelmRelease", "kagent")])
    for dep, why in (("kagent-crds", "its CRDs are their own chart"), ("substrate-crds", "its WorkerPool is an ate.dev CR"),
                     ("substrate", "the controller dials ate-api and routes through atenet"),
                     ("agent-platform-connectivity", "its hooks mint the CNPG connection Secret the controller starts against")):
        if dep not in deps:
            fail(f"the kagent release does not dependsOn {dep} ({why})")
    crds = docs[("HelmRelease", "kagent-crds")]
    if any(line.strip().startswith("crds: ") for line in crds):
        fail("kagent-crds carries a crds: policy, but its CRDs are templates (the kserve-llmisvc-crd shape)")
    crds_values = forwarded_values(crds)
    if "global" in crds_values:
        fail("global injected into kagent-crds, which reads none (components.kagent-crds.injectGlobal must be false)")
    if "enabled: true" not in crds_values.get("conversion", []):
        fail("kagent-crds.conversion.enabled is not true: the CRs of the 1.x line are converted by the kagent-crds release")
    print(f"ok: kagent + kagent-crds from {LINE_REPOSITORY} on {kagent_range!r} (admits {', '.join(t.format(**shapes) for t in ADMITTED)}; "
          f"refuses the dev builds, {shapes['last_coupled']}, {shapes['next_minor']} and {shapes['next_major']}); kagent after kagent-crds; CRDs as templates, the CR conversion on")


def check_retired_keys(values: dict[str, list[str]], conn_kagent: str) -> None:
    left = [k for k in EXAMPLE_AGENTS if k in values]
    if left:
        fail(f"the 0.10 wrapper's bundled example agents are still forwarded: {', '.join(left)}; the line ships none")
    controller = "\n".join(values.get("controller", []))
    if not re.search(r"^metrics:\n(?:.*\n)*?enabled: true$", controller, re.M):
        fail("kagent.controller.metrics.enabled is not true; the chart's knob is what renders the metrics Service and the ServiceMonitor over it")
    if "skillsInitImage" in controller:
        fail("kagent.controller.skillsInitImage forwarded; the line has no skills-init image")
    if re.search(r"^  serviceMonitor:$", conn_kagent, re.M):
        fail("kagent.serviceMonitor is still forwarded to the connectivity chart; the controller's monitor is the kagent chart's own (controller.metrics.serviceMonitor)")
    print("ok: no example agent, the controller's metrics and its own ServiceMonitor on")


def check_substrate_pins(docs) -> None:
    """The substrate release takes atelet's pinned runtime images from the kagent release's
    ConfigMap (valuesFrom, optional — it installs before kagent renders it) and carries no
    pinnedImages of its own by default: Flux lets spec.values win over valuesFrom."""
    hr = "\n".join(docs[("HelmRelease", "substrate-atelet")])
    if not re.search(r"^  valuesFrom:\n\s+- kind: ConfigMap\n\s+name: kagent-images\n\s+optional: true\n\s+valuesKey: substrate-values\.yaml$", hr, re.M):
        fail("the substrate-atelet release does not read the kagent release's ConfigMap kagent-images (key substrate-values.yaml, optional) through valuesFrom")
    if "pinnedImages:" in hr:
        fail("the substrate-atelet release carries atelet.imageCache.pinnedImages in spec.values by default; it would shadow the ConfigMap's set")
    if any(l.startswith("  postRenderers:") for l in docs[("HelmRelease", "kagent")]):
        fail("the kagent release moves an object with a postRenderer although its HelmRelease and its release share a namespace")
    print("ok: the substrate-atelet release pins atelet's runtime images from the kagent release's ConfigMap kagent-images, nothing of its own by default")


def check_take_ownership(docs) -> None:
    """The kagent release keeps helm-controller's take-ownership default: neither install nor
    upgrade sets disableTakeOwnership (giantswarm/agent-platform#406 step 2): from 4.8.0 the
    kagent chart renders the platform Harness the connectivity chart renders today; the object
    stayed through connectivity's helm.sh/resource-policy: keep (4.7.19) and the
    kagent release adopts it. HelmRelease v2 has no opt-in field — a `takeOwnership` key is not
    in the CRD schema and fails the server-side apply — so the assertion is on the opt-out."""
    text = "\n".join(docs[("HelmRelease", "kagent")]) + "\n"
    for phase in ("install", "upgrade"):
        m = re.search(rf"^  {phase}:\n((?:    .*\n)+)", text, re.M)
        block = m.group(1) if m else ""
        if re.search(r"^    disableTakeOwnership: true$", block, re.M):
            fail(f"the kagent release's {phase} sets disableTakeOwnership: true — the 4.8.0 upgrade must adopt the Harness the connectivity release leaves behind")
        if re.search(r"^    takeOwnership:", block, re.M):
            fail(f"the kagent release's {phase} carries takeOwnership — not a HelmRelease v2 field (the CRD knows disableTakeOwnership only); the apply fails on it")
    print("ok: the kagent release keeps helm-controller's take-ownership default (no disableTakeOwnership, no invented takeOwnership) on install and upgrade")


# release -> why it carries spec.driftDetection.mode: enabled. Every other
# release keeps helm-controller's default (disabled).
DRIFT_DETECTION = {
    "kagent": "a platform Harness deleted on the 4.8.0 skip path would stay deleted until a values change or a forced "
              "reconcile (giantswarm/agent-platform#409)",
    "muster": "a CiliumNetworkPolicy the agentic-platform -> agent-platform rename left pointing at the old namespace "
              "would stay drifted across every upgrade, with muster's egress to Valkey denied "
              "(giantswarm/agent-platform#287)",
    "kserve-runtime-configs": "a well-known LLMInferenceServiceConfig that went missing (a torn-down slice's controller "
                              "finished deleting it under a release it had adopted) would stay missing, the release "
                              "in-sync, every LLMInferenceService composed from it ConfigNotFound "
                              "(giantswarm/agent-platform#508)",
    "substrate-podcert": "the podcertificate-controller the substrate release removes on its move from 1.x, after this "
                         "release took it over, would stay missing and no Substrate pod would get a certificate",
    "substrate-atelet": "the atelet DaemonSet the substrate release removes on its move from 1.x, after this release took "
                        "it over, would stay missing and no node would place an actor",
}


def check_drift_detection(docs) -> None:
    """The kagent, muster and kserve-runtime-configs releases detect and correct drift
    (giantswarm/agent-platform#409, #287, #508): with spec.driftDetection.mode: enabled
    helm-controller re-applies, on every reconcile, what differs from the release manifest or
    is missing — the platform Harness a skipped 4.7.19 loses on the 4.8.0 upgrade, and a
    muster object an operator or a rename edited away from its manifest, a well-known
    LLMInferenceServiceConfig deleted from under its release — as a server-side
    apply, with no forced reconcile and no Helm revision. Off (helm-controller's default) a
    plain reconcile of the unchanged release reports in-sync and corrects nothing; Helm's
    three-way merge does not correct it either, because it only patches what changed between
    two release manifests. Per release, not fleet-wide: every other component keeps the
    default until its objects are known to tolerate the re-apply, so a driftDetection block
    on another release is a deliberate values change, never a side effect of these three."""
    for (kind, name), lines in docs.items():
        if kind != "HelmRelease":
            continue
        text = "\n".join(lines) + "\n"
        m = re.search(r"^  driftDetection:\n((?:    .*\n)+)", text, re.M)
        if name in DRIFT_DETECTION:
            if not m or not re.search(r"^    mode: enabled$", m.group(1), re.M):
                fail(f"the {name} release does not carry spec.driftDetection.mode: enabled — {DRIFT_DETECTION[name]}")
        elif m:
            fail(f"the {name} release carries spec.driftDetection by default; drift detection is decided per release "
                 f"(components.<name>.driftDetection), today {', '.join(sorted(DRIFT_DETECTION))} only")
    print(f"ok: the {', '.join(sorted(DRIFT_DETECTION))} releases detect and correct drift "
          "(spec.driftDetection.mode: enabled); no other release does by default")


def main(path: str) -> int:
    docs = documents(open(path, encoding="utf-8").read())
    for kind, name in (("HelmRelease", "kagent"), ("HelmRelease", "kagent-crds"), ("OCIRepository", "kagent"),
                       ("OCIRepository", "kagent-crds"), ("HelmRelease", "agent-platform-connectivity"), ("HelmRelease", "substrate"),
                       ("OCIRepository", "substrate")):
        if (kind, name) not in docs:
            fail(f"no {name} {kind} in the render")
    values = forwarded_values(docs[("HelmRelease", "kagent")])
    _, kagent_range, _ = source(docs[("OCIRepository", "kagent")])
    _, substrate_range, _ = source(docs[("OCIRepository", "substrate")])
    conn = docs[("HelmRelease", "agent-platform-connectivity")]
    conn_kagent = connectivity_block(conn, "kagent")
    check_forwarded_block(values, omit_keys())
    check_sources(docs, kagent_range)
    check_one_build(values, kagent_range, conn_kagent, substrate_range)
    check_retired_keys(values, conn_kagent)
    check_substrate_pins(docs)
    check_take_ownership(docs)
    check_drift_detection(docs)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
