# Plan: bootstrap garrison (backend, frontend, local dev, deploy example)

## 1. Scope

Bootstrap only. Deliverables:

- `backend/`: Go API with auth (password and OIDC), Postgres, Valkey, OpenTelemetry.
- `frontend/`: Flutter app for iOS, Android, web, macOS, Windows and Linux. Its design
  is in `2026-12-19-flutter-frontend.md`; this plan covers how it fits the repo.
- `api/openapi.yaml`: the contract both sides generate from.
- Local development on Docker or Podman.
- Example Kubernetes manifests, portable, fully hardened.
- End-to-end tests of the app against the real API.
- Agent rules (`AGENTS.md` files and skills), CI, Renovate.

Out of scope: product features, web hosting in Kubernetes, app store builds, desktop
installers, signing and auto-update, and build verification of iOS, macOS and Windows
(they need Xcode or a Windows host; those platforms are configured, not built).

## 2. Agreed decisions

| Topic | Decision |
|---|---|
| API contract | OpenAPI 3.1, spec-first, oapi-codegen strict server on stdlib `net/http` |
| Go | The latest version (1.27.5), written with that version's idioms (section 5.9) |
| Database | Postgres, pgx, sqlc, goose migrations |
| Cache | Valkey (not Redis): sessions and rate-limit counters |
| Auth | Username/password and OIDC, each switched by env var; opaque server-side sessions |
| Local OIDC provider | Authelia |
| Kubernetes example | Portable core APIs only |
| App identifiers | Bundle ID / Android package `dev.sideral.garrison`, URL scheme `garrison` |
| App | Flutter, Material 3, the layers and packages Flutter recommends (section 6) |
| E2E | Flutter `integration_test` in a pinned Chrome, and a browser-driven check of the release web build |
| Versions | Latest stable of everything, at least 7 days old; no waiting period for what the Go, Dart, Flutter and Google teams release (section 3) |
| Translations | In place from day one, in ARB files, provider-neutral (section 6) |

## 3. Version policy

- Resolve the latest stable version of every tool, module, package and image from its
  registry at implementation time. Pin exactly. Commit lockfiles.
- Exception: packages that ship with the Flutter SDK (`flutter`, `flutter_test`,
  `flutter_localizations`, `integration_test`) take the version of the pinned SDK.
- A version must be at least 7 days old before it is adopted, so a compromised fresh
  release is not pulled in; "latest" means the newest stable release that is at least
  7 days old. Renovate holds its updates back by that rule, and `deps-age` in
  `make check` fails on a younger one: every Go module of `go.mod`, every Go tool of
  `tools.mk`, every package of `pubspec.lock`, transitive ones included.
- No waiting period for what the Go, Dart, Flutter and Google teams release, since it
  goes through a release process of their own: the Flutter SDK (with its Dart SDK), the
  Go toolchain and Chrome for Testing; pub.dev packages whose verified publisher is
  `dart.dev`, `tools.dart.dev`, `flutter.dev` or `google.dev`; Go modules under
  `golang.org/x/`, `google.golang.org/`, `github.com/golang/` or `github.com/google/`.
  `deps-age` holds both lists and asks pub.dev for the publisher. Renovate has the same
  Go prefixes, and names the app's direct pub.dev dependencies that do not wait, since
  it cannot see a publisher; `deps-age` fails when either differs.
- Container images are fully qualified (`docker.io/library/postgres:...`) and pinned by
  tag and digest. No `latest`.
- Go modules are resolved with `scripts/latest-go-module.sh <module>`; downloaded
  binaries are pinned by SHA-256 (`scripts/install-binary.sh`,
  `scripts/install-chrome.sh`); the Flutter SDK is pinned by version and commit
  (`scripts/install-flutter.sh`); developer tools are pinned in `tools.mk` and installed
  into `.bin/`.
- `renovate.json` keeps everything current afterwards.

Starting versions: Go 1.27.5, Flutter 3.50.3 (Dart 3.14.3), Chrome for Testing 159,
golangci-lint 2.16, sqlc 1.31, oapi-codegen 2.9, pgx 5.13, goose 3.30, OpenTelemetry Go
1.48, testcontainers-go 0.45, gremlins 0.9, govulncheck 1.11, osv-scanner 2.8, go-oidc
3.22, valkey-go 1.0.80. Images: Postgres 19.0, Valkey 9.2.2, Authelia 4.39.28, otel-lgtm
0.43.0.

## 4. Repository layout

```
api/                      openapi.yaml (the contract), its lint rules and violation fixtures
backend/                  Go API
frontend/                 Flutter app, with its platform projects and the official skills
deploy/compose/           config for local services (Authelia, certs, Grafana, collector)
deploy/k8s/               example Kubernetes manifests (kustomize)
docs/plans/               one file per agreed plan
scripts/                  helper scripts called by the Makefiles
compose.yaml              local services, works with docker and podman
Makefile, tools.mk        top-level entry points; pinned developer tools
AGENTS.md                 agent rules for the whole repo; folders add their own
.agents/skills/           step-by-step procedures for agents
.mcp.json                 the Dart and Flutter MCP server, from the pinned SDK
lefthook.yml              pre-commit and pre-push hooks
.gitignore, .gitattributes, .editorconfig
.github/workflows/        CI
renovate.json
```

Ignore files:

- Root `.gitignore`: OS and editor files, `.env` and `.env.*` (not `.env.example`), local
  certificates and keys, logs, coverage output.
- `backend/.gitignore`: built binaries, `*.test`, `*.prof`, coverage and mutation reports.
- `frontend/.gitignore`: `.dart_tool`, `build`, coverage, signing files (`*.jks`,
  `*.p8`, `*.p12`, `*.mobileprovision`, `*.keystore`, `key.properties`), local env
  files. The platform projects (`android/`, `ios/`, ...) are committed.
- `backend/.dockerignore` so the image build context holds only what it needs.
- `.gitattributes`: generated code marked as generated; consistent line endings.
- Generated code (sqlc, oapi-codegen, Dart API models, localizations) is committed and
  checked for drift, so analysis and review work without running generators.

## 5. Backend

### 5.1 Layout

```
backend/
  cmd/api/main.go                 wiring only; subcommands: serve, migrate up, healthcheck, version
  cmd/envexample/                 writes .env.example from the config struct
  internal/
    app/                          composition root: builds the whole handler (tests use it too)
    feature/auth/                 sign-in, sign-up, OIDC, sessions, middleware
    feature/user/                 user records
    feature/health/               /healthz, /readyz
    platform/                     shared plumbing: config, telemetry, httpserver, postgres,
                                  valkey, apierror, ratelimit, authz, secret, clock
    gen/api, gen/db               oapi-codegen and sqlc output (never edited)
    testenv/                      real Postgres and Valkey containers, a fake OIDC provider
  db/migrations/                  goose SQL files; also sqlc's schema
  db/queries/                     sqlc query files, one per feature
  db/bootstrap/roles.sql          the database and its two roles
  db/bootstrap/valkey.acl         the Valkey user, limited to the `garrison:` key prefix
  dev.env, .env.example           working local settings; generated reference of every setting
  Dockerfile, Makefile, .golangci.yml, sqlc.yaml, oapi-codegen.yaml
```

Features live in `internal/feature/<name>`, mirroring the frontend's `src/features/`, so
one `depguard` rule covers every feature. Rules enforced by `depguard`: features import
`platform`, `gen` and other features (no cycles); `platform` imports only `platform` and
`gen`; only `cmd/api` imports `internal/app`; nothing imports `cmd`.

### 5.2 Configuration

All configuration is environment variables, parsed once at startup into a typed struct.
Invalid or missing required values stop the process with a message that names the
environment variable, not the Go field.

| Variable | Purpose |
|---|---|
| `HTTP_ADDR` | Listen address, default `:8080` |
| `HTTP_REQUEST_TIMEOUT`, `HTTP_SHUTDOWN_TIMEOUT` | Per-request deadline; drain time on shutdown |
| `LOG_LEVEL` | `debug`, `info`, `warn`, `error` |
| `PUBLIC_BASE_URL` | External URL of the API, used for OIDC redirects |
| `CORS_ALLOWED_ORIGINS` | Comma-separated web origins |
| `TRUSTED_PROXY_CIDRS` | Proxies whose forwarded headers are trusted |
| `DATABASE_URL`, `DATABASE_MAX_CONNS` | Postgres, as the application role |
| `DATABASE_MIGRATE_URL` | Postgres, as the migration role; read only by `api migrate up` |
| `VALKEY_URL` | Valkey |
| `OTEL_EXPORTER_OTLP_ENDPOINT`, `OTEL_EXPORTER_OTLP_PROTOCOL`, `OTEL_SERVICE_NAME`, `OTEL_RESOURCE_ATTRIBUTES`, `OTEL_TRACES_SAMPLER`, `OTEL_TRACES_SAMPLER_ARG` | Standard OpenTelemetry variables. No endpoint means telemetry export is off |
| `AUTH_PASSWORD_ENABLED` | Enables username/password login |
| `AUTH_PASSWORD_SIGNUP_ENABLED` | Enables self-registration, default `false` |
| `AUTH_BOOTSTRAP_ADMIN_USERNAME`, `AUTH_BOOTSTRAP_ADMIN_PASSWORD` | Creates the first user when the users table is empty |
| `AUTH_OIDC_ENABLED` | Enables OIDC login |
| `OIDC_ISSUER_URL`, `OIDC_CLIENT_ID`, `OIDC_CLIENT_SECRET`, `OIDC_SCOPES`, `OIDC_AUTO_PROVISION` | OIDC client |
| `OIDC_CA_CERT_FILE` | Extra certificate authority for the provider (how the backend trusts the local Authelia) |
| `SESSION_IDLE_TTL`, `SESSION_ABSOLUTE_TTL` | Session lifetimes |
| `RATE_LIMIT_LOGIN`, `RATE_LIMIT_API` | Limits, written `<count>/<window>`, for example `10/1m` |
| `DEBUG_ADDR` | pprof listener; off unless set, private addresses only |

Startup fails when both `AUTH_PASSWORD_ENABLED` and `AUTH_OIDC_ENABLED` are false, or when
OIDC is enabled without its settings. `backend/dev.env` holds working local values;
`backend/.env.example` is generated from the config struct and checked for drift, so the
list cannot go stale.

### 5.3 HTTP

- oapi-codegen strict server interface; request validation against the spec in middleware.
- Request path: otelhttp → trace ID header → access log → recover → security headers →
  CORS → router → body limit → deadline → client address → authenticate → rate limit →
  require session → cross-origin check → spec validation → handler.
- No separate request ID: a tracer is always installed, with or without export, so every
  request has a trace ID, and that is the request ID (`Trace-Id` header,
  `Problem.traceId`, `trace_id` in logs).
- Server timeouts set (`ReadHeaderTimeout`, `ReadTimeout`, `WriteTimeout`, `IdleTimeout`),
  graceful shutdown on SIGTERM. The server also speaks HTTP/2 without TLS (h2c), for
  gateways that multiplex.
- Errors: one `apierror.Error` with a code from the spec's closed `ErrorCode` enum;
  mapped to RFC 9457 `application/problem+json` in one place. Handlers return errors,
  never write error bodies themselves. Unknown routes and methods get the same problem
  format (404, 405 with `Allow`).
- Validation errors report the field and the broken rule only, never the validator's own
  message, which can quote the rejected value (a password, for example).
- kin-openapi checks only some string formats by itself (`date`, `date-time`, `byte`,
  `ipv4`, `ipv6`); the server registers the others that requests use (`uri`: an absolute
  URI). A test walks every request parameter and body in the spec and fails on a format
  that nothing checks, so a new one cannot become a comment by accident.
- JSON is `encoding/json/v2` throughout, the generated server included: oapi-codegen's
  runtime takes a codec (`runtime.SetJSONCodec`), which `app.New` sets once, so tests and
  production encode alike. Responses get v2's defaults (a nil slice is `[]`, no HTML
  escaping). A request body must be I-JSON (RFC 7493): invalid UTF-8, an escape that is
  not a valid code point, or a member named twice gets `400 invalid_request` with
  `body: malformed`. The spec validator decodes with `encoding/json` and handlers bind
  its decoded value, so the middleware checks the text first; otherwise invalid bytes in
  a password would become U+FFFD, and two different passwords could hash alike.
- Raw JSON text is handled with `encoding/json/jsontext`, never by string matching: the
  I-JSON check, and the black-box tests, which read the log stream value by value and
  compare unescaped strings (no secret or username in the logs, audit fields).
- `encoding/json` stays in the binary through the standard library (`log/slog`) and
  dependencies (kin-openapi, go-oidc, oauth2, pgx, OpenTelemetry). Since Go 1.27 it runs
  on the v2 implementation with v1 options. Of those, only the spec validator reads the
  API's own input, and the I-JSON check covers the difference.
- `/healthz` (process alive) and `/readyz` (Postgres and Valkey reachable), excluded from
  auth, access logs, tracing and rate limits.
- API conventions, enforced by the OpenAPI lint ruleset and listed in `api/AGENTS.md`:
  `/v1` prefix; UUID IDs; RFC 3339 UTC timestamps; cursor pagination; every error has a
  stable machine-readable `code` (the client translates it, the backend never
  localizes); `429` responses carry `Retry-After`.
- Spec lint: vacuum with its OpenAPI and OWASP rule sets plus ten `garrison-*` rules for the
  conventions; any finding fails. `api/testdata/violations.yaml` breaks every `garrison-*`
  rule once, and the check fails if a rule stops firing. Public (unauthenticated)
  operations must be listed in `api/lint-ignore.yaml`, so a public endpoint is always a
  reviewed decision. Breaking changes are checked with oasdiff against the target branch.

### 5.4 Auth

Endpoints (all under `/v1/auth`):

| Endpoint | Purpose |
|---|---|
| `GET /methods` | Which login methods are enabled; the app renders its sign-in screen from this |
| `POST /login` | Username/password |
| `POST /signup` | Only when sign-up is enabled |
| `GET /oidc/start` | Begins the OIDC flow |
| `GET /oidc/callback` | Completes it |
| `POST /session/exchange` | Native and desktop trade a one-time code for a session token |
| `POST /logout` | Ends the session |
| `GET /v1/me` | Current user |

Routes of a disabled method return 404.

- Session delivery is explicit: `sessionMode` is `cookie` (web) or `token` (iOS, Android,
  desktop) on login, sign-up and OIDC start.
- Which operations need a session is read from the spec at startup (`security: []` means
  public); there is nothing to register in Go. A test walks every operation in the spec.
- Per request: authenticate (never rejects), rate limit (per session when signed in, per
  address otherwise), then require a session. An invalid token is rate limited by address.
- Passwords: argon2id (`golang.org/x/crypto`), OWASP parameters, PHC string format,
  constant-time compare, a concurrency cap so a login flood cannot exhaust memory, hash
  upgraded at sign-in when the parameters change. An unknown username, or an account
  without a password, gets a dummy verification that takes the same time and fails the
  same way as a real one, so even a flood that keeps every hashing slot busy past the
  deadline does not tell whether an account exists.
- Sessions: 256-bit random token; Valkey stores its SHA-256 with user ID and timestamps;
  idle and absolute expiry; new token on every login; per-user index for sign-out
  everywhere. Disabling an account, changing a role or a password revokes all sessions.
- Web: always the `__Host-garrison-session` cookie, `HttpOnly`, `Secure`, `SameSite=Lax`;
  CSRF via stdlib `http.CrossOriginProtection`.
- iOS, Android, desktop: same token as `Authorization: Bearer`. They are not web pages,
  so they have no cookie jar the API could rely on and send no origin.
- OIDC: the backend is the confidential client for every platform. Authorization code with
  PKCE S256, state and nonce held in Valkey for 10 minutes, ID token verified with go-oidc,
  claims read from UserInfo (Authelia omits them from the ID token). Identities are keyed by
  issuer and subject; no linking by email; e-mail stored only when the provider marks it
  verified. The provider's metadata is fetched on first use, so the API starts while the
  provider is down.
- OIDC start takes `returnTo` (cookie mode; must be on an allowed web origin) or
  `codeChallenge` (token mode). Failures redirect back with `error=<code>`.
- Native and desktop OIDC: the system's browser, then a redirect to
  `dev.sideral.garrison:/auth/callback`, or to the app's listener on `127.0.0.1` when the
  app names a port, with a single-use 60-second code bound to a verifier the app
  generated, then `/session/exchange` (`2026-12-22-native-sign-in.md`).
- Rate limits: login per username and per IP; API per session or IP. OIDC start and the
  code exchange count as sign-in attempts. Keys are hashes, so Valkey holds no username
  or address.
- Authorization: users have a `role` (`admin` or `user`). One `authz.Require` check,
  called from the service layer, denies by default. No product permissions yet.
- Audit events for every sign-in, sign-out and refusal, with the user ID, never the
  username. All sign-in failures return `invalid_credentials` with the same text.
- Not in the bootstrap: password reset, email verification, multi-factor auth, an
  endpoint that disables a user or changes a role. Until then an admin resets passwords.

### 5.5 Data

- Tables: `users`, `oidc_identities`. IDs from Postgres `uuidv7()`.
- sqlc with `pgx/v5`; queries live in `db/queries/<feature>.sql`; no SQL strings in Go.
- `backend/db/bootstrap/roles.sql` is the single definition of the two roles: compose
  mounts it and the integration tests load the same file. The app connects as
  `garrison_app`, which cannot change the schema.
- `api migrate up` applies goose migrations as `garrison_migrate`, reading only
  `DATABASE_MIGRATE_URL`. A Postgres advisory lock makes concurrent runs take turns. The
  runner sets `lock_timeout` (5s) and `statement_timeout` (1min) on its connection, so
  migration files do not repeat them. Runs as an init container in Kubernetes, not on
  server start.
- Migrations are forward-only and must work with the previous app version still running
  (add first, switch code, remove later), because rollouts overlap two versions.
- Timestamps are `timestamptz`, in UTC, from the injected clock and passed as query
  arguments (no `now()` in SQL), so tests are deterministic.

### 5.6 Telemetry

- Traces, metrics and logs over OTLP/HTTP only (`OTEL_EXPORTER_OTLP_PROTOCOL=grpc` stops
  startup with a clear message; this keeps gRPC out of the binary). `slog` is the only
  logging API; it writes JSON to stdout with `trace_id`/`span_id` and, when an endpoint
  is set, to the OTLP log exporter through the otelslog bridge.
- Instrumented: HTTP server (otelhttp), outgoing HTTP (OIDC), pgx (otelpgx), Valkey
  (command names only), Go runtime metrics. Auth emits counters for logins by method and
  outcome.
- W3C trace context is accepted from clients.
- No personal data in logs, span attributes or metric labels: user ID only, never
  username, email, tokens or request bodies. The HTTP instrumentation records the client
  address, user agent and query string; a redacting exporter drops them before export,
  and a test fails if any of them reaches the exporter.

### 5.7 Quality gates

`make check` in `backend/` runs: generated-code drift, golangci-lint, nilaway (non-test
code), deadcode, squawk on the migrations, every test with the race detector and the
coverage floor, govulncheck, `go mod verify`.

- golangci-lint strict list: errcheck, exhaustive, staticcheck, govet, gosec, bodyclose,
  sqlclosecheck, rowserrcheck, contextcheck, errorlint, depguard, spancheck, sloglint,
  noctx, nilerr, nilnesserr, gocritic, revive, musttag, forbidigo, nolintlint, usetesting, modernize
  and more; formatters gofumpt and gci. depguard also bans packages the standard library
  replaces (`github.com/google/uuid`, `github.com/pkg/errors`, testify, Redis clients)
  and `encoding/json` (v2 instead), and the pre-release module of v2 and `jsontext`
  (`github.com/go-json-experiment/json`). musttag knows only `encoding/json`, so it is
  given the v2 functions. errchkjson checks v2 calls from its v0.5.0 (golangci-lint
  2.16.0): a discarded error from encoding a type v2 refuses, such as `time.Duration`.
- Every error is handled. errcheck refuses an unchecked call and also `_ = f()` and
  `x, _ := f()` on an error (`check-blank`), so a discard cannot slip past it; its
  default exclusions stay (writes to `bytes.Buffer`, `strings.Builder` and `hash.Hash`,
  documented never to fail). nilerr, nilnesserr and nilnil catch a nil returned in place
  of an error and the reverse; errorlint catches errors compared with `==`.
- Nils: nilaway follows them across functions; govet's nilness and staticcheck catch the
  local cases. No Go tool can prove that a program never dereferences nil, so tests,
  fuzzing and the recover middleware (a 500 with a trace ID) cover what the analysers miss.
- nilaway runs standalone (it has no tagged release and would need a custom linter
  binary), in `check-fast` as well, so the pre-commit hook runs it.
- squawk is a release binary checked against a pinned SHA-256 per platform; its image has
  no arm64 build.
- Tests: unit tests beside the code; integration tests with testcontainers-go against real
  Postgres 19 and Valkey (no mocks for either), as the application role; each test gets
  its own database, copied from a migrated template in milliseconds; fuzz targets for
  credential and request validators and the session token parser; a fake OIDC provider
  with switches to misbehave (refused consent, wrong nonce, UserInfo for another subject,
  rotated secret).
- Test containers are removed by the test process (`testenv.Run` in `TestMain`), not by
  testcontainers' reaper, which needs the engine socket mounted into a helper container
  (the path differs per engine). Containers remove themselves after 30 minutes if a test
  process is killed. Nothing mounts the engine socket.
- Coverage floor: 80% of hand-written code; `internal/gen`, `internal/testenv` and `cmd`
  are not counted.
- `make mutation` runs gremlins with test selection; it takes about half an hour, so CI
  runs it weekly and it is not a merge gate.
- The pre-commit hook format-checks staged Go files and runs the backend `check-fast`:
  generated-code drift, lint, nilaway, dead code, migration lint and the unit tests.

### 5.8 Image

Multi-stage build: `golang:1.27.5-alpine3.25` build stage, `CGO_ENABLED=0`, `-trimpath`;
`gcr.io/distroless/static-debian13:nonroot` runtime; both pinned by digest. No shell,
uid 65532, works with a read-only root filesystem. `api healthcheck` is the container
probe, because the image has no shell or curl; it reads `HTTP_ADDR` through the config
package and accepts only a port number. `make image-scan` fails on fixable high or
critical vulnerabilities (Trivy) and writes the SBOM.

### 5.9 Modern Go

The repo is bootstrapped with the latest Go version, 1.27.5, and agents write the idioms
of that version, not older patterns from their training data. This works in any coding
agent:

- The JetBrains Modern Go Guidelines CLI (`github.com/JetBrains/go-modern-guidelines`)
  is a pinned tool in `tools.mk`, installed into `.bin/` like the others; Renovate
  updates it. It lists the guidelines for a Go version (`list`) and explains one with
  examples (`explain`); it does not read code, so applying them is a review step. It
  reads `go.mod`, runs `go env GOVERSION` and makes no network calls.
- `make -C backend modern-go` lists the guidelines for the module's Go version;
  `make -C backend modern-go ID="<id> ..."` explains some. A make target works in every
  harness and installs the tool on first use.
- Skill `.agents/skills/use-modern-go/`, adapted from upstream's skill of the same name
  (list everything, explain before skipping, apply even where nearby code is older),
  with the make target instead of upstream's wrapper script, and the repo's rules added.
- `backend/AGENTS.md` and the root definition of done require it, for harnesses that do
  not load skills: run the list before writing Go, and at the end of every Go change
  check each changed file against every listed guideline. Each one is applied, or
  skipped with a reason.
- The repo's rules win where they differ: time comes from `clock.Clock`, so
  `time_since`, `time_until` and `time_tick_gc` do not apply; generated code is changed
  through its generator, never by hand.
- Code that has not been released is new code. A guideline that spares existing code
  (`json_v2`) protects what clients already rely on; nothing does yet.
- The existing backend follows every guideline, so agents copying nearby code copy
  modern code. Notably: the standard `uuid` package instead of `github.com/google/uuid`
  (sqlc and oapi-codegen map `format: uuid` to it, pgx reads and writes it through its
  `[16]byte` type, depguard bans the old package, which stays only as an indirect
  dependency of oapi-codegen's runtime); `errors.AsType`; `sync.OnceValues` for the
  shared test containers; generic methods; `new(value)` instead of a variable that exists
  only for its address; `cmp.Or`; `context.AfterFunc`; method-aware routes;
  `encoding/json/v2` everywhere (see 5.3).
- Upstream's plugins and wrapper script are not used: they install the CLI into
  `~/.cache` on first use, outside Renovate's view, once per harness.

## 6. Frontend

`frontend/` is one Flutter app for iOS, Android, web, macOS, Windows and Linux. Its
design (layers, routing, API client, session, translations, telemetry, platforms, gates,
agent tooling) is in `2026-12-19-flutter-frontend.md`. What the rest of this plan relies
on:

- The Flutter SDK is a pinned tool like the Go tools: version and commit in `tools.mk`,
  installed into `.bin/` by `make setup`, used by every `make` target and by CI. No
  Flutter, Dart, Node.js or browser of the machine is used.
- The app's API models are generated from `api/openapi.yaml` and checked for drift, as
  the Go server is.
- The session is the HttpOnly cookie on the web and a bearer token in the OS keystore
  everywhere else (section 5.4). Single sign-on outside the web ends with the code
  handed back to the app and the code exchange.
- Every request carries a W3C `traceparent`, and the app exports its own spans to the
  collector over OTLP/HTTP when it is built with `OTLP_TRACES_URL` (section 5.6 has the
  server side). Errors on screen show the trace ID.
- The web build loads nothing from a third party and carries a Content-Security-Policy
  that names only its own origin, the API and the telemetry endpoint.
- `make -C frontend check-fast` and `check` are the frontend's gates; `make e2e` runs the
  app in a pinned Chrome against the e2e API stack and then drives the release web
  build through single sign-on (section 10).

## 7. Local development

`compose.yaml` at the root, run with `docker compose` or `podman compose` (the Makefile
detects which).

| Service | Purpose |
|---|---|
| postgres | Database, with the two roles from `db/bootstrap/roles.sql` |
| valkey | Sessions, rate limits; ACL user limited to the `garrison:` prefix |
| authelia | OIDC provider with test users and a `garrison` client |
| otel-lgtm | Telemetry stack in one container: OpenTelemetry collector, Grafana, Tempo (traces), Loki (logs), Prometheus (metrics) |
| migrate, backend (profile `e2e`) | The API image as uid 65532, read-only root filesystem, no capabilities; used by the end-to-end tests and API fuzzing |

- Authelia runs at `https://authelia.localhost:9091`. `*.localhost` resolves to loopback
  on the host, and a network alias gives containers the same name, so no hosts file edit.
- `make certs` generates a local CA, the Authelia certificate and Authelia's secrets into
  `deploy/compose/.generated/` (git-ignored). Nothing secret is committed. The backend
  trusts the CA through `OIDC_CA_CERT_FILE`; the browser of the end-to-end tests pins
  the certificate's key for that origin only.

Telemetry for debugging:

- The backend and the app export to the local collector by default in development; the
  collector allows the local web origins.
- Grafana on `localhost:3000`, no login, datasources provisioned, traces linked to logs.
- One provisioned backend dashboard: request rate, errors and latency per route, Go
  runtime, Postgres pool, Valkey, logins by method and outcome.
- `make trace ID=<trace id>` prints that trace's spans and log lines in the terminal, so an
  agent can debug without the Grafana UI.

Top-level targets: `make help`, `make doctor`, `make setup`, `make up`, `make down`,
`make reset`, `make logs`, `make dev-backend`, `make dev-web`, `make dev-desktop`,
`make dev-android`, `make generate`, `make check-fast`, `make check`, `make e2e`,
`make api-fuzz`, `make trace`, `make image-scan`, `make k8s-check`, `make k8s-smoke`.

## 8. Kubernetes example

`deploy/k8s/`, kustomize, core APIs plus Gateway API only:

- Namespace with Pod Security Admission `restricted` on enforce, audit and warn.
- Backend Deployment: 2 replicas, image by digest, `runAsNonRoot`, fixed UID/GID,
  `seccompProfile: RuntimeDefault`, `allowPrivilegeEscalation: false`, all capabilities
  dropped, `readOnlyRootFilesystem: true`, `hostUsers: false`,
  `automountServiceAccountToken: false`, requests and limits, startup, liveness and
  readiness probes, topology spread, migration init container.
- Zero-downtime rollout: `maxUnavailable: 0`, a pre-stop delay so the gateway stops
  sending traffic before shutdown, termination grace period longer than the server's
  drain timeout.
- Dedicated ServiceAccount, Service, PodDisruptionBudget, HTTPRoute.
- NetworkPolicy: default deny; ingress only from the gateway; egress only to Postgres,
  Valkey, DNS, the OTLP collector and the OIDC issuer.
- ConfigMap for non-secret env vars; Secret with placeholders for the rest. All settings,
  including the OTLP endpoint, are env vars.
- Postgres and Valkey StatefulSets, hardened the same way (non-root as uids 15432 and
  16379, read-only root, no capabilities, `hostUsers: false`, default-deny network policy
  with one allowed client). Role passwords come from a Secret; Valkey's ACL holds only a
  password hash. The example Postgres has no TLS, so the example URLs use
  `sslmode=disable` and say to use `verify-full` with a managed Postgres. Examples only;
  a managed operator is expected in a real cluster.
- File modes in the manifests are decimal: Trivy cannot read YAML 1.2 octal (`0o555`) and
  would skip the object without a word.
- Placeholder hostnames on `base-domain.invalid`.
- `make k8s-check`: kubeconform (Kubernetes 1.37 and Gateway API schemas), kube-linter
  with every built-in check except those listed with reasons in `.kube-linter.yaml`,
  kubescape NSA and MITRE frameworks (controls library pinned), and Trivy on the
  rendered objects at every severity. Trivy accepts images only from the registries in
  `trivy-data/trusted-registries.yaml`: `docker.io` and `ghcr.io`. Exceptions are listed
  with reasons (`.trivyignore.yaml`,
  `kubescape-exceptions.json`) and need operator approval.
- `make k8s-smoke` deploys the example to a throwaway kind cluster with random secrets
  and checks that the migration runs, both API replicas become ready under Pod Security
  `restricted` with the network policies enforced, and `/readyz` reports Postgres and
  Valkey ok. With a rootless container engine, pods with `hostUsers: false` cannot start
  in kind; the script detects this, says so and checks the rest. CI (rootful Docker)
  runs it with `K8S_SMOKE_REQUIRE_USERNS=1`.

## 9. Agent rules

Three layers, so an agent only pays for the rules of the area it is working in.

### 9.1 Root `AGENTS.md` (always loaded, kept concise)

- What the repo is, and one line per folder saying what lives there.
- Commands: `make setup`, `make check-fast`, `make check`, `make e2e`, `make trace` and
  the rest of the top-level targets.
- Rules that apply everywhere:
  - Once a feature or request is agreed with the operator, write the plan to
    `docs/plans/<YYYY-MM-DD>-<slug>.md` before writing code. Implement from it.
  - A plan describes the design, not its history. When scope changes, edit the plan in
    place so it reads as if it had been planned that way. No progress logs, dated
    entries, test results or "the operator asked"; those belong in commits and pull
    requests.
  - The OpenAPI spec changes first; regenerate; never edit generated code.
  - `make check` must pass before a change is done.
  - A bug fix starts with a failing test that reproduces it.
  - Do not weaken a gate (coverage floor, linter config, skipped test, lint suppression,
    scanner exception) without operator approval.
  - Latest stable versions at least 7 days old, pinned; fully qualified image names;
    Valkey, not Redis.
  - No secrets in the repo. No personal data in logs or telemetry.
- Definition of done: spec updated, code generated, tests added (unit, integration, and
  e2e when user-visible), every changed Go file checked against `make -C backend
  modern-go`, Dart written as `frontend/AGENTS.md` and the official skills say,
  `make check` green, plan updated.

### 9.2 Folder `AGENTS.md` files (loaded only when the agent opens a file in that folder)

| File | Holds |
|---|---|
| `api/AGENTS.md` | API conventions: IDs, timestamps, pagination, error codes, versioning |
| `backend/AGENTS.md` | Package layout and import rules; modern Go before and after every change; errors through `apierror`; logging through `slog`; config only through env vars; SQL only through sqlc; forward-only migrations; auth rules; integration tests against real Postgres and Valkey |
| `frontend/AGENTS.md` | The app's layers and import rules; modern Dart; view models with commands; API calls only through `ApiClient` in a repository; no hard-coded strings or colours; keys on interactive widgets; exact pins; the official hot-reload rule; platform settings that must not change |
| `deploy/AGENTS.md` | Pod hardening checklist; image pinning; network policy rules |

Each file is short and holds rules only, no explanations of code that the code itself shows.

### 9.3 Skills (only a one-line description is loaded until the skill is used)

Step-by-step procedures live in `.agents/skills/<name>/SKILL.md`, in the agent-neutral
Agent Skills format, each naming the reference code to copy:

- `add-endpoint`: spec, generate, handler, service, queries, tests.
- `add-migration`: goose file, sqlc, safety rules, tests.
- `add-screen`: repository, view model, view, route, translations, tests, e2e.
- `add-component`: Material first, then a shared widget, then a package.
- `debug-failure`: from a failing test to its trace and logs.
- `use-modern-go`: the Go idioms of the version in `backend/go.mod`, from JetBrains'
  Modern Go Guidelines, before and after every Go change (section 5.9).

Skills live under the standard `.agents/skills/` path; a fresh session lists every skill
and loads only the root `AGENTS.md` at start.

The official Flutter and Dart skills (`flutter/agent-plugins`) and the skills that the
app's packages ship are installed into `frontend/.agents/skills/` by the Dart team's
`package:skills` (`make -C frontend skills`). They load only when an agent works in
`frontend/`. `skills_lint` checks them and the repo's own skills, as a frontend test.
`.mcp.json` starts the Dart and Flutter MCP server from the pinned SDK.

### 9.4 Rules as checks

A rule that a linter can enforce is enforced there and left out of the prose, because a
check costs no context and cannot be forgotten. The API conventions are encoded in the
OpenAPI lint ruleset; import boundaries in `depguard` and in the frontend's architecture
test; direct `time.Now()`, banned packages and unexplained suppressions in lint rules;
hard-coded strings and colours in frontend tests.

## 10. Guardrails and feedback loops

### 10.1 Fast, readable feedback

- `make check-fast`: every check that is quick and needs no containers or network:
  generated-code drift, format, lint, nilaway, dead code, migration lint, exact pins,
  translations, unit and widget tests. Target under a minute for both apps.
- `make check`: everything except e2e. `make e2e`: the app against the full stack.
- Quiet on success. On failure, short output that names the fix (for example
  "generated code is stale: run `make generate`"). Go tests print through `gotestsum`.
- `make doctor` checks local prerequisites (Go, container engine, the pinned tools,
  and for the optional platforms JDK, Android SDK, Xcode or the Linux desktop
  libraries) and says what is missing.
- `make setup` installs the pinned tools, dependencies and git hooks in one step.
- Git hooks (lefthook). Pre-commit: secret scan, format of the staged files, and
  `check-fast` of each part the commit touches; a spec change counts for both apps,
  since their code is generated from it; workflow lint when `.github/` changes.
  Pre-push: `make check`, about two minutes. CI runs the same targets, plus what needs the
  full stack or minutes: e2e, the API fuzzer, the kind deploy, the image scan and the
  breaking-change check of the spec.
- Test runs stay out of the developer's way: the browser of the end-to-end tests is
  headless.

### 10.2 Tests that catch real breakage

- Backend API tests are black-box: `internal/app` runs the whole API on its own Postgres
  and Valkey database and talks HTTP only. Seconds, no browser.
- Server responses are validated against the OpenAPI spec in tests and e2e runs, and a
  test fails if a remembered secret (password, token) shows up in the logs.
- `make api-fuzz`: Schemathesis generates requests from the spec against the running
  stack; any 5xx or contract violation fails.
- Every error response carries the trace ID (problem body and response header), so a
  failure links straight to its trace and logs (`make trace`).
- End-to-end tests fail on a 5xx response and on an uncaught error even when their
  assertions pass; the check of the release web build fails on any console error or
  blocked request. Their logs are kept in a fixed place.
- An e2e run fails if the backend logged at error level during it.
- E2E is hermetic: fresh Postgres and Valkey per run, no test-only endpoints in the binary.
- Selectors: every interactive widget has a key declared in one file; tests never find
  by English text.
- Accessibility: every screen is checked against Flutter's guidelines (tap target size,
  labels, text contrast) in both themes, in widget tests and end to end.
- Determinism: features take an injected clock (direct `time.Now()` is a lint error),
  `goleak` for goroutine leaks, `-count=1`, shuffled order.

### 10.3 Gates that cannot be bypassed quietly

- Lint suppressions (`//nolint`, `// ignore:`) require a written reason.
- Dead code: `deadcode` for Go, `dart_code_linter` for the frontend.
- OpenAPI: spec lint, and breaking-change detection against the target branch (oasdiff).
- Migrations: squawk flags unsafe or locking DDL.
- Web size budget; the check fails when the compiled app grows past it.
- Dart: strict casts, strict inference and strict raw types; analysis infos are fatal;
  futures must be awaited and exceptions caught by type.
- Coverage floors for both apps.

### 10.4 Security additions

- Supply chain: lockfiles enforced on install (`go mod verify`, `-mod=readonly`,
  `flutter pub get --enforce-lockfile`, which also checks each package's content hash);
  exact versions; `govulncheck` and `osv-scanner` as gates; dependency overrides are
  not allowed in the frontend; third-party Dart packages are few and each is confined
  to one file.
- gitleaks in pre-commit and CI; Trivy scans the image and manifests; SBOM generated;
  zizmor and actionlint lint the workflows.
- A `Secret` type that redacts itself in logs and JSON; config secrets and tokens use it.
- Postgres: migrations run as a separate role; the app role has no DDL rights; statement,
  lock and idle-in-transaction timeouts set; TLS mode from env. Valkey: ACL user limited
  to the app's key prefix.
- Auth audit events as structured logs (login success and failure, logout, session
  revoked), never credentials or tokens.
- Debug endpoints (pprof) on a separate port, off by default.
- Mobile release builds: cleartext traffic off, Android backup off.
- No secrets in `--dart-define` values (they ship to the client).
- The web build loads nothing from a third party and carries a Content-Security-Policy.
- Scanner exceptions are listed with a reason next to the scanner's config; adding one
  needs operator approval. The ones in place:
  - Trivy KSV-0109 and kubescape C-0012: the word `PASSWORD` in the names of the
    `AUTH_PASSWORD_*` on/off switches and in the Postgres init script's SQL; no
    credential is in either.
  - kube-linter checks left out, each with a reason in `.kube-linter.yaml`:
    `read-secret-from-env-var` (settings are env vars by design),
    `minimum-three-replicas` (single-instance examples), `no-node-affinity` and
    `dnsconfig-options` (portable manifests), `required-annotation-email` and
    `required-label-owner` (organisation-specific).

### 10.5 Performance additions

- Kubernetes: `GOMEMLIMIT` derived from the memory limit; `enableServiceLinks: false`.
- Every request has a deadline that propagates to Postgres and Valkey calls.
- Pool sizes and trace sampling come from env vars.
- Benchmarks for hot paths (session lookup, password hashing parameters), compared with
  `benchstat`; informative, not a gate.
- Frontend: `const` widgets enforced by lint; view models notify only their own screen;
  no retry on 4xx; icons tree-shaken; a size budget on the web build.

## 11. CI (GitHub Actions)

CI calls the same `make` targets as a laptop (`.github/workflows/ci.yml`):

- `contract`: OpenAPI lint and breaking-change check against the target branch.
- `backend`: `make check`.
- `frontend`: installs the pinned Flutter SDK, then `make check`.
- `e2e`: compose stack, `make e2e` (the app in the pinned Chrome, the release web build
  through single sign-on, the Linux desktop app under a virtual display),
  `make api-fuzz`.
- `k8s`: `make k8s-check` and the kind smoke test with user namespaces required.
- `image`: `make image-scan` (Trivy from a digest-pinned image, SBOM).
- `security`: gitleaks; `workflows-lint`: actionlint and zizmor.
- `mutation.yml`: gremlins, weekly.
- Actions pinned by commit SHA; `permissions: {}` at the top and `contents: read` per
  job; no credentials persisted.
- Renovate: 7-day minimum age (the exemptions of section 3 aside), digests for images and actions, the
  `# renovate:` pins in `tools.mk`, the frontend Makefile and scripts, images in
  scripts and the Go test environment, Dart packages in `pubspec.yaml`. The Flutter SDK
  moves as one group (version, commit, SDK constraint); Chrome for Testing moves with
  its checksums; Postgres and Valkey images move together across compose, Kubernetes
  and tests. nilaway (a commit, no releases) is bumped by hand.

## 12. Order of work

Each step ends with its check passing before the next starts.

1. Repo scaffolding: ignore files, `.gitattributes`, `.editorconfig`, Makefile,
   `tools.mk`, `compose.yaml`, `make certs`, lefthook, AGENTS.md. Check: `make doctor`
   passes; `make up` starts Postgres, Valkey, Authelia and the telemetry stack; Grafana
   opens with datasources.
2. Contract: `api/openapi.yaml` with health, auth, `me` and the problem schema; lint
   rules and their violation fixtures. Check: spec lints clean; every rule fires on the
   fixtures; oapi-codegen generates the strict server from it.
3. Backend platform packages, telemetry, health. Check: `/readyz` green, a trace, a metric
   and a log line visible in Grafana.
4. Migrations, sqlc, users. Check: integration tests pass on testcontainers.
5. Auth: password, sessions, rate limits, then OIDC. Check: tests pass for each
   enable/disable combination and both delivery modes; login against Authelia works
   with curl.
6. Backend gates, modern Go and image. Check: `make check` passes; every hand-written Go
   file follows the guidelines `make -C backend modern-go` lists; the image runs as
   non-root with a read-only root filesystem and signs a user in.
7. Frontend, in the order of `2026-12-19-flutter-frontend.md`: pinned SDK and official
   agent tooling, then the app with its tests and gates. Check: `make -C frontend
   check` passes; sign-in works on web and Android in both languages; a request held
   for four seconds shows the slow-connection notice, which goes away when the response
   arrives.
8. End-to-end tests and API fuzz. Check: `make e2e` and `make api-fuzz` green, with no
   window appearing; a deliberately broken build fails.
9. Kubernetes manifests. Check: `make k8s-check` clean; `make k8s-smoke` green.
10. CI, Renovate, final agent rules and skills, README. Check: workflows pass; a fresh
    agent session lists the skills and loads only the root `AGENTS.md` at start.

## 13. Risks and open points

- The CI workflows run for the first time after the first push. That run is the first
  test of the end-to-end job on Linux, user namespaces in kind, the breaking-change
  check and the Renovate config against the real repository.
- `podman compose` is supported by the Makefile but not tried on this machine.
- What the frontend leaves uncovered is listed in section 11 of
  `2026-12-19-flutter-frontend.md`.
- Crash reporting has its own plan, `2026-12-21-crash-reporting.md`.
- Left for later plans, with the tools already chosen by the operator:
  - Release pipeline: fastlane for iOS and Android store builds; cosign to sign container
    images and attach the SBOM; a container registry; desktop installers and signing.
  - Password reset and email, product permissions, licence file, GitHub branch protection.
- Assumed: GitHub Actions for CI; plans in `docs/plans/`; web hosting left for a later
  plan.
