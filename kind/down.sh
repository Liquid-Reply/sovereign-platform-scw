#!/usr/bin/env bash
set -euo pipefail
for j in fr nl; do kind delete cluster --name "sov-$j" 2>/dev/null || true; done
echo "planes destroyed"
