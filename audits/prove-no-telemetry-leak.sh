#!/usr/bin/env bash
# Telemetry is a component that touches tenant data. Auditors treat it as one;
# most platforms ship it cross-plane to a central stack and never mention it.
#
# Usage: prove-no-telemetry-leak.sh [--from-dir DIR | --from-cluster [--context CTX ...]]
#
# Exit 0 only when no tenant's telemetry leaves its plane AND, on a live
# plane, there is telemetry to speak of. A plane running no Prometheus leaks
# nothing, which proves nothing: that is exit 2, inconclusive, like an audit
# of zero tenants.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC=(--from-dir "$(dirname "$HERE")"); [[ "${1:-}" == --from-* ]] && SRC=("$@")
J="$("$HERE/audit.sh" "${SRC[@]}")" || true
# No report, or a report of zero tenants, would otherwise count as zero leaks.
[[ -n "$J" ]] || { echo "RESULT: INCONCLUSIVE -- the audit produced no report." >&2; exit 2; }
[[ "$(jq '.tenants | length' <<<"$J")" != "0" ]] ||
  { echo "RESULT: INCONCLUSIVE -- the audit found no tenants." >&2; exit 2; }
Q='.answers.q1_jurisdiction_of_every_component'
# Never jq's "//" on telemetryInPlane: it treats false as absent, which would
# print a leaking tenant as one with no telemetry stack.
echo "TENANT                    TELEMETRY IN-PLANE"
jq -r ".tenants[] | \"\(.name | . + (\" \" * (25 - length)))\($Q.telemetryInPlane | if . == null then \"no telemetry stack\" else . end)  (\($Q.telemetryBasis))\"" <<<"$J"
echo
LEAK="$(jq "[.tenants[] | select($Q.telemetryInPlane == false)] | length" <<<"$J")"
NONE="$(jq "[.tenants[] | select($Q.telemetryInPlane == null)] | length" <<<"$J")"
OBSERVED="$(jq "[.tenants[] | select($Q.telemetryBasis == \"observed\")] | length" <<<"$J")"
if [[ "$LEAK" != "0" ]]; then
  echo "RESULT: $LEAK tenant(s) export telemetry across a plane boundary."; exit 1
elif [[ "$NONE" != "0" ]]; then
  echo "RESULT: INCONCLUSIVE -- $NONE tenant(s) sit on a plane running no telemetry stack. Nothing leaks, because nothing is collected; that is not evidence."; exit 2
elif [[ "$OBSERVED" == "0" ]]; then
  echo "RESULT: no tenant DECLARES telemetry leaving its plane. Declared in manifests, not observed: run with --from-cluster to check a live plane."; exit 0
else
  echo "RESULT: every tenant's plane runs Prometheus with no remote-write target."; exit 0
fi
