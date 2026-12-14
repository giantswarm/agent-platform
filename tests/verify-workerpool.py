#!/usr/bin/env python3
"""Assert the Substrate WorkerPool reaches the cluster as written and is guarded
(giantswarm/agent-platform#457, #472).

One WorkerPool runs one CPU FEATURE SET: an actor's golden snapshot is a gVisor
checkpoint that restores only on a host whose CPU offers every feature the
checkpoint recorded. The pin is `kagent.substrateWorkerPool.template.nodeSelector`
— the architecture by default, and on CAPA (Karpenter) the vendor and the CPU
generation an installation sets through its values (the fleet template renders
`karpenter.k8s.aws/instance-cpu-manufacturer` and `instance-generation`). The
meta chart forwards the map to the kagent release, the kagent chart renders it
verbatim into WorkerPool.spec.template (toYaml). Nothing in the lab exercises the
labels (kind has no Karpenter), so this is where the pin is proven:
  - the default forwards the architecture alone, no annotation, no spread key;
  - an installation's three-label pin reaches the kagent release verbatim, every
    value a string, nothing else in the map;
  - a value that is not a string (`instance-generation: 6` unquoted, which the
    apiserver refuses on apply — map[string]string — long after a silent render)
    fails the render naming the key;
  - the kagent chart the range resolves to renders the forwarded values into ONE
    WorkerPool named substrateWorkerPool.name whose spec.template.nodeSelector is
    the pin, unchanged, next to the forwarded resources.

The one pool is also the platform's failure domain (#472):
  - the two Karpenter knobs of the template — `annotations` karpenter.sh/do-not-
    disrupt and `nodeSelector` karpenter.sh/capacity-type — reach the kagent
    release and the resolved kagent chart's WorkerPool verbatim (they are unset
    by default; an installation sets them);
  - `topologySpreadConstraints` and `podAntiAffinity` are PRUNED SILENTLY by the
    WorkerPool CRD of every Substrate release before the line's 1.0.0 (a structural
    schema): the render refuses them naming the key, the floor and the range
    while components.substrate.versionRange's floor is below the release that
    carries the fields (agent-platform.substrate.workerPoolSpreadFloor in
    _helpers.tpl — read from that file here; an EMPTY floor would refuse the two
    keys unconditionally), and forwards them verbatim from it on;
  - any other key WorkerPool.spec.template does not have is refused too (a typo
    would be pruned in silence);

Workers only where atelet runs (#756): from the Substrate release that carries
WorkerPool.spec.template.podAffinity (agent-platform.substrate.workerPoolAffinityFloor
in _helpers.tpl, read from that file here) the template carries the required
affinity to the atelet pod on the worker's node, derived by the meta chart and
rendered by the resolved kagent chart; below that release the derived term is
absent and an installation's own podAffinity is refused; from it on an
installation's own podAffinity stands verbatim instead of the derived term.
  - the worker PodDisruptionBudget (kagent.substrateWorkerPool.podDisruptionBudget,
    on by default) renders from the connectivity chart OF THE WORKING TREE with
    the values the meta chart forwards to that release — named after the pool, in
    the kagent namespace, selecting ate.dev/worker-pool: <pool>, maxUnavailable 1,
    AlwaysAllow — is gone with enabled: false, and never reaches the kagent
    release (components.kagent.omitKeys).

Workers above the default priority (#999): the connectivity chart OF THE WORKING
TREE renders the PriorityClass kagent.substrateWorkerPool.priorityClass names
(above 0, below atelet's 1000000000, preemptionPolicy Never, never the global
default), and the meta chart derives the pool's template.priorityClassName from
its name, so atelet making room on a full node evicts the default-priority
workloads before a worker; an installation's own template.priorityClassName
stands instead; enabled: false renders no class and names none; the block never
reaches the kagent release; a value at or below 0 or at or above 1000000000 and a
system- name fail the render naming the key.

Network: gsoci.azurecr.io (the kagent chart). Usage: verify-workerpool.py <meta chart dir>
"""
import importlib.util
import os
import re
import sys
import tempfile

import yaml

HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("components_charts", os.path.join(HERE, "verify-components-charts.py"))
cc = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(cc)

KAGENT_ON = ["--set", "components.kagent.enabled=true", "--set", "kagent.database.postgres.readWriteConnectionStringSecretRef.name=kagent-db", "--set", "substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-db", "--set", "ingress.parentRefs[0].name=x"]
ARCH = {"kubernetes.io/arch": "amd64"}
# What the fleet template renders for a CAPA installation with both pins set
# (shared-configs default/apps/agent-platform: agentPlatform.workerPoolCpuManufacturer,
# workerPoolCpuGeneration) — the generation as the string the label carries.
PIN = {**ARCH, "karpenter.k8s.aws/instance-cpu-manufacturer": "amd", "karpenter.k8s.aws/instance-generation": "6"}
GENERATION_KEY = "karpenter.k8s.aws/instance-generation"
# The two Karpenter knobs of #472, as an installation sets them (the fleet
# template renders the capacity type from agentPlatform.workerPoolCapacityType).
DO_NOT_DISRUPT = {"karpenter.sh/do-not-disrupt": "true"}
CAPACITY_KEY = "karpenter.sh/capacity-type"
KNOBS = {"nodeSelector": {**PIN, CAPACITY_KEY: "on-demand"}, "annotations": DO_NOT_DISRUPT}
# The spread the README recommends once the Substrate line carries the fields.
SPREAD = {
    "topologySpreadConstraints": [
        {"maxSkew": 1, "minDomains": 2, "topologyKey": "kubernetes.io/hostname", "whenUnsatisfiable": "DoNotSchedule",
         "labelSelector": {"matchLabels": {"ate.dev/worker-pool": "kagent-default"}}},
        {"maxSkew": 1, "topologyKey": "topology.kubernetes.io/zone", "whenUnsatisfiable": "ScheduleAnyway",
         "labelSelector": {"matchLabels": {"ate.dev/worker-pool": "kagent-default"}}},
    ],
    "podAntiAffinity": {"preferredDuringSchedulingIgnoredDuringExecution": [
        {"weight": 100, "podAffinityTerm": {"topologyKey": "kubernetes.io/hostname",
                                            "labelSelector": {"matchLabels": {"ate.dev/worker-pool": "kagent-default"}}}}]},
}
# The Substrate line's ungated WorkerPool.spec.template fields
# (pkg/api/v1alpha1/workerpool_types.go; the two gated ones are the line's carried patch);
# the guard names them.
TEMPLATE_FIELDS = "labels, annotations, nodeSelector, tolerations, priorityClassName, nodeAffinity, resources"
WORKER_LABEL = "ate.dev/worker-pool"
# atelet's PriorityClass value (ate-node-critical): the worker class stays below it.
ATELET_PRIORITY = 1000000000
FLOOR_RE = r'^\{\{- define "agent-platform\.substrate\.%s" -\}\}(\S*?)\{\{- end -\}\}$'
# The worker pods' preferred affinity to the atelet on their node (#756), as the
# meta chart derives it: atelet's pods carry app: atelet in ate-system
# (components.substrate.targetNamespace). Preferred, never required: Karpenter
# cannot satisfy a required term on a DaemonSet's pods on new capacity (#798).
ATELET_TERM = {"weight": 100, "podAffinityTerm": {
    "topologyKey": "kubernetes.io/hostname", "namespaces": ["ate-system"],
    "labelSelector": {"matchLabels": {"app": "atelet"}}}}
ATELET_AFFINITY = {"preferredDuringSchedulingIgnoredDuringExecution": [ATELET_TERM]}
# An installation's own podAffinity: the atelet term plus a preference of its own.
OWN_AFFINITY = {"preferredDuringSchedulingIgnoredDuringExecution": [
    ATELET_TERM,
    {"weight": 10, "podAffinityTerm": {"topologyKey": "topology.kubernetes.io/zone",
                                       "labelSelector": {"matchLabels": {"ate.dev/worker-pool": "kagent-default"}}}}]}
# A range below any release that could carry the spread fields (a synthetic older
# minor in the stable shape), and one at the floor, for the guard's two branches
# once the floor is set.
BELOW_FLOOR_RANGE = ">=0.9.0 <0.10.0"


def values_file(tmp: str, name: str, template: dict) -> str:
    """A values file setting kagent.substrateWorkerPool.template to `template`."""
    path = os.path.join(tmp, f"{name}.yaml")
    with open(path, "w", encoding="utf-8") as f:
        yaml.safe_dump({"kagent": {"substrateWorkerPool": {"template": template}}}, f)
    return path


def render(meta: str, flags: list[str]) -> dict[tuple[str, str], str]:
    return cc.docs(cc.render_meta(meta, [*cc.QUICKSTART, *KAGENT_ON, *flags]))


def kagent_release(meta: str, flags: list[str]) -> tuple[dict, str, str]:
    """The kagent HelmRelease's values (parsed and as forwarded YAML) and its source."""
    rendered = render(meta, flags)
    if ("HelmRelease", "kagent") not in rendered:
        cc.fail("the meta chart renders no kagent HelmRelease with components.kagent on")
    forwarded = cc.hr_values(rendered[("HelmRelease", "kagent")])
    url, rng = cc.source(rendered[("OCIRepository", "kagent")])
    return yaml.safe_load(forwarded), forwarded, f"{url} {rng}"


def connectivity_values(meta: str, flags: list[str]) -> str:
    rendered = render(meta, flags)
    if ("HelmRelease", "agent-platform-connectivity") not in rendered:
        cc.fail("the meta chart renders no agent-platform-connectivity HelmRelease")
    return cc.hr_values(rendered[("HelmRelease", "agent-platform-connectivity")])


def template_of(values: dict) -> dict:
    return ((values.get("substrateWorkerPool") or {}).get("template") or {})


def node_selector(values: dict) -> dict:
    return template_of(values).get("nodeSelector")


def render_fails(meta: str, flags: list[str], needle: str, what: str) -> None:
    r = cc.run(["helm", "template", cc.RELEASE, meta, *cc.QUICKSTART, *KAGENT_ON, *flags])
    if r.returncode == 0:
        cc.fail(f"{what} renders; it must fail the render")
    if needle not in r.stderr:
        cc.fail(f"{what} failed the render for the wrong reason (expected {needle!r}):\n{r.stderr}")


def next_minor(version: str) -> str:
    """X.(Y+1).0 of a version — the ceiling a Substrate range confines itself to (#466)."""
    x, y, _ = version.split("-", 1)[0].split(".")
    return f"{x}.{int(y) + 1}.0"


def helper_floor(meta: str, name: str) -> str:
    """The Substrate release agent-platform.substrate.<name> names — the one line of
    _helpers.tpl this check and the guard share."""
    helpers = open(os.path.join(meta, "templates", "_helpers.tpl"), encoding="utf-8").read()
    m = re.search(FLOOR_RE % re.escape(name), helpers, re.M)
    if not m:
        cc.fail(f"templates/_helpers.tpl has no one-line define agent-platform.substrate.{name}; the guard and this check read the Substrate floor from it")
    return m.group(1)


def spread_floor(meta: str) -> str:
    return helper_floor(meta, "workerPoolSpreadFloor")


def at_least(version: str, floor: str) -> bool:
    return tuple(map(int, version.split("-", 1)[0].split("."))) >= tuple(map(int, floor.split(".")))


def default_substrate_floor(meta: str) -> str:
    values = yaml.safe_load(open(os.path.join(meta, "values.yaml"), encoding="utf-8"))
    rng = values["components"]["substrate"]["versionRange"]
    return rng.split()[0].lstrip(">=")


def check_atelet_affinity(meta: str, tmp: str) -> None:
    """#756: the derived affinity to the atelet, gated on the Substrate release."""
    floor = helper_floor(meta, "workerPoolAffinityFloor")
    below = f">={spread_floor(meta)} <{next_minor(spread_floor(meta))}"
    at = f">={floor} <{next_minor(floor)}"
    values, _, _ = kagent_release(meta, ["--set", f"components.substrate.versionRange={below}"])
    if "podAffinity" in template_of(values):
        cc.fail(f"the Substrate range {below!r} predates podAffinity ({floor}) and the kagent release still carries {template_of(values)['podAffinity']!r}: the apiserver would prune it")
    render_fails(meta, ["-f", values_file(tmp, "own-affinity", {"nodeSelector": ARCH, "podAffinity": OWN_AFFINITY}), "--set", f"components.substrate.versionRange={below}"],
                 f"kagent.substrateWorkerPool.template.podAffinity needs the Substrate line at {floor} or later",
                 f"an own template.podAffinity with components.substrate.versionRange below {floor}")
    print(f"ok: below the Substrate release {floor} the kagent release carries no podAffinity, and an own template.podAffinity fails the render naming the floor")
    values, _, _ = kagent_release(meta, ["--set", f"components.substrate.versionRange={at}"])
    if template_of(values).get("podAffinity") != ATELET_AFFINITY:
        cc.fail(f"with the Substrate range {at!r} the kagent release carries podAffinity {template_of(values).get('podAffinity')!r}; expected the atelet term {ATELET_AFFINITY!r}")
    values, _, _ = kagent_release(meta, ["-f", values_file(tmp, "own-affinity", {"nodeSelector": ARCH, "podAffinity": OWN_AFFINITY}), "--set", f"components.substrate.versionRange={at}"])
    if template_of(values).get("podAffinity") != OWN_AFFINITY:
        cc.fail(f"an installation's own podAffinity does not reach the kagent release verbatim with the Substrate range at {floor}: {template_of(values).get('podAffinity')!r}")
    print(f"ok: from the Substrate release {floor} on the kagent release carries the preferred affinity to the atelet on the worker's node, and an own template.podAffinity stands verbatim instead")


def worker_pdbs(manifest: str, pool: str) -> list[dict]:
    return [d for d in yaml.safe_load_all(manifest)
            if isinstance(d, dict) and d.get("kind") == "PodDisruptionBudget"
            and (((d.get("spec") or {}).get("selector") or {}).get("matchLabels") or {}).get(WORKER_LABEL) == pool]


def check_pdb(meta: str, tmp: str) -> None:
    connectivity = os.path.join(os.path.dirname(os.path.abspath(meta)), "agent-platform-connectivity")
    if not os.path.isdir(connectivity):
        cc.fail(f"no connectivity chart next to {meta} ({connectivity}); the worker budget is its object")
    kagent_values, _, _ = kagent_release(meta, [])
    pool = kagent_values["substrateWorkerPool"]["name"]
    if "podDisruptionBudget" in kagent_values["substrateWorkerPool"]:
        cc.fail("kagent.substrateWorkerPool.podDisruptionBudget reaches the kagent release; the budget is the connectivity chart's (components.kagent.omitKeys)")
    print("ok: kagent.substrateWorkerPool.podDisruptionBudget never reaches the kagent release")
    for enabled in (True, False):
        flags = [] if enabled else ["--set", "kagent.substrateWorkerPool.podDisruptionBudget.enabled=false"]
        forwarded = connectivity_values(meta, flags)
        pdb = ((yaml.safe_load(forwarded).get("kagent") or {}).get("substrateWorkerPool") or {}).get("podDisruptionBudget") or {}
        if pdb.get("enabled") is not enabled:
            cc.fail(f"the connectivity release does not carry kagent.substrateWorkerPool.podDisruptionBudget.enabled={enabled}: {pdb!r}")
        values_path = os.path.join(tmp, f"connectivity-{enabled}.yaml")
        with open(values_path, "w", encoding="utf-8") as f:
            f.write(forwarded)
        r = cc.run(["helm", "template", "agent-platform-connectivity", connectivity, "-n", "agent-platform", "-f", values_path, *cc.API_VERSIONS])
        if r.returncode != 0:
            cc.fail(f"the connectivity chart of the working tree rejects the values the meta chart forwards\n{r.stderr}")
        pdbs = worker_pdbs(r.stdout, pool)
        if not enabled:
            if pdbs:
                cc.fail(f"a PodDisruptionBudget selecting {WORKER_LABEL}={pool} renders with podDisruptionBudget.enabled=false")
            print("ok: kagent.substrateWorkerPool.podDisruptionBudget.enabled=false renders no worker budget")
            continue
        if len(pdbs) != 1:
            cc.fail(f"expected one PodDisruptionBudget selecting {WORKER_LABEL}={pool} from the connectivity chart, got {len(pdbs)}")
        pdb_doc = pdbs[0]
        ns = (yaml.safe_load(forwarded).get("kagent") or {}).get("namespaceOverride") or "agent-platform"
        spec = pdb_doc["spec"]
        problems = []
        if pdb_doc["metadata"]["name"] != pool:
            problems.append(f"named {pdb_doc['metadata']['name']!r}, not after the pool {pool!r}")
        if pdb_doc["metadata"].get("namespace") != ns:
            problems.append(f"in namespace {pdb_doc['metadata'].get('namespace')!r}, not the kagent namespace {ns!r}")
        if spec.get("maxUnavailable") != 1:
            problems.append(f"maxUnavailable is {spec.get('maxUnavailable')!r}, not 1")
        if "minAvailable" in spec:
            problems.append(f"carries minAvailable {spec['minAvailable']!r} next to maxUnavailable")
        if spec.get("unhealthyPodEvictionPolicy") != "AlwaysAllow":
            problems.append(f"unhealthyPodEvictionPolicy is {spec.get('unhealthyPodEvictionPolicy')!r}, not AlwaysAllow")
        if spec["selector"]["matchLabels"] != {WORKER_LABEL: pool}:
            problems.append(f"selects {spec['selector']['matchLabels']!r}, not {WORKER_LABEL}: {pool} alone")
        if problems:
            cc.fail("the worker PodDisruptionBudget is wrong: " + "; ".join(problems))
        print(f"ok: the connectivity chart renders PodDisruptionBudget {pool} in {ns} selecting {WORKER_LABEL}={pool}, maxUnavailable 1, AlwaysAllow")


def connectivity_render(connectivity: str, tmp: str, name: str, forwarded: str, extra: list[str]):
    values_path = os.path.join(tmp, f"connectivity-{name}.yaml")
    with open(values_path, "w", encoding="utf-8") as f:
        f.write(forwarded)
    return cc.run(["helm", "template", "agent-platform-connectivity", connectivity, "-n", "agent-platform", "-f", values_path, *extra, *cc.API_VERSIONS])


def check_priority_class(meta: str, tmp: str) -> None:
    """#999: the workers' PriorityClass and the derived template.priorityClassName."""
    connectivity = os.path.join(os.path.dirname(os.path.abspath(meta)), "agent-platform-connectivity")
    kagent_values, _, _ = kagent_release(meta, [])
    pool = kagent_values["substrateWorkerPool"]
    if "priorityClass" in pool:
        cc.fail("kagent.substrateWorkerPool.priorityClass reaches the kagent release; the class is the connectivity chart's (components.kagent.omitKeys)")
    forwarded = connectivity_values(meta, [])
    pc = yaml.safe_load(forwarded)["kagent"]["substrateWorkerPool"]["priorityClass"]
    if template_of(kagent_values).get("priorityClassName") != pc["name"]:
        cc.fail(f"the kagent release's pool template names priorityClassName {template_of(kagent_values).get('priorityClassName')!r}; expected the derived {pc['name']!r}")
    print(f"ok: the kagent release's pool template names the derived priorityClassName {pc['name']}, and the priorityClass block never reaches the kagent release")
    r = connectivity_render(connectivity, tmp, "pc-on", forwarded, [])
    if r.returncode != 0:
        cc.fail(f"the connectivity chart of the working tree rejects the values the meta chart forwards\n{r.stderr}")
    classes = [d for d in yaml.safe_load_all(r.stdout) if isinstance(d, dict) and d.get("kind") == "PriorityClass" and d["metadata"]["name"] == pc["name"]]
    if len(classes) != 1:
        cc.fail(f"expected one PriorityClass {pc['name']} from the connectivity chart, got {len(classes)}")
    c = classes[0]
    if not 0 < c.get("value", 0) < ATELET_PRIORITY or c.get("preemptionPolicy") != "Never" or c.get("globalDefault") is not False:
        cc.fail(f"PriorityClass {pc['name']} is value {c.get('value')!r} / preemptionPolicy {c.get('preemptionPolicy')!r} / globalDefault {c.get('globalDefault')!r}; expected a value above 0 and below {ATELET_PRIORITY}, Never, false")
    print(f"ok: the connectivity chart renders PriorityClass {pc['name']} at {c['value']} (above 0, below atelet's {ATELET_PRIORITY}), preemptionPolicy Never, not the global default")

    own, _, _ = kagent_release(meta, ["--set", "kagent.substrateWorkerPool.template.priorityClassName=own-workers"])
    if template_of(own).get("priorityClassName") != "own-workers":
        cc.fail(f"an installation's own template.priorityClassName does not stand: {template_of(own).get('priorityClassName')!r}")
    print("ok: an installation's own template.priorityClassName stands instead of the derived one")

    off_flags = ["--set", "kagent.substrateWorkerPool.priorityClass.enabled=false"]
    off, _, _ = kagent_release(meta, off_flags)
    if "priorityClassName" in template_of(off):
        cc.fail(f"priorityClass.enabled=false still names {template_of(off)['priorityClassName']!r} in the pool template")
    r = connectivity_render(connectivity, tmp, "pc-off", connectivity_values(meta, off_flags), [])
    if r.returncode != 0 or any(isinstance(d, dict) and d.get("kind") == "PriorityClass" and d["metadata"]["name"] == pc["name"] for d in yaml.safe_load_all(r.stdout)):
        cc.fail(f"priorityClass.enabled=false still renders PriorityClass {pc['name']} (or the render fails)\n{r.stderr}")
    print("ok: priorityClass.enabled=false renders no class and names none")

    for flag, needle in (("value=0", "kagent.substrateWorkerPool.priorityClass.value must be a whole number above 0"),
                         (f"value={ATELET_PRIORITY}", "kagent.substrateWorkerPool.priorityClass.value must be a whole number above 0"),
                         ("name=system-workers", "the system- prefix is reserved")):
        r = connectivity_render(connectivity, tmp, "pc-guard", forwarded, ["--set", f"kagent.substrateWorkerPool.priorityClass.{flag}"])
        if r.returncode == 0 or needle not in r.stderr:
            cc.fail(f"kagent.substrateWorkerPool.priorityClass.{flag} does not fail the render naming the key (expected {needle!r}):\n{r.stderr}")
    print("ok: a value at or below 0 or at atelet's priority and a system- name fail the render naming the key")


WORKER_MEMORY = "kagent.substrateWorkerPool.template.resources.limits.memory"


def check_actor_fit(meta: str) -> None:
    """giantswarm/giantswarm#39980: a worker's capacity is its memory limit less
    the 64Mi it keeps and Substrate books an actor's whole limit, so a worker
    limit that holds no actor fails the render."""
    values, _, _ = kagent_release(meta, [])
    actor = ((values.get("config") or {}).get("runtimeDefaults") or {}).get("memory")
    worker = ((template_of(values).get("resources") or {}).get("limits") or {}).get("memory")
    if (actor, worker) != ("2Gi", "2112Mi"):
        cc.fail(f"the default forwards an actor limit of {actor!r} on a worker limit of {worker!r}; expected 2Gi on 2112Mi (one actor plus the worker's 64Mi)")
    print("ok: the default forwards a 2Gi actor limit and a 2112Mi worker limit")
    render_fails(meta, ["--set", f"{WORKER_MEMORY}=2Gi"],
                 f"{WORKER_MEMORY} 2Gi holds no actor of kagent.config.runtimeDefaults.memory 2Gi",
                 "a 2Gi worker under the 2Gi actor default")
    render(meta, ["--set", f"{WORKER_MEMORY}=2Gi", "--set", "kagent.config.runtimeDefaults.memory=1Gi"])
    render_fails(meta, ["--set", "kagent.harness.resources.memory=3Gi"],
                 f"{WORKER_MEMORY} 2112Mi holds no actor of kagent.harness.resources.memory 3Gi",
                 "a 3Gi platform Harness on the 2112Mi worker")
    render_fails(meta, ["--set", f"{WORKER_MEMORY}=2gb"],
                 f'{WORKER_MEMORY} "2gb" is not a memory quantity',
                 "a worker limit that is no memory quantity")
    print("ok: a worker limit that holds no actor (the actor default or a Harness's) or is no quantity fails the render; a 1Gi actor fits a 2Gi worker")


def main(meta: str) -> int:
    with tempfile.TemporaryDirectory() as tmp:
        values, _, _ = kagent_release(meta, [])
        template = template_of(values)
        if node_selector(values) != ARCH:
            cc.fail(f"the default forwards nodeSelector {node_selector(values)!r} to the kagent release; expected the architecture alone {ARCH!r}")
        derived = {"priorityClassName"} | ({"podAffinity"} if at_least(default_substrate_floor(meta), helper_floor(meta, "workerPoolAffinityFloor")) else set())
        if stray := sorted(set(template) - {"nodeSelector", "resources", *derived}):
            cc.fail(f"the default forwards {stray!r} in kagent.substrateWorkerPool.template; the default template is the architecture pin, the resources, the derived atelet affinity and priority class, nothing else (the disruption knobs are an installation's)")
        if "podAffinity" in derived and template.get("podAffinity") != ATELET_AFFINITY:
            cc.fail(f"the default forwards podAffinity {template.get('podAffinity')!r}; expected the preferred affinity to the atelet {ATELET_AFFINITY!r}")
        print(f"ok: the default forwards the architecture alone ({ARCH}){' and the atelet affinity' if derived else ''} — no annotation, no spread, no capacity type")

        values, forwarded, source = kagent_release(meta, ["-f", values_file(tmp, "pin", {"nodeSelector": PIN})])
        got = node_selector(values)
        if got != PIN:
            cc.fail(f"an installation's pin does not reach the kagent release verbatim:\n  got      {got!r}\n  expected {PIN!r}")
        if wrong := {k: v for k, v in got.items() if not isinstance(v, str)}:
            cc.fail(f"the forwarded nodeSelector carries non-string values {wrong!r}; the apiserver refuses them on apply")
        print(f"ok: the vendor and generation pin reaches the kagent release verbatim, every value a string ({PIN})")

        render_fails(meta, ["-f", values_file(tmp, "unquoted", {"nodeSelector": {**PIN, GENERATION_KEY: 6}})],
                     f"kagent.substrateWorkerPool.template.nodeSelector.{GENERATION_KEY} is 6",
                     f"an unquoted generation ({GENERATION_KEY}: 6)")
        print(f"ok: an unquoted generation fails the render naming kagent.substrateWorkerPool.template.nodeSelector.{GENERATION_KEY}")

        # --- #472: the two Karpenter knobs reach the kagent release verbatim ---
        knobs_values, knobs_forwarded, _ = kagent_release(meta, ["-f", values_file(tmp, "knobs", KNOBS)])
        knobs_template = template_of(knobs_values)
        if knobs_template.get("annotations") != DO_NOT_DISRUPT or knobs_template.get("nodeSelector") != KNOBS["nodeSelector"]:
            cc.fail(f"the disruption knobs do not reach the kagent release verbatim:\n  got      annotations={knobs_template.get('annotations')!r} nodeSelector={knobs_template.get('nodeSelector')!r}\n  expected annotations={DO_NOT_DISRUPT!r} nodeSelector={KNOBS['nodeSelector']!r}")
        print(f"ok: karpenter.sh/do-not-disrupt and {CAPACITY_KEY}: on-demand reach the kagent release verbatim in the template")

        # --- #472: what WorkerPool.spec.template would prune is refused ---
        render_fails(meta, ["-f", values_file(tmp, "typo", {"nodeSelectors": ARCH})],
                     f"kagent.substrateWorkerPool.template.nodeSelectors is not a WorkerPool.spec.template field of the Substrate line ({TEMPLATE_FIELDS})",
                     "a key WorkerPool.spec.template does not have (nodeSelectors)")
        print("ok: a template key the WorkerPool CRD does not have fails the render naming the key and the fields")
        check_actor_fit(meta)

        floor = spread_floor(meta)
        for key in ("topologySpreadConstraints", "podAntiAffinity"):
            spread = {"nodeSelector": ARCH, key: SPREAD[key]}
            if not floor:
                needle = f"kagent.substrateWorkerPool.template.{key} is set, but no release of the Substrate line (components.substrate.versionRange"
                render_fails(meta, ["-f", values_file(tmp, f"spread-{key}", spread)], needle, f"template.{key} with no Substrate release carrying it")
                # Unconditional: a range moved ahead by hand changes nothing while no release carries the field.
                render_fails(meta, ["-f", values_file(tmp, f"spread-{key}", spread), "--set", "components.substrate.versionRange=>=99.0.0 <100.0.0-0"],
                             needle, f"template.{key} with the Substrate range moved ahead by hand")
                print(f"ok: template.{key} fails the render naming the key and the range — no Substrate release carries the field (workerPoolSpreadFloor is empty), whatever the range")
                continue
            needle = f"kagent.substrateWorkerPool.template.{key} needs the Substrate line at {floor} or later"
            render_fails(meta, ["-f", values_file(tmp, f"spread-{key}", spread), "--set", f"components.substrate.versionRange={BELOW_FLOOR_RANGE}"],
                         needle, f"template.{key} with components.substrate.versionRange below {floor}")
            # A range without a floor is refused before the spread guard runs: the
            # worker image is derived from the floor (#466, verify-worker-image.py).
            render_fails(meta, ["-f", values_file(tmp, f"spread-{key}", spread), "--set", "components.substrate.versionRange=0.x"],
                         'components.substrate.versionRange "0.x" does not confine one Substrate release', f"template.{key} with a components.substrate.versionRange without a floor")
            at_floor, _, _ = kagent_release(meta, ["-f", values_file(tmp, f"spread-{key}", spread), "--set", f"components.substrate.versionRange=>={floor} <{next_minor(floor)}"])
            if template_of(at_floor).get(key) != SPREAD[key]:
                cc.fail(f"template.{key} does not reach the kagent release verbatim with the Substrate range at {floor}: {template_of(at_floor).get(key)!r}")
            print(f"ok: template.{key} fails the render below the Substrate floor {floor} (naming the key, the floor and the range) and reaches the kagent release verbatim from it on")

        # --- #756: workers only where atelet runs ---
        check_atelet_affinity(meta, tmp)

        # --- #472: the worker budget, from the connectivity chart of the working tree ---
        check_pdb(meta, tmp)

        # --- #999: the workers above the default priority ---
        check_priority_class(meta, tmp)

        # The rendered object: the kagent chart the range resolves to, with the
        # values the meta chart forwards for the pin and the knobs.
        url, rng = source.split(" ", 1)
        version = cc.range_chart("kagent", url, rng)
        chart_dir = os.path.join(tmp, "kagent")
        resolved = cc.pull(url, version, chart_dir)
        derived_affinity = {k: template[k] for k in ("podAffinity", "priorityClassName") if k in template}
        for what, text, expected_template in (("the pin", forwarded, {"nodeSelector": PIN, **derived_affinity}), ("the disruption knobs", knobs_forwarded, {**KNOBS, **derived_affinity})):
            forwarded_file = os.path.join(tmp, f"forwarded-{what.split()[-1]}.yaml")
            with open(forwarded_file, "w", encoding="utf-8") as f:
                f.write(text)
            r = cc.run(["helm", "template", "kagent", f"{chart_dir}/kagent", "-n", "agent-platform", "-f", forwarded_file, *cc.API_VERSIONS])
            if r.returncode != 0:
                cc.fail(f"the kagent chart {resolved} rejects the values the meta chart forwards for {what}\n{r.stderr}")
            pools = [d for d in yaml.safe_load_all(r.stdout) if isinstance(d, dict) and d.get("kind") == "WorkerPool"]
            name = values["substrateWorkerPool"]["name"]
            if [p["metadata"]["name"] for p in pools] != [name]:
                cc.fail(f"the kagent chart {resolved} renders WorkerPools {[p['metadata']['name'] for p in pools]}; expected the one pool {name!r}")
            rendered_template = pools[0]["spec"].get("template") or {}
            for field, want in expected_template.items():
                if rendered_template.get(field) != want:
                    cc.fail(f"WorkerPool {name} of the kagent chart {resolved} carries {field} {rendered_template.get(field)!r} for {what}; forwarded {want!r}")
            if rendered_template.get("resources") != values["substrateWorkerPool"]["template"]["resources"]:
                cc.fail(f"WorkerPool {name} of the kagent chart {resolved} does not carry the forwarded resources: {rendered_template.get('resources')!r}")
            print(f"ok: the kagent chart {resolved} (the range {rng!r}) renders the one WorkerPool {name} with {what} verbatim in spec.template, next to the forwarded resources")
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    sys.exit(main(sys.argv[1]))
