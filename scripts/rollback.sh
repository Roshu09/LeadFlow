#!/usr/bin/env bash
# Roll back with one command, then prove it worked.
#
#   scripts/rollback.sh        go back to the previous revision
#   scripts/rollback.sh 3      go back to revision 3 (see: helm history leadflow -n leadflow)
#
# What this undoes: the Deployments, Services and Ingress (so the old image
# versions run again). What it does NOT undo: database migrations. A rollback
# runs the old code against whatever schema the newer release left behind, which
# is why migrations must stay backward compatible (see NOTES.md).
set -euo pipefail
cd "$(dirname "$0")/.."

RELEASE=leadflow
NAMESPACE=leadflow
REVISION="${1:-}"

echo "==> release history before"
helm history "$RELEASE" --namespace "$NAMESPACE" --max 5

echo "==> rolling back${REVISION:+ to revision $REVISION}"
# Rollback does not run the migration hook, only upgrades and installs do.
helm rollback "$RELEASE" ${REVISION:+"$REVISION"} --namespace "$NAMESPACE" --wait --timeout 5m

echo "==> release history after"
helm history "$RELEASE" --namespace "$NAMESPACE" --max 5

VERSION="$(kubectl -n "$NAMESPACE" get deploy leadflow-api \
  -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="APP_VERSION")].value}')"
echo "==> verifying that version '$VERSION' is the one serving"
scripts/verify.sh "$VERSION"
