#!/usr/bin/env python3
"""Verify the durable engine contract at the meta and connectivity chart boundaries."""

import json
import os
from pathlib import Path
import subprocess
import tempfile

import yaml

from procedure_chart import AT_FLOOR, CI, FLUX, META, ORGS, PRINCIPAL, PRINCIPALS, connectivity, release, render, value

ENABLE = ["--set", "muster.muster.procedures.enabled=true"]
ENGINE = [*AT_FLOOR, *ENABLE]
SECRET = ["--set", "muster.muster.procedures.postgres.existingSecret=history"]
WRITERS = "muster.procedures.admissionPolicy.definitionWriters"
IDENTITY = "system:serviceaccount:flux-example:agents-example"
# The published dev build of the durable engine's chart (giantswarm/muster#1934, the top of its
# pull request chain). Replace it with the released chart when raising the floor.
ENGINE_CHART_VERSION = "5.66.3-rdb005c67t20261129210445had56050"


def muster(*flags, **kwargs):
    return release(render(META, *flags, **kwargs), "muster")["values"]


def writers(values):
    return values["procedures"]["admissionPolicy"]["definitionWriters"]


def check_engine():
    default = muster(namespace="default")
    with Path("tests/golden/meta-default.yaml").open() as f:
        golden = next(doc for doc in yaml.safe_load_all(f)
                      if doc and doc["kind"] == "HelmRelease" and doc["metadata"]["name"] == "muster")
    assert default == golden["spec"]["values"]
    assert "procedures" not in default["muster"]
    assert "procedures" not in default and "principalAudienceServers" not in default["networkPolicy"]
    assert "principalAudiences" not in default["muster"]["oauth"]["server"]
    assert muster("--set", "muster.muster.procedures.enabled=false", namespace="default") == default
    assert muster(*AT_FLOOR, namespace="default") == {**default, "muster": {**default["muster"], "procedures": {"enabled": False}}}
    render(META, *ENABLE, refused="needs muster 5.67.0-rc.99 or later")
    render(META, *ENGINE, refused="muster.muster.procedures.postgres.existingSecret")
    render(META, *ENGINE, *SECRET, "--set", "muster.procedures.admissionPolicy.enabled=false",
           refused="muster.procedures.admissionPolicy.enabled")
    render(META, *ENGINE, *SECRET, refused=WRITERS)
    principal = value(PRINCIPALS, [PRINCIPAL])
    render(META, *CI, *ORGS, *principal, *ENGINE, *SECRET, refused=WRITERS)
    render(META, *FLUX, *principal, *ENGINE, *SECRET, refused=WRITERS)

    pg = {"existingSecret": "history", "secretKey": "connection", "existingSecretChecksum": "revision"}
    egress = {"namespace": "database", "podLabels": {"app": "history"}, "port": 5544}
    own = muster(*ENGINE, *value("muster.muster.procedures.postgres", pg),
                 *value("muster.networkPolicy.postgres", egress), *value(WRITERS, ["installation", "installation"]),
                 *value("muster.muster.procedures.dryRun.trustedServers", ["example"]),
                 *value("muster.procedures.admissionPolicy.runWriters", ["runner"]))
    assert writers(own) == ["installation"]
    assert own["muster"]["procedures"] == {"enabled": True, "postgres": pg, "dryRun": {"trustedServers": ["example"]}}
    assert own["procedures"]["admissionPolicy"]["runWriters"] == ["runner"]
    assert own["networkPolicy"]["postgres"] == egress
    external = {"cidr": "192.0.2.4/32", "port": 5432}
    policies = muster(*ENGINE, *SECRET, *value(WRITERS, ["installation"]),
                      *value("muster.networkPolicy.postgres", external),
                      *value("muster.networkPolicy.mcpServerPorts", [8444]))["networkPolicy"]
    assert policies["postgres"] == external and policies["mcpServerPorts"] == [8444]
    assert own["replicaCount"] == default["replicaCount"] == 2
    assert own["podDisruptionBudget"] == default["podDisruptionBudget"] == {"enabled": True, "minAvailable": 1}
    assert own["affinity"] == default["affinity"] and own["affinity"]["podAntiAffinity"]

    orgs = [*CI, *ORGS, *FLUX, *value(PRINCIPALS, [PRINCIPAL, {"organization": "other"}])]
    assert writers(muster(*orgs, *ENGINE, *SECRET)) == [IDENTITY]
    enabled = render(META, *orgs, *ENGINE, *SECRET, *value(WRITERS, ["installation", IDENTITY]))
    assert writers(release(enabled, "muster")["values"]) == ["installation", IDENTITY]
    for docs, expected in [(enabled, [["procedures", "triggers", "queues"]]), (render(META, *orgs, *AT_FLOOR), [])]:
        rules = connectivity(docs)["ClusterRole", "agent-platform:organization-flux"]["rules"]
        delegated = [r for r in rules if "muster.giantswarm.io" in r["apiGroups"] or "*" in r["apiGroups"]]
        assert [r["resources"] for r in delegated] == expected
        assert all(set(r["verbs"]) == {"get", "list", "watch", "create", "update", "patch", "delete"}
                   for r in delegated)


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

    assert lists(*principal) == (None, None)
    assert lists(*AT_FLOOR, *principal) == ([{"audience": "agent-manager", "urls": [url]}], [peer])
    assert lists(*AT_FLOOR) == (None, None)
    assert lists(*AT_FLOOR, *principal, "--set", "components.agent-manager.enabled=false") == (None, None)
    own = [*value(keys[0], [other, am]), *value(keys[1], [extra, peer])]
    assert lists(*AT_FLOOR, *own) == ([other, am], [extra, peer])
    merged = [other, {**am, "urls": [*am["urls"], url]}]
    assert lists(*AT_FLOOR, *principal, *own) == (merged, [extra, peer])
    assert lists(*AT_FLOOR, *principal, *value(keys[0], merged), *value(keys[1], [extra])) == (merged, [extra, peer])


def check_engine_chart():
    postgres = {"cidr": "192.0.2.4/32", "port": 5544}
    docs = render(META, *CI, *ORGS, *FLUX, *ENGINE, *SECRET, *value(PRINCIPALS, [PRINCIPAL]),
                  "--set", "global.identity.clientId=platform,muster.muster.oauth.server.existingSecret=muster-oauth",
                  *value("muster.networkPolicy.postgres", postgres), *value(WRITERS, ["installation"]))
    spec = release(docs, "muster")
    with tempfile.TemporaryDirectory() as tmp:
        subprocess.run([os.environ.get("HELM", "helm"), "pull", "oci://gsoci.azurecr.io/charts/giantswarm/muster",
                        "--version", ENGINE_CHART_VERSION, "--untar", "--untardir", tmp], check=True, timeout=300)
        objects = render(Path(tmp) / "muster", values=spec["values"], name=spec["releaseName"], namespace=spec["targetNamespace"])

    policy = objects["ValidatingAdmissionPolicy", "muster-procedures"]["spec"]
    definition_writers = next(v["expression"] for v in policy["variables"] if v["name"] == "definitionWriters")
    assert json.loads(definition_writers) == ["installation", IDENTITY]
    rules = objects["ClusterRole", "muster"]["rules"]
    assert any("muster.giantswarm.io" in r["apiGroups"] and "procedureruns" in r["resources"] and "create" in r["verbs"]
               for r in rules)
    egress = objects["NetworkPolicy", "muster"]["spec"]["egress"]
    assert {"to": [{"ipBlock": {"cidr": postgres["cidr"]}}],
            "ports": [{"port": postgres["port"], "protocol": "TCP"}]} in egress
    assert {"to": [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "agent-platform"}},
                    "podSelector": {"matchLabels": {"app.kubernetes.io/name": "agent-manager",
                                                    "app.kubernetes.io/instance": "agent-manager"}}}],
            "ports": [{"port": 8080, "protocol": "TCP"}]} in egress


if __name__ == "__main__":
    check_engine()
    check_audiences()
    check_engine_chart()
    print("ok: muster durable runs, Flux writers and organization principal backends")
