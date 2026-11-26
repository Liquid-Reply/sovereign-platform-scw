#!/usr/bin/env bash
# Tests the audit's cluster-mode answers with no cluster, so it runs in CI.
#
# Cluster mode materialises live state into the same directory shape that
# --from-dir reads, plus .origin/ for which live object each file came from.
# So the cluster-mode logic can be driven from fixture snapshots: only the
# kubectl calls are out of reach, and the live planes cover those.
#
# The cases this exists for:
#   - citations into the deleted snapshot, which read like repo paths and,
#     for a Tenant applied from stdin, named a file that never existed;
#   - one plane's policies credited to every plane, so a gap on NL was
#     invisible whenever FR was the context read.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(dirname "$HERE")"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT

pass=0 fail=0
check() { # <description> <expected> <actual>
  if [[ "$2" == "$3" ]]; then pass=$((pass + 1)); echo "ok   $1"
  else fail=$((fail + 1)); echo "FAIL $1: expected '$2', got '$3'"; fi
}

# snapshot <name>  ->  a copy of the repo's manifests.
snapshot() {
  local d="$WORK/$1"
  mkdir -p "$d"
  cp -R "$REPO/planes" "$REPO/policies" "$d/"
  mkdir -p "$d/tenants"; cp "$REPO"/tenants/*.yaml "$d/tenants/"
  echo "$d"
}

# audit_rc <dir> -> exit status of the audit; the report lands in $WORK/out.json
audit_rc() { local rc=0; "$HERE/audit.sh" --from-dir "$1" >"$WORK/out.json" 2>/dev/null || rc=$?; echo "$rc"; }
codes() { jq -r '[.tenants[].findings[].code] | unique | join(",")' "$WORK/out.json"; }

d="$(snapshot declared)"
check "manifests only: audit passes"                 0 "$(audit_rc "$d")"
check "manifests only: no findings"                  "" "$(codes)"

d="$WORK/empty"; mkdir -p "$d/tenants" "$d/planes" "$d/policies"
check "zero tenants: audit is inconclusive"          2 "$(audit_rc "$d")"

# Citations in a cluster snapshot. The snapshot directory is deleted on exit, so
# a file:line into it -- "tenants/team-x.yaml:9" -- reads like a path in this
# repo and resolves to nothing. With .origin/ present, as cluster mode writes
# it, every citation must name the live object instead.
cluster_snapshot() { # <dir>: add the .origin/ sidecars cluster mode writes
  local d="$1" f n j ctx=admin@sov-test
  mkdir -p "$d/.origin/tenants" "$d/.origin/policies"
  for f in "$d"/tenants/*.yaml; do
    n="$(basename "$f" .yaml)"; echo "cluster://$ctx/tenants.sovereignty.liquidreply.io/$n@100" > "$d/.origin/tenants/$n.yaml"
  done
  for f in "$d"/policies/*.yaml; do
    n="$(basename "$f" .yaml)"; echo "cluster://$ctx/clusterpolicies.kyverno.io/$n@200" > "$d/.origin/policies/$n.yaml"
  done
  echo "cluster://$ctx/clusterpolicies.kyverno.io" > "$d/.origin/policies/_collection"
  for f in "$d"/planes/*/plane-identity.yaml; do
    j="$(basename "$(dirname "$f")")"; mkdir -p "$d/.origin/planes/$j"
    echo "cluster://$ctx-$j/configmaps/kube-system/plane-identity@300" > "$d/.origin/planes/$j/plane-identity.yaml"
  done
  printf 'cluster://%s-fr\ncluster://%s-nl\n' "$ctx" "$ctx" > "$d/.origin/_source"
}
all_citations() { jq -r '[.. | objects | .citation? // empty] | .[]' "$WORK/out.json"; }

d="$(snapshot cluster-cites)"; cluster_snapshot "$d"
audit_rc "$d" >/dev/null
check "cluster citations: none is a file path" 0 \
  "$(all_citations | grep -cv '^cluster://' || true)"
check "cluster citations: tenant names object, version and field" \
  "cluster://admin@sov-test/tenants.sovereignty.liquidreply.io/team-data-platform@100#metadata.name" \
  "$(jq -r '.tenants[] | select(.name == "team-data-platform") | .citation' "$WORK/out.json")"
check "cluster citations: plane names its own context" \
  "cluster://admin@sov-test-fr/configmaps/kube-system/plane-identity@300#data.jurisdiction" \
  "$(jq -r '.planes[] | select(.jurisdiction == "fr") | .citation' "$WORK/out.json")"
check "cluster source: names the clusters, not a directory" \
  "cluster://admin@sov-test-fr cluster://admin@sov-test-nl" "$(jq -r .source "$WORK/out.json")"
check "cluster sourceKind"   cluster   "$(jq -r .sourceKind "$WORK/out.json")"

# A finding about a policy that is NOT there has no file to cite either.
rm "$d/policies/residency-label-integrity.yaml" "$d/.origin/policies/residency-label-integrity.yaml"
audit_rc "$d" >/dev/null
check "cluster citations: missing policy cites the collection read" \
  "cluster://admin@sov-test/clusterpolicies.kyverno.io" \
  "$(jq -r '[.tenants[].findings[] | select(.code == "LABEL_FORGEABLE") | .citation] | unique | join(",")' "$WORK/out.json")"

# And a field that sits on a specific line still gets its field path.
d="$(snapshot cluster-dr)"; cluster_snapshot "$d"
yq e -i '.spec.dataClass = "regulated" | .spec.jurisdiction.dr = "nl"' "$d/tenants/team-research.yaml"
audit_rc "$d" >/dev/null
check "cluster citations: DR finding cites the field" \
  "cluster://admin@sov-test/tenants.sovereignty.liquidreply.io/team-research@100#spec.jurisdiction.dr" \
  "$(jq -r '.tenants[].findings[] | select(.code == "DR_OUTSIDE_JURISDICTION") | .citation' "$WORK/out.json")"

d="$(snapshot dir-cites)"
audit_rc "$d" >/dev/null
check "directory citations stay file:line" 0 \
  "$(all_citations | grep -Ecv '^[a-z/.-]+\.yaml:[0-9]+$|^policies/$' || true)"
check "directory sourceKind" directory "$(jq -r .sourceKind "$WORK/out.json")"

# Each tenant is judged by its OWN plane's policies. Cluster mode used to read
# ClusterPolicies from one context and credit them to every plane, so a gap on
# NL was invisible whenever FR was the context read.
plane_policies() { # <dir> <j> [ctx]: give plane j its own copy of the policies
  local d="$1" j="$2" ctx="${3:-}" f n
  mkdir -p "$d/planes/$j/policies"; cp "$d"/policies/*.yaml "$d/planes/$j/policies/"
  [[ -n "$ctx" ]] || return 0
  mkdir -p "$d/.origin/planes/$j/policies"
  for f in "$d/planes/$j/policies"/*.yaml; do
    n="$(basename "$f" .yaml)"; echo "cluster://$ctx/clusterpolicies.kyverno.io/$n@400" > "$d/.origin/planes/$j/policies/$n.yaml"
  done
  echo "cluster://$ctx/clusterpolicies.kyverno.io" > "$d/.origin/planes/$j/policies/_collection"
}
codes_of() { jq -r --arg t "$1" '[.tenants[] | select(.name == $t) | .findings[].code] | unique | join(",")' "$WORK/out.json"; }

d="$(snapshot per-plane)"
plane_policies "$d" fr admin@sov-fr; plane_policies "$d" nl admin@sov-nl
rm "$d/planes/nl/policies/residency-label-integrity.yaml"
audit_rc "$d" >/dev/null
check "per-plane: NL gap fails the NL tenant"          LABEL_FORGEABLE "$(codes_of team-frontend)"
check "per-plane: NL gap does not touch FR tenants"    "" "$(codes_of team-data-platform)$(codes_of team-research)"
check "per-plane: finding cites the NL plane's policies" "cluster://admin@sov-nl/clusterpolicies.kyverno.io" \
  "$(jq -r '.tenants[] | select(.name == "team-frontend") | .findings[0].citation' "$WORK/out.json")"

d="$(snapshot per-plane-exempt)"
plane_policies "$d" fr; plane_policies "$d" nl
yq e -i '.spec.rules[0].exclude.any[0].subjects += [{"kind":"ServiceAccount","name":"intruder","namespace":"default"}]' \
  "$d/planes/nl/policies/residency-label-integrity.yaml"
audit_rc "$d" >/dev/null
check "per-plane: second label writer on NL is critical there" LABEL_WRITER_EXEMPTION "$(codes_of team-frontend)"
check "per-plane: and only there"                      "" "$(codes_of team-data-platform)$(codes_of team-research)"
check "per-plane: directory-mode plane cites its own dir" "planes/nl/policies/" \
  "$(jq -r '.planes[] | select(.jurisdiction == "nl") | .policiesOrigin' "$WORK/out.json")"

# With no plane in its jurisdiction there is no enforcement to inspect: one
# critical finding, not that plus four claims about a policy set nobody read.
d="$(snapshot no-plane)"; rm -rf "$d/planes/nl"
audit_rc "$d" >/dev/null
check "no plane: only NO_PLANE_IN_JURISDICTION"        NO_PLANE_IN_JURISDICTION "$(codes_of team-frontend)"

echo "$pass passed, $fail failed"
[[ "$fail" == "0" ]]
