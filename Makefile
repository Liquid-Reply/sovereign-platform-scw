SHELL := /usr/bin/env bash
ROOT  := $(shell pwd)

.PHONY: help audit prove score fmt validate kind-up kind-down demo clean
.PHONY: kind-lib-test audit-test test

help:
	@echo "audit      structured JSON audit of the manifests in this repo"
	@echo "prove      human-readable residency proof (T=<tenant>)"
	@echo "score      sovereignty score, as a jq expression over the audit"
	@echo "fmt        terraform fmt -recursive"
	@echo "validate   terraform validate for every root module"
	@echo "kind-up    two local planes (fr, nl) with policies installed"
	@echo "demo       run the fr -> nl denial against the local planes"
	@echo "kind-down  destroy the local planes"
	@echo "reconciler-test   go vet + unit tests for the in-plane reconciler"
	@echo "kind-lib-test     unit-test the readiness gate (no cluster needed)"
	@echo "check-kyverno     kind and the Helm chart install the same Kyverno"
	@echo "check-locks       every Terraform root locks the same provider versions"
	@echo "audit-test        unit-test the audit's cluster-mode answers (no cluster needed)"
	@echo "test              audit + audit-test + kind-lib-test + check-locks + reconciler-test"
	@echo "kind-up-full      build+load the reconciler, then bring both planes up"
	@echo "preflight         check a Scaleway account before applying (read-only)"
	@echo "reconciler-push   cross-build for amd64 and push to a plane's registry"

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

# Everything that needs neither a cluster nor cloud credentials. This is what
# CI runs.
test: audit audit-test kind-lib-test check-locks reconciler-test

audit-test:
	@./audits/audit_test.sh

kind-lib-test:
	@./kind/lib_test.sh

# Needs network: it resolves the Helm chart version to the Kyverno version it
# ships, which is the only way to tell that the two substrates agree.
.PHONY: check-kyverno
check-kyverno:
	@./hack/check-kyverno-version.sh

# No network: compares the committed .terraform.lock.hcl files with each other.
.PHONY: check-locks
check-locks:
	@./hack/check-provider-locks.sh

demo:
	@./demo/deny-fr-to-nl.sh

kind-down:
	@./kind/down.sh

# --- reconciler -----------------------------------------------------------
.PHONY: reconciler-test reconciler-build reconciler-image reconciler-kind-load
.PHONY: reconciler-check-go kind-up-full

RECONCILER_IMAGE ?= sovereignty-reconciler:dev

reconciler-test:
	@cd reconciler && go vet ./... && go test ./... -count=1

reconciler-build:
	@cd reconciler && go build ./...

reconciler-image: reconciler-check-go
	@cd reconciler && docker build -t $(RECONCILER_IMAGE) .

reconciler-check-go:
	@./reconciler/hack/check-go-version.sh

# Build, load into both planes, then bring the planes up -- chained, so a
# failed build never leaves a Deployment pointing at a missing image.
reconciler-kind-load: reconciler-image
	@for j in fr nl; do kind load docker-image $(RECONCILER_IMAGE) --name sov-$$j; done
	@echo "loaded into sov-fr and sov-nl"

kind-up-full: reconciler-kind-load
	@RECONCILER_IMAGE=$(RECONCILER_IMAGE) $(MAKE) kind-up

# --- scaleway -------------------------------------------------------------
.PHONY: preflight reconciler-push

# Kapsule nodes are amd64. A native build on an arm64 laptop produces an image
# that works in local kind -- whose nodes are containers on that same laptop --
# and dies on Kapsule with "exec format error". The Dockerfile cross-compiles;
# this is where the target platform is named.
SCW_PLATFORM   ?= linux/amd64
SCW_REGISTRY   ?=
RECONCILER_TAG ?= v0.2.0

# Read-only check of a Scaleway account against what infra/ will ask of it.
# PLANES="fr nl" make preflight
preflight:
	@./infra/preflight.sh $(or $(PLANES),fr)

reconciler-push: reconciler-check-go
	@if [ -z "$(SCW_REGISTRY)" ]; then \
	  echo "SCW_REGISTRY is not set. Take it from the plane's own output, so the"; \
	  echo "image lands in the jurisdiction that will pull it:"; \
	  echo; \
	  echo "  cd infra/envs/scaleway/data-plane-fr"; \
	  echo "  SCW_REGISTRY=\$$(terraform output -raw registry_endpoint) \\"; \
	  echo "    make -C ../../../.. reconciler-push"; \
	  exit 1; \
	fi
	cd reconciler && docker build --platform $(SCW_PLATFORM) \
	  -t $(SCW_REGISTRY)/sovereignty-reconciler:$(RECONCILER_TAG) .
	docker push $(SCW_REGISTRY)/sovereignty-reconciler:$(RECONCILER_TAG)
	@echo
	@echo "Set this for the plane, then apply:"
	@echo "  reconciler_image = \"$(SCW_REGISTRY)/sovereignty-reconciler:$(RECONCILER_TAG)\""
