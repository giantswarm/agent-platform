#!/usr/bin/env python3
"""Verify the principal backends the meta chart adds to muster's allowlists."""

import os
from pathlib import Path
import subprocess
import tempfile

import fluxsemver
from floors import floor
from principal_chart import (
    BELOW_FLOOR, CI, META, ORGS, PRINCIPAL, PRINCIPAL_BACKENDS_FLOOR, PRINCIPALS, release, render, value,
)


def muster(*flags, **kwargs):
    return release(render(META, *flags, **kwargs), "muster")["values"]


def check_default():
    default = muster(namespace="default")
    assert "procedures" not in default and "procedures" not in default["muster"]
    assert "principalAudienceServers" not in default.get("networkPolicy", {})
    assert "principalAudiences" not in default["muster"]["oauth"]["server"]


def check_audiences():
    url = "http://tools.coordination.svc.cluster.local:8085/tools"
    am = {"audience": "agent-manager", "urls": ["https://tools.example.com/mcp"]}
    other = {"audience": "example", "urls": ["http://example.tools.svc.cluster.local:9000/mcp"]}
    peer = {"namespace": "coordination", "podLabels": {"app.kubernetes.io/name": "manager",
            "app.kubernetes.io/instance": "agent-manager"}, "port": 8080}
    extra = {"namespace": "tools", "podLabels": {"app": "example"}, "port": 9000}
    args = [*CI, "--set", "components.agent-manager.targetNamespace=coordination,agent-manager.nameOverride=manager,"
            "agent-manager.fullnameOverride=tools,agent-manager.service.port=8085,agent-manager.mcp.path=/tools"]
    keys = ["muster.muster.oauth.server.principalAudiences", "muster.networkPolicy.principalAudienceServers"]
    principal = value(PRINCIPALS, [PRINCIPAL])

    def lists(*flags):
        values = muster(*args, *flags)
        return (values["muster"]["oauth"]["server"].get("principalAudiences"),
                values["networkPolicy"].get("principalAudienceServers"))

    assert lists(*BELOW_FLOOR, *principal) == (None, None)
    assert lists(*principal) == ([{"audience": "agent-manager", "urls": [url]}], [peer])
    assert lists() == (None, None)
    assert lists(*principal, "--set", "components.agent-manager.enabled=false") == (None, None)
    own = [*value(keys[0], [other, am]), *value(keys[1], [extra, peer])]
    assert lists(*own) == ([other, am], [extra, peer])
    merged = [other, {**am, "urls": [*am["urls"], url]}]
    assert lists(*principal, *own) == (merged, [extra, peer])
    assert lists(*principal, *value(keys[0], merged), *value(keys[1], [extra])) == (merged, [extra, peer])


def check_floor_chart():
    """The muster chart at the range's floor takes the derived values and opens egress to the backend."""
    version = floor("muster")
    assert fluxsemver.Version(version).key() >= fluxsemver.Version(PRINCIPAL_BACKENDS_FLOOR).key(), f"muster's floor {version} derives no backends"
    docs = render(META, *CI, *ORGS, *value(PRINCIPALS, [PRINCIPAL]),
                  "--set", "global.identity.clientId=platform,muster.muster.oauth.server.existingSecret=muster-oauth")
    spec = release(docs, "muster")
    with tempfile.TemporaryDirectory() as tmp:
        subprocess.run([os.environ.get("HELM", "helm"), "pull", "oci://gsoci.azurecr.io/charts/giantswarm/muster",
                        "--version", version, "--untar", "--untardir", tmp], check=True, timeout=300)
        objects = render(Path(tmp) / "muster", values=spec["values"], name=spec["releaseName"],
                         namespace=spec["targetNamespace"])

    egress = objects["NetworkPolicy", "muster"]["spec"]["egress"]
    assert {"to": [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "agent-platform"}},
                    "podSelector": {"matchLabels": {"app.kubernetes.io/name": "agent-manager",
                                                    "app.kubernetes.io/instance": "agent-manager"}}}],
            "ports": [{"port": 8080, "protocol": "TCP"}]} in egress


if __name__ == "__main__":
    check_default()
    check_audiences()
    check_floor_chart()
    print("ok: organization principal backends in muster's allowlists")
