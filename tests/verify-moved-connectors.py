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

- the input empty, also with organization namespaces named, renders exactly
  what no connectorMove renders: no new object, the main run as it was;
- the input set or changed leaves every object of the empty render as it was
  (the main run's CronJob, its pod template and so its hash, the start hook,
  every binding) and adds only the two CronJobs and, with organization
  namespaces named, the Roles and RoleBindings of the move there and the
  policy agent-platform-organization-migrate-scope that holds their writes;
  then agent-platform-organization-rolebinding-subjects alone changes, to
  admit the move's RoleBinding in the named namespaces (what it admits on an
  API server is verify-organization-admission's);
- the two CronJobs, <chart>-moved-connectors-dry-run and
  <chart>-moved-connectors in the kagent namespace, are suspended and no hook;
  no hook names them; their arguments are migrate, --dry-run for the first,
  --moved-connectors=<entries joined> and --organization-namespaces=<the list
  joined>, or none for an empty list; their environment is the main run's
  without AGENT_MANAGER_MIGRATE_ORGANIZATION_NAMESPACES (and never carries the
  input); the rest of their pod template is the main run's (identity, image,
  labels, so its network policy, the restricted pod);
- the move's Role in each named organization namespace (a namespace named
  twice gets one) holds what migrate calls there, the reads of the
  HelmReleases, OCIRepositories and Agents and the update of a HelmRelease
  and the report's writes, and nothing wider than the cut-over's ClusterRole
  grants; its RoleBinding binds the migration's ServiceAccount alone;
- the render fails while agentManager.migration.image.tag reads as a release
  without --moved-connectors (below 4.4.0-rc.1 on 4.x, below 5.0.0-rc.16 on
  5.x), the connectivity chart's default among them, and passes from those
  releases, for a tag that does not read as a release and for a branch build
  (X.Y.Z-r<hash>t<time>h<sha>, whatever its hash starts with); the input
  empty, any tag renders;
- the render fails on a value of another kind, an empty entry, organization
  namespaces with the organizations off, and organization namespaces on the
  2.x line (migrate's 1.x -> 2.x hop lists their AgentTemplates, which the
  move's rights do not give);
- the meta chart forwards agentManager.migration.connectorMove to the
  connectivity release.

The migrate run's Flux reader in the organizations' Flux namespace while the
move names organization namespaces is verify-kustomization-reader's.

Needs PyYAML. HELM selects the binary; MIGRATION_ON and MIGRATION_TENANTS
carry the Makefile's flags.

Usage: verify-moved-connectors.py CONNECTIVITY_CHART META_CHART
"""

import copy
import os
import shlex
import subprocess
import sys

import yaml

HELM = os.environ.get("HELM", "helm")
CONN, META = sys.argv[1:3]
BASE = shlex.split(os.environ["MIGRATION_ON"]) + shlex.split(os.environ["MIGRATION_TENANTS"])
CHART = "agent-platform-connectivity"
SA = f"{CHART}-agent-manager-migrate"
MAIN = SA
HOOK = "t-agent-manager-migrate-start"
DRY, WRITE = f"{CHART}-moved-connectors-dry-run", f"{CHART}-moved-connectors"
ROLE = f"{SA}-moved-connectors"
SCOPE = "agent-platform-organization-migrate-scope"
SUBJECTS = "agent-platform-organization-rolebinding-subjects"
ORG_VAR = "AGENT_MANAGER_MIGRATE_ORGANIZATION_NAMESPACES"

LINES = (("the 2.x line", ["--set", "agent-manager.agentChart.semver=>=2.6.0 <3.0.0"]), ("the 3.x line", ["--set", "agent-manager.agentChart.semver=>=3.0.0 <4.0.0"]))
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
                        ("organization namespaces named", ORGS)):
        got = render(what, *extra, *GITOPS, *more)
        check(got == without, f"{what}, {label}: the render is the render without connectorMove")


def runs(line, extra, orgs):
    """orgs: the organization namespaces the move names on this line (none on
    the 2.x line, where the render refuses them)."""
    named = lst("organizationNamespaces", orgs)
    empty = render(f"{line}, the input empty", *extra, *GITOPS, *WITH_FLAG)
    wanted = render(f"{line}, the input set", *extra, *GITOPS, *WITH_FLAG, *MOVE, *named)
    changed = render(f"{line}, the input changed", *extra, *GITOPS, *WITH_FLAG, *lst("movedConnectors", ["notion"]), *named)
    e, s, c = by_key(empty), by_key(wanted), by_key(changed)

    what = f"{line}, the input set or changed{', organization namespaces named' if orgs else ''}"
    # The one object that changes: the subjects policy admits the move's
    # RoleBinding in the named namespaces (verify-organization-admission
    # proves what it admits on an API server).
    subjects = ("ValidatingAdmissionPolicy", None, SUBJECTS) if orgs else None
    check(all(s.get(k) == d and c.get(k) == d for k, d in e.items() if k != subjects),
          f"{what}: every object of the empty render is unchanged, the main run's CronJob and the start hook among them "
          f"({sorted(k for k, d in e.items() if k != subjects and (s.get(k) != d or c.get(k) != d))})")
    if subjects:
        policy = s.get(subjects) or {}
        exception = [v for v in (policy.get("spec") or {}).get("variables") or [] if v["name"] == "connectorMove"]
        in_named = "request.namespace in [" + ", ".join(f"'{n}'" for n in orgs) + "]"
        check(len(exception) == 1 and in_named in exception[0]["expression"] and f"object.roleRef.name == '{ROLE}'" in exception[0]["expression"],
              f"{what}: {SUBJECTS} admits the move's RoleBinding in the named namespaces ({exception})")
    added = {k for k in s if k not in e}
    want_added = {("CronJob", "kagent", DRY), ("CronJob", "kagent", WRITE)}
    if orgs:
        want_added |= {("ValidatingAdmissionPolicy", None, SCOPE), ("ValidatingAdmissionPolicyBinding", None, SCOPE),
                       *{(kind, ns, ROLE) for ns in orgs for kind in ("Role", "RoleBinding")}}
    rights = f", the move's Roles and RoleBindings in the named organization namespaces and {SCOPE}" if orgs else ""
    check(added == want_added, f"{what}: only the two CronJobs{rights} are added ({sorted(added ^ want_added, key=str)})")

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
        args = ["migrate", *(["--dry-run"] if dry else []), f"--moved-connectors={','.join(MOVE_ENTRIES)}", orgs_arg]
        check(container(cj)["args"] == args, f"{what}: {name} runs {args} ({container(cj)['args']})")
        check(container(cj)["env"] == main_env,
              f"{what}: {name} carries the main run's environment without {ORG_VAR} ({container(cj)['env']})")
        rest, main_rest = copy.deepcopy(pod(cj)), copy.deepcopy(pod(main))
        for p in (rest, main_rest):
            for k in ("args", "env"):
                p["spec"]["containers"][0].pop(k)
        check(rest == main_rest, f"{what}: the rest of {name}'s pod template is the main run's")

    if not orgs:
        return
    # The empty list: none, never the default auto (every organization on the 3.x line).
    none = render(f"{line}, no organization namespaces", *extra, *GITOPS, *WITH_FLAG, *MOVE)
    for name in (DRY, WRITE):
        cj = pick(none, "CronJob", name)
        check(cj is not None and container(cj)["args"][-1] == "--organization-namespaces=none",
              f"{line}, no organization namespaces: {name} runs with --organization-namespaces=none")
    check(not [k for k in by_key(none) if k[2] in (ROLE, SCOPE)] and by_key(none).get(("ValidatingAdmissionPolicy", None, SUBJECTS))
          == by_key(empty).get(("ValidatingAdmissionPolicy", None, SUBJECTS)),
          f"{line}, no organization namespaces: no Role of the move, no {SCOPE}, {SUBJECTS} unchanged")


def rbac():
    line = LINES[1][1]
    twice = lst("organizationNamespaces", [*ORG_NAMESPACES, ORG_NAMESPACES[0]])
    docs = render("the move's rights", *line, *WITH_FLAG, *MOVE, *twice)
    roles = [d for d in docs if d["kind"] == "Role" and d["metadata"]["name"] == ROLE]
    bindings = [d for d in docs if d["kind"] == "RoleBinding" and d["metadata"]["name"] == ROLE]
    check(sorted(d["metadata"]["namespace"] for d in roles) == sorted(ORG_NAMESPACES)
          and sorted(d["metadata"]["namespace"] for d in bindings) == sorted(ORG_NAMESPACES),
          f"one Role and one RoleBinding {ROLE} in each named organization namespace, one for a namespace named twice "
          f"({[(d['kind'], d['metadata']['namespace']) for d in roles + bindings]})")
    needed = {("helm.toolkit.fluxcd.io", "helmreleases", v, ()) for v in ("get", "list", "update")} | {
        ("source.toolkit.fluxcd.io", "ocirepositories", v, ()) for v in ("get", "list")} | {
        ("api.kagent.dev", "agents", "list", ()), ("", "configmaps", "create", ()),
        ("", "configmaps", "get", ("agent-manager-migrate-report",)), ("", "configmaps", "update", ("agent-manager-migrate-report",))}
    cutover = render("the cut-over", *line, "--set", "agentManager.migration.cutover=true")
    grant = rights(pick(cutover, "ClusterRole", f"{SA}-crds", None) or {})
    for role in roles:
        got = rights(role)
        check(got >= needed, f"the move's Role in {role['metadata']['namespace']} holds what migrate calls there ({sorted(needed - got)})")
        check(got <= grant, f"the move's Role in {role['metadata']['namespace']} is no wider than the cut-over's ClusterRole ({sorted(got - grant)})")
    subjects = [{"kind": "ServiceAccount", "name": SA, "namespace": "kagent"}]
    check(all(b["roleRef"] == {"apiGroup": "rbac.authorization.k8s.io", "kind": "Role", "name": ROLE} and b["subjects"] == subjects
              for b in bindings), f"each RoleBinding {ROLE} binds that Role to kagent/{SA} alone")


def image_guard():
    line = LINES[1][1]
    for t in ("4.1.6", "4.3.9", "4.4.0-rc.0", "4.2.0-rc.20", "5.0.0-rc.15"):
        failed, err = refused(*line, *tag(t), *MOVE)
        check(failed and "has no --moved-connectors" in err and t in err,
              f"the input set, agentManager.migration.image.tag {t}: the render fails naming the tag ({err[-200:]})")
    failed, err = refused(*line, *MOVE)
    check(failed and "has no --moved-connectors" in err,
          f"the input set with the connectivity chart's default tag: the render fails ({err[-120:]})")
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
    r = helm(META, "-f", f"{META}/ci/ci-values.yaml", "--set", "components.kagent.enabled=true",
             "--set", "components.agent-manager.enabled=true", *MOVE, *ORGS)
    if r.returncode != 0:
        sys.exit(f"FAIL: the meta render with connectorMove failed:\n{r.stderr}")
    hr = next((d for d in yaml.safe_load_all(r.stdout) if isinstance(d, dict) and d.get("kind") == "HelmRelease"
               and d["metadata"]["name"] == CHART), None)
    got = ((((hr or {}).get("spec") or {}).get("values") or {}).get("agentManager") or {}).get("migration", {}).get("connectorMove")
    check(got == {"movedConnectors": MOVE_ENTRIES, "organizationNamespaces": ORG_NAMESPACES},
          f"the meta chart forwards agentManager.migration.connectorMove to the connectivity release ({got})")


def main():
    for line, extra in LINES:
        nothing_new_while_empty(line, extra)
        runs(line, extra, ORG_NAMESPACES if "3.x" in line else [])
    rbac()
    image_guard()
    kind_guards()
    meta_forward()
    if failures:
        sys.exit(f"FAIL: {len(failures)} check(s) failed: {'; '.join(failures)}")


if __name__ == "__main__":
    main()
