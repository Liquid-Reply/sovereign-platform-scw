#!/usr/bin/env bash
# Assert the Dockerfile's Go base image can build what go.mod requires.
#
# This exists because the failure mode is asymmetric: with GOTOOLCHAIN=auto a
# developer machine silently downloads whatever go.mod asks for, so a mismatch
# is invisible locally and fails only in the container build. The go directive
# is driven by the k8s.io/* libraries, which move it on their own schedule.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

required="$(awk '/^go /{print $2; exit}' "$HERE/go.mod")"
# Match the golang base image wherever it sits on the FROM line: it carries
# `--platform=$BUILDPLATFORM` so the build cross-compiles for amd64 Kapsule
# nodes. Anchoring on "^FROM golang:" broke the moment that flag was added.
base="$(sed -n 's/^FROM .*golang:\([^ ]*\).*/\1/p' "$HERE/Dockerfile" | head -1)"

[[ -n "$required" ]] || { echo "could not read the go directive from go.mod" >&2; exit 2; }
[[ -n "$base" ]]     || { echo "could not read the golang base image from Dockerfile" >&2; exit 2; }

# The base may be "1.26" against a required "1.26.0", so pad both to three
# components before comparing.
pad() { IFS=. read -r a b c <<<"$1"; printf '%d.%d.%d' "${a:-0}" "${b:-0}" "${c:-0}"; }
req="$(pad "$required")"; got="$(pad "$base")"

if [[ "$(printf '%s\n%s\n' "$req" "$got" | sort -V | head -1)" != "$req" ]]; then
  echo "MISMATCH: Dockerfile uses golang:$base but go.mod requires go >= $required" >&2
  echo "Bump the FROM line in reconciler/Dockerfile." >&2
  exit 1
fi
echo "go.mod requires $required; Dockerfile provides $base -- OK"
