#!/usr/bin/env bash
# Check a Scaleway account against what this repo is about to ask of it, BEFORE
# any apply. Read-only: it creates nothing and costs nothing.
#
# Every value in infra/ was written without an account to check it against, and
# the first thing that bit was k8s_version = "1.32" -- unavailable, and it would
# have failed only after the private network had been created. This asks the API
# what exists today.
#
#   ./infra/preflight.sh fr
#   ./infra/preflight.sh fr nl
#   K8S_VERSION=1.37 NODE_TYPE=PRO2-XXS ./infra/preflight.sh fr
#
# Needs SCW_SECRET_KEY and SCW_DEFAULT_PROJECT_ID in the environment, and jq.
set -uo pipefail

API="https://api.scaleway.com"
K8S_VERSION="${K8S_VERSION:-1.36}"
NODE_TYPE="${NODE_TYPE:-DEV1-M}"
CNI="${CNI:-cilium}"
PLANES=("${@:-fr}")

fail=0
note() { printf '  %s\n' "$*"; }
ok() { printf '  \033[32mok\033[0m   %s\n' "$*"; }
bad() {
  printf '  \033[31mFAIL\033[0m %s\n' "$*"
  fail=1
}

command -v jq >/dev/null || {
  echo "need jq" >&2
  exit 2
}

echo "==> credentials"
if [[ -z "${SCW_SECRET_KEY:-}" ]]; then
  bad "SCW_SECRET_KEY is not set"
  echo
  echo "     Create an API key under Identity and Access Management > API keys,"
  echo "     then export it. Never commit it:"
  echo
  echo "       export SCW_ACCESS_KEY=SCWXXXXXXXXXXXXXXXXX"
  echo "       export SCW_SECRET_KEY=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx"
  echo "       export SCW_DEFAULT_PROJECT_ID=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx"
  exit 1
fi
[[ -n "${SCW_DEFAULT_PROJECT_ID:-}" ]] ||
  bad "SCW_DEFAULT_PROJECT_ID is not set (Terraform needs project_id)"

# curl helper. Prints the body, sets HTTP to the status code, and returns
# non-zero for anything that is not 2xx.
#
# It does NOT use curl -f. With -f every failure looks the same, and the first
# version of this script reported "the API rejected this key" when the real
# problem was that the URL it asked for did not exist -- a 400, not a 401. A
# check that cannot tell "your credential is bad" from "my request was wrong"
# sends you to rotate a key that was fine.
#
# The token goes in on stdin via -H @-, so it never appears in the process list.
HTTP=""
api() { # path
  local out
  out="$(curl -sS -H @- -w $'\n%{http_code}' "$API/$1" \
    <<<"X-Auth-Token: $SCW_SECRET_KEY" 2>/dev/null)"
  HTTP="${out##*$'\n'}"
  printf '%s' "${out%$'\n'*}"
  [[ "$HTTP" == 2* ]]
}

[[ -n "${SCW_ACCESS_KEY:-}" ]] || bad "SCW_ACCESS_KEY is not set (needed to describe the key)"

# Describe the key with itself: the one call that is unambiguously about this
# credential, and it reports expiry too.
if keyinfo="$(api "iam/v1alpha1/api-keys/${SCW_ACCESS_KEY:-none}")"; then
  expires="$(jq -r '.expires_at // "never"' <<<"$keyinfo")"
  owner="$(jq -r 'if .user_id then "user " + .user_id elif .application_id then "application " + .application_id else "unknown owner" end' <<<"$keyinfo")"
  ok "API key accepted ($owner, expires: $expires)"
  if [[ "$expires" != "never" ]]; then
    note "this key expires -- an apply that outlives it will fail mid-run"
  fi
else
  case "$HTTP" in
  401 | 403)
    bad "the API rejected this key (HTTP $HTTP) -- revoked, or wrong secret"
    echo
    echo "  Nothing below can be checked without a working key."
    exit 1
    ;;
  404)
    bad "no API key with access key ${SCW_ACCESS_KEY:-<unset>} (HTTP 404) -- is it from another organization?"
    exit 1
    ;;
  *)
    # Say what happened and keep going. The checks below each report their own
    # status, and concluding "bad credential" from an unexpected code is how
    # the first version of this got it wrong.
    bad "unexpected HTTP ${HTTP:-none} from the IAM API; not concluding anything about the key"
    note "continuing -- the checks below will show whether calls actually work"
    ;;
  esac
fi

for j in "${PLANES[@]}"; do
  case "$j" in
  fr)
    region=fr-par
    zone=fr-par-1
    regulator=ANSSI
    ;;
  nl)
    region=nl-ams
    zone=nl-ams-1
    regulator="Autoriteit Persoonsgegevens"
    ;;
  pl)
    region=pl-waw
    zone=pl-waw-1
    regulator=UODO
    ;;
  *)
    bad "unknown jurisdiction $j (fr, nl, pl -- and 'eu' is not a jurisdiction)"
    continue
    ;;
  esac

  echo
  echo "==> plane $j  ($region / $zone, regulator $regulator)"

  # 1. Kubernetes versions. This is the check that would have saved the first
  #    failed apply.
  if versions_json="$(api "k8s/v1/regions/$region/versions")"; then
    available="$(jq -r '.versions[].name' <<<"$versions_json" | sort -Vr | tr '\n' ' ')"
    note "Kapsule offers: $available"
    # The API answers in patches; the config takes minors, because auto_upgrade
    # is enabled and Scaleway owns the patch from then on. Print what to paste.
    minors="$(jq -r '.versions[].name | split(".")[0:2] | join(".")' <<<"$versions_json" |
      sort -Vru | tr '\n' ' ')"
    note "set k8s_version to one of: $minors"
    # Kapsule accepts a minor (1.36) and resolves the patch, so match on prefix.
    if jq -e --arg v "$K8S_VERSION" \
      '[.versions[].name] | map(startswith($v)) | any' >/dev/null <<<"$versions_json"; then
      ok "k8s_version $K8S_VERSION is available"
      cnis="$(jq -r --arg v "$K8S_VERSION" \
        '[.versions[] | select(.name | startswith($v))][0].available_cnis // [] | join(", ")' \
        <<<"$versions_json")"
      if [[ ",$cnis," == *"$CNI"* ]]; then
        ok "cni $CNI is offered ($cnis)"
      else
        bad "cni $CNI is NOT offered for $K8S_VERSION; available: $cnis"
      fi
    else
      bad "k8s_version $K8S_VERSION is NOT available in $region -- set it from the list above"
    fi
  else
    bad "could not list Kubernetes versions in $region (HTTP $HTTP)"
  fi

  # 2. Node type. Availability is per zone, and the legacy DEV1 range is not
  #    offered everywhere, so the default that works in fr-par may not in nl-ams.
  if avail_json="$(api "instance/v1/zones/$zone/products/servers/availability")"; then
    state="$(jq -r --arg t "$NODE_TYPE" '.servers[$t].availability // "absent"' <<<"$avail_json")"
    case "$state" in
    available) ok "node_type $NODE_TYPE is available in $zone" ;;
    scarce) note "node_type $NODE_TYPE is SCARCE in $zone -- the pool may fail to scale" ;;
    shortage) bad "node_type $NODE_TYPE is in shortage in $zone; pick another" ;;
    absent) bad "node_type $NODE_TYPE does not exist in $zone" ;;
    *) note "node_type $NODE_TYPE availability: $state" ;;
    esac
    if [[ "$state" != "available" ]]; then
      note "available there: $(jq -r '[.servers | to_entries[] | select(.value.availability == "available") | .key] | sort | join(", ")' <<<"$avail_json")"
    fi
  else
    bad "could not read instance availability in $zone (HTTP $HTTP)"
  fi

  # 3. A registry in THIS region, because an image pulled across a border is a
  #    component that touches the plane from outside it. See DEGRADATION.md.
  if reg_json="$(api "registry/v1/regions/$region/namespaces?page_size=100")"; then
    count="$(jq -r '.total_count // 0' <<<"$reg_json")"
    if [[ "$count" == "0" ]]; then
      note "no container registry namespace in $region yet -- the reconciler image"
      note "has nowhere in-jurisdiction to be pulled from (see the runbook)"
    else
      ok "registry namespaces in $region: $(jq -r '[.namespaces[].name] | join(", ")' <<<"$reg_json")"
    fi
  else
    note "could not list registry namespaces in $region (HTTP $HTTP)"
  fi

  # 4. Anything already there, so a second run does not surprise anyone.
  if clusters_json="$(api "k8s/v1/regions/$region/clusters?page_size=100")"; then
    existing="$(jq -r '[.clusters[]? | "\(.name) (\(.status), k8s \(.version))"] | join("; ")' <<<"$clusters_json")"
    [[ -n "$existing" && "$existing" != "" ]] &&
      note "existing Kapsule clusters in $region: $existing"
  fi
done

echo
if ((fail)); then
  echo "PREFLIGHT FAILED -- fix the items above before applying."
  exit 1
fi
cat <<'EOF'
PREFLIGHT OK.

Not checked, because the API does not answer it usefully: your quotas. A new
account is limited on instances and VPCs, and a pool that cannot allocate nodes
leaves a cluster stuck in "pool_required". If the apply hangs there, that is
where to look.
EOF
