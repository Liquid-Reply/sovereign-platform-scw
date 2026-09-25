SHELL := /usr/bin/env bash
ROOT  := $(shell pwd)

.PHONY: help audit prove score fmt validate kind-up kind-down demo clean

help:
	@echo "audit      structured JSON audit of the manifests in this repo"
	@echo "prove      human-readable residency proof (T=<tenant>)"
	@echo "score      sovereignty score, as a jq expression over the audit"
	@echo "fmt        terraform fmt -recursive"
	@echo "validate   terraform validate for every root module"
	@echo "kind-up    two local planes (fr, nl) with policies installed"
	@echo "demo       run the fr -> nl denial against the local planes"
	@echo "kind-down  destroy the local planes"

audit:
	@./audits/audit.sh --from-dir $(ROOT)

prove:
	@./audits/prove-residency-of-tenant.sh $(or $(T),team-data-platform)

score:
	@./audits/audit.sh --from-dir $(ROOT) | jq -f audits/score.jq

fmt:
	@terraform fmt -recursive infra/

validate:
	@set -e; for d in infra/envs/scaleway/*/; do \
	  echo "--- $$d"; \
	  (cd $$d && terraform init -backend=false -input=false >/dev/null && terraform validate); \
	done

kind-up:
	@./kind/up.sh

demo:
	@./demo/deny-fr-to-nl.sh

kind-down:
	@./kind/down.sh
