#!/usr/bin/env bash
# Cross-implementation check: saezh (Nim) <-> Arrow C++ through archery.
set -euo pipefail
cd "$(dirname "$0")/.."

# Docker is the CI runtime; podman is a drop-in for local runs.
if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
  CT=docker
elif command -v podman >/dev/null 2>&1; then
  CT=podman
else
  echo "neither a running Docker daemon nor podman is available" >&2
  exit 1
fi

# CI builds the image itself with a layer cache and sets SKIP_IMAGE_BUILD=1.
if [[ -z ${SKIP_IMAGE_BUILD:-} ]]; then
  "$CT" build -t saezh/integration-tests -f ci/docker/integration.dockerfile .
fi

"$CT" run --rm \
  -e ARCHERY_INTEGRATION_WITH_EXTERNAL_LIBRARY=/tmp/saezh-lib \
  -e ARCHERY_INTEGRATION_EXTERNAL_LIBRARY_C_DATA_ARRAY_EXPORTER=true \
  -e ARCHERY_INTEGRATION_EXTERNAL_LIBRARY_C_DATA_ARRAY_IMPORTER=true \
  -e ARCHERY_INTEGRATION_EXTERNAL_LIBRARY_C_DATA_SCHEMA_EXPORTER=true \
  -e ARCHERY_INTEGRATION_EXTERNAL_LIBRARY_C_DATA_SCHEMA_IMPORTER=true \
  -e ARCHERY_INTEGRATION_EXTERNAL_LIBRARY_SUPPORTS_RELEASING_MEMORY=true \
  -e SAEZH_LIB_DIR=/tmp/saezh-lib \
  -v "$PWD":/workspace \
  -w /workspace \
  saezh/integration-tests \
  "nimble integrationLib && /arrow-integration/ci/scripts/integration_arrow.sh /arrow-integration /build"
