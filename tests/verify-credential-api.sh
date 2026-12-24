#!/usr/bin/env bash
set -euo pipefail

chart_directory=${CHART_DIR:-helm/agent-platform}
helm_binary=${HELM:-helm}
test_directory=$(mktemp -d "${TMPDIR:-$HOME/.cache/tmp}/credential-api-chart.XXXXXX")
trap 'rm -rf "$test_directory"' EXIT

"$helm_binary" template credential-test "$chart_directory" --kube-context credential-api-validation \
  -f "$chart_directory/ci/ci-values.yaml" --set components.flux.enabled=false > "$test_directory/default.yaml"
if grep -Eq '^  name: credential-api$' "$test_directory/default.yaml"; then
  echo 'credential-api must remain disabled by default' >&2
  exit 1
fi

"$helm_binary" template credential-test "$chart_directory" --kube-context credential-api-validation \
  -f "$chart_directory/ci/ci-values.yaml" --set components.flux.enabled=false \
  --set components.credential-api.enabled=true --set global.domain=platform.example.test \
  --set global.identity.issuerUrl=https://dex.example.test --set credential-api.installation=example > "$test_directory/enabled.yaml"

grep -Eq '^  name: credential-api$' "$test_directory/enabled.yaml"
grep -Eq 'targetNamespace: agent-platform-credential-api' "$test_directory/enabled.yaml"
grep -Eq 'credentialOrigin: https://credentials.platform.example.test' "$test_directory/enabled.yaml"
grep -Eq 'issuer: https://dex.example.test' "$test_directory/enabled.yaml"
grep -Eq 'clientId: credential-api' "$test_directory/enabled.yaml"
grep -Eq 'semver: ">=0.11.0 <0.12.0"' "$test_directory/enabled.yaml"
# credential-api impersonates the user the API server maps a person's ID token to: the mapping kagent-extensions
# uses (kagent.controller.auth.userIdClaim and kagent.controller.authorization), as claimMappings.
claim_mappings() {
  python3 -I - "$1" <<'PY'
import json, sys, yaml
for doc in yaml.safe_load_all(open(sys.argv[1], encoding="utf-8")):
    if doc and doc.get("kind") == "HelmRelease" and doc["metadata"]["name"] == "credential-api":
        print(json.dumps(doc["spec"]["values"].get("claimMappings"), sort_keys=True))
PY
}
# Its sign-in asks for no Kubernetes audience: oauth carries no kubernetesAudience.
credential_api_oauth() {
  python3 -I - "$1" <<'PY'
import json, sys, yaml
for doc in yaml.safe_load_all(open(sys.argv[1], encoding="utf-8")):
    if doc and doc.get("kind") == "HelmRelease" and doc["metadata"]["name"] == "credential-api":
        print(json.dumps(sorted(doc["spec"]["values"].get("oauth") or {})))
PY
}
want='{"groups": {"claim": "groups", "prefix": ""}, "username": {"claim": "email", "prefix": ""}}'
if [ "$(claim_mappings "$test_directory/enabled.yaml")" != "$want" ] || [ "$(credential_api_oauth "$test_directory/enabled.yaml")" != '["clientId", "issuer"]' ]; then
  echo "credential-api must get the installation's claim mapping, got $(claim_mappings "$test_directory/enabled.yaml")" >&2
  exit 1
fi
"$helm_binary" template credential-test "$chart_directory" --kube-context credential-api-validation \
  -f "$chart_directory/ci/ci-values.yaml" --set components.flux.enabled=false \
  --set components.credential-api.enabled=true --set global.domain=platform.example.test \
  --set global.identity.issuerUrl=https://dex.example.test --set credential-api.installation=example \
  --set kagent.controller.auth.userIdClaim=sub --set kagent.controller.authorization.usernamePrefix=oidc: \
  --set kagent.controller.authorization.groupsPrefix=oidc: > "$test_directory/lab-mapping.yaml"
want='{"groups": {"claim": "groups", "prefix": "oidc:"}, "username": {"claim": "sub", "prefix": "oidc:"}}'
if [ "$(claim_mappings "$test_directory/lab-mapping.yaml")" != "$want" ]; then
  echo "credential-api's claim mapping must follow kagent's, got $(claim_mappings "$test_directory/lab-mapping.yaml")" >&2
  exit 1
fi
if out=$("$helm_binary" template credential-test "$chart_directory" --kube-context credential-api-validation \
  -f "$chart_directory/ci/ci-values.yaml" --set components.flux.enabled=false \
  --set components.credential-api.enabled=true --set global.domain=platform.example.test \
  --set global.identity.issuerUrl=https://dex.example.test --set credential-api.installation=example \
  --set credential-api.oauth.kubernetesAudience=dex-k8s-authenticator 2>&1); then
  echo 'an own credential-api.oauth.kubernetesAudience must fail the render' >&2
  exit 1
fi
grep -q 'credential-api.oauth.kubernetesAudience is gone' <<<"$out"
# The platform Valkey's full Service name: credential-api runs in its own namespace.
grep -Eq 'address: valkey\.[a-z0-9-]+\.svc:6379' "$test_directory/enabled.yaml"
"$helm_binary" template credential-test "$chart_directory" --kube-context credential-api-validation \
  -f "$chart_directory/ci/ci-values.yaml" --set components.flux.enabled=false \
  --set components.credential-api.enabled=true --set global.domain=platform.example.test \
  --set global.identity.issuerUrl=https://dex.example.test --set credential-api.installation=example \
  --set credential-api.valkey.address=valkey.example.test:6380 > "$test_directory/own-valkey.yaml"
grep -Eq 'address: valkey\.example\.test:6380' "$test_directory/own-valkey.yaml"
"$helm_binary" template credential-test "$chart_directory" --kube-context credential-api-validation \
  -f "$chart_directory/ci/ci-values.yaml" --set components.flux.enabled=false \
  --set components.credential-api.enabled=true --set global.domain=platform.example.test \
  --set global.identity.issuerUrl=https://dex.example.test --set credential-api.installation=example \
  --set components.valkey.enabled=false > "$test_directory/no-valkey.yaml"
if grep -Eq 'address: valkey' "$test_directory/no-valkey.yaml"; then
  echo 'credential-api must not be pointed at a platform Valkey that is off' >&2
  exit 1
fi
# credential-api takes values only: the meta chart passes none of the keys its chart lacks, and an
# own one fails the render. RBAC decides where a manager opens operations.
release_values() {
  python3 -I - "$1" <<'PY'
import json, sys, yaml
for doc in yaml.safe_load_all(open(sys.argv[1], encoding="utf-8")):
    if doc and doc.get("kind") == "HelmRelease" and doc["metadata"]["name"] == "credential-api":
        print(json.dumps(doc["spec"]["values"], sort_keys=True))
PY
}
for removed in managers tenancy platformNamespace ownerLabels listingAccess namespaceSelector destinationList auditCapacity auditRetention; do
  if release_values "$test_directory/enabled.yaml" | python3 -I -c "import json, sys; sys.exit('$removed' in json.load(sys.stdin))"; then :; else
    echo "credential-api must not get $removed" >&2
    exit 1
  fi
  if out=$("$helm_binary" template credential-test "$chart_directory" --kube-context credential-api-validation \
    -f "$chart_directory/ci/ci-values.yaml" --set components.flux.enabled=false \
    --set components.credential-api.enabled=true --set global.domain=platform.example.test \
    --set global.identity.issuerUrl=https://dex.example.test --set credential-api.installation=example \
    --set "credential-api.$removed.x=y" 2>&1); then
    echo "credential-api.$removed must fail the render" >&2
    exit 1
  fi
  grep -q "credential-api.$removed is gone" <<<"$out"
done
grep -Eq 'operationCapacity: 256' "$test_directory/enabled.yaml"
if grep -Eq 'portalOrigin' "$test_directory/enabled.yaml"; then
  echo 'credential-api 0.2 has no portal origin' >&2
  exit 1
fi
grep -Eq 'app.kubernetes.io/name: credential-api' "$test_directory/enabled.yaml"
grep -Eq 'namespace: agent-platform-credential-api' "$test_directory/enabled.yaml"

# The route's parent: the installation's public Gateway when nothing else names one.
parents() {
  python3 -I - "$1" <<'PY'
import json, sys, yaml
for doc in yaml.safe_load_all(open(sys.argv[1], encoding="utf-8")):
    if doc and doc.get("kind") == "HelmRelease" and doc["metadata"]["name"] == "credential-api":
        print(json.dumps(doc["spec"]["values"]["gatewayAPI"]["parentRefs"], sort_keys=True))
PY
}
want='[{"group": "gateway.networking.k8s.io", "kind": "Gateway", "name": "giantswarm-default", "namespace": "envoy-gateway-system", "sectionName": "https"}]'
if [ "$(parents "$test_directory/enabled.yaml")" != "$want" ]; then
  echo "credential-api must default to giantswarm-default's https listener, got $(parents "$test_directory/enabled.yaml")" >&2
  exit 1
fi
"$helm_binary" template credential-test "$chart_directory" --kube-context credential-api-validation \
  -f "$chart_directory/ci/ci-values.yaml" --set components.flux.enabled=false \
  --set components.credential-api.enabled=true --set global.domain=platform.example.test \
  --set global.identity.issuerUrl=https://dex.example.test --set credential-api.installation=example \
  --set 'global.gatewayApi.parentRefs[0].name=edge' --set 'global.gatewayApi.parentRefs[0].namespace=edge-system' > "$test_directory/global-parent.yaml"
if [ "$(parents "$test_directory/global-parent.yaml")" != '[{"name": "edge", "namespace": "edge-system"}]' ]; then
  echo "credential-api must take global.gatewayApi.parentRefs first, got $(parents "$test_directory/global-parent.yaml")" >&2
  exit 1
fi

manager_credential_api_egress() {
  python3 -I - "$1" <<'PY'
import json, sys, yaml
for doc in yaml.safe_load_all(open(sys.argv[1], encoding="utf-8")):
    if not doc or not doc.get("metadata", {}).get("name", "").endswith("-agent-manager-egress"):
        continue
    rules = [rule for rule in doc["spec"]["egress"] if "credential-api" in json.dumps(rule)]
    print(json.dumps(rules, sort_keys=True))
PY
}
credential_api_network() {
  local flavor=$1
  shift
  "$helm_binary" template credential-test helm/agent-platform-connectivity --kube-context credential-api-validation \
    -f helm/agent-platform-connectivity/ci/test-full-stack-values.yaml \
    --set components.agent-manager.enabled=true --set components.kagent.enabled=true \
    --set global.domain=ci.example.com --set global.identity.issuerUrl=https://dex.ci.example.com \
    --set global.identity.clientId=muster --set agent-manager.oauth.enabled=false \
    --set credentialApi.namespace=credential-isolated --set networkPolicy.flavor="$flavor" \
    --set networkPolicy.kubernetes.apiServerCIDR=10.0.0.1/32 "$@"
}
for flavor in cilium kubernetes; do
  credential_api_network "$flavor" --set components.credential-api.enabled=true > "$test_directory/network-$flavor.yaml"
  grep -Eq 'app.kubernetes.io/name: credential-api' "$test_directory/network-$flavor.yaml"
  grep -Eq 'credential-isolated' "$test_directory/network-$flavor.yaml"
  credential_api_network "$flavor" --set components.credential-api.enabled=false > "$test_directory/network-off-$flavor.yaml"
  if grep -Eq 'app.kubernetes.io/name: credential-api' "$test_directory/network-off-$flavor.yaml"; then
    echo 'credential-api network permissions must be absent while disabled' >&2
    exit 1
  fi
  if [ "$flavor" = cilium ]; then
    want='[{"toEndpoints": [{"matchLabels": {"app.kubernetes.io/name": "credential-api", "io.kubernetes.pod.namespace": "credential-isolated"}}], "toPorts": [{"ports": [{"port": "8080", "protocol": "TCP"}]}]}]'
  else
    want='[{"ports": [{"port": 8080, "protocol": "TCP"}], "to": [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "credential-isolated"}}, "podSelector": {"matchLabels": {"app.kubernetes.io/name": "credential-api"}}}]}]'
  fi
  actual=$(manager_credential_api_egress "$test_directory/network-$flavor.yaml")
  if [ "$actual" != "$want" ]; then
    echo "agent-manager $flavor egress must reach only credential-api pods on TCP 8080, got $actual" >&2
    exit 1
  fi
  if [ "$(manager_credential_api_egress "$test_directory/network-off-$flavor.yaml")" != '[]' ]; then
    echo "agent-manager $flavor credential-api egress must be absent while credential-api is disabled" >&2
    exit 1
  fi
done
echo 'credential-api: opt-in component, dedicated namespace, host and identity derivation, removed values verified'

# No role carries a credential-api rule: the chart ships credential-api:manager, bound per namespace below.
"$helm_binary" template credential-test helm/agent-platform-connectivity --kube-context credential-api-validation \
  -f helm/agent-platform-connectivity/ci/ci-values.yaml --set components.credential-api.enabled=true \
  --set components.kagent.enabled=true > "$test_directory/roles.yaml"
if grep -q 'credential.giantswarm.io' "$test_directory/roles.yaml"; then
  echo 'no role of the connectivity chart may name credential.giantswarm.io' >&2
  exit 1
fi
# Where a credential may be sent is decided by RBAC on the objects that name it: no destination list, no
# policy that reads one.
if grep -Eq 'credential-destinations' "$test_directory/roles.yaml"; then
  echo 'nothing of the connectivity chart may name a credential-destinations list or its policies' >&2
  exit 1
fi

# agent-manager is bound to credential-api:manager while both run, by a RoleBinding in the platform's own
# Agent namespace only: the kagent namespace without the organizations, public-agents with them (the
# operator binds the organization namespaces). Never by a ClusterRoleBinding.
connectivity_directory="$(dirname "$chart_directory")/agent-platform-connectivity"
connectivity() {
  "$helm_binary" template credential-test "$connectivity_directory" --kube-context credential-api-validation \
    -f "$connectivity_directory/ci/test-full-stack-values.yaml" --set components.kagent.enabled=true \
    --set components.agent-manager.enabled=true --set global.domain=ci.example.com \
    --set global.identity.issuerUrl=https://dex.ci.example.com --set global.identity.clientId=muster \
    --set agent-manager.oauth.enabled=false "$@"
}
manager_bindings() {
  python3 -I - "$1" <<'PY'
import json, sys, yaml
for doc in yaml.safe_load_all(open(sys.argv[1], encoding="utf-8")):
    if doc and doc.get("kind") in ("RoleBinding", "ClusterRoleBinding") and doc["roleRef"]["name"] == "credential-api:manager":
        print(json.dumps([doc["kind"], doc["metadata"].get("namespace"), doc["subjects"]], sort_keys=True))
PY
}
connectivity --set components.credential-api.enabled=true > "$test_directory/connectivity-on.yaml"
want='["RoleBinding", "kagent", [{"kind": "ServiceAccount", "name": "agent-manager", "namespace": "default"}]]'
if [ "$(manager_bindings "$test_directory/connectivity-on.yaml")" != "$want" ]; then
  echo "without the organizations agent-manager must be bound to credential-api:manager in the kagent namespace only, got $(manager_bindings "$test_directory/connectivity-on.yaml")" >&2
  exit 1
fi
connectivity --set components.credential-api.enabled=true -f tests/fixtures/organizations-operator-values.yaml \
  --set agentPlatformOrganizations.enabled=true --set llmRouting.enabled=true --set kagent.fluxServiceAccountName=kagent-flux \
  --api-versions admissionregistration.k8s.io/v1/MutatingAdmissionPolicy > "$test_directory/connectivity-orgs.yaml"
want='["RoleBinding", "public-agents", [{"kind": "ServiceAccount", "name": "agent-manager", "namespace": "default"}]]'
if [ "$(manager_bindings "$test_directory/connectivity-orgs.yaml")" != "$want" ]; then
  echo "with the organizations agent-manager must be bound to credential-api:manager in public-agents only, got $(manager_bindings "$test_directory/connectivity-orgs.yaml")" >&2
  exit 1
fi
connectivity --set components.credential-api.enabled=false > "$test_directory/connectivity-off.yaml"
if [ -n "$(manager_bindings "$test_directory/connectivity-off.yaml")" ]; then
  echo 'no credential-api:manager binding without credential-api' >&2
  exit 1
fi
# credential-api is bound to credential-api:writer where agent-manager is bound to credential-api:manager:
# it writes the Secret of agent-manager's operation there by impersonating the person.
writer_bindings() {
  python3 -I - "$1" <<'PY'
import json, sys, yaml
for doc in yaml.safe_load_all(open(sys.argv[1], encoding="utf-8")):
    if doc and doc.get("kind") in ("RoleBinding", "ClusterRoleBinding") and doc["roleRef"]["name"] == "credential-api:writer":
        print(json.dumps([doc["kind"], doc["metadata"].get("namespace"), doc["subjects"]], sort_keys=True))
PY
}
for pair in "connectivity-on.yaml:kagent" "connectivity-orgs.yaml:public-agents"; do
  want="[\"RoleBinding\", \"${pair#*:}\", [{\"kind\": \"ServiceAccount\", \"name\": \"credential-api\", \"namespace\": \"agent-platform-credential-api\"}]]"
  if [ "$(writer_bindings "$test_directory/${pair%%:*}")" != "$want" ]; then
    echo "credential-api must be bound to credential-api:writer in ${pair#*:} only, got $(writer_bindings "$test_directory/${pair%%:*}")" >&2
    exit 1
  fi
done
if [ -n "$(writer_bindings "$test_directory/connectivity-off.yaml")" ]; then
  echo 'no credential-api:writer binding without credential-api' >&2
  exit 1
fi

# With the organizations on, the meta chart binds the managers that run beside credential-api
# (agent-manager, connector-manager) to credential-api:manager in the operator's additionalRoleBindings,
# one entry with every manager, and hands the same list to the connectivity release as
# credentialApi.managers, whose admission admits that binding (verify-organization-admission proves the
# admission on an API server).
meta_managers() {
  python3 -I - "$1" <<'PY'
import json, sys, yaml
bound = forwarded = writes = None
writer = []
for doc in yaml.safe_load_all(open(sys.argv[1], encoding="utf-8")):
    if doc and doc.get("kind") == "HelmRelease":
        values = doc["spec"].get("values") or {}
        if doc["metadata"]["name"] == "agent-platform-operator":
            bound = [[s["name"] for s in b["subjects"]] for b in values.get("additionalRoleBindings") or [] if b["clusterRoleName"] == "credential-api:manager"]
            writer = [[s["namespace"] + "/" + s["name"] for s in b["subjects"]] for b in values.get("additionalRoleBindings") or [] if b["clusterRoleName"] == "credential-api:writer"]
        if doc["metadata"]["name"] == "agent-platform-connectivity":
            api = values.get("credentialApi") or {}
            forwarded = [m["namespace"] + "/" + m["name"] for m in api.get("managers") or []]
            writes = api.get("namespace", "") + "/" + (api.get("serviceAccount") or {}).get("name", "") if api else None
print(json.dumps({"bound": bound, "forwarded": forwarded}, sort_keys=True))
if bound and writer != [["agent-platform-credential-api/credential-api"]]:
    sys.exit(f"the operator must bind credential-api's ServiceAccount to credential-api:writer beside the managers, got {writer}")
if not bound and writer:
    sys.exit(f"the operator binds credential-api:writer only beside managers, got {writer}")
if bound and writes != "agent-platform-credential-api/credential-api":
    sys.exit(f"the connectivity release must get credential-api's ServiceAccount, got {writes}")
PY
}
meta_orgs() {
  "$helm_binary" template credential-test "$chart_directory" --namespace agent-platform --kube-context credential-api-validation \
    -f "$chart_directory/ci/ci-values.yaml" --set components.flux.enabled=false \
    --set global.domain=platform.example.test --set global.identity.issuerUrl=https://dex.example.test \
    --set credential-api.installation=example --set components.kagent.enabled=true --set agentPlatformOrganizations.enabled=true \
    --set llmRouting.enabled=true --set kagent.fluxServiceAccountName=kagent-flux \
    --api-versions admissionregistration.k8s.io/v1/MutatingAdmissionPolicy "$@"
}
expect_managers() {
  local file=$1 want=$2 why=$3
  if [ "$(meta_managers "$file")" != "$want" ]; then
    echo "$why, got $(meta_managers "$file")" >&2
    exit 1
  fi
}
meta_orgs --set components.credential-api.enabled=true --set components.connector-manager.enabled=false > "$test_directory/meta-orgs.yaml"
expect_managers "$test_directory/meta-orgs.yaml" '{"bound": [["agent-manager", "model-manager"]], "forwarded": ["agent-platform/agent-manager", "agent-platform/model-manager"]}' \
  'with the organizations, agent-manager and credential-api on and connector-manager off, the operator must bind Agent Manager and Model Manager to credential-api:manager and the connectivity release must get it'
meta_orgs --set components.credential-api.enabled=true --set components.connector-manager.enabled=true > "$test_directory/meta-orgs-connectors.yaml"
expect_managers "$test_directory/meta-orgs-connectors.yaml" '{"bound": [["agent-manager", "connector-manager", "model-manager"]], "forwarded": ["agent-platform/agent-manager", "agent-platform/connector-manager", "agent-platform/model-manager"]}' \
  'with connector-manager on too, the operator must bind the three managers to credential-api:manager in one entry and the connectivity release must get both'
meta_orgs --set components.credential-api.enabled=false --set components.connector-manager.enabled=true > "$test_directory/meta-orgs-off.yaml"
expect_managers "$test_directory/meta-orgs-off.yaml" '{"bound": [], "forwarded": []}' \
  'without credential-api the operator must not bind credential-api:manager'
if out=$(meta_orgs --set components.credential-api.enabled=true --set-json 'credentialApi.managers=[{"namespace":"x","name":"y"}]' 2>&1); then
  echo 'an own credentialApi.managers must fail the render' >&2
  exit 1
fi
grep -q 'credentialApi.managers is set' <<<"$out"
if out=$(meta_orgs --set components.credential-api.enabled=true --set credentialApi.serviceAccount.name=other 2>&1); then
  echo 'an own credentialApi.serviceAccount.name must fail the render' >&2
  exit 1
fi
grep -q 'credentialApi.serviceAccount.name is set' <<<"$out"
if out=$(meta_orgs --set components.credential-api.enabled=true --set credentialApi.managerPort=8081 2>&1); then
  echo 'an own credentialApi.managerPort must fail the render' >&2
  exit 1
fi
grep -q 'credentialApi.managerPort is set' <<<"$out"
if out=$(meta_orgs --set components.credential-api.enabled=true --set components.connector-manager.enabled=true \
  --set connector-manager.serviceAccount.create=false 2>&1); then
  echo 'connector-manager.serviceAccount.create false without a name must fail the render' >&2
  exit 1
fi
grep -q 'connector-manager.serviceAccount.create is false without connector-manager.serviceAccount.name' <<<"$out"

# muster reads the key a connector names with its own ServiceAccount: with the organizations and muster
# on, the operator binds muster's ServiceAccount to muster-secret-reader (get on Secrets only) in every
# organization namespace, and the connectivity release gets the pair, renders the ClusterRole and admits
# the binding. Never cluster-wide.
muster_reader() {
  python3 -I - "$1" "$2" <<'PY'
import sys, yaml
pair = {"clusterRole": "muster-secret-reader", "serviceAccount": {"namespace": "agent-platform", "name": "muster"}}
bound = forwarded = False
for doc in yaml.safe_load_all(open(sys.argv[1], encoding="utf-8")):
    if doc and doc.get("kind") == "HelmRelease":
        values = doc["spec"].get("values") or {}
        if doc["metadata"]["name"] == "agent-platform-operator":
            bound = pair in [{"clusterRole": b["clusterRoleName"], "serviceAccount": {"namespace": sub["namespace"], "name": sub["name"]}} for b in values.get("additionalRoleBindings") or [] for sub in b["subjects"]]
        if doc["metadata"]["name"] == "agent-platform-connectivity":
            forwarded = (values.get("agentPlatformOrganizations") or {}).get("musterSecretReader") == pair
role = None
cluster_wide = False
if sys.argv[2]:
    for doc in yaml.safe_load_all(open(sys.argv[2], encoding="utf-8")):
        if not doc:
            continue
        if doc.get("kind") == "ClusterRole" and doc["metadata"]["name"] == "muster-secret-reader":
            role = doc["rules"]
        if doc.get("kind") == "ClusterRoleBinding" and doc["roleRef"]["name"] == "muster-secret-reader":
            cluster_wide = True
expected = [{"apiGroups": [""], "resources": ["secrets"], "verbs": ["get"]}]
print(f"{bound} {forwarded} {role == expected if sys.argv[2] else '-'} {cluster_wide}")
PY
}
connectivity --set components.credential-api.enabled=true -f tests/fixtures/organizations-operator-values.yaml \
  --set agentPlatformOrganizations.enabled=true --set llmRouting.enabled=true --set kagent.fluxServiceAccountName=kagent-flux \
  --set-json 'agentPlatformOrganizations.musterSecretReader={"clusterRole":"muster-secret-reader","serviceAccount":{"namespace":"agent-platform","name":"muster"}}' \
  --api-versions admissionregistration.k8s.io/v1/MutatingAdmissionPolicy > "$test_directory/connectivity-orgs-reader.yaml"
if grep -Eq 'name: muster-secret-reader' "$test_directory/connectivity-orgs.yaml"; then
  echo 'without agentPlatformOrganizations.musterSecretReader the connectivity chart must render no muster-secret-reader' >&2
  exit 1
fi
if [ "$(muster_reader "$test_directory/meta-orgs.yaml" "$test_directory/connectivity-orgs-reader.yaml")" != "True True True False" ]; then
  echo "with the organizations and muster on, the operator must bind muster to muster-secret-reader (get on Secrets only, never cluster-wide) and the connectivity release must get the pair, got $(muster_reader "$test_directory/meta-orgs.yaml" "$test_directory/connectivity-orgs-reader.yaml")" >&2
  exit 1
fi
meta_orgs --set components.credential-api.enabled=true --set components.muster.enabled=false > "$test_directory/meta-orgs-no-muster.yaml"
if [ "$(muster_reader "$test_directory/meta-orgs-no-muster.yaml" "")" != "False False - False" ]; then
  echo "without muster the operator must not bind muster-secret-reader, got $(muster_reader "$test_directory/meta-orgs-no-muster.yaml" "")" >&2
  exit 1
fi
if out=$(meta_orgs --set components.credential-api.enabled=true --set agentPlatformOrganizations.musterSecretReader.clusterRole=x 2>&1); then
  echo 'an own agentPlatformOrganizations.musterSecretReader must fail the render' >&2
  exit 1
fi
grep -q 'agentPlatformOrganizations.musterSecretReader is set' <<<"$out"

# An operation schema must be supported by both agent-manager and credential-api.
agent_manager_credentials() {
  python3 -I - "$1" <<'PY'
import json, sys, yaml
for doc in yaml.safe_load_all(open(sys.argv[1], encoding="utf-8")):
    if doc and doc.get("kind") == "HelmRelease" and doc["metadata"]["name"] == "agent-manager":
        print(json.dumps((doc["spec"].get("values") or {}).get("credentials", {}).get("apiURL", ""), sort_keys=True))
PY
}
# These floors sit below agent-platform.agentManager.agentChartV4Floor, which
# refuses the render first: a copy of the chart with the line floors at 2.0.0
# leaves the credential-api floor as the one the render reads.
manager_chart="$test_directory/line-floors/agent-platform"
mkdir -p "$test_directory/line-floors"
cp -r "$chart_directory" "$manager_chart"
sed -i -E 's/(define "agent-platform\.agentManager\.agentChartV[34]Floor" -\}\})[^{]*/\12.0.0/' "$manager_chart/templates/_helpers.tpl"
render_manager() {
  local floor=$1
  local next_major=$(( ${floor%%.*} + 1 ))
  shift
  "$helm_binary" template credential-test "$manager_chart" --kube-context credential-api-validation \
    -f "$chart_directory/ci/ci-values.yaml" --set components.flux.enabled=false \
    --set components.credential-api.enabled=true --set global.domain=platform.example.test \
    --set global.identity.issuerUrl=https://dex.example.test --set credential-api.installation=example \
    --set "components.agent-manager.versionRange=>=$floor <$next_major.0.0-0" "$@" > "$test_directory/agent-manager-floor.yaml"
  agent_manager_credentials "$test_directory/agent-manager-floor.yaml"
}
if [ "$(agent_manager_credentials "$test_directory/default.yaml")" != '""' ]; then
  echo 'agent-manager must not get credentials.apiURL while credential-api is disabled' >&2
  exit 1
fi
for floor in 4.9.0-rc.1 5.0.0-rc.40; do
  if [ "$(render_manager "$floor")" != '""' ]; then
    echo "agent-manager at $floor must not get credentials.apiURL" >&2
    exit 1
  fi
done
want='"http://credential-api.agent-platform-credential-api.svc:8081"'
for floor in 4.9.0-rc.2 4.10.0-0 5.0.0-rc.41; do
  actual=$(render_manager "$floor")
  if [ "$actual" != "$want" ]; then
    echo "agent-manager must call credential-api at its Service with floor $floor, got $actual" >&2
    exit 1
  fi
done
meta_orgs --set components.credential-api.enabled=true > "$test_directory/tenant-manager.yaml"
if [ "$(agent_manager_credentials "$test_directory/tenant-manager.yaml")" != "$want" ]; then
  echo 'agent-manager on its default versionRange must get credentials.apiURL with organizations enabled' >&2
  exit 1
fi
if [ "$(render_manager 4.9.0 --set agent-manager.credentials.apiURL=http://credential-api.custom.svc:8080)" != '"http://credential-api.custom.svc:8080"' ]; then
  echo 'an explicit agent-manager credentials.apiURL must take precedence' >&2
  exit 1
fi
if [ "$(render_manager 4.9.0 --set agent-manager.oauth.downstream.enabled=false)" != '""' ]; then
  echo 'agent-manager without downstream OAuth must not get credentials.apiURL' >&2
  exit 1
fi
# The chart-owned edge Gateway admits credential-api's route while the component is on, and only then.
connectivity_directory=${CONNECTIVITY_DIR:-helm/agent-platform-connectivity}
edge_namespaces() {
  python3 -I - "$1" <<'PY'
import json, sys, yaml
for doc in yaml.safe_load_all(open(sys.argv[1], encoding="utf-8")):
    if doc and doc.get("kind") == "Gateway":
        for listener in doc["spec"]["listeners"]:
            if listener["name"] == "https":
                print(json.dumps(listener["allowedRoutes"]["namespaces"]["selector"]["matchExpressions"][0]["values"]))
PY
}
for enabled in true false; do
  "$helm_binary" template credential-test "$connectivity_directory" --kube-context credential-api-validation \
    -f "$connectivity_directory/ci/test-edge-gateway-values.yaml" \
    --set components.credential-api.enabled="$enabled" > "$test_directory/edge-$enabled.yaml"
  admitted=$(edge_namespaces "$test_directory/edge-$enabled.yaml")
  if [ "$enabled" = true ] && ! grep -q '"agent-platform-credential-api"' <<<"$admitted"; then
    echo "the edge listener must admit credential-api's route while it is on, got $admitted" >&2
    exit 1
  fi
  if [ "$enabled" = false ] && grep -q '"agent-platform-credential-api"' <<<"$admitted"; then
    echo "the edge listener must not admit credential-api's namespace while it is off, got $admitted" >&2
    exit 1
  fi
done

for flavor in cilium kubernetes; do
  meta_orgs --set components.credential-api.enabled=true --set 'components.model-manager.versionRange=>=2.2.0-rc.8 <3.0.0' \
    --set networkPolicy.enabled=true --set networkPolicy.flavor="$flavor" \
    --set networkPolicy.kubernetes.apiServerCIDR=10.0.0.1/32 \
    --set model-manager.kagent.namespace=platform-models \
    --set model-manager.serviceAccount.name=model-writer --set credential-api.audience=model-credentials > "$test_directory/model-manager-$flavor.yaml"
  python3 -I - "$test_directory/model-manager-$flavor.yaml" "$flavor" "$test_directory/model-manager-connectivity.json" <<'PY'
import json, sys, yaml
releases = {
    obj["metadata"]["name"]: obj["spec"].get("values") or {}
    for obj in yaml.safe_load_all(open(sys.argv[1], encoding="utf-8"))
    if obj and obj.get("kind") == "HelmRelease"
}
manager = releases["model-manager"]
assert manager["credentials"] == {
    "apiURL": "http://credential-api.agent-platform-credential-api.svc:8081",
    "audience": "model-credentials",
}
policy = "ciliumNetworkPolicy" if sys.argv[2] == "cilium" else "networkPolicy"
assert any("credential-api" in json.dumps(rule) and "8081" in json.dumps(rule) for rule in manager[policy]["egress"])
connectivity = releases["agent-platform-connectivity"]["credentialApi"]
model_manager = {"name": "model-writer", "namespace": "agent-platform", "installationNamespace": "platform-models"}
assert model_manager in connectivity["managers"]
bindings = releases["agent-platform-operator"]["additionalRoleBindings"]
assert any(
    binding["clusterRoleName"] == "credential-api:manager" and
    {"kind": "ServiceAccount", "name": "model-writer", "namespace": "agent-platform"} in binding["subjects"]
    for binding in bindings
)
with open(sys.argv[3], "w", encoding="utf-8") as file:
    json.dump({"credentialApi": {"managers": [model_manager]}}, file)
PY
done
credential_api_network cilium --set components.credential-api.enabled=true \
  -f "$test_directory/model-manager-connectivity.json" \
  --show-only templates/credential-api-managers.yaml > "$test_directory/model-manager-binding.yaml"
grep -Eq '^  namespace: "?platform-models"?$' "$test_directory/model-manager-binding.yaml"
grep -Eq '^    name: "?model-writer"?$' "$test_directory/model-manager-binding.yaml"

# From credential-api 0.11 the manager API has a port of its own, 8081, which credential-api's NetworkPolicy
# opens only to the managers' namespaces. The managers' URL and egress follow the
# floor of components.credential-api.versionRange, and the meta chart derives networkPolicy.managerNamespaces;
# below 0.11 the managers stay on 8080 and credential-api gets no list, which its chart would refuse.
manager_port_view() {
  python3 -I - "$1" "$2" <<'PY'
import json, sys, yaml
releases = {
    obj["metadata"]["name"]: obj["spec"].get("values") or {}
    for obj in yaml.safe_load_all(open(sys.argv[1], encoding="utf-8"))
    if obj and obj.get("kind") == "HelmRelease"
}
policy = "ciliumNetworkPolicy" if sys.argv[2] == "cilium" else "networkPolicy"
model = releases["model-manager"]
print(json.dumps({
    "agent-manager": releases["agent-manager"]["credentials"]["apiURL"],
    "model-manager": model["credentials"]["apiURL"],
    "connector-manager": releases["connector-manager"]["credentials"]["apiURL"],
    "model-manager-egress": [rule for rule in model[policy]["egress"] if "credential-api" in json.dumps(rule)],
    "connectivity": releases["agent-platform-connectivity"]["credentialApi"]["managerPort"],
    "managerNamespaces": (releases["credential-api"].get("networkPolicy") or {}).get("managerNamespaces"),
}, sort_keys=True))
PY
}
manager_port_render() {
  meta_orgs --set components.credential-api.enabled=true --set components.connector-manager.enabled=true \
    --set 'components.model-manager.versionRange=>=2.2.0-rc.8 <3.0.0' \
    --set networkPolicy.enabled=true --set networkPolicy.kubernetes.apiServerCIDR=10.0.0.1/32 \
    --set model-manager.kagent.namespace=platform-models --set model-manager.serviceAccount.name=model-writer "$@"
}
for flavor in cilium kubernetes; do
  for range in ">=0.10.0 <0.11.0:8080" ">=0.11.0 <0.12.0:8081"; do
    port=${range##*:}
    manager_port_render --set networkPolicy.flavor="$flavor" --set "components.credential-api.versionRange=${range%:*}" > "$test_directory/manager-port.yaml"
    actual=$(manager_port_view "$test_directory/manager-port.yaml" "$flavor")
    python3 -I - "$actual" "$port" "$flavor" <<'PY'
import json, sys
view, port, flavor = json.loads(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
url = f"http://credential-api.agent-platform-credential-api.svc:{port}"
assert view["agent-manager"] == view["model-manager"] == view["connector-manager"] == url, f"the managers must call credential-api on {port}, got {view}"
assert view["connectivity"] == port, f"the connectivity release must get managerPort {port}, got {view}"
if flavor == "cilium":
    want = [{"toEndpoints": [{"matchLabels": {"app.kubernetes.io/name": "credential-api", "io.kubernetes.pod.namespace": "agent-platform-credential-api"}}], "toPorts": [{"ports": [{"port": str(port), "protocol": "TCP"}]}]}]
else:
    want = [{"ports": [{"port": port, "protocol": "TCP"}], "to": [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "agent-platform-credential-api"}}, "podSelector": {"matchLabels": {"app.kubernetes.io/name": "credential-api"}}}]}]
assert view["model-manager-egress"] == want, f"model-manager's {flavor} egress must reach credential-api on {port} only, got {view['model-manager-egress']}"
want = ["agent-platform"] if port == 8081 else None
assert view["managerNamespaces"] == want, f"credential-api's managerNamespaces must be {want}, got {view['managerNamespaces']}"
PY
  done
done
manager_port_render --set networkPolicy.flavor=cilium --set 'components.credential-api.versionRange=>=0.11.0 <0.12.0' \
  --set-json 'credential-api.networkPolicy.managerNamespaces=["own"]' > "$test_directory/manager-port-own.yaml"
if [ "$(python3 -I -c 'import json,sys; print(json.loads(sys.argv[1])["managerNamespaces"])' "$(manager_port_view "$test_directory/manager-port-own.yaml" cilium)")" != "['own']" ]; then
  echo "an own credential-api.networkPolicy.managerNamespaces must stand" >&2
  exit 1
fi
for flavor in cilium kubernetes; do
  credential_api_network "$flavor" --set components.credential-api.enabled=true --set credentialApi.managerPort=8081 > "$test_directory/network-8081-$flavor.yaml"
  if [ "$flavor" = cilium ]; then
    want='[{"toEndpoints": [{"matchLabels": {"app.kubernetes.io/name": "credential-api", "io.kubernetes.pod.namespace": "credential-isolated"}}], "toPorts": [{"ports": [{"port": "8081", "protocol": "TCP"}]}]}]'
  else
    want='[{"ports": [{"port": 8081, "protocol": "TCP"}], "to": [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "credential-isolated"}}, "podSelector": {"matchLabels": {"app.kubernetes.io/name": "credential-api"}}}]}]'
  fi
  actual=$(manager_credential_api_egress "$test_directory/network-8081-$flavor.yaml")
  if [ "$actual" != "$want" ]; then
    echo "agent-manager $flavor egress must follow credentialApi.managerPort, got $actual" >&2
    exit 1
  fi
done
echo 'credential-api: the managers call the manager port and credential-api admits their namespaces from 0.11'
