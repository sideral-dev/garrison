SHELL := /bin/sh
.DEFAULT_GOAL := help

include tools.mk

ENGINE := $(shell scripts/container-engine.sh)
COMPOSE := $(ENGINE) compose

.PHONY: help
help: ## List the targets
	@awk 'BEGIN {FS = ":.*## "} /^[a-zA-Z0-9_-]+:.*## / {printf "  %-14s %s\n", $$1, $$2}' Makefile

.PHONY: doctor
doctor: ## Check local prerequisites and say what is missing
	@scripts/doctor.sh

.PHONY: setup
setup: tools ## Install pinned tools (the Flutter SDK among them), frontend dependencies and git hooks; turn the Go and Dart tools' usage reporting off for this user
	@$(BIN)/lefthook install >/dev/null
	@go telemetry off
	@f="$$HOME/.dart-tool/dart-flutter-telemetry.config"; \
	if [ -f "$$f" ]; then sed -i.bak 's/^reporting=1/reporting=0/' "$$f" && rm -f "$$f.bak"; \
	else env -u DASH__SUPPRESS_ANALYTICS -u FLUTTER_SUPPRESS_ANALYTICS $(DART) --disable-analytics >/dev/null; fi
	@$(MAKE) --no-print-directory -C frontend install
	@echo "setup complete"

.PHONY: generate
generate: ## Regenerate all generated code (Go server and client, sqlc, env example, Dart API models, localizations)
	@$(MAKE) --no-print-directory -C backend generate
	@$(MAKE) --no-print-directory -C frontend generate

.PHONY: check-fast
check-fast: $(BIN)/.gitleaks-$(GITLEAKS_VERSION) ## Fast checks: secrets (working tree), generated code, lint, dead code, unit tests. Run often
	@$(MAKE) --no-print-directory -C api check
	@$(MAKE) --no-print-directory -C backend check-fast
	@$(MAKE) --no-print-directory -C frontend check-fast
	@scripts/repo-policy-check.sh
	@scripts/secrets-scan.sh --working-tree

.PHONY: check
check: $(BIN)/.gitleaks-$(GITLEAKS_VERSION) ## Every check except e2e. Must pass before a change is done
	@$(MAKE) --no-print-directory -C api check
	@$(MAKE) --no-print-directory -C backend check
	@$(MAKE) --no-print-directory -C frontend check
	@scripts/repo-policy-check.sh
	@scripts/secrets-scan.sh
	@$(MAKE) --no-print-directory k8s-check workflows-lint

.PHONY: fuzz
fuzz: ## Run every backend fuzz target (FUZZTIME=20s each by default)
	@$(MAKE) --no-print-directory -C backend fuzz

.PHONY: mutation
mutation: ## Backend mutation testing (slow)
	@$(MAKE) --no-print-directory -C backend mutation

.PHONY: image
image: ## Build the backend container image
	@$(MAKE) --no-print-directory -C backend image

.PHONY: image-web
image-web: ## Build the release web app and its distroless container image
	@$(MAKE) --no-print-directory -C frontend build-web image

.PHONY: image-scan
image-scan: ## Build the backend image, fail on fixable high or critical vulnerabilities, write its SBOM
	@$(MAKE) --no-print-directory -C backend image-scan

.PHONY: image-scan-web
image-scan-web: ## Build and scan the web container image, write its SBOM
	@$(MAKE) --no-print-directory -C frontend build-web image-scan

# What `make e2e` runs in frontend/. On Linux, add `e2e-desktop` for the desktop app:
#   make e2e E2E_TARGETS="e2e web-smoke e2e-desktop"
E2E_TARGETS ?= e2e web-smoke

.PHONY: e2e
e2e: up ## End-to-end tests on a fresh API stack that serves the release web build: the app in Chrome (JavaScript and WebAssembly), the release build, then the API log, error report and goroutine leak checks
	@# The API of the e2e stack serves frontend/build/web-release (WEB_DIR), so the build comes
	@# first: the API does not start without it, and the folder must not be replaced
	@# under a running container.
	@$(MAKE) --no-print-directory -C frontend build-web
	@echo "starting the e2e stack (fresh database)"
	@$(COMPOSE) --profile e2e up -d --wait --build --force-recreate backend-e2e >e2e-stack.log 2>&1 \
		|| { cat e2e-stack.log; $(COMPOSE) --profile e2e logs --tail 50 migrate-e2e backend-e2e; exit 1; }
	@status=0; run=$$(date +%s); \
	$(MAKE) --no-print-directory -C frontend $(E2E_TARGETS) E2E_RUN_ID=$$run || status=1; \
	scripts/e2e-log-check.sh "$(COMPOSE)" || status=1; \
	scripts/e2e-crash-check.sh $$run "$(E2E_TARGETS)" || status=1; \
	scripts/api-leak-check.sh || status=1; \
	if [ $$status -ne 0 ]; then \
		$(COMPOSE) --profile e2e logs --no-color backend-e2e >e2e-api.log 2>&1; \
		echo "e2e: failed. The API's log, with the trace ID of every request, is in e2e-api.log."; \
	fi; \
	$(COMPOSE) --profile e2e rm -sf postgres-e2e valkey-e2e migrate-e2e backend-e2e >/dev/null 2>&1; \
	exit $$status

# `make api-fuzz` and `make load-test` need the API of the e2e stack and nothing else. It
# starts without a web build: WEB_DIR is empty and an empty folder is mounted where the
# build would be (compose.yaml), so frontend/build/web-release does not have to exist.
E2E_NO_WEB_FOLDER := deploy/compose/.generated/no-web
E2E_API_ONLY := E2E_WEB_DIR= E2E_WEB_BUILD=./$(E2E_NO_WEB_FOLDER)
# The fuzzer sends what the contract allows, which is not what a collector or GlitchTip
# takes, and it opts its own user in (PATCH /v1/me). With the relays' targets set, a
# report they refuse would be a 503 and fail the run, and one they take would be junk in
# the local Grafana and GlitchTip. So the relays have no target in that run: they are
# fuzzed like every operation and answer 404 once a request is past the checks. What the
# relays forward is tested in Go (stand-in targets) and by `make e2e` (the real ones).
E2E_NO_RELAYS := E2E_DIAGNOSTICS_TRACES_URL= E2E_DIAGNOSTICS_ERRORS_DSN=

.PHONY: api-fuzz
api-fuzz: up ## Fuzz the API from its spec (Schemathesis) on a fresh e2e stack
	@mkdir -p $(E2E_NO_WEB_FOLDER)
	@$(E2E_API_ONLY) $(E2E_NO_RELAYS) $(COMPOSE) --profile e2e up -d --wait --build --force-recreate backend-e2e >e2e-stack.log 2>&1 \
		|| { cat e2e-stack.log; exit 1; }
	@status=0; scripts/api-fuzz.sh "$(COMPOSE)" "$(ENGINE)" >api-fuzz.log 2>&1 || status=1; \
	scripts/api-leak-check.sh >>api-fuzz.log 2>&1 || status=1; \
	if [ $$status -ne 0 ]; then cat api-fuzz.log; echo "api-fuzz: failed (full output: api-fuzz.log)"; \
	else grep -E '^(=+ .*(passed|failed).* =+|Test cases:|  [0-9]+ generated)' api-fuzz.log; fi; \
	$(COMPOSE) --profile e2e rm -sf postgres-e2e valkey-e2e migrate-e2e backend-e2e >/dev/null 2>&1; \
	exit $$status

# Budgets of `make load-test`: k6 thresholds (backend/loadtest/api.js holds the scenarios
# and their rates). A latency budget is about three times what the e2e stack measured on
# a laptop, so it catches a gross regression on any machine; the precise tool is
# `make -C backend bench-compare`. Raising a budget needs operator approval.
# How long every scenario runs.
LOAD_DURATION ?= 30s
# Share of requests that may fail (0 to 1), and iterations k6 may drop because the API
# did not keep up with the arrival rate.
LOAD_MAX_FAILED_RATE := 0
LOAD_MAX_DROPPED_ITERATIONS := 0
# 95th and 99th percentile of the response time of each scenario, in milliseconds.
LOAD_HEALTH_P95_MS := 10
LOAD_HEALTH_P99_MS := 30
LOAD_METHODS_P95_MS := 15
LOAD_METHODS_P99_MS := 35
LOAD_ME_P95_MS := 25
LOAD_ME_P99_MS := 60
LOAD_LOGIN_P95_MS := 150
LOAD_LOGIN_P99_MS := 250
LOAD_UPDATE_ME_P95_MS := 30
LOAD_UPDATE_ME_P99_MS := 75
LOAD_TRACES_P95_MS := 60
LOAD_TRACES_P99_MS := 150
LOAD_BUDGETS = LOAD_DURATION=$(LOAD_DURATION) \
	LOAD_MAX_FAILED_RATE=$(LOAD_MAX_FAILED_RATE) LOAD_MAX_DROPPED_ITERATIONS=$(LOAD_MAX_DROPPED_ITERATIONS) \
	LOAD_HEALTH_P95_MS=$(LOAD_HEALTH_P95_MS) LOAD_HEALTH_P99_MS=$(LOAD_HEALTH_P99_MS) \
	LOAD_METHODS_P95_MS=$(LOAD_METHODS_P95_MS) LOAD_METHODS_P99_MS=$(LOAD_METHODS_P99_MS) \
	LOAD_ME_P95_MS=$(LOAD_ME_P95_MS) LOAD_ME_P99_MS=$(LOAD_ME_P99_MS) \
	LOAD_LOGIN_P95_MS=$(LOAD_LOGIN_P95_MS) LOAD_LOGIN_P99_MS=$(LOAD_LOGIN_P99_MS) \
	LOAD_UPDATE_ME_P95_MS=$(LOAD_UPDATE_ME_P95_MS) LOAD_UPDATE_ME_P99_MS=$(LOAD_UPDATE_ME_P99_MS) \
	LOAD_TRACES_P95_MS=$(LOAD_TRACES_P95_MS) LOAD_TRACES_P99_MS=$(LOAD_TRACES_P99_MS)

.PHONY: load-test
load-test: up ## Load-test the API (k6) on a fresh e2e stack against the LOAD_* budgets, then the API log check and the goroutine leak check
	@mkdir -p $(E2E_NO_WEB_FOLDER)
	@$(E2E_API_ONLY) $(COMPOSE) --profile e2e up -d --wait --build --force-recreate backend-e2e >e2e-stack.log 2>&1 \
		|| { cat e2e-stack.log; exit 1; }
	@status=0; K6_IMAGE=$(K6_IMAGE) $(LOAD_BUDGETS) scripts/load-test.sh "$(COMPOSE)" "$(ENGINE)" >load-test.log 2>&1 || status=1; \
	scripts/api-leak-check.sh >>load-test.log 2>&1 || status=1; \
	if [ $$status -ne 0 ]; then cat load-test.log; echo "load-test: failed (full output: load-test.log)"; \
	else grep -E '^ +(http_reqs|http_req_failed\.|dropped_iterations\.|\{ scenario:)' load-test.log; echo "load-test: within the budgets; no error in the API log; no goroutine leaked (summary: load-test.log)"; fi; \
	$(COMPOSE) --profile e2e rm -sf postgres-e2e valkey-e2e migrate-e2e backend-e2e >/dev/null 2>&1; \
	exit $$status

.PHONY: secrets-scan
secrets-scan: $(BIN)/.gitleaks-$(GITLEAKS_VERSION) ## Scan git history and the working tree for secrets
	@scripts/secrets-scan.sh

.PHONY: workflows-lint
workflows-lint: $(BIN)/.actionlint-$(ACTIONLINT_VERSION) ## Lint the GitHub workflows (actionlint, zizmor)
	@$(BIN)/actionlint -color=false || { echo "workflows: actionlint failed"; exit 1; }
	@# --min-severity low filters informational findings (zizmor reports them as suppressed).
	@$(ENGINE) run --rm -v "$(CURDIR):/repo:ro,z" -w /repo $(ZIZMOR_IMAGE) --offline --min-severity low .github/workflows >zizmor.log 2>&1 \
		|| { cat zizmor.log; echo "workflows: zizmor found problems"; exit 1; }

.PHONY: k8s-check
k8s-check: $(BIN)/.kustomize-$(KUSTOMIZE_VERSION) $(BIN)/.kubeconform-$(KUBECONFORM_VERSION) $(BIN)/.kube-linter-$(KUBE_LINTER_VERSION) $(BIN)/.kubescape-$(KUBESCAPE_VERSION) ## Validate and lint the Kubernetes example
	@TRIVY_IMAGE=$(TRIVY_IMAGE) scripts/k8s-check.sh "$(ENGINE)"

.PHONY: k8s-smoke
k8s-smoke: image image-web $(BIN)/.kustomize-$(KUSTOMIZE_VERSION) $(BIN)/.kind-$(KIND_VERSION) ## Deploy the Kubernetes example to a throwaway kind cluster and check it gets ready
	@scripts/k8s-smoke.sh "$(ENGINE)"

.PHONY: dev-backend
dev-backend: ## Run the API on the host against `make up`
	@$(MAKE) --no-print-directory -C backend dev

.PHONY: dev-web
dev-web: ## Run the app in Chrome with hot reload
	@$(MAKE) --no-print-directory -C frontend dev-web

.PHONY: dev-android
dev-android: ## Run the app on an Android device or emulator
	@$(MAKE) --no-print-directory -C frontend dev-android

.PHONY: dev-desktop
dev-desktop: ## Run the app as a desktop app on this machine
	@$(MAKE) --no-print-directory -C frontend dev-desktop

.PHONY: trace
trace: ## Print the spans and logs of one trace: make trace ID=<trace id>
	@scripts/trace.sh "$(ID)"

.PHONY: certs
certs: ## Generate local certificates and secrets for the compose stack
	@scripts/dev-certs.sh

.PHONY: up
up: certs ## Start Postgres, Valkey, Authelia, the telemetry stack and GlitchTip
	@$(COMPOSE) up -d --wait --quiet-pull >/dev/null 2>&1 || { $(COMPOSE) ps -a; $(COMPOSE) logs --tail 30; exit 1; }
	@$(COMPOSE) exec -T glitchtip ./manage.py shell <deploy/compose/glitchtip/provision.py >glitchtip-provision.log 2>&1 \
		|| { cat glitchtip-provision.log; echo "up: GlitchTip could not be set up"; exit 1; }
	@echo "Grafana   http://localhost:3000 (no login)"
	@echo "GlitchTip http://localhost:8010 (dev@garrison.invalid / the password in deploy/compose/.generated/glitchtip-password)"
	@echo "Authelia  https://authelia.localhost:9091 (alice / garrison-dev-password, CA: deploy/compose/.generated/ca.crt)"
	@echo "Postgres  localhost:5432 (db garrison; roles garrison_app, garrison_migrate)"
	@echo "Valkey    localhost:6379 (user garrison)"
	@echo "OTLP      localhost:4317 (gRPC), localhost:4318 (HTTP)"

.PHONY: down
down: ## Stop the local services, keep their data
	@$(COMPOSE) down --remove-orphans >/dev/null 2>&1

.PHONY: reset
reset: ## Stop the local services and delete their data
	@$(COMPOSE) down --remove-orphans --volumes >/dev/null 2>&1

.PHONY: ps
ps: ## Show the state of the local services
	@$(COMPOSE) ps -a

.PHONY: logs
logs: ## Print recent logs of the local services (SERVICE=name to filter)
	@$(COMPOSE) logs --tail 100 $(SERVICE)
