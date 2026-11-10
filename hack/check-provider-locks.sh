#!/usr/bin/env bash
# Every Terraform root must be built by the SAME provider code.
#
# The repo's claim is that data-plane-fr and data-plane-nl differ by one
# variable. versions.tf constrained the Scaleway provider to '~> 2.66', which
# permitted any 2.x, so each root pinned whatever was current the last time
# someone ran init there. They drifted -- FR on 2.88.0, NL and control-plane on 2.83.0 --
# and nothing could see it: diff on the HCL says identical, terraform validate
# passes, CI passes. The discrepancy lived only in .terraform.lock.hcl, which
# was gitignored at the time.
#
# Committing the locks made the drift reviewable. This makes it a failure: for
# every provider that more than one root locks, the versions must agree. It is
# check-kyverno-version.sh's check in a different dimension, and needs no
# network.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENVS="${PROVIDER_LOCK_ENVS:-$ROOT/infra/envs/scaleway}"

# One line per provider per root: "<provider> <version> <root>".
pins="$(mktemp)"
trap 'rm -f "$pins"' EXIT

roots=0
for dir in "$ENVS"/*/; do
  dir="${dir%/}"
  name="$(basename "$dir")"
  ls "$dir"/*.tf >/dev/null 2>&1 || continue
  roots=$((roots + 1))
  lock="$dir/.terraform.lock.hcl"
  if [[ ! -f "$lock" ]]; then
    echo "MISSING: $name has no .terraform.lock.hcl -- run terraform init there and commit it" >&2
    exit 1
  fi
  awk -v root="$name" '
    /^provider "/ { gsub(/"/, "", $2); provider = $2 }
    provider != "" && /^ *version *=/ { gsub(/"/, "", $3); print provider, $3, root; provider = "" }
  ' "$lock" >>"$pins"
done

# Zero roots would compare nothing and report agreement.
[[ "$roots" -gt 0 ]] || { echo "no Terraform roots found under $ENVS" >&2; exit 2; }
[[ -s "$pins" ]] || { echo "could not read any provider pin from the locks under $ENVS" >&2; exit 2; }

drift="$(sort "$pins" | awk '
  { roots[$1] = roots[$1] "  " $3 " -> " $2 "\n"; if (!($1 SUBSEP $2 in seen)) { seen[$1, $2]; n[$1]++ } }
  END { for (p in n) if (n[p] > 1) printf "%s\n%s", p, roots[p] }
')"

if [[ -n "$drift" ]]; then
  cat >&2 <<EOF
DRIFT: the Terraform roots would be built by different provider versions.

$drift
Pick one version and give every root the same lock entry, e.g. copy the newest
root's .terraform.lock.hcl over the others, then run terraform init in each
and commit all of them together.
EOF
  exit 1
fi

sort -u -k1,2 "$pins" | awk '{ print "  " $1, $2 }'
echo "$roots roots, provider locks agree -- OK"
