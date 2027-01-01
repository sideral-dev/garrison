# Engineering Guide

This document summarizes the architecture, conventions, security posture, testing strategy, and automation that govern **garrison**. It intentionally omits pinned version numbers and ephemeral details so it stays current as dependencies evolve.

---

## Languages & Stack

- **Backend (`backend/`)**: Go using the standard library HTTP server, PostgreSQL (with `pgx`, `sqlc`, and `goose`), Valkey, and OpenTelemetry.
- **Frontend (`frontend/`)**: Flutter and Dart targeting web (WebAssembly with JavaScript fallback), Android, iOS, macOS, Linux, and Windows, using Material 3, `go_router`, `provider`, `package:http`, and ARB localization.
- **Contract (`api/`)**: OpenAPI as the single source of truth shared between backend and frontend.
- **Infrastructure & Tooling**: Shell scripts (POSIX `sh`), Docker/Podman Compose for local development and end-to-end stacks, Kustomize-based Kubernetes manifests, GitHub Actions for CI/CD, and Renovate for automated dependency updates.

---

## API Contract & Code Generation

- **Spec-first workflow**: All API changes begin in `api/openapi.yaml`. Code is regenerated from the spec before implementation; generated files are never edited by hand.
- **Generated artifacts**:
  - Go strict server interface and types (`oapi-codegen`).
  - Typed SQL accessors (`sqlc`).
  - Environment variable reference (`backend/.env.example` generated from the Go config struct tags).
  - Dart API models (`frontend/tool/generate_api.dart`).
  - Pseudo-localization (`app_en_XA.arb`) and Dart localization bindings.
- **Drift prevention**: Checks fail fast whenever any generated artifact is out of sync with its source.
- **Contract linting & self-testing**: Custom OpenAPI rules enforce versioned kebab-case paths, camelCase fields and operation IDs, UUID identifiers, RFC 3339 UTC timestamps, RFC 9457 `application/problem+json` errors, `Trace-Id` response headers, `Retry-After` on rate limits, `additionalProperties: false`, bounded lengths, cursor pagination, and authenticated-by-default operations. Every custom rule is paired with a known violation fixture (`api/testdata/violations.yaml`) so CI proves the rules still fire.
- **Compatibility**: Inside `/v1`, only backwards-compatible changes are allowed. Breaking-change detection (`oasdiff`) runs against pull request target branches in CI.

---

## Backend Engineering & Conventions

- **Layering**: Strict import boundaries enforced by `depguard` — thin entrypoints (`cmd/`) → composition root (`internal/app`) → vertical feature slices (`internal/feature/<name>`) → shared plumbing (`internal/platform/<name>`).
- **Modern Go & style**: Idiomatic Go guided by the module's Go version guidelines (`use-modern-go`) and Google Go style guidance (`backend/.agents/skills/`). Formatting (`gofumpt`, `gci`) and static analysis (`golangci-lint`, `nilaway`, `deadcode`) run as mandatory gates.
- **Explicit error handling**: Expected client-facing failures return typed `*apierror.Error` values mapped from spec `ErrorCode`s; unexpected errors become `500` responses with trace IDs. Ignored or blank-assigned errors are lint failures.
- **JSON & parsing**: Uses Go's `encoding/json/v2` and `encoding/json/jsontext` exclusively, with strict I-JSON request validation before handlers run.
- **Time, config & secrets**:
  - Time is injected via a `clock.Clock` interface (direct `time.Now` calls are forbidden except for OS socket deadlines).
  - All configuration is read once through `internal/platform/config` from environment variables.
  - Secrets are wrapped in `secret.Value` and only unwrapped at point of use.
- **Go architecture** — `make -C backend architecture-check` runs the repository vet driver on compiled packages including generated production callers. It checks HTTP constructor identity and TLS fields using compiler types. Tests supply their own transports. Keep runtime negotiation tests and the syntax fallback for files outside the current build. Both backend gates run the driver and its regression fixtures.
- **Concurrency & outbound I/O**: No bare `http.Client{}` instances; outbound calls use dedicated constructors with explicit timeouts, transport limits, and redirect/proxy rules. Mutexes are never held across network I/O; concurrent fetches are coalesced. Bounded lifetimes use `errgroup`/`WaitGroup` rather than manual error channels.
- **Database discipline**:
  - Forward-only `goose` migrations checked by `squawk` for lock safety and expand/contract compatibility with running versions.
  - Split PostgreSQL roles: a migration role owns the schema and isolated `migrations` schema; the runtime role has DML-only access.
  - All SQL lives in `db/queries/` (no inline SQL in Go), timestamps come from the injected clock (no `now()` in SQL), unique-violation handlers check constraint names, and authenticated user queries exclude disabled accounts.
- **Valkey discipline**: Keys are prefixed with `garrison:`. ACLs use explicit command allowlists (no wildcards), mirrored across local Compose, Kubernetes, and smoke tests. Multi-key invariants execute atomically in Lua.
- **Request pipeline**: Tracing → route pattern → trace ID → access log → recover → security headers → CORS → deadline → client IP → cross-origin check → authenticate → rate limit → router → body limit → require session → OpenAPI validation → validated body limit → handler. Health probes bypass tracing, logging, and rate limiting.
- **Static web serving**: Served safely through Go's `os.Root` with SPA fallback, precompressed `.gz` negotiation, immutable caching for content-hashed assets, and `no-cache` elsewhere.

---

## Frontend Engineering & Conventions

- **Layered MVVM architecture**: Strict boundaries enforced by architecture tests (`frontend/test/architecture_test.dart`) — `ui/features/<name>/{views,view_models}` → `data/repositories` → `data/services` → `domain/models`. Features never import each other; third-party packages are confined to single wrapper files.
- **State & lifecycle safety**:
  - Views receive view models via constructor and dispose them through `ViewModelHost`; owned providers use `create:` for clean disposal.
  - Async `ChangeNotifier`s guard notifications with disposal checks; repository methods snapshot `(server, epoch, userId)` across `await` boundaries to discard stale responses.
  - Domain models are `@immutable` with value equality to prevent redundant rebuilds.
  - Server-bound modal dialogs dismiss themselves when a session ends.
- **Type safety & exhaustive error handling**:
  - Strict Dart analysis with fatal infos/warnings plus `dart_code_linter` banning `!` non-null assertions, `dynamic`, uninitialized `late`, unawaited async callbacks, `throw` inside `catch`, and assertion-free tests.
  - Expected failures return `@useResult Result<T>` values handled with exhaustive `switch` statements (no `default`/`_`). User actions execute through `Command`.
  - Uncaught errors route centrally to `ErrorReporter`.
- **HTTP client discipline**: All API calls pass through `ApiClient` with explicit deadlines, redirects disabled, safe retries (`GET` on network/5xx only), and errors translated strictly by `ErrorCode` (never server-provided `detail` text).
- **Localization & accessibility**:
  - No hard-coded user-visible text; strings come from ARB files checked for missing, unknown, and unused keys.
  - Generated pseudo-localization (`en_XA`) accents text outside placeholders and pads length to catch overflows and untranslated literals.
  - Colors live only in theme files; interactive/tested widgets declare centralized keys; layouts adapt by window width (`LayoutBuilder`), not platform.
  - Every screen is verified for tap targets, labels, and contrast across themes and screen sizes.
- **Server-agnostic builds**: Release builds embed no server URL. Web talks to its own origin; native builds prompt for a server URL on first launch, validate its form and contract compatibility, and bind stored session tokens to the canonical server URL.

---

## Testing Strategy & Quality Gates

Every gate follows the rule: **fix the code, never weaken the gate**.

| Layer | What Runs | Key Enforcement / Budgets |
|---|---|---|
| **Fast Local / Pre-commit** (`make check-fast`) | OpenAPI lint + custom rule self-test, generated-code drift, formatting, Go and Dart linters, `nilaway`, dead-code checks, migration linting (`squawk`), localization checks, dependency pin checks, repository policy checks, unit and widget tests | Runs in parallel via `lefthook.yml` on staged/touched paths |
| **API Contract** (`make -C api check`, `breaking`) | OpenAPI lint rules, `testdata/violations.yaml` self-test proving every custom rule fires, and `oasdiff` breaking-change check against the PR target branch | Blocks contract violations and breaking `/v1` changes |
| **Backend Unit & Integration** (`make -C backend test`) | Race detector, shuffled test order, no cache; real PostgreSQL and Valkey via `testcontainers`; fake OIDC provider; black-box HTTP tests validating every response against OpenAPI and asserting no remembered secrets leak into logs; `goleak` | Statement coverage floor (`COVERAGE_MIN` in `backend/Makefile`) |
| **Frontend Unit & Widget** (`make -C frontend test`) | Randomized test order, in-memory fakes (no mock libraries), architecture import/lifecycle tests, accessibility tests (tap targets, labels, contrast across themes and sizes), and env-var isolation checks verifying external `SENTRY_*` vars have no effect | Line coverage floor (`COVERAGE_MIN` in `frontend/Makefile`) |
| **Go Fuzzing** (`make fuzz`) | Every `Fuzz...` target for parsers of untrusted input | Runs locally and in CI; failing inputs are kept as regression seeds |
| **API Contract Fuzzing** (`make api-fuzz`) | Schemathesis against a live e2e container stack (with custom media-type hooks so non-JSON endpoints like Sentry envelopes are fuzzed), plus goroutine leak check | Fails on any `5xx`, contract violation, or leaked goroutine |
| **End-to-End** (`make e2e`) | Fresh Compose e2e stack serving the release web build; runs `E2E_TARGETS` (default: `e2e web-smoke` — Chrome across **JavaScript** and **WebAssembly**, plus `web_smoke` for headers, cross-origin isolation, CSP, zero third-party requests, OIDC cookie SSO, blocked storage); CI adds `e2e-desktop` (Linux desktop with `xvfb`, keyring, stand-in browser); optional Android (`e2e-device`). Always followed by API error-log/panic check (printing `make trace ID=...` commands), GlitchTip crash-issue delivery check per platform, and pprof `goroutineleak` check | Full user-visible, security-header, telemetry, and leak verification |
| **Load Testing** (`make load-test`) | Constant-arrival-rate k6 scenarios against a fresh e2e stack, followed by API error-log and goroutine leak checks | Zero failed requests, zero dropped iterations, and per-endpoint p95/p99 latency budgets (`LOAD_*` in root `Makefile`) |
| **Micro-Benchmarks** (`make -C backend bench-compare`) | `benchstat` comparing the working tree against the target branch | Fails past `BENCH_MAX_REGRESSION` (CI gates on allocations) |
| **Frontend Size & Perf Budgets** | Release size checks for web (WebAssembly and JavaScript), per-ABI Android APKs, and Linux desktop bundles; profile-mode start-up and frame-time (build/raster p90/p99) runs (`perf-device`, `perf-desktop`) | Enforced by `*_BUDGET_KB` and `*_BUDGET_MS_*` variables in `frontend/Makefile` |
| **Kubernetes Validation** (`make k8s-check`, `k8s-smoke`) | `kubeconform`, `kube-linter`, `kubescape` (NSA/MITRE), and `Trivy` (including trusted-registry policy), plus smoke deploy to a throwaway `kind` cluster | Enforces Pod Security `restricted` and user namespaces (`hostUsers: false`) in CI |
| **Security & Supply Chain** | `gitleaks` (staged pre-commit + full git history), `govulncheck`, `osv-scanner`, `Trivy` image scans + CycloneDX SBOMs, `actionlint`, `zizmor`, and `deps-age` release-age cooldown checks | Weekly scheduled CI scan catches newly disclosed CVEs and drifting pins |
| **Mutation Testing** (`.github/workflows/mutation.yml`) | Weekly `gremlins` backend run with cross-package test execution and test selection | Informative artifact surfacing lines whose behavior no test verifies |

### Accepted Performance Tradeoffs

- **Fixed-window rate limiting (`internal/platform/ratelimit`):** atomic `INCR` + `PEXPIRE`
  in Lua can allow up to 2× the configured count across a window boundary in exchange for
  single-key O(1) memory and minimal Valkey work.
- **Coalesced OIDC discovery (`internal/feature/auth/oidc.go`):** the singleflight leader
  uses `context.WithoutCancel(ctx)` with a 10 s timeout so one caller disconnecting does
  not abort discovery for other concurrent waiters; each waiter still honors its own
  context cancellation.
- **Bounded 3× JSON body decoding (`internal/platform/httpserver/validate.go`):** bodies
  are read once for I-JSON checking (`jsontext.Value.IsValid`), then decoded by
  `kin-openapi` for contract validation, and finally decoded into the strict server
  request type. Bodies are capped by `BodyLimit` (32 KiB default, 1 MiB diagnostics) and
  guarded by `make -C backend bench-compare`.

---

## Privacy & Diagnostics

- **No personal data in telemetry**: Logs, span attributes, metric labels, error messages, and crash reports never include usernames, emails, IP addresses, user agents, tokens, request bodies, or rejected user inputs.
- **Opt-in diagnostics only**: Client traces and uncaught error reports are disabled until a signed-in user explicitly opts in via their profile and the server configures relay targets. Withdrawing consent, signing out, or switching servers immediately closes the diagnostics gate and discards queued data.
- **Relay architecture**: All client diagnostics go exclusively through API relay endpoints (`/v1/diagnostics/traces`, `/v1/diagnostics/errors`), never directly to third-party collectors or error trackers. Relays strip caller identity, client IP, incoming headers, and trace context, and replace Sentry DSNs server-side.
- **Trace correlation**: Requests carry `traceparent`, and error responses return a `Trace-Id` header and body field so operators can correlate failures locally (`make trace ID=...`) without exposing personal data.

---

## Telemetry & Observability

- **Structured logging**: Uses Go's `log/slog` via injected context-aware loggers with constant messages, typed `slog.Attr` fields, and `snake_case` keys. No global logger or `fmt.Print`.
- **Selective custom metrics**: Add OpenTelemetry metrics on new features only when they meaningfully help detect failures, regressions, or performance/quality issues beyond default HTTP instrumentation. Keep metric count sparse and label cardinality strictly bounded (fixed enums/outcomes only — never user IDs, request IDs, or unbounded values) so the metrics backend is not overwhelmed.
- **Local observability stack**: Compose includes a Grafana OpenTelemetry LGTM stack (traces, logs, metrics, provisioned dashboards) and a self-hosted GlitchTip instance for opt-in crash reports, all bound to loopback and configured with vendor telemetry disabled.
- **Optional in production**: Telemetry and crash reporting are disabled by default; deployments run cleanly without an OTel collector or error tracker configured.

---

## Security & Access Control

- **Authentication & sessions**:
  - Supports password sign-in/sign-up, OIDC SSO, or both via environment variables.
  - Opaque session tokens stored as SHA-256 hashes in Valkey; delivered as `HttpOnly` cookies on web and stored in the OS keystore elsewhere. All sessions for a user are revoked on disable, role change, or password change.
  - Sign-in failures return uniform errors to prevent account enumeration; auth events are audited by user ID only.
  - OIDC matches strictly by `(issuer, subject)` (never email) and uses PKCE with RFC 8252 native flows (system browser / Auth Tab / `ASWebAuthenticationSession` or ephemeral loopback listener) — never embedded webviews.
- **Authorization & rate limiting**:
  - Endpoints require a session by default unless explicitly exempted in the OpenAPI spec. Handlers enforce access through `authz.Require`.
  - Rate limiting keys authenticated requests by user ID (not session) and normalizes IPv6 unauthenticated clients to `/64`, evaluating IP buckets before account buckets to avoid quota-exhaustion attacks.
- **Hardening defaults**:
  - Outbound Go TLS clients (`internal/platform/tlsconfig`: OIDC, diagnostics relays, PostgreSQL, Valkey) and native Flutter `dart:io` HTTP clients enforce **TLS 1.3** and negotiate Chrome's hybrid post-quantum key exchange (**`X25519MLKEM768`**, RFC 10024) first, verified by unit/wire tests and architecture checks.
  - Strict same-origin Content-Security-Policy on web builds; cross-origin isolation headers.
  - Bounded request headers and bodies, with validation running ahead of per-operation payload caps (`ValidatedBodyLimit`) so invalid requests within the pre-validation read cap (`BodyLimit`) return `400` rather than `413`/`431`, while bodies exceeding `BodyLimit` fail fast with `413`.
  - Android disables backups and cleartext traffic in release; macOS keeps App Sandbox on with outgoing network only.
  - Secrets are scanned on pre-commit and across full git history (`gitleaks`).
- **Shell script hygiene**: Never pass secrets as CLI arguments (use stdin, env, or `curl -K -`), verify downloads in temporary directories with cleanup traps, and always enforce network timeouts.

---

## Supply Chain & Zero-Telemetry Tooling

- **Release-age cooldown**: Dependencies (direct and transitive) wait at least 7 days after release before adoption, enforced both by Renovate and local/CI checks (`deps-age`). First-party Go, Dart, Flutter, and Google team releases are exempt.
- **Exact pinning & integrity**:
  - Developer tools are installed locally into `.bin/` at pinned versions.
  - Downloaded binaries, Chrome for Testing, Gradle wrapper, transitive Gradle artifacts, and self-hosted web fallback fonts are verified by SHA-256.
  - The Flutter SDK and GitHub Actions are pinned by commit SHA; container images are pinned by fully qualified name, tag, and digest.
  - External script URLs pin tags or commit SHAs, never floating branches.
- **Vulnerability scanning**: Continuous checks using `govulncheck`, `osv-scanner`, `Trivy`, `kubescape`, `actionlint`, and `zizmor`, including a weekly scheduled CI run to catch newly disclosed CVEs and drifting pins.
- **Zero outbound telemetry**: Every tool and local service has usage reporting, update checks, and runtime CDN fetches explicitly disabled (e.g. `FLUTTER_SUPPRESS_ANALYTICS`, `DASH__SUPPRESS_ANALYTICS`, `go telemetry off`, `TRIVY_DISABLE_TELEMETRY`, `KS_SKIP_UPDATE_CHECK`, `K6_NO_USAGE_REPORT`, offline/no-update flags, and a network-blocking wrapper for `dart_code_linter`). `scripts/doctor.sh` verifies local opt-outs.
- **Automated updates**: Renovate groups related updates, requires approval for major bumps, attaches manual checksum update instructions when needed, and auto-merges this repo's own container digest bumps once CI passes.

---

## Containers & Deployment

- **Distroless images**: Both API and static web server ship as static Go binaries in minimal non-root, read-only, shell-less containers with built-in healthcheck probes.
- **Local stack (Docker & Podman)**: Plain Compose features compatible with both engines, loopback-only ports, per-file read-only `:ro,z` bind mounts, locally generated CA/certificates/secrets (with strict key permissions), and an isolated `e2e` profile backed by ephemeral storage.
- **Hardened Kubernetes example**:
  - Pod Security `restricted`, user namespaces (`hostUsers: false`), non-root UIDs, `RuntimeDefault` seccomp, all capabilities dropped, read-only root filesystems, disabled service account token automounting and service links, dedicated ServiceAccounts, and explicit CPU/memory/ephemeral-storage budgets.
  - Separate migration and runtime Secrets; default-deny `NetworkPolicy` with explicit pod-and-port allowlists.
  - Separate API and web Deployments served under a single origin (`HTTPRoute`), keeping session cookies same-origin with empty CORS.
  - Validated with `kubeconform`, `kube-linter`, `kubescape` (NSA/MITRE), and `Trivy` (including a trusted-registry allowlist), plus smoke-tested in a throwaway `kind` cluster.

---

## Releases & Distribution

- **Trigger & safety**: Publishing a GitHub Release builds and publishes multi-architecture (`amd64`/`arm64`) API and web container images to GHCR; regular pushes to `main` never publish images. Manual dispatch runs a dry-run build and scan without pushing.
- **Signing & attestation**: Container images are scanned with Trivy, keylessly signed with Cosign, and accompanied by GitHub build provenance and CycloneDX SBOM attestations.
- **Multi-platform artifacts**: Releases build and attach web bundles, split-per-ABI obfuscated Android APKs and AABs, Linux, Windows, and macOS bundles (plus an unsigned iOS compile check), together with `SHA256SUMS.txt` and build provenance attestations.
- **Not yet configured**: App store submissions, Apple/Windows release code signing and notarization, and a production GlitchTip deployment.

---

## Repo Hygiene & Governance

- **Single source of truth for rules**: *"A rule a tool can check gets a check."* Lint rules, architecture tests, and policy scripts enforce conventions automatically; prose covers only what tooling cannot see.
- **Operator approval gates**: Lowering coverage floors, raising size/performance budgets, relaxing linters, adding scanner exceptions, widening web CSP origins, adding new third-party publishers, or modifying dependency cooldown lists all require explicit approval.
- **Immutable design plans**: Agreed features are documented in `docs/plans/NNNNN-<slug>.md` before implementation. Assign consecutive five-digit IDs starting at `00001`. Plans describe the design (not progress logs) and committed historical plans cannot be edited or deleted — `scripts/repo-policy-check.sh` enforces this.
- **Git hygiene**:
  - Parallel, path-filtered `pre-commit` hooks (`lefthook`) run secret scanning, `check-fast`, policy checks, and workflow linting; `commit-msg` enforces Conventional Commits via `scripts/check-conventional-commit.sh` (mirrored on PR titles by `.github/workflows/pr-title.yml`); `pre-push` runs the full `make check`. Hooks are never bypassed.
  - `.editorconfig` standardizes UTF-8, LF line endings, final newlines, and indentation.
  - `.gitattributes` enforces LF normalization and marks generated, lock, and vendored skill files so diffs stay readable.
- **Self-service diagnostics**: `scripts/doctor.sh` validates local prerequisites, and `make trace ID=<id>` prints spans and logs for any request.

---

## AI Tooling & Coding-Agent Workflows

- **Hierarchical instructions**: Root `AGENTS.md` plus scoped `AGENTS.md` files in `api/`, `backend/`, `frontend/`, and `deploy/` define exact layout, commands, rules, and gates for both humans and coding agents.
- **Procedural & style skills**:
  - Repository workflow skills in `.agents/skills/` cover common tasks (`add-endpoint`, `add-migration`, `add-screen`, `add-component`, `debug-failure`, `use-modern-go`).
  - Language/framework style skills live under `backend/.agents/skills/` (Google Go guidelines) and `frontend/.agents/skills/` (official Flutter, Dart, and package skills, validated by `frontend/test/skills_lint_test.dart`).
- **MCP integration**: `.mcp.json` connects coding agents to a version-pinned Dart and Flutter MCP server launched from the repository's own pinned SDK, with analytics suppressed.
