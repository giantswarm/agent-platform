#!/usr/bin/env python3
"""Assert the wiring of a person's own ChatGPT login (giantswarm/giantswarm#38731,
agent-platform.chatgpt.personalLogin): wherever the platform carries it, the
codex turns of a keyless OpenAI ModelConfig on the ChatGPT Codex backend run on
the subscription the Session's person connected in muster.

- the meta chart (tests/fixtures/chatgpt-personal-login-values.yaml over the
  workspaces fixtures, Substrate on): the muster release keeps the provider App
  chatgpt (flow chatgptDeviceCode) after the workspace provider Apps; the
  connectivity release renders the EgressPolicy chatgpt in the kagent
  namespace (https://chatgpt.com, Authorization from muster's credential
  provider at path chatgpt/api, under /backend-api/codex/ only); the kagent
  release carries nothing of it; an own muster App named chatgpt stands; the
  muster chart at its floor takes the forwarded values;
- without any of its prerequisites nothing of it renders: muster's token
  encryption off, its OAuth client off, kagent off, the muster floor below
  5.52.5;
- the muster chart at its floor refuses the App without the encryption key.

Deliberately stdlib-only: the CI image has no PyYAML. HELM selects the binary.
"""

import os
import re
import subprocess
import sys
import tempfile

import yaml

HELM = os.environ.get("HELM", "helm")
CI = ["--set", "components.flux.enabled=false"]
ON = ["-f", "tests/fixtures/workspaces-values.yaml", "-f", "tests/fixtures/workspaces-agents-values.yaml",
      "--set", "components.substrate.enabled=true", "-f", "tests/fixtures/chatgpt-personal-login-values.yaml",
      # The identity the component charts need with OAuth on.
      "--set", "global.domain=ci.example.com",
      "--set", "global.identity.issuerUrl=https://dex.ci.example.com",
      "--set", "global.identity.clientId=platform",
      "--set", "global.identity.existingSecret=platform-oauth",
      "--set", "muster.muster.oauth.server.existingSecret=platform-oauth"]
MUSTER_CHART = ("oci://gsoci.azurecr.io/charts/giantswarm/muster", "5.52.5")
# The muster chart the release's values render against: the default range's
# floor, whose schema takes what the meta chart derives from its release floors
# (approval, governance, the session bindings port).
MUSTER_RELEASE_CHART = ("oci://gsoci.azurecr.io/charts/giantswarm/muster", "5.68.0-rc.1")
CONN_DIR = "helm/agent-platform-connectivity"
APP = "- flow: chatgptDeviceCode\n{i}  name: chatgpt\n"



def fail(msg: str) -> None:
    sys.exit(f"FAIL: {msg}")


def ok(msg: str) -> None:
    print(f"ok: {msg}")


def run(cmd: list, expect_fail: bool = False) -> str:
    r = subprocess.run(cmd, capture_output=True, text=True)
    if expect_fail:
        if r.returncode == 0:
            fail(f"the render passed but had to fail: {' '.join(cmd)}")
        return r.stderr
    if r.returncode != 0:
        fail(f"the render failed: {' '.join(cmd)}\n{r.stderr}")
    return r.stdout


def meta(chart: str, flags: list, expect_fail: bool = False) -> str:
    return run([HELM, "template", "t", chart, "-f", f"{chart}/ci/ci-values.yaml", *CI, *flags], expect_fail)


def must_fail(err: str, needle: str, what: str) -> None:
    if needle not in err:
        fail(f"{what} failed for another reason (expected {needle!r}):\n{err}")


def release(render: str, name: str) -> str:
    for doc in render.split("\n---\n"):
        if re.search(r"^kind: HelmRelease$", doc, re.M) and re.search(rf"^  name: {re.escape(name)}$", doc, re.M):
            return doc.rstrip("\n") + "\n"
    fail(f"no HelmRelease {name} in the render")
    return ""


def block(doc: str, key: str, indent: int) -> str:
    """The lines of `key:` at `indent` spaces in a rendered document, the key line included."""
    m = re.search(rf"^{' ' * indent}{re.escape(key)}:.*\n(?:(?:{' ' * (indent + 1)}.*|{' ' * indent}- .*)?\n)*", doc, re.M)
    return m.group(0) if m else ""


def values(render: str, name: str) -> str:
    return block(release(render, name), "values", 2)


def egress_policy(render: str) -> str:
    """The EgressPolicy chatgpt the connectivity chart renders from its release's values."""
    vals = block(release(render, "agent-platform-connectivity"), "values", 2)
    with tempfile.TemporaryDirectory() as tmp:
        with open(f"{tmp}/values.yaml", "w", encoding="utf-8") as f:
            f.write("".join(line[4:] + "\n" for line in vals.splitlines()[1:]))
        out = run([HELM, "template", "agent-platform-connectivity", CONN_DIR, "-n", "agent-platform", "-f", f"{tmp}/values.yaml",
                   "--set", "global.gatewayApi.parentRefs[0].name=ci"])
    for doc in out.split("\n---\n"):
        if "kind: EgressPolicy" in doc and re.search(r"^  name: chatgpt$", doc, re.M):
            return doc
    return ""


def component_render(hr: str, chart: tuple) -> str:
    """`helm template` of a component chart with the values block the HelmRelease forwards."""
    ref, version = chart
    vals = block(hr, "values", 2)
    with tempfile.TemporaryDirectory() as tmp:
        with open(f"{tmp}/values.yaml", "w", encoding="utf-8") as f:
            f.write("".join(line[4:] + "\n" for line in vals.splitlines()[1:]))
        name = ref.rsplit("/", 1)[1]
        run([HELM, "pull", ref, "--version", version, "--untar", "-d", tmp])
        return run([HELM, "template", name, f"{tmp}/{name}", "-n", "default", "-f", f"{tmp}/values.yaml"])


def main(chart: str) -> int:
    # --- the meta chart derives the App and the provider ----------------------------------
    on = meta(chart, ON)
    musterv = block(values(on, "muster"), "muster", 4)
    apps = block(musterv, "providerApps", 6)
    if not apps.endswith(APP.format(i="      ")):
        fail(f"the muster release's providerApps do not end with the chatgpt App:\n{apps}")
    policy = egress_policy(on)
    parsed = yaml.safe_load(policy) if policy else {}
    want = {"destinations": [{"origin": "https://chatgpt.com", "overrides": [{
        "match": {"path": {"prefix": "/backend-api/codex/"}}, "authentication": {"header": "Authorization", "prefix": "Bearer ",
        "credentialProvider": {"name": "muster.giantswarm.io", "path": "chatgpt/api"}}}]}]}
    if parsed.get("metadata", {}).get("namespace") != "kagent" or parsed.get("spec") != want:
        fail(f"the EgressPolicy chatgpt is not the ChatGPT login's in the kagent namespace:\n{policy}")
    if "chatgpt" in values(on, "kagent"):
        fail(f"the kagent release carries the ChatGPT login; the EgressPolicy is the connectivity release's:\n{values(on, 'kagent')}")
    ok("the platform's prerequisites derive muster's App chatgpt and the connectivity release's EgressPolicy chatgpt")

    own = meta(chart, [*ON, "--set", "muster.muster.providerApps[0].name=chatgpt",
                       "--set", "muster.muster.providerApps[0].flow=chatgptDeviceCode",
                       "--set", "muster.muster.providerApps[0].issuer=https://auth.example.com"])
    apps = block(block(values(own, "muster"), "muster", 4), "providerApps", 6)
    if apps.count("name: chatgpt") != 1 or "issuer: https://auth.example.com" not in apps:
        fail(f"an own muster App chatgpt does not stand in place of the derived one:\n{apps}")
    ok("an own muster App chatgpt stands")

    config = component_render(release(on, "muster"), MUSTER_RELEASE_CHART)
    if not re.search(r"providerApps:\n(?:\s+.*\n)*?\s+- flow: chatgptDeviceCode\n\s+name: chatgpt", config):
        fail(f"the muster chart {MUSTER_RELEASE_CHART[1]} does not keep the chatgpt App:\n{config}")
    ok(f"the muster chart {MUSTER_RELEASE_CHART[1]} keeps the App")

    # --- without a prerequisite nothing is derived -------------------------------------
    for flags, case in (
        (["--set", "muster.muster.oauth.server.encryptionKey=false"], "token encryption off"),
        # The workspace on the deprecated pin, whose sign-in needs no OAuth client role.
        (["--set", "muster.muster.oauth.mcpClient.enabled=false", "--set", "components.workspace-manager.versionRange=0.18.0", "--set", "workspace-manager.muster.mcpServer.auth.provider=github"], "muster's OAuth client off"),
        (["--set", "components.kagent.enabled=false", "--set", "workspaces.enabled=false", "--set", "components.substrate.enabled=false"], "kagent off"),
        (["--set", "components.muster.versionRange=>=5.50.0 <6.0.0"], "the muster floor"),
    ):
        off = meta(chart, [*ON, *flags])
        if "chatgptDeviceCode" in off or "path: chatgpt/api" in off:
            fail(f"{case}: the person's App or EgressPolicy is still derived")
    ok("without token encryption, muster's OAuth client, kagent or the muster floor nothing is derived")

    # --- the muster chart refuses the App without the key ---------------------------------
    with tempfile.TemporaryDirectory() as tmp:
        run([HELM, "pull", MUSTER_CHART[0], "--version", MUSTER_CHART[1], "--untar", "-d", tmp])
        err = run([HELM, "template", "muster", f"{tmp}/muster", "--set", "muster.oauth.mcpClient.enabled=true",
                   "--set", "muster.providerApps[0].name=chatgpt", "--set", "muster.providerApps[0].flow=chatgptDeviceCode"], expect_fail=True)
        must_fail(err, "needs muster.oauth.server.encryptionKey", "the muster chart without the key")
    ok(f"the muster chart {MUSTER_CHART[1]} refuses the App without muster.oauth.server.encryptionKey")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
