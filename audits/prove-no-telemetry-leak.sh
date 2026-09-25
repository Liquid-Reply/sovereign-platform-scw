#!/usr/bin/env bash
# Telemetry is a component that touches tenant data. Auditors treat it as one;
# most platforms ship it cross-plane to a central stack and never mention it.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC=(--from-dir "$(dirname "$HERE")"); [[ "${1:-}" == "--from-cluster" ]] && SRC=(--from-cluster)
J="$("$HERE/audit.sh" "${SRC[@]}")" || true
echo "TENANT                    TELEMETRY IN-PLANE"
jq -r '.tenants[] | "\(.name | . + (" " * (25 - length)))\(.answers.q1_jurisdiction_of_every_component.telemetryInPlane)"' <<<"$J"
echo
LEAK="$(jq '[.tenants[] | select(.answers.q1_jurisdiction_of_every_component.telemetryInPlane != true)] | length' <<<"$J")"
if [[ "$LEAK" == "0" ]]; then echo "RESULT: no tenant exports telemetry across a plane boundary."; exit 0
else echo "RESULT: $LEAK tenant(s) export telemetry across a plane boundary."; exit 1; fi
