#!/usr/bin/env bash
# Stand up the same topology locally: two data planes, two jurisdictions.
#
# The manifests applied here are byte-identical to the ones Terraform's target
# applies on Scaleway -- crds/, policies/ and planes/ are shared. Only the
# substrate differs. That is what makes the demo reproducible for a reader who
# has no Scaleway account.
#
# Deliberately NOT Terraform. Managing kind through Terraform adds a provider
# dependency and buys nothing: there is no cloud API to reconcile against.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KYVERNO_VERSION="${KYVERNO_VERSION:-v1.13.2}"
# Raise this on a slow machine, or when a long-lived cluster is resettling after
# the container runtime restarted and all four Kyverno controllers come back at
# once.
# Seconds, not a kubectl duration: the readiness check below polls.
KYVERNO_WAIT="${KYVERNO_WAIT:-300}"
PLANES=(fr nl)

for bin in kind kubectl; do command -v "$bin" >/dev/null || { echo "need $bin" >&2; exit 2; }; done

# wait_deployments_ready lives in lib.sh so kind/lib_test.sh can exercise it
# without a cluster. See the comment there for why it polls instead of using
# `kubectl wait`.
# shellcheck source=lib.sh
source "$ROOT/kind/lib.sh"

for j in "${PLANES[@]}"; do
  echo "==> plane $j"
  kind get clusters 2>/dev/null | grep -qx "sov-$j" || kind create cluster --name "sov-$j"
  CTX="kind-sov-$j"

  echo "    kyverno $KYVERNO_VERSION"
  kubectl --context "$CTX" apply --server-side -f \
    "https://github.com/kyverno/kyverno/releases/download/${KYVERNO_VERSION}/install.yaml"
  if ! wait_deployments_ready "$CTX" kyverno "$KYVERNO_WAIT"; then
    echo
    echo "  !! Kyverno did not become available in plane $j within ${KYVERNO_WAIT}s."
    echo "     Without it NO residency policy is enforced, so this stops here"
    echo "     rather than leaving a plane that looks ready and admits anything."
    echo
    # The node first: a NotReady node is the usual reason a Deployment has no
    # ready replicas while its pods look fine.
    echo "  -- nodes --"
    kubectl --context "$CTX" get nodes || true
    echo
    # Print the PodReady CONDITION, not just the pod listing. `get pods` shows
    # READY 1/1 off container readiness, which stays true after the
    # node-lifecycle controller has set PodReady false -- so the plain listing
    # says "1/1 Running, 0 restarts" about pods that count for nothing. The
    # PODREADY column below is the one the Deployment counts.
    echo "  -- pods (PODREADY is what readyReplicas counts) --"
    kubectl --context "$CTX" -n kyverno get pods -o \
      'custom-columns=NAME:.metadata.name,PHASE:.status.phase,PODREADY:.status.conditions[?(@.type=="Ready")].status,CONTAINERS:.status.containerStatuses[*].ready,NODE:.spec.nodeName' \
      || true
    echo
    echo "  -- recent events --"
    kubectl --context "$CTX" -n kyverno get events \
      --sort-by=.lastTimestamp 2>/dev/null | tail -20 || true
    echo
    echo "     If PODREADY is False while CONTAINERS is true, the node flapped"
    echo "     and the pods were marked unready; they do not recover on their"
    echo "     own. If a node is NotReady, fix that first. In order:"
    echo
    echo "       kubectl --context $CTX get nodes"
    echo "       kubectl --context $CTX -n kyverno delete pod --all   # re-create them"
    echo "       KYVERNO_WAIT=600 make kind-up                        # if merely slow"
    echo "       ./kind/down.sh && make kind-up-full   # last resort, rebuilds both planes"
    exit 1
  fi

  echo "    plane identity (jurisdiction=$j)"
  kubectl --context "$CTX" apply -f "$ROOT/planes/$j/plane-identity.yaml"

  echo "    tenant CRD"
  kubectl --context "$CTX" apply -f "$ROOT/crds/tenant.yaml"

  # Kyverno resolves every kind named in a policy to a real GVR before it will
  # admit the policy. residency-secretstore.yaml names ExternalSecret, so the
  # type has to exist first or the policy is rejected outright.
  echo "    ExternalSecret stub (so residency-secretstore can be admitted)"
  kubectl --context "$CTX" apply -f "$ROOT/kind/crds/externalsecret-stub.yaml"
  kubectl --context "$CTX" wait --for condition=established --timeout=60s \
    crd/externalsecrets.external-secrets.io

  echo "    residency policies"
  kubectl --context "$CTX" apply -f "$ROOT/policies/"
  kubectl --context "$CTX" wait --for=condition=Ready --timeout=120s clusterpolicy --all

  # The ONE identity the integrity policy excludes, with the rights it needs.
  #
  # Applied whether or not the agent image exists, for two reasons: the demo
  # impersonates this ServiceAccount to show that the label has exactly one
  # writer, and a plane whose only exempted identity has no RBAC would refuse
  # that write from RBAC rather than from policy -- which looks like the same
  # denial and proves something entirely different.
  echo "    sovereignty-system identity and RBAC"
  kubectl --context "$CTX" create namespace sovereignty-system \
    --dry-run=client -o yaml | kubectl --context "$CTX" apply -f -
  kubectl --context "$CTX" apply -f "$ROOT/reconciler/deploy/rbac.yaml"

  # The in-plane reconciler, if an image is available. Build and load it with
  # `make reconciler-kind-load`; without it the planes still demonstrate every
  # denial, they just do not continuously project labels.
  if [[ -n "${RECONCILER_IMAGE:-}" ]]; then
    echo "    in-plane reconciler ($RECONCILER_IMAGE)"
    applied="$(sed "s|image: .*|image: $RECONCILER_IMAGE|" \
      "$ROOT/reconciler/deploy/deployment.yaml" \
      | kubectl --context "$CTX" apply -f - 2>&1)"
    echo "$applied"

    # If the Deployment already existed, the apply is a no-op and kubelet keeps
    # whatever pod is already there. That pod is the wrong one twice over: after
    # `make reconciler-image` it still runs the PREVIOUS :dev image (the tag did
    # not change, so nothing triggers a rollout), and after a failed load it is
    # stuck in ImagePullBackOff with a kubelet backoff of up to five minutes.
    # Force a fresh pod so what is running is what was just built.
    if ! grep -q 'deployment.apps/sovereignty-reconciler created' <<<"$applied"; then
      kubectl --context "$CTX" -n sovereignty-system \
        rollout restart deploy/sovereignty-reconciler
    fi

    # Do not leave a Deployment pointing at an image that was never built.
    # Without this the plane looks ready and the reconciler is in
    # ImagePullBackOff, which is a confusing way to find out.
    if ! kubectl --context "$CTX" -n sovereignty-system rollout status \
         deploy/sovereignty-reconciler --timeout=120s; then
      echo
      echo "  !! the reconciler did not become ready in plane $j."
      echo "     Diagnostics follow -- read them before assuming a cause."
      echo
      echo "  -- pods --"
      kubectl --context "$CTX" -n sovereignty-system get pods -o wide || true
      echo
      echo "  -- recent events --"
      kubectl --context "$CTX" -n sovereignty-system get events \
        --sort-by=.lastTimestamp 2>/dev/null | tail -20 || true
      echo
      echo "  -- container state and probe failures --"
      kubectl --context "$CTX" -n sovereignty-system describe \
        deploy/sovereignty-reconciler 2>/dev/null | sed -n '/^Conditions:/,$p' || true
      echo
      echo "  -- reconciler logs --"
      kubectl --context "$CTX" -n sovereignty-system logs \
        deploy/sovereignty-reconciler --tail=50 --all-containers --prefix \
        2>&1 || true
      echo
      echo "     If the logs are empty and the image is absent, build and load it:"
      echo "       make reconciler-kind-load"
      echo "       RECONCILER_IMAGE=$RECONCILER_IMAGE make kind-up"
      exit 1
    fi
  else
    echo "    in-plane reconciler SKIPPED (set RECONCILER_IMAGE, or run make reconciler-kind-load)"
  fi

  # NOTHING HERE BINDS AN IDENTITY TO cluster-admin ANY MORE.
  #
  # This used to create sovereignty-bootstrap and bind it to cluster-admin, so
  # that Terraform could stamp the jurisdiction label. The policy's own comment
  # warns against exempting cluster-admin -- and this achieved the same result
  # from the other end, by making the exempted identity a cluster admin. The
  # warning and the hole were three files apart.
  #
  # Terraform no longer writes the label (see infra/modules/vcluster-fleet),
  # the policy no longer exempts anything but the reconciler, and the demo
  # asserts that cluster-admin itself is refused.
done

echo "==> control plane objects (on kind-sov-fr for the local demo)"
kubectl --context kind-sov-fr apply -f "$ROOT/tenants/team-data-platform.yaml"
kubectl --context kind-sov-fr apply -f "$ROOT/tenants/team-frontend.yaml"
kubectl --context kind-sov-fr apply -f "$ROOT/tenants/team-research.yaml"

cat <<'EOF'

Ready. Run all four denials:

  ./demo/deny-fr-to-nl.sh

  1. FR tenant -> FR plane, as the platform          ADMITTED
  2. FR tenant -> NL plane, as the platform          DENIED  (residency)
  3. tenant admin forges the jurisdiction label      DENIED  (label integrity)
  4. regulated tenant with DR in another state       DENIED  (CRD CEL rule)

Tear down with ./kind/down.sh
EOF
