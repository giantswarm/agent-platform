#!/usr/bin/env python3
"""Assert agent-manager's platform editors (giantswarm/agent-manager#611).

agent-manager writes agents as the person, and RBAC cannot take a right away:
a cluster-admin could write agents in the platform namespaces whatever the
editors' bindings say. agent-manager's platformEditors names the only callers
it lets write there; the meta chart derives it from the subjects the
connectivity chart binds to agent-platform:editor in those namespaces
(agent-platform.agentManager.platformEditors).

Render checks, on the meta chart with the CI shape (agent-manager on):
- from the agent-manager floor that takes the key, one per major line
  (agent-platform.agentManager.platformEditorsFloor4 for 4.x,
  agent-platform.agentManager.platformEditorsFloor for 5.x): platformEditors is
  tenants.platform.editors then tenants.platformTeam, each subject once, a
  ServiceAccount without a namespace the kagent namespace's; the
  agent-manager chart, rendered with the values its release carries, passes
  them as --platform-editors when AGENT_MANAGER_CHART names it;
- absent with both lists empty (the API server alone decides), and below the
  floor (an earlier chart's schema refuses the key);
- the floor compares the full version, prerelease included
  (agent-platform.componentFloorAtLeastPrerelease): on a copy of the chart
  whose floor is TEST_FLOOR, a range from an earlier release candidate or from
  X.Y.Z-0, and >=X.Y.Z widened by gitops.prereleases, get none; ranges from the
  floor's release candidate, a later one and the stable release get them;
- each floor holds on its own major line
  (agent-platform.componentFloorAtLeastPerMajor), on a copy of the chart with
  the floors 4.3.0-rc.21 and 5.0.0 (or 5.0.0-rc.7): the chart default
  >=4.1.6 <5.0.0, >=4.3.0-rc.20, >=4.3.0 widened by gitops.prereleases,
  >=5.0.0-rc.1 and >=5.0.0-rc.4 (above the 4.x floor, below the 5.x one) and
  >=5.0.0-rc.6 below a 5.0.0-rc.7 floor get none; >=4.3.0-rc.21, >=4.3.0,
  >=5.0.0-rc.7 at a 5.0.0-rc.7 floor, >=5.0.0 and >=6.0.0 (a later major) get
  them;
- an own agent-manager.platformEditors that differs fails the render naming
  the key; one that agrees renders.

Needs PyYAML. HELM selects the binary.

Usage: verify-platform-editors.py META_CHART
"""

import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

import yaml

HELM = os.environ.get("HELM", "helm")
RELEASE_NS = "agent-platform"
EDITOR = {"apiGroup": "rbac.authorization.k8s.io", "kind": "Group", "name": "oidc:team-platform"}
TEAM = [{"kind": "Group", "name": "oidc:customer-platform"}, dict(EDITOR), {"kind": "ServiceAccount", "name": "deployer"}]

# A release-candidate floor, set on a copy of the chart: the define has no
# user-facing value, so the test rewrites it as verify-tool-approval.py does.
TEST_FLOOR = "5.0.0-rc.7"
FLOOR4 = "agent-platform.agentManager.platformEditorsFloor4"
FLOOR5 = "agent-platform.agentManager.platformEditorsFloor"

failures = []


def check(ok, what):
    print(("ok:  " if ok else "FAIL:"), what)
    if not ok:
        failures.append(what)


def run(cmd):
    return subprocess.run(cmd, capture_output=True, text=True)


def meta(chart, *extra):
    return run([HELM, "template", "t", chart, "-n", RELEASE_NS, "-f", f"{chart}/ci/ci-values.yaml",
                "--set", "kagent.fluxServiceAccountName=kagent-flux", "--set", "llmRouting.enabled=true",
                "--set", "global.domain=ci.example.com", *extra])


def agent_manager(r, what):
    """The values of the agent-manager release."""
    if r.returncode != 0:
        sys.exit(f"FAIL: {what}: the meta render failed:\n{r.stderr}")
    for d in yaml.safe_load_all(r.stdout):
        if isinstance(d, dict) and d.get("kind") == "HelmRelease" and d["metadata"]["name"] == "agent-manager":
            return d["spec"].get("values") or {}
    sys.exit(f"FAIL: {what}: no agent-manager release")


def floor_of(chart):
    with open(f"{chart}/templates/_helpers.tpl", encoding="utf-8") as f:
        for line in f:
            if 'define "agent-platform.agentManager.platformEditorsFloor"' in line:
                return line.split("-}}")[1].split("{{")[0]
    sys.exit("FAIL: agent-platform.agentManager.platformEditorsFloor is not defined")


def with_floor(chart, dst, floor, floor4=None):
    """A copy of the meta chart with the 5.x floor set to floor (and the 4.x one to floor4)."""
    copy = os.path.join(dst, "agent-platform")
    shutil.copytree(chart, copy)
    path = os.path.join(copy, "templates", "_helpers.tpl")
    with open(path, encoding="utf-8") as f:
        text = f.read()
    for name, value in ((FLOOR5, floor), (FLOOR4, floor4)):
        if value is None:
            continue
        text, n = re.subn(r'(\{\{- define "' + re.escape(name) + r'" -\}\})[^{]*(\{\{- end -\}\})',
                          r"\g<1>" + value + r"\g<2>", text)
        if n != 1:
            sys.exit(f"FAIL: {name}: no one-line define")
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)
    return copy


def check_major_lines(chart):
    """Each floor holds on its own major line; a later major passes."""
    cases = [
        (None, [], "5.0.0", False, "the chart default"),
        (">=4.3.0-rc.20", [], "5.0.0", False, "the release candidate before the 4.x floor"),
        (">=4.3.0-rc.21", [], "5.0.0", True, "the 4.x floor"),
        (">=4.3.0", [], "5.0.0", True, "4.3.0 stable"),
        (">=4.3.0", ["--set", "gitops.prereleases=true"], "5.0.0", False, "4.3.0 widened to 4.3.0-0"),
        (">=5.0.0-rc.1", [], "5.0.0", False, "5.0.0-rc.1, above the 4.x floor but on the 5.x line"),
        (">=5.0.0-rc.4", [], "5.0.0", False, "5.0.0-rc.4, the last release candidate without the key"),
        (">=5.0.0-rc.7", [], TEST_FLOOR, True, f"the 5.x floor {TEST_FLOOR}"),
        (">=5.0.0-rc.6", [], TEST_FLOOR, False, f"below the 5.x floor {TEST_FLOOR}"),
        (">=5.0.0", [], "5.0.0", True, "5.0.0 stable"),
        (">=6.0.0", [], "5.0.0", True, "a major above 5"),
    ]
    with tempfile.TemporaryDirectory() as dst:
        copies = {}
        for _, _, floor5, _, _ in cases:
            if floor5 not in copies:
                copies[floor5] = with_floor(chart, os.path.join(dst, floor5), floor5, "4.3.0-rc.21")
        for rng, extra, floor5, want, what in cases:
            args = ["--set", f"components.agent-manager.versionRange={rng}"] if rng else []
            values = agent_manager(meta(copies[floor5], *args, *extra, *lists([EDITOR], TEAM)), what)
            got = "platformEditors" in values
            check(got == want, f"floors 4.3.0-rc.21 and {floor5}, range {rng or 'default'}"
                               f"{' ' + ' '.join(extra[1::2]) if extra else ''} ({what}): "
                               f"{'platformEditors' if want else 'no platformEditors'}")


def check_full_version(chart):
    """The floor counts the prerelease: earlier release candidates and -0 ranges stay below it."""
    with tempfile.TemporaryDirectory() as dst:
        copy = with_floor(chart, dst, TEST_FLOOR)
        cases = [
            (">=5.0.0-rc.1 <99.0.0", [], False, "an earlier release candidate"),
            (">=5.0.0-0 <99.0.0", [], False, "5.0.0-0, below every release candidate"),
            (">=5.0.0 <99.0.0", ["--set", "gitops.prereleases=true"], False, "5.0.0 widened to 5.0.0-0 by gitops.prereleases"),
            (f">={TEST_FLOOR} <99.0.0", [], True, "the floor's release candidate"),
            (f">={TEST_FLOOR} <99.0.0", ["--set", "gitops.prereleases=true"], True, "the floor's release candidate with gitops.prereleases"),
            (">=5.0.0-rc.12 <99.0.0", [], True, "a later release candidate (rc.12 sorts above rc.7)"),
            (">=5.0.0 <99.0.0", [], True, "the stable release"),
        ]
        for rng, extra, want, what in cases:
            values = agent_manager(meta(copy, "--set", f"components.agent-manager.versionRange={rng}", *extra, *lists([EDITOR], TEAM)), what)
            got = "platformEditors" in values
            check(got == want, f"floor {TEST_FLOOR}, range {rng}{' ' + ' '.join(extra[1::2]) if extra else ''} ({what}): "
                               f"{'platformEditors' if want else 'no platformEditors'}")
    # The chart's own floor: no release candidate of it counts.
    floor = floor_of(chart)
    if "-" not in floor:
        values = agent_manager(meta(chart, "--set", f"components.agent-manager.versionRange=>={floor}-rc.99 <99.0.0", *lists([EDITOR], TEAM)), "rc of the floor")
        check("platformEditors" not in values, f"the chart's floor {floor}: its release candidate {floor}-rc.99 gets no platformEditors")


def lists(editors, team):
    return ["--set-json", f"tenants.platform.editors={json.dumps(editors)}",
            "--set-json", f"tenants.platformTeam={json.dumps(team)}"]


def main():
    chart = sys.argv[1]
    floor = floor_of(chart)
    at_floor = ["--set", f"components.agent-manager.versionRange=>={floor} <99.0.0"]
    want = [EDITOR, TEAM[0], {"kind": "ServiceAccount", "name": "deployer", "namespace": "kagent"}]

    values = agent_manager(meta(chart, *at_floor, *lists([EDITOR], TEAM)), "at the floor")
    check(values.get("platformEditors") == want,
          f"at the floor {floor}: platformEditors is the editors then the platform team, each once, "
          f"a ServiceAccount the kagent namespace's ({values.get('platformEditors')})")

    if os.environ.get("AGENT_MANAGER_CHART"):
        with tempfile.NamedTemporaryFile("w", suffix=".yaml", delete=False) as f:
            yaml.safe_dump(values, f)
        try:
            r = run([HELM, "template", "agent-manager", os.environ["AGENT_MANAGER_CHART"], "-n", RELEASE_NS, "-f", f.name,
                     "--set", "oauth.existingSecret=ci", "--set", "global.identity.clientId=ci",
                     "--set", "global.identity.issuerUrl=https://dex.example.com"])
        finally:
            os.unlink(f.name)
        check(r.returncode == 0 and f"--platform-editors={json.dumps(want, separators=(',', ':'))}" in r.stdout.replace('\\"', '"'),
              f"the agent-manager chart passes them as --platform-editors ({r.stderr.strip()[:200]})")

    values = agent_manager(meta(chart, *at_floor, *lists([], [])), "empty lists")
    check("platformEditors" not in values, "both lists empty: no platformEditors, the API server alone decides")

    values = agent_manager(meta(chart, *lists([EDITOR], TEAM)), "default range")
    check("platformEditors" not in values, "below the floor (the default range): no platformEditors")

    r = meta(chart, *at_floor, *lists([EDITOR], []), "--set-json", 'agent-manager.platformEditors=[{"kind":"Group","name":"other"}]')
    check(r.returncode != 0 and "agent-manager.platformEditors" in r.stderr,
          "an own agent-manager.platformEditors that differs fails the render naming the key")
    r = meta(chart, *at_floor, *lists([EDITOR], []), "--set-json", f"agent-manager.platformEditors={json.dumps([EDITOR])}")
    check(r.returncode == 0, f"an own agent-manager.platformEditors that agrees renders ({r.stderr.strip()[:200]})")

    check_full_version(chart)
    check_major_lines(chart)

    if failures:
        sys.exit(f"{len(failures)} check(s) failed")


if __name__ == "__main__":
    main()
