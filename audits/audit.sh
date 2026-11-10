#!/usr/bin/env bash
# audit.sh -- emit a structured sovereignty audit as JSON.
#
# Everything else in audits/ is a thin wrapper around this. The output is JSON
# on purpose: it means the "sovereignty score" is a jq expression (see
# audits/score.jq), not a bespoke calculator nobody trusts.
#
# Two modes:
#   --from-dir <repo>   read hand-written manifests. No cluster needed.
#                       This is the mode the repo was built against.
#   --from-cluster      read live state via kubectl. Audits the CURRENT context
#                       unless told otherwise:
#                         --context CTX         (repeatable)
#                         SOVEREIGNTY_CONTEXT_PREFIX=kind-sov-
#                       The default used to be "every context whose name starts
#                       with $SOVEREIGNTY_CONTEXT_PREFIX", which with the
#                       variable unset meant every context in the kubeconfig --
#                       so an audit of one plane would reach into unrelated
#                       clusters, and two clusters claiming the same
#                       jurisdiction would silently overwrite each other in the
#                       snapshot.
#
# Exit status: 0 if every tenant PASSes, 1 if any tenant FAILs, 2 on usage or
# tooling error. CI can gate on it directly.
set -euo pipefail

MODE="dir"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ONLY_TENANT=""
CONTEXT_PREFIX="${SOVEREIGNTY_CONTEXT_PREFIX:-}"
CONTEXTS=()

die() { echo "audit: $*" >&2; exit 2; }

usage() {
  sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//; $d'
  exit 2
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --from-dir)     MODE="dir";     ROOT="${2:?--from-dir needs a path}"; shift 2 ;;
    --from-cluster) MODE="cluster"; shift ;;
    --tenant)       ONLY_TENANT="${2:?--tenant needs a name}"; shift 2 ;;
    --context)      CONTEXTS+=("${2:?--context needs a name}"); shift 2 ;;
    -h|--help)      usage ;;
    *)              die "unknown argument: $1" ;;
  esac
done

command -v yq >/dev/null || die "yq (mikefarah v4) is required"
command -v jq >/dev/null || die "jq is required"
[[ "$MODE" == "cluster" ]] && { command -v kubectl >/dev/null || die "kubectl is required for --from-cluster"; }

# ---------------------------------------------------------------------------
# citation <file> <pattern>  ->  "path/to/file.yaml:42"
# Every finding must point at the manifest that justifies it. An audit answer
# without a citation is an opinion.
# ---------------------------------------------------------------------------
citation() {
  local file="$1" pattern="$2" line
  line="$(grep -n -m1 -- "$pattern" "$file" 2>/dev/null | cut -d: -f1 || true)"
  printf '%s:%s' "${file#"$ROOT"/}" "${line:-0}"
}

finding() { # severity code message citation
  jq -n --arg s "$1" --arg c "$2" --arg m "$3" --arg r "$4" \
    '{severity:$s, code:$c, message:$m, citation:$r}'
}

# ---------------------------------------------------------------------------
# Gather planes: jurisdiction -> identity
# ---------------------------------------------------------------------------
planes_json() {
  local out="[]" f j
  for f in "$ROOT"/planes/*/plane-identity.yaml; do
    [[ -e "$f" ]] || continue
    j="$(yq e '.data.jurisdiction' "$f")"
    out="$(jq --argjson p "$(yq e -o=json '.data' "$f")" \
              --arg file "$(citation "$f" 'jurisdiction:')" \
              '. + [$p + {citation:$file}]' <<<"$out")"
  done
  echo "$out"
}

policies_json() {
  local out="[]" f
  for f in "$ROOT"/policies/*.yaml; do
    [[ -e "$f" ]] || continue
    # Who a policy EXEMPTS is as load-bearing as whether it exists. An
    # integrity policy with a second excluded identity is not a weaker version
    # of itself, it is a policy with a bypass. Both lists come back empty for
    # policies that exclude nobody, so the same extraction runs over all of
    # them.
    out="$(jq --arg n "$(yq e '.metadata.name' "$f")" \
              --arg file "$(citation "$f" 'name:')" \
              --argjson sas "$(yq e -o=json \
                '[.spec.rules[].exclude.any[]? | .subjects[]? | select(.kind == "ServiceAccount") | .name]' "$f")" \
              --argjson roles "$(yq e -o=json \
                '[.spec.rules[].exclude.any[]?.clusterRoles[]?]' "$f")" \
              '. + [{name:$n, citation:$file, exemptServiceAccounts:$sas, exemptClusterRoles:$roles}]' <<<"$out")"
  done
  echo "$out"
}

# ---------------------------------------------------------------------------
# Per-tenant evaluation: the four auditor questions.
# ---------------------------------------------------------------------------
audit_tenant() { # <tenant-file> <planes-json> <policies-json>
  local f="$1" planes="$2" policies="$3"
  local name primary dr xborder class inplane tier
  name="$(yq e '.metadata.name' "$f")"
  primary="$(yq e '.spec.jurisdiction.primary' "$f")"
  dr="$(yq e '.spec.jurisdiction.dr // "unset"' "$f")"
  # NOTE: never use yq's "//" for booleans here. It treats an explicit
  # `false` as absent and substitutes the default -- which silently turns a
  # telemetry-leaking tenant into a compliant-looking one. Check null instead.
  xborder="$(yq e '[.spec.jurisdiction.crossBorderReads] | .[0]' "$f")"
  [[ "$xborder" == "null" ]] && xborder=false
  class="$(yq e '.spec.dataClass' "$f")"
  inplane="$(yq e '[.spec.observability.inPlane] | .[0]' "$f")"
  [[ "$inplane" == "null" ]] && inplane=true
  tier="$(yq e '.spec.tenancyTier // "starter"' "$f")"

  local findings="[]"
  add() { findings="$(jq --argjson x "$(finding "$1" "$2" "$3" "$4")" '. + [$x]' <<<"$findings")"; }

  local plane
  plane="$(jq --arg j "$primary" '[.[] | select(.jurisdiction == $j)] | first // null' <<<"$planes")"

  # Q1 -- for every component that can touch tenant data, name the jurisdiction.
  if [[ "$plane" == "null" ]]; then
    add critical NO_PLANE_IN_JURISDICTION \
      "tenant is pinned to '$primary' but no data plane declares that jurisdiction" \
      "$(citation "$f" 'primary:')"
  fi

  # Q1b -- telemetry is a component that touches tenant data.
  if [[ "$inplane" != "true" ]]; then
    add critical TELEMETRY_LEAVES_PLANE \
      "observability.inPlane is false: telemetry crosses the plane boundary" \
      "$(citation "$f" 'inPlane:')"
  fi

  # Residency rules that the CRD also enforces. Checked here too because
  # manifests in git have not necessarily been through an API server yet.
  if [[ "$class" == "regulated" && "$dr" != "$primary" ]]; then
    add critical DR_OUTSIDE_JURISDICTION \
      "regulated tenant has DR in '$dr' but primary is '$primary'; both being EU is not sufficient" \
      "$(citation "$f" 'dr:')"
  fi
  if [[ "$class" == "regulated" && "$xborder" == "true" ]]; then
    add critical CROSS_BORDER_READS_ON_REGULATED \
      "regulated tenant enables crossBorderReads" \
      "$(citation "$f" 'crossBorderReads:')"
  fi

  # Q3 -- can anything outside the boundary reach keys or storage?
  if [[ "$plane" != "null" ]]; then
    local sc ss
    sc="$(jq -r '.allowedStorageClasses // ""' <<<"$plane")"
    ss="$(jq -r '.allowedSecretStores // ""' <<<"$plane")"
    [[ -z "$sc" ]] && add high NO_STORAGECLASS_ALLOWLIST \
      "plane '$primary' declares no allowedStorageClasses; PVCs are unconstrained" \
      "$(jq -r '.citation' <<<"$plane")"
    [[ -z "$ss" ]] && add high NO_SECRETSTORE_ALLOWLIST \
      "plane '$primary' declares no allowedSecretStores; secrets are unconstrained" \
      "$(jq -r '.citation' <<<"$plane")"
  fi

  # Enforcement must actually be installed, or all of the above is paperwork.
  local required=(residency-namespace-vs-plane residency-storageclass residency-secretstore)
  local p
  for p in "${required[@]}"; do
    if [[ "$(jq --arg n "$p" '[.[] | select(.name == $n)] | length' <<<"$policies")" == "0" ]]; then
      add critical POLICY_MISSING "required policy '$p' is not present" "policies/"
    fi
  done
  local integrity
  integrity="$(jq '[.[] | select(.name == "residency-label-integrity")] | first' <<<"$policies")"
  if [[ "$integrity" == "null" ]]; then
    add critical LABEL_FORGEABLE \
      "residency-label-integrity is absent: any namespace editor can forge the jurisdiction label and bypass every residency policy" \
      "policies/"
  else
    # Present is not sufficient. The policy's value is that EXACTLY ONE
    # identity can write the jurisdiction label, so anything else in its
    # exclude list is a bypass and is reported as one. This check exists
    # because the bypass was real: the policy once exempted a second
    # ServiceAccount for Terraform's benefit, and in the local demo that
    # account was bound to cluster-admin -- which is the hole the policy's own
    # comment warns against, reached from a different direction.
    local extra roles cite
    cite="$(jq -r '.citation' <<<"$integrity")"
    extra="$(jq -r '[.exemptServiceAccounts[] | select(. != "sovereignty-reconciler")] | join(", ")' <<<"$integrity")"
    roles="$(jq -r '.exemptClusterRoles | join(", ")' <<<"$integrity")"

    if [[ -n "$extra" ]]; then
      add critical LABEL_WRITER_EXEMPTION \
        "residency-label-integrity exempts more than the reconciler ($extra): each exempted identity can forge a jurisdiction, and the residency comparison then has an attacker-supplied left-hand side" \
        "$cite"
    fi
    if [[ -n "$roles" ]]; then
      add critical LABEL_WRITER_EXEMPTION \
        "residency-label-integrity exempts ClusterRoles ($roles): role-based exemptions make the label writable by everyone holding that role, which on cluster-admin is everyone the policy exists to stop" \
        "$cite"
    fi
    if [[ "$(jq '[.exemptServiceAccounts[] | select(. == "sovereignty-reconciler")] | length' <<<"$integrity")" == "0" ]]; then
      add high LABEL_WRITER_MISSING \
        "residency-label-integrity does not exempt sovereignty-reconciler: the reconciler cannot project the jurisdiction label, so tenant namespaces stay unlabelled and every pod in them is refused" \
        "$cite"
    fi
  fi

  local verdict="PASS"
  [[ "$(jq '[.[] | select(.severity == "critical")] | length' <<<"$findings")" != "0" ]] && verdict="FAIL"

  jq -n \
    --arg name "$name" --arg primary "$primary" --arg dr "$dr" \
    --argjson xborder "$xborder" --arg class "$class" --arg tier "$tier" \
    --argjson inplane "$inplane" --argjson plane "$plane" \
    --argjson findings "$findings" --arg verdict "$verdict" \
    --arg cite "$(citation "$f" 'name:')" '
    {
      name: $name,
      citation: $cite,
      tenancyTier: $tier,
      dataClass: $class,
      jurisdiction: {primary:$primary, dr:$dr, crossBorderReads:$xborder},
      plane: $plane,
      answers: {
        q1_jurisdiction_of_every_component: {
          question: "For every component that can touch tenant data, including telemetry, name the jurisdiction it runs under.",
          answer: (if $plane == null then "UNANSWERABLE" else
            "workloads, storage, secrets and telemetry all run in \($primary) (\($plane.region), regulator \($plane.regulator))" end),
          telemetryInPlane: $inplane
        },
        q2_operate_without_vendor: {
          question: "If the hosted control plane disappeared, could the team keep operating?",
          answer: "see DEGRADATION.md -- horizon is per-component, not binary",
          reference: "DEGRADATION.md"
        },
        q3_boundary_reachable: {
          question: "Can anyone outside the boundary reach keys, cluster state, or an admin credential?",
          answer: (if $plane == null then "UNANSWERABLE" else
            "storage restricted to [\($plane.allowedStorageClasses)], secrets to [\($plane.allowedSecretStores)], enforced at admission" end)
        },
        q4_portability: {
          question: "If provider, hardware or country changes, does the workload migrate or need a rewrite?",
          answer: "jurisdiction is one field on the Tenant; changing it is a pull request"
        }
      },
      findings: $findings,
      verdict: $verdict
    }'
}

# ---------------------------------------------------------------------------
# Cluster mode: materialise live state into the same directory shape, then
# reuse the exact evaluation above. One code path, two sources.
# ---------------------------------------------------------------------------
if [[ "$MODE" == "cluster" ]]; then
  SNAP="$(mktemp -d)"; trap 'rm -rf "$SNAP"' EXIT
  mkdir -p "$SNAP/tenants" "$SNAP/policies"
  kubectl get tenants.sovereignty.liquidreply.io -o json \
    | jq -c '.items[]' | while read -r t; do
        yq e -P <<<"$t" > "$SNAP/tenants/$(jq -r '.metadata.name' <<<"$t").yaml"
      done
  kubectl get clusterpolicies -o json 2>/dev/null \
    | jq -c '.items[]' | while read -r p; do
        yq e -P <<<"$p" > "$SNAP/policies/$(jq -r '.metadata.name' <<<"$p").yaml"
      done
  # Which clusters count as planes, in order of explicitness. Never "all of
  # them": this report names jurisdictions, and a jurisdiction read out of a
  # cluster the operator did not mean to include is a wrong answer in the one
  # document that is supposed to be citable.
  if ((${#CONTEXTS[@]})); then
    plane_contexts=("${CONTEXTS[@]}")
  elif [[ -n "$CONTEXT_PREFIX" ]]; then
    mapfile -t plane_contexts < <(kubectl config get-contexts -o name |
      grep "^${CONTEXT_PREFIX}" || true)
    ((${#plane_contexts[@]})) ||
      die "no kubectl context starts with '$CONTEXT_PREFIX'"
  else
    plane_contexts=("$(kubectl config current-context)")
    echo "audit: reading plane identity from the current context only:" \
      "${plane_contexts[0]}" >&2
    echo "audit: pass --context, or set SOVEREIGNTY_CONTEXT_PREFIX," \
      "to audit several planes at once" >&2
  fi

  for ctx in "${plane_contexts[@]}"; do
    j="$(kubectl --context "$ctx" -n kube-system get cm plane-identity -o jsonpath='{.data.jurisdiction}' 2>/dev/null || true)"
    [[ -z "$j" ]] && continue
    mkdir -p "$SNAP/planes/$j"
    kubectl --context "$ctx" -n kube-system get cm plane-identity -o yaml > "$SNAP/planes/$j/plane-identity.yaml"
  done
  ROOT="$SNAP"
fi

[[ -d "$ROOT/tenants" ]] || die "no tenants/ directory under $ROOT"

PLANES="$(planes_json)"
POLICIES="$(policies_json)"
TENANTS="[]"
for tf in "$ROOT"/tenants/*.yaml; do
  [[ -e "$tf" ]] || continue
  n="$(yq e '.metadata.name' "$tf")"
  [[ -n "$ONLY_TENANT" && "$n" != "$ONLY_TENANT" ]] && continue
  TENANTS="$(jq --argjson t "$(audit_tenant "$tf" "$PLANES" "$POLICIES")" '. + [$t]' <<<"$TENANTS")"
done

jq -n \
  --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --arg mode "$MODE" --arg root "$ROOT" \
  --argjson planes "$PLANES" --argjson policies "$POLICIES" --argjson tenants "$TENANTS" '
  {
    schemaVersion: "sovereignty-audit/v1alpha1",
    generatedAt: $ts,
    mode: $mode,
    source: $root,
    planes: $planes,
    policies: $policies,
    tenants: $tenants,
    summary: {
      tenants: ($tenants | length),
      passed:  ([$tenants[] | select(.verdict == "PASS")] | length),
      failed:  ([$tenants[] | select(.verdict == "FAIL")] | length),
      criticalFindings: ([$tenants[].findings[] | select(.severity == "critical")] | length)
    }
  }'

# An audit that found nothing must not report success. With zero tenants the
# FAIL count is zero too, so the old exit test passed -- which in cluster mode
# is the likely case, not a corner one: the CRD may not be applied yet, or the
# context may be the wrong cluster. "No tenants" is an inconclusive audit, and
# it exits 2 like any other tooling failure rather than 0.
if [[ "$(jq -n --argjson t "$TENANTS" '$t | length')" == "0" ]]; then
  echo "audit: INCONCLUSIVE -- audited zero tenants." >&2
  if [[ "$MODE" == "cluster" ]]; then
    echo "audit: is the Tenant CRD applied, and is the context the right cluster?" >&2
  else
    echo "audit: no tenants/*.yaml under $ROOT" >&2
  fi
  exit 2
fi

[[ "$(jq -n --argjson t "$TENANTS" '[$t[] | select(.verdict == "FAIL")] | length')" == "0" ]]
