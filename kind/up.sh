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
PLANES=(fr nl)

for bin in kind kubectl; do command -v "$bin" >/dev/null || { echo "need $bin" >&2; exit 2; }; done

for j in "${PLANES[@]}"; do
  echo "==> plane $j"
  kind get clusters 2>/dev/null | grep -qx "sov-$j" || kind create cluster --name "sov-$j"
  CTX="kind-sov-$j"

  echo "    kyverno $KYVERNO_VERSION"
  kubectl --context "$CTX" apply --server-side -f \
    "https://github.com/kyverno/kyverno/releases/download/${KYVERNO_VERSION}/install.yaml"
  kubectl --context "$CTX" -n kyverno wait --for=condition=Available deploy --all --timeout=300s

  echo "    plane identity (jurisdiction=$j)"
  kubectl --context "$CTX" apply -f "$ROOT/planes/$j/plane-identity.yaml"

  echo "    tenant CRD"
  kubectl --context "$CTX" apply -f "$ROOT/crds/tenant.yaml"

  echo "    residency policies"
  kubectl --context "$CTX" apply -f "$ROOT/policies/"
done

echo "==> control plane objects (on kind-sov-fr for the local demo)"
kubectl --context kind-sov-fr apply -f "$ROOT/tenants/team-data-platform.yaml"
kubectl --context kind-sov-fr apply -f "$ROOT/tenants/team-frontend.yaml"
kubectl --context kind-sov-fr apply -f "$ROOT/tenants/team-research.yaml"

cat <<'EOF'

Ready. Now run the two denials:

  ./demo/deny-fr-to-nl.sh          workload placement, in the data plane
  kubectl --context kind-sov-fr apply -f tenants/invalid/team-bad-dr.yaml
                                   tenant definition, at the control plane

Tear down with ./kind/down.sh
EOF
