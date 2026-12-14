#!/usr/bin/env python3
"""Assert the workspace-manager component behind the one switch workspaces.enabled
(giantswarm/agent-platform#884).

Workspaces are an Organization's repositories mirrored on one shared volume in the
kagent namespace and a directory per Session; the workspace-manager (giantswarm/workspace-manager) serves them as MCP tools through
muster. Each case below pins one property of its wiring:

- off by default: no release, and the render is byte-identical to the render
  without the component, its roster entry and blocks removed (default, CI and kagent
  shapes of the meta chart, the connectivity chart's default and CI renders): the
  connectivity release receives neither the
  roster entry (gatedRoster) nor the three blocks (gatedValues);
- the switch: workspaces.enabled turns the component on, beside the storage
  slices' workspaces.storage and workspaces.substrate (the lab's block,
  tests/fixtures/workspaces-lab-values.yaml), which both schemas take; an explicit
  components.workspace-manager.enabled that disagrees fails the render either way
  round, one that agrees passes; the switch on with components.kagent off fails
  naming kagent, whose namespace the workspaces live in (the meta renders below
  layer tests/fixtures/workspaces-agents-values.yaml);
- on with two provider instances (a GitHub one with person sign-in and a second
  kind without, tests/fixtures/workspaces-values.yaml; both with sign-in is
  tests/verify-workspace-provider-apps.py): ONE OCIRepository and ONE HelmRelease that
  dependsOn muster and the connectivity release (the grant key Secret first),
  the block forwarded — the pinned Service name, the OAuth resource
  server, the chart's own muster registration pinned to the github instance's
  App (auth.provider github, the App's OAuth client Secret from the instance's
  values.oauth.clientSecret, the fixture's issuer), the provider instances, the
  grant's key, no signin and no tokenExchange — every
  credential a Secret reference {key, name} and nothing else; workspaces.namespace
  derived from kagent's, storage.storageClassName from workspaces.storage
  (verify-workspace-storage covers the class); the keys left empty are not
  forwarded;
- muster's pin (agent-platform.workspaceManager.musterPin): an own provider,
  client Secret and issuer stand; without an own issuer a github instance's
  <url>/apps/<app.id> (github.com without url); no github instance or two of
  them without an own provider, a provider naming no instance, an instance
  without a client-secret key and no own Secret, no issuer to take (no App id,
  a gitlab instance) and a range floor below
  agent-platform.workspaceManager.musterGrantFloor (0.10.0) fail naming the key;
  the component chart at the BOM's pin renders the pinned MCPServer
  (authorizationServer with the App's issuer and client Secret, grantScope
  subject, forwardIdentity) and --muster-provider;
  nothing under muster.* moves (the muster release and the muster block forwarded
  to connectivity are unchanged), nothing else of the render moves but the kagent
  release's jwt Session admission (tests/verify-workspace-session-admission.py),
  and no MCPServer renders anywhere for the component or a provider;
- the Organizations (#886): workspaces.organizations [{name, memberGroups,
  memberEmails, memberDomains}] reaches the release as the chart's organizations
  map, each member field only where named, and moves nothing else; the
  component chart, rendered at the BOM's pin with the forwarded block, gives the
  manager's ServiceAccount one Role and RoleBinding in kagent and one in its own
  namespace (the provider Secrets, the removal of earlier releases' sign-ins),
  cluster-wide only `get` on PersistentVolumes (a workspace volume's CSI driver
  and handle, which the grant names), StorageClasses (whether the class
  provisions a size the controller grows) and its own CRD, and no binding of a
  member or group; a duplicate, memberless,
  empty-group or non-DNS Organization, an email or domain that is not one, email
  or domain members below agent-platform.workspaceManager.memberEmailsFloor
  (0.12.0, a release candidate of it included), an own
  workspace-manager.organizations and workspace-manager.rbac.create false fail
  the render;
- inline credentials, a duplicate or non-DNS provider name, a provider without a
  kind fail the render naming the path; a gitlab instance below the floor
  agent-platform.workspaceManager.gitlabFloor (0.5.0, a release candidate of it
  too) fails naming it, the default floor is at or above the grant floor, and the component
  chart at the BOM's pin takes the instance; a workspaces.namespace that differs from
  kagent's fails naming the key, kagent.namespaceOverride moves it;
- the kagent address: with kagent on, the workspace-manager range's floor at
  agent-platform.workspaceManager.kagentFloor (0.4.0, a release candidate of it
  too) and no value set the release carries kagent.address
  grpc://kagent-controller.kagent.svc:8083 and kagent.namespace kagent
  (kagent.namespaceOverride and kagent.fullnameOverride move both), and the
  component chart at 0.4.0 takes the block (rendered without OAuth: the muster
  grant floor applies with provider instances and OAuth only); an own address wins and takes
  nothing derived; an own namespace without an address that differs fails
  naming the key; below the floor (an earlier release's closed schema refuses
  the block) no kagent block;
- the connectivity chart, cilium: the ingress (muster, kagent's controller, the
  kubelet's probes, the metrics port), the egress (DNS with the proxy clause, the
  kube-apiserver, the Dex issuer by name, each provider instance's hosts on their
  ports — github.com and api.github.com for a GitHub instance without url), the
  muster-to, the kagent-controller-to and the workspace-manager-to-kagent-controller
  policies, the egress to kagent's controller on 8083; kubernetes: the same as
  NetworkPolicy; without kagent no kagent rule or policy;
- the connectivity guards: muster off with the MCPServer on, a provider of another
  kind without url, a bad CIDR;
- the schema refuses a non-boolean switch; the BOM pins the exact version and the
  pin reaches the OCIRepository.

Deliberately stdlib-only: the CI image has no PyYAML. HELM selects the binary.
"""

import os
import re
import subprocess
import sys
import tempfile

import floors
import fluxsemver

HELM = os.environ.get("HELM", "helm")
NAME = "workspace-manager"
REPOSITORY = "oci://gsoci.azurecr.io/charts/giantswarm"
FIXTURE = "tests/fixtures/workspaces-values.yaml"
# The agents beside them: the meta chart refuses workspaces without kagent.
AGENTS = "tests/fixtures/workspaces-agents-values.yaml"
ORGS = "tests/fixtures/workspaces-organizations-values.yaml"
CI = ["--set", "components.flux.enabled=false"]
ON = ["-f", FIXTURE, "-f", AGENTS]
KAGENT = ["--set", "components.kagent.enabled=true", "--set", "kagent.database.postgres.readWriteConnectionStringSecretRef.name=kagent-db", "--set", "substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-db", "--set", "kagent.harness.snapshotLocation=s3://ci/agents", "--set", "kagent.database.postgres.readWriteConnectionStringSecretRef.name=kagent-db", "--set", "substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-db"]
IDENTITY = [
    "--set", "global.domain=ci.example.com",
    "--set", "global.identity.issuerUrl=https://dex.ci.example.com",
    "--set", "global.identity.clientId=platform",
    "--set", "global.identity.existingSecret=platform-oauth",
]
# The first workspace-manager release whose chart takes kagent.address, with the
# fixture's second instance as a github one: the gitlab kind needs 0.5.0.
# A manager below the muster grant floor renders only without OAuth (and so
# without a grant key or the fixture's muster pin, which an earlier chart's
# schema refuses): the floor guard applies with provider instances and OAuth.
# Without the pin muster's releasable is the installation's own while Substrate
# is on (agent-platform.validateWorkspaceAuth). Such a manager sends kagent no
# ServiceAccount token, so the kagent controller keeps the noop authorization
# (agent-platform.workspaceManager.tokenFloor).
PRE_GRANT = ["--set", "workspace-manager.oauth.enabled=false", "--set", "workspace-manager.grant.signingKey=null",
             "--set", "workspace-manager.muster.mcpServer.auth.authorizationServer=null",
             "--set", "muster.muster.credentialProvider.releasable.github=https://github.com/apps/ci-agents",
             "--set", "kagent.controller.authorization.mode=noop", "--set", "kagent.controller.image.repository=giantswarm/kagent/controller"]
WM_KAGENT = ["--set", "components.workspace-manager.versionRange=>=0.4.0 <1.0.0", *PRE_GRANT]
NO_GITLAB = ["--set", "workspace-manager.providers[1].kind=github"]
# The first workspace-manager release with the provider kind gitlab.
GITLAB_FLOOR = "0.5.0"
# The first workspace-manager release whose person's token is muster's grant.
GRANT_FLOOR = "0.10.0"
CREDENTIALS = ("privateKey", "clientSecret", "token", "signingKey")


def fail(msg: str) -> None:
    sys.exit(f"FAIL: {msg}")


def ok(msg: str) -> None:
    print(f"ok: {msg}")


def helm(chart: str, flags: list, expect_fail: bool = False, ci_values: bool = True, cwd: str | None = None) -> str:
    cmd = [HELM, "template", "t", chart]
    if ci_values:
        cmd += ["-f", f"{chart}/ci/ci-values.yaml", *CI]
    cmd += flags
    r = subprocess.run(cmd, capture_output=True, text=True, cwd=cwd)
    if expect_fail:
        if r.returncode == 0:
            fail(f"the render passed but had to fail: {' '.join(flags)}")
        return r.stderr
    if r.returncode != 0:
        fail(f"the render failed: {' '.join(flags)}\n{r.stderr}")
    return r.stdout


def documents(render: str) -> dict:
    """(kind, name) -> the document, for every document that has both."""
    out = {}
    for doc in render.split("\n---\n"):
        kind = re.search(r"^kind: (\S+)", doc, re.M)
        name = re.search(r"^  name: (\S+)", doc, re.M)
        if kind and name:
            out[(kind.group(1), name.group(1))] = doc.rstrip("\n") + "\n"
    return out


def block(doc: str, key: str, indent: int) -> str:
    """The lines of `key:` at `indent` spaces in a rendered document, the key line included."""
    m = re.search(rf"^{' ' * indent}{re.escape(key)}:.*\n(?:(?:{' ' * (indent + 1)}.*|{' ' * indent}- .*)?\n)*", doc, re.M)
    return m.group(0) if m else ""


def must_have(doc: str, lines: tuple, what: str) -> None:
    for line in lines:
        if line not in doc:
            fail(f"{what} lacks {line!r}:\n{doc}")


def must_fail(chart: str, flags: list, needle: str, what: str, ci_values: bool = True) -> None:
    err = helm(chart, flags, expect_fail=True, ci_values=ci_values)
    if needle not in err:
        fail(f"{what} failed for another reason (expected {needle!r}):\n{err}")


def component_render(hr: str, version: str) -> subprocess.CompletedProcess:
    """`helm template` of the workspace-manager chart at version with the values block
    the HelmRelease forwards."""
    values = block(hr, "values", 2)
    if not values:
        fail(f"the HelmRelease carries no values block:\n{hr}")
    with tempfile.TemporaryDirectory() as tmp:
        with open(f"{tmp}/values.yaml", "w", encoding="utf-8") as f:
            f.write("".join(line[4:] + "\n" for line in values.splitlines()[1:]))
        r = subprocess.run([HELM, "pull", f"{REPOSITORY}/{NAME}", "--version", version, "--untar", "-d", tmp], capture_output=True, text=True)
        if r.returncode != 0:
            fail(f"helm pull {NAME} {version}: {r.stderr}")
        return subprocess.run([HELM, "template", NAME, f"{tmp}/{NAME}", "-n", "default", "-f", f"{tmp}/values.yaml"], capture_output=True, text=True)


def component_rbac(hr: str, pin: str) -> dict:
    """Render the workspace-manager chart, at the BOM's pin, with the values block the
    HelmRelease forwards, and return its RBAC: the Roles and RoleBindings as
    `namespace/name`, the cluster-wide ones with every ClusterRole's rules, and the kinds of
    every binding's subjects."""
    r = component_render(hr, pin)
    if r.returncode != 0:
        fail(f"the {NAME} chart {pin} refuses the forwarded values:\n{r.stderr}")
    out = {"version": pin, "Role": [], "RoleBinding": [], "ClusterRole": [], "ClusterRoleBinding": [], "clusterRules": [], "subjects": set()}
    for doc in r.stdout.split("\n---\n"):
        kind = re.search(r"^kind: (\S+)", doc, re.M)
        if not kind or kind.group(1) not in ("Role", "RoleBinding", "ClusterRole", "ClusterRoleBinding"):
            continue
        name = re.search(r"^  name: (\S+)", doc, re.M).group(1)
        ns = re.search(r"^  namespace: (\S+)", doc, re.M)
        if kind.group(1).startswith("Cluster"):
            out[kind.group(1)].append(name)
            if kind.group(1) == "ClusterRole":
                out["clusterRules"].append(doc[doc.index("\nrules:\n") + 1:].strip() if "\nrules:\n" in doc else "")
            else:
                out["subjects"] |= set(re.findall(r"^  - kind: (\S+)", doc, re.M))
            continue
        if not name.endswith(("-sync", "-signin")):
            out[kind.group(1)].append(f"{ns.group(1) if ns else ''}/{name}")
        out["subjects"] |= set(re.findall(r"^  - kind: (\S+)", doc, re.M))
    return out


def golden(meta: str, connectivity: str) -> None:
    """With the switch off, the renders are byte-identical to the same chart's renders
    without the component: its roster entry and its blocks removed (a Helm null)."""
    absent = [x for key in (f"components.{NAME}", NAME, "workspaceManager", "workspaces") for x in ("--set", f"{key}=null")]
    # The meta chart's governedServers.workspace-manager too: without its roster
    # entry the source would read as an installation's own server key.
    absent_meta = [*absent, "--set", f"governedServers.{NAME}=null"]
    shapes = [
        (meta, ["-f", f"{meta}/ci/ci-values.yaml"]),
        (meta, []),
        (meta, ["-f", f"{meta}/ci/ci-values.yaml", *KAGENT]),
        (connectivity, ["--set", "ingress.parentRefs[0].name=x"]),
        (connectivity, ["-f", f"{connectivity}/ci/ci-values.yaml", "--set", "ingress.parentRefs[0].name=x"]),
    ]
    for chart, flags in shapes:
        head = helm(chart, flags, ci_values=False)
        ref = helm(chart, [*flags, *(absent_meta if chart == meta else absent)], ci_values=False)
        if head != ref:
            with tempfile.NamedTemporaryFile("w", suffix=".ref") as a, tempfile.NamedTemporaryFile("w", suffix=".head") as b:
                a.write(ref), b.write(head), a.flush(), b.flush()
                diff = subprocess.run(["diff", "-u", a.name, b.name], capture_output=True, text=True).stdout
            fail(f"the switch-off render of {chart} {' '.join(flags)} differs from the render without the component\n{diff[:4000]}")
    ok("switch off: the meta (default, CI, kagent) and connectivity (default, CI) renders are byte-identical to those without the component")


def test_workspace_source_versions(meta: str, oci: str) -> str:
    """Check the default range and the BOM override, then use that pin for component renders."""
    must_have(oci, (f"url: {REPOSITORY}/{NAME}",), "the OCIRepository")
    floor = fluxsemver.Version(floors.floor(NAME, meta))
    major, minor, _ = floor.core
    default = f">={floor.text} <{major}.{minor + 1}.0"
    must_have(oci, (f'semver: "{default}"',), "the workspace-manager OCIRepository")
    if floor < fluxsemver.Version(GRANT_FLOOR):
        fail(f"the default workspace-manager range {default!r} floors below {GRANT_FLOOR}, the first release whose person's token is muster's grant")

    with open(f"{meta}/examples/customer-bom.yaml", encoding="utf-8") as f:
        bom = f.read()
    m = re.search(rf'^\s*{re.escape(NAME)}:\s*\{{\s*versionRange:\s*"([0-9][0-9A-Za-z.-]*)"\s*\}}', bom, re.M)
    if not m:
        fail(f"examples/customer-bom.yaml pins no exact {NAME} version")
    pin = m.group(1)
    pinned = documents(helm(meta, [*ON, "-f", f"{meta}/examples/customer-bom.yaml"]))[("OCIRepository", NAME)]
    if f'semver: "{pin}"' not in pinned:
        fail(f"the BOM pin {pin} did not reach the OCIRepository")
    ok(f"the {NAME} OCIRepository carries {default} by default and {pin} with the BOM")
    return pin


def main(meta: str, connectivity: str) -> int:
    # --- off by default -------------------------------------------------------
    off_docs = documents(helm(meta, []))
    for kind in ("OCIRepository", "HelmRelease"):
        if (kind, NAME) in off_docs:
            fail(f"workspaces are not off by default: the {kind} {NAME} rendered")
    conn = off_docs[("HelmRelease", "agent-platform-connectivity")]
    if f"      {NAME}:\n" in conn:
        fail(f"the roster forwarded to connectivity names {NAME} while workspaces are off (components.{NAME}.gatedRoster)")
    for name in (NAME, "workspaceManager", "workspaces"):
        if re.search(rf"^    {re.escape(name)}:", conn, re.M):
            fail(f"the {name} block reached the connectivity release while workspaces are off (components.{NAME}.gatedValues)")
    if NAME in helm(connectivity, ["--set", "ingress.parentRefs[0].name=x"], ci_values=False):
        fail(f"the connectivity chart renders something named {NAME} with its defaults")
    ok("off by default: no release, no roster entry and no block reach connectivity, connectivity renders nothing of it")
    golden(meta, connectivity)

    # --- the switch ------------------------------------------------------------
    must_fail(meta, [*ON, "--set", f"components.{NAME}.enabled=false"], "workspaces are one switch", "the switch on with the component off")
    must_fail(meta, ["--set", f"components.{NAME}.enabled=true"], "workspaces are one switch", "the component on with the switch off")
    helm(meta, [*ON, "--set", f"components.{NAME}.enabled=true"])
    must_fail(meta, ["--set", "workspaces.enabled=maybe"], "workspaces", "a non-boolean switch")
    must_fail(meta, ["-f", FIXTURE], "workspaces.enabled is true but components.kagent.enabled is not: workspaces need the agents",
              "workspaces on with the agents off (their namespace is kagent's)", ci_values=False)
    must_fail(meta, [*ON, "--set", "components.kagent.enabled=false"], "workspaces need the agents", "workspaces on with kagent switched off")
    ok("one switch: workspaces.enabled turns the component on, a disagreeing toggle fails either way, an agreeing one passes; the schema refuses a non-boolean; "
       "without the agents (components.kagent off) the render fails naming kagent, the namespace the workspaces live in")

    # --- on with two provider instances --------------------------------------------
    on_docs = documents(helm(meta, ON))
    for kind in ("OCIRepository", "HelmRelease"):
        if (kind, NAME) not in on_docs:
            fail(f"workspaces.enabled=true rendered no {kind} named {NAME}")
    pin = test_workspace_source_versions(meta, on_docs[("OCIRepository", NAME)])
    hr = on_docs[("HelmRelease", NAME)]
    must_have(hr, (
        f"releaseName: {NAME}",
        "  dependsOn:\n    - name: muster\n    - name: agent-platform-connectivity\n",
        f"    fullnameOverride: {NAME}\n",
        "    oauth:\n      baseURL: https://workspaces.ci.example.com\n      dex:\n        allowPrivateURLs: false\n      enabled: true\n",
        "    muster:\n      mcpServer:\n        auth:\n          forwardToken: true\n          providerApps:\n          - github\n"
        "          requiredAudiences:\n          - dex-k8s-authenticator\n        enabled: true\n",
        "    workspaces:\n      namespace: kagent\n",
        "    - kind: github\n      name: github\n",
        "    - kind: gitlab\n      name: gitlab\n",
        "        url: https://gitlab.example.com:8443\n",
        "    grant:\n      signingKey:\n        key: grant\n        name: workspace-manager-keys\n",
        "    storage:\n      storageClassName: workspaces-rwx\n",
        # The one key that is not empty: cleanupAfter, derived from kagent's
        # session idle TTL (tests/verify-session-retention.py).
        "    sessions:\n      cleanupAfter: 336h\n",
        "\n    global:\n",
    ), "the HelmRelease")
    for absent in ("\n    signin:", "tokenExchange", "\n    sync:", "sizing:", "signInStore", "\n    networkPolicy:", "\n          authorizationServer:"):
        if absent in hr:
            fail(f"the HelmRelease carries {absent.strip()!r}")
    refs = 0
    for m in re.finditer(rf"^( +)({'|'.join(CREDENTIALS)}):(.*)\n", hr, re.M):
        indent, key, rest = len(m.group(1)), m.group(2), m.group(3).strip()
        after = hr[m.end():].split("\n")[:2]
        expect = [f"{' ' * (indent + 2)}key: ", f"{' ' * (indent + 2)}name: "]
        if rest or not all(line.startswith(e) for line, e in zip(after, expect)) or len(after) < 2:
            fail(f"{key} in the HelmRelease is not a Secret reference {{key, name}}: {m.group(0)!r} {after}")
        refs += 1
    if refs != 4:
        fail(f"expected the 4 credentials of the fixture as Secret references in the HelmRelease, found {refs}")
    # The baseline of the comparison below: the agents on, workspaces off, and
    # muster's OAuth client role the workspace fixture sets for its provider App.
    off_docs = documents(helm(meta, ["-f", AGENTS, "--set", "muster.muster.oauth.mcpClient.enabled=true",
                                     "--set", "muster.muster.oauth.mcpClient.publicUrl=https://muster.ci.example.com"]))
    conn = off_docs[("HelmRelease", "agent-platform-connectivity")]
    conn_on = on_docs[("HelmRelease", "agent-platform-connectivity")]
    if f"      {NAME}:\n        enabled: true\n" not in conn_on:
        fail(f"the roster forwarded to connectivity does not say {NAME}: enabled: true")
    for name in (NAME, "workspaceManager", "workspaces"):
        if not re.search(rf"^    {re.escape(name)}:", conn_on, re.M):
            fail(f"the {name} block did not reach the connectivity release with workspaces on")
    if block(conn_on, "muster", 4) != block(conn, "muster", 4) or not block(conn, "muster", 4):
        fail("the muster block forwarded to connectivity moved with workspaces on")
    added = set(on_docs) - set(off_docs)
    if added != {("OCIRepository", NAME), ("HelmRelease", NAME)}:
        fail(f"switching workspaces on added documents other than the component's two: {sorted(added)}")
    for key, doc in off_docs.items():
        if key == ("HelmRelease", "agent-platform-connectivity"):
            continue
        on = on_docs.get(key)
        if key == ("HelmRelease", "kagent"):
            environment = block(block(on or "", "harness", 4), "env", 6)
            configured = environment
            for name in ("GH_TOKEN", "GITLAB_TOKEN", "GLAB_IS_OAUTH2", "GLAB_GIT_PROTOCOL", "GITLAB_HOST", "GLAB_CHECK_UPDATE", "GIT_CONFIG_COUNT", "GIT_CONFIG_KEY_0", "GIT_CONFIG_VALUE_0", "GIT_CONFIG_KEY_1", "GIT_CONFIG_VALUE_1", "GIT_CONFIG_KEY_2", "GIT_CONFIG_VALUE_2"):
                entry = re.search(rf"^      - name: {name}\n(?:        .*\n)+", configured, re.M)
                if not entry:
                    fail(f"workspace Harness lacks declared CLI setting {name}")
                configured = configured.replace(entry.group(0), "", 1)
            if configured == "      env:\n":
                configured = "      env: []\n"
            on = on.replace(environment, configured, 1)
            # Session admission follows the manager's workspace grants.
            session = block(block(on or "", "controller", 4), "session", 6)
            if not re.search(r"^        admission:\n          jwt:\n", session, re.M):
                fail(f"switching workspaces on did not derive kagent's Session admission onto {key}:\n{session}")
            on = on.replace(session, "", 1)
            # muster's actor-JWT provider follows Substrate, not the switch: the
            # baseline lists it too when it derives one (tests/verify-actor-bearer.py).
            doc = doc.replace(block(block(doc, "controller", 4), "session", 6), "", 1)
            # And, in the kubernetes authorization mode, the manager's token audience
            # and its pods admitted to the controller's API port
            # (tests/verify-kagent-authorization.py pins both).
            audience = "        serviceAccountTokenAudience: kagent\n"
            peer = re.compile(r"^        - namespaceSelector:\n            matchLabels:\n              kubernetes\.io/metadata\.name: \S+\n"
                              r"          podSelector:\n            matchLabels:\n              app\.kubernetes\.io/name: workspace-manager\n", re.M)
            if audience not in on or not peer.search(on):
                fail(f"switching workspaces on did not derive the manager's token audience and its NetworkPolicy peer onto {key}")
            on = peer.sub("", on.replace(audience, "", 1), count=1)
            # And the manager's ServiceAccount as the kagent-extensions binary's
            # machine caller (tests/verify-kagent-extensions.py pins it).
            caller = re.compile(r"^(\s+- name: KAGENT_EXTENSIONS_MACHINE_CALLER\n\s+value: )(\S+)$", re.M)
            match = caller.search(on)
            if not match or not match.group(2).endswith("/workspace-manager"):
                fail(f"switching workspaces on did not make workspace-manager the binary's machine caller on {key}")
            on = caller.sub(lambda m: m.group(1) + '""', on, count=1)
        if key == ("HelmRelease", "klaus-gateway"):
            # And the gateway's workspace tools prefix, derived from the
            # klaus-gateway floor 4.3.0 on (tests/verify-klausgateway-workspaces.py).
            prefix = "    workspaces:\n      toolsPrefix: x_workspace-manager_\n"
            if prefix not in (on or ""):
                fail(f"switching workspaces on did not derive the gateway's workspaces.toolsPrefix onto {key}")
            on = on.replace(prefix, "", 1)
        if key == ("HelmRelease", "agent-manager"):
            # agent-manager is told that muster trusts the actor JWT with
            # Substrate on, whatever the switch (agent-platform.validateToolsetBinding,
            # tests/verify-actor-bearer.py): on both sides, so nothing moves.
            bearer = "      actorBearer: true\n"
            for side, text in (("on", on or ""), ("off", doc)):
                if bearer not in block(block(text, "values", 2), "muster", 4):
                    fail(f"workspaces {side}: agent-manager.muster.actorBearer is not derived onto {key}")
        if key == ("HelmRelease", "muster"):
            # And muster's credential provider, which answers the egress gateway
            # for a workspace Session's provider hosts while Substrate is on
            # (tests/verify-workspace-session-admission.py pins its values).
            # With Substrate on the baseline has it too, serving the actor bearer
            # alone (tests/verify-actor-bearer.py): both sides drop it.
            provider = block(block(on or "", "muster", 4), "credentialProvider", 6)
            if provider:
                on = on.replace(provider, "", 1)
                # Its pods then mount Substrate's certificates, so until Substrate is
                # Ready neither its install nor its upgrade waits for them
                # (giantswarm/agent-platform#1107).
                on = on.replace("    disableWait: true\n", "", 2)
            baseline = block(block(doc, "muster", 4), "credentialProvider", 6)
            if baseline:
                doc = doc.replace(baseline, "", 1).replace("    disableWait: true\n", "", 2)
            # And muster's provider App of the github instance, which the
            # registration names in place of a pin
            # (agent-platform.workspaceManager.providerApps).
            apps = block(block(on or "", "muster", 4), "providerApps", 6)
            for want in (" name: github\n", "issuer: https://github.com/apps/ci-agents\n", "name: workspace-github\n"):
                if want not in apps:
                    fail(f"switching workspaces on did not derive muster's github provider App ({want.strip()!r}) onto {key}:\n{apps}")
            on = on.replace(apps, "", 1)
            # And muster governs the component's server (muster.governance
            # .governedServers, tests/verify-tool-approval.py): one entry.
            governed = re.compile(r"^        - role: workspaceManager\n(?:          .*\n)*", re.M)
            if len(governed.findall(on or "")) != 1 or governed.search(doc):
                fail(f"switching workspaces on must add one governedServers entry for its server to {key}")
            on = governed.sub("", on or "")
        if on != doc:
            fail(f"switching workspaces on changed {key} (muster.* included)")
    if any(kind == "MCPServer" for kind, _ in on_docs):
        fail("the meta chart renders an MCPServer: the registration is the component chart's own")
    ok(f"on: one OCIRepository + one HelmRelease dependsOn muster and connectivity with the block forwarded "
       "(Service name, OAuth, the muster registration receiving the github instance's provider App, two provider instances, the grant's key, the class, cleanupAfter from kagent's TTL), "
       f"{refs} credentials all Secret references, the namespace kagent's, empty keys not forwarded; nothing else moved, muster.* included; no MCPServer")

    # --- the storage slices' keys beside the switch ----------------------------------------
    lab = "tests/fixtures/workspaces-lab-values.yaml"
    # Beside the provider instances: with Substrate on, workspaces need one muster releases
    # (agent-platform.validateWorkspaceAuth).
    lab_docs = documents(helm(meta, [*ON, "-f", lab]))
    lab_conn = lab_docs[("HelmRelease", "agent-platform-connectivity")]
    must_have(lab_conn, ("      storageClassName: agentlab-workspaces\n", "        name: nfs.csi.k8s.io\n"),
              "the workspaces block forwarded to connectivity with the storage slices' keys")
    if ("HelmRelease", NAME) not in lab_docs:
        fail("the lab's workspaces block (the switch with storage and substrate) rendered no workspace-manager release")
    helm(connectivity, ["--set", "ingress.parentRefs[0].name=x", "--set", f"components.{NAME}.enabled=true", "-f", lab, *IDENTITY], ci_values=False)
    ok("the switch beside workspaces.storage and workspaces.substrate (the lab's block): both schemas take it, the component renders, connectivity takes the forwarded block")

    # --- the Organizations and the manager's RBAC (#886) --------------------------------------
    orgs = documents(helm(meta, [*ON, "-f", ORGS, *IDENTITY]))
    org_hr = orgs[("HelmRelease", NAME)]
    must_have(org_hr, (
        "    organizations:\n"
        "      acme:\n        memberGroups:\n        - acme-ad:developers\n        - acme-ad:sre\n"
        "      globex:\n        memberGroups:\n        - globex:engineers\n",
    ), "the HelmRelease with two Organizations")
    on_id = documents(helm(meta, [*ON, *IDENTITY]))
    if "organizations:" in on_id[("HelmRelease", NAME)]:
        fail("the HelmRelease forwards organizations without workspaces.organizations")
    for key, doc in on_id.items():
        if key not in {("HelmRelease", NAME), ("HelmRelease", "agent-platform-connectivity")} and orgs.get(key) != doc:
            fail(f"workspaces.organizations changed {key}")
    if any(kind in ("Role", "RoleBinding", "ClusterRole", "ClusterRoleBinding") for kind, _ in orgs):
        fail("the meta chart renders RBAC of its own: the manager's Role and RoleBinding are the component chart's")
    rbac = component_rbac(org_hr, pin)
    # kagent's Role writes the workspace objects; the release namespace's (the
    # render's, default) reads the provider instances' Secrets and deletes the
    # sign-ins earlier releases kept there.
    want = sorted([f"kagent/{NAME}", f"default/{NAME}-manager"])
    if sorted(rbac["Role"]) != want or sorted(rbac["RoleBinding"]) != want:
        fail(f"the component chart's manager RBAC is not one Role and one RoleBinding in kagent ({NAME}) and in its own namespace ({NAME}-manager): {rbac}")
    volumes = f"{NAME}-volumes"
    if (rbac["ClusterRole"] != [volumes] or rbac["ClusterRoleBinding"] != [volumes]
            or rbac["clusterRules"] != ['rules:\n  - apiGroups: [""]\n    resources: [persistentvolumes]\n    verbs: [get]\n'
                                        '  - apiGroups: [storage.k8s.io]\n    resources: [storageclasses]\n    verbs: [get]\n'
                                        '  - apiGroups: [apiextensions.k8s.io]\n    resources: [customresourcedefinitions]\n'
                                        '    resourceNames: [workspaces.workspace-manager.giantswarm.io]\n    verbs: [get]']):
        fail(f"the component chart's cluster-wide RBAC is not the one ClusterRole and binding {volumes} that only gets PersistentVolumes, StorageClasses and its own CRD: {rbac}")
    if rbac["subjects"] - {"ServiceAccount"}:
        fail(f"a binding of the component chart names a subject other than a ServiceAccount (a member, a group): {sorted(rbac['subjects'])}")
    must_fail(meta, [*ON, "-f", ORGS, "--set", "workspaces.organizations[1].name=acme"], "is a duplicate", "a duplicate Organization")
    must_fail(meta, [*ON, "-f", ORGS, "--set-json", "workspaces.organizations[1].memberGroups=[]"], "has no members", "an Organization without members")
    # Members by verified email or domain (an identity provider without a groups
    # claim): forwarded beside the groups at the chart's range, refused on a
    # range below the 0.12.0 floor.
    by_email = ["--set-json", 'workspaces.organizations[2]={"name": "initech", "memberDomains": ["initech.example"], "memberEmails": ["jane@partner.example"]}']
    must_have(documents(helm(meta, [*ON, "-f", ORGS, *by_email, *IDENTITY]))[("HelmRelease", NAME)], (
        "      initech:\n        memberDomains:\n        - initech.example\n        memberEmails:\n        - jane@partner.example\n",
    ), "the HelmRelease with an Organization of email and domain members")
    must_fail(meta, [*ON, "-f", ORGS, *by_email, "--set", f"components.{NAME}.versionRange=>=0.11.0 <0.12.0"], "raise its floor to 0.12.0", "email or domain members below the 0.12.0 floor")
    must_fail(meta, [*ON, "-f", ORGS, *by_email, "--set", "workspaces.organizations[2].memberEmails[0]=jane"], "memberEmails[0] \"jane\" is not an email address", "a member email that is not one")
    must_fail(meta, [*ON, "-f", ORGS, *by_email, "--set", "workspaces.organizations[2].memberDomains[0]=@initech.example"], "is not an email domain", "a member domain with its @")
    must_fail(meta, [*ON, "-f", ORGS, "--set-json", 'workspaces.organizations[1].memberGroups=[""]'], "memberGroups[0] is empty", "an empty group")
    must_fail(meta, [*ON, "-f", ORGS, "--set", "workspaces.organizations[1].name=Glo_bex"], "is not a DNS label", "a non-DNS Organization name")
    must_fail(meta, [*ON, "--set", f"{NAME}.organizations.acme.memberGroups[0]=g"], f"{NAME}.organizations is set", "an own organizations map")
    must_fail(meta, [*ON, "--set", f"{NAME}.rbac.create=false"], f"{NAME}.rbac.create is false", "the manager's RBAC off")
    helm(connectivity, ["--set", "ingress.parentRefs[0].name=x", "--set", f"components.{NAME}.enabled=true", "-f", FIXTURE, "-f", ORGS, *IDENTITY], ci_values=False)
    ok(f"two Organizations forwarded as the organizations map, nothing else moved; the component chart {rbac['version']} renders one Role and RoleBinding "
       "in kagent and one in its own namespace for the manager's ServiceAccount, cluster-wide only get on PersistentVolumes, StorageClasses and its CRD, no member binding; email and domain members forwarded from 0.12.0 on; a duplicate, memberless, empty-group or non-DNS "
       "Organization, a bad email or domain, email or domain members below 0.12.0, an own organizations map and rbac.create false fail; connectivity takes the key")

    # --- inline credentials and bad instances -----------------------------------------
    must_fail(meta, [*ON, "--set", f"{NAME}.providers[0].values.app.privateKey=abc"],
              f"{NAME}.providers[0].values.app.privateKey is a credential", "an inline private key")
    must_fail(meta, [*ON, "--set", f"{NAME}.providers[1].values.token=abc"],
              f"{NAME}.providers[1].values.token is a credential", "an inline token")
    must_fail(meta, [*ON, "--set", f"{NAME}.grant.signingKey=abc"],
              f"{NAME}.grant.signingKey is a credential", "an inline grant signing key")
    must_fail(meta, [*ON, "--set", f"{NAME}.providers[1].name=github"], "is a duplicate", "a duplicate provider name")
    must_fail(meta, [*ON, "--set", f"{NAME}.providers[1].name=Git_Lab"], "is not a DNS label", "a non-DNS provider name")
    must_fail(meta, [*ON, "--set", f"{NAME}.providers[1].kind="], "names no kind", "a provider without kind")
    ok("an inline credential, a duplicate or non-DNS name and a missing kind fail naming the path")

    # --- the provider App in place of a pin -------------------------------------------
    auth = f"{NAME}.muster.mcpServer.auth"
    def muster_apps(flags: list) -> str:
        return block(block(documents(helm(meta, flags))[("HelmRelease", "muster")], "muster", 4), "providerApps", 6)
    two = documents(helm(meta, [*ON, *NO_GITLAB]))[("HelmRelease", NAME)]
    must_have(two, ("          providerApps:\n          - github\n",), "the HelmRelease with two github instances, one with sign-in")
    must_have(muster_apps([*ON, "--set", f"{auth}.authorizationServer.issuer="]), ("issuer: https://github.com/apps/123\n",),
              "muster's provider App without an own issuer")
    must_have(muster_apps([*ON, "--set", f"{auth}.authorizationServer.issuer=", "--set", f"{NAME}.providers[0].values.url=https://ghe.example.com/"]),
              ("issuer: https://ghe.example.com/apps/123\n", "authorizationEndpoint: https://ghe.example.com/login/oauth/authorize\n"),
              "muster's provider App of a GitHub Enterprise instance without an own issuer")
    r = component_render(documents(helm(meta, [*ON, *IDENTITY]))[("HelmRelease", NAME)], pin)
    if r.returncode != 0:
        fail(f"the {NAME} chart {pin} refuses the forwarded provider Apps:\n{r.stderr}")
    mcp = next((d for d in r.stdout.split("\n---\n") if re.search(r"^kind: MCPServer", d, re.M)), "")
    must_have(block(mcp, "auth", 2), (
        '    type: "oauth"\n',
        "    forwardToken: true\n",
        "    requiredAudiences:\n      - dex-k8s-authenticator\n",
        "    providerApps:\n      - github\n",
    ), f"the {NAME} chart {pin}'s MCPServer auth")
    for gone in ("authorizationServer", "forwardIdentity"):
        if gone in mcp:
            fail(f"the {NAME} chart {pin}'s MCPServer is still pinned ({gone})")
    ok(f"provider Apps: one instance with sign-in is named as muster's provider App, its issuer the pin's (own, else <url>/apps/<app.id>); "
       f"the component chart {pin} renders forwardToken and providerApps [github], no authorizationServer and no forwardIdentity")

    # --- muster's pin, only on an own auth.provider (deprecated) -----------------------
    legacy = [*ON, "--set", f"components.{NAME}.versionRange=0.18.0"]
    must_fail(meta, [*ON, "--set", f"{auth}.provider=github"], "workspace-manager 0.19 requires provider Apps", "a legacy pin on the new chart")
    own = documents(helm(meta, [*legacy, "--set", f"{auth}.provider=gitlab", "--set", f"{auth}.authorizationServer.clientCredentialsSecretRef.name=gitlab-app"]))[("HelmRelease", NAME)]
    must_have(own, ("              name: gitlab-app\n", "          provider: gitlab\n"), "the HelmRelease with an own provider and client Secret")
    if "providerApps" in own:
        fail("an own auth.provider still derives provider Apps beside the pin")
    must_fail(meta, [*legacy, "--set", f"{auth}.provider=bitbucket"], f'{auth}.provider "bitbucket" names no provider instance', "a provider naming no instance")
    for flag in (f"{NAME}.providers[0].values.oauth=null", f"{NAME}.providers[0].values.oauth.clientSecret.key=secret"):
        must_fail(meta, [*ON, "--set", flag], "provider instance github has no values.oauth.clientSecret with key client-secret", f"no sign-in ({flag})")
    gazelle = documents(helm(meta, [*ON, "--set-json", f'{auth}.providerApps=["github"]']))[("HelmRelease", NAME)]
    must_have(gazelle, ("          providerApps:\n          - github\n",), "the HelmRelease with own provider Apps")
    if "provider: github" in gazelle:
        fail("own provider Apps still pin the registration")
    pinned = documents(helm(meta, [*legacy, "--set", f"{auth}.provider=github", "--set", f"{auth}.authorizationServer.issuer="]))[("HelmRelease", NAME)]
    must_have(pinned, ("            issuer: https://github.com/apps/123\n", "              name: workspace-github\n"), "the HelmRelease with an own provider and no own issuer")
    must_fail(meta, [*legacy, "--set", f"{auth}.authorizationServer.issuer=", "--set", f"{auth}.provider=gitlab",
                     "--set", f"{auth}.authorizationServer.clientCredentialsSecretRef.name=gitlab-app"],
              f"{auth}.authorizationServer.issuer is empty and provider instance gitlab", "no issuer for a gitlab instance")
    for below in (">=0.9.0 <1.0.0", "0.9.0"):
        must_fail(meta, [*ON, *NO_GITLAB, "--set", f"{auth}.provider=github", "--set", f"components.{NAME}.versionRange={below}"],
                  f"admits releases before {GRANT_FLOOR}", f"the range {below} below the muster grant floor")
    ok(f"muster's pin only on an own provider: its client Secret and issuer derived or own, no provider Apps beside it; an unknown provider, "
       f"no issuer for a gitlab instance and a floor below {GRANT_FLOOR} fail naming the key")

    # --- the gitlab kind's floor ----------------------------------------------------------
    for below in (">=0.4.0 <1.0.0", "0.4.1"):
        must_fail(meta, [*ON, "--set", f"components.{NAME}.versionRange={below}"],
                  f"{NAME}.providers[1] (gitlab) is of kind gitlab, which workspace-manager has from {GITLAB_FLOOR} on", f"a gitlab instance on the range {below}")
    for at in (f"{GITLAB_FLOOR}-rc.1", f">={GITLAB_FLOOR} <1.0.0"):
        helm(meta, [*ON, *PRE_GRANT, "--set", f"components.{NAME}.versionRange={at}"])
    helm(meta, [*ON, *NO_GITLAB, *PRE_GRANT, "--set", f"components.{NAME}.versionRange=>=0.4.0 <1.0.0"])
    r = component_render(documents(helm(meta, [*ON, *IDENTITY]))[("HelmRelease", NAME)], pin)
    if r.returncode != 0:
        fail(f"the {NAME} chart {pin} refuses the forwarded gitlab instance:\n{r.stderr}")
    must_have(r.stdout, ("kind: gitlab", "name: gitlab", "url: https://gitlab.example.com:8443", "name: workspace-gitlab"),
              f"the {NAME} chart {pin}'s providers configuration")
    ok(f"a gitlab instance needs the workspace-manager floor at {GITLAB_FLOOR} (a release candidate of it too; below, the render fails naming "
       f"the floor; a github-only list does not); the component chart at the BOM's pin {pin} takes the instance with its Secret references")

    # --- the derived namespace ----------------------------------------------------------
    moved = documents(helm(meta, [*ON, "--set", "kagent.namespaceOverride=agents"]))[("HelmRelease", NAME)]
    must_have(moved, ("    workspaces:\n      namespace: agents\n",), "the HelmRelease with kagent.namespaceOverride")
    helm(meta, [*ON, "--set", f"{NAME}.workspaces.namespace=kagent"])
    must_fail(meta, [*ON, "--set", f"{NAME}.workspaces.namespace=elsewhere"], f"{NAME}.workspaces.namespace (elsewhere) differs",
              "a disagreeing workspaces.namespace")
    ok("workspaces.namespace follows the kagent namespace; an own value must agree")

    # --- the kagent address -------------------------------------------------------------
    if "\n    kagent:\n" in documents(helm(meta, [*ON, *NO_GITLAB, *KAGENT, *PRE_GRANT, "--set", f"components.{NAME}.versionRange=>=0.2.0 <1.0.0"]))[("HelmRelease", NAME)]:
        fail("the HelmRelease carries a kagent block below the workspace-manager floor that takes it (an earlier chart's schema refuses it)")
    want = "    kagent:\n      address: grpc://kagent-controller.kagent.svc:8083\n      namespace: kagent\n"
    for rng in ("0.4.0-rc.1", ">=0.4.0 <1.0.0"):
        hr = documents(helm(meta, [*ON, *NO_GITLAB, *KAGENT, *IDENTITY, *PRE_GRANT, "--set", f"components.{NAME}.versionRange={rng}"]))[("HelmRelease", NAME)]
        must_have(hr, (want,), f"the HelmRelease with kagent on and the range {rng}")
    if (r := component_render(hr, "0.4.0")).returncode != 0:
        fail(f"the {NAME} chart 0.4.0 refuses the forwarded kagent block:\n{r.stderr}")
    if "grpc://kagent-controller.kagent.svc:8083" not in r.stdout:
        fail(f"the {NAME} chart 0.4.0 renders no kagent address from the forwarded block")
    moved = documents(helm(meta, [*ON, *NO_GITLAB, *KAGENT, *WM_KAGENT, "--set", "kagent.namespaceOverride=agents", "--set", "kagent.fullnameOverride=kg"]))[("HelmRelease", NAME)]
    must_have(moved, ("    kagent:\n      address: grpc://kg-controller.agents.svc:8083\n      namespace: agents\n",),
              "the HelmRelease with kagent.namespaceOverride and fullnameOverride")
    own = documents(helm(meta, [*ON, *NO_GITLAB, *KAGENT, *WM_KAGENT, "--set", f"{NAME}.kagent.address=grpcs://kagent.example.com",
                                "--set", f"{NAME}.kagent.namespace=elsewhere"]))[("HelmRelease", NAME)]
    must_have(own, ("    kagent:\n      address: grpcs://kagent.example.com\n      namespace: elsewhere\n",), "the HelmRelease with an own address")
    helm(meta, [*ON, *NO_GITLAB, *KAGENT, *WM_KAGENT, "--set", f"{NAME}.kagent.namespace=kagent"])
    must_fail(meta, [*ON, *NO_GITLAB, *KAGENT, *WM_KAGENT, "--set", f"{NAME}.kagent.namespace=elsewhere"], f"{NAME}.kagent.namespace (elsewhere) differs",
              "an own kagent namespace that disagrees with the derived address")
    ok("kagent.address defaults to kagent's controller Service (grpc://kagent-controller.kagent.svc:8083) with its namespace from "
       "workspace-manager 0.4.0 on, which takes it (0.4.0 renders it), following kagent's namespace and fullname; an own address wins; "
       "a disagreeing own namespace fails; none below the floor")

    # --- the connectivity chart -------------------------------------------------------------
    conn_on_flags = ["--set", "ingress.parentRefs[0].name=x", "--set", f"components.{NAME}.enabled=true", "-f", FIXTURE, *IDENTITY]
    prefix = "agent-platform-connectivity"
    for flavor, kind in (("cilium", "CiliumNetworkPolicy"), ("kubernetes", "NetworkPolicy")):
        flags = [*conn_on_flags, "--set", f"networkPolicy.flavor={flavor}", "--set", "components.kagent.enabled=true", "--set", "kagent.database.postgres.readWriteConnectionStringSecretRef.name=kagent-db", "--set", "substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-db"]
        docs = documents(helm(connectivity, flags, ci_values=False))
        names = {n for k, n in docs if k == kind and NAME in n}
        want = {f"{prefix}-{NAME}-ingress", f"{prefix}-{NAME}-egress", f"{prefix}-muster-to-{NAME}", f"{prefix}-kagent-controller-to-{NAME}",
                f"{prefix}-{NAME}-to-kagent-controller"}
        if names != want:
            fail(f"{flavor}: the policies for {NAME} are {sorted(names)}, expected {sorted(want)}")
        ingress = docs[(kind, f"{prefix}-{NAME}-ingress")]
        egress = docs[(kind, f"{prefix}-{NAME}-egress")]
        kc = docs[(kind, f"{prefix}-kagent-controller-to-{NAME}")]
        must_have(kc, ("  namespace: kagent\n",), f"{flavor}: the kagent controller's egress")
        to_kc = docs[(kind, f"{prefix}-{NAME}-to-kagent-controller")]
        must_have(to_kc, ("  namespace: kagent\n", "app.kubernetes.io/component: controller\n", f"app.kubernetes.io/name: {NAME}\n"),
                  f"{flavor}: the kagent controller's ingress from the manager")
        if flavor == "cilium":
            must_have(ingress, ("app.kubernetes.io/name: muster\n", "app.kubernetes.io/name: kagent\n",
                                "io.kubernetes.pod.namespace: kagent\n", "- host\n", 'port: "9464"\n'), "cilium ingress")
            must_have(egress, ("- kube-apiserver\n", "matchName: dex.ci.example.com\n",
                               "app.kubernetes.io/component: controller\n            app.kubernetes.io/name: kagent\n"
                               "            io.kubernetes.pod.namespace: kagent\n      toPorts:\n        - ports:\n            - port: \"8083\"\n",
                               '- matchName: "github.com"\n        - matchName: "api.github.com"\n',
                               '- matchName: "gitlab.example.com"\n', 'port: "8443"\n', "dns:\n"), "cilium egress")
        else:
            must_have(ingress, ("app.kubernetes.io/name: muster\n", "kubernetes.io/metadata.name: kagent\n"), "kubernetes ingress")
            must_have(egress, ("cidr: 0.0.0.0/0\n", "- port: 443\n", "- port: 8443\n", "port: 53\n",
                               "kubernetes.io/metadata.name: kagent\n          podSelector:\n            matchLabels:\n"
                               "              app.kubernetes.io/component: controller\n              app.kubernetes.io/name: kagent\n"
                               "      ports:\n        - port: 8083\n"), "kubernetes egress")
        if any(k == "MCPServer" for k, _ in docs):
            fail(f"{flavor}: the connectivity chart renders an MCPServer; the registration is the component chart's own")
        no_kagent = documents(helm(connectivity, [*conn_on_flags, "--set", f"networkPolicy.flavor={flavor}"], ci_values=False))
        if (kind, f"{prefix}-kagent-controller-to-{NAME}") in no_kagent or (kind, f"{prefix}-{NAME}-to-kagent-controller") in no_kagent \
                or "app.kubernetes.io/name: kagent\n" in no_kagent[(kind, f"{prefix}-{NAME}-ingress")] \
                or "app.kubernetes.io/name: kagent\n" in no_kagent[(kind, f"{prefix}-{NAME}-egress")]:
            fail(f"{flavor}: a kagent rule renders with kagent off")
    narrowed = documents(helm(connectivity, [*conn_on_flags, "--set", "networkPolicy.flavor=kubernetes",
                                             "--set", "workspaceManager.networkPolicy.egress.cidrs[0]=198.51.100.0/24"], ci_values=False))
    narrowed_egress = narrowed[("NetworkPolicy", f"{prefix}-{NAME}-egress")]
    if "except:" in narrowed_egress or 'cidr: "198.51.100.0/24"\n      ports:\n        - port: 443\n          protocol: TCP\n        - port: 8443\n' not in narrowed_egress:
        fail("kubernetes: workspaceManager.networkPolicy.egress.cidrs does not narrow the providers' egress")
    ok("connectivity: ingress (muster, kagent's controller, probes, metrics), egress (DNS, kube-apiserver, the issuer, "
       "every provider instance's hosts on their ports, kagent's controller on 8083), muster-to, kagent-controller-to and "
       "workspace-manager-to-kagent-controller policies in both flavors; none of kagent's without it; cidrs narrow")

    must_fail(connectivity, [*conn_on_flags, "--set", "components.muster.enabled=false"], "components.muster.enabled is false",
              "muster off with the MCPServer on", ci_values=False)
    must_fail(connectivity, [*conn_on_flags, "--set", f"{NAME}.providers[1].values.url="], "names neither values.url nor values.apiURL",
              "a provider of another kind without url", ci_values=False)
    must_fail(connectivity, [*conn_on_flags, "--set", "workspaceManager.networkPolicy.egress.cidrs[0]=nope"], "is not an IPv4 CIDR",
              "a bad CIDR", ci_values=False)
    ok("connectivity guards: muster off with the MCPServer on, a provider without url, a bad CIDR")

    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1], sys.argv[2]))
