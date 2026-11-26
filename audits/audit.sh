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
#                           or  "cluster://<ctx>/<resource>/<name>@<rv>#<field>"
# Every finding must point at the manifest that justifies it. An audit answer
# without a citation is an opinion.
#
# Cluster mode audits a snapshot in a temp directory that is deleted on exit,
# so a file:line there names a file the reader can never open -- and, for an
# object applied from stdin, one that never existed anywhere, while looking
# exactly like a path in this repo. Each snapshot file therefore records the
# live object it was read from in $ROOT/.origin/<same path>, and the citation
# names that object instead: the context, the resource, and the
# resourceVersion, which pins WHICH version of it was audited.
# ---------------------------------------------------------------------------
citation() {
  local file="$1" pattern="$2" line rel="${1#"$ROOT"/}"
  if [[ -e "$ROOT/.origin/$rel" ]]; then
    printf '%s#%s' "$(cat "$ROOT/.origin/$rel")" "$(field_of "$pattern")"
    return
  fi
  line="$(grep -n -m1 -- "$pattern" "$file" 2>/dev/null | cut -d: -f1 || true)"
  printf '%s:%s' "$rel" "${line:-0}"
}

# The grep patterns above, as the field path a reader would query.
field_of() {
  case "$1" in
    primary:)          echo spec.jurisdiction.primary ;;
    dr:)               echo spec.jurisdiction.dr ;;
    crossBorderReads:) echo spec.jurisdiction.crossBorderReads ;;
    jurisdiction:)     echo data.jurisdiction ;;
    name:)             echo metadata.name ;;
    *)                 echo "${1%:}" ;;
  esac
}

# policies_origin <dir relative to ROOT>: where a policy set was read from, for
# findings about a policy that is NOT there -- so there is no file to cite.
policies_origin() {
  if [[ -e "$ROOT/.origin/$1/_collection" ]]; then cat "$ROOT/.origin/$1/_collection"
  else echo "$1/"; fi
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
    # The policies that enforce residency IN THIS PLANE. Cluster mode reads
    # them from each plane's own API server; a manifest directory has one
    # policies/ for every plane, and a plane without its own set uses that.
    # An NL tenant's enforcement must be judged by NL's Kyverno -- the audit
    # once read one plane's policies and credited them to every plane.
    local pdir pol pol_from
    pdir="$(dirname "$f")/policies"
    if [[ -d "$pdir" ]]; then pol_from="${pdir#"$ROOT"/}"; else pol_from="policies"; fi
    pol="$(policies_json "$ROOT/$pol_from")"
    out="$(jq --argjson p "$(yq e -o=json '.data' "$f")" \
              --arg file "$(citation "$f" 'jurisdiction:')" \
              --argjson pol "$pol" --arg pol_origin "$(policies_origin "$pol_from")" \
              '. + [$p + {citation:$file, policies:$pol, policiesOrigin:$pol_origin}]' <<<"$out")"
  done
  echo "$out"
}

policies_json() { # [dir, default $ROOT/policies]
  local out="[]" f
  for f in "${1:-$ROOT/policies}"/*.yaml; do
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
audit_tenant() { # <tenant-file> <planes-json>
  local f="$1" planes="$2" policies
  local name primary dr xborder class tier
  name="$(yq e '.metadata.name' "$f")"
  primary="$(yq e '.spec.jurisdiction.primary' "$f")"
  dr="$(yq e '.spec.jurisdiction.dr // "unset"' "$f")"
  # NOTE: never use yq's "//" for booleans here. It treats an explicit
  # `false` as absent and substitutes the default -- which silently turns a
  # tenant's explicit answer into whatever the default says. Check null instead.
  xborder="$(yq e '[.spec.jurisdiction.crossBorderReads] | .[0]' "$f")"
  [[ "$xborder" == "null" ]] && xborder=false
  class="$(yq e '.spec.dataClass' "$f")"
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

  # Enforcement must actually be installed, or all of the above is paperwork --
  # installed in the tenant's OWN plane. With no plane there is no enforcement
  # to inspect; NO_PLANE_IN_JURISDICTION above already fails the tenant.
  if [[ "$plane" != "null" ]]; then
    local pol_origin
    policies="$(jq '.policies' <<<"$plane")"
    pol_origin="$(jq -r '.policiesOrigin' <<<"$plane")"
    local required=(residency-namespace-vs-plane residency-storageclass residency-secretstore)
    local p
    for p in "${required[@]}"; do
      if [[ "$(jq --arg n "$p" '[.[] | select(.name == $n)] | length' <<<"$policies")" == "0" ]]; then
        add critical POLICY_MISSING "required policy '$p' is not present" "$pol_origin"
      fi
    done
    local integrity
    integrity="$(jq '[.[] | select(.name == "residency-label-integrity")] | first' <<<"$policies")"
    if [[ "$integrity" == "null" ]]; then
      add critical LABEL_FORGEABLE \
        "residency-label-integrity is absent: any namespace editor can forge the jurisdiction label and bypass every residency policy" \
        "$pol_origin"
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
  fi

  local verdict="PASS"
  [[ "$(jq '[.[] | select(.severity == "critical")] | length' <<<"$findings")" != "0" ]] && verdict="FAIL"

  jq -n \
    --arg name "$name" --arg primary "$primary" --arg dr "$dr" \
    --argjson xborder "$xborder" --arg class "$class" --arg tier "$tier" \
    --argjson plane "$plane" \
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
          question: "For every component that can touch tenant data, name the jurisdiction it runs under.",
          answer: (if $plane == null then "UNANSWERABLE" else
            "workloads, storage and secrets all run in \($primary) (\($plane.region), regulator \($plane.regulator))" end)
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
# policies_of <context> <jurisdiction>: snapshot that plane's ClusterPolicies
# into planes/<j>/policies/, each with the live object it came from.
# No Kyverno at all is an answer -- every required policy is then reported
# missing. Any other failure to read is a tooling error, not an empty set.
policies_of() {
  local ctx="$1" j="$2" err raw
  local dir="$SNAP/planes/$j/policies" origin="$SNAP/.origin/planes/$j/policies"
  mkdir -p "$dir" "$origin"
  err="$(mktemp)"
  if ! raw="$(kubectl --context "$ctx" get clusterpolicies.kyverno.io -o json 2>"$err")"; then
    grep -q "the server doesn't have a resource type" "$err" ||
      die "could not list ClusterPolicies in context '$ctx': $(cat "$err")"
    raw='{"items":[]}'
  fi
  rm -f "$err"
  jq -c '.items[]' <<<"$raw" | while read -r p; do
    n="$(jq -r '.metadata.name' <<<"$p")"
    yq e -P <<<"$p" > "$dir/$n.yaml"
    echo "cluster://$ctx/clusterpolicies.kyverno.io/$n@$(jq -r '.metadata.resourceVersion' <<<"$p")" \
      > "$origin/$n.yaml"
  done
  echo "cluster://$ctx/clusterpolicies.kyverno.io" > "$origin/_collection"
}

if [[ "$MODE" == "cluster" ]]; then
  SNAP="$(mktemp -d)"; trap 'rm -rf "$SNAP"' EXIT
  mkdir -p "$SNAP/tenants" "$SNAP/policies" "$SNAP/.origin/tenants" "$SNAP/.origin/policies"
  # Which clusters count as planes, in order of explicitness. Never "all of
  # them": this report names jurisdictions, and a jurisdiction read out of a
  # cluster the operator did not mean to include is a wrong answer in the one
  # document that is supposed to be citable.
  plane_contexts=()
  if ((${#CONTEXTS[@]})); then
    plane_contexts=("${CONTEXTS[@]}")
  elif [[ -n "$CONTEXT_PREFIX" ]]; then
    # Not mapfile: macOS ships bash 3.2.
    while IFS= read -r ctx; do plane_contexts+=("$ctx"); done < <(
      kubectl config get-contexts -o name | grep "^${CONTEXT_PREFIX}" || true)
    ((${#plane_contexts[@]})) ||
      die "no kubectl context starts with '$CONTEXT_PREFIX'"
  else
    plane_contexts=("$(kubectl config current-context)")
    echo "audit: reading plane identity from the current context only:" \
      "${plane_contexts[0]}" >&2
    echo "audit: pass --context, or set SOVEREIGNTY_CONTEXT_PREFIX," \
      "to audit several planes at once" >&2
  fi

  # Every context must resolve before anything is read. Otherwise the first
  # failing kubectl call exits through set -e with ITS status -- 1, which this
  # script's contract defines as "a tenant FAILed". A kubeconfig that does not
  # know the context is a tooling error, and is reported as one.
  known="$(kubectl config get-contexts -o name 2>/dev/null)" ||
    die "cannot read kubeconfig contexts (KUBECONFIG=${KUBECONFIG:-~/.kube/config})"
  for ctx in "${plane_contexts[@]}"; do
    grep -qxF -- "$ctx" <<<"$known" ||
      die "context '$ctx' is not in the kubeconfig (KUBECONFIG=${KUBECONFIG:-~/.kube/config})"
  done

  # Tenants come from ONE named context, the first plane. They used to come
  # from whatever the kubeconfig's current context happened to be, which need
  # not be any of the planes passed with --context -- so the audit could
  # evaluate, and cite, a cluster nobody asked about. Policies are read per
  # plane, below.
  read_ctx="${plane_contexts[0]}"
  # Read first, then parse: a failed read inside the pipeline would exit 1.
  tenants_json="$(kubectl --context "$read_ctx" get tenants.sovereignty.liquidreply.io -o json)" ||
    die "could not list Tenants in context '$read_ctx' -- is the CRD applied and the cluster reachable?"
  jq -c '.items[]' <<<"$tenants_json" | while read -r t; do
        n="$(jq -r '.metadata.name' <<<"$t")"
        yq e -P <<<"$t" > "$SNAP/tenants/$n.yaml"
        echo "cluster://$read_ctx/tenants.sovereignty.liquidreply.io/$n@$(jq -r '.metadata.resourceVersion' <<<"$t")" \
          > "$SNAP/.origin/tenants/$n.yaml"
      done

  read_from=()
  for ctx in "${plane_contexts[@]}"; do
    j="$(kubectl --context "$ctx" -n kube-system get cm plane-identity -o jsonpath='{.data.jurisdiction}' 2>/dev/null || true)"
    [[ -z "$j" ]] && continue
    mkdir -p "$SNAP/planes/$j" "$SNAP/.origin/planes/$j"
    kubectl --context "$ctx" -n kube-system get cm plane-identity -o yaml > "$SNAP/planes/$j/plane-identity.yaml"
    echo "cluster://$ctx/configmaps/kube-system/plane-identity@$(yq e '.metadata.resourceVersion' "$SNAP/planes/$j/plane-identity.yaml")" \
      > "$SNAP/.origin/planes/$j/plane-identity.yaml"
    policies_of "$ctx" "$j"
    read_from+=("cluster://$ctx")
  done
  # What "source" reports: the clusters, not the temp directory, which is gone
  # before anyone reads the report.
  printf '%s\n' "${read_from[@]:-cluster://$read_ctx}" > "$SNAP/.origin/_source"
  ROOT="$SNAP"
fi

[[ -d "$ROOT/tenants" ]] || die "no tenants/ directory under $ROOT"

PLANES="$(planes_json)"
# Top-level "policies" is the shared manifest set; cluster mode has none, and
# each plane in "planes" carries the set its own API server returned.
POLICIES="$(policies_json)"
TENANTS="[]"
for tf in "$ROOT"/tenants/*.yaml; do
  [[ -e "$tf" ]] || continue
  n="$(yq e '.metadata.name' "$tf")"
  [[ -n "$ONLY_TENANT" && "$n" != "$ONLY_TENANT" ]] && continue
  TENANTS="$(jq --argjson t "$(audit_tenant "$tf" "$PLANES")" '. + [$t]' <<<"$TENANTS")"
done

jq -n \
  --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --arg mode "$MODE" \
  --arg root "$(if [[ -e "$ROOT/.origin/_source" ]]; then paste -sd' ' "$ROOT/.origin/_source"; else echo "$ROOT"; fi)" \
  --arg kind "$(if [[ -e "$ROOT/.origin/_source" ]]; then echo cluster; else echo directory; fi)" \
  --argjson planes "$PLANES" --argjson policies "$POLICIES" --argjson tenants "$TENANTS" '
  {
    schemaVersion: "sovereignty-audit/v1alpha1",
    generatedAt: $ts,
    mode: $mode,
    source: $root,
    sourceKind: $kind,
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
