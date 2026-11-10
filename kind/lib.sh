#!/usr/bin/env bash
# Shared helpers for the local two-plane substrate.
#
# These live here rather than inline in up.sh so that kind/lib_test.sh can
# exercise the real code with no cluster at all. A readiness gate that is only
# ever tested by standing up a cluster is a readiness gate that is never tested.

# deploy_status prints one line per Deployment in a namespace:
#
#   <name> <desired replicas> <ready replicas>
#
# The third field is absent when no replica is ready, because the API server
# omits status.readyReplicas at zero rather than writing 0.
#
# Overridden by the test to feed in fixtures. kubectl's jsonpath printer allows
# missing keys, so an unready Deployment yields a two-field line instead of an
# error.
deploy_status() {
  local ctx="$1" ns="$2"
  kubectl --context "$ctx" -n "$ns" get deploy -o \
    'jsonpath={range .items[*]}{.metadata.name}{" "}{.spec.replicas}{" "}{.status.readyReplicas}{"\n"}{end}' \
    2>&1
}

# wait_deployments_ready <context> <namespace> <timeout seconds>
#
# Waits until every Deployment in the namespace has its full complement of ready
# replicas, by polling status rather than `kubectl wait --for=condition=Available`.
#
# Both read the same truth; polling is here for what it reports. `kubectl wait`
# prints one line per Deployment that says only "timed out waiting for the
# condition", which is the same text whether the workload is unready, the watch
# delivered nothing, or the namespace is empty. This names the Deployments still
# pending, every 30 seconds, which is what turns a hang into a diagnosis.
#
# READ THE READY REPLICAS, NOT THE POD LISTING. `kubectl get pods` shows READY
# 1/1 when every container reports ready, while status.readyReplicas counts pods
# whose PodReady CONDITION is true -- and those diverge. When a node goes
# NotReady the node-lifecycle controller sets PodReady false and leaves the
# container statuses alone, so four pods can read "1/1 Running, 0 restarts"
# while their Deployments have zero ready replicas. That is a real plane with no
# admission control, and it is why this gate believes the Deployment over the
# friendlier-looking pod listing.
wait_deployments_ready() {
  local ctx="$1" ns="$2" timeout="$3"
  local deadline=$(( $(date +%s) + timeout )) notready raw rc last_report=0 now
  while :; do
    # Keep the query's failure separate from its result. Discarding the error
    # and reading the empty output would make an unreachable API server look
    # like a namespace with nothing unready in it -- a readiness gate that
    # passes precisely when it cannot see the cluster.
    #
    # The read has to be the `if` condition: under `set -e` a plain assignment
    # from a failing command substitution exits the shell immediately, so an
    # `rc=$?` on the next line would never run.
    if raw="$(deploy_status "$ctx" "$ns")"; then
      rc=0
    else
      rc=$?
    fi
    if (( rc != 0 )); then
      notready="(cannot read deployments: ${raw%%$'\n'*})"
    else
      notready="$(awk '$2 == 0 { next } $3 == "" || $3 != $2 { print $1 }' <<<"$raw")"
      if [[ -z "$notready" ]]; then
        return 0
      fi
    fi
    now="$(date +%s)"
    if (( now >= deadline )); then
      echo "    still not ready: $(tr '\n' ' ' <<<"$notready")" >&2
      return 1
    fi
    if (( now - last_report >= 30 )); then
      echo "    waiting on: $(tr '\n' ' ' <<<"$notready")"
      last_report="$now"
    fi
    sleep 5
  done
}
