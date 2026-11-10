#!/usr/bin/env bash
# THE HEADLINE DEMO.
#
# A regulated French tenant's namespace is accepted by the FR plane and refused
# by the NL plane. Both clusters are in the EU. Both are GDPR-compliant. The
# refusal is the point.
#
# IDENTITY MATTERS HERE, so each step says who it is acting as:
#
#   steps 1-2  sovereignty-reconciler -- the in-plane agent, and the ONLY
#              identity residency-label-integrity exempts. It is allowed to
#              write the jurisdiction label and still NOT allowed to put a
#              French tenant in the Netherlands. Those are different
#              permissions and step 2 is where that shows.
#
#   step 3     a tenant admin, then cluster-admin -- the first has legitimate
#              namespace-write access in their own plane; the second holds the
#              cluster's own credential. Neither may write the label.
#
# This demo used to run steps 1-2 as a second identity, sovereignty-bootstrap,
# which the policy exempted so that Terraform could stamp the label as it
# created namespaces. Terraform no longer writes the label at all, the
# exemption is gone, and the policy is stronger for it: one writer, no
# exceptions, cluster-admin included. Step 3b is that claim.
#
# THIS DEMO NEEDS TWO PLANES. Three of its four denials happen in the NL plane:
# the headline claim is that one plane refuses what another accepts, and a
# single cluster cannot demonstrate it. On kind that is free (`make kind-up`
# builds both). On real infrastructure it means two applied roots.
#
# Addressing: by default the contexts are ${SOVEREIGNTY_CONTEXT_PREFIX}fr and
# ...nl, which suits kind, where up.sh names them. Real kubeconfigs are named
# by whoever generated them, so each context can also be given outright:
#
#   SOVEREIGNTY_FR_CONTEXT=admin@sovereignty-data-fr \
#   SOVEREIGNTY_NL_CONTEXT=admin@sovereignty-data-nl \
#     ./demo/deny-fr-to-nl.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PREFIX="${SOVEREIGNTY_CONTEXT_PREFIX:-kind-sov-}"
FR_CTX="${SOVEREIGNTY_FR_CONTEXT:-${PREFIX}fr}"
NL_CTX="${SOVEREIGNTY_NL_CONTEXT:-${PREFIX}nl}"
LABEL="sovereignty.liquidreply.io/jurisdiction"
NS="vcluster-team-data-platform"
RECONCILER="system:serviceaccount:sovereignty-system:sovereignty-reconciler"
FORGER="tenant-admin-team-data-platform"

hr()   { printf '%*s\n' 72 '' | tr ' ' '-'; }
fail() { echo; echo "  !! $1"; exit 1; }

# Both contexts must resolve BEFORE anything is asserted.
#
# Without this the first step failed with `context "kind-sov-fr" does not
# exist` and the script reported "the happy path was refused ... re-run make
# kind-up" -- blaming the policy for a missing kubeconfig entry. Every later
# assertion reads its outcome from a command's exit status, so any reason a
# command cannot run at all is indistinguishable from a denial unless it is
# ruled out first. infra/preflight.sh carries the same lesson about curl -f.
missing=()
for ctx in "$FR_CTX" "$NL_CTX"; do
  kubectl config get-contexts -o name 2>/dev/null | grep -qxF "$ctx" || missing+=("$ctx")
done
if ((${#missing[@]})); then
  echo "This demo needs two plane contexts and cannot find: ${missing[*]}" >&2
  echo >&2
  echo "  Available: $(kubectl config get-contexts -o name 2>/dev/null | tr '\n' ' ')" >&2
  echo >&2
  echo "  For local planes:   make kind-up            (builds both)" >&2
  echo "  For real planes:    SOVEREIGNTY_FR_CONTEXT=... SOVEREIGNTY_NL_CONTEXT=... $0" >&2
  echo >&2
  echo "  If only one plane exists, the headline cannot be demonstrated: three" >&2
  echo "  of the four denials below happen in the OTHER plane. That is not a" >&2
  echo "  limitation of the script, it is what the claim means." >&2
  exit 2
fi

manifest() {
  cat <<YAML
apiVersion: v1
kind: Namespace
metadata:
  name: $NS
  labels:
    $LABEL: "$1"
    sovereignty.liquidreply.io/tenant: team-data-platform
YAML
}

# --------------------------------------------------------------------------
hr
echo "1. FR tenant -> FR plane,  as the reconciler.   Expected: ADMITTED"
echo "   acting as: $RECONCILER"
hr
out="$(manifest fr | kubectl --context "$FR_CTX" --as "$RECONCILER" apply -f - 2>&1)"; rc=$?
echo "$out"
if [[ $rc -ne 0 ]]; then
  # Say which kind of failure this was. "Denied by a policy" and "could not
  # talk to the cluster" need opposite responses, and reporting the first when
  # it was the second sends you to read a policy that is working fine.
  if grep -q 'denied the request' <<<"$out"; then
    fail "the happy path was REFUSED BY ADMISSION. If this names residency-label-integrity, the reconciler ServiceAccount is missing from the policy's exclude list or its RBAC was not applied -- re-run make kind-up."
  else
    fail "could not apply to $FR_CTX at all -- this is not a policy decision. Fix the connection or the manifest, then re-run; nothing below has been tested."
  fi
fi
echo "  --> ADMITTED"

# --------------------------------------------------------------------------
echo; hr
echo "2. FR tenant -> NL plane,  as the reconciler.   Expected: DENIED"
echo "   acting as: $RECONCILER  (exempt from the label policy, not from residency)"
hr
out="$(manifest fr | kubectl --context "$NL_CTX" --as "$RECONCILER" apply -f - 2>&1)"; rc=$?
echo "$out"
[[ $rc -eq 0 ]] && fail "ADMITTED. Check that policies/ is installed on $NL_CTX and that its plane-identity reads jurisdiction: nl."
grep -q 'residency-namespace-vs-plane' <<<"$out" \
  || fail "denied, but not by residency-namespace-vs-plane. Something else refused this and the demo proves nothing."
echo "  --> DENIED by residency-namespace-vs-plane, as intended."
echo "      Even the only identity allowed to write the label cannot place"
echo "      this tenant here."
echo "      Both clusters are in the EU. Both are GDPR-compliant."
echo "      'EU-compliant' is not an answer to 'which jurisdiction?'"

# --------------------------------------------------------------------------
echo; hr
echo "3a. Tenant admin forges the label in the NL plane.   Expected: DENIED"
echo "   acting as: $FORGER"
hr
kubectl --context "$NL_CTX" apply -f - >/dev/null 2>&1 <<YAML
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: ${FORGER}-namespace-writer
rules:
  - apiGroups: [""]
    resources: [namespaces]
    verbs: [get, list, create, update, patch]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: ${FORGER}-namespace-writer
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: ${FORGER}-namespace-writer
subjects:
  - kind: User
    name: ${FORGER}
    apiGroup: rbac.authorization.k8s.io
YAML
echo "  (granted $FORGER genuine namespace-write rights, so the refusal"
echo "   below comes from the residency policy and not from RBAC)"
echo
echo "  The attack: relabel the namespace 'nl' to match the plane it is in."
echo "  residency-namespace-vs-plane would be satisfied -- nl == nl."
echo

out="$(manifest nl | kubectl --context "$NL_CTX" --as "$FORGER" apply -f - 2>&1)"; rc=$?
echo "$out"
[[ $rc -eq 0 ]] && fail "ADMITTED. The label is forgeable -- residency-label-integrity is not enforcing, and the other three policies are decorative."
if grep -q 'cannot create resource\|is forbidden: User' <<<"$out" && ! grep -q 'residency-label-integrity' <<<"$out"; then
  fail "refused by RBAC, not by the policy. The grant above did not take effect, so this step proves nothing."
fi
grep -q 'residency-label-integrity' <<<"$out" \
  || fail "denied, but not by residency-label-integrity."
echo "  --> DENIED by residency-label-integrity."
echo "      Change the Tenant's spec.jurisdiction instead -- that is a pull"
echo "      request, and it is meant to be."

# --------------------------------------------------------------------------
# The strongest form of the claim, and the one that became true only when the
# bootstrap exemption was removed. An exemption list with two entries cannot
# make this assertion: whoever holds the second entry holds the label.
echo; hr
echo "3b. The SAME write, as the cluster's own admin.   Expected: DENIED"
echo "    acting as: the kubeconfig's cluster-admin -- no impersonation"
hr
out="$(manifest nl | kubectl --context "$NL_CTX" apply -f - 2>&1)"; rc=$?
echo "$out"
[[ $rc -eq 0 ]] && fail "ADMITTED as cluster-admin. The label is writable by anyone holding the cluster credential, which is the hole residency-label-integrity exists to close."
grep -q 'residency-label-integrity' <<<"$out" \
  || fail "denied, but not by residency-label-integrity."
echo "  --> DENIED by residency-label-integrity."
echo "      Holding the cluster's admin credential does not make you the"
echo "      reconciler. There is one writer and no exemption list to join."

# --------------------------------------------------------------------------
echo; hr
echo "4. Tenant definition denial (control plane, no workload involved)"
hr
out="$(kubectl --context "$FR_CTX" apply -f "$ROOT/tenants/invalid/team-bad-dr.yaml" 2>&1)"; rc=$?
echo "$out"
[[ $rc -eq 0 ]] && fail "ADMITTED. The CRD's CEL validation rules are not in effect."
grep -q 'regulated tenant must keep DR' <<<"$out" \
  || fail "denied, but not by the CRD's DR validation rule."
echo "  --> DENIED by CEL validation in the CRD itself."
echo "      No controller, no webhook, no workload needed."

echo; hr
echo "All four denials fired, each from the policy that should own it, and the"
echo "one legitimate placement was admitted."
hr
