#!/usr/bin/env python3
"""Assert the platform Valkey's own ACL users for klaus-gateway, the bundled mcp-kubernetes,
muster and credential-api (giantswarm/agent-platform#1452).

An installation declares valkey.valkey.auth.aclUsers.<client> with its passwordKey, the key of
its password in the Valkey's users Secret. The chart then:

- declares the user's permissions on the Valkey: klaus-gateway's keys under the base of its
  routing prefix (klaus-gateway:route: without route:, where its reviews, dedup, elicitation,
  idempotency and lock keys sit next to the routes) and the commands its store and the Slack
  locks send; mcp-kubernetes's keys under its OAuth store's prefix and mcp-oauth's Valkey
  storage commands; no channels for either;
- has the client log in as that user from the same Secret, an own value standing;
- leaves both on the default user while nothing is declared;
- gives muster its key prefix, its one channel (<prefix>approval:{a}:completed) and the commands
  muster's installation guide lists;
- keeps mcp-kubernetes below 1.18.0 and muster below 5.80.0-rc.8, the first of each that logs
  in as a named user, on the default user;
- denies everything to a declared user no client logs in as (below that version, or its component
  off), so the Valkey chart, which refuses a user without permissions, still renders;
- gives credential-api's user its key prefix and its session store's commands;
- owns every such user's permissions, an installation's own value replaced;
- refuses a klaus-gateway routing prefix that does not end in route:.

Deliberately stdlib-only: the CI image has no PyYAML. HELM selects the binary.
"""

import os
import re
import subprocess
import sys

HELM = os.environ.get("HELM", "helm")
CI = ["--set", "components.flux.enabled=false"]
IDENTITY = [
    "--set", "global.domain=ci.example.com",
    "--set", "global.identity.issuerUrl=https://dex.ci.example.com",
    "--set", "global.identity.clientId=platform",
    "--set", "global.identity.existingSecret=platform-oauth",
]
GATEWAY = ["--set", "components.klaus-gateway.enabled=true", "--set", "klausGateway.routing.store=valkey"]
KUBERNETES = [
    "--set", "components.mcp-kubernetes.enabled=true",
    "--set-string", "components.mcp-kubernetes.versionRange=>=1.18.0 <2.0.0",
    "--set", "mcp-kubernetes.mcpKubernetes.oauth.enabled=true",
]
USERS = [
    "--set", "valkey.valkey.auth.usersExistingSecret=valkey-credentials",
    "--set", "valkey.valkey.auth.aclUsers.klaus-gateway.passwordKey=klaus-gateway-password",
    "--set", "valkey.valkey.auth.aclUsers.mcp-kubernetes.passwordKey=mcp-kubernetes-password",
]
GATEWAY_ACL = ("resetchannels -@all ~klaus-gateway:* +hello +client|setname +client|setinfo +ping"
               " +get +set +del +mget +scan +eval +evalsha +pexpireat")
MUSTER = [
    "--set-string", "components.muster.versionRange=>=5.80.0-rc.8 <6.0.0",
    "--set", "valkey.valkey.auth.usersExistingSecret=valkey-credentials",
    "--set", "valkey.valkey.auth.aclUsers.muster.passwordKey=muster-password",
]
MUSTER_ACL = ("resetchannels &muster:approval:{a}:completed -@all ~muster:* +hello +client|setinfo +ping +info"
              " +get +set +del +exists +getdel +incr +expire +pexpire +pttl +persist +scan"
              " +hget +hset +hdel +hexists +hgetall +hkeys +hlen"
              " +sadd +srem +smembers +sismember +zadd +zrem +zrange +zcard +zremrangebyscore"
              " +eval +evalsha +publish +subscribe +unsubscribe +punsubscribe +sunsubscribe +discard +cluster|shards")
KUBERNETES_ACL = ("resetchannels -@all ~t:mcp-kubernetes:* +hello +client|setinfo +ping +info +get +set"
                  " +del +exists +expire +pexpire +persist +pttl +incr +scan +sadd +srem +sismember"
                  " +smembers +zadd +zcard +zrange +zrem +zremrangebyscore +eval +cluster|shards")

CREDENTIAL_API_ACL = "resetchannels -@all ~credential-api:* +hello +client|setinfo +ping +get +set +getdel +del +cluster|shards"
DENIED_ACL = "resetchannels -@all"


def fail(msg: str) -> None:
    sys.exit(f"FAIL: {msg}")


def ok(msg: str) -> None:
    print(f"ok: {msg}")


def helm(chart: str, flags: list, expect_fail: bool = False) -> str:
    cmd = [HELM, "template", "t", chart, "-n", "t", "-f", f"{chart}/ci/ci-values.yaml", *CI, *flags]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if expect_fail:
        if r.returncode == 0:
            fail(f"the render passed but had to fail: {' '.join(flags)}")
        return r.stderr
    if r.returncode != 0:
        fail(f"the render failed: {' '.join(flags)}\n{r.stderr}")
    return r.stdout


def values(render: str, name: str) -> str:
    """The spec.values of HelmRelease <name>, dedented to the top level."""
    for doc in render.split("\n---\n"):
        if re.search(r"^kind: HelmRelease$", doc, re.M) and re.search(rf"^  name: {re.escape(name)}$", doc, re.M):
            m = re.search(r"^  values:\n((?:    .*\n|\n)*)", doc + "\n", re.M)
            if not m:
                fail(f"no spec.values in HelmRelease {name}")
            return "\n".join(line[4:] for line in m.group(1).splitlines()) + "\n"
    fail(f"no HelmRelease {name}")


def acl_user(valkey: str, user: str) -> tuple:
    """(passwordKey, permissions) of valkey.auth.aclUsers.<user>, folded lines joined."""
    m = re.search(rf"^      {re.escape(user)}:\n((?:        .*\n|          .*\n)*)", valkey, re.M)
    if not m:
        return ("", "")
    block = re.sub(r"\n {10}", " ", m.group(1))
    key = re.search(r"^        passwordKey: (\S+)$", block, re.M)
    acl = re.search(r"^        permissions: (.+)$", block, re.M)
    return (key.group(1) if key else "", acl.group(1) if acl else "")


def valkey_renders(render: str, what: str) -> None:
    """The Valkey chart, on the range its OCIRepository follows, takes its release values."""
    source = next((d for d in render.split("\n---\n") if re.search(r"^kind: OCIRepository$", d, re.M)
                   and re.search(r"^  name: valkey$", d, re.M)), "")
    url = re.search(r"^  url: (\S+)$", source, re.M)
    semver = re.search(r"^    semver: [\"']?([^\"'\n]+)", source, re.M)
    if not url or not semver:
        fail(f"no url and semver in the OCIRepository valkey:\n{source}")
    r = subprocess.run([HELM, "template", "valkey", url.group(1), "--version", semver.group(1), "-n", "t", "-f", "-"],
                       input=values(render, "valkey"), capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"the Valkey chart refuses the release values with {what}:\n{r.stderr}")


def must_have(text: str, lines: tuple, what: str) -> None:
    for line in lines:
        if line not in text:
            fail(f"{what} lacks {line!r}:\n{text}")


def must_lack(text: str, lines: tuple, what: str) -> None:
    for line in lines:
        if line in text:
            fail(f"{what} carries {line!r}:\n{text}")


def main(meta: str) -> int:
    render = helm(meta, [*IDENTITY, *GATEWAY, *KUBERNETES, *USERS])
    valkey = values(render, "valkey")
    for user, key, acl in (("klaus-gateway", "klaus-gateway-password", GATEWAY_ACL),
                           ("mcp-kubernetes", "mcp-kubernetes-password", KUBERNETES_ACL)):
        got = acl_user(valkey, user)
        if got != (key, acl):
            fail(f"the Valkey's user {user} is {got}, not {(key, acl)}")
    valkey_renders(render, "klaus-gateway's and mcp-kubernetes's users")
    ok("the Valkey declares klaus-gateway's and mcp-kubernetes's users, each limited to its keys and commands, no channels")

    must_have(values(render, "klaus-gateway"), (
        "    existingSecret: valkey-credentials\n",
        "    passwordKey: klaus-gateway-password\n",
        "    username: klaus-gateway\n",
    ), "the klaus-gateway release values")
    must_have(values(render, "mcp-kubernetes"), (
        "        existingSecret: valkey-credentials\n",
        "        keyPrefix: 't:mcp-kubernetes:'\n",
        "        secretKeyPassword: mcp-kubernetes-password\n",
        "        username: mcp-kubernetes\n",
    ), "the mcp-kubernetes release values")
    ok("klaus-gateway and mcp-kubernetes log in as their own users from the Valkey's users Secret")

    own = helm(meta, [*IDENTITY, *GATEWAY, *KUBERNETES, *USERS, "--set", "klausGateway.routing.valkey.username=own",
                      "--set", "mcp-kubernetes.mcpKubernetes.oauth.storage.valkey.username=own"])
    must_have(values(own, "klaus-gateway"), ("    username: own\n",), "the klaus-gateway release values with an own username")
    must_have(values(own, "mcp-kubernetes"), ("        username: own\n",), "the mcp-kubernetes release values with an own username")
    ok("an own username stands")

    prefixed = values(helm(meta, [*IDENTITY, *GATEWAY, *USERS[:4], "--set", "klausGateway.routing.valkey.keyPrefix=gw:route:"]), "valkey")
    if acl_user(prefixed, "klaus-gateway")[1] != GATEWAY_ACL.replace("~klaus-gateway:*", "~gw:*"):
        fail(f"klaus-gateway's user with routing prefix gw:route: is {acl_user(prefixed, 'klaus-gateway')}")
    ok("klaus-gateway's keys follow the base of its routing prefix")

    plain = helm(meta, [*IDENTITY, *GATEWAY, *KUBERNETES])
    must_lack(values(plain, "valkey"), ("klaus-gateway:", "mcp-kubernetes:"), "the Valkey release values without the users")
    must_lack(values(plain, "klaus-gateway"), ("username:",), "the klaus-gateway release values without its user")
    must_lack(values(plain, "mcp-kubernetes"), ("username:",), "the mcp-kubernetes release values without its user")
    ok("nothing declared: both stay on the default user")

    if "must end in route:" not in helm(meta, [*IDENTITY, *GATEWAY, *USERS[:4], "--set", "klausGateway.routing.valkey.keyPrefix=gw:"], expect_fail=True):
        fail("the guard for a routing prefix without route: failed for the wrong reason")
    ok("guard: a routing prefix without route:")

    old = helm(meta, [*IDENTITY, *KUBERNETES, *USERS, "--set-string", "components.mcp-kubernetes.versionRange=>=1.16.0 <2.0.0"])
    if acl_user(values(old, "valkey"), "mcp-kubernetes") != ("mcp-kubernetes-password", DENIED_ACL):
        fail(f"the Valkey's user mcp-kubernetes below 1.18.0 is {acl_user(values(old, 'valkey'), 'mcp-kubernetes')}")
    must_lack(values(old, "mcp-kubernetes"), ("username:",), "the mcp-kubernetes release values below 1.18.0")
    if acl_user(values(old, "valkey"), "klaus-gateway") != ("klaus-gateway-password", DENIED_ACL):
        fail(f"the Valkey's user klaus-gateway with klaus-gateway off is {acl_user(values(old, 'valkey'), 'klaus-gateway')}")
    valkey_renders(old, "mcp-kubernetes below 1.18.0 and klaus-gateway off")
    ok("mcp-kubernetes below 1.18.0 stays on the default user; its declared user and klaus-gateway's, off, are denied everything")

    own_acl = values(helm(meta, [*IDENTITY, *GATEWAY, *USERS[:4], "--set", "valkey.valkey.auth.aclUsers.klaus-gateway.permissions=+@all"]), "valkey")
    if acl_user(own_acl, "klaus-gateway")[1] != GATEWAY_ACL:
        fail(f"klaus-gateway's user with installation permissions is {acl_user(own_acl, 'klaus-gateway')}")
    ok("the chart owns the permissions: an installation's own value is replaced")

    credential = values(helm(meta, [*IDENTITY, "--set", "components.credential-api.enabled=true",
                                    "--set", "valkey.valkey.auth.usersExistingSecret=valkey-credentials",
                                    "--set", "valkey.valkey.auth.aclUsers.credential-api.passwordKey=credential-api-password"]), "valkey")
    if acl_user(credential, "credential-api") != ("credential-api-password", CREDENTIAL_API_ACL):
        fail(f"the Valkey's user credential-api is {acl_user(credential, 'credential-api')}")
    ok("credential-api's user is limited to its keys and its session store's commands")
    muster = helm(meta, [*IDENTITY, *MUSTER])
    got = acl_user(values(muster, "valkey"), "muster")
    if got != ("muster-password", MUSTER_ACL):
        fail(f"the Valkey's user muster is {got}, not {('muster-password', MUSTER_ACL)}")
    must_have(values(muster, "muster"), (
        "          existingSecret: valkey-credentials\n",
        "          secretKeyPassword: muster-password\n",
        "          username: muster\n",
    ), "the muster release values")
    ok("muster's user is limited to its keys, its approval channel and its commands, and muster logs in as it")

    own = helm(meta, [*IDENTITY, *MUSTER, "--set", "muster.muster.oauth.server.storage.valkey.username=own"])
    must_have(values(own, "muster"), ("          username: own\n",), "the muster release values with an own username")
    must_lack(values(own, "muster"), ("secretKeyPassword: muster-password",), "the muster release values with an own username")
    ok("muster: an own username stands")

    must_lack(values(plain, "muster"), ("username:",), "the muster release values without its user")
    ok("nothing declared: muster stays on the default user")

    default_range = helm(meta, [*IDENTITY, *MUSTER[2:]])
    must_have(values(default_range, "muster"), ("secretKeyPassword: muster-password",), "the muster release values with the default muster range")
    ok("muster's user with the chart's default muster range")

    old = helm(meta, [*IDENTITY, *MUSTER, "--set-string", "components.muster.versionRange=>=5.78.0 <6.0.0"])
    if acl_user(values(old, "valkey"), "muster") != ("muster-password", DENIED_ACL):
        fail(f"the Valkey's user muster below 5.80.0-rc.8 is {acl_user(values(old, 'valkey'), 'muster')}")
    must_lack(values(old, "muster"), ("username:",), "the muster release values below 5.80.0-rc.8")
    valkey_renders(old, "muster below 5.80.0-rc.8")
    ok("muster below 5.80.0-rc.8 stays on the default user, its declared user denied everything")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
