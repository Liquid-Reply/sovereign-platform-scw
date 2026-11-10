#!/usr/bin/env bash
# Tests kind/lib.sh with no cluster, so it runs in CI.
#
# It sources the real helper and replaces only deploy_status, the one function
# that talks to a cluster. The logic under test is therefore the logic that
# ships, not a copy of it.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
# shellcheck source=lib.sh
source ./lib.sh

FIXTURE=""
FAIL_READ=0

# Replaces the cluster read. Exits non-zero when FAIL_READ is set, standing in
# for an unreachable API server.
deploy_status() {
  if (( FAIL_READ )); then
    echo "Unable to connect to the server: dial tcp 127.0.0.1:58603: connect: connection refused"
    return 1
  fi
  printf '%s' "$FIXTURE"
}

fail=0
out=""

run() { # label expected_rc
  local label="$1" want="$2" rc=0
  out="$(wait_deployments_ready ctx ns 1 2>&1)" || rc=$?
  if [[ "$rc" != "$want" ]]; then
    printf 'FAIL %s: rc=%s want=%s\n%s\n' "$label" "$rc" "$want" "$out"
    fail=1
  else
    printf 'ok   %s (rc=%s)\n' "$label" "$rc"
  fi
}

asserts() { # label pattern
  if grep -q "$2" <<<"$out"; then
    printf 'ok   %s\n' "$1"
  else
    printf 'FAIL %s -- output was: %s\n' "$1" "$out"
    fail=1
  fi
}

refutes() { # label pattern
  if grep -q "$2" <<<"$out"; then
    printf 'FAIL %s -- output was: %s\n' "$1" "$out"
    fail=1
  else
    printf 'ok   %s\n' "$1"
  fi
}

# 1. Every Deployment ready. This is the case `kubectl wait` got wrong against a
#    long-paused cluster: four controllers 1/1, zero restarts, and a watch that
#    never fired.
FIXTURE=$'kyverno-admission-controller 1 1\nkyverno-background-controller 1 1\nkyverno-cleanup-controller 1 1\nkyverno-reports-controller 1 1\n'
run "all ready returns immediately" 0

# 2. status.readyReplicas is omitted at zero, which must read as unready rather
#    than as "field equals desired".
FIXTURE=$'kyverno-admission-controller 1 1\nkyverno-background-controller 1\n'
run "absent readyReplicas is unready" 1
asserts "names the unready Deployment" 'kyverno-background-controller'
refutes "does not name a ready one" 'kyverno-admission-controller'

# 3. Partially rolled out.
FIXTURE=$'multi 3 2\n'
run "2 of 3 ready is unready" 1

# 4. A Deployment deliberately scaled to zero is ready, not hung forever.
FIXTURE=$'scaled-down 0\nother 1 1\n'
run "zero desired replicas is ready" 0

# 5. An empty namespace is vacuously ready.
FIXTURE=""
run "no Deployments is ready" 0

# 6. The one that matters: an unreadable cluster must not look ready, and the
#    failing read must not kill the script through set -e.
FAIL_READ=1
run "unreadable cluster fails closed" 1
asserts "reports the read failure, not a workload" 'cannot read deployments'
FAIL_READ=0

if (( fail )); then
  echo "FAILED"
  exit 1
fi
echo "kind/lib.sh OK"
