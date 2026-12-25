# Production hardening

This plan hardens the backend, Flutter app, OpenAPI contract, Kubernetes example, local stack and CI tooling for production across security, performance, correctness and operations.

## 1. Backend authentication, sessions and authorization

- **Cookie-mode OIDC Login CSRF protection.** `GET /v1/auth/oidc/start` in `sessionMode=cookie` sets a short-lived (`10m`) `HttpOnly; Secure; SameSite=Lax; Path=/` cookie (`__Host-garrison-oidc`) carrying a 256-bit random token and stores its SHA-256 in the OIDC flow state in Valkey. `GET /v1/auth/oidc/callback` verifies the cookie in constant time before calling the provider and clears the cookie on every response.
- **Disabled accounts and session revocation.** `GetMe`, `UpdateMe`, `DiagnosticsOptIn`, and the OIDC conflict-recovery path enforce `disabled_at IS NULL`, rejecting disabled accounts as `unauthenticated` (or `forbidden` on OIDC sign-in).
- **Atomic `RevokeAll` and bounded per-user session index.** Sessions are indexed in a Valkey sorted set (`ZSET`) scored by absolute expiry timestamp; `Create` atomically stores the session, prunes expired members, adds the new session, and evicts oldest sessions past a generous per-user active cap (`128`, supporting many simultaneous devices/browsers while bounding memory and `RevokeAll` work). `RevokeAll` atomically fetches and `UNLINK`s all session keys and deletes the user index in a single Lua script.
- **Sub-millisecond expiry and concurrent revocation in `Lookup`/`touch`.** Sessions with less than `1ms` remaining before `absoluteTTL` are treated as expired (avoiding Valkey `PX 0`). When `SET ... XX` returns nil during `touch`, `Lookup` returns `errNoSession` instead of accepting the revoked session.
- **OIDC claim validation, discovery and audit redaction.**
  - `OIDC.verify` rejects empty `sub` (backed by a Postgres `CHECK` constraint on `oidc_identities`), enforces OIDC Core §3.1.3.7 `azp` matching `ClientID` whenever `len(aud) > 1` or `azp` is present, verifies `at_hash` when present, uses `info.Email`/`info.EmailVerified` (supporting string booleans), and validates email rune length (`3..254`) and RFC 5322 syntax (`net/mail.ParseAddress`).
  - `OIDC.discover` coalesces concurrent discovery calls via an in-flight `discoveryCall` with panic-safe `defer` cleanup and honors per-request cancellation instead of holding a mutex across un-cancellable I/O.
  - `OIDC.failed` logs bounded, sanitized error reasons rather than raw upstream HTTP response bodies.
- **Deterministic login rate-limiting.** `Service.limitAttempt` checks `login-ip` before `login-user` using a slice, so IP-blocked traffic cannot burn a victim's per-username quota.
- **Atomic bootstrap & password hash parsing.** `BootstrapAdmin` uses an `EXISTS` query (`HasAnyUsers`) and a Postgres advisory lock to prevent multi-replica races; `RecordIdentityLogin` updates user profile and identity timestamp in one transaction with an `IS DISTINCT FROM` guard; `isUniqueViolation` checks `ConstraintName`; `parseHash` verifies the exact `v=<version>` token.

## 2. Backend HTTP pipeline, validation, diagnostics, webfiles and platform

- **Middleware ordering and outer rate limiting.**
  - `WithClientIP`, `Deadline`, `CrossOrigin`, `Authenticate`, and `RateLimit` run outside `Fallback` and `oapi-codegen` parameter binding, so 404/405 routes and malformed query parameters are rate-limited and bounded by a deadline, and cross-site requests are rejected before touching sessions or rate-limit quotas.
  - `CrossOrigin` includes `PublicBaseURL` as a trusted origin alongside `CORS_ALLOWED_ORIGINS`.
  - Authenticated API rate limits key on `user:<UserID>` rather than `session:<SessionKey>`. Unauthenticated rate limits normalize IPv6 addresses to `/64` prefixes and strip zone IDs. `ClientIP` walks `X-Forwarded-For` backward in place (`strings.CutLast`) with zero allocations and tolerates optional ports.
  - `Fallback` treats non-canonical paths that `ServeMux` would redirect (`//v1/me`) as `404` Problem JSON. `Problem.Instance` is bounded to 2048 bytes. `ErrorHandlerFunc` maps `*api.RequiredParamError` with the parameter name.
  - `GetReadiness` coalesces concurrent Postgres/Valkey pings with panic-safe `defer` cleanup and a short cache (`250ms`), short-circuiting immediately when draining.
- **OpenAPI validation performance and body limits.**
  - `ValidateRequests` passes `openapi3.WithJSONSchema2020Cache(&openapi3.JSONSchema2020Cache{})` so JSON Schema 2020-12 validators are compiled once instead of per request.
  - Default `maxBodyBytes` drops to `32 KiB`, with per-route overrides for `/v1/diagnostics/traces` and `/v1/diagnostics/errors`. `checkJSONText` sets `r.ContentLength = int64(len(raw))` explicitly, `ValidatedBodyLimit` handles unknown lengths defensively, and `flattenSchemaErrors` stops once `maxFieldErrors` are collected.
- **Config, TLS and `DEBUG_ADDR` validation.**
  - `CORS_ALLOWED_ORIGINS` rejects `*`, whitespace, userinfo, and non-loopback `http://` when `PUBLIC_BASE_URL` is `https://`. `PUBLIC_BASE_URL` and `OIDC_ISSUER_URL` reject embedded credentials.
  - `DATABASE_URL`, `DATABASE_MIGRATE_URL`, and `VALKEY_URL` are parsed and validated without leaking secrets. Non-loopback Postgres/Valkey URLs (including `?host=` and `?addr=` query overrides) require verified TLS (`sslmode=verify-full`/`verify-ca`, `rediss://` without `?skip_verify`) in HTTPS/production mode unless explicitly opted out (`ALLOW_INSECURE_DATASTORE_TLS=true`).
  - `DEBUG_ADDR` is validated as `host:port` and restricted to loopback when `PUBLIC_BASE_URL` is `https://`. `AUTH_BOOTSTRAP_ADMIN_PASSWORD` is checked by rune count (`12..256`).
- **Diagnostics relays.**
  - `withServerDSN` parses Sentry envelope item headers, allowlists `event` and `client_report`, caps items per envelope (`8`), validates item `length` framing, and streams the rewritten header plus items via `io.MultiReader` without copying.
  - `traces.go` validates `uint64` timestamps (`end >= start`), `int64` `intValue`, and non-zero `traceId`/`spanId`.
  - `parseErrorsDSN` validates the DSN public key token; `forwarder` aligns `MaxIdleConnsPerHost: 8` and `MaxIdleConns: 16`.
- **Telemetry, `Recover`, HTTP server, `webfiles`, Postgres & Valkey.**
  - `telemetry/redact.go` drops `url.path` and `url.full` (and redacts span events). `telemetry/slog.go` fixes `levelHandler.Enabled` and `traceHandler.WithGroup`.
  - `Recover` tracks whether headers were committed before writing a Problem response; `Problems.Write` clears `Content-Encoding`, `ETag`, and `Last-Modified`, forces `Cache-Control: no-store`, checks `errors.Is(ctx.Err(), context.Canceled)`, and guards `apiErr != nil`. `statusRecorder` ignores `1xx` statuses.
  - `httpserver.Server` sets explicit `HTTP2Config`, aligns `ReadTimeout` with `RequestTimeout`, and awaits `<-serveErr` on shutdown. `cmd/api` joins `serveDebug` on shutdown, gives `healthcheck` an explicit no-proxy/no-redirect transport, and preserves IPv6 loopback in `ReadinessURL`.
  - `webfiles` extends write deadlines via `http.ResponseController` for large Wasm downloads, opens once and calls `file.Stat()`, skips error bodies on `HEAD`, blocks dotfiles except `.well-known/`, maps `syscall.ELOOP` to `404`, skips `.gz` lookup for `.gz` paths, avoids extra allocation in `IsAPIPath`, sets `Permissions-Policy`, and serves standalone SVGs with `Content-Security-Policy: default-src 'none'; frame-ancestors 'none'`.
  - `valkey.Open` and `postgres.Migrate` bound startup `Ping` with a 5s timeout; `platform/valkey` gains unit tests; `ratelimit` bounds `Limit.Window <= 24h` and reduces per-request allocations.
  - Postgres bootstrap revokes `CREATE ON SCHEMA public FROM PUBLIC`, sets explicit role attributes and `search_path = public`, and places `goose_db_version` in a separate `migrations` schema owned by `garrison_migrate` (inaccessible to `garrison_app`). Valkey ACL switches to `resetchannels -@all` plus an explicit command allowlist.

## 3. Flutter frontend and platforms

- **Origin-bound token storage & async race elimination.**
  - `TokenStore` binds stored tokens to the canonical server origin and rejects/clears mismatches on read, eliminating cross-server token leakage even when `clear()` fails on a locked keyring. Transient `PlatformException` no longer permanently latches `_keystoreFailed`; pending in-memory writes or clears reconcile cleanly when the keyring unlocks again.
  - `ApiClient` snapshots the server once per `send()`, includes token reads inside the request deadline, re-verifies `chosenServer` after reading the token, aborts retries on server change, checks server identity before firing `onSessionRefused`, and caps buffered response bodies at `4 MiB`.
  - `TransportErrorClient` wraps `StreamedResponse.stream` so mid-stream `IOException`/`SocketException`/`TlsException` convert to `http.ClientException`.
  - `ServerRepository` and `SessionRepository` serialize/version mutations with generation counters, re-verify server/epoch/user after every `await`, cancel pending loopback SSO attempts on server change, and guard `notifyListeners()` against disposal (alongside `SettingsRepository`, `SettingsViewModel`, and `Command`).
- **SSO callback hardening.**
  - `loopback_listener_io.dart` and `browser_session_sign_on.dart` reject malformed percent-encoding and handle `FormatException` in `.queryParameters`. `LoopbackSingleSignOn` tracks a monotonic attempt counter so overlapping `start()` calls always let the newest attempt supersede earlier ones.
  - The loopback listener validates `Host` (`127.0.0.1:<port>` or `127.0.0.1`), sets `persistentConnection = false`, adds `frame-ancestors 'none'; form-action 'none'` to its CSP, and enforces response and attempt timeouts.
- **Diagnostics, telemetry, URL validation and performance.**
  - `AppConfig._optionalUrl` rejects `userInfo`, control characters, backslashes, non-ASCII `%`, invalid ports, and non-loopback `http://` in release builds; `parseServerUrl` restricts `10.0.2.2` to Android non-release builds.
  - `ErrorReporter` catches `on Object` (preventing recursion on `Error`) and rate-limits concurrent crash reports.
  - `RelaySpanExporter` guards `_gate.open` at entry, prevents concurrent flushes, tracks gate epochs, chunks exports to `maxBatch` (`64`), and implements `dispose()`. `_RelayTransport` aborts envelope streaming as soon as `maxEnvelopeBytes` is exceeded. `RequestSpan` uses `Stopwatch` for monotonic durations.
  - `web_page_web.dart` validates `origin.hasScheme && origin.hasAuthority`. `tool/web_csp.dart --check` asserts exact CSP equality. `tool/fallback_fonts.dart` rejects `..` in font paths.
  - `buildDependencies` properly disposes repositories, `RelaySpanExporter`, `SingleSignOn`, and `httpClient`. `SignedIn`, `SessionUnknown`, and `ServerChosen` implement `==`/`hashCode` to avoid rebuilding `MaterialApp.router`. `SettingsRepository.load()` reads preferences concurrently. `pubspec.yaml` lists only packages imported in `lib/`.
  - UX/a11y/platform fixes: close `_DiagnosticsDialog` on session loss (checking `ModalRoute.of(context)?.isCurrent` so closing mid-animation never double-pops), add `SettingsActions` to `FailureScreen`, call `TextInput.finishAutofillContext()` on password sign-in, display non-default port/path in `SignInViewModel.serverHost`, deduplicate `Keys.navigationHome` in `AppShell`, remove obsolete `IE=Edge` meta tag in `web/index.html`, guard `flutter_controller_` in Windows `WM_FONTCHANGE`.
- **Android hardening.**
  - Set `android:usesCleartextTraffic="false"` in `main/AndroidManifest.xml` (overridden with `tools:replace` in `debug/AndroidManifest.xml`), add `path="."` to every `<exclude>` in `data_extraction_rules.xml`, support env/file-based release signing in `build.gradle.kts`, and add `--obfuscate --split-debug-info` to `build-android-release`.

## 4. OpenAPI contract, Kubernetes, Compose, CI and scripts

- **OpenAPI & lint rules:** Document `403`/`413`/`415`/`503` responses, `Trace-Id` headers, `minLength: 1` bounds, and clarify `error_description` (never logged) and `returnTo` in token mode. In `ruleset.yaml`, scope the `503` exemption to `/readyz`, target `garrison-429-retry-after` at the `429` response object, and apply object/camelCase/id/timestamp rules to inline path schemas. Quote `$(BASE)` safely in `api/Makefile` and `backend/Makefile`.
- **Kubernetes example:**
  - Single-origin default in `configmap.yaml` (empty `CORS_ALLOWED_ORIGINS`), documented `TRUSTED_PROXY_CIDRS` caveat, explicit `ALLOW_INSECURE_DATASTORE_TLS` for the in-cluster plaintext example, and a Go test verifying no `secret.Value` config key appears in `configmap.yaml`.
  - Split migration credentials into `Secret/garrison-api-migrate`; comment out `AUTH_BOOTSTRAP_ADMIN_PASSWORD` in `secret.example.yaml` so accidental apply creates no admin with a placeholder password.
  - Valkey: disable AOF and RDB snapshots (matching its ephemeral role), switch to `exec` probes using a ping-only `probe` ACL user + `startupProbe`, and mirror the minimal ACL.
  - Postgres: use `psql` `\getenv` instead of `-v` CLI args, mirror the hardened bootstrap roles and `migrations` schema, mount `/dev/shm` (`emptyDir` Memory `256Mi`), add `sizeLimit` on `emptyDir`s, and add `ephemeral-storage` requests/limits across all containers.
  - Deployment & NetworkPolicy: add zone `topologySpreadConstraints`, `GOMEMLIMIT` on `migrate`, add `100.64.0.0/10`, `127.0.0.0/8`, `0.0.0.0/8`, `198.18.0.0/15` to port 443 `except:`, add `podSelector` to cross-namespace rules, allow port `5353` for rootless CoreDNS, and pin `enforce-version: v1.37` in `namespace.yaml`.
- **Compose, CI and scripts:**
  - Restrict file permissions in `scripts/dev-certs.sh` (`0600` for `ca.key` and `glitchtip.env`), mount only needed secret files per service in `compose.yaml`, remove stale `http://*` CORS on local OTLP collector, fix `provision.py` PK sequence reset, tighten `authelia` `/data` tmpfs mode.
  - `scripts/e2e-log-check.sh` fails on `compose` errors and detects Go panics; `scripts/go-deps-age.sh` checks `nilaway`, fails closed on empty timestamps, and parses `go.mod` with `jq`; `install-binary.sh`, `install-chrome.sh`, and `install-flutter.sh` install atomically with `trap` cleanup and safe quoting; `latest-go-module.sh`, `api-fuzz.sh`, `e2e-crash-check.sh`, `trace.sh`, `Makefile` (`:=`), `tools.mk`, and `backend/Makefile` (`fuzz`) handle errors and quoting strictly.
  - Pin `datreeio/CRDs-catalog` schema URL to a commit SHA in `scripts/k8s-check.sh`; add weekly `schedule:` CVE scanning, `scripts/repo-policy-check.sh`, and short `make fuzz FUZZTIME=5s` in `.github/workflows/ci.yml`; add `POST /v1/diagnostics/traces` and `PATCH /v1/me` to `backend/loadtest/api.js`.
