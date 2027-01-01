SHELL := /bin/sh
.DEFAULT_GOAL := help

include ../tools.mk

export GOFLAGS := -mod=readonly

GOLANGCI_LINT := $(BIN)/golangci-lint
GOTESTSUM := $(BIN)/gotestsum
OAPI_CODEGEN := $(BIN)/oapi-codegen
SQLC := $(BIN)/sqlc
NILAWAY := $(BIN)/nilaway
GOVULNCHECK := $(BIN)/govulncheck
DEADCODE := $(BIN)/deadcode
GREMLINS := $(BIN)/gremlins
GO_MODERN_GUIDELINES := $(BIN)/go-modern-guidelines
BENCHSTAT := $(BIN)/benchstat

SQUAWK := $(BIN)/squawk
ENGINE := $(shell ../scripts/container-engine.sh)

MODULE := github.com/sideral-dev/garrison/backend
# Share of statements in hand-written code that tests must execute. Lowering it needs
# operator approval. Generated code, test support and cmd wiring are not counted.
COVERAGE_MIN := 80
TEST_FLAGS := -race -shuffle=on -count=1

# Benchmarks (`bench`, `bench-compare`; scripts/bench.sh).
# How many times each benchmark runs: benchstat needs several runs to tell a change from noise.
BENCH_COUNT ?= 10
# Which benchmarks run (a `go test -bench` pattern), and extra `go test` flags:
# BENCH_FLAGS=-short leaves out the benchmarks that need Valkey.
BENCH ?= .
BENCH_FLAGS ?=
# Commit `bench-compare` compares the working tree with. Empty: the merge base with origin/main.
BASE ?=
# A benchmark may be this many percent slower than on BASE, or allocate this much more.
# Raising it needs operator approval.
BENCH_MAX_REGRESSION ?= 10
# What fails `bench-compare`: time, allocations or both. CI gates on allocations only;
# its runners are too noisy for times.
BENCH_GATE ?= time allocations
BENCH_ENV = BENCHSTAT="$(BENCHSTAT)" BENCH_COUNT="$(BENCH_COUNT)" BENCH="$(BENCH)" BENCH_FLAGS="$(BENCH_FLAGS)" \
	BASE="$(BASE)" BENCH_MAX_REGRESSION="$(BENCH_MAX_REGRESSION)" BENCH_GATE="$(BENCH_GATE)"

# Files written by `make generate`. `make generate-check` fails when they change.
GENERATED := internal/gen .env.example

.PHONY: help
help: ## List the targets
	@awk 'BEGIN {FS = ":.*## "} /^[a-zA-Z0-9_-]+:.*## / {printf "  %-16s %s\n", $$1, $$2}' Makefile

.PHONY: generate
generate: $(BIN)/.oapi-codegen-$(OAPI_CODEGEN_VERSION) $(BIN)/.sqlc-$(SQLC_VERSION) ## Regenerate code from the OpenAPI spec, the SQL and the config struct
	@sh tools/generate-api.sh "$(OAPI_CODEGEN)"
	@$(SQLC) generate
	@go run ./cmd/envexample > .env.example

.PHONY: generate-check
generate-check: ## Fail when generated files are stale
	@before=$$(find $(GENERATED) -type f | sort | xargs shasum -a 256); \
	$(MAKE) --no-print-directory generate; \
	after=$$(find $(GENERATED) -type f | sort | xargs shasum -a 256); \
	if [ "$$before" != "$$after" ]; then \
		echo "backend: generated files were stale. They are regenerated now: review them and run the check again."; \
		exit 1; \
	fi

.PHONY: fmt
fmt: $(BIN)/.golangci-lint-$(GOLANGCI_LINT_VERSION) ## Format the code
	@$(GOLANGCI_LINT) fmt ./...

.PHONY: modern-go
modern-go: $(BIN)/.go-modern-guidelines-$(GO_MODERN_GUIDELINES_VERSION) ## Modern Go idioms for this module's Go version; ID="<id> ..." explains them
	@if [ -n "$(ID)" ]; then $(GO_MODERN_GUIDELINES) explain $(ID); else $(GO_MODERN_GUIDELINES) list --file-path go.mod; fi

.PHONY: lint
lint: $(BIN)/.golangci-lint-$(GOLANGCI_LINT_VERSION) ## Run the linters (config: .golangci.yml)
	@$(GOLANGCI_LINT) run ./... || { echo "backend: lint failed. Fix the code; do not weaken .golangci.yml."; exit 1; }

.PHONY: test-unit
test-unit: $(BIN)/.gotestsum-$(GOTESTSUM_VERSION) ## Unit tests only (no containers)
	@$(GOTESTSUM) --format pkgname-and-test-fails --format-hide-empty-pkg --hide-summary=skipped -- -short -race -shuffle=on -count=1 ./...

.PHONY: test
test: $(BIN)/.gotestsum-$(GOTESTSUM_VERSION) ## Every test, including integration tests on real Postgres and Valkey; enforces the coverage floor
	@mkdir -p reports
	@$(GOTESTSUM) --format pkgname-and-test-fails --format-hide-empty-pkg --hide-summary=skipped -- $(TEST_FLAGS) \
		-coverpkg=./internal/... -coverprofile=reports/coverage.raw ./...
	@grep -vE '^$(MODULE)/internal/(gen|testenv)/' reports/coverage.raw > reports/coverage.out
	@go tool cover -func=reports/coverage.out | awk -v min=$(COVERAGE_MIN) '/^total:/ { \
		sub("%", "", $$3); \
		if ($$3 + 0 < min) { printf "backend: coverage is %s%%, below the floor of %d%%. Add tests (see reports/coverage.out); do not lower the floor.\n", $$3, min; exit 1 } \
		printf "coverage %s%% (floor %d%%)\n", $$3, min }'

reports:
	@mkdir -p reports

.PHONY: nilaway
nilaway: $(BIN)/.nilaway-$(NILAWAY_VERSION) ## Find possible nil dereferences in non-test code
	@$(NILAWAY) -test=false -include-pkgs=$(MODULE) -exclude-pkgs=$(MODULE)/internal/gen ./... \
		|| { echo "backend: nilaway found a possible nil dereference. Guard it; do not suppress it."; exit 1; }

.PHONY: vuln
vuln: $(BIN)/.govulncheck-$(GOVULNCHECK_VERSION) | reports ## Fail on known vulnerabilities reachable from the code
	@$(GOVULNCHECK) ./... >reports/govulncheck.txt 2>&1 \
		|| { grep -E '^Vulnerability|^    (Found in|Fixed in)|^  [A-Z]' reports/govulncheck.txt; \
		     echo "backend: known vulnerabilities (full report: backend/reports/govulncheck.txt). Upgrade to the fixed versions."; exit 1; }

.PHONY: deadcode
deadcode: $(BIN)/.deadcode-$(DEADCODE_VERSION) ## Fail on functions that nothing calls
	@unused=$$($(DEADCODE) -test ./... | grep -v '^internal/gen/' || true); \
	if [ -n "$$unused" ]; then echo "$$unused"; echo "backend: unreachable functions. Delete them."; exit 1; fi

.PHONY: migrations-lint
migrations-lint: $(BIN)/.squawk-$(SQUAWK_VERSION) | reports ## Flag migrations that lock tables or break the running version (squawk)
	@NO_COLOR=1 $(SQUAWK) --config db/migrations/.squawk.toml db/migrations/*.sql >reports/squawk.txt 2>&1 \
		|| { cat reports/squawk.txt; echo "backend: unsafe migration. Rules: https://squawkhq.com/docs/rules"; exit 1; }

.PHONY: deps-age
deps-age: ## Fail when a module of go.mod or a Go tool of tools.mk is younger than 7 days (Go and Google teams aside)
	@../scripts/go-deps-age.sh

.PHONY: architecture-check
architecture-check: ## Check typed Go boundaries and exercise the compiled vet driver
	@go build -o "$(BIN)/garrison-architecture" ./tools/architecture
	@go vet -vettool="$(BIN)/garrison-architecture" ./...
	@sh tools/architecture/check.sh "$(BIN)/garrison-architecture"

.PHONY: check-fast
check-fast: generate-check architecture-check lint nilaway deadcode migrations-lint test-unit ## Generated-code drift, lint, nilaway, dead code, migration lint, unit tests

.PHONY: check
check: generate-check architecture-check lint nilaway deadcode migrations-lint test vuln deps-age ## Everything that gates a backend change
	@go mod verify >/dev/null

.PHONY: bench
bench: $(BIN)/.benchstat-$(BENCHSTAT_VERSION) ## Run the benchmarks BENCH_COUNT times each (slow; not part of check); results in reports/bench.txt
	@$(BENCH_ENV) ../scripts/bench.sh run

.PHONY: bench-compare
bench-compare: $(BIN)/.benchstat-$(BENCHSTAT_VERSION) ## Did this change make it slower? Benchmarks of BASE and of the working tree, compared (slow; needs a quiet machine)
	@$(BENCH_ENV) ../scripts/bench.sh compare

.PHONY: mutation
mutation: $(BIN)/.gremlins-$(GREMLINS_VERSION) ## Mutation testing (slow; scheduled in CI, not part of check)
	@mkdir -p reports
	@$(GREMLINS) unleash --config .gremlins.yaml --output reports/mutation.json .

.PHONY: fuzz
fuzz: ## Run every fuzz target for FUZZTIME each (default 20s)
	@grep -rnE '^func Fuzz[A-Za-z0-9_]+\(' --include='*_test.go' internal \
	| while IFS=: read -r file _ sig; do \
		pkg=$$(dirname "$$file"); \
		target=$$(printf '%s' "$$sig" | sed -E 's/^func (Fuzz[A-Za-z0-9_]+)\(.*/\1/'); \
		go test "./$$pkg" -run '^$$' -fuzz "^$$target\$$" -fuzztime "$${FUZZTIME:-20s}" >/dev/null \
			|| { echo "backend: $$pkg/$$target found a failing input (saved under $$pkg/testdata/fuzz). Fix the code and keep the input."; exit 1; }; \
	done

.PHONY: image
image: ## Build the container image localhost/garrison-api:dev
	@$(ENGINE) build --quiet -t localhost/garrison-api:dev --build-arg VERSION=$$(git rev-parse --short HEAD 2>/dev/null || echo dev) -f Dockerfile .. >/dev/null

# Trivy otherwise asks its vendor for a newer version on every scan, with an identifier
# of this machine.
TRIVY_QUIET := -e TRIVY_DISABLE_TELEMETRY=true -e TRIVY_SKIP_VERSION_CHECK=true

.PHONY: image-scan
image-scan: image ## Fail on fixable high or critical vulnerabilities in the image; SBOM to reports/
	@mkdir -p reports
	@$(ENGINE) save localhost/garrison-api:dev -o reports/image.tar
	@$(ENGINE) run --rm $(TRIVY_QUIET) -v "$(CURDIR)/reports:/reports:ro,z" -v garrison-trivy-cache:/root/.cache/trivy $(TRIVY_IMAGE) \
		image --quiet --input /reports/image.tar --ignore-unfixed --severity HIGH,CRITICAL --exit-code 1 >reports/image-scan.txt 2>&1 \
		|| { cat reports/image-scan.txt; rm -f reports/image.tar; echo "image: fixable high or critical vulnerabilities. Upgrade the base image or the Go dependency."; exit 1; }
	@$(ENGINE) run --rm $(TRIVY_QUIET) -v "$(CURDIR)/reports:/reports:ro,z" -v garrison-trivy-cache:/root/.cache/trivy $(TRIVY_IMAGE) \
		image --quiet --input /reports/image.tar --format cyclonedx >reports/garrison-api.sbom.cdx.json
	@rm -f reports/image.tar
	@echo "image: no fixable high or critical vulnerabilities; SBOM: backend/reports/garrison-api.sbom.cdx.json"

.PHONY: build
build: ## Build the api binary into bin/
	@CGO_ENABLED=0 go build -trimpath -o bin/api ./cmd/api

.PHONY: migrate
migrate: ## Apply pending migrations to the local database (settings: dev.env, then .env)
	@set -a; . ./dev.env; if [ -f .env ]; then . ./.env; fi; set +a; LOG_LEVEL=warn go run ./cmd/api migrate up

.PHONY: dev
dev: migrate ## Run the API on the host against `make up` (settings: dev.env, then .env)
	@set -a; . ./dev.env; if [ -f .env ]; then . ./.env; fi; set +a; go run ./cmd/api serve
