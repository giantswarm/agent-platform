#!/usr/bin/env python3
"""Assert the clone Secret per GitLab instance (agent-manager.skills.gitHosts).

An agent clones a private skill with a Secret of the installation, one per
GitLab instance, which agent-manager attaches to sources on that instance only
(giantswarm/skill-manager#49).

- The meta chart passes the list to agent-manager and to the connectivity
  chart. Each entry is a host of skill-manager.gitHosts, whatever the case of
  its URL and a trailing slash, and takes that host's caSecretRef unless it
  names its own. The render fails for a host the skill-manager does not know,
  without the skill-manager, and for a CA Secret in another namespace.
- Without the list agent-manager's release has no skills.gitHosts key: a chart
  that does not know it would refuse the values.
- In both network policy flavors agent-manager's egress policy opens each
  host's port. cilium: to the host alone, by name or, for an address, as a
  single-address block. kubernetes: an address the same way; a name cannot be
  selected, so its port opens to the destinations 443 opens to
  (agentManager.networkPolicy.egress.cidrs added).
- No Secret renders: the operator creates it, and only its name is configured.

The admission of the Secret's name in an agent's HelmRelease is asserted by
verify-platform-helmreleases.py.

Usage: verify-skills-git-hosts.py <meta chart dir> <connectivity chart dir>
Deliberately stdlib-only: the CI image has no PyYAML. HELM selects the binary.
"""

import json
import os
import re
import subprocess
import sys

HELM = os.environ.get("HELM", "helm")
META, CONNECTIVITY = sys.argv[1:3]
EGRESS = "agent-platform-connectivity-agent-manager-egress"
KINDS = {"cilium": "CiliumNetworkPolicy", "kubernetes": "NetworkPolicy"}
META_FLAGS = ["-f", f"{META}/ci/ci-values.yaml", "--set", "components.skill-manager.enabled=true",
              "--set", "global.domain=ci.example.com"]
FLAGS = [
    "--set", "global.domain=ci.example.com",
    "--set", "global.identity.issuerUrl=https://dex.ci.example.com",
    "--set", "global.identity.clientId=platform",
    "--set", "global.identity.existingSecret=platform-oauth",
    "--set", "ingress.parentRefs[0].name=x",
    "--set", "components.kagent.enabled=true",
    "--set", "components.agent-manager.enabled=true",
    "--set", "kagent.harness.snapshotLocation=s3://ci-agent-snapshots/agents",
    "--set", "kagent.database.postgres.urlFile=/etc/kagent-db/uri",
]
GITLAB, ADDRESS = "https://gitlab.example.com", "https://192.0.2.7:9443"


def fail(msg: str) -> None:
    sys.exit(f"FAIL: {msg}")


def ok(msg: str) -> None:
    print(f"ok: {msg}")


def helm(chart: str, *flags: str, refused: str = "") -> str:
    r = subprocess.run([HELM, "template", "t", chart, "--namespace", "agent-platform", *flags], capture_output=True, text=True)
    if refused:
        if r.returncode == 0 or refused not in r.stderr:
            fail(f"{chart}: the render does not fail with {refused!r}:\n{r.stderr}")
        return ""
    if r.returncode != 0:
        fail(f"{chart} {' '.join(flags)} failed\n{r.stderr}")
    return r.stdout


def docs(out: str, kind: str) -> dict:
    """The documents of a kind, by name."""
    found = {}
    for doc in re.split(r"^---\n", out, flags=re.M):
        if re.search(rf"^kind: {kind}$", doc, re.M):
            found[re.search(r"^  name: (\S+)", doc, re.M).group(1)] = doc
    return found


def clone(*hosts: dict) -> list:
    return ["--set-json", f"agent-manager.skills.gitHosts={json.dumps(list(hosts))}"]


def read(*hosts: dict) -> list:
    return ["--set-json", f"skill-manager.gitHosts={json.dumps(list(hosts))}"]


def block(doc: str) -> str:
    """The gitHosts list below skills: of a release's values, empty without."""
    m = re.search(r"^( +)skills:\n((?:\1 +.*\n)+)", doc, re.M)
    m = m and re.search(r"^( +)gitHosts:\n((?:\1(?: +|- ).*\n)+)", m.group(2), re.M)
    return m.group(2) if m else ""


CA = {"name": "gitlab-ca", "key": "ca.crt"}
OWN_CA = {"name": "own-ca", "key": "root.pem"}
SECRET = "gitlab-clone"

# The meta chart.
release = lambda *f: docs(helm(META, *META_FLAGS, *f), "HelmRelease")  # noqa: E731
releases = release(*read({"name": "gitlab", "type": "gitlab", "url": GITLAB, "caSecretRef": CA}),
                   *clone({"url": "https://GitLab.example.com/", "cloneSecretName": SECRET}))
for name in ("agent-manager", "agent-platform-connectivity"):
    if f"cloneSecretName: {SECRET}" not in block(releases[name]):
        fail(f"the {name} release lacks skills.gitHosts")
got = block(releases["agent-manager"])
if "name: gitlab-ca" not in got or "key: ca.crt" not in got:
    fail(f"agent-manager does not take the skill-manager's caSecretRef:\n{got}")
ok("agent-manager and the connectivity chart get the host, with the skill-manager's CA")
got = block(release(*read({"name": "gitlab", "type": "gitlab", "url": GITLAB, "caSecretRef": CA}),
                    *clone({"url": GITLAB, "cloneSecretName": SECRET, "caSecretRef": OWN_CA}))["agent-manager"])
if "name: own-ca" not in got or "gitlab-ca" in got:
    fail(f"agent-manager's own caSecretRef does not win:\n{got}")
ok("agent-manager's own caSecretRef wins")
for flags in ([], read({"name": "gitlab", "type": "gitlab", "url": GITLAB})):
    if block(release(*flags)["agent-manager"]):
        fail("agent-manager gets skills.gitHosts without a clone Secret")
ok("without a clone Secret agent-manager gets no skills.gitHosts")
helm(META, *META_FLAGS, *clone({"url": GITLAB, "cloneSecretName": SECRET}), refused="is no host of skill-manager.gitHosts")
helm(META, *META_FLAGS, *read({"name": "gitlab", "type": "gitlab", "url": f"{GITLAB}:8443"}),
     *clone({"url": GITLAB, "cloneSecretName": SECRET}), refused="is no host of skill-manager.gitHosts")
ok("a host the skill-manager does not read is refused")
helm(META, *META_FLAGS, "--set", "components.skill-manager.enabled=false", *clone({"url": GITLAB, "cloneSecretName": SECRET}),
     refused="agent-manager.skills.gitHosts needs the skill-manager")
ok("a clone Secret without the skill-manager is refused")
MOVED = [*META_FLAGS, "--set", "components.skill-manager.targetNamespace=skills",
         *read({"name": "gitlab", "type": "gitlab", "url": GITLAB, "caSecretRef": CA})]
helm(META, *MOVED, *clone({"url": GITLAB, "cloneSecretName": SECRET}), refused="set caSecretRef to a copy there")
helm(META, *MOVED, *clone({"url": GITLAB, "cloneSecretName": SECRET, "caSecretRef": OWN_CA}))
ok("a CA Secret of another namespace is refused, a copy named in caSecretRef is taken")

# agent-manager's egress.
HOSTS = clone({"url": GITLAB, "cloneSecretName": SECRET}, {"url": "https://git.example.org:9443", "cloneSecretName": "b"},
              {"url": ADDRESS, "cloneSecretName": "c"})
CIDRS = ["--set", "agentManager.networkPolicy.egress.cidrs[0]=198.51.100.0/24"]


def rules(flavor: str, *flags: str) -> set:
    """The egress rules as (destinations, ports): names and blocks, a rule on
    every public address as `world`."""
    doc = docs(helm(CONNECTIVITY, *FLAGS, "--set", f"networkPolicy.flavor={flavor}", *flags), KINDS[flavor])[EGRESS]
    out = set()
    for rule in re.split(r"^    - ", doc.split("\n  egress:\n", 1)[1], flags=re.M)[1:]:
        to = set(re.findall(r'match(?:Name|Pattern): [\'"]?([^\'"\s]+)', rule))
        if rule.startswith("toCIDR:"):
            to |= set(re.findall(r'^ +- "?([0-9a-f:.]+/\d+)"?$', rule, re.M))
        to |= {"world" if c == "0.0.0.0/0" else c for c in re.findall(r'cidr: "?([0-9a-f:.]+/\d+)', rule)}
        if to:
            out.add((frozenset(to), frozenset(re.findall(r'port: "?(\d+)', rule))))
    return out


def expect(what: str, flavor: str, want: list, *flags: str) -> None:
    before = rules(flavor, *(f for f in flags if f not in HOSTS))
    added = rules(flavor, *flags) - before
    want = {(frozenset(to), frozenset([port])) for port, *to in want} - before
    if added != want:
        fail(f"{what}, {flavor}: adds {[tuple(map(sorted, r)) for r in added]}, want {[tuple(map(sorted, r)) for r in want]}")
    ok(f"{what}, {flavor}")


expect("each host on its own port", "cilium",
       [("443", "gitlab.example.com"), ("9443", "git.example.org"), ("9443", "192.0.2.7/32")], *HOSTS)
expect("each host on its own port", "kubernetes", [("443", "world"), ("9443", "world"), ("9443", "192.0.2.7/32")], *HOSTS)
expect("each host on its own port, with cidrs", "kubernetes",
       [("443", "world", "198.51.100.0/24"), ("9443", "world", "198.51.100.0/24"), ("9443", "192.0.2.7/32")], *HOSTS, *CIDRS)
if SECRET in docs(helm(CONNECTIVITY, *FLAGS, *HOSTS), "Secret"):
    fail("the chart renders the clone Secret")
ok("the chart renders no clone Secret")
