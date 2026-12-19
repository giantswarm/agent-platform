#!/usr/bin/env python3
"""Assert muster's actor bearer follows Substrate, not the workspaces switch (giantswarm/giantswarm#38993).

With kagent on (Substrate follows it), muster's OAuth server on and workspaces
off, every Session agent-manager starts is bound, so its MCP calls reach muster
with its Actor's JWT instead of the person's forwarded token:

- the muster release's credentialProvider is on with actorBearer on and
  Substrate's issuer, and releases nothing (no releasable, no gitUsers);
- the agent-manager release gets muster.actorBearer: true;
- the kagent release lists no actor-JWT provider: on the 2.0 line the muster
  RemoteMCPServer names its audience (spec.actorJwt), which agent-manager
  composes from muster.resourceIdentifier (the default agent's release gets the
  same value): muster's actorBearer audience, else
  its oauth.server.baseUrl, only from agent-manager's and the agent chart's
  floors (agent-platform.agentManager.musterResourceIdentifierFloor, compared
  with its prerelease, a branch build's floor deriving nothing;
  agent-platform.agentChart.musterActorJwtFloor), an own value standing. The connectivity release gets the same audience as
  agent-manager.muster.resourceIdentifier, and its migrate run passes it as
  AGENT_MANAGER_MUSTER_RESOURCE_IDENTIFIER, so existing agents get it too.

An own muster.muster.credentialProvider.actorBearer.enabled: false (passed to
muster as written), muster's OAuth server off or kagent off derive neither.

Usage: verify-actor-bearer.py <meta chart dir>
Deliberately stdlib-only: the CI image has no PyYAML. HELM selects the binary.
"""

import os
import re
import subprocess
import sys

HELM = os.environ.get("HELM", "helm")
CONNECTIVITY = "agent-platform-connectivity"
CONNECTIVITY_DIR = os.environ.get("CONNECTIVITY_DIR", "helm/agent-platform-connectivity")
MIGRATION_ON = os.environ.get("MIGRATION_ON", "").split()
AUDIENCE = "https://muster.ci.example.com"
ISSUER = "https://idp.ate-system.svc"
BASE = [
    "--set", "global.identity.issuerUrl=https://dex.ci.example.com",
    "--set", "kagent.controller.auth.audiences[0]=agent-platform",
    "--set", "components.kagent.enabled=true",
    "--set", "components.agent-manager.enabled=true",
    "--set", "kagent.harness.snapshotLocation=s3://ci-agent-snapshots/agents",
    "--set", "kagent.database.postgres.readWriteConnectionStringSecretRef.name=kagent-db", "--set", "substrate.postgres.readWriteConnectionStringSecretRef.name=substrate-db",
    "--set", f"muster.muster.oauth.server.baseUrl={AUDIENCE}",
]


def fail(msg: str) -> None:
    sys.exit(f"FAIL: {msg}")


def ok(msg: str) -> None:
    print(f"ok: {msg}")


def releases(chart: str, *flags: str) -> dict:
    """The HelmRelease documents of the render, by metadata.name."""
    r = subprocess.run([HELM, "template", "t", chart, *BASE, *flags], capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"the render with {' '.join(flags) or 'the base flags'} failed\n{r.stderr}")
    out = {}
    for doc in r.stdout.split("\n---\n"):
        name = re.search(r"^  name: (\S+)", doc, re.M)
        if "\nkind: HelmRelease\n" in doc and name:
            out[name.group(1)] = doc
    for want in ("muster", "agent-manager", "kagent", CONNECTIVITY):
        if want not in out:
            fail(f"no HelmRelease {want} in the render with {' '.join(flags) or 'the base flags'}")
    return out


def block(doc: str, key: str) -> str:
    """The lines of the first mapping `key:` in doc and everything indented below it."""
    lines = doc.splitlines()
    for i, line in enumerate(lines):
        if line.strip() == f"{key}:":
            indent = len(line) - len(line.lstrip())
            body = [line]
            for nxt in lines[i + 1:]:
                if nxt.strip() and len(nxt) - len(nxt.lstrip()) <= indent:
                    break
                body.append(nxt)
            return "\n".join(body)
    return ""


def assert_bound(rels: dict) -> None:
    provider = block(rels["muster"], "credentialProvider")
    if not provider:
        fail(f"workspaces off: the muster release has no credentialProvider\n{rels['muster']}")
    bearer = block(provider, "actorBearer")
    if not re.search(r"^\s+enabled: true$", provider, re.M) or "enabled: true" not in bearer or f"issuer: {ISSUER}" not in bearer:
        fail(f"workspaces off: muster's credentialProvider is not on with actorBearer on and issuer {ISSUER}\n{provider}")
    for key in ("releasable", "gitUsers"):
        if block(provider, key):
            fail(f"workspaces off: muster's credentialProvider carries {key}, it must release nothing\n{provider}")
    if not re.search(r"^\s+actorBearer: true$", block(rels["agent-manager"], "muster"), re.M):
        fail(f"workspaces off: the agent-manager release lacks muster.actorBearer: true\n{rels['agent-manager']}")
    if block(rels["kagent"], "actorJWTProviders"):
        fail(f"workspaces off: the kagent release lists actor-JWT providers, which the 2.0 controller does not read\n{rels['kagent']}")


def assert_unbound(rels: dict, why: str) -> None:
    provider = block(rels["muster"], "credentialProvider")
    if "enabled: true" in provider or "gatewayIdentity:" in provider:
        fail(f"{why}: the muster release still derives a credentialProvider\n{provider}")
    if re.search(r"^\s+actorBearer: true$", rels["agent-manager"], re.M):
        fail(f"{why}: the agent-manager release still has muster.actorBearer: true")
    if block(rels["kagent"], "actorJWTProviders"):
        fail(f"{why}: the kagent release still lists actor-JWT providers")


def audience(rels: dict) -> str:
    m = re.search(r"^\s+resourceIdentifier: (\S+)$", block(rels["agent-manager"], "muster"), re.M)
    return m.group(1) if m else ""


def default_agent_audience(rels: dict) -> str:
    """muster.actorJwt.audiences of the default agent's release (one entry)."""
    if "default-agent" not in rels:
        fail("no HelmRelease default-agent in the render")
    m = re.search(r"^\s+audiences:\n\s+- (\S+)$", block(block(rels["default-agent"], "muster"), "actorJwt"), re.M)
    return m.group(1) if m else ""


def connectivity_audience(rels: dict) -> str:
    m = re.search(r"^\s+resourceIdentifier: (\S+)$", block(block(rels[CONNECTIVITY], "agent-manager"), "muster"), re.M)
    return m.group(1) if m else ""


def migrate_audience(*flags: str) -> str:
    """AGENT_MANAGER_MUSTER_RESOURCE_IDENTIFIER of the connectivity chart's migrate run."""
    r = subprocess.run([HELM, "template", "t", CONNECTIVITY_DIR, *MIGRATION_ON, *flags], capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"the connectivity render with {' '.join(flags) or 'the migration on'} failed\n{r.stderr}")
    m = re.search(r"- name: AGENT_MANAGER_MUSTER_RESOURCE_IDENTIFIER\n\s+value: \"?([^\"\n]+)\"?$", r.stdout, re.M)
    return m.group(1) if m else ""


def assert_migrate_audience() -> None:
    if "kind: CronJob" not in subprocess.run([HELM, "template", "t", CONNECTIVITY_DIR, *MIGRATION_ON], capture_output=True, text=True).stdout:
        fail("MIGRATION_ON renders no migrate CronJob in the connectivity chart")
    if migrate_audience():
        fail("without agent-manager.muster.resourceIdentifier the migrate run still gets AGENT_MANAGER_MUSTER_RESOURCE_IDENTIFIER")
    ok("no audience: the migrate run gets no AGENT_MANAGER_MUSTER_RESOURCE_IDENTIFIER")
    got = migrate_audience("--set", f"agent-manager.muster.resourceIdentifier={AUDIENCE}")
    if got != AUDIENCE:
        fail(f"the migrate run's AGENT_MANAGER_MUSTER_RESOURCE_IDENTIFIER is {got or 'unset'}, want {AUDIENCE}")
    ok("the migrate run passes agent-manager.muster.resourceIdentifier as AGENT_MANAGER_MUSTER_RESOURCE_IDENTIFIER")


def assert_audience(chart: str) -> None:
    rels = releases(chart)
    got = audience(rels)
    if got != AUDIENCE:
        fail(f"at the floors agent-manager's muster.resourceIdentifier is {got or 'unset'}, want muster's oauth.server.baseUrl {AUDIENCE}")
    ok("at the floors agent-manager composes muster's oauth.server.baseUrl as the Actor's JWT audience")
    got = connectivity_audience(rels)
    if got != AUDIENCE:
        fail(f"at the floors the connectivity release's agent-manager.muster.resourceIdentifier is {got or 'unset'}, want {AUDIENCE}")
    ok("at the floors the connectivity release gets the same audience for the migrate run")
    got = default_agent_audience(rels)
    if got != AUDIENCE:
        fail(f"at the floors the default agent's muster.actorJwt.audiences is {got or 'unset'}, want {AUDIENCE}")
    ok("at the floors the default agent asks for its Actor's JWT with the same audience")
    own = "https://muster-audience.ci.example.com"
    got = audience(releases(chart, "--set", f"muster.muster.credentialProvider.actorBearer.audience={own}"))
    if got != own:
        fail(f"with an own actorBearer.audience agent-manager's muster.resourceIdentifier is {got or 'unset'}, want {own}")
    ok("an own muster.muster.credentialProvider.actorBearer.audience is the audience agent-manager composes")
    got = audience(releases(chart, "--set", f"agent-manager.muster.resourceIdentifier={own}"))
    if got != own:
        fail(f"an own agent-manager.muster.resourceIdentifier did not stand: {got or 'unset'}")
    ok("an own agent-manager.muster.resourceIdentifier stands")
    got = default_agent_audience(releases(chart, "--set", f"agent-manager.muster.resourceIdentifier={own}"))
    if got != own:
        fail(f"with an own agent-manager.muster.resourceIdentifier the default agent's audience is {got or 'unset'}, want {own}")
    ok("an own agent-manager.muster.resourceIdentifier is the default agent's audience too")
    off = releases(chart, "--set", "muster.muster.credentialProvider.actorBearer.enabled=false")
    if audience(off) or default_agent_audience(off):
        fail("with the actor bearer off agent-manager or the default agent still gets an audience")
    ok("the actor bearer off: no muster.resourceIdentifier")
    if audience(releases(chart, "--set", "agent-manager.agentChart.semver=>=2.5.0 <3.0.0")):
        fail("an agent chart range below the chart floor still gets muster.resourceIdentifier")
    ok("an agent chart range below the chart floor: no muster.resourceIdentifier")
    for floor, why in ((">=5.0.0-rc.52 <6.0.0-0", "an earlier release candidate"), (">=5.0.0-r0a1b2c3t20261218000000h0a1b2c3 <6.0.0-0", "a branch build")):
        if audience(releases(chart, "--set", f"components.agent-manager.versionRange={floor}")):
            fail(f"an agent-manager floor at {why} ({floor}) still gets muster.resourceIdentifier")
        ok(f"an agent-manager floor at {why}: no muster.resourceIdentifier")


def main() -> int:
    chart = sys.argv[1]
    assert_audience(chart)
    assert_migrate_audience()
    assert_bound(releases(chart))
    ok("workspaces off, Substrate on: muster serves the actor bearer and releases nothing, agent-manager binds, kagent lists no actor-JWT provider")
    assert_unbound(releases(chart, "--set", "muster.muster.credentialProvider.actorBearer.enabled=false"), "an own actorBearer.enabled false")
    ok("an own muster.muster.credentialProvider.actorBearer.enabled false turns the three off")
    assert_unbound(releases(chart, "--set", "muster.muster.oauth.server.enabled=false"), "muster's OAuth server off")
    ok("muster's OAuth server off renders none of the three")
    r = subprocess.run([HELM, "template", "t", chart], capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"the default render failed\n{r.stderr}")
    for doc in r.stdout.split("\n---\n"):
        name = re.search(r"^  name: (\S+)", doc, re.M)
        if "\nkind: HelmRelease\n" in doc and name and name.group(1) in ("muster", "agent-manager"):
            if "gatewayIdentity:" in doc or re.search(r"^\s+actorBearer: true$", doc, re.M):
                fail(f"kagent off (the default): the {name.group(1)} release derives a credentialProvider or actorBearer")
    ok("kagent off (the default): muster and agent-manager derive no credentialProvider, no actorBearer")
    return 0


if __name__ == "__main__":
    sys.exit(main())
