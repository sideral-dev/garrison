# backend

Go API. Module `github.com/sideral-dev/garrison/backend`.

## Layout

| Path | Holds | May import |
|---|---|---|
| `tools/architecture` | Build-time vet driver and analyzer fixtures | Go standard library, `golang.org/x/tools` |
| `cmd/api` | `main`: flags, signals, wiring calls. No logic | `internal/app`, `internal/platform` |
| `cmd/envexample` | Generates `.env.example` from `config.Config` tags | `internal/platform/config` |
| `cmd/web` | Static web server for the distroless `garrison-web` image | `internal/platform` |
| `internal/app` | Composition root: builds the handler from features and platform | everything in `internal` |
| `internal/feature/<name>` | One feature: handlers, service, storage | `platform`, `gen`, other features (no cycles) |
| `internal/platform/<name>` | Shared plumbing: config, telemetry, httpserver, tlsconfig, webfiles, postgres, valkey, ratelimit, authz, apierror, secret, clock (`clocktest`), coalesce | `platform`, `gen` only |
| `internal/gen` | Generated code. Never edit | |
| `internal/testenv` | Real Postgres and Valkey containers and a fake OIDC provider, for tests | |
| `db/migrations` | goose SQL migrations; also the schema sqlc reads | |
| `db/queries` | sqlc queries, one file per feature | |
| `db/bootstrap/roles.sql` | Creates the database and its two roles on a new Postgres | |
| `db/bootstrap/valkey.acl` | The Valkey user, limited to the `garrison:` key prefix | |
| `dev.env` | Working local settings for `make dev` | |
| `.env.example` | Generated reference of every setting | |
| `.agents/skills/` | Google Go style skills (`google-go-guide`, `google-go-decisions`, `google-go-best-practices`) | |

The import rules are enforced by `depguard` in `.golangci.yml`.

## Commands

| Command | Does |
|---|---|
| `make generate` | Regenerates `internal/gen` and `.env.example` |
| `make architecture-check` | Build the vet driver, analyze the module and check its diagnostics against fixtures |
| `make check-fast` | Generated-code drift, architecture checks, lint, nilaway, dead code, migration lint, unit tests (seconds). The pre-commit hook runs it |
| `make check` | Generated-code drift, architecture checks, lint, nilaway, dead code, migration lint, every test with the coverage floor, govulncheck, the age of every pinned module |
| `make deps-age` | Fails on a module of `go.mod`, or a Go tool of `tools.mk`, younger than 7 days, unless it is a module of the Go or Google teams |
| `make fuzz` | Runs every `Fuzz...` target for `FUZZTIME` (default 20s) each |
| `make mutation` | Mutation testing with gremlins (slow; not part of `check`) |
| `make bench` | Runs every `Benchmark...` `BENCH_COUNT` times (default 10) and writes `reports/bench.txt` (minutes; not part of `check`). `BENCH_FLAGS=-short` leaves out the ones that need Valkey |
| `make bench-compare` | Did this change make it slower? Runs the benchmarks of `BASE` (default: the merge base with `origin/main`) and of the working tree and compares them (benchstat). Fails on a benchmark over `BENCH_MAX_REGRESSION` percent (10) slower or allocating more, with statistical significance. Needs a quiet machine |
| `make image` | Builds `localhost/garrison-api:dev` |
| `make image-scan` | Builds the image, fails on fixable high or critical vulnerabilities (Trivy), writes its SBOM to `reports/` |
| `make fmt` | Formats the code |
| `make migrate` | Applies pending migrations to the local database |
| `make dev` | Migrates, then runs the API on the host against `make up` |
| `make modern-go` | Lists the modern Go idioms for this module's Go version; `ID="<id> ..."` explains them |

## Rules

- Before writing Go, run `make modern-go` and follow the guidelines it lists, even where
  nearby code is older (skill `use-modern-go`). Where they differ, the rules here win.
- At the end of every Go change, run `make modern-go` again and check each changed file
  against every guideline in the list. The change is done only when each one is applied
  or skipped for a stated reason. The tool does not read code; this check is yours.
- Before writing, reviewing or refactoring Go, load the skills in `.agents/skills/`
  (`google-go-guide`, `google-go-decisions`, `google-go-best-practices`) and read their
  relevant `references/` on demand. Where they differ, the rules here, `.golangci.yml`
  and `use-modern-go` win (notably: injected `*slog.Logger` instead of `glog`, `%w` error
  wrapping, `encoding/json/v2`, and `clock.Clock`).
- A handler implements one method of `api.StrictServerInterface` and returns
  `(response, error)`. It never writes an error body.
- Client-facing failures are `*apierror.Error` with a code from the spec's `ErrorCode`.
  Any other error becomes a 500 and is logged. New code: add it to the spec, regenerate,
  map it in `httpserver.StatusFor`.
- Every error is handled: returned (wrapped with `%w`), joined with `errors.Join` (a
  `Close` after reading), logged where nothing can return it, or reported with `t.Error`
  in a test. `_ = f()` and `x, _ := f()` on an error are lint errors.
- Never put a rejected input value in an error or a log line. It can be a password.
- JSON is `encoding/json/v2`, generated server included (`httpserver.UseJSONv2`);
  `encoding/json` is a lint error. Work on raw JSON text (checking it, splitting a
  stream, reading tokens) uses `encoding/json/jsontext`, not string matching; tests read
  log lines with `logLines` and `stringsIn`. Request bodies must be I-JSON; the
  validator refuses the rest before a handler runs.
- Logging: the injected `*slog.Logger`, `...Context` methods, `slog.Attr` arguments,
  constant message, snake_case keys. No global logger, no `fmt.Print`.
- No personal data in logs, span attributes or metric labels. User ID is fine in logs and
  spans; username, email, IP address, user agent, tokens and request bodies are not.
- Custom metrics: add OpenTelemetry metrics for a new feature only when they clearly help
  detect failures, regressions, or performance/quality issues beyond what HTTP and OTel
  auto-instrumentation already record. Keep metrics sparse and label cardinality strictly
  bounded (fixed enums/outcomes only — never user IDs, request IDs, emails, raw paths,
  or unbounded values) so the metrics backend is not overwhelmed. Prefer counters and
  histograms for key domain outcomes and latency-sensitive operations, not per-function
  noise.
- Settings: add a field with `env` and `doc` tags to `config.Config`, validate it in
  `validate`, run `make generate`. Nothing else reads the environment.
- Secrets are `secret.Value`. Call `Reveal()` only where the secret is used. No
  `secret.Value` env var may appear in `deploy/k8s/backend/configmap.yaml`
  (`TestNoSecretsInKubernetesConfigMap`).
- Time: take a `clock.Clock`. `time.Now` is a lint error. Exception: OS socket deadlines
  (`SetWriteDeadline` / `SetReadDeadline`) compare against kernel wall time and must use
  `clock.System{}` or `time.Time{}` (`TestSocketDeadlinesUseSystemClock`).
- Every outbound call takes the request `context.Context`; it carries the deadline. Never
  construct a bare `http.Client{}`: outbound clients live only in dedicated constructors
  with explicit timeout, transport, proxy and redirect rules (`garrisonhttp`).
  Outbound TLS configurations come only from `internal/platform/tlsconfig` (TLS 1.3
  minimum, Go default post-quantum-first `X25519MLKEM768` curve preferences;
  `garrisontls`). Supply `api.WithHTTPClient` to the generated client.
- For enforceable Go architecture rules use `go/analysis` with `go/ast` and `go/types`
  for semantic checks. Register the rule in `tools/architecture`, add positive and
  negative fixtures and verify the compiled driver. Check runtime-only behavior
  such as SDK transport use and negotiated TLS in tests. Static types cannot prove
  which concrete implementation an injected interface will use.
- Never hold a `sync.Mutex` across network I/O; coalesce concurrent fetches (e.g. OIDC
  discovery, `/readyz`) through `internal/platform/coalesce` so each caller still honors
  its own `context.Context` cancellation.
- Prefer synchronous functions; never spawn a goroutine without a clear, bounded
  lifetime joined before returning. Avoid manual error-channel wrangling
  (`make(chan error...)`): coordinate concurrent work with `golang.org/x/sync/errgroup`
  or `sync.WaitGroup` (`TestNoManualErrorChannels`).
- Keep hand-written local import aliases free of underscores
  (`TestNoUnderscoreImportAliases`), keep test doubles out of production packages (for
  example `internal/platform/clock/clocktest`), and compare structs in tests with
  `github.com/google/go-cmp/cmp` rather than `reflect.DeepEqual` (`forbidigo`).
- Never log raw HTTP response bodies from external IdPs or upstream services into audit or
  error logs; map upstream failures to bounded, static reason strings.
- Valkey keys are built with `valkey.Key(...)`, so they stay under the `garrison:` prefix.
  Any new Valkey command is added explicitly to `db/bootstrap/valkey.acl`,
  `deploy/k8s/valkey/secret.example.yaml` and `scripts/k8s-smoke.sh` (no `+@all` or `&*`
  wildcards; `TestValkeyACLsMatchAndHaveNoWildcards`). Any multi-key or read-modify-write
  invariant (e.g. session create/revoke) runs atomically in Lua
  (`TestNoValkeyDoMultiInFeatures`); treat remaining TTL `< 1ms` as expired rather than
  issuing `PX 0`.
- Tests: standard `testing` package, table-driven, `t.Parallel()`, `t.Context()`.
  Postgres and Valkey are never mocked: integration tests use testcontainers and are
  skipped by `-short`.
- `//nolint` needs the linter name and a reason. Weakening `.golangci.yml` needs operator approval.

## Gates

- Coverage floor: 80% of statements in hand-written code (`COVERAGE_MIN` in the Makefile).
  `internal/gen`, `internal/testenv` and `cmd` are not counted.
- `nilaway` and `deadcode` findings are fixed in the code, not suppressed.
- `govulncheck` failing means upgrade. If the fixed version is younger than 7 days, stop
  and ask the operator.
- `deps-age` failing means a pinned module is too young: pin the version
  `scripts/latest-go-module.sh <module>` prints, or wait. The Go toolchain does not wait,
  nor do modules under `golang.org/x/`, `google.golang.org/`, `github.com/golang/` and
  `github.com/google/` (`scripts/go-team-modules.sh`; `renovate.json` has the same list).
- Reports land in `backend/reports/` (git-ignored).

## Image

- `Dockerfile` builds a static binary into a distroless image: no shell, uid 65532,
  works with a read-only root filesystem. Do not add a shell or write to the filesystem.
- `api healthcheck` is the container health probe; the image has no curl.

## Database

- SQL lives in `db/queries/<feature>.sql` and is called through the generated
  `internal/gen/db`. No SQL strings in Go code. Only a feature's store touches the database.
- A schema change is a new file `db/migrations/<next number>_<name>.sql` with a
  `-- +goose Up` section only. Never edit a migration that has been merged.
- Migrations must work while the previous version of the app is still running: add first,
  switch the code in a later release, remove after that.
- The app connects as `garrison_app` and cannot change the schema. Migrations run as
  `garrison_migrate` through `api migrate up`, recording applied versions in the
  `migrations` schema (inaccessible to `garrison_app`).
- Timestamps come from the injected clock and are passed as query arguments. No `now()` in SQL.
- A broken constraint that the client caused becomes an `*apierror.Error` in the store
  (see `isUniqueViolation` in `feature/user`), always matching `pgErr.ConstraintName`
  (`TestUniqueViolationChecksConstraintName`). Everything else stays a plain error.
- Authenticated queries touching `users` enforce `disabled_at IS NULL` in SQL unless the
  caller explicitly checks `User.Disabled` in Go (`TestSQLQueriesFilterDisabledUsers`).
- A package with integration tests starts with
  `func TestMain(m *testing.M) { testenv.Run(m) }`. `testenv.Postgres(t)` gives each test
  its own migrated database.

## Auth

- An operation needs a session unless the spec gives it `security: []`. The server reads
  that list from the spec at startup; there is nothing to register in Go.
- In a handler or service, get the caller with `authz.Require(ctx, api.RoleUser)` (or
  `api.RoleAdmin`). It is the only authorization check; it denies by default.
- Sessions are opaque tokens. Valkey stores the SHA-256 of a token, never the token.
  `auth.Sessions.RevokeAll(userID)` must be called when an account is disabled, changes
  role or changes password (`TestAccountMutationsRevokeSessions`).
- Rate limiting keys authenticated requests on `user:<UserID>` (never per session) and
  normalizes unauthenticated IPv6 clients to `/64`. Multi-bucket checks (e.g. IP +
  username) evaluate in fixed slice order (IP first) so an attacker cannot exhaust a
  victim's per-account quota.
- Sign-in failures all return `invalid_credentials` with the same text. Do not add a
  failure that tells the client whether an account exists.
- Every sign-in, sign-out and auth refusal (including rate limits, unknown OIDC states
  and exchange codes, and disabled accounts) goes through `Service.audit`, with the user
  ID and never the username. Feature-disabled `404` responses return immediately without
  emitting an audit event.
- OIDC accounts are matched by issuer and subject. Never link accounts by e-mail address.
- Where an OIDC flow ends is the server's to say (`OIDC.back`). Cookie mode: the
  `returnTo` page, on an allowed origin. Token mode:
  `<OIDC_NATIVE_REDIRECT_SCHEME>:/auth/callback` (default `dev.sideral.garrison`, a
  validated lowercase reverse-domain URI scheme), or, with `loopbackPort`,
  `http://127.0.0.1:<port>/auth/callback`. The port is the one part of an address that
  a request decides: never read a host, scheme or path for a redirect from a request,
  its headers included. It is stored with the flow's state, so a failure
  (`?error=<code>`) returns to the same place as a code.
- A parameter with a Go type other than string (`loopbackPort`) is read by the
  generated router before any middleware. A value that is not of that type is refused
  there (`ErrorHandlerFunc` in `internal/app`), with the parameter's name and without
  its value; a value out of range is the validator's.

## Diagnostics relays

- `feature/diagnostics` forwards the app's traces (`DIAGNOSTICS_TRACES_URL`) and error
  reports (`DIAGNOSTICS_ERRORS_DSN`) for users who opted in (`users.diagnostics_opt_in`,
  changed with `PATCH /v1/me`). An empty setting turns that relay off.
  `User.diagnostics.available` is true when either is set.
- Checks, in order: session (`401`), the relay has a target (`404`), the user opted in
  (`403`), the body (`400`, `413`). Then `204` when the target answered 2xx, `503` otherwise.
- The relay adds nothing about the person: no user ID, no client address, no header of
  the incoming request, no trace header. The tests assert the exact headers and body a
  stand-in target receives. Keep them exact.
- No body in a log line or an error. A refusal is one `diagnostics relay refused` line
  with `kind` and `reason`; a failure is the `request failed` line of `Problems`.
- A target is called through `forwarder` only: 5 s, no redirect followed, no proxy from
  the environment, bounded connections.
- The DSN is a `secret.Value`; `Config.ErrorsTarget()` takes it apart. The `dsn` in an
  envelope's header is always replaced by the server's: GlitchTip authenticates by
  `X-Sentry-Auth`, and by that member when the header is absent.
- Traces: every resource has exactly one `service.name`, one of `appServices`. The
  decoded export is encoded again, so only what the spec validator read is forwarded.
- A request body that is not JSON needs its media type in the spec and a body decoder
  (`decodeEnvelopes` in `httpserver`). `ValidateRequests` answers `415` to a media type
  the operation does not list.
- Both bodies are at most 256 KiB (`413`), measured after validation: see "Limits".

## Limits

- `BodyLimit` (`32 KiB` default, or `bodyLimits` in `internal/app` for larger routes such
  as `/v1/diagnostics/traces`) caps what is read before validation and returns
  `413 payload_too_large` when exceeded. Up to `BodyLimit`, the validator answers
  `400 invalid_request` before `ValidatedBodyLimit` (`validatedLimits`) or the handler
  checks any lower byte cap (verified by `TestValidatedBodyLimit` and `TestDiagnostics`).
  `scripts/api-fuzz.toml` includes `413` in Schemathesis's `negative_data_rejection`
  expected statuses because negative fuzzing can generate schema-invalid JSON payloads
  larger than `BodyLimit`, while `status_code_conformance` and
  `response_schema_conformance` still verify that `413` is declared and returns a valid
  `Problem` body.
- Request line and headers: `httpserver.MaxHeaderBytes` (256 KiB: twice the longest
  request the contract allows, with its headers). Above it net/http
  answers by itself, with a plain-text `431` that no middleware can replace. Every
  parameter has a `maxLength` or an `enum`; a test walks the spec and fails when the
  longest request line of an operation (12 bytes a character) comes near the limit.
- A body the spec describes as one string (the envelope) is read up to four bytes per
  character of its `maxLength`. Cut off there, it has too many characters for certain,
  and the answer is `400` with `max_length`, not `413`.

## Web build

- `platform/webfiles` serves the folder `WEB_DIR` names (empty: no files) through an
  `os.Root`. Never open one of its files by a joined path.
- `webfiles.Split` sends GET and HEAD requests outside `/v1`, `/healthz` and `/readyz`
  (`IsAPIPath`) to the files and everything else to the API. An API path outside `/v1`
  is added to `IsAPIPath`; a test walks the spec.
- A path that names no file gets `index.html`, unless it has a file extension: `404`.
- Files skip tracing, the access log and the rate limit. A failed read is logged, with
  the file's name and never the request path.
- Every answer gets the headers of `setHeaders`. `Cache-Control` is `no-cache`, except
  `immutable` for a name with Flutter's content hash (`hashedName`).
- A `.gz` file next to a file is sent to a client that accepts gzip, under the type of
  the file, with `Vary: Accept-Encoding` and an `ETag` of its own.
- Start-up fails when `WEB_DIR` has no `index.html`.

## Tests

- Black-box API tests live in `internal/app`: `start(t, overrides)` runs the whole API on
  its own Postgres and Valkey database and returns a harness that talks HTTP only.
  Every response is checked against the OpenAPI spec, and a test fails if a value passed
  to `h.remember(...)` (passwords, tokens) shows up in the logs.
- `testenv.NewFakeOIDC(t)` is a working OIDC provider with switches to make it misbehave.
- Parsers of untrusted input get a `Fuzz...` target next to their unit tests.
- Code that every request pays for gets a `Benchmark...` (with `b.Loop()`) next to its
  unit tests, in `bench_test.go`. It checks its result, so it fails when the code under
  it breaks. One that needs Valkey uses `testenv`, is skipped by `-short`, and makes the
  client open its connections before the loop (`openConnections` in `feature/auth`):
  otherwise the allocations of a run depend on chance and `bench-compare` cannot judge them.
- After changing a hot path, run `make bench-compare` and `make load-test` (root) and
  state the result. Any new write or frequently called endpoint gets a scenario and latency
  budget in `backend/loadtest/api.js` and the root `Makefile`. `make load-test` also fails
  when the API leaked a goroutine (`scripts/api-leak-check.sh`, the runtime's
  `goroutineleak` profile); unit and integration tests keep `goleak`.

## Request path

`otelhttp` → route pattern → trace ID header → access log → recover → security headers →
CORS → deadline → client address → cross-origin check → authenticate → rate limit →
fallback/router → body limit → require session → spec validation → validated body limit →
handler.
Probes (`/healthz`, `/readyz`) skip tracing, the access log and the rate limit.
With `WEB_DIR`, a GET or HEAD request outside the API's paths never enters this chain:
`webfiles.Split` → recover → `webfiles`.
