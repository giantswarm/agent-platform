#!/usr/bin/env python3
"""Assert a workspace Session's directory lives as long as its Session (giantswarm/agent-platform#1007).

kagent deletes a Session idle for kagent.config.sessions.idleTtl and the
workspace-manager removes its directory at once, so the TTL bounds every
directory whatever workspace-manager.sessions.cleanupAfter says. One value
drives both. Each case below pins one property:

- the kagent release carries config.sessions.idleTtl 1209600s by default, the
  14 days of inactivity after which a Session goes with its directory (the
  kagent chart's own default is 604800s), with workspaces off too;
- with workspaces on the workspace-manager release carries
  sessions.cleanupAfter equal to the TTL, in whole hours when the TTL is a
  multiple of an hour: 336h by default, an installation's own TTL followed
  (864000s as 240h, 5400s as 5400s);
- an own cleanupAfter shorter than or equal to the TTL stands (72h, 90m against
  5400s); a longer one fails the render naming both keys;
- a TTL of 0s never deletes a Session: it reaches kagent and derives no
  cleanupAfter (the manager refuses 0 and keeps its own default);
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


def cleanup_after(render: str) -> str:
    """workspace-manager's sessions.cleanupAfter, "" when not forwarded."""
    doc = release(render, "workspace-manager")
    if not doc:
        fail("no workspace-manager HelmRelease rendered")
    m = re.search(r"^    sessions:\n      cleanupAfter: \"?([^\"\n]*)\"?$", doc, re.M)
    return m.group(1) if m else ""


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

    on = helm(chart, ON)
    if (session_idle_ttl(on), cleanup_after(on)) != ("1209600s", "336h"):
        fail(f"workspaces on: idleTtl {session_idle_ttl(on)!r}, cleanupAfter {cleanup_after(on)!r}, not 1209600s and 336h")
    ok("workspaces on: idleTtl 1209600s and cleanupAfter 336h, one value")

    for ttl, want in (("864000s", "240h"), ("5400s", "5400s")):
        r = helm(chart, [*ON, "--set", f"{ttl_key}={ttl}"])
        if (session_idle_ttl(r), cleanup_after(r)) != (ttl, want):
            fail(f"TTL {ttl}: idleTtl {session_idle_ttl(r)!r}, cleanupAfter {cleanup_after(r)!r}")
        ok(f"an own TTL {ttl} reaches kagent and is the cleanupAfter {want}")

    for ttl, own in (("2592000s", "72h"), ("5400s", "90m")):
        r = helm(chart, [*ON, "--set", f"{ttl_key}={ttl}", "--set", f"workspace-manager.sessions.cleanupAfter={own}"])
        if cleanup_after(r) != own:
            fail(f"an own cleanupAfter {own} under TTL {ttl} became {cleanup_after(r)!r}")
        ok(f"an own cleanupAfter {own}, not longer than the TTL {ttl}, stands")

    for ttl, own in (("2592000s", "1000h"), ("5400s", "91m")):
        must_fail(chart, [*ON, "--set", f"{ttl_key}={ttl}", "--set", f"workspace-manager.sessions.cleanupAfter={own}"],
                  (f"workspace-manager.sessions.cleanupAfter ({own}) is longer than {ttl_key} ({ttl})",),
                  f"an own cleanupAfter {own} over the TTL {ttl}")

    zero = helm(chart, [*ON, "--set", f"{ttl_key}=0s"])
    if (session_idle_ttl(zero), cleanup_after(zero)) != ("0s", ""):
        fail(f"TTL 0s: idleTtl {session_idle_ttl(zero)!r}, cleanupAfter {cleanup_after(zero)!r}, not 0s and none")
    ok("a TTL of 0s reaches kagent and derives no cleanupAfter")

    must_fail(chart, [*ON, "--set", f"{ttl_key}=336h"], (f"{ttl_key} (336h) is not a duration in seconds",), "a TTL of 336h")
    must_fail(chart, [*ON, "--set", "kagent.controller.sessionIdleTTL=336h"],
              ("kagent.controller.sessionIdleTTL is gone from the kagent chart: set kagent.config.sessions.idleTtl",), "the 1.x key")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: verify-session-retention.py <chart dir>")
    main(sys.argv[1])
