#!/usr/bin/env bash
# Build both images, load them into the local k3d cluster, and deploy with Helm.
#
#   scripts/deploy.sh            tag = short git SHA (unique per run if uncommitted changes exist,
#                                or local-<timestamp> when this is not a git checkout)
#   scripts/deploy.sh v2         tag = v2
#   SKIP_BUILD=1 scripts/deploy.sh v2   use images that already exist (the pipeline does this)
#
# The same chart is used by the pipeline; only the image source differs
# (there, images come from a registry instead of being loaded from this machine).
set -euo pipefail
cd "$(dirname "$0")/.."

CLUSTER=leadflow
NAMESPACE=leadflow
RELEASE=leadflow

TAG="${1:-}"
if [ -z "$TAG" ]; then
  if TAG="$(git rev-parse --short=7 HEAD 2>/dev/null)"; then
    # Uncommitted changes: make the tag unique so the rollout really happens.
    if [ -n "$(git status --porcelain)" ]; then
      TAG="${TAG}-dirty-$(date +%s)"
    fi
  else
    # Not a git checkout (for example, an unzipped copy): use a unique local tag.
    TAG="local-$(date +%s)"
  fi
fi

if [ "${SKIP_BUILD:-0}" = "1" ]; then
  # The pipeline sets this: the images were built and pushed by an earlier job
  # and are already in Docker under these names.
  echo "==> SKIP_BUILD=1: using the images already present, tag: $TAG"
else
  echo "==> building images, tag: $TAG"
  # --provenance/--sbom=false: BuildKit would otherwise attach attestation
  # manifests that "k3d image import" cannot load into the cluster.
  docker build --provenance=false --sbom=false -t "leadflow-api:$TAG" --build-arg APP_VERSION="$TAG" backend
  docker build --provenance=false --sbom=false -t "leadflow-web:$TAG" frontend
fi

echo "==> loading images into cluster '$CLUSTER'"
k3d image import "leadflow-api:$TAG" "leadflow-web:$TAG" --cluster "$CLUSTER"

echo "==> helm upgrade --install (release '$RELEASE')"
# --atomic: if anything fails (migration, rollout, probes), Helm rolls back to the
# previous revision by itself. The namespace is owned by Terraform, so no --create-namespace.
# Optional extra Helm arguments, for example: HELM_EXTRA_ARGS="--set api.replicas=3"
read -r -a EXTRA <<< "${HELM_EXTRA_ARGS:-}"
helm upgrade --install "$RELEASE" deploy/helm/leadflow \
  --namespace "$NAMESPACE" \
  --set version="$TAG" \
  --set api.image.tag="$TAG" \
  --set web.image.tag="$TAG" \
  --atomic --wait --timeout 5m \
  --history-max 10 \
  ${EXTRA[@]+"${EXTRA[@]}"}

echo "==> verifying through the ingress"
scripts/verify.sh "$TAG"
