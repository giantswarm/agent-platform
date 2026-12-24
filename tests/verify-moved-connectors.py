#!/usr/bin/env python3
"""Assert the run by hand of a connector move (agentManager.migration.connectorMove,
giantswarm/giantswarm#39880).

When an installation moves connectors from muster's namespace to public-agents,
agent-manager migrate renames their server: selectors (--moved-connectors). A
writing run with that input between step 1 of the move and the move itself
would rename server:<name> and drop it as a duplicate of its copy (the PRD's
Q51 d), so the input never reaches the main run, which the start hook starts
on an upgrade. The connectivity chart renders two suspended CronJobs that only
a person starts instead. Render checks on the connectivity chart (the
Makefile's MIGRATION_ON and MIGRATION_TENANTS), on the 2.x and the 3.x line
(organization namespaces named on the 3.x line only):

- the input empty, also with organization namespaces named (a name that is
  no namespace name too), renders exactly
  what no connectorMove renders: no new object, the main run as it was;
- the input set or changed leaves every other object of the empty render as
  it was (the main run's CronJob, its pod template and so its hash, the start
  hook, agent-platform-organization-rolebinding-subjects, every binding),
  renders nothing in an organization namespace, and adds only the two
  CronJobs and, with organization namespaces named, the policy
  agent-platform-organization-migrate-scope, whose rule holds the writes in
  organization namespaces to the named ones (what it admits on an API server
  is verify-organization-namespaces');
- the two CronJobs, <chart>-moved-connectors-dry-run and
  <chart>-moved-connectors in the kagent namespace, are suspended and no hook;
  no hook names them; their arguments are migrate, --dry-run for the first,
  --moved-connectors=<entries joined>, --organization-namespaces=<the list
  joined> (or none for an empty list) and
  --report-configmap=agent-manager-moved-connectors-report; their environment
  is the main run's without AGENT_MANAGER_MIGRATE_ORGANIZATION_NAMESPACES (and
  never carries the input); the rest of their pod template is the main run's
  (identity, image, labels, so its network policy, the restricted pod), with
  one init container exactly while the policy renders: the probe of the
  policy, a server-side dry run with the hooks' kubectl image, restricted;
- the rights: the migration's Role in each platform namespace gains get and
  update on the move's report alone; with organization namespaces named, its
  ClusterRole gains exactly the cut-over's writes with the move's report in
  place of the cut-over's (with the cut-over too, both reports), and nothing
  without them; no Role or RoleBinding renders in an organization namespace;
- the render fails while agentManager.migration.image.tag reads as a release
  without --moved-connectors (below 4.4.0-rc.1 on 4.x, below 5.0.0-rc.16 on
  5.x), the connectivity chart's default among them, and passes from those
  releases, for a tag that does not read as a release and for a branch build
  (X.Y.Z-r<hash>t<time>h<sha>, whatever its hash starts with); the input
  empty, any tag renders;
- the render fails on a value of another kind, an empty entry, an organization
  namespace that is no namespace name, organization namespaces with the
  organizations off, and organization namespaces on the 2.x line (migrate's
  1.x -> 2.x hop lists their AgentTemplates, which the move's rights do not
  give);
- the meta chart forwards agentManager.migration.connectorMove to the
  connectivity release, and fails while the move is set and
  agent-platform-operator.agentChart.migrationReport names the runs' report
  (read from the rendered CronJob); another name, or that name without the
  move, renders;
- muster's platformNamespaces (giantswarm/agent-platform#1696): with
  connectorMove.platformNamespaces set, both runs add
  --platform-namespaces=<list> as their last argument and nothing else of the
  render changes; without the move it renders nothing. A release tag without
  the flag (below 4.10.0-rc.1 on 4.x, 5.0.0-rc.37 on 5.x) fails the render
  naming the input and both versions; from them, a tag that reads as no
  release and a branch build render. The meta chart forwards, with the move,
  the platformNamespaces of muster's release in the same render (the
  organizations on, muster at its floor or the default range), so both runs
  of the connectivity chart rendered with the forwarded values get
  --platform-namespaces=public-agents, and the main run's CronJob is the one
  without the move; with the organizations off or muster below the floor it
  forwards none and the runs' arguments are as before; with the move empty
  nothing; an own connectorMove.platformNamespaces fails the meta render.

The migrate run's Flux reader in the organizations' Flux namespace while the
move names organization namespaces is verify-kustomization-reader's.

Needs PyYAML. HELM selects the binary; MIGRATION_ON and MIGRATION_TENANTS
carry the Makefile's flags.

Usage: verify-moved-connectors.py CONNECTIVITY_CHART META_CHART
"""

import copy
import importlib.util
import os
import re
import shlex
import subprocess
import sys

import yaml

from chart_line_floors import line_floor_copy

_spec = importlib.util.spec_from_file_location("operator_names", os.path.join(os.path.dirname(os.path.abspath(__file__)), "verify-operator-names.py"))
on_ = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(on_)

HELM = os.environ.get("HELM", "helm")
CONN, META = sys.argv[1:3]
BASE = shlex.split(os.environ["MIGRATION_ON"]) + shlex.split(os.environ["MIGRATION_TENANTS"])
CHART = "agent-platform-connectivity"
SA = f"{CHART}-agent-manager-migrate"
MAIN = SA
HOOK = "t-agent-manager-migrate-start"
DRY, WRITE = f"{CHART}-moved-connectors-dry-run", f"{CHART}-moved-connectors"
CRDS = ("ClusterRole", None, f"{SA}-crds")
SCOPE = "agent-platform-organization-migrate-scope"
SUBJECTS = "agent-platform-organization-rolebinding-subjects"
ORG_VAR = "AGENT_MANAGER_MIGRATE_ORGANIZATION_NAMESPACES"
REPORT = "agent-manager-moved-connectors-report"
CUTOVER_REPORT = "agent-manager-migrate-report"
OPERATOR_REPORT = "agent-platform-operator.agentChart.migrationReport"
with open(os.path.join(CONN, "values.yaml")) as f:
    _kubectl = yaml.safe_load(f)["hooks"]["kubectlImage"]
KUBECTL_IMAGE = f"{_kubectl['registry']}/{_kubectl['repository']}:{_kubectl['tag']}"

LINES = (("the 2.x line", ["--set", "agent-manager.agentChart.semver=>=2.6.0 <3.0.0"]), ("the 3.x line", ["--set", "agent-manager.agentChart.semver=>=3.0.0 <4.0.0"]),
         ("the 4.x line", ["--set", "agent-manager.agentChart.semver=>=4.0.0 <5.0.0"]))
GITOPS = ["--set", "agentManager.migration.gitopsNamespaces[0]=flux-giantswarm"]
MOVE_ENTRIES = ["slack", "github=gh"]
ORG_NAMESPACES = ["agents-acme", "public-agents-acme"]


def tag(t):
    return ["--set-string", f"agentManager.migration.image.tag={t}"]


def lst(key, items):
    return [a for i, v in enumerate(items) for a in ("--set-string", f"agentManager.migration.connectorMove.{key}[{i}]={v}")]


MOVE = lst("movedConnectors", MOVE_ENTRIES)
ORGS = lst("organizationNamespaces", ORG_NAMESPACES)
WITH_FLAG = tag("4.4.0")
# muster's platformNamespaces, as the meta chart forwards it
# (giantswarm/agent-platform#1696), and a migrate with --platform-namespaces.
PLATFORM_NAMESPACES = ["public-agents"]
PLATFORM = lst("platformNamespaces", PLATFORM_NAMESPACES)
PLATFORM_TAG = tag("4.10.0")
# The meta chart runs the 4.x agent chart line, whose migrate run is at least
# agent-platform.agentManager.agentChartV4Floor (empty while it is unset: the meta
# render then fails on the line itself).
_V4_FLOOR = re.search(r'\{\{- define "agent-platform\.agentManager\.agentChartV4Floor" -\}\}([^{]*)\{\{- end -\}\}',
                     open(os.path.join(META, "templates", "_helpers.tpl")).read())
META_TAG_VERSION = (_V4_FLOOR.group(1) if _V4_FLOOR else "") or "5.0.0-rc.37"
META_TAG = tag(META_TAG_VERSION)

failures = []


def check(ok, what):
    print(("ok:  " if ok else "FAIL:"), what)
    if not ok:
        failures.append(what)


def helm(chart, *args):
    return subprocess.run([HELM, "template", "t", chart, *args], capture_output=True, text=True)


def render(what, *extra):
    r = helm(CONN, *BASE, *extra)
    if r.returncode != 0:
        sys.exit(f"FAIL: {what}: the render failed:\n{r.stderr}")
    return [d for d in yaml.safe_load_all(r.stdout) if isinstance(d, dict)]


def refused(*extra):
    r = helm(CONN, *BASE, *extra)
    return r.returncode != 0, r.stderr.strip()


def key(d):
    return d["kind"], d["metadata"].get("namespace"), d["metadata"]["name"]


def by_key(docs):
    return {key(d): d for d in docs}


def pick(docs, kind, name, namespace="kagent"):
    return by_key(docs).get((kind, namespace, name))


def pod(cronjob):
    return cronjob["spec"]["jobTemplate"]["spec"]["template"]


def container(cronjob):
    return pod(cronjob)["spec"]["containers"][0]


def rights(role):
    return {(g, r, v, tuple(rule.get("resourceNames") or ())) for rule in role.get("rules") or []
            for g in rule["apiGroups"] for r in rule["resources"] for v in rule["verbs"]}


def nothing_new_while_empty(line, extra):
    what = f"{line}, the input empty"
    without = render(what, *extra, *GITOPS)
    check(not [k for k in by_key(without) if "moved-connectors" in k[2]],
          f"{what}: no object of the move renders")
    for label, more in (("an empty list", ["--set-json", "agentManager.migration.connectorMove.movedConnectors=[]"]),
                        ("organization namespaces named", ORGS),
                        ("an organization namespace that is no namespace name", lst("organizationNamespaces", ["Agents_Acme"]))):
        got = render(what, *extra, *GITOPS, *more)
        check(got == without, f"{what}, {label}: the render is the render without connectorMove")


def platform_roles(docs):
    return {k: d for k, d in by_key(docs).items() if k[0] == "Role" and k[2] == SA}


def runs(line, extra, orgs):
    """orgs: the organization namespaces the move names on this line (none on
    the 2.x line, where the render refuses them)."""
    named = lst("organizationNamespaces", orgs)
    empty = render(f"{line}, the input empty", *extra, *GITOPS, *WITH_FLAG)
    wanted = render(f"{line}, the input set", *extra, *GITOPS, *WITH_FLAG, *MOVE, *named)
    changed = render(f"{line}, the input changed", *extra, *GITOPS, *WITH_FLAG, *lst("movedConnectors", ["notion"]), *named)
    e, s, c = by_key(empty), by_key(wanted), by_key(changed)

    what = f"{line}, the input set or changed{', organization namespaces named' if orgs else ''}"
    # What changes: the migration's Roles in the platform namespaces (the
    # move's report) and, with organization namespaces named, its ClusterRole
    # (the cut-over's writes with the move's report); rbac() checks both.
    moved = set(platform_roles(empty)) | ({CRDS} if orgs else set())
    check(all(s.get(k) == d and c.get(k) == d for k, d in e.items() if k not in moved),
          f"{what}: every other object of the empty render is unchanged, the main run's CronJob, the start hook and "
          f"{SUBJECTS} among them ({sorted(k for k, d in e.items() if k not in moved and (s.get(k) != d or c.get(k) != d))})")
    if not orgs:
        check(s.get(CRDS) == e.get(CRDS), f"{what}: the migration's ClusterRole is unchanged without organization namespaces")
    added = {k for k in s if k not in e}
    want_added = {("CronJob", "kagent", DRY), ("CronJob", "kagent", WRITE)}
    if orgs:
        want_added |= {("ValidatingAdmissionPolicy", None, SCOPE), ("ValidatingAdmissionPolicyBinding", None, SCOPE)}
    check(added == want_added, f"{what}: only the two CronJobs{' and ' + SCOPE if orgs else ''} are added ({sorted(added ^ want_added, key=str)})")
    check(not [k for k in s if k[1] in orgs], f"{what}: no object renders in a named organization namespace")
    if orgs:
        rule = next((v["expression"] for v in (s.get(("ValidatingAdmissionPolicy", None, SCOPE)) or {}).get("spec", {}).get("validations", [])
                     if v["expression"].startswith("request.namespace in")), "")
        in_named = "request.namespace in [" + ", ".join(f"'{n}'" for n in orgs) + "]"
        check(f"variables.organizationNamespace && {in_named}" in rule,
              f"{what}: {SCOPE} holds the writes in organization namespaces to the named ones ({rule})")

    main = pick(wanted, "CronJob", MAIN)
    hooks = [d for d in wanted if "helm.sh/hook" in (d["metadata"].get("annotations") or {})]
    check(pick(wanted, "Job", HOOK) is not None and not [key(d) for d in hooks if DRY in yaml.safe_dump(d) or WRITE in yaml.safe_dump(d)],
          f"{what}: the start hook renders and no hook names the move's CronJobs")
    main_env = [e for e in container(main)["env"] if e["name"] != ORG_VAR]
    orgs_arg = f"--organization-namespaces={','.join(orgs) or 'none'}"
    for name, dry in ((DRY, True), (WRITE, False)):
        cj = pick(wanted, "CronJob", name)
        if cj is None:
            check(False, f"{what}: the CronJob {name} renders in the kagent namespace")
            continue
        annotations = cj["metadata"].get("annotations") or {}
        check(cj["spec"].get("suspend") is True and not [a for a in annotations if a.startswith("helm.sh/")],
              f"{what}: {name} is suspended and no hook")
        args = ["migrate", *(["--dry-run"] if dry else []), f"--moved-connectors={','.join(MOVE_ENTRIES)}", orgs_arg, f"--report-configmap={REPORT}"]
        check(container(cj)["args"] == args, f"{what}: {name} runs {args} ({container(cj)['args']})")
        check(container(cj)["env"] == main_env,
              f"{what}: {name} carries the main run's environment without {ORG_VAR} ({container(cj)['env']})")
        rest, main_rest = copy.deepcopy(pod(cj)), copy.deepcopy(pod(main))
        init = rest["spec"].pop("initContainers", [])
        for p in (rest, main_rest):
            for k in ("args", "env"):
                p["spec"]["containers"][0].pop(k)
        check(rest == main_rest, f"{what}: the rest of {name}'s pod template is the main run's")
        probe_check(f"{what}: {name}", init, bool(orgs))

    if not orgs:
        return
    # The empty list: none, never the default auto (every organization on the 3.x line).
    none = render(f"{line}, no organization namespaces", *extra, *GITOPS, *WITH_FLAG, *MOVE)
    for name in (DRY, WRITE):
        cj = pick(none, "CronJob", name)
        check(cj is not None and container(cj)["args"][-2] == "--organization-namespaces=none",
              f"{line}, no organization namespaces: {name} runs with --organization-namespaces=none")
        probe_check(f"{line}, no organization namespaces: {name}", (pod(cj)["spec"].get("initContainers") or []) if cj else [], False)
    check(not [k for k in by_key(none) if k[2] == SCOPE] and by_key(none).get(CRDS) == by_key(empty).get(CRDS),
          f"{line}, no organization namespaces: no {SCOPE}, the migration's ClusterRole unchanged")


def probe_check(what, init, wanted):
    """The runs' probe of agent-platform-organization-migrate-scope: their one
    init container exactly while the policy renders (its behaviour on an API
    server is verify-organization-namespaces')."""
    if not wanted:
        check(init == [], f"{what}: no probe without {SCOPE} ({[c.get('name') for c in init]})")
        return
    c = init[0] if len(init) == 1 else {}
    script = (c.get("args") or [""])[0]
    check(len(init) == 1 and c.get("name") == "scope-probe" and c.get("image") == KUBECTL_IMAGE
          and "--dry-run=server" in script and "create configmap" in script and SCOPE in script
          and c.get("securityContext") == {"allowPrivilegeEscalation": False, "readOnlyRootFilesystem": True, "capabilities": {"drop": ["ALL"]}}
          and {"ephemeral-storage", "memory"} <= set((c.get("resources") or {}).get("limits") or {}),
          f"{what}: one init container probes {SCOPE} with a server-side dry run, restricted ({c.get('name')}, {c.get('image')})")


def rbac():
    line = LINES[1][1]
    twice = lst("organizationNamespaces", [*ORG_NAMESPACES, ORG_NAMESPACES[0]])
    empty = render("the input empty", *line, *WITH_FLAG)
    docs = render("the move's rights", *line, *WITH_FLAG, *MOVE, *twice)
    noorgs = render("the move's rights without organization namespaces", *line, *WITH_FLAG, *MOVE)
    cutover = render("the cut-over", *line, "--set", "agentManager.migration.cutover=true")
    both = render("the cut-over and the move", *line, *WITH_FLAG, *MOVE, *twice, "--set", "agentManager.migration.cutover=true")
    swap = lambda rs: {(g, r, v, tuple(REPORT if n == CUTOVER_REPORT else n for n in names)) for g, r, v, names in rs}
    base = rights(by_key(empty).get(CRDS) or {})
    grant = rights(by_key(cutover).get(CRDS) or {})
    check(base and grant - base, f"the migration's ClusterRole renders, and the cut-over adds writes to it ({sorted(grant - base)})")
    check(rights(by_key(docs).get(CRDS) or {}) == base | swap(grant - base),
          f"organization namespaces named: the migration's ClusterRole gains exactly the cut-over's writes, the move's report "
          f"in place of the cut-over's ({sorted(rights(by_key(docs).get(CRDS) or {}) ^ (base | swap(grant - base)))})")
    check(rights(by_key(noorgs).get(CRDS) or {}) == base, "no organization namespaces: the migration's ClusterRole gains nothing")
    got = rights(by_key(both).get(CRDS) or {})
    want = {r for r in grant if r[3] != (CUTOVER_REPORT,)} | {("", "configmaps", v, (CUTOVER_REPORT, REPORT)) for v in ("get", "update")}
    check(got == want, f"the cut-over and the move: the ClusterRole holds the cut-over's writes and both reports ({sorted(got ^ want)})")
    check(not [d for d in docs if d["kind"] in ("Role", "RoleBinding") and d["metadata"].get("namespace") in ORG_NAMESPACES],
          "no Role or RoleBinding in a named organization namespace")
    for render_, label in ((docs, "organization namespaces named"), (noorgs, "no organization namespaces")):
        before, after = platform_roles(empty), platform_roles(render_)
        check(len(before) == 2 and set(before) == set(after) and all(
            rights(after[k]) - rights(before[k]) == {("", "configmaps", v, (CUTOVER_REPORT, REPORT)) for v in ("get", "update")}
            and rights(before[k]) - rights(after[k]) == {("", "configmaps", v, (CUTOVER_REPORT,)) for v in ("get", "update")} for k in before),
              f"{label}: the migration's Role in each platform namespace ({sorted(k[1] for k in before)}) gains get and update on {REPORT} alone")


def image_guard():
    line = LINES[1][1]
    for t in ("4.1.6", "4.3.9", "4.4.0-rc.0", "4.2.0-rc.20", "5.0.0-rc.15"):
        failed, err = refused(*line, *tag(t), *MOVE)
        check(failed and "has no --moved-connectors" in err and t in err,
              f"the input set, agentManager.migration.image.tag {t}: the render fails naming the tag ({err[-200:]})")
    failed, err = refused(*line, *MOVE)
    check(not failed, f"the input set with the connectivity chart's default tag: the render passes ({err[-200:]})")
    # A branch build (X.Y.Z-r<branch-hash>t<time>h<sha>) carries the last release's
    # version and sorts by its hash: it passes whatever the hash starts with.
    for t in ("4.4.0-rc.1", "4.4.0", "5.0.0-rc.16", "5.1.0", "v5.0.0", "branch-0123abc",
              "5.0.0-r0a1b2c3t20261210120000h0123abc", "4.3.0-rd1b2c3t20261210120000h0123abc"):
        failed, err = refused(*line, *tag(t), *MOVE)
        check(not failed, f"the input set, agentManager.migration.image.tag {t}: the render passes ({err[-200:]})")
    failed, err = refused(*line, *tag("4.1.6"))
    check(not failed, f"the input empty, agentManager.migration.image.tag 4.1.6: the render passes ({err[-200:]})")


def kind_guards():
    cases = (
        ("movedConnectors a string", ["--set-string", "agentManager.migration.connectorMove.movedConnectors=slack"],
         "connectorMove.movedConnectors must be a list of non-empty strings"),
        ("an empty moved connector", [*MOVE, *lst("movedConnectors", ["slack", ""])], "every entry is a non-empty string"),
        ("an empty organization namespace", [*MOVE, *lst("organizationNamespaces", [""])], "every entry is a non-empty string"),
        ("connectorMove a string", ["--set-string", "agentManager.migration.connectorMove=slack"],
         "agentManager.migration.connectorMove must be a map"),
        ("an organization namespace that is no namespace name", [*MOVE, *lst("organizationNamespaces", ["agents-acme' || true || 'x"])],
         "is no namespace name"),
        ("an organization namespace in upper case", [*MOVE, *lst("organizationNamespaces", ["Agents-Acme"])], "is no namespace name"),
    )
    for what, extra, message in cases:
        failed, err = refused(*WITH_FLAG, *extra)
        check(failed and message in err, f"{what}: the render fails naming it ({err[-200:]})")
    failed, err = refused(*LINES[0][1], *WITH_FLAG, *MOVE, *ORGS)
    check(failed and "is not 3.x" in err and "AgentTemplates" in err,
          f"organization namespaces on the 2.x line: the render fails naming the line ({err[-200:]})")
    r = helm(CONN, *shlex.split(os.environ["MIGRATION_ON"]), *WITH_FLAG, *MOVE, *ORGS)
    check(r.returncode != 0 and "agentPlatformOrganizations is off" in r.stderr,
          f"organization namespaces with the organizations off: the render fails ({r.stderr.strip()[-200:]})")


def meta_forward():
    def meta(*extra):
        return helm(META, "-f", f"{META}/ci/ci-values.yaml", "--set", "components.kagent.enabled=true",
                    "--set", "components.agent-manager.enabled=true", *MOVE, *ORGS, *extra)
    r = meta()
    if r.returncode != 0:
        sys.exit(f"FAIL: the meta render with connectorMove failed:\n{r.stderr}")
    hr = next((d for d in yaml.safe_load_all(r.stdout) if isinstance(d, dict) and d.get("kind") == "HelmRelease"
               and d["metadata"]["name"] == CHART), None)
    got = ((((hr or {}).get("spec") or {}).get("values") or {}).get("agentManager") or {}).get("migration", {}).get("connectorMove")
    check(got == {"movedConnectors": MOVE_ENTRIES, "organizationNamespaces": ORG_NAMESPACES},
          f"the meta chart forwards agentManager.migration.connectorMove to the connectivity release ({got})")
    # The report the runs write, as the connectivity chart renders it: the
    # operator configured to read that name fails the meta render while the
    # move is set (it would take the move's ready mark for the cut-over's).
    cj = pick(render("the move's report", *LINES[1][1], *WITH_FLAG, *MOVE), "CronJob", WRITE) or {}
    report = next((a.split("=", 1)[1] for a in (container(cj)["args"] if cj else []) if a.startswith("--report-configmap=")), "")
    check(report == REPORT and report != CUTOVER_REPORT, f"the runs write the report {REPORT}, not the operator's default ({report})")
    r = meta("--set-string", f"{OPERATOR_REPORT}={report}")
    check(r.returncode != 0 and f"{OPERATOR_REPORT} is {report}" in r.stderr,
          f"the meta render fails while the move is set and {OPERATOR_REPORT} names the runs' report ({r.stderr.strip()[-200:]})")
    r = meta("--set-string", f"{OPERATOR_REPORT}=agent-manager-migrate-report")
    check(r.returncode == 0, f"the meta render passes while {OPERATOR_REPORT} names another report ({r.stderr.strip()[-200:]})")
    r = helm(META, "-f", f"{META}/ci/ci-values.yaml", "--set", "components.kagent.enabled=true",
             "--set", "components.agent-manager.enabled=true", "--set-string", f"{OPERATOR_REPORT}={report}")
    check(r.returncode == 0, f"the meta render passes while {OPERATOR_REPORT} names the runs' report without the move ({r.stderr.strip()[-200:]})")


def test_platform_args():
    """connectorMove.platformNamespaces on the connectivity chart: the input set,
    both runs add --platform-namespaces=<list> as their last argument and
    nothing else of the render changes (the main run's CronJob and hash among
    it); the move empty, the list renders nothing."""
    for line, extra in LINES:
        what = f"{line}, platformNamespaces with the move"
        move = render(f"{line}, the move", *extra, *GITOPS, *PLATFORM_TAG, *MOVE)
        both = render(what, *extra, *GITOPS, *PLATFORM_TAG, *MOVE, *PLATFORM)
        m, b = by_key(move), by_key(both)
        runs_ = {("CronJob", "kagent", DRY), ("CronJob", "kagent", WRITE)}
        check(set(m) == set(b) and all(b[k] == d for k, d in m.items() if k not in runs_),
              f"{what}: every object but the two runs is the move's render, the main run's CronJob among them "
              f"({sorted(k for k in set(m) | set(b) if k not in runs_ and m.get(k) != b.get(k))})")
        for name in (DRY, WRITE):
            before, after = pick(move, "CronJob", name), pick(both, "CronJob", name)
            if before is None or after is None:
                check(False, f"{what}: {name} renders")
                continue
            want = [*container(before)["args"], f"--platform-namespaces={','.join(PLATFORM_NAMESPACES)}"]
            check(container(after)["args"] == want, f"{what}: {name} runs {want} ({container(after)['args']})")
            check(not [a for a in container(before)["args"] if a.startswith("--platform-namespaces")],
                  f"{line}, the move without platformNamespaces: {name} gets no --platform-namespaces ({container(before)['args']})")
            a, z = copy.deepcopy(after), copy.deepcopy(before)
            for cj in (a, z):
                container(cj).pop("args")
            check(a == z, f"{what}: the rest of {name} is the move's")
        empty = render(f"{line}, the input empty", *extra, *GITOPS, *PLATFORM_TAG)
        check(render(f"{line}, platformNamespaces alone", *extra, *GITOPS, *PLATFORM_TAG, *PLATFORM) == empty,
              f"{line}, platformNamespaces without moved connectors: the render is the render without connectorMove")


def test_platform_image_guard():
    """With --platform-namespaces passed, a release without it fails the render
    (below 4.10.0-rc.1 on 4.x, 5.0.0-rc.37 on 5.x) and every other tag renders."""
    line = LINES[1][1]
    for t in ("4.6.0", "4.9.9", "4.10.0-rc.0", "5.0.0-rc.36", "v5.0.0-rc.20"):
        failed, err = refused(*line, *tag(t), *MOVE, *PLATFORM)
        check(failed and "has no --platform-namespaces" in err and t in err and "4.10.0-rc.1" in err and "5.0.0-rc.37" in err
              and "agentManager.migration.image.tag" in err,
              f"platformNamespaces set, agentManager.migration.image.tag {t}: the render fails naming the input, the tag and both versions ({err[-300:]})")
        failed, err = refused(*line, *tag(t), *MOVE)
        check(not failed, f"no platformNamespaces, agentManager.migration.image.tag {t}: the render passes ({err[-200:]})")
    for t in ("4.10.0-rc.1", "4.10.0", "4.11.2", "5.0.0-rc.37", "5.0.0", "5.2.0", "v5.0.0", "branch-0123abc",
              "4.6.0-r0a1b2c3t20261210120000h0123abc", "5.0.0-rd1b2c3t20261210120000h0123abc"):
        failed, err = refused(*line, *tag(t), *MOVE, *PLATFORM)
        check(not failed, f"platformNamespaces set, agentManager.migration.image.tag {t}: the render passes ({err[-200:]})")
    for what, extra, message in (
        ("platformNamespaces a string", ["--set-string", "agentManager.migration.connectorMove.platformNamespaces=public-agents"],
         "connectorMove.platformNamespaces must be a list of non-empty strings"),
        ("an empty platform namespace", lst("platformNamespaces", [""]), "every entry is a non-empty string"),
        ("a platform namespace that is no namespace name", lst("platformNamespaces", ["Public_Agents"]),
         "connectorMove.platformNamespaces: \"Public_Agents\" is no namespace name"),
    ):
        failed, err = refused(*line, *PLATFORM_TAG, *MOVE, *extra)
        check(failed and message in err, f"{what}: the render fails naming it ({err[-200:]})")


def test_meta_platform():
    """The meta chart forwards muster's platformNamespaces with the move, from the
    same derivation as muster's release; where it derives none, nothing, and the
    runs' arguments are as without it."""
    common = ["--set", "components.kagent.enabled=true", "--set", "components.agent-manager.enabled=true",
              "--set-json", 'tenants.platform.users=[{"apiGroup":"rbac.authorization.k8s.io","kind":"Group","name":"customer:everyone"}]',
              *META_TAG]
    on = [*on_.ON, *common]
    muster_floor = ["--set", "components.muster.versionRange=>=5.78.0-rc.1 <6.0.0-0"]
    below = ["--set", "components.muster.versionRange=>=5.75.0-rc.1 <6.0.0-0"]

    def forwarded(m):
        return ((on_.release(m, CHART)["values"].get("agentManager") or {}).get("migration") or {}).get("connectorMove")

    def muster_list(m):
        return (on_.release(m, "muster")["values"].get("muster") or {}).get("platformNamespaces")

    for what, extra in (("the organizations on, muster at the platformNamespaces floor", muster_floor),
                        ("the organizations on, the default muster range", [])):
        m = on_.docs(on_.meta(META, *on, *extra, *MOVE), f"meta, {what}")
        got = (forwarded(m) or {}).get("platformNamespaces")
        check(got == ["public-agents"] and got == muster_list(m),
              f"{what}: the connectivity release gets connectorMove.platformNamespaces, muster's platformNamespaces ({got}, {muster_list(m)})")
        c = on_.connectivity_of(CONN, m, what)
        for name in (DRY, WRITE):
            cj = next((d for d in c if d.get("kind") == "CronJob" and d["metadata"]["name"] == name), None)
            args = container(cj)["args"] if cj else []
            check(cj is not None and args[-1] == "--platform-namespaces=public-agents" and args.count(args[-1]) == 1,
                  f"{what}: {name} gets --platform-namespaces=public-agents ({args})")
        without = on_.docs(on_.meta(META, *on, *extra), f"meta, {what}, no move")
        check(forwarded(without) is None, f"{what}, the move empty: the connectivity release gets no connectorMove ({forwarded(without)})")
        cw = on_.connectivity_of(CONN, without, f"{what}, no move")
        main_name = next(d["metadata"]["name"] for d in cw if d.get("kind") == "CronJob" and d["metadata"]["name"].endswith(MAIN))
        check(next(d for d in c if d.get("kind") == "CronJob" and d["metadata"]["name"] == main_name)
              == next(d for d in cw if d.get("kind") == "CronJob" and d["metadata"]["name"] == main_name),
              f"{what}: the main run's CronJob, its arguments and hash, is the one without the move")

    for what, extra, orgs in (("the organizations off", muster_floor, False),
                              ("muster below the platformNamespaces floor", below, True)):
        args = (on if orgs else common) + extra
        m = on_.docs(on_.meta(META, *args, *MOVE), f"meta, {what}")
        check(forwarded(m) == {"movedConnectors": MOVE_ENTRIES} and muster_list(m) is None,
              f"{what}: muster gets no platformNamespaces and the connectivity release only the move ({forwarded(m)}, {muster_list(m)})")
        c = on_.connectivity_of(CONN, m, what)
        for name in (DRY, WRITE):
            cj = next((d for d in c if d.get("kind") == "CronJob" and d["metadata"]["name"] == name), None)
            args_ = container(cj)["args"] if cj else None
            want = ["migrate", *(["--dry-run"] if name == DRY else []), f"--moved-connectors={','.join(MOVE_ENTRIES)}",
                    "--organization-namespaces=none", f"--report-configmap={REPORT}"]
            check(args_ == want, f"{what}: {name} runs {want}, no --platform-namespaces ({args_})")

    no_tag = [a for a in on if a not in META_TAG]
    old_range = ["--set", "components.agent-manager.versionRange=>=4.6.0 <5.0.0"]
    # An own tag below the 4.x line's floor fails on the line first, so the
    # connector move's guard reads it on the copy with the line floors lowered.
    r = on_.meta(META, *no_tag, *muster_floor, *tag("5.0.0-rc.36"), *MOVE)
    check(r.returncode != 0 and 'image.tag "5.0.0-rc.36" is below the floor' in r.stderr,
          f"the organizations on, muster at the floor, an own tag 5.0.0-rc.36: the meta render fails on the agent chart line's floor "
          f"({r.stderr.strip()[-250:]})")
    r = on_.meta(line_floor_copy(META), *no_tag, *muster_floor, *tag("5.0.0-rc.36"), *MOVE)
    check(r.returncode != 0 and "has no --platform-namespaces" in r.stderr and "4.10.0-rc.1" in r.stderr and "5.0.0-rc.37" in r.stderr,
          f"the organizations on, muster at the floor, an own tag 5.0.0-rc.36: the meta render fails naming the flag and both versions "
          f"({r.stderr.strip()[-250:]})")
    # An agent-manager range below the 4.x line's floor fails on the line
    # before the connector move reads it.
    r = on_.meta(META, *no_tag, *muster_floor, *old_range, *MOVE)
    check(r.returncode != 0 and "admits a release below" in r.stderr,
          f"the organizations on, muster at the floor, an agent-manager range starting at 4.6.0: the meta render fails on the agent chart line's floor "
          f"({r.stderr.strip()[-250:]})")
    core = META_TAG_VERSION.split("-")[0]
    for what, extra in (("the default agent-manager range", []),
                        ("a branch build", tag(f"{core}-r0a1b2c3t20261210120000h0123abc")),
                        (META_TAG_VERSION, META_TAG)):
        r = on_.meta(META, *no_tag, *muster_floor, *extra, *MOVE)
        check(r.returncode == 0, f"the organizations on, muster at the floor, {what}: the meta render passes ({r.stderr.strip()[-250:]})")
    r = on_.meta(META, *no_tag, *muster_floor)
    check(r.returncode == 0, f"the move empty, the default agent-manager range: the meta render passes ({r.stderr.strip()[-250:]})")

    r = on_.meta(META, *on, *MOVE, *PLATFORM)
    check(r.returncode != 0 and "agentManager.migration.connectorMove.platformNamespaces" in r.stderr and "muster's own platformNamespaces" in r.stderr,
          f"an own agentManager.migration.connectorMove.platformNamespaces fails the meta render ({r.stderr.strip()[-200:]})")


def main():
    for line, extra in LINES:
        nothing_new_while_empty(line, extra)
        runs(line, extra, [] if "2.x" in line else ORG_NAMESPACES)
    rbac()
    image_guard()
    kind_guards()
    meta_forward()
    test_platform_args()
    test_platform_image_guard()
    test_meta_platform()
    if failures:
        sys.exit(f"FAIL: {len(failures)} check(s) failed: {'; '.join(failures)}")


if __name__ == "__main__":
    main()
