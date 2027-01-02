#!/usr/bin/env bash
# Package component charts from local checkouts and push them to the local
# registry VERIFY_LOCAL_CHARTS names (tests/localcharts.py), each at the floor of
# its components.<name>.versionRange and under its components.<name>.repository
# path, so a branch that pins a release not yet published runs its checks against
# what those checkouts render. Starts the registry (zot, container
# LOCAL_CHARTS_CONTAINER) when nothing answers there.
#
# Usage: VERIFY_LOCAL_CHARTS=127.0.0.1:5099 HELM=<helm> tests/local-charts.sh <chart dir>...
set -euo pipefail

registry="${VERIFY_LOCAL_CHARTS:?VERIFY_LOCAL_CHARTS=<host:port> names the local registry}"
helm="${VERIFY_REAL_HELM:-${HELM:-helm}}"
chart="${CHART_DIR:-helm/agent-platform}"
container="${LOCAL_CHARTS_CONTAINER:-agent-platform-local-charts}"
image="${LOCAL_CHARTS_IMAGE:-gsoci.azurecr.io/giantswarm/zot:v2.1.24}"

[ "$#" -gt 0 ] || { echo "usage: $0 <chart dir>..." >&2; exit 1; }

if ! curl -fs -o /dev/null "http://${registry}/v2/"; then
  podman run -d --name "${container}" -p "${registry}:5000" "${image}" >/dev/null
  for _ in $(seq 1 30); do
    curl -fs -o /dev/null "http://${registry}/v2/" && break
    sleep 1
  done
fi

out="$(mktemp -d)"
trap 'rm -rf "${out}"' EXIT

for dir in "$@"; do
  name="$(sed -n 's/^name: *//p' "${dir}/Chart.yaml")"
  repository="$(python3 -c 'import sys, yaml; print(yaml.safe_load(open(sys.argv[1]))["components"][sys.argv[2]]["repository"])' "${chart}/values.yaml" "${name}")"
  version="$(python3 tests/floors.py --chart "${chart}" floor "${name}")"
  path="${repository#oci://*/}"
  # A copy, so fetching the dependencies leaves the checkout as it is.
  src="${out}/src/${name}"
  mkdir -p "${out}/src"
  cp -r "${dir}" "${src}"
  if grep -q '^dependencies:' "${src}/Chart.yaml"; then
    "${helm}" dependency update "${src}" >/dev/null
  fi
  "${helm}" package "${src}" --version "${version}" -d "${out}" >/dev/null
  "${helm}" push "${out}/${name}-${version}.tgz" "oci://${registry}/${path}" --plain-http
done
