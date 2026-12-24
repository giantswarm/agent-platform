#!/usr/bin/env python3
"""Assert the kagent controller run as the kagent-extensions binary
(kagent.controller.image.repository giantswarm/kagent/controller-extensions;
agent-platform.kagent.extensions).

Each case pins one property:

- on by default: the controller's repository is
  giantswarm/kagent/controller-extensions and the binary's extensions.yaml
  (the connectivity release's kagent.controller.extensionsConfig) holds the
  controller's own settings: the issuer and key set of controller.auth with
  its trusted audiences, the user ID claim, the groups claim and the prefixes,
  the namespace selector and the included namespaces, the machine audience,
  workspace-manager's ServiceAccount as a machine caller while workspaces are
  on (following workspace-manager.serviceAccount.name and its release
  namespace), and klaus-gateway's ServiceAccount as the session reader while
  refusal notices are on; an installation's own authorization keys stand;
  every key is a field of the binary's configuration;
- an own key of kagent.controller.extensionsConfig wins over the derived one;
- the kagent release carries no extensionsConfig; its controller mounts the
  ConfigMap kagent-controller-extensions read-only at /etc/kagent-extensions
  and its pods carry checksum/kagent-extensions beside the pod annotations
  (an own controller.podAnnotations, else the top-level podAnnotations); an
  own volume or mount named kagent-extensions stands, once;
- the connectivity chart renders that ConfigMap in the kagent namespace with
  the map as extensions.yaml;
- with agentPlatformOrganizations on, agent-platform-operator's ServiceAccount
  (in the connectivity release's namespace) is a machine caller too
  (giantswarm/giantswarm#38988);
- with the line's own controller (giantswarm/kagent/controller) there is no
  extensions.yaml and no mount;
- the render fails naming the key in the noop authorization mode, in the
  insecure authentication mode, without an issuer and with a kagent range
  below agent-platform.kagent.extensionsFloor; the line's own controller keeps
  its own mode and issuer requirements;
- chartRelease names the floor of components.kagent.versionRange;
- the kagent chart of the floor release, rendered with the release's values,
  runs controller-extensions at the chart's own release with the
  extensions.yaml volume mounted and the checksum on its pods, and the
  controller ConfigMap's controller.yaml names the namespace it runs in; its
  RemoteMCPServer kagent-api has tool discovery turned off.

Usage: verify-kagent-extensions.py <meta chart dir> <connectivity chart dir>
Network: gsoci.azurecr.io. Needs PyYAML. HELM selects the binary.
"""

import importlib.util
import json
import re
import os
import sys

import yaml

HERE = os.path.dirname(os.path.abspath(__file__))


def load(name: str, path: str):
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, path))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


ka = load("kagent_authorization", "verify-kagent-authorization.py")
cc = ka.cc
fail, ok, expect, find, helm = ka.fail, ka.ok, ka.expect, ka.find, ka.helm
CHART, BASE, WORKSPACES = ka.CHART, ka.BASE, ka.WORKSPACES

DEPLOYMENT = "kagent-controller"
REPOSITORY = "giantswarm/kagent/controller-extensions"
FLOOR = "1.26.2"
BELOW_FLOOR = "1.26.1"
KAGENT_FLOOR = re.match(r">=(\S+)", yaml.safe_load(open(os.path.join(HERE, "..", "helm", "agent-platform", "values.yaml"), encoding="utf-8"))["components"]["kagent"]["versionRange"]).group(1)
ON: list = []
OWN = ["--set", "kagent.controller.image.repository=giantswarm/kagent/controller"]
REFUSALS = ["--set", "components.klaus-gateway.enabled=true", "--set", "klausGateway.slack.enabled=true",
            "--set", "klausGateway.slack.secretName=slack"]
# The binary's configuration fields (giantswarm/kagent-extensions README,
# Configuration), as their protobuf JSON names.
FIELDS = {
    "oidcIssuers", "oidcUsernameClaim", "oidcGroupsClaim", "oidcUsernamePrefix", "oidcGroupsPrefix",
    "serviceAccountAudience", "allowedServiceAccounts", "sessionReader", "tokenReviewCacheTtl", "authorizationMode",
    "namespaceSelector", "includeNamespaces", "authorizationDecisionTtl", "egressCredentials", "config",
    "checkConfig", "logLevel", "chartRelease", "allowVersionSkew"}
VOLUME = {"name": "kagent-extensions", "configMap": {"name": "kagent-controller-extensions"}}
MOUNT = {"name": "kagent-extensions", "mountPath": "/etc/kagent-extensions", "readOnly": True}
CHECKSUM = "checksum/kagent-extensions"


def kagent_release(flags: list) -> dict:
    docs = [d for d in yaml.safe_load_all(helm(CHART, [*BASE, *flags])) if d]
    hr = find(docs, "HelmRelease", "kagent")
    if hr is None:
        fail(f"no kagent HelmRelease rendered: {' '.join(flags)}")
    return hr


def controller(flags: list) -> dict:
    return kagent_release(flags)["spec"]["values"].get("controller") or {}


def config(flags: list) -> dict:
    return ka.extensions(flags)


def must_fail(flags: list, needle: str, what: str) -> None:
    err = helm(CHART, [*BASE, *flags], expect_fail=True)
    if needle not in err:
        fail(f"{what} failed for another reason (expected {needle!r}):\n{err}")
    ok(f"{what} fails the render naming {needle}")


def main() -> None:
    c = controller([*ON, *WORKSPACES])
    expect(c["image"]["repository"], REPOSITORY, "on by default: the controller runs the binary the kagent line publishes")
    want = {
        "oidcIssuers": [{"issuer": "https://dex.ci.example.com", "jwks_url": ka.DEX_KEYS, "audiences": ["platform"]}],
        "oidcUsernameClaim": "email",
        "oidcGroupsClaim": "groups",
        "oidcUsernamePrefix": "",
        "oidcGroupsPrefix": "",
        "authorizationMode": "kubernetes",
        "namespaceSelector": "agent-platform.giantswarm.io/organization",
        "includeNamespaces": ["kagent"],
        "serviceAccountAudience": "kagent",
        "allowedServiceAccounts": [f"{ka.NAMESPACE}/workspace-manager"],
        "sessionReader": "",
        "chartRelease": KAGENT_FLOOR,
    }
    got = config([*ON, *WORKSPACES])
    expect(got, want, "the binary's settings are the controller's own")
    expect(set(got) - FIELDS, set(), "every key is a field of the binary's configuration")
    expect("extensionsConfig" in c, False, "the kagent release carries no extensionsConfig")
    ok("on: the controller runs the binary with the controller's settings")

    expect(config(["--set", f"{ka.AUTH}.audiences={{portal,kagent-cli}}"])["oidcIssuers"][0]["audiences"], ["portal", "kagent-cli"],
           "the extensions binary receives the native controller's explicit trust set")
    own_issuers = [{"issuer": "https://own.example.com", "audiences": ["own-client"], "jwks_url": "https://own.example.com/keys"}]
    own = config(["--set-json", "kagent.controller.extensionsConfig=" + json.dumps({"oidcIssuers": own_issuers, "logLevel": "debug"})])
    expect((own["oidcIssuers"], own["logLevel"], own["serviceAccountAudience"]), (own_issuers, "debug", "kagent"),
           "an own key of kagent.controller.extensionsConfig wins, the derived ones stay")

    got = config([*ON, *WORKSPACES, "--set", "workspace-manager.serviceAccount.name=wm",
                  "--set", "components.workspace-manager.targetNamespace=workspaces"])
    expect(got["allowedServiceAccounts"], ["workspaces/wm"],
           "the machine caller follows workspace-manager's ServiceAccount and release namespace")
    expect(config(ON)["allowedServiceAccounts"], [], "without workspaces no machine caller")
    ok("the machine caller is workspace-manager's ServiceAccount while workspaces are on")

    erasure = ["--set", "agentPlatformOrganizations.enabled=true", "--set", "kagent.fluxServiceAccountName=kagent-flux",
               "--set", "llmRouting.enabled=true", "--set", "global.domain=ci.example.com"]
    expect(config([*ON, *erasure])["allowedServiceAccounts"], [f"{ka.NAMESPACE}/agent-platform-operator"],
           "with agentPlatformOrganizations the machine caller is agent-platform-operator's ServiceAccount")
    expect(config([*ON, *WORKSPACES, *erasure])["allowedServiceAccounts"],
           [f"{ka.NAMESPACE}/workspace-manager", f"{ka.NAMESPACE}/agent-platform-operator"],
           "with workspaces and agentPlatformOrganizations both are machine callers")
    expect(config([*ON, *erasure, "--set", "components.agent-platform-connectivity.targetNamespace=apo"])["allowedServiceAccounts"],
           ["apo/agent-platform-operator"], "the operator's machine caller is in the connectivity release's namespace, where the operator installs")
    ok("agent-platform-operator's ServiceAccount is a machine caller while agentPlatformOrganizations is on")

    expect(config([*ON, *REFUSALS])["sessionReader"], f"{ka.NAMESPACE}/klaus-gateway",
           "with refusal notices the session reader is klaus-gateway's ServiceAccount")
    ok("the session reader is klaus-gateway's ServiceAccount while refusal notices are on")

    got = config([*ON, "--set", f"{ka.AUTHZ}.groupsPrefix=oidc:", "--set", f"{ka.AUTHZ}.usernamePrefix=oidc:",
                  "--set", f"{ka.AUTHZ}.includeNamespaces={{kagent,shared}}"])
    expect((got["oidcGroupsPrefix"], got["oidcUsernamePrefix"], got["includeNamespaces"]), ("oidc:", "oidc:", ["kagent", "shared"]),
           "an installation's own authorization keys stand")
    ok("an installation's own authorization keys reach the binary")

    c = controller(ON)
    expect((c.get("volumes"), c.get("volumeMounts")), ([VOLUME], [MOUNT]),
           "the controller mounts kagent-controller-extensions read-only at /etc/kagent-extensions")
    expect(bool(c.get("podAnnotations", {}).get(CHECKSUM)), True, f"the controller's pods carry {CHECKSUM}")
    expect(c["podAnnotations"][CHECKSUM] != controller([*ON, *REFUSALS])["podAnnotations"][CHECKSUM], True,
           f"a change of extensions.yaml changes {CHECKSUM}")
    top = controller([*ON, "--set", "kagent.controller.podAnnotations=null", "--set", "kagent.podAnnotations.team=bumblebee"])["podAnnotations"]
    expect((top.get("team"), CHECKSUM in top), ("bumblebee", True),
           "without an own controller.podAnnotations the top-level podAnnotations join the checksum")
    own = controller([*ON, "--set", "kagent.controller.podAnnotations.own=yes", "--set", "kagent.podAnnotations.team=bumblebee"])["podAnnotations"]
    expect((own.get("own"), own.get("team"), CHECKSUM in own), ("yes", None, True),
           "an own controller.podAnnotations joins the checksum in place of the top-level ones, as the kagent chart reads them")
    own_volume = {"name": "kagent-extensions", "secret": {"secretName": "own"}}
    c = controller([*ON, "--set-json", "kagent.controller.volumes=" + json.dumps([own_volume])])
    expect((c["volumes"], c["volumeMounts"]), ([own_volume], [MOUNT]), "an own volume named kagent-extensions stands, once")
    ok("the controller mounts extensions.yaml and restarts when it changes")

    docs = ka.connectivity(ON)
    cm = find(docs, "ConfigMap", "kagent-controller-extensions")
    if cm is None:
        fail("the connectivity chart renders no ConfigMap kagent-controller-extensions")
    expect((cm["metadata"].get("namespace"), yaml.safe_load(cm["data"]["extensions.yaml"])), ("kagent", config(ON)),
           "the connectivity chart renders extensions.yaml in the kagent namespace")
    expect(find(ka.connectivity(OWN), "ConfigMap", "kagent-controller-extensions"), None,
           "with the line's own controller the connectivity chart renders no extensions.yaml")
    ok("the connectivity chart renders the binary's extensions.yaml")

    refused = [
        ("the noop authorization mode", ["--set", f"{ka.AUTHZ}.mode=noop"], "kagent.controller.authorization.mode"),
        ("the insecure authentication mode", ["--set", f"{ka.AUTH}.mode=insecure"], "kagent.controller.auth.mode"),
        ("no issuer", ["--set", "global.identity.issuerUrl="], "global.identity.issuerUrl"),
        (f"a kagent range below {FLOOR}", ["--set", f"components.kagent.versionRange=>={BELOW_FLOOR} <{FLOOR}",
                                           "--set", f"components.kagent-crds.versionRange=>={BELOW_FLOOR} <{FLOOR}"],
         "components.kagent.versionRange"),
    ]
    for what, flags, needle in refused:
        must_fail([*ON, *flags], needle, f"the binary with {what}")
        if needle == "components.kagent.versionRange":
            continue
        c = controller([*OWN, *flags])
        expect((c["image"]["repository"], config([*OWN, *flags]), c.get("volumes")), ("giantswarm/kagent/controller", {}, None),
               f"the line's own controller with {what} renders without the binary's settings")
    ok("the line's own controller receives no extension settings")

    hr = kagent_release([*ON, *WORKSPACES])
    tags = cc.registry_tags(ka.KAGENT_CHART)
    if KAGENT_FLOOR not in tags:
        fail(f"kagent {KAGENT_FLOOR}, the floor of components.kagent.versionRange, is not published")
    chart = KAGENT_FLOOR
    docs = ka.kagent_chart_render(hr["spec"]["values"], chart)
    deployment = find(docs, "Deployment", DEPLOYMENT)
    if deployment is None:
        fail(f"the kagent chart {chart} renders no Deployment {DEPLOYMENT}")
    pod = deployment["spec"]["template"]
    container = next((c for c in pod["spec"]["containers"] if c["name"] == "controller"), None)
    if container is None:
        fail(f"the kagent chart {chart} renders no container controller in Deployment {DEPLOYMENT}")
    expect(container["image"], f"gsoci.azurecr.io/{REPOSITORY}:{chart}",
           f"the kagent chart {chart}'s controller runs controller-extensions of its own release")
    expect((VOLUME in pod["spec"].get("volumes", []), MOUNT in container.get("volumeMounts", [])), (True, True),
           f"the kagent chart {chart} mounts extensions.yaml into the controller")
    expect(pod["metadata"].get("annotations", {}).get(CHECKSUM), hr["spec"]["values"]["controller"]["podAnnotations"][CHECKSUM],
           f"the kagent chart {chart}'s pods carry {CHECKSUM}")
    settings = find(docs, "ConfigMap", DEPLOYMENT)
    if settings is None:
        fail(f"the kagent chart {chart} renders no ConfigMap {DEPLOYMENT}")
    settings = yaml.safe_load(settings["data"].get("controller.yaml") or "{}")
    expect((settings.get("kubernetes") or {}).get("namespace"), "kagent", "the controller's controller.yaml names the namespace it runs in")
    ok(f"the kagent chart {chart} runs controller-extensions {chart} with extensions.yaml mounted")

    server = find(docs, "RemoteMCPServer", "kagent-api")
    if server is None:
        fail(f"the kagent chart {chart} renders no RemoteMCPServer kagent-api")
    expect((server["metadata"].get("labels") or {}).get("kagent.dev/discovery"), "disabled",
           f"the kagent chart {chart} turns off tool discovery for kagent-api, which answers no call without a token")
    ok(f"the kagent chart {chart} turns off tool discovery for kagent-api")


if __name__ == "__main__":
    main()
