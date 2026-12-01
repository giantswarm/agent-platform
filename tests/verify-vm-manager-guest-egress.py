"""Assert the vm-manager guests' egress (giantswarm/vm-manager#155, the audit's guest egress finding).

The guests' traffic is userspace NAT out of the vm-manager pod, so the pod's
egress policy is theirs. In both flavours the vm-manager egress policy admits
the guests every public address on every port and never the cluster's
networks, link-local or Azure's WireServer:

- one 0.0.0.0/0 block without a port list, whose except holds 10.0.0.0/8,
  172.16.0.0/12, 192.168.0.0/16, 100.64.0.0/10, 169.254.0.0/16 and
  168.63.129.16/32 whatever the values say, plus
  vmManager.networkPolicy.guestEgress.excludedCIDRs;
- vmManager.networkPolicy.guestEgress.privateCIDRs as blocks of their own; the
  render refuses one outside the private ranges or overlapping link-local or
  the WireServer;
- the removed cidrs/except pair, which could admit every destination, fails the
  render;
- the meta chart forwards no networkPolicy.enabled to the vm-manager chart,
  whose policy is always on and has no such key.

Usage: verify-vm-manager-guest-egress.py <connectivity chart dir> <meta chart dir>
Deliberately stdlib-only: the CI image has no PyYAML. HELM selects the binary.
"""

import os
import re
import subprocess
import sys

HELM = os.environ.get("HELM", "helm")
POLICY = "agent-platform-connectivity-vm-manager-egress"
FIXED = ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10", "169.254.0.0/16", "168.63.129.16/32"]
FLAGS = [
    "--set", "global.gatewayApi.parentRefs[0].name=x",
    "--set", "global.domain=ci.example.com",
    "--set", "global.identity.issuerUrl=https://dex.ci.example.com",
    "--set", "global.identity.clientId=platform",
    "--set", "global.identity.existingSecret=platform-oauth",
    "--set", "components.muster.enabled=true",
    "--set", "components.vm-manager.enabled=true",
]


def fail(msg: str) -> None:
    sys.exit(f"FAIL: {msg}")


def ok(msg: str) -> None:
    print(f"ok: {msg}")


def helm(chart: str, *extra: str) -> subprocess.CompletedProcess:
    return subprocess.run([HELM, "template", "t", chart, *FLAGS, *extra], capture_output=True, text=True)


def policy(chart: str, flavor: str, *extra: str) -> str:
    r = helm(chart, "--set", f"networkPolicy.flavor={flavor}", *extra)
    if r.returncode != 0:
        fail(f"{flavor}: render failed: {r.stderr.strip()[-400:]}")
    for doc in r.stdout.split("\n---\n"):
        if re.search(rf"^  name: {POLICY}$", doc, re.M):
            return doc
    fail(f"{flavor}: no {POLICY} rendered")
    return ""


def guest_rule(doc: str) -> str:
    """The rule after the guests' comment, up to the next rule."""
    m = re.search(r"# The guests' destinations.*?\n(.*?)(?=\n    - |\Z)", doc, re.S)
    if not m:
        fail("no guests' rule")
    return m.group(1)


def main() -> None:
    conn, meta = sys.argv[1], sys.argv[2]
    for flavor in ("cilium", "kubernetes"):
        doc = policy(conn, flavor)
        rule = guest_rule(doc)
        if "port:" in rule:
            fail(f"{flavor}: the guests' rule carries a port list")
        if len(re.findall(r"cidr: \"?0\.0\.0\.0/0\"?$", doc, re.M)) != (1 if flavor == "cilium" else 2):
            # kubernetes: one more 0.0.0.0/0 on 443 for the identity provider, with its own except.
            fail(f"{flavor}: an unexpected number of 0.0.0.0/0 blocks")
        excepts = re.findall(r"^\s+- \"?([0-9./]+)\"?$", rule, re.M)
        for want in FIXED:
            if want not in excepts:
                fail(f"{flavor}: the guests' except lacks {want}: {excepts}")
        ok(f"{flavor}: the guests reach every public address, never {', '.join(FIXED)}")

        doc = policy(conn, flavor, "--set-json", 'vmManager.networkPolicy.guestEgress={"excludedCIDRs":["203.0.113.0/24"],"privateCIDRs":["10.20.30.40/32"]}')
        rule = guest_rule(doc)
        if "203.0.113.0/24" not in rule or "10.20.30.40/32" not in rule:
            fail(f"{flavor}: excludedCIDRs or privateCIDRs did not render: {rule}")
        for want in FIXED:
            if want not in rule:
                fail(f"{flavor}: excludedCIDRs replaced the fixed exceptions")
        ok(f"{flavor}: excludedCIDRs adds to the exceptions, privateCIDRs names private blocks")

    for bad, why in (("169.254.169.254/32", "link-local"), ("168.63.0.0/16", "WireServer"), ("8.8.8.0/24", "public"), ("10.0.0.0/7", "wider than a private range")):
        r = helm(conn, "--set", "networkPolicy.flavor=kubernetes", "--set-json", f'vmManager.networkPolicy.guestEgress.privateCIDRs=["{bad}"]')
        if r.returncode == 0:
            fail(f"privateCIDRs accepted {bad} ({why})")
    ok("privateCIDRs refuses link-local, the WireServer, public blocks and blocks wider than a private range")
    for key, value in (("cidrs", '["0.0.0.0/0"]'), ("except", "[]")):
        r = helm(conn, "--set", "networkPolicy.flavor=kubernetes", "--set-json", f"vmManager.networkPolicy.guestEgress.{key}={value}")
        if r.returncode == 0 or "is gone" not in r.stderr:
            fail(f"the removed guestEgress.{key} renders")
    ok("the removed cidrs/except pair fails the render")

    for chart in (conn, meta):
        values = open(os.path.join(chart, "values.yaml"), encoding="utf-8").read()
        block = re.search(r"^vm-manager:.*?(?=^\S)", values, re.S | re.M)
        if not block:
            fail(f"{chart}: no vm-manager block")
        if re.search(r"^  networkPolicy:\n    enabled:", block.group(0), re.M):
            fail(f"{chart}: the vm-manager block forwards networkPolicy.enabled, which the vm-manager chart no longer has")
    ok("no chart forwards networkPolicy.enabled to vm-manager")


if __name__ == "__main__":
    main()
