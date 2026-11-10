#!/usr/bin/env bash
# Answer auditor question 1 for a single tenant, in prose, with citations.
# Usage: ./audits/prove-residency-of-tenant.sh team-data-platform [--from-cluster]
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TENANT="${1:?usage: $0 <tenant-name> [--from-cluster]}"; shift || true
SRC=(--from-dir "$(dirname "$HERE")"); [[ "${1:-}" == "--from-cluster" ]] && SRC=(--from-cluster)

J="$("$HERE/audit.sh" "${SRC[@]}" --tenant "$TENANT")" || true
[[ "$(jq '.tenants | length' <<<"$J")" == "0" ]] && { echo "no such tenant: $TENANT" >&2; exit 2; }

jq -r --arg t "$TENANT" '
  .tenants[0] as $x |
  "TENANT           \($x.name)          [\($x.citation)]",
  "DATA CLASS       \($x.dataClass)",
  "JURISDICTION     primary=\($x.jurisdiction.primary)  dr=\($x.jurisdiction.dr)  crossBorderReads=\($x.jurisdiction.crossBorderReads)",
  (if $x.plane then
    "PLANE            \($x.plane.region)  regulator=\($x.plane.regulator)   [\($x.plane.citation)]",
    "STORAGE          \($x.plane.allowedStorageClasses)",
    "SECRETS          \($x.plane.allowedSecretStores)"
   else "PLANE            NONE -- no data plane declares this jurisdiction" end),
  "",
  "Q1  \($x.answers.q1_jurisdiction_of_every_component.question)",
  "    \($x.answers.q1_jurisdiction_of_every_component.answer)",
  "    telemetry stays in-plane: \($x.answers.q1_jurisdiction_of_every_component.telemetryInPlane | if . == null then "UNANSWERABLE -- no telemetry stack in this plane" else . end) (\($x.answers.q1_jurisdiction_of_every_component.telemetryBasis))",
  "",
  "Q2  \($x.answers.q2_operate_without_vendor.question)",
  "    \($x.answers.q2_operate_without_vendor.answer)",
  "",
  "Q3  \($x.answers.q3_boundary_reachable.question)",
  "    \($x.answers.q3_boundary_reachable.answer)",
  "",
  "Q4  \($x.answers.q4_portability.question)",
  "    \($x.answers.q4_portability.answer)",
  "",
  (if ($x.findings | length) == 0 then "FINDINGS         none"
   else "FINDINGS", ($x.findings[] | "  [\(.severity)] \(.code)\n      \(.message)\n      cited: \(.citation)") end),
  "",
  "VERDICT          \($x.verdict)"
' <<<"$J"
[[ "$(jq -r '.tenants[0].verdict' <<<"$J")" == "PASS" ]]
