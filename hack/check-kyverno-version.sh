#!/usr/bin/env bash
# The local planes and a real plane must run the SAME Kyverno.
#
# kind/up.sh installs a release tarball by version (v1.13.2). The Scaleway
# modules install a Helm chart by chart version (3.3.4), and a chart version
# says nothing about the app version it ships unless you look it up. They drifted
# to 3.2.6 / Kyverno 1.12, and 1.12 rejects every policy in this repo:
#
#   unknown field "spec.rules[0].validate.failureAction"
#
# Nothing caught it. terraform validate cannot: the chart is fetched at apply
# time, and the policies are applied afterwards by kubectl. The local demo
# cannot: it never reads the chart version. So it surfaced against a live
# cluster, after the cluster had been paid for.
#
# This resolves the chart version against the published index and compares.
# Needs network; it is a CI check, not a unit test.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INDEX="${KYVERNO_INDEX:-https://kyverno.github.io/kyverno/index.yaml}"

command -v yq >/dev/null || { echo "need yq" >&2; exit 2; }

kind_version="$(sed -n 's/^KYVERNO_VERSION="\${KYVERNO_VERSION:-\(v[^}]*\)}"/\1/p' \
  "$ROOT/kind/up.sh")"
# The variable default lives in HCL, which yq cannot read, so parse it directly.
chart_version="$(sed -n '/variable "kyverno_chart_version"/,/^}/p' \
  "$ROOT/infra/modules/data-plane/variables.tf" |
  sed -n 's/^ *default *= *"\([^"]*\)".*/\1/p')"

[[ -n "$kind_version" ]] || { echo "could not read KYVERNO_VERSION from kind/up.sh" >&2; exit 2; }
[[ -n "$chart_version" ]] || { echo "could not read kyverno_chart_version default" >&2; exit 2; }

app_version="$(curl -fsSL "$INDEX" |
  yq e ".entries.kyverno[] | select(.version == \"$chart_version\") | .appVersion" - |
  head -1)"

if [[ -z "$app_version" || "$app_version" == "null" ]]; then
  echo "chart version $chart_version not found in $INDEX" >&2
  exit 2
fi

if [[ "$app_version" != "$kind_version" ]]; then
  cat >&2 <<EOF
MISMATCH: the two substrates would run different Kyverno versions.

  kind/up.sh                 installs $kind_version
  chart $chart_version ships $app_version

The repo's claim is that the policies applied locally are the policies applied
on a real plane. Pin them to the same version: find the chart whose appVersion
is $kind_version with

  curl -fsSL $INDEX \\
    | yq e '.entries.kyverno[] | select(.appVersion == "$kind_version") | .version' -
EOF
  exit 1
fi

echo "kind installs $kind_version; chart $chart_version ships $app_version -- OK"
