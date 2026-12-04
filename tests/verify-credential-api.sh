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
grep -Eq 'kubernetesAudience: dex-k8s-authenticator' "$test_directory/enabled.yaml"
grep -Eq 'semver: ">=0.7.0 <0.8.0-0"' "$test_directory/enabled.yaml"
# The platform Valkey's full Service name: credential-api runs in its own namespace.
grep -Eq 'address: muster-valkey\.[a-z0-9-]+\.svc:6379' "$test_directory/enabled.yaml"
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
if grep -Eq 'address: muster-valkey' "$test_directory/no-valkey.yaml"; then
  echo 'credential-api must not be pointed at a platform Valkey that is off' >&2
  exit 1
fi
# credential-api serves a namespace selector and keeps no list of managers or owners: RBAC decides.
release_values() {
  python3 -I - "$1" <<'PY'
import json, sys, yaml
for doc in yaml.safe_load_all(open(sys.argv[1], encoding="utf-8")):
    if doc and doc.get("kind") == "HelmRelease" and doc["metadata"]["name"] == "credential-api":
        print(json.dumps(doc["spec"]["values"], sort_keys=True))
PY
}
selector() {
  release_values "$1" | python3 -I -c 'import json, sys; print(json.dumps(json.load(sys.stdin).get("namespaceSelector"), sort_keys=True))'
}
for removed in managers tenancy platformNamespace ownerLabels listingAccess; do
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
want='{"matchLabels": {"kubernetes.io/metadata.name": "kagent"}}'
if [ "$(selector "$test_directory/enabled.yaml")" != "$want" ]; then
  echo "without organizations credential-api must serve the kagent namespace, got $(selector "$test_directory/enabled.yaml")" >&2
  exit 1
fi
"$helm_binary" template credential-test "$chart_directory" --kube-context credential-api-validation \
  -f "$chart_directory/ci/ci-values.yaml" --set components.flux.enabled=false \
  --set components.credential-api.enabled=true --set global.domain=platform.example.test \
  --set global.identity.issuerUrl=https://dex.example.test --set credential-api.installation=example \
  --set agentPlatformOrganizations.enabled=true --set llmRouting.enabled=true --set kagent.fluxServiceAccountName=kagent-flux \
  --api-versions admissionregistration.k8s.io/v1/MutatingAdmissionPolicy > "$test_directory/organizations.yaml"
want='{"matchExpressions": [{"key": "agent-platform.giantswarm.io/organization", "operator": "Exists"}]}'
if [ "$(selector "$test_directory/organizations.yaml")" != "$want" ]; then
  echo "with organizations credential-api must serve the organization namespaces, got $(selector "$test_directory/organizations.yaml")" >&2
  exit 1
fi
"$helm_binary" template credential-test "$chart_directory" --kube-context credential-api-validation \
  -f "$chart_directory/ci/ci-values.yaml" --set components.flux.enabled=false \
  --set components.credential-api.enabled=true --set global.domain=platform.example.test \
  --set global.identity.issuerUrl=https://dex.example.test --set credential-api.installation=example \
  --set 'credential-api.namespaceSelector.matchLabels.team=a' > "$test_directory/own-selector.yaml"
if [ "$(selector "$test_directory/own-selector.yaml")" != '{"matchLabels": {"team": "a"}}' ]; then
  echo "an own credential-api.namespaceSelector must stand, got $(selector "$test_directory/own-selector.yaml")" >&2
  exit 1
fi
grep -Eq 'auditCapacity: 2000' "$test_directory/enabled.yaml"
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

for flavor in cilium kubernetes; do
  "$helm_binary" template credential-test helm/agent-platform-connectivity --kube-context credential-api-validation \
    -f helm/agent-platform-connectivity/ci/ci-values.yaml --set components.credential-api.enabled=true \
    --set credentialApi.namespace=credential-isolated --set networkPolicy.flavor="$flavor" \
    --set networkPolicy.kubernetes.apiServerCIDR=10.0.0.1/32 > "$test_directory/network-$flavor.yaml"
  grep -Eq 'app.kubernetes.io/name: credential-api' "$test_directory/network-$flavor.yaml"
  grep -Eq 'credential-isolated' "$test_directory/network-$flavor.yaml"
  "$helm_binary" template credential-test helm/agent-platform-connectivity --kube-context credential-api-validation \
    -f helm/agent-platform-connectivity/ci/ci-values.yaml --set components.credential-api.enabled=false \
    --set networkPolicy.flavor="$flavor" --set networkPolicy.kubernetes.apiServerCIDR=10.0.0.1/32 > "$test_directory/network-off-$flavor.yaml"
  if grep -Eq 'app.kubernetes.io/name: credential-api' "$test_directory/network-off-$flavor.yaml"; then
    echo 'credential-api network permissions must be absent while disabled' >&2
    exit 1
  fi
done
# The listing: agent-platform:user, editor and admin list credentials while credential-api is on;
# agent-platform:platform-user, every person of the platform's namespaces, does not.
listing_roles() {
  python3 -I - "$1" <<'PY'
import sys, yaml
for doc in yaml.safe_load_all(open(sys.argv[1], encoding="utf-8")):
    if doc and doc.get("kind") == "ClusterRole" and any(
            r.get("apiGroups") == ["credential.giantswarm.io"] and r.get("resources") == ["credentials"] and r.get("verbs") == ["list"]
            for r in doc.get("rules") or []):
        print(doc["metadata"]["name"])
PY
}
"$helm_binary" template credential-test helm/agent-platform-connectivity --kube-context credential-api-validation \
  -f helm/agent-platform-connectivity/ci/ci-values.yaml --set components.credential-api.enabled=true \
  --set components.kagent.enabled=true > "$test_directory/listing.yaml"
if [ "$(listing_roles "$test_directory/listing.yaml" | sort | tr '\n' ' ')" != 'agent-platform:admin agent-platform:editor agent-platform:user ' ]; then
  echo "list on credentials must be in agent-platform:user, editor and admin only, got $(listing_roles "$test_directory/listing.yaml" | tr '\n' ' ')" >&2
  exit 1
fi
"$helm_binary" template credential-test helm/agent-platform-connectivity --kube-context credential-api-validation \
  -f helm/agent-platform-connectivity/ci/ci-values.yaml --set components.credential-api.enabled=false \
  --set components.kagent.enabled=true > "$test_directory/listing-off.yaml"
if [ -n "$(listing_roles "$test_directory/listing-off.yaml")" ]; then
  echo 'no role may list credentials while credential-api is off' >&2
  exit 1
fi
echo 'credential-api: opt-in component, dedicated namespace, host, identity and namespace selector derivation, removed values and listing rule verified'
