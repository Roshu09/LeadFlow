#!/usr/bin/env bash
# Record the release-safety evidence as plain text logs in docs/proof/.
# Takes about 20 minutes. Needs the cluster from scripts/up.sh and a deployed release.
#
#   bash scripts/record-proof.sh
#
# The logs contain no secrets: they show versions, pod states and load-test totals.
set -euo pipefail
cd "$(dirname "$0")/.."

mkdir -p docs/proof
export BUILDKIT_PROGRESS=quiet   # keep image build noise out of the logs

record() { # $1 = log name, rest = command
  local name="$1"; shift
  echo "################ $name"
  { echo "# $name"; echo "# recorded $(date -u +%Y-%m-%dT%H:%M:%SZ)"; "$@"; } 2>&1 | tee "docs/proof/$name.txt"
}

release_then_rollback() {
  echo "==> a normal release"
  bash scripts/deploy.sh "rollback-demo-$(date +%s)"
  echo
  echo "==> now one command to go back to the previous version"
  bash scripts/rollback.sh
}

record 1-release-under-load       bash scripts/prove.sh rollout
record 2-failed-release           bash scripts/prove.sh failed-release
record 3-control-without-safety   bash scripts/prove.sh unsafe
record 4-release-and-rollback     release_then_rollback

echo
echo "Done. Logs are in docs/proof/. Commit them: git add docs/proof"
