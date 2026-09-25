#!/usr/bin/env bash
# Auditor question 1, platform-wide: every component, grouped by jurisdiction.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC=(--from-dir "$(dirname "$HERE")"); [[ "${1:-}" == "--from-cluster" ]] && SRC=(--from-cluster)
"$HERE/audit.sh" "${SRC[@]}" | jq -r '
  .planes[] as $p |
  "== \($p.jurisdiction | ascii_upcase )  (\($p.region), regulator \($p.regulator))",
  "   storage classes  \($p.allowedStorageClasses)",
  "   secret stores    \($p.allowedSecretStores)",
  "   declared at      \($p.citation)",
  ""
'
"$HERE/audit.sh" "${SRC[@]}" | jq -r '
  "== TENANTS BY JURISDICTION",
  (.tenants | group_by(.jurisdiction.primary)[] |
    "   \(.[0].jurisdiction.primary): " + (map(.name) | join(", ")))
'
