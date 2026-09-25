#!/usr/bin/env bash
# THE HEADLINE DEMO.
#
# A regulated French tenant's namespace is accepted by the FR plane and refused
# by the NL plane. Both clusters are in the EU. Both are GDPR-compliant. The
# refusal is the point.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PREFIX="${SOVEREIGNTY_CONTEXT_PREFIX:-kind-sov-}"
LABEL="sovereignty.liquidreply.io/jurisdiction"
NS="vcluster-team-data-platform"

manifest() {
  cat <<YAML
apiVersion: v1
kind: Namespace
metadata:
  name: $NS
  labels:
    $LABEL: "fr"
    sovereignty.liquidreply.io/tenant: team-data-platform
YAML
}

hr() { printf '%*s\n' 72 '' | tr ' ' '-'; }

hr
echo "1. Place the FR tenant in the FR plane. Expected: accepted."
hr
manifest | kubectl --context "${PREFIX}fr" apply -f - && echo "  --> ADMITTED"

echo
hr
echo "2. Place the same FR tenant in the NL plane. Expected: refused."
hr
if manifest | kubectl --context "${PREFIX}nl" apply -f - 2>&1; then
  echo
  echo "  --> ADMITTED. THE DEMO HAS FAILED."
  echo "      Check that policies/ is installed on ${PREFIX}nl and that its"
  echo "      plane-identity ConfigMap reads jurisdiction: nl."
  exit 1
else
  echo
  echo "  --> DENIED, as intended."
  echo "      Both clusters are in the EU. Both are GDPR-compliant."
  echo "      'EU-compliant' is not an answer to 'which jurisdiction?'"
fi

echo
hr
echo "3. Try to forge the label: relabel the namespace to 'nl' in the NL plane."
hr
if kubectl --context "${PREFIX}nl" create namespace "$NS" --dry-run=client -o yaml \
   | kubectl --context "${PREFIX}nl" label --local -f - "$LABEL=nl" -o yaml 2>/dev/null \
   | kubectl --context "${PREFIX}nl" apply -f - 2>&1; then
  echo "  --> ADMITTED. The label is forgeable; residency-label-integrity is not working."
  exit 1
else
  echo "  --> DENIED. Only the reconciler may write the jurisdiction label."
fi
