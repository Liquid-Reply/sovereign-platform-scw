#!/usr/bin/env bash
# Tests the audit's cluster-mode answers with no cluster, so it runs in CI.
#
# Cluster mode materialises live state into the same directory shape that
# --from-dir reads, plus planes/<j>/telemetry.json for what it found in each
# plane and .origin/ for which live object each file came from. So the
# cluster-mode logic can be driven from fixture snapshots: only the kubectl
# calls are out of reach, and the live planes cover those.
#
# The two cases this exists for:
#   - a plane running NO telemetry stack, once reported as "telemetry stays
#     in-plane: true" -- a pass because there was nothing to check;
#   - citations into the deleted snapshot, which read like repo paths and,
#     for a Tenant applied from stdin, named a file that never existed.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(dirname "$HERE")"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT

pass=0 fail=0
check() { # <description> <expected> <actual>
  if [[ "$2" == "$3" ]]; then pass=$((pass + 1)); echo "ok   $1"
  else fail=$((fail + 1)); echo "FAIL $1: expected '$2', got '$3'"; fi
}

# snapshot <name> <telemetry-json or "">  ->  a copy of the repo's manifests,
# with that telemetry observation in every plane ("" = manifests only).
snapshot() {
  local d="$WORK/$1" p
  mkdir -p "$d"
  cp -R "$REPO/planes" "$REPO/policies" "$d/"
  mkdir -p "$d/tenants"; cp "$REPO"/tenants/*.yaml "$d/tenants/"
  if [[ -n "$2" ]]; then
    for p in "$d"/planes/*/; do echo "$2" > "$p/telemetry.json"; done
  fi
  echo "$d"
}

# audit_rc <dir> -> exit status of the audit; the report lands in $WORK/out.json
audit_rc() { local rc=0; "$HERE/audit.sh" --from-dir "$1" >"$WORK/out.json" 2>/dev/null || rc=$?; echo "$rc"; }
prove_rc() { local rc=0; "$HERE/prove-no-telemetry-leak.sh" --from-dir "$1" >/dev/null 2>&1 || rc=$?; echo "$rc"; }
q1() { jq -r "[.tenants[].answers.q1_jurisdiction_of_every_component.$1] | unique | map(tostring) | join(\",\")" "$WORK/out.json"; }
codes() { jq -r '[.tenants[].findings[].code] | unique | join(",")' "$WORK/out.json"; }

d="$(snapshot declared "")"
check "manifests only: audit passes"                 0 "$(audit_rc "$d")"
check "manifests only: telemetryInPlane"             true "$(q1 telemetryInPlane)"
check "manifests only: basis is declared"            declared "$(q1 telemetryBasis)"
check "manifests only: prove passes"                 0 "$(prove_rc "$d")"

d="$(snapshot inplane '{"observed":"present","prometheuses":["observability/kps"],"remoteWrite":[]}')"
check "prometheus, no remote-write: audit passes"    0 "$(audit_rc "$d")"
check "prometheus, no remote-write: in-plane"        true "$(q1 telemetryInPlane)"
check "prometheus, no remote-write: basis observed"  observed "$(q1 telemetryBasis)"
check "prometheus, no remote-write: no findings"     "" "$(codes)"
check "prometheus, no remote-write: prove passes"    0 "$(prove_rc "$d")"

d="$(snapshot remote '{"observed":"present","prometheuses":["observability/kps"],"remoteWrite":["https://metrics.example.com/api/v1/write"]}')"
check "remote-write: audit fails"                    1 "$(audit_rc "$d")"
check "remote-write: not in-plane"                   false "$(q1 telemetryInPlane)"
check "remote-write: critical finding"               TELEMETRY_REMOTE_WRITE "$(codes)"
check "remote-write: prove fails"                    1 "$(prove_rc "$d")"

d="$(snapshot absent '{"observed":"absent","prometheuses":[],"remoteWrite":[]}')"
check "no telemetry stack: audit still passes"       0 "$(audit_rc "$d")"
check "no telemetry stack: telemetryInPlane is null" null "$(q1 telemetryInPlane)"
check "no telemetry stack: info finding"             TELEMETRY_NOT_RUNNING "$(codes)"
check "no telemetry stack: finding is info, not scored" info \
  "$(jq -r '[.tenants[].findings[].severity] | unique | join(",")' "$WORK/out.json")"
check "no telemetry stack: Q1 does not claim telemetry" 0 \
  "$(jq '[.tenants[].answers.q1_jurisdiction_of_every_component.answer | select(test("telemetry all run"))] | length' "$WORK/out.json")"
check "no telemetry stack: prove is inconclusive"    2 "$(prove_rc "$d")"

# A tenant that declares telemetry leaving the plane must stay a leak on a
# plane with no stack -- null would hide it.
d="$(snapshot absent-leaky '{"observed":"absent","prometheuses":[],"remoteWrite":[]}')"
yq e -i '.spec.observability.inPlane = false' "$d/tenants/team-research.yaml"
audit_rc "$d" >/dev/null
check "declared leak on empty plane: stays false" false \
  "$(jq -r '.tenants[] | select(.name == "team-research") | .answers.q1_jurisdiction_of_every_component.telemetryInPlane' "$WORK/out.json")"
check "declared leak on empty plane: prove fails"    1 "$(prove_rc "$d")"

d="$WORK/empty"; mkdir -p "$d/tenants" "$d/planes" "$d/policies"
check "zero tenants: prove is inconclusive"          2 "$(prove_rc "$d")"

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

d="$(snapshot cluster-cites "")"; cluster_snapshot "$d"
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
d="$(snapshot cluster-dr "")"; cluster_snapshot "$d"
yq e -i '.spec.dataClass = "regulated" | .spec.jurisdiction.dr = "nl"' "$d/tenants/team-research.yaml"
audit_rc "$d" >/dev/null
check "cluster citations: DR finding cites the field" \
  "cluster://admin@sov-test/tenants.sovereignty.liquidreply.io/team-research@100#spec.jurisdiction.dr" \
  "$(jq -r '.tenants[].findings[] | select(.code == "DR_OUTSIDE_JURISDICTION") | .citation' "$WORK/out.json")"

d="$(snapshot dir-cites "")"
audit_rc "$d" >/dev/null
check "directory citations stay file:line" 0 \
  "$(all_citations | grep -Ecv '^[a-z/.-]+\.yaml:[0-9]+$|^policies/$' || true)"
check "directory sourceKind" directory "$(jq -r .sourceKind "$WORK/out.json")"

echo "$pass passed, $fail failed"
[[ "$fail" == "0" ]]
