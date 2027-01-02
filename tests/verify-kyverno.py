#!/usr/bin/env python3
"""Assert the Kyverno PolicyExceptions of Agent Substrate, the CSI companion
and vm-manager name exactly what each workload violates, and nothing else.

A Giant Swarm cluster enforces the restricted Pod Security Standard through
Kyverno (the upstream kyverno-policies chart, podSecurityStandard restricted:
the baseline and restricted ClusterPolicies). Agent Substrate's pods violate
it — the per-node atelet is privileged with hostPorts and hostPath mounts, the
gVisor worker pods run as root with the capabilities a sandbox needs and
AppArmor and seccomp Unconfined, the control plane declares no securityContext
— so the connectivity chart ships one PolicyException per workload
(templates/substrate/policy-exceptions.yaml). The rule lists in those
exceptions are hand-written; this check computes them.

  * The substrate chart is pulled at the version the meta chart pins
    (components.substrate.versionRange, resolved as Flux resolves it) and
    rendered with the values the meta chart forwards to the substrate release,
    the platform Cluster on (the fleet shape: bundled Postgres and store off).
    Every Deployment, DaemonSet and StatefulSet in it is a workload.
  * The worker pod of a WorkerPool is rendered by ate-controller at run time,
    not by any chart; WORKER_POD below is that pod's spec as
    cmd/atecontroller/internal/controllers/workerpool_apply.go renders it at
    the pinned version (labels ate.dev/worker-pool=<pool>, the ateom container
    as root with the gVisor capability set, seccomp and AppArmor Unconfined, a
    hostPath of /var/lib/ateom-gvisor with HostToContainer propagation). A
    Substrate re-pin re-reads that file.
  * For each workload the restricted-PSS rules its pod spec violates are
    computed (violations()) — the checks of the kyverno-policies rules in
    kyvernoPolicies.rules — and the PolicyExceptions of the connectivity
    render (kagent + Substrate on, Kyverno served) that match the workload
    (kind, namespace, labels) must name exactly those rules, each with its
    autogen-<rule> copy for the controller kind. A workload with violations
    and no exception fails (admission would reject it); an exception that
    names a rule the workload does not violate fails (an over-broad
    exception); an exception that matches no Substrate workload fails unless
    it is the CNPG ImageVolume exception, whose one rule is checked too.
  * Each kyverno.io/v2 exception has a policies.kyverno.io/v1 (CEL) sibling
    of the same name and namespace that references, as ValidatingPolicies,
    exactly the policies the sibling names (a CEL exception excepts whole
    policies), and no CEL exception stands alone. Its matchConditions are
    evaluated (the CEL subset the charts render, in Python) for every
    workload, at its controller's admission and as its Pod: they select the
    workloads the sibling's match selects and no others, and no copy of a
    workload in another namespace, or renamed without its labels.
  * The two exceptions that render only with a feature on are held the same
    way, against their kyverno.io/v2 sibling's match (kinds, namespaces,
    names, selector, namespaceSelector, ServiceAccount subjects):
    model-serving-predictors with model serving on, at the model pod
    fixture's labels and a *-kserve name in the serving namespace, at every
    kind, and not another namespace's copy, a renamed unlabelled one or
    model-manager's download-Job pod; substrate-workers-tenants with
    organizations on, at a worker in an organization namespace and in the
    platform public namespace written by each of its writers, and not by
    another writer, in an unlabelled namespace or without the worker label.
  * No exception may select app: kagent (the v1alpha2 agent Deployments' label;
    nothing carries it on kagent API v2).
  * The workspaces' CSI companion (the connectivity chart's
    templates/workspaces/csi-companion.yaml), rendered per preset from its
    fixture: its controller Deployment and node DaemonSet are held the same way
    to their own exceptions (csi-companion-controller, csi-companion-node),
    which the meta chart renders (templates/csi-companion-policy-exceptions.yaml)
    so they exist before the connectivity release reaches admission; the
    connectivity render carries none of them, and nothing of the companion
    renders without the block.
  * vm-manager (on, the shape of an installation with KVM nodes): its chart is
    pulled at the version the meta chart resolves (components.vm-manager.versionRange)
    and rendered with the values the meta chart forwards; its Deployment
    (root with seven capabilities, seccomp Unconfined: vm-manager filters
    itself) and its device plugin DaemonSet (root, hostPath mounts of the
    kubelet's device plugin directory and the two device nodes) are held the
    same way to the connectivity chart's vm-manager and
    vm-manager-device-plugin exceptions, which render only with the component
    on.

Needs PyYAML (the CI job installs it) and network to gsoci.azurecr.io for the chart.
"""

import fnmatch
import importlib.util
import pathlib
import re
import subprocess
import sys
import tempfile

import yaml

import fluxsemver

HERE = pathlib.Path(__file__).resolve().parent
# registry_tags() of verify-components-charts.py: the tag list of an OCI
# repository, for a pin that is a range rather than an exact version.
_spec = importlib.util.spec_from_file_location("charts", HERE / "verify-components-charts.py")
charts = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(charts)

FLEET_APIS = ["--api-versions", "kyverno.io/v1", "--api-versions", "policies.kyverno.io/v1",
              "--api-versions", "policies.kyverno.io/v1/PolicyException", "--api-versions", "cilium.io/v2",
              "--api-versions", "monitoring.coreos.com/v1", "--api-versions", "gateway.networking.k8s.io/v1",
              "--api-versions", "gateway.envoyproxy.io/v1alpha1"]
# muster's credential provider releases an instance while workspaces and Substrate are on
# (agent-platform.validateWorkspaceAuth): no provider instance to pin here, so the renders name it.
RELEASABLE = ["--set", "muster.muster.credentialProvider.releasable.github=https://github.com/apps/ci-agents"]
ON = [
    "--set", "components.kagent.enabled=true", "--set", "kagent.database.postgres.readWriteConnectionStringSecretRef.name=kagent-db", "--set", "substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-db",
    "--set", "kagent.harness.snapshotLocation=s3://ci-agent-snapshots/agents", "--set", "kagent.database.postgres.readWriteConnectionStringSecretRef.name=kagent-db", "--set", "substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-db",
    "--set", "postgres.enabled=true",
]
CONNECTIVITY_ON = [
    "--set", "ingress.parentRefs[0].name=x",
    "--set", "components.substrate.enabled=true",
    "--set", "components.substrate-crds.enabled=true",
    "--set", "kyvernoPolicies.enabled=true",
    *ON,
]
SUBSTRATE_NAMESPACE = "ate-system"
SUBSTRATE_RELEASES = ("substrate", "substrate-atelet", "substrate-podcert")
KAGENT_NAMESPACE = "kagent"
# Exceptions that select something other than a Substrate workload, with the
# one rule each may name.
OTHER_EXCEPTIONS = {
    "kagent-pg-image-volume": {"restricted-volumes"},
    # The serving model pods (root vLLM runtime image; #498), rendered with modelServing on.
    "model-serving-predictors": {"require-drop-all", "privilege-escalation", "run-as-non-root", "check-seccomp-strict"},
}
# The CSI companion's fixtures, one per preset: the companion's workloads and
# exceptions render with these and with nothing else.
COMPANION_FIXTURES = {
    "efs": "tests/fixtures/workspaces-csi-companion-efs-values.yaml",
    "azureFiles": "tests/fixtures/workspaces-csi-companion-azure-files-values.yaml",
}
COMPANION = "csi-companion"
COMPANION_NAMESPACE = "agent-platform"
# vm-manager on, as an installation with KVM nodes runs it, with the identity
# its wiring (templates/vm-manager/validate.yaml) requires.
VM_MANAGER = "vm-manager"
VM_MANAGER_NAMESPACE = "agent-platform"
VM_MANAGER_ON = [
    "--set", "components.vm-manager.enabled=true",
    "--set", "global.domain=ci.example.com",
    "--set", "global.identity.issuerUrl=https://dex.ci.example.com",
    "--set", "global.identity.clientId=agent-platform",
    "--set", "global.identity.existingSecret=agent-platform-dex",
]
# Model serving on (verify-model-serving-policies' render): model-serving-predictors and the model pod fixture.
SERVING_EXCEPTION = "model-serving-predictors"
SERVING_NAMESPACE = "model-serving"
SERVING_POD_FIXTURE = "model-serving-llmisvc-workload-pod.yaml"
SERVING_DOWNLOAD_LABELS = {"app.kubernetes.io/managed-by": "model-manager", "model-manager.giantswarm.io/component": "download", "job-name": "pull-qwen3-4b"}
SERVING_ON = [
    "--set", "components.modelServing.enabled=true",
    "--set", "components.kserve-llmisvc-crd.enabled=true",
    "--set", "components.kserve-llmisvc-resources.enabled=true",
    "--set", f"modelServing.namespace.name={SERVING_NAMESPACE}",
]
# Organizations on (verify-tenant-workers' render): substrate-workers-tenants, its writers and the namespace label.
TENANT_EXCEPTION = "substrate-workers-tenants"
ORGANIZATION_LABEL = "agent-platform.giantswarm.io/organization"
REJECTED_WRITER = "system:serviceaccount:org-acme:default"
ORGANIZATIONS_ON = [
    "--set", "kagent.namespaceOverride=kagent",
    "-f", str(pathlib.Path(__file__).resolve().parent / "fixtures" / "organizations-operator-values.yaml"),
    "--set", "agentPlatformOrganizations.enabled=true",
    "--set", "kagent.fluxServiceAccountName=kagent-flux",
    "--set", "global.domain=ci.example.com",
    "--set", "llmRouting.enabled=true",
    "--api-versions", "admissionregistration.k8s.io/v1/MutatingAdmissionPolicy",
]

# The worker pod, as ate-controller renders it (see the module docstring).
WORKER_POD = {
    "name": "kagent-default (the WorkerPool's worker pods, rendered by ate-controller)",
    "kind": "Deployment",
    "namespace": KAGENT_NAMESPACE,
    "resourceName": "kagent-default",
    # ate-controller labels the Deployment and its pod template alike.
    "labels": {"ate.dev/worker-pool": "kagent-default"},
    "spec": {
        "securityContext": {"runAsUser": 0, "runAsGroup": 0},
        "containers": [{
            "name": "ateom",
            "image": "gsoci.azurecr.io/giantswarm/substrate/ateom-gvisor",
            "securityContext": {
                "privileged": False,
                "runAsUser": 0,
                "runAsGroup": 0,
                "appArmorProfile": {"type": "Unconfined"},
                "seccompProfile": {"type": "Unconfined"},
                "capabilities": {
                    "drop": ["ALL"],
                    "add": ["NET_ADMIN", "SYS_ADMIN", "SYS_CHROOT", "SYS_PTRACE", "SETUID", "SETGID", "SETPCAP",
                            "DAC_OVERRIDE", "FOWNER", "CHOWN", "MKNOD", "NET_RAW", "SETFCAP"],
                },
            },
            "ports": [{"containerPort": 443}, {"containerPort": 8443}, {"containerPort": 8080}],
            "volumeMounts": [
                {"name": "run-ateom", "mountPath": "/var/lib/ateom-gvisor", "mountPropagation": "HostToContainer"},
            ],
        }],
        "volumes": [
            {"name": "ateom-capacity", "downwardAPI": {}},
            {"name": "run-ateom", "hostPath": {"path": "/var/lib/ateom-gvisor", "type": "DirectoryOrCreate"}},
            {"name": "atunnel-identity", "projected": {}},
            {"name": "atunnel-egress-trust", "projected": {}},
        ],
    },
}

# Pod Security Standards, as the kyverno-policies rules check them.
BASELINE_CAPABILITIES = {"AUDIT_WRITE", "CHOWN", "DAC_OVERRIDE", "FOWNER", "FSETID", "KILL", "MKNOD",
                         "NET_BIND_SERVICE", "SETFCAP", "SETGID", "SETPCAP", "SETUID", "SYS_CHROOT"}
RESTRICTED_VOLUMES = {"configMap", "csi", "downwardAPI", "emptyDir", "ephemeral", "persistentVolumeClaim", "projected", "secret"}
SECCOMP_OK = {"RuntimeDefault", "Localhost"}


def fail(msg: str) -> None:
    sys.exit(f"FAIL: {msg}")


def run(cmd: list[str]) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, capture_output=True, text=True, check=False)


def render(chart: str, flags: list[str]) -> list[dict]:
    r = run(["helm", "template", "t", chart, *flags])
    if r.returncode != 0:
        fail(f"render of {chart} failed\n{r.stderr}")
    return [d for d in yaml.safe_load_all(r.stdout) if d]


def containers(spec: dict) -> list[dict]:
    return [*spec.get("initContainers", []), *spec.get("containers", [])]


def violations(spec: dict) -> set[str]:
    """The restricted-PSS rules a pod spec violates (rule names of kyvernoPolicies.rules)."""
    v = set()
    pod_sc = spec.get("securityContext") or {}
    cs = containers(spec)
    if any((c.get("securityContext") or {}).get("privileged") for c in cs):
        v.add("privileged-containers")
    if any(spec.get(k) for k in ("hostNetwork", "hostPID", "hostIPC")):
        v.add("host-namespaces")
    if any(p.get("hostPort") for c in cs for p in c.get("ports", [])):
        v.add("host-ports-none")
    for vol in spec.get("volumes", []):
        types = set(vol) - {"name"}
        if "hostPath" in types:
            v.add("host-path")
        if types - RESTRICTED_VOLUMES:
            v.add("restricted-volumes")
    for c in cs:
        sc = c.get("securityContext") or {}
        caps = sc.get("capabilities") or {}
        add = set(caps.get("add") or [])
        if add - BASELINE_CAPABILITIES:
            v.add("adding-capabilities")
        if add - {"NET_BIND_SERVICE"}:
            v.add("adding-capabilities-strict")
        if "ALL" not in (caps.get("drop") or []):
            v.add("require-drop-all")
        if sc.get("allowPrivilegeEscalation") is not False:
            v.add("privilege-escalation")
        non_root = sc.get("runAsNonRoot", pod_sc.get("runAsNonRoot"))
        if non_root is not True:
            v.add("run-as-non-root")
        user = sc.get("runAsUser", pod_sc.get("runAsUser"))
        if user == 0:
            v.add("run-as-non-root-user")
        seccomp = (sc.get("seccompProfile") or pod_sc.get("seccompProfile") or {}).get("type")
        if seccomp == "Unconfined":
            v.add("check-seccomp")
        if seccomp not in SECCOMP_OK:
            v.add("check-seccomp-strict")
        apparmor = (sc.get("appArmorProfile") or pod_sc.get("appArmorProfile") or {}).get("type")
        if apparmor == "Unconfined":
            v.add("app-armor")
    return v


def selector_matches(selector: dict, labels: dict) -> bool:
    for k, val in (selector.get("matchLabels") or {}).items():
        if labels.get(k) != val:
            return False
    for expr in selector.get("matchExpressions") or []:
        key, op, values = expr["key"], expr["operator"], expr.get("values") or []
        if op == "Exists" and key not in labels:
            return False
        if op == "DoesNotExist" and key in labels:
            return False
        if op == "In" and labels.get(key) not in values:
            return False
        if op == "NotIn" and labels.get(key) in values:
            return False
    return True


def exception_matches(pe: dict, workload: dict) -> bool:
    """Whether the exception matches the workload at its controller's admission.

    Kyverno evaluates a Deployment or DaemonSet through the autogen rule against
    the controller object itself, so a selector is matched against the
    controller's OWN metadata.labels (not its pod template's) and `names`
    against the controller's name — a Deployment without metadata labels is
    matched only by name (#419).
    """
    for entry in pe["spec"]["match"].get("any", []):
        res = entry.get("resources", {})
        kinds = set(res.get("kinds", []))
        if "Pod" not in kinds or workload["kind"] not in kinds:
            continue
        if workload["namespace"] not in res.get("namespaces", []):
            continue
        names = res.get("names") or []
        if names and not any(fnmatch.fnmatchcase(workload["resourceName"], n) for n in names):
            continue
        if not names and not res.get("selector"):
            continue
        if selector_matches(res.get("selector") or {}, workload["labels"]):
            return True
    return False


def rules_named(pe: dict) -> set[str]:
    """The rules an exception names, each required to come with its autogen copy."""
    named = set()
    for ex in pe["spec"]["exceptions"]:
        rules = set(ex["ruleNames"])
        base = {r for r in rules if not r.startswith("autogen-")}
        for r in base:
            if f"autogen-{r}" not in rules:
                fail(f"PolicyException {pe['metadata']['name']} names {r} without its autogen-{r} copy (Kyverno evaluates a Deployment or DaemonSet through the autogen rule)")
        named |= base
    return named


LEGACY = "kyverno.io/v2"
CEL = "policies.kyverno.io/v1"


def split(docs: list[dict]) -> tuple[list[dict], list[dict]]:
    """The PolicyExceptions of a render: the kyverno.io/v2 ones and their CEL siblings."""
    pes = [d for d in docs if d["kind"] == "PolicyException"]
    other = [pe["apiVersion"] for pe in pes if pe["apiVersion"] not in (LEGACY, CEL)]
    if other:
        fail(f"PolicyExceptions of an unexpected API version: {other}")
    return [pe for pe in pes if pe["apiVersion"] == LEGACY], [pe for pe in pes if pe["apiVersion"] == CEL]


def hold_cel(legacy: list[dict], cel: list[dict]) -> None:
    """Each kyverno.io/v2 exception's CEL sibling references exactly its policies."""
    by_name = {(pe["metadata"]["name"], pe["metadata"]["namespace"]): pe for pe in cel}
    for pe in legacy:
        key = (pe["metadata"]["name"], pe["metadata"]["namespace"])
        sibling = by_name.pop(key, None)
        if sibling is None:
            fail(f"PolicyException {key[1]}/{key[0]} has no {CEL} sibling: the CEL ValidatingPolicies would deny its workload")
        want = [{"name": ex["policyName"], "kind": "ValidatingPolicy"} for ex in pe["spec"]["exceptions"]]
        if sibling["spec"].get("policyRefs") != want:
            fail(f"the {CEL} PolicyException {key[0]} references {sibling['spec'].get('policyRefs')}, its sibling names {want}")
        if not sibling["spec"].get("matchConditions"):
            fail(f"the {CEL} PolicyException {key[0]} has no matchConditions: it would except every resource")
        print(f"ok: {key[0]}: the {CEL} sibling references {[w['name'] for w in want]}")
    if by_name:
        fail(f"{CEL} PolicyExceptions without a {LEGACY} sibling: {sorted(by_name)}")


class _Obj(dict):
    """A dict read with CEL's field selection: a missing field is None (has() is false)."""
    def __getattr__(self, key):
        value = self.get(key)
        return _Obj(value) if isinstance(value, dict) else value


def _python(expression: str) -> str:
    """The subset of CEL the charts' matchConditions use, as a Python expression."""
    py = re.sub(r"has\(([\w.]+)\)", r"(\1 is not None)", expression)
    py = re.sub(r"([\w.]+)\.matches\(", r"_matches(\1, ", py)
    py = py.replace("!= null", "is not None").replace("&&", " and ").replace("||", " or ").replace(".startsWith(", ".startswith(")
    return py


def cel_matches(pe: dict, kind: str, namespace: str, name: str, labels: dict,
                username: str = "", namespace_labels: dict | None = None) -> bool:
    """Whether every matchCondition of a CEL exception holds for a resource at its admission, written by username."""
    env = {
        "request": _Obj({"kind": {"kind": kind}, "namespace": namespace, "userInfo": {"username": username}}),
        "object": _Obj({"kind": kind, "metadata": {"name": name, "namespace": namespace, "labels": labels}}),
        "namespaceObject": _Obj({"metadata": {"name": namespace, "labels": namespace_labels or {}}}),
        "_matches": lambda s, r: re.search(r, s) is not None,
    }
    for mc in pe["spec"]["matchConditions"]:
        try:
            result = eval(_python(mc["expression"]), {"__builtins__": {}}, env)  # noqa: S307 -- the chart's own render
        except Exception as e:  # noqa: BLE001
            fail(f"the {CEL} PolicyException {pe['metadata']['name']}: matchCondition {mc['name']} is not in the CEL subset this check evaluates ({e}):\n{mc['expression']}")
        if not isinstance(result, bool):
            fail(f"the {CEL} PolicyException {pe['metadata']['name']}: matchCondition {mc['name']} evaluates to {result!r}, not a bool")
        if not result:
            return False
    return True


def hold_cel_match(workloads: list[dict], legacy: list[dict], cel: list[dict]) -> None:
    """Each CEL exception's matchConditions select the workloads its kyverno.io/v2 sibling matches, and no others.

    Evaluated for the workload at its controller's admission and, with the same
    labels, as its Pod; a copy in another namespace and a renamed, unlabelled
    copy are matched by no CEL exception.
    """
    for w in workloads:
        want = {pe["metadata"]["name"] for pe in legacy if exception_matches(pe, w)}
        for kind, name in ((w["kind"], w["resourceName"]), ("Pod", f"{w['resourceName']}-5d9f8c7b6-x7k2p")):
            got = {pe["metadata"]["name"] for pe in cel if cel_matches(pe, kind, w["namespace"], name, w["labels"])}
            if got != want:
                fail(f"{w['name']} as {kind} {name}: the {CEL} exceptions {sorted(got)} match it, their {LEGACY} siblings {sorted(want)}")
        for kind, ns, name, labels in ((w["kind"], "zz-other", w["resourceName"], w["labels"]), (w["kind"], w["namespace"], "zz" + w["resourceName"], {})):
            got = [pe["metadata"]["name"] for pe in cel if cel_matches(pe, kind, ns, name, labels)]
            if got:
                fail(f"{w['name']}: {CEL} exceptions {got} also match {kind} {ns}/{name} with labels {labels}")
        print(f"ok: {w['name']}: the {CEL} exceptions match it as their {LEGACY} siblings do ({sorted(want) or 'none'}), not a copy elsewhere")


def legacy_matches(pe: dict, kind: str, namespace: str, name: str, labels: dict, username: str, namespace_labels: dict) -> bool:
    """Whether a kyverno.io/v2 exception's match selects a resource written by username: any resources block
    whose kinds, namespaces, names, selector and namespaceSelector all hold, and whose ServiceAccount subjects
    (if any) include the writer."""
    for entry in pe["spec"]["match"].get("any", []):
        res = entry.get("resources", {})
        if kind not in res.get("kinds", []):
            continue
        if res.get("namespaces") and namespace not in res["namespaces"]:
            continue
        if res.get("names") and not any(fnmatch.fnmatchcase(name, n) for n in res["names"]):
            continue
        if res.get("selector") and not selector_matches(res["selector"], labels):
            continue
        if res.get("namespaceSelector") and not selector_matches(res["namespaceSelector"], namespace_labels):
            continue
        subjects = entry.get("subjects") or []
        if any(s["kind"] != "ServiceAccount" for s in subjects):
            fail(f"PolicyException {pe['metadata']['name']}: a subject other than a ServiceAccount, which this check does not evaluate")
        if subjects and username not in {f"system:serviceaccount:{s['namespace']}:{s['name']}" for s in subjects}:
            continue
        return True
    return False


def hold_cel_cases(what: str, legacy: list[dict], cel: list[dict], cases: list[tuple], expect: dict) -> None:
    """For each (kind, namespace, name, labels, username, namespace labels), the CEL exceptions that match select
    exactly the kyverno.io/v2 siblings that match. expect maps a case's index to the exception that must match it, so
    a case the legacy side stops matching fails too."""
    for i, (kind, ns, name, labels, username, ns_labels) in enumerate(cases):
        want = {pe["metadata"]["name"] for pe in legacy if legacy_matches(pe, kind, ns, name, labels, username, ns_labels)}
        got = {pe["metadata"]["name"] for pe in cel if cel_matches(pe, kind, ns, name, labels, username, ns_labels)}
        case = f"{kind} {ns}/{name} labels {labels} written by {username or 'nobody'} (namespace labels {ns_labels})"
        if got != want:
            fail(f"{what}: {case}: the {CEL} exceptions {sorted(got)} match it, their {LEGACY} siblings {sorted(want)}")
        if i in expect and expect[i] not in want:
            fail(f"{what}: {case}: {expect[i]} does not match it")
    print(f"ok: {what}: the {CEL} exceptions match {len(cases)} cases as their {LEGACY} siblings do, "
          f"{len(expect)} of them excepted by {sorted(set(expect.values()))}")


def serving(connectivity: str) -> None:
    """model-serving-predictors, rendered with model serving on: the model pod fixture's labels in the serving namespace at
    each kind (excepted), a *-kserve name without labels (excepted), and the same in another namespace, model-manager's
    download-Job pod and a renamed unlabelled copy (not excepted)."""
    docs = render(connectivity, [*CONNECTIVITY_ON, *FLEET_APIS, *SERVING_ON])
    pes, cel = split([d for d in docs if d["kind"] == "PolicyException" and d["metadata"]["name"] == SERVING_EXCEPTION])
    if not pes:
        fail(f"no {SERVING_EXCEPTION} with model serving on")
    hold_cel(pes, cel)
    pod = yaml.safe_load((HERE / "fixtures" / SERVING_POD_FIXTURE).read_text())
    labels = pod["metadata"]["labels"]
    model = labels["app.kubernetes.io/name"]
    cases, expect = [], {}
    for kind in ("Deployment", "StatefulSet", "ReplicaSet", "Pod"):
        name = pod["metadata"]["name"] if kind == "Pod" else f"{model}-kserve"
        for ns, lbl, name_, excepted in ((SERVING_NAMESPACE, labels, name, True),
                                         (SERVING_NAMESPACE, labels, f"zz{model}", True),
                                         (SERVING_NAMESPACE, {}, name, True),
                                         ("zz-other", labels, name, False),
                                         (SERVING_NAMESPACE, {}, f"zz{model}", False),
                                         (SERVING_NAMESPACE, SERVING_DOWNLOAD_LABELS, "pull-qwen3-4b-x7k2p", False)):
            if excepted:
                expect[len(cases)] = SERVING_EXCEPTION
            cases.append((kind, ns, name_, lbl, "", {}))
    hold_cel_cases(SERVING_EXCEPTION, pes, cel, cases, expect)
    for i, case in enumerate(cases):
        if i not in expect and any(legacy_matches(pe, *case) for pe in pes):
            fail(f"{SERVING_EXCEPTION} matches {case[0]} {case[1]}/{case[2]} with labels {case[3]}")


def organizations(connectivity: str) -> None:
    """substrate-workers-tenants, rendered with organizations on: a worker (ate.dev/worker-pool) in an organization
    namespace, and in the platform public namespace (its entries name it), is excepted at each kind when written by
    each of its writers, and not when written by another writer, in a namespace without the organization label, or
    without the worker label."""
    docs = render(connectivity, [*CONNECTIVITY_ON, *FLEET_APIS, *ORGANIZATIONS_ON])
    pes, cel = split([d for d in docs if d["kind"] == "PolicyException" and d["metadata"]["name"].startswith("substrate-workers")])
    tenants = next((pe for pe in pes if pe["metadata"]["name"] == TENANT_EXCEPTION), None)
    if tenants is None:
        fail(f"no {TENANT_EXCEPTION} with organizations on")
    hold_cel(pes, cel)
    writers = {}
    for entry in tenants["spec"]["match"]["any"]:
        for kind in entry["resources"]["kinds"]:
            writers.setdefault(kind, set()).update(f"system:serviceaccount:{s['namespace']}:{s['name']}" for s in entry.get("subjects") or [])
    if set(writers) != {"Deployment", "ReplicaSet", "Pod"} or not all(writers.values()):
        fail(f"{TENANT_EXCEPTION} names writers {writers}, expected some for each of Deployment, ReplicaSet and Pod")
    everyone = set().union(*writers.values())
    public = sorted({ns for entry in tenants["spec"]["match"]["any"] for ns in entry["resources"].get("namespaces") or []})
    if len(public) != 1:
        fail(f"{TENANT_EXCEPTION} names the namespaces {public}, expected the platform public namespace alone")
    public = public[0]
    org = {ORGANIZATION_LABEL: "acme"}
    worker = {"ate.dev/worker-pool": "kagent-default"}
    cases, expect = [], {}
    for kind, allowed in sorted(writers.items()):
        name = "kagent-default" if kind == "Deployment" else f"kagent-default-{'5d9f8c7b6' if kind == 'ReplicaSet' else '5d9f8c7b6-x7k2p'}"
        for username in sorted(everyone | {REJECTED_WRITER}):
            if username in allowed:
                expect[len(cases)] = TENANT_EXCEPTION
            cases.append((kind, "org-acme", name, worker, username, org))
            if username in allowed:
                expect[len(cases)] = TENANT_EXCEPTION
            cases.append((kind, public, name, worker, username, {}))
        for username in sorted(allowed):
            cases.append((kind, "zz-other", name, worker, username, {}))
            cases.append((kind, "org-acme", name, {}, username, org))
            cases.append((kind, public, name, {}, username, {}))
    hold_cel_cases(TENANT_EXCEPTION, pes, cel, cases, expect)
    for i, case in enumerate(cases):
        if i not in expect and legacy_matches(tenants, *case):
            fail(f"{TENANT_EXCEPTION} matches {case[0]} {case[1]}/{case[2]} written by {case[4]}")


def component_release(meta: str, name: str, flags: list[str]) -> tuple[str, str, str]:
    """A component's OCI url, version constraint and forwarded values, as the meta chart renders its release."""
    return component_release_in(meta, name, flags)[:3]


def component_release_in(meta: str, name: str, flags: list[str]) -> tuple[str, str, str, str]:
    """component_release and the namespace the release installs into."""
    docs = render(meta, ["-f", f"{meta}/ci/ci-values.yaml", "--set", "components.flux.enabled=false", *flags])
    oci = next(d for d in docs if d["kind"] == "OCIRepository" and d["metadata"]["name"] == name)
    hr = next(d for d in docs if d["kind"] == "HelmRelease" and d["metadata"]["name"] == name)
    return oci["spec"]["url"], oci["spec"]["ref"]["semver"], yaml.safe_dump(hr["spec"]["values"]), hr["spec"].get("targetNamespace", SUBSTRATE_NAMESPACE)


def component_workloads(name: str, url: str, constraint: str, values: str, namespace: str) -> list[dict]:
    """The Deployments, DaemonSets and StatefulSets of a component chart pulled at the version Flux resolves, rendered with the forwarded values."""
    tags = charts.registry_tags(url)
    version = fluxsemver.resolve(tags, constraint)
    if not version and name in charts.UNRELEASED:
        version = charts.fallback(name, url, constraint, tags, "")
    if not version:
        fail(f"no published {name} chart satisfies {constraint!r} at {url}")
    with tempfile.TemporaryDirectory() as d:
        r = run(["helm", "pull", url, "--version", version, "--untar", "--untardir", d])
        if r.returncode != 0:
            fail(f"could not pull {url} {version}\n{r.stderr}")
        vf = pathlib.Path(d) / "values.yaml"
        vf.write_text(values)
        r = run(["helm", "template", name, f"{d}/{name}", "-n", namespace, "-f", str(vf)])
        if r.returncode != 0:
            fail(f"the {name} chart {version} rejects the values the meta chart forwards\n{r.stderr}")
        docs = [x for x in yaml.safe_load_all(r.stdout) if x]
    workloads = []
    for doc in docs:
        if doc["kind"] not in ("Deployment", "DaemonSet", "StatefulSet"):
            continue
        tmpl = doc["spec"]["template"]
        workloads.append({
            "name": f"{doc['kind']} {doc['metadata'].get('namespace', namespace)}/{doc['metadata']['name']} ({name} {version})",
            "kind": doc["kind"],
            "namespace": doc["metadata"].get("namespace", namespace),
            "resourceName": doc["metadata"]["name"],
            # The controller's own labels — what Kyverno's autogen rule sees at
            # its admission. The substrate chart labels some Deployments only in
            # the pod template; those are matched by name.
            "labels": doc["metadata"].get("labels") or {},
            "spec": tmpl["spec"],
        })
    print(f"ok: {name} {version} rendered with the forwarded values — {len(workloads)} workloads")
    return workloads


def hold(workloads: list[dict], pes: list[dict]) -> set[str]:
    """Hold each workload to the exceptions that select it; the names of the exceptions used."""
    used = set()
    for w in workloads:
        v = violations(w["spec"])
        matching = [pe for pe in pes if exception_matches(pe, w)]
        named = set()
        for pe in matching:
            used.add(pe["metadata"]["name"])
            named |= rules_named(pe)
        if v and not matching:
            fail(f"{w['name']} violates {sorted(v)} and no PolicyException selects it: admission would reject it")
        if not v and matching:
            fail(f"{w['name']} violates nothing but {[pe['metadata']['name'] for pe in matching]} except it")
        if named != v:
            fail(f"{w['name']}: the exceptions {[pe['metadata']['name'] for pe in matching]} name {sorted(named)}, "
                 f"the pod spec violates {sorted(v)} (missing {sorted(v - named)}, over-broad {sorted(named - v)})")
        print(f"ok: {w['name']}: {sorted(v) or 'violates nothing'}"
              + (f" — excepted by {', '.join(pe['metadata']['name'] for pe in matching)}" if matching else ""))
    return used


def vm_manager(meta: str, connectivity: str) -> None:
    """vm-manager's Deployment and device plugin DaemonSet, at the version the meta chart resolves, held to the connectivity chart's vm-manager exceptions."""
    url, constraint, values = component_release(meta, VM_MANAGER, ["--namespace", VM_MANAGER_NAMESPACE, *VM_MANAGER_ON])
    workloads = component_workloads(VM_MANAGER, url, constraint, values, VM_MANAGER_NAMESPACE)
    if {w["kind"] for w in workloads} != {"Deployment", "DaemonSet"}:
        fail(f"the vm-manager chart renders {[w['name'] for w in workloads]}, not its Deployment and its device plugin DaemonSet")
    docs = render(connectivity, [*CONNECTIVITY_ON, *FLEET_APIS, "--namespace", VM_MANAGER_NAMESPACE, *VM_MANAGER_ON])
    pes, cel = split([d for d in docs if d["kind"] == "PolicyException" and d["metadata"]["name"].startswith(VM_MANAGER)])
    hold_cel(pes, cel)
    hold_cel_match(workloads, pes, cel)
    used = hold(workloads, pes)
    if used != {pe["metadata"]["name"] for pe in pes}:
        fail(f"the vm-manager exceptions {sorted(pe['metadata']['name'] for pe in pes)} are not all used by its workloads ({sorted(used)})")
    print("ok: vm-manager's Deployment and device plugin DaemonSet are held to the connectivity chart's vm-manager exceptions; none with the component off")


def companion(meta: str, connectivity: str, preset: str, fixture: str) -> None:
    """The CSI companion's controller and node plugin, held to the exceptions the meta chart renders for them."""
    docs = render(connectivity, [*CONNECTIVITY_ON, *FLEET_APIS, "--namespace", COMPANION_NAMESPACE, "-f", fixture])
    if any(d["kind"] == "PolicyException" and d["metadata"]["name"].startswith(COMPANION) for d in docs):
        fail(f"the connectivity render carries a CSI companion exception ({preset}); Helm would create it after the workloads it excepts")
    workloads = [{
        "name": f"{d['kind']} {d['metadata']['namespace']}/{d['metadata']['name']} (the CSI companion, preset {preset})",
        "kind": d["kind"],
        "namespace": d["metadata"]["namespace"],
        "resourceName": d["metadata"]["name"],
        "labels": d["metadata"].get("labels") or {},
        "spec": d["spec"]["template"]["spec"],
    } for d in docs if d["kind"] in ("Deployment", "DaemonSet") and d["metadata"]["name"].startswith(COMPANION)]
    if {w["kind"] for w in workloads} != {"Deployment", "DaemonSet"}:
        fail(f"the CSI companion ({preset}) renders {[w['name'] for w in workloads]}, not one Deployment and one DaemonSet")
    meta_docs = render(meta, ["-f", f"{meta}/ci/ci-values.yaml", "--set", "components.flux.enabled=false", "--namespace", COMPANION_NAMESPACE,
                              "--set", "kyvernoPolicies.enabled=true", *FLEET_APIS, *ON, "-f", fixture, *RELEASABLE])
    pes, cel = split([d for d in meta_docs if d["kind"] == "PolicyException" and d["metadata"]["name"].startswith(COMPANION)])
    hold_cel(pes, cel)
    hold_cel_match(workloads, pes, cel)
    used = hold(workloads, pes)
    if used != {pe["metadata"]["name"] for pe in pes}:
        fail(f"the CSI companion's exceptions {sorted(pe['metadata']['name'] for pe in pes)} are not all used by its workloads ({sorted(used)})")


def main(meta: str, connectivity: str) -> int:
    # Substrate 2.0 is three workload releases: the control plane, atelet and
    # the pod certificate controller.
    workloads = [WORKER_POD]
    for release in SUBSTRATE_RELEASES:
        url, constraint, values, namespace = component_release_in(meta, release, ON)
        workloads = [*component_workloads(release, url, constraint, values, namespace), *workloads]
    pes, cel = split(render(connectivity, [*CONNECTIVITY_ON, *FLEET_APIS]))
    if not pes:
        fail("the connectivity render carries no PolicyException with kagent, Substrate and Kyverno on")
    if any(pe["metadata"]["name"].startswith(COMPANION) for pe in pes + cel):
        fail("a CSI companion exception renders without the companion's block")
    if any(pe["metadata"]["name"].startswith(VM_MANAGER) for pe in pes):
        fail("a vm-manager exception renders with the component off")
    hold_cel(pes, cel)
    hold_cel_match(workloads, pes, cel)
    used = hold(workloads, pes)
    for pe in pes:
        name = pe["metadata"]["name"]
        if name in used:
            continue
        if name not in OTHER_EXCEPTIONS:
            fail(f"PolicyException {name} matches no Substrate workload")
        if rules_named(pe) != OTHER_EXCEPTIONS[name]:
            fail(f"PolicyException {name} names {sorted(rules_named(pe))}, expected {sorted(OTHER_EXCEPTIONS[name])}")
        print(f"ok: {name}: {sorted(OTHER_EXCEPTIONS[name])} (not a Substrate workload)")
    for pe in pes:
        if re.search(r"\bapp: kagent\b", yaml.safe_dump(pe["spec"]["match"])):
            fail(f"PolicyException {pe['metadata']['name']} selects app: kagent, the v1alpha2 agent Deployments' label; nothing carries it on kagent API v2")
    for pe in cel:
        if any(cel_matches(pe, kind, ns, "kagent-agent", {"app": "kagent"}) for kind in ("Deployment", "Pod") for ns in {KAGENT_NAMESPACE, SUBSTRATE_NAMESPACE}):
            fail(f"the {CEL} PolicyException {pe['metadata']['name']} selects app: kagent")
    print("ok: no exception selects app: kagent")
    serving(connectivity)
    organizations(connectivity)
    vm_manager(meta, connectivity)
    for preset, fixture in COMPANION_FIXTURES.items():
        companion(meta, connectivity, preset, fixture)
    print("ok: the CSI companion's controller and node plugin are held to csi-companion-controller and csi-companion-node, rendered by the meta chart, per preset; "
          "none in the connectivity render, none without the block")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1], sys.argv[2]))
