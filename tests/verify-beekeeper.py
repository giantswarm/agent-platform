#!/usr/bin/env python3
"""Verify Beekeeper opt-in, its chart inputs and its organization principal route."""

from procedure_chart import BELOW_FLOOR, CI, META, ORGS, PRINCIPAL, PRINCIPALS, connectivity, release, render, value

ON = ["--set", "components.beekeeper.enabled=true"]
SECOND = {"organization": "second", "namespace": "agents-second", "clientId": "second-principal",
          "clientSecret": {"name": "second-principal"}}
PRINCIPAL_FLAGS = value(PRINCIPALS, [PRINCIPAL, SECOND])
BASE = [*CI, *ORGS, *ON, *PRINCIPAL_FLAGS]
URL = "http://beekeeper.beekeeper.svc.cluster.local:8080/mcp"
LABELS = {"app.kubernetes.io/name": "beekeeper", "app.kubernetes.io/instance": "beekeeper"}


def beekeeper(*extra):
    return release(render(META, *BASE, *extra), "beekeeper")["values"]


def check_release():
    off = render(META, *value("beekeeper.config.installation", "example"))
    assert ("HelmRelease", "beekeeper") not in off and ("OCIRepository", "beekeeper") not in off
    assert ("HelmRelease", "muster") in off
    conn = release(off, "agent-platform-connectivity")["values"]
    assert "beekeeper" not in conn and "beekeeper" not in conn["components"]

    docs = render(META, *BASE)
    spec = release(docs, "beekeeper")
    source = docs["OCIRepository", spec["chartRef"]["name"]]["spec"]
    assert source["url"] == "oci://gsoci.azurecr.io/charts/giantswarm/beekeeper"
    assert source["ref"]["semver"] == ">=1.0.0-rc.5 <2.0.0-0"
    assert spec["targetNamespace"] == spec["storageNamespace"] == spec["releaseName"] == "beekeeper"
    assert spec["install"]["createNamespace"] and not spec.get("dependsOn")
    for action in ("install", "upgrade"):
        assert spec[action]["crds"] == "CreateReplace" and spec[action]["disableWait"] is True

    values = spec["values"]
    assert "global" not in values
    assert values["config"] == {"installation": "agent-platform", "oidc": {"issuerURL": "https://dex.ci.example.com"},
                                "organizations": [{"name": p["organization"], "namespace": p["namespace"],
                                                   "principal": {"clientID": p["clientId"]}}
                                                  for p in (PRINCIPAL, SECOND)]}
    assert values["networkPolicy"] == {"enabled": False, "muster": {"namespace": "agent-platform"}}
    conn = release(docs, "agent-platform-connectivity")["values"]
    assert conn["components"]["beekeeper"] == {"enabled": True} and conn["beekeeper"] == {}
    for (kind, name), obj in {**docs, **connectivity(docs)}.items():
        if kind in ("ClusterRole", "ClusterRoleBinding", "Role", "RoleBinding", "HTTPRoute", "MCPServer"):
            assert "beekeeper" not in name
            assert all(s.get("namespace") != "beekeeper" for s in obj.get("subjects", []))

    older = render(META, *BASE, *BELOW_FLOOR)
    muster = release(older, "muster")["values"]
    assert "principalAudiences" not in muster["muster"]["oauth"]["server"]
    assert "principalAudienceServers" not in muster["networkPolicy"]
    muster = release(docs, "muster")["values"]
    assert muster["muster"]["oauth"]["server"]["principalAudiences"] == [
        {"audience": "agent-manager", "urls": ["http://agent-manager.agent-platform.svc.cluster.local:8080/mcp"]},
        {"audience": "beekeeper", "urls": [URL]}]
    assert {"namespace": "beekeeper", "podLabels": LABELS, "port": 8080} in muster["networkPolicy"]["principalAudienceServers"]


def check_overrides():
    own = [{"name": "example", "namespace": "custom", "principal": {"clientID": "custom-principal"}}]
    own_config = {"installation": "custom", "organizations": own,
                  "oidc": {"audience": "custom", "issuerURL": "https://dex.example.com"}}
    config = beekeeper(*value("beekeeper.config", own_config), "--set", "beekeeper.service.metricsPort=9100")
    assert config["config"] == own_config and config["service"] == {"metricsPort": 9100}

    values = beekeeper("--api-versions", "cilium.io/v2", "--set",
                       "backstage.installationName=example,components.muster.targetNamespace=tools")
    assert values["networkPolicy"] == {"enabled": True, "muster": {"namespace": "tools"}}
    assert values["config"]["installation"] == "example"
    # The platform's network policies off turn Beekeeper's default off too, with Cilium served.
    values = beekeeper("--api-versions", "cilium.io/v2", "--set", "networkPolicy.enabled=false")
    assert values["networkPolicy"]["enabled"] is False
    values = beekeeper("--set", "networkPolicy.flavor=cilium,beekeeper.networkPolicy.enabled=false,"
                       "beekeeper.networkPolicy.muster.namespace=custom")
    assert values["networkPolicy"] == {"enabled": False, "muster": {"namespace": "custom"}}

    peer = {"namespace": "coordination", "port": 9095, "podLabels": LABELS}
    other = {"namespace": "tools", "port": 9292, "podLabels": {"app": "other"}}
    url = "http://beekeeper.coordination.svc.cluster.local:9095/mcp"
    own_url = "https://coordinator.example.com/mcp"
    docs = render(META, *BASE, "--set", "components.beekeeper.targetNamespace=coordination,beekeeper.service.port=9095,"
                  "components.agent-manager.enabled=false",
                  *value("muster.networkPolicy.principalAudienceServers", [other, peer]),
                  *value("muster.muster.oauth.server.principalAudiences", [{"audience": "beekeeper", "urls": [own_url]}]))
    values = release(docs, "muster")["values"]
    assert values["networkPolicy"]["principalAudienceServers"] == [other, peer]
    assert values["muster"]["oauth"]["server"]["principalAudiences"] == [{"audience": "beekeeper", "urls": [own_url, url]}]

    docs = render(META, *CI, *ORGS, *ON, *value("beekeeper.config.organizations", own))
    assert release(docs, "beekeeper")["values"]["config"]["organizations"] == own
    values = release(docs, "muster")["values"]
    assert "principalAudiences" not in values["muster"]["oauth"]["server"]
    assert "principalAudienceServers" not in values["networkPolicy"]


def check_guards():
    render(META, *CI, *ON, refused="enable agentPlatformOrganizations.enabled")
    render(META, *BASE, "--set", "components.muster.enabled=false,components.agent-platform-mcps.enabled=false",
           refused="enable components.muster.enabled")
    render(META, *CI, *ORGS, *ON, refused="set beekeeper.config.organizations")
    render(META, *BASE, *value("beekeeper.config.organizations", []), refused="set beekeeper.config.organizations")
    render(META, *BASE, "--set", "global.identity.issuerUrl=,kagent.controller.auth.issuer=https://dex.example.com,"
           "kagent.controller.auth.jwksURL=https://dex.example.com/keys", refused="set beekeeper.config.oidc.issuerURL")
    render(META, *BASE, "--set", "backstage.installationName=", refused="set beekeeper.config.installation")
    render(META, *BASE, "--set", "beekeeper.networkPolicy.enabled=true", refused="beekeeper.networkPolicy.enabled needs Cilium")


if __name__ == "__main__":
    check_release()
    check_overrides()
    check_guards()
    print("ok: Beekeeper release, identity, organizations, policies and principal audience")
