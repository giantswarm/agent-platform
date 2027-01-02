#!/usr/bin/env python3
"""Assert kagent's idle TTL is the one limit on a workspace Session's directory (giantswarm/agent-platform#1007).

kagent deletes a Session idle for kagent.config.sessions.idleTtl and the
workspace-manager removes its directory at once; a Session kagent lists keeps
its directory. Each case below pins one property:

- the kagent release carries config.sessions.idleTtl 1209600s by default, the
  14 days of inactivity after which a Session goes with its directory (the
  kagent chart's own default is 604800s), with workspaces off too; an own TTL
  reaches it, 0s included;
- the workspace-manager release carries no sessions block by default, whatever
  the TTL; an own sessions.unknownTtl, the window of a directory whose Session
  kagent does not know, reaches it, also one longer than the TTL;
- workspace-manager.sessions.cleanupAfter fails naming its replacement;
- a TTL that is not a duration in seconds (336h) fails the render naming the
  key, and the 1.x key kagent.controller.sessionIdleTTL fails naming its
  replacement.

Deliberately stdlib-only: the CI image has no PyYAML. HELM selects the binary.
"""

import os
import re
import subprocess
import sys

HELM = os.environ.get("HELM", "helm")
CI = ["--set", "components.flux.enabled=false"]
# muster's credential provider releases an instance while workspaces and Substrate are on
# (agent-platform.validateWorkspaceAuth): no provider instance to pin here, so the renders name it.
RELEASABLE = ["--set", "muster.muster.credentialProvider.releasable.github=https://github.com/apps/ci-agents"]
ON = ["--set", "workspaces.enabled=true", *RELEASABLE]


def fail(msg: str) -> None:
    sys.exit(f"FAIL: {msg}")


def ok(msg: str) -> None:
    print(f"ok: {msg}")


def helm(chart: str, flags: list, expect_fail: bool = False) -> str:
    cmd = [HELM, "template", "t", chart, "-f", f"{chart}/ci/ci-values.yaml", *CI, *flags]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if expect_fail:
        if r.returncode == 0:
            fail(f"the render passed but had to fail: {' '.join(flags)}")
        return r.stderr
    if r.returncode != 0:
        fail(f"the render failed: {' '.join(flags)}\n{r.stderr}")
    return r.stdout


def release(render: str, name: str) -> str:
    """The HelmRelease of that name, or "" when none renders."""
    for doc in render.split("\n---\n"):
        if re.search(r"^kind: HelmRelease$", doc, re.M) and re.search(rf"^  name: {re.escape(name)}$", doc, re.M):
            return doc
    return ""


def session_idle_ttl(render: str) -> str:
    doc = release(render, "kagent")
    if not doc:
        fail("no kagent HelmRelease rendered")
    m = re.search(r"^    config:\n(?:      .*\n|\s*\n)*?      sessions:\n(?:        .*\n)*?        idleTtl: \"?([^\"\n]*)\"?$", doc, re.M)
    if not m:
        fail(f"the kagent release carries no config.sessions.idleTtl:\n{doc}")
    return m.group(1)


def unknown_ttl(render: str) -> str:
    """workspace-manager's sessions.unknownTtl, "" when no sessions block is forwarded."""
    doc = release(render, "workspace-manager")
    if not doc:
        fail("no workspace-manager HelmRelease rendered")
    if not re.search(r"^    sessions:", doc, re.M):
        return ""
    m = re.search(r"^    sessions:\n      unknownTtl: \"?([^\"\n]*)\"?$", doc, re.M)
    if not m:
        fail(f"the workspace-manager release's sessions block is not unknownTtl alone:\n{doc}")
    return m.group(1)


def must_fail(chart: str, flags: list, needles: tuple, what: str) -> None:
    err = helm(chart, flags, expect_fail=True)
    for needle in needles:
        if needle not in err:
            fail(f"{what} failed for another reason (expected {needle!r}):\n{err}")
    ok(f"{what} fails naming {', '.join(needles)}")


def main(chart: str) -> None:
    ttl_key = "kagent.config.sessions.idleTtl"
    off = helm(chart, [])
    if session_idle_ttl(off) != "1209600s":
        fail(f"the kagent release's idleTtl is {session_idle_ttl(off)!r}, not 1209600s, with workspaces off")
    if release(off, "workspace-manager"):
        fail("a workspace-manager release renders with workspaces off")
    ok("kagent carries idleTtl 1209600s with workspaces off")

    for ttl in ("", "864000s", "5400s", "0s"):
        r = helm(chart, [*ON, *(["--set", f"{ttl_key}={ttl}"] if ttl else [])])
        want = ttl or "1209600s"
        if (session_idle_ttl(r), unknown_ttl(r)) != (want, ""):
            fail(f"TTL {want}: idleTtl {session_idle_ttl(r)!r}, unknownTtl {unknown_ttl(r)!r}, not {want} and none")
        ok(f"workspaces on: the TTL {want} reaches kagent and derives nothing for the workspace-manager")

    for own in ("72h", "1000h"):
        r = helm(chart, [*ON, "--set", f"workspace-manager.sessions.unknownTtl={own}"])
        if unknown_ttl(r) != own:
            fail(f"an own unknownTtl {own} became {unknown_ttl(r)!r}")
        ok(f"an own unknownTtl {own} reaches the workspace-manager")

    must_fail(chart, [*ON, "--set", "workspace-manager.sessions.cleanupAfter=72h"],
              ("workspace-manager.sessions.cleanupAfter is gone", "workspace-manager.sessions.unknownTtl"), "the 0.20 key")
    must_fail(chart, [*ON, "--set", f"{ttl_key}=336h"], (f"{ttl_key} (336h) is not a duration in seconds",), "a TTL of 336h")
    must_fail(chart, [*ON, "--set", "kagent.controller.sessionIdleTTL=336h"],
              ("kagent.controller.sessionIdleTTL is gone from the kagent chart: set kagent.config.sessions.idleTtl",), "the 1.x key")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: verify-session-retention.py <chart dir>")
    main(sys.argv[1])
