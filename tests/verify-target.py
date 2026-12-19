#!/usr/bin/env python3
"""Assert one release of this chart per target cluster (giantswarm/agent-platform#328).

The serving slice (#326) and the runtime slice (#317) are values profiles of this
chart that cluster-manager installs as ONE `<cluster>-agent-platform` release per
target cluster — beside the platform's own release on the installation's cluster,
or onto a workload cluster that runs no Flux, through the installation's Flux the
way the fleet installs every workload-cluster app. Each case below pins one
property that shape relies on:

- the target knob: gitops.target.kubeConfig.secretRef stamps spec.kubeConfig.secretRef
  (name, and key when set) onto EVERY HelmRelease the component loop renders and
  changes nothing else — the knob render minus those lines is the default render;
  unset, no HelmRelease carries kubeConfig;
- the goldens: the default and CI renders of the meta chart and the default,
  full and Backstage renders of the connectivity chart are what tests/golden/
  says they are. The baseline is committed, so an intended change is
  `make golden-update` and its diff is reviewed in the pull request; there is
  nothing to hold equal and nothing to clean up once it merges;
- the toggles: components.muster.enabled / components.dicebear.enabled off render
  no release of theirs, the roster forwarded to the connectivity release says so,
  and the connectivity chart drops their references — muster's /mcp route, the
  muster egress policy and every policy rule that selects its pods; the avatars
  host in the portal's CSP;
- the guards that can be asserted offline: the knob with the bundled engine on
  fails naming the engine; the schema refuses an unknown key under gitops.target.
  The lookup guards (a foreign helm-controller with the engine on; a second owner
  of a component's CRDs, components.<name>.ownedCrds) need a live cluster and are
  asserted there (README, "One release per target cluster");
- no hook Job renders with the knob (a hook runs where the chart is installed, not
  on the target);
- the slices: the serving- and runtime-shaped toggle sets (ci/test-slice-*-values.yaml)
  render alone and combined, the combined release is the union, and every
  OCIRepository / HelmRelease of the first slice is byte-identical in the combined
  render (switching the second slice on is an in-place upgrade: nothing renames
  or moves; the connectivity release's values follow the roster by design);
  agentgateway follows the target: no release beside the platform's own, a
  release with the target knob (ci/test-target-values.yaml), every HelmRelease
  then carrying the kubeConfig.

Deliberately stdlib-only: the CI image has no PyYAML. HELM selects the binary.
"""

import os
import re
import subprocess
import sys

HELM = os.environ.get("HELM", "helm")
FLEET_APIS = [
    "--api-versions", "kyverno.io/v1",
    "--api-versions", "policies.kyverno.io/v1",
    "--api-versions", "policies.kyverno.io/v1/PolicyException",
    "--api-versions", "cilium.io/v2",
    "--api-versions", "monitoring.coreos.com/v1",
    "--api-versions", "gateway.networking.k8s.io/v1",
    "--api-versions", "gateway.envoyproxy.io/v1alpha1",
]
# Makefile.custom.mk's VM: the ingress guard satisfied, the Harness's
# snapshot store set, the fleet's API groups served.
VM = ["--set", "ingress.parentRefs[0].name=x", "--set", "kagent.harness.snapshotLocation=s3://ci-agent-snapshots/agents", "--set", "kagent.database.postgres.readWriteConnectionStringSecretRef.name=kagent-db", "--set", "substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-db", *FLEET_APIS]
ENGINE_OFF = ["--set", "components.flux.enabled=false"]
# The installation's Dex, a platform input every slice is layered over: the
# runtime slice's kagent controller (the kagent-extensions binary) identifies
# people by its tokens.
PLATFORM = ["--set", "global.identity.issuerUrl=https://dex.ci.example.com",
            "--set", "kagent.controller.auth.audiences[0]=agent-platform"]
FLUX_KINDS = {"OCIRepository", "HelmRelease"}
# The hook identity and its policy (hooks/*.yaml), the only objects an engine-off
# render may carry besides Flux documents (the serving teardown's, with the slice on).
HOOK_OBJECTS = {("ServiceAccount", "t-hooks"), ("ClusterRole", "t-hooks"), ("ClusterRoleBinding", "t-hooks"),
                ("Role", "t-hooks"), ("RoleBinding", "t-hooks"), ("NetworkPolicy", "t-hooks"), ("CiliumNetworkPolicy", "t-hooks")}
KNOB = ["--set", "gitops.target.kubeConfig.secretRef.name=wc01-kubeconfig"]
KNOB_KEY = ["--set", "gitops.target.kubeConfig.secretRef.key=value"]
# The connectivity chart with everything that references muster on: the
# agentgateway wiring (its /mcp route, the data-plane and controller policies),
# the Substrate egress and muster's own in-cluster MCP egress.
CONN_FULL = [
    *VM,
    "--set", "components.agentgateway.enabled=true",
    "--set", "components.kagent.enabled=true", "--set", "kagent.database.postgres.readWriteConnectionStringSecretRef.name=kagent-db", "--set", "substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-db", "--set", "components.substrate.enabled=true",
    "--set", "components.substrate-crds.enabled=true", "--set", "networkPolicy.musterInClusterMcpPorts[0]=8080",
]
# Makefile.custom.mk's WIRING_BACKSTAGE: the portal on, whose CSP carries the avatars host.
CONN_BACKSTAGE = [
    *VM, "--namespace", "agent-platform",
    "--set", "global.domain=ci.example.com", "--set", "global.identity.issuerUrl=https://dex.ci.example.com",
    "--set", "global.identity.clientId=agent-platform", "--set", "global.identity.existingSecret=agent-platform-idp",
    "--set", "global.gatewayApi.parentRefs[0].name=giantswarm-default",
    "--set", "global.gatewayApi.parentRefs[0].namespace=envoy-gateway-system",
    "--set", "components.backstage.enabled=true",
]


def helm(chart: str, flags: list[str], expect_failure: bool = False) -> str:
    try:
        result = subprocess.run([HELM, "template", "t", chart, *flags], capture_output=True, text=True, check=False)
    except OSError as e:
        # HELM names nothing runnable. Say so once, here, rather than in a
        # traceback from whichever check happens to render first.
        sys.exit(f"FAIL: cannot run the helm binary HELM={HELM!r}: {e.strerror}")
    if expect_failure:
        if result.returncode == 0:
            sys.exit(f"FAIL: render of {chart} {' '.join(flags)} succeeded, a failure was expected")
        return result.stderr
    if result.returncode != 0:
        sys.exit(f"FAIL: render of {chart} {' '.join(flags)} failed\n{result.stderr}")
    return result.stdout


def documents(manifest: str) -> dict[tuple[str, str], str]:
    """(kind, name) -> document, for every rendered object."""
    docs = {}
    for doc in manifest.split("\n---\n"):
        kind = re.search(r"^kind: (\S+)$", doc, re.M)
        name = re.search(r"^  name: (\S+)$", doc, re.M)
        if kind and name:
            docs[(kind.group(1), name.group(1))] = doc.strip("\n")
    return docs


def releases(manifest: str) -> set[str]:
    return {name for kind, name in documents(manifest) if kind == "HelmRelease"}


def targeted(doc: str) -> str:
    """A default-render Flux document as the target knob places it (#688): its own,
    its chartRef's and its dependsOn names prefixed with the release name, its
    workloads and their Helm storage in agent-platform, so the namespace a
    release's values name for the platform's pods (the kagent controller's
    NetworkPolicy peers, controller.networkPolicy.from) is agent-platform too,
    and so is the namespace of a derived MCP backend entry
    (networkPolicy.mcpBackends.<key>.namespace: the component's pods) and the
    skill-manager's Service that agent-manager is pointed at (skillManager.url
    and, on the connectivity release, agentManager.skillManager.namespace), and
    muster's in-cluster address its consumers are given (muster.url, muster.mcpUrl,
    muster.bindingsUrl, Substrate's muster credential provider address), and agent-manager's
    namespace muster's session bindings and approval binder name
    (muster.credentialProvider.sessionBindings.allowedFrom,
    rbac.approvalBinder.subjects, networkPolicy.musterSessionBindingsNamespace),
    and the substrate release the substrate-atelet release reads its shared
    resources from (substrateReleaseName)."""
    out, section, backends, skills, agentManagerNs = [], "", -1, -1, -1
    for line in doc.split("\n"):
        if re.match(r"^  \S", line):
            section = line.strip()
        indent = len(line) - len(line.lstrip())
        if backends >= 0 and line.strip() and indent <= backends:
            backends = -1
        if skills >= 0 and line.strip() and indent <= skills:
            skills = -1
        if agentManagerNs >= 0 and line.strip() and indent <= agentManagerNs:
            agentManagerNs = -1
        if re.match(r"^ +mcpBackends:$", line):
            backends = indent
        elif re.match(r"^ +skillManager:$", line):
            skills = indent
        elif re.match(r"^ +(sessionBindings|approvalBinder):$", line):
            agentManagerNs = indent
        elif (backends >= 0 or skills >= 0) and re.match(r"^ +namespace: default$", line):
            line = line.replace(": default", ": agent-platform")
        elif agentManagerNs >= 0 and re.match(r"^ +(- )?namespace: default$", line):
            line = line.replace(": default", ": agent-platform")
        elif re.match(r"^ +musterSessionBindingsNamespace: default$", line):
            line = line.replace(": default", ": agent-platform")
        elif skills >= 0 and re.match(r"^ +url: http://[^.]+\.default\.svc\.cluster\.local[:/]", line):
            line = line.replace(".default.svc.", ".agent-platform.svc.", 1)
        elif section == "values:" and re.match(r"^ +(url|mcpUrl|bindingsUrl): http://muster\.default\.svc\.cluster\.local:|^ +hostname: muster\.default\.svc\.cluster\.local$", line):
            line = line.replace(".default.svc.", ".agent-platform.svc.", 1)
        elif section == "values:" and re.match(r"^ +- address: muster\.default\.svc:\d+$", line):
            line = line.replace(".default.svc:", ".agent-platform.svc:", 1)
        elif section == "values:" and line == "    substrateReleaseName: substrate":
            line = "    substrateReleaseName: t-substrate"
        if re.match(r"^  name: ", line) and section.startswith("name:"):
            line = line.replace("name: ", "name: t-", 1)
        elif section in ("chartRef:", "dependsOn:") and re.match(r"^    (- )?name: ", line):
            line = line.replace("name: ", "name: t-", 1)
        elif re.match(r"^ +kubernetes\.io/metadata\.name: default$", line):
            line = line.replace(": default", ": agent-platform")
        elif line == "  targetNamespace: default":
            out.append("  targetNamespace: agent-platform")
            line = "  storageNamespace: agent-platform"
        out.append(line)
    return "\n".join(out)


def without_platform_agents(doc: str) -> str:
    """The document without agent-manager's muster.toolApproval.platformReleases,
    platformAgents or releaseNamespaces block: with a remote target agent-manager
    gets the default agent's approval values instead of its release, and no
    trusted release namespace, whose releases it could not read there
    (tests/verify-tool-approval.py, check_default_agent_on_remote_target,
    check_release_namespaces)."""
    out, skip = [], -1
    for line in doc.split("\n"):
        indent = len(line) - len(line.lstrip())
        if skip >= 0 and line.strip() and indent <= skip and not line.lstrip().startswith("- "):
            skip = -1
        elif skip >= 0 and line.strip() and indent < skip:
            skip = -1
        if skip >= 0:
            continue
        if re.match(r"^ +(platformReleases|platformAgents|releaseNamespaces):$", line):
            skip = indent
            continue
        out.append(line)
    return "\n".join(out)


def ok(msg: str) -> None:
    print(f"ok: {msg}")


def check_knob(meta: str) -> None:
    ci = ["-f", f"{meta}/ci/ci-values.yaml", *ENGINE_OFF]
    plain = helm(meta, ci)
    if "kubeConfig:" in plain:
        sys.exit("FAIL: a HelmRelease carries kubeConfig without the target knob")
    for flags, lines in ((KNOB, ["  kubeConfig:", "    secretRef:", "      name: wc01-kubeconfig"]),
                         (KNOB + KNOB_KEY, ["  kubeConfig:", "    secretRef:", "      name: wc01-kubeconfig", "      key: value"])):
        knob = helm(meta, [*ci, *flags])
        docs = documents(knob)
        hrs = [d for (kind, _), d in docs.items() if kind == "HelmRelease"]
        block = "\n".join(lines)
        missing = [d for d in hrs if block not in d]
        if not hrs or missing:
            sys.exit(f"FAIL: {len(missing)} of {len(hrs)} HelmReleases lack the kubeConfig block with {flags}")
        if knob.count("  kubeConfig:") != len(hrs):
            sys.exit("FAIL: kubeConfig rendered outside a HelmRelease")
        # The Flux documents minus the kubeConfig lines are the default's placed on
        # a target (targeted: the names prefixed, the workloads and their Helm
        # storage in agent-platform); what else leaves the render is the hook
        # family (a hook runs where the chart is installed — check_hooks).
        stripped = {k: without_platform_agents("\n".join(line for line in d.split("\n") if line not in lines)) for k, d in docs.items() if k[0] in FLUX_KINDS}
        expected = {(k[0], f"t-{k[1]}"): without_platform_agents(targeted(d)) for k, d in documents(plain).items() if k[0] in FLUX_KINDS}
        if stripped != expected:
            diff = sorted(k for k in set(stripped) | set(expected) if stripped.get(k) != expected.get(k))
            sys.exit(f"FAIL: the knob changed an OCIRepository / HelmRelease beyond the kubeConfig lines and the target placement ({flags}): {diff}")
        placed = {(k[0], f"t-{k[1]}") if k[0] in FLUX_KINDS else k: k for k in documents(plain)}
        gone = {k for p, k in placed.items() if p not in docs}
        if not gone <= HOOK_OBJECTS or {k for k in docs if k not in placed}:
            sys.exit(f"FAIL: the knob changed the render beyond the kubeConfig lines and the hooks: gone={sorted(gone)}")
        ok(f"every one of the {len(hrs)} HelmReleases carries the kubeConfig secretRef ({', '.join(f.split('.')[-1] for f in flags[1::2])}), nothing else changed")
    for f in ("test-target-values.yaml", "test-slice-serving-values.yaml", "test-slice-runtime-values.yaml"):
        helm(meta, [*PLATFORM, "-f", f"{meta}/ci/{f}"])
    ok("the target and slice fixtures each render alone")


GOLDEN_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "golden")
# The shapes whose rendered output is committed under tests/golden/. `meta` and
# `connectivity` are substituted for the chart directories at call time.
GOLDEN_SHAPES = [
    ("meta-default", "meta", []),
    ("meta-ci-engine-off", "meta", ["-f", "{meta}/ci/ci-values.yaml", *ENGINE_OFF]),
    ("connectivity-default", "connectivity", VM),
    ("connectivity-full", "connectivity", CONN_FULL),
    ("connectivity-backstage", "connectivity", CONN_BACKSTAGE),
]


# A block scalar's header: `key: |`, `key: |-`, `key: >`, and so on. Its content
# is every following line that is blank or indented deeper than the header.
BLOCK_SCALAR = re.compile(r"^(\s*)\S.*[|>][-+]?\d*$")


def normalize(render: str) -> str:
    """The render as it is committed: trailing whitespace off every line, and
    blank lines dropped OUTSIDE block scalars.

    This is the whole difference between `helm template` on the 3.17.x CI pins
    and on a 4.x a developer is likely to have — measured, not assumed, over all
    five shapes: the two binaries render these charts identically once it is
    applied.

    A blank line INSIDE a block scalar is content — a hook Job's script, a
    dashboard's JSON — so it is kept and a change to one fails the check;
    the blank lines that TRAIL a scalar are where the two helm minors disagree,
    so those go. Collapsing them too would have left a drift detector with a blind
    spot exactly where the rendered text is a program.
    """
    out: list[str] = []
    pending: list[str] = []  # blank lines inside a scalar, kept only if content follows
    content_indent: int | None = None
    for line in (l.rstrip() for l in render.split("\n")):
        if content_indent is not None:
            if line == "":
                pending.append(line)
                continue
            if len(line) - len(line.lstrip()) >= content_indent:
                out.extend(pending)
                pending = []
                out.append(line)
                continue
            pending = []  # the scalar ended: its trailing blanks are the helm 3/4 difference
            content_indent = None
        if line == "":
            continue
        out.append(line)
        header = BLOCK_SCALAR.match(line)
        if header:
            content_indent = len(header.group(1)) + 1
    return "\n".join(out).strip() + "\n"


# The helm minor the committed renders were produced with, and the one CI pins
# (.circleci/custom.yml). It matters for this check and no other: helm 3 writes
# a null-valued key into a forwarded values tree (`maxUnavailable: null`, which
# this chart uses as the "explicitly cleared" marker) and helm 4 omits it, so
# the two disagree on the committed bytes. Every other target renders both sides
# with the same binary and never sees it.
HELM_PIN = "v3.17"


def require_pinned_helm(what: str) -> None:
    try:
        version = subprocess.run([HELM, "version", "--short"], capture_output=True, text=True).stdout.strip()
    except OSError:
        version = ""  # HELM names nothing runnable; the message below says what to point it at
    if not version.startswith(HELM_PIN):
        sys.exit(
            f"FAIL: {what} needs helm {HELM_PIN}.x, the version CI pins and the committed renders "
            f"were produced with; this is {version or 'not a helm binary'}. helm 3 and helm 4 disagree "
            "on whether a null-valued key survives into a forwarded values tree, so the bytes would "
            f"differ for that reason alone. Point HELM at a {HELM_PIN}.x binary:\n"
            "    make pinned-helm    # downloads it into .bin/ once and prints the HELM= to pass\n"
            '    make verify-target HELM=<the path it printed>'
        )


def golden_shapes(meta: str, connectivity: str) -> list:
    charts = {"meta": meta, "connectivity": connectivity}
    return [(name, charts[which], [f.format(meta=meta) for f in flags]) for name, which, flags in GOLDEN_SHAPES]


def check_golden(meta: str, connectivity: str) -> None:
    """Every shape renders what tests/golden/ says it renders.

    The baseline is a file in the repository, not another commit. An intended
    change is `make golden-update`, whose diff lands in the pull request for a
    reviewer to read — so the rendered blast radius of a values or helper edit
    is reviewed rather than suppressed. Nothing has to be held equal, and
    nothing has to be cleaned up afterwards: the regenerated file IS the new
    baseline (giantswarm/agent-platform#455, #501, #529, #530, #531 were all
    cleanups the moving baseline made necessary).
    """
    require_pinned_helm("the golden comparison")
    stale = []
    for name, chart, flags in golden_shapes(meta, connectivity):
        path = os.path.join(GOLDEN_DIR, f"{name}.yaml")
        rendered = normalize(helm(chart, flags))
        if not os.path.isfile(path):
            stale.append(f"{name}: tests/golden/{name}.yaml does not exist")
            continue
        with open(path) as f:
            committed = f.read()
        if rendered == committed:
            continue
        import difflib
        excerpt = list(difflib.unified_diff(
            committed.splitlines(), rendered.splitlines(),
            f"tests/golden/{name}.yaml", "this tree", lineterm="", n=2))[:40]
        stale.append(f"{name} renders something else than tests/golden/{name}.yaml says\n" + "\n".join(excerpt))
    if stale:
        sys.exit("FAIL: " + "\n\n".join(stale) + "\n\nIf the change is intended, run `make golden-update` and "
                 "commit the result: the diff is what a reviewer reads to see which objects moved.")
    ok(f"{len(GOLDEN_SHAPES)} renders match tests/golden/")


def update_golden(meta: str, connectivity: str) -> int:
    require_pinned_helm("`make golden-update`")
    os.makedirs(GOLDEN_DIR, exist_ok=True)
    for name, chart, flags in golden_shapes(meta, connectivity):
        path = os.path.join(GOLDEN_DIR, f"{name}.yaml")
        with open(path, "w") as f:
            f.write(normalize(helm(chart, flags)))
        print(f"wrote tests/golden/{name}.yaml")
    return 0


def check_toggles(meta: str, connectivity: str) -> None:
    ci = ["-f", f"{meta}/ci/ci-values.yaml", *ENGINE_OFF]
    for name in ("muster", "dicebear"):
        off = helm(meta, [*ci, "--set", f"components.{name}.enabled=false"])
        docs = documents(off)
        if ("HelmRelease", name) in docs or ("OCIRepository", name) in docs:
            sys.exit(f"FAIL: components.{name}.enabled=false still rendered the {name} release")
        roster = f"\n      {name}:\n        enabled: false\n"
        if roster not in docs[("HelmRelease", "agent-platform-connectivity")]:
            sys.exit(f"FAIL: the roster forwarded to connectivity does not say {name}: enabled: false")
        ok(f"components.{name}.enabled=false: no release, the roster says so")

    on = helm(connectivity, CONN_FULL)
    off = helm(connectivity, [*CONN_FULL, "--set", "components.muster.enabled=false"])
    markers = ("app.kubernetes.io/name: muster", "muster-mcp-egress", "value: /mcp")
    for marker in markers:
        if marker not in on:
            sys.exit(f"FAIL: the full connectivity render lacks {marker!r} with muster on (the fixture is stale)")
        if marker in off:
            sys.exit(f"FAIL: connectivity still renders {marker!r} with components.muster.enabled=false")
    # Without muster there is no ingress topology (#252): the data plane in front
    # of it goes with the /mcp route. The Role that
    # lists muster's MCPServers to every signed-in person (#706) goes too; the
    # Role of the agents' Flux identity stays with kagent, so Roles count by name.
    on_docs, off_docs = documents(on), documents(off)
    kinds = {kind for kind, _ in on_docs} - {kind for kind, _ in off_docs}
    if any(kind == "Role" and (kind, name) not in off_docs for kind, name in on_docs):
        kinds.add("Role")
    if kinds != {"HTTPRoute", "Gateway", "AgentgatewayParameters", "AgentgatewayPolicy", "Role"}:
        sys.exit(f"FAIL: muster off dropped {sorted(kinds)} from the connectivity render; expected the /mcp HTTPRoute, the data plane in front of muster and the MCPServer viewer Role")
    ok("connectivity with muster off: no /mcp route, no data plane, no muster egress policy, no rule selecting muster pods")

    on = helm(connectivity, CONN_BACKSTAGE)
    off = helm(connectivity, [*CONN_BACKSTAGE, "--set", "components.dicebear.enabled=false"])
    if "https://avatars.ci.example.com" not in on:
        sys.exit("FAIL: the portal's CSP lacks the avatars host with dicebear on")
    if "avatars." in off:
        sys.exit("FAIL: the portal's CSP still names the avatars host with components.dicebear.enabled=false")
    ok("connectivity with dicebear off: the avatars host leaves the portal's CSP")


def check_guards(meta: str) -> None:
    ci = ["-f", f"{meta}/ci/ci-values.yaml"]
    err = helm(meta, [*ci, *KNOB], expect_failure=True)
    if "cannot be combined with the bundled Flux engine" not in err:
        sys.exit(f"FAIL: the knob with the engine on failed for the wrong reason:\n{err}")
    ok("the target knob with the bundled engine on fails naming the engine")
    err = helm(meta, [*ci, *ENGINE_OFF, "--set", "gitops.target.bogus=1"], expect_failure=True)
    if "gitops" not in err or "bogus" not in err.lower() and "additional propert" not in err.lower():
        sys.exit(f"FAIL: gitops.target.bogus was not refused by the schema:\n{err}")
    ok("an unknown key under gitops.target is refused by the schema")


def check_hooks(meta: str) -> None:
    runtime = [*PLATFORM, "-f", f"{meta}/ci/test-slice-runtime-values.yaml"]
    jobs = lambda m: sum(1 for kind, _ in documents(m) if kind == "Job")
    if jobs(helm(meta, runtime)):
        sys.exit("FAIL: the runtime shape (engine off) renders a hook Job; a cluster's own Flux gets no hook of the kagent line")
    with_knob = helm(meta, [*runtime, "-f", f"{meta}/ci/test-target-values.yaml"])
    # A ServiceAccount object (a document), not a subject named in a
    # release's values (muster's editor placeholders are ServiceAccount
    # subjects).
    if jobs(with_knob) or any(kind == "ServiceAccount" for kind, _ in documents(with_knob)):
        sys.exit("FAIL: a hook Job or its identity renders with the target knob; hooks run on the installation, not on the target")
    ok("no hook Job renders with the target knob, none without it on the runtime shape")


def check_slices(meta: str) -> None:
    ci = f"{meta}/ci"
    serving = helm(meta, [*PLATFORM, "-f", f"{ci}/test-slice-serving-values.yaml"])
    runtime = helm(meta, [*PLATFORM, "-f", f"{ci}/test-slice-runtime-values.yaml"])
    both = helm(meta, [*PLATFORM, "-f", f"{ci}/test-slice-serving-values.yaml", "-f", f"{ci}/test-slice-runtime-values.yaml"])
    s, r, b = releases(serving), releases(runtime), releases(both)
    if not (s and r) or s & r != {"agent-platform-connectivity"} or b != s | r:
        sys.exit(f"FAIL: the combined release is not the union of the slices: serving={sorted(s)} runtime={sorted(r)} both={sorted(b)}")
    if "muster" in b or "dicebear" in b or "valkey" in b or "agentgateway" in b or "model-manager" in b:
        sys.exit(f"FAIL: a slice beside the platform's release renders a component the platform's release owns: {sorted(b)}")
    for kind_name, doc in documents(serving).items():
        if kind_name[1] == "agent-platform-connectivity":
            continue
        # A hook object is no installed object: Helm creates it for its events and removes it again, so the hook
        # identity's event list growing with the second slice's hooks changes nothing an in-place upgrade keeps.
        if "\n    helm.sh/hook: " in doc:
            continue
        if documents(both).get(kind_name) != doc:
            sys.exit(f"FAIL: {kind_name} of the serving slice changed when the runtime slice was switched on (not an in-place upgrade)")
    ok(f"serving ({len(s)}) + runtime ({len(r)}) = one release of {len(b)} HelmReleases; the first slice's documents unchanged when the second is switched on")

    target = helm(meta, ["-f", f"{ci}/test-slice-serving-values.yaml", "-f", f"{ci}/test-target-values.yaml"])
    t = {name.removeprefix("t-") for name in releases(target)}
    if t != s | {"agentgateway"}:
        sys.exit(f"FAIL: the serving slice with the target knob should add exactly agentgateway: {sorted(t)}")
    if target.count("  kubeConfig:") != len(t) or "      name: wc01-kubeconfig" not in target:
        sys.exit("FAIL: not every HelmRelease of the targeted slice carries the kubeConfig")
    ok("agentgateway follows the target: off beside the platform's release, on with the knob; every targeted HelmRelease carries the kubeConfig")


def check_placement(meta: str) -> None:
    """giantswarm/agent-platform#688: a targeted release's children are named per
    target and land, Helm storage included, in a namespace of the platform's own on
    the target; two targeted releases in one namespace share no child."""
    slice_ = ["-f", f"{meta}/ci/test-slice-serving-values.yaml", "-f", f"{meta}/ci/test-target-values.yaml"]
    def flux(release: str, extra: list[str]) -> dict[tuple[str, str], str]:
        out = subprocess.run([HELM, "template", release, meta, "--namespace", "org-acme", *slice_, *extra],
                             capture_output=True, text=True, check=False)
        if out.returncode != 0:
            sys.exit(f"FAIL: render of the targeted slice {release} failed\n{out.stderr}")
        return {k: d for k, d in documents(out.stdout).items() if k[0] in FLUX_KINDS}
    one, two = flux("wc01-agent-platform", []), flux("wc02-agent-platform", ["--set", "gitops.target.kubeConfig.secretRef.name=wc02-kubeconfig"])
    if set(one) & set(two):
        sys.exit(f"FAIL: two targeted releases in one namespace share children: {sorted(set(one) & set(two))}")
    for (kind, name), doc in one.items():
        if not name.startswith("wc01-agent-platform-"):
            sys.exit(f"FAIL: {kind} {name} is not named after its release")
        if kind == "HelmRelease":
            component = name.removeprefix("wc01-agent-platform-")
            for line in (f"  releaseName: {component}", "  targetNamespace: agent-platform", "  storageNamespace: agent-platform"):
                if f"\n{line}\n" not in f"\n{doc}\n":
                    sys.exit(f"FAIL: HelmRelease {name} lacks `{line.strip()}`")
            # Its chart comes from its own OCIRepository: the child name, or with the
            # version for a chart released with this one (agent-platform.sourceName).
            ref = re.search(r"^  chartRef:\n    kind: OCIRepository\n    name: (\S+)$", doc, re.M)
            if not ref or ("OCIRepository", ref.group(1)) not in one or not (ref.group(1) == name or ref.group(1).startswith(f"{name}-")):
                sys.exit(f"FAIL: HelmRelease {name} does not take its chart from an OCIRepository of its own: {ref and ref.group(1)}")
            for dep in re.findall(r"^    - name: (\S+)$", doc, re.M):
                if not dep.startswith("wc01-agent-platform-"):
                    sys.exit(f"FAIL: HelmRelease {name} depends on {dep}, not a child of its own release")
    set_ = flux("wc01-agent-platform", ["--set", "gitops.target.name=wc01", "--set", "gitops.targetNamespace=ai"])
    names = {name for _, name in set_}
    if names != {"wc01-" + name.removeprefix("wc01-agent-platform-") for _, name in one}:
        sys.exit(f"FAIL: gitops.target.name does not name the children: {sorted(names)}")
    if any("  targetNamespace: ai\n" not in d for (k, _), d in set_.items() if k == "HelmRelease"):
        sys.exit("FAIL: gitops.targetNamespace does not place a targeted release's children")
    ok(f"a targeted release's {len(one)} Flux children are named after it, install and store into agent-platform, and share no name with a second targeted release in the namespace; gitops.target.name and gitops.targetNamespace override both")


def check_muster_url(meta: str) -> None:
    """muster's in-cluster address, which agent-manager, the default agent,
    toolchain-manager and Substrate's egress (muster's credential provider,
    atenetEgress.extraCredentialProviders) are given, names the namespace muster
    lands in on the target, never the release's org namespace on the installation;
    muster's own namespace (components.muster.targetNamespace) wins."""
    base = ["--namespace", "org-acme", "-f", f"{meta}/ci/ci-values.yaml", *ENGINE_OFF, *KNOB, *PLATFORM,
            "--set", "global.identity.clientId=agent-platform", "--set", "gitops.targetNamespace=ai",
            "--set", "components.kagent.enabled=true", "--set", "kagent.harness.snapshotLocation=s3://ci/kagent",
            "--set", "kagent.database.postgres.readWriteConnectionStringSecretRef.name=kagent-db", "--set", "substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-db",
            "--set", "muster.muster.oauth.server.enabled=true", "--set", "muster.muster.oauth.server.baseUrl=https://muster.ci.example.com",
            "--set", "components.toolchain-manager.enabled=true"]
    consumers = {
        "t-agent-manager": "      url: http://muster.{ns}.svc.cluster.local:8090/mcp",
        "t-default-agent": "      url: http://muster.{ns}.svc.cluster.local:8090/mcp",
        "t-substrate": "      - address: muster.{ns}.svc:50051",
        "t-toolchain-manager": "      mcpUrl: http://muster.{ns}.svc.cluster.local:8090/mcp",
    }
    for ns, extra in (("ai", []), ("mcp", ["--set", "components.muster.targetNamespace=mcp"])):
        out = helm(meta, [*base, *extra])
        docs = documents(out)
        for release, line in consumers.items():
            doc = docs.get(("HelmRelease", release))
            if doc is None:
                sys.exit(f"FAIL: HelmRelease {release} is not rendered")
            if f"\n{line.format(ns=ns)}\n" not in f"\n{doc}\n":
                sys.exit(f"FAIL: HelmRelease {release} does not name muster in {ns}: `{line.format(ns=ns).strip()}` missing")
        if "muster.org-acme.svc" in out:
            sys.exit("FAIL: a targeted release names muster in its own org namespace")
    ok("a targeted release gives agent-manager, the default agent, toolchain-manager and Substrate's egress muster's address in its namespace: gitops.targetNamespace, or components.muster.targetNamespace")

def main(meta: str, connectivity: str) -> int:
    check_knob(meta)
    check_golden(meta, connectivity)
    check_toggles(meta, connectivity)
    check_guards(meta)
    check_hooks(meta)
    check_slices(meta)
    check_placement(meta)
    check_muster_url(meta)
    return 0


if __name__ == "__main__":
    argv = [a for a in sys.argv[1:] if a != "--update"]
    if len(argv) != 2:
        sys.exit(f"usage: {sys.argv[0]} [--update] <meta chart dir> <connectivity chart dir>")
    if "--update" in sys.argv[1:]:
        sys.exit(update_golden(argv[0], argv[1]))
    sys.exit(main(argv[0], argv[1]))
