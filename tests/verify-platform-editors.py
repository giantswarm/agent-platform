#!/usr/bin/env python3
"""Assert agent-manager's platform editors (giantswarm/agent-manager#611).

agent-manager writes agents as the person, and RBAC cannot take a right away:
a cluster-admin could write agents in the platform namespaces whatever the
editors' bindings say. agent-manager's platformEditors names the only callers
it lets write there; the meta chart derives it from the subjects the
connectivity chart binds to agent-platform:editor in those namespaces
(agent-platform.agentManager.platformEditors).

Render checks, on the meta chart with the CI shape (agent-manager on):
- from the agent-manager floor that takes the key
  (agent-platform.agentManager.platformEditorsFloor): platformEditors is
  tenants.platform.editors then tenants.platformTeam, each subject once, a
  ServiceAccount without a namespace the kagent namespace's; the
  agent-manager chart, rendered with the values its release carries, passes
  them as --platform-editors when AGENT_MANAGER_CHART names it;
- absent with both lists empty (the API server alone decides), and below the
  floor (an earlier chart's schema refuses the key);
- an own agent-manager.platformEditors that differs fails the render naming
  the key; one that agrees renders.

Needs PyYAML. HELM selects the binary.

Usage: verify-platform-editors.py META_CHART
"""

import json
import os
import subprocess
import sys
import tempfile

import yaml

HELM = os.environ.get("HELM", "helm")
RELEASE_NS = "agent-platform"
EDITOR = {"apiGroup": "rbac.authorization.k8s.io", "kind": "Group", "name": "oidc:team-platform"}
TEAM = [{"kind": "Group", "name": "oidc:customer-platform"}, dict(EDITOR), {"kind": "ServiceAccount", "name": "deployer"}]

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

    if failures:
        sys.exit(f"{len(failures)} check(s) failed")


if __name__ == "__main__":
    main()
