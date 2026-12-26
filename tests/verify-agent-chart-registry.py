#!/usr/bin/env python3
"""Assert that an installation can serve the agent chart from a private registry.

agent-manager.agentChart.ociUrl may name a registry on a port of its own, on an
IP address, with a private CA and with credentials
(agent-manager.agentChart.registryConfig, agent-manager 5.0.0 or later).

- In both network policy flavors, agent-manager's egress policy and the migrate
  run's open the registry's port. cilium: to the registry alone, by name or,
  for an address (which no FQDN selector matches), as a single-address block.
  kubernetes: an address the same way; a name cannot be selected, so its port
  opens to the destinations 443 opens to (agentManager.networkPolicy.egress.cidrs
  when set).
- Every CronJob of the migrate run mounts the Secrets registryConfig names and
  passes their paths in the variables agent-manager reads. Each is mounted alone
  too. The names are all that renders: the chart holds no Secret of that name.
- Without registryConfig and without a port nothing changes: a URL that spells
  out :443 and empty Secret names render what the defaults render.
- The meta chart passes registryConfig to the agent-manager and the connectivity
  release when it is set and to neither when it is not: agent-manager 4.x
  refuses the key.

Usage: verify-agent-chart-registry.py <meta chart dir> <connectivity chart dir>
Deliberately stdlib-only: the CI image has no PyYAML. HELM selects the binary.
"""

import os
import re
import subprocess
import sys

HELM = os.environ.get("HELM", "helm")
META, CONNECTIVITY = sys.argv[1:3]
MIGRATE = "agent-platform-connectivity-agent-manager-migrate"
AGENT_MANAGER = "agent-platform-connectivity-agent-manager-egress"
KINDS = {"cilium": "CiliumNetworkPolicy", "kubernetes": "NetworkPolicy"}
IDENTITY = [
    "--set", "global.domain=ci.example.com",
    "--set", "global.identity.issuerUrl=https://dex.ci.example.com",
    "--set", "global.identity.clientId=platform",
    "--set", "global.identity.existingSecret=platform-oauth",
]
FLAGS = [
    *IDENTITY,
    "--set", "ingress.parentRefs[0].name=x",
    "--set", "components.kagent.enabled=true",
    "--set", "components.agent-manager.enabled=true",
    "--set", "kagent.harness.snapshotLocation=s3://ci-agent-snapshots/agents",
    "--set", "kagent.database.postgres.urlFile=/etc/kagent-db/uri",
    # Every run that reads the chart: the preflight and the connector move's two.
    "--set", "agentManager.migration.preflightSemver=>=3.0.0 <4.0.0",
    "--set", "agentManager.migration.connectorMove.movedConnectors[0]=example",
]
CRONJOBS = 4
CONFIG = "agent-manager.agentChart.registryConfig"
SECRET = ["--set", f"{CONFIG}.secretName=chart-pull"]
CA = ["--set", f"{CONFIG}.caSecretName=chart-ca"]
MOUNTS = {
    "chart-pull": ("AGENT_CHART_REGISTRY_CONFIG", "agent-chart-registry", ".dockerconfigjson", "config.json"),
    "chart-ca": ("AGENT_CHART_REGISTRY_CA_FILE", "agent-chart-registry-ca", "ca.crt", "ca.crt"),
}


def fail(msg: str) -> None:
    sys.exit(f"FAIL: {msg}")


def ok(msg: str) -> None:
    print(f"ok: {msg}")


def helm(chart: str, *flags: str, refused: bool = False) -> str:
    r = subprocess.run([HELM, "template", "t", chart, *flags], capture_output=True, text=True)
    if (r.returncode != 0) != refused:
        fail(f"{chart} {' '.join(flags)} {'rendered' if refused else 'failed'}\n{r.stderr}")
    return r.stderr if refused else r.stdout


def url(registry: str) -> list:
    return ["--set", f"agent-manager.agentChart.ociUrl=oci://{registry}/charts/agent"]


def docs(out: str, kind: str) -> dict:
    """The documents of a kind, by name."""
    found = {}
    for doc in re.split(r"^---\n", out, flags=re.M):
        if re.search(rf"^kind: {kind}$", doc, re.M):
            found[re.search(r"^  name: (\S+)", doc, re.M).group(1)] = doc
    return found


def rules(doc: str) -> set:
    """The egress rules of a policy as (destinations, ports): the names and
    blocks each selects, a rule on every public address as `world`."""
    out = set()
    for rule in re.split(r"^    - ", doc.split("\n  egress:\n", 1)[1], flags=re.M)[1:]:
        to = set(re.findall(r'match(?:Name|Pattern): [\'"]?([^\'"\s]+)', rule))
        if rule.startswith("toCIDR:"):
            to |= set(re.findall(r'^ +- "?([0-9a-f:.]+/\d+)"?$', rule, re.M))
        to |= {"world" if c == "0.0.0.0/0" else c for c in re.findall(r'cidr: "?([0-9a-f:.]+/\d+)', rule)}
        if to:
            out.add((frozenset(to), frozenset(re.findall(r'port: "?(\d+)', rule))))
    return out


def policies(flavor: str, *flags: str) -> dict:
    found = docs(helm(CONNECTIVITY, *FLAGS, "--set", f"networkPolicy.flavor={flavor}", *flags), KINDS[flavor])
    return {name: rules(found[name]) for name in (AGENT_MANAGER, MIGRATE)}


def rule(ports: str, *to: str) -> tuple:
    return frozenset(to), frozenset(ports.split())


def expect(what: str, flavor: str, want: list, *flags: str, lacks: tuple = ()) -> None:
    for name, got in policies(flavor, *flags).items():
        for r in want:
            if r not in got:
                fail(f"{what}, {flavor}: {name} lacks {tuple(map(sorted, r))}; it has {[tuple(map(sorted, g)) for g in got]}")
        # The registry's port opens to nothing but the wanted rules.
        for r in got - set(want):
            if r[1] & set(lacks):
                fail(f"{what}, {flavor}: {name} also opens {sorted(r[1])} to {sorted(r[0])}")
    ok(f"{what}, {flavor}")


BLOB, GITHUB = "*.blob.core.windows.net", "api.github.com"
CIDRS = ["--set", "agentManager.networkPolicy.egress.cidrs[0]=198.51.100.0/24"]
NO_NAMES = ["--set", "agentManager.networkPolicy.egress.fqdns=null"]

expect("the default registry", "cilium", [rule("443", "gsoci.azurecr.io", BLOB, GITHUB)])
expect("the default registry", "kubernetes", [rule("443", "world")])

expect("a registry with a port", "cilium", [rule("5000", "registry.example.com"), rule("443", BLOB, GITHUB)], *url("registry.example.com:5000"), lacks=("5000",))
expect("a registry with a port and cidrs", "cilium", [rule("5000", "registry.example.com"), rule("443", "198.51.100.0/24")], *url("registry.example.com:5000"), *CIDRS, lacks=("5000",))
expect("a registry with a port and no other name", "cilium", [rule("5000", "registry.example.com")], *url("registry.example.com:5000"), *NO_NAMES, lacks=("5000",))
expect("a registry with a port", "kubernetes", [rule("443 5000", "world")], *url("registry.example.com:5000"), lacks=("5000",))
expect("a registry with a port and cidrs", "kubernetes", [rule("443 5000", "198.51.100.0/24")], *url("registry.example.com:5000"), *CIDRS, lacks=("5000",))

for registry, block, port in (("10.0.0.1:5000", "10.0.0.1/32", "5000"), ("10.0.0.1", "10.0.0.1/32", "443"), ("[fd00::1]:5000", "fd00::1/128", "5000")):
    lacks = (port,) if port != "443" else ()
    expect(f"a registry on {registry}", "cilium", [rule(port, block), rule("443", BLOB, GITHUB)], *url(registry), lacks=lacks)
    expect(f"a registry on {registry}", "kubernetes", [rule(port, block), rule("443", "world")], *url(registry), lacks=lacks)

if "is not oci://" not in helm(CONNECTIVITY, *FLAGS, "--set", "agent-manager.agentChart.ociUrl=registry.example.com/charts/agent", refused=True):
    fail("an ociUrl without oci:// failed for the wrong reason")
ok("an ociUrl that names no registry is refused")


def runs(*flags: str) -> dict:
    found = docs(helm(CONNECTIVITY, *FLAGS, *flags), "CronJob")
    found = {n: d for n, d in found.items() if "name: AGENT_CHART_OCI_URL" in d}
    if len(found) != CRONJOBS:
        fail(f"{len(found)} CronJobs read the agent chart, want {CRONJOBS}: {sorted(found)}")
    return found


for flags, secrets in ((SECRET, ["chart-pull"]), (CA, ["chart-ca"]), ([*SECRET, *CA], ["chart-pull", "chart-ca"])):
    for name, doc in runs(*url("registry.example.com:5000"), *flags).items():
        for secret, (env, volume, key, file) in MOUNTS.items():
            path = f"/etc/agent-manager/{volume}"
            want = (
                rf"- name: {env}\n +value: {re.escape(path)}/{re.escape(file)}\n",
                rf"- name: {volume}\n +mountPath: {re.escape(path)}\n +readOnly: true\n",
                rf"- name: {volume}\n +secret:\n +secretName: {secret}\n +optional: true\n +items:\n +- key: {re.escape(key)}\n +path: {re.escape(file)}\n",
            )
            for pattern in want:
                if bool(re.search(pattern, doc)) != (secret in secrets):
                    fail(f"{name} with {secrets}: {pattern!r} {'is missing' if secret in secrets else 'renders'}")
    ok(f"every run mounts {' and '.join(secrets)} and nothing else")
rendered = docs(helm(CONNECTIVITY, *FLAGS, *SECRET, *CA), "Secret")
if set(MOUNTS) & set(rendered):
    fail(f"the chart renders the registry's Secrets: {sorted(set(MOUNTS) & set(rendered))}")
ok("the chart renders no Secret of those names")

for flavor, kind in KINDS.items():
    f = ["--set", f"networkPolicy.flavor={flavor}"]
    base = helm(CONNECTIVITY, *FLAGS, *f)
    empty = helm(CONNECTIVITY, *FLAGS, *f, "--set", f"{CONFIG}.secretName=", "--set", f"{CONFIG}.caSecretName=")
    explicit = helm(CONNECTIVITY, *FLAGS, *f, "--set", "agent-manager.agentChart.ociUrl=oci://gsoci.azurecr.io:443/charts/giantswarm/agent")
    for name in (AGENT_MANAGER, MIGRATE):
        if docs(base, kind)[name] != docs(explicit, kind)[name]:
            fail(f"{name} differs, {flavor}: :443 in the URL changes the policy")
    if docs(base, "CronJob") != docs(empty, "CronJob") or "agent-chart-registry" in base:
        fail(f"empty Secret names change a run, {flavor}")
ok("empty Secret names and an explicit :443 change nothing")

META_FLAGS = ["-f", f"{META}/ci/ci-values.yaml", "--set", "components.kagent.enabled=true", "--set", "components.agent-manager.enabled=true"]
RELEASES = ("agent-manager", "agent-platform-connectivity")
for flags, want in (([], False), ([*SECRET, *CA], True)):
    releases = docs(helm(META, *META_FLAGS, *flags), "HelmRelease")
    for name in RELEASES:
        block = re.search(r"^( +)registryConfig:\n(?:\1 +.*\n)+", releases[name].split("agentChart:", 1)[1].split("ociUrl:", 1)[1].split("semver:", 1)[0], re.M)
        if bool(block) != want or (block and not all(s in block.group(0) for s in ("secretName: chart-pull", "caSecretName: chart-ca"))):
            fail(f"the {name} release {'lacks' if want else 'carries'} agentChart.registryConfig")
ok("the meta chart passes registryConfig to agent-manager and the connectivity chart when it is set, and only then")
