#!/usr/bin/env bash
# Prove which version is answering, from outside the cluster.
#
#   scripts/verify.sh <expected-version> [base-url]
#
# "Healthy" here means: the public /version route returns the version we just
# deployed, and both the UI and an API call work through the same entry point.
# The pipeline reuses this script.
set -euo pipefail

EXPECTED="${1:?usage: verify.sh <expected-version> [base-url]}"
BASE="${2:-${BASE_URL:-http://localhost:8080}}"
DEADLINE=$(( $(date +%s) + ${VERIFY_TIMEOUT:-90} ))

while :; do
  GOT="$(curl -fsS -m 3 "$BASE/version" 2>/dev/null | sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' || true)"
  if [ "$GOT" = "$EXPECTED" ]; then
    echo "OK: $BASE/version reports $GOT"
    break
  fi
  if [ "$(date +%s)" -ge "$DEADLINE" ]; then
    echo "FAIL: expected version '$EXPECTED' but $BASE/version returned '${GOT:-nothing}'" >&2
    exit 1
  fi
  sleep 2
done

curl -fsS -m 5 -o /dev/null "$BASE/" && echo "OK: UI answers at $BASE/"
curl -fsS -m 5 -o /dev/null "$BASE/api/stats" && echo "OK: API answers at $BASE/api/stats"
