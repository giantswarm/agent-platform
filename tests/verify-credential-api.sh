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
echo 'credential-api: opt-in component, dedicated namespace, host and identity derivation verified'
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
