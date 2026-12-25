SHELL := /bin/sh
.DEFAULT_GOAL := check

include ../tools.mk

VACUUM := $(BIN)/vacuum
OASDIFF := $(BIN)/oasdiff
LINT := $(VACUUM) lint -r ruleset.yaml --ignore-file lint-ignore.yaml -b -q --no-update-check -n info

# Git ref whose spec `make breaking` compares against.
BASE ?= origin/main

.PHONY: check
check: lint lint-selftest ## Everything that gates a spec change

.PHONY: lint
lint: $(BIN)/.vacuum-$(VACUUM_VERSION) ## Lint openapi.yaml; any finding fails
	@$(LINT) -x openapi.yaml >/dev/null 2>&1 || { $(LINT) -d -a --no-clip openapi.yaml; echo "api: spec lint failed. Rules: api/ruleset.yaml. Conventions: api/AGENTS.md"; exit 1; }

.PHONY: lint-selftest
lint-selftest: $(BIN)/.vacuum-$(VACUUM_VERSION) ## Prove every garrison-* lint rule still fires
	@VACUUM=$(VACUUM) ./lint-selftest.sh

.PHONY: breaking
breaking: $(BIN)/.oasdiff-$(OASDIFF_VERSION) ## Fail on breaking changes against BASE (default origin/main)
	@if git cat-file -e "$(BASE):api/openapi.yaml" 2>/dev/null; then \
		$(OASDIFF) breaking "$(BASE):api/openapi.yaml" openapi.yaml --fail-on ERR \
			|| { echo "api: breaking change against $(BASE). Add a field or a new version instead of changing one."; exit 1; }; \
	else \
		echo "api: no spec at $(BASE); fetch $(BASE) or pass BASE=<ref>" >&2; \
		exit 1; \
	fi
