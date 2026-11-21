#!/usr/bin/env bash
# Release-safety proofs. Each scenario sends steady traffic through the public
# entry point (k6, scripts/loadtest.js) while something happens to the system,
# then reports whether a single request failed.
#
#   scripts/prove.sh rollout          a normal release under load
#                                     expect: 0 failed requests
#   scripts/prove.sh failed-release   a release whose pods can never start
#                                     expect: Helm rolls back by itself, 0 failed requests
#   scripts/prove.sh unsafe           CONTROL EXPERIMENT: the same broken release as above, but
#                                     with the safety settings removed (maxUnavailable 2,
#                                     no surge, no preStop delay)
#                                     expect: failed requests. This shows the test
#                                     can fail, so a clean result above means something.
#
# Needs: docker, helm, kubectl, curl, the cluster from scripts/up.sh, and a
# release already deployed with scripts/deploy.sh.
# Tunables (environment): BASE_URL, RATE (requests/s), LOAD_SECONDS, WARMUP_SECONDS.
set -euo pipefail
cd "$(dirname "$0")/.."

SCENARIO="${1:-}"
BASE="${BASE_URL:-http://localhost:8080}"
export BASE_URL="$BASE"
RATE="${RATE:-40}"
WARMUP="${WARMUP_SECONDS:-15}"
NAMESPACE=leadflow
RELEASE=leadflow
K6_IMAGE="${K6_IMAGE:-grafana/k6:1.0.0}"

K6_PID=""
K6_LOG=""

usage() {
  echo "usage: scripts/prove.sh rollout | failed-release | unsafe" >&2
  exit 2
}

current_version() {
  kubectl -n "$NAMESPACE" get deploy leadflow-api \
    -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="APP_VERSION")].value}'
}

preflight() {
  if ! curl -fsS -m 5 "$BASE/version" >/dev/null 2>&1; then
    echo "Nothing answers at $BASE/version. Deploy first: bash scripts/deploy.sh" >&2
    exit 1
  fi
  docker pull -q "$K6_IMAGE" >/dev/null
}

start_load() { # $1 = how long the load runs, in seconds
  K6_LOG="$(mktemp)"
  echo "==> starting load: $RATE requests/s for ${1}s against $BASE"
  docker run --rm -i --network host \
    -e BASE_URL="$BASE" -e RATE="$RATE" -e DURATION="${1}s" \
    "$K6_IMAGE" run - < scripts/loadtest.js > "$K6_LOG" 2>&1 &
  K6_PID=$!
}

stop_load() { # safety net if the script is interrupted or fails midway
  if [ -n "$K6_PID" ] && kill -0 "$K6_PID" 2>/dev/null; then
    kill "$K6_PID" 2>/dev/null || true
  fi
}
trap stop_load EXIT

# Waits for the load test to end and sets LOAD_CODE: 0 = no request failed,
# 99 = at least one failed, anything else = the load test itself broke.
finish_load() {
  LOAD_CODE=0
  wait "$K6_PID" || LOAD_CODE=$?
  K6_PID=""
  echo
  echo "==> load test summary (k6)"
  tail -n 40 "$K6_LOG"
  echo
}

warn_if_load_too_short() { # $1 = seconds the release took, $2 = load length
  if [ $(( WARMUP + $1 + 5 )) -gt "$2" ]; then
    echo "WARNING: the load ended before the release finished, so the proof is incomplete."
    echo "         Re-run with a longer LOAD_SECONDS (for example LOAD_SECONDS=$(( $2 + 90 )))."
  fi
}

expect_clean() { # the scenarios where no request may fail
  case "$LOAD_CODE" in
    0)  echo "PASS: $1 caused 0 failed requests." ;;
    99) echo "FAIL: requests failed during $1." >&2; exit 1 ;;
    *)  echo "ERROR: the load test itself failed (exit $LOAD_CODE). See the summary above." >&2; exit 2 ;;
  esac
}

scenario_rollout() {
  local load="${LOAD_SECONDS:-200}" before tag t0 took
  before="$(current_version)"
  tag="proof-$(date +%s)"
  echo "==> version before: $before   new version: $tag"
  start_load "$load"
  echo "==> ${WARMUP}s of steady traffic before the release"
  sleep "$WARMUP"
  t0=$(date +%s)
  bash scripts/deploy.sh "$tag"
  took=$(( $(date +%s) - t0 ))
  echo "==> release finished in ${took}s"
  warn_if_load_too_short "$took" "$load"
  finish_load
  expect_clean "a release from $before to $tag"
}

scenario_failed_release() {
  local load="${LOAD_SECONDS:-210}" before rc=0
  before="$(current_version)"
  echo "==> version before: $before"
  start_load "$load"
  echo "==> ${WARMUP}s of steady traffic before the release"
  sleep "$WARMUP"
  echo "==> releasing a broken version: the API pods get a memory limit of 8Mi and cannot start"
  echo "    (the migration job is unaffected, so the release gets past that gate and fails during the rollout)"
  helm upgrade "$RELEASE" deploy/helm/leadflow --namespace "$NAMESPACE" \
    --set version="broken-release" \
    --set api.image.tag="$before" --set web.image.tag="$before" \
    --set api.resources.requests.memory=4Mi --set api.resources.limits.memory=8Mi \
    --atomic --wait --timeout 120s || rc=$?
  echo
  if [ "$rc" -eq 0 ]; then
    echo "ERROR: the broken release was accepted; the scenario did not behave as designed." >&2
    exit 2
  fi
  echo "==> Helm refused the release (exit $rc) and, because of --atomic, rolled it back."
  echo "==> release history"
  helm history "$RELEASE" --namespace "$NAMESPACE" --max 4
  echo "==> API pods now"
  kubectl -n "$NAMESPACE" get pods -l app.kubernetes.io/name=leadflow-api
  echo "==> is the old version still serving?"
  scripts/verify.sh "$before" "$BASE"
  finish_load
  expect_clean "the failed release (which Helm rolled back)"
}

scenario_unsafe() {
  local load="${LOAD_SECONDS:-260}" before baseline_rev rc=0
  echo "==> CONTROL EXPERIMENT: the same broken release as 'failed-release', but with the safety settings removed"
  echo "==> first, deploying a known-good baseline with the safe settings"
  bash scripts/deploy.sh
  before="$(current_version)"
  start_load "$load"
  echo "==> ${WARMUP}s of steady traffic before the release"
  sleep "$WARMUP"
  baseline_rev="$(helm history "$RELEASE" --namespace "$NAMESPACE" --max 1 -o json | sed -n 's/.*"revision":\([0-9]*\).*/\1/p')"
  echo "==> baseline is revision $baseline_rev"
  echo "==> releasing the broken version with rollout.maxUnavailable=2, maxSurge=0, preStop=0"
  echo "    (both old pods are removed before any new pod is ready, and the new pods can never start)"
  helm upgrade "$RELEASE" deploy/helm/leadflow --namespace "$NAMESPACE" \
    --set version="broken-release" \
    --set api.image.tag="$before" --set web.image.tag="$before" \
    --set api.resources.requests.memory=4Mi --set api.resources.limits.memory=8Mi \
    --set rollout.maxUnavailable=2 --set rollout.maxSurge=0 \
    --set api.preStopSleepSeconds=0 --set web.preStopSleepSeconds=0 \
    --atomic --wait --timeout 120s || rc=$?
  echo
  if [ "$rc" -eq 0 ]; then
    echo "==> Helm ACCEPTED the broken release. Its --wait treats a Deployment as ready once"
    echo "    available >= replicas - maxUnavailable, which is 2 - 2 = 0 here, so it waited for nothing"
    echo "    and --atomic could not roll back. With maxUnavailable=0 it would have caught this."
    echo "==> letting the outage run for 40s under load, then rolling back by hand"
    sleep 40
    kubectl -n "$NAMESPACE" get pods -l app.kubernetes.io/name=leadflow-api
    helm rollback "$RELEASE" "$baseline_rev" --namespace "$NAMESPACE" --wait --timeout 5m
  else
    echo "==> Helm gave up (exit $rc) and rolled back to the baseline"
  fi
  scripts/verify.sh "$before" "$BASE"
  finish_load
  case "$LOAD_CODE" in
    99) echo "EXPECTED: requests failed without the safety settings, while the identical release with them"
        echo "          caused none ('prove.sh failed-release'). The test can detect downtime, so the clean"
        echo "          results are meaningful." ;;
    0)  echo "UNEXPECTED: no request failed even without the safety settings. The test may be too weak." >&2
        exit 1 ;;
    *)  echo "ERROR: the load test itself failed (exit $LOAD_CODE)." >&2; exit 2 ;;
  esac
}

[ -n "$SCENARIO" ] || usage
case "$SCENARIO" in
  rollout|failed-release|unsafe) ;;
  *) usage ;;
esac
preflight
case "$SCENARIO" in
  rollout)        scenario_rollout ;;
  failed-release) scenario_failed_release ;;
  unsafe)         scenario_unsafe ;;
esac
