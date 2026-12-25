# Go and Dart styleguide and concurrency alignment

## Goal

Bring `backend/` and `frontend/` into alignment with Google's Go Style Decisions, Go Style Best Practices, Effective Dart (Style, Documentation, Usage, Design), and structured concurrency (`errgroup` / `sync.WaitGroup` over manual channel wrangling). Eliminate concurrency and race hazards, and enforce every machine-checkable rule through linters and architecture tests.

## Design

### 1. Go concurrency bugs and structured concurrency (`backend/`)

- Promote `golang.org/x/sync` (`errgroup`) from indirect to a direct dependency in `backend/go.mod` (Go-team module, no 7-day wait).
- **`cmd/api/main.go` (`serve`)**: Coordinate `httpserver.Run` and `serveDebug` with `errgroup.WithContext(ctx)` so an early failure of `httpserver.Run` (e.g., port already bound while `DEBUG_ADDR != ""`) cancels the group context and shuts down the debug server instead of deadlocking at `debugWG.Wait()`. Add a unit test reproducing early `httpserver.Run` failure with `DEBUG_ADDR` set.
- **`internal/platform/httpserver/server.go` (`Run`)**: Replace the manual `serveErr` channel, `select`, and three `<-serveErr` drain paths with `errgroup.WithContext(ctx)` (one goroutine serves, one waits on `grpCtx.Done()` and runs `OnShutdown`/`Shutdown`/`Close` when `ctx.Err() != nil`). Keep `goleak.VerifyNone` passing.
- **Shared inline coalescer (`internal/platform/coalesce`)**: Extract the duplicated mutex + `done chan struct{}` + panic-safe `defer` + `select` coalescing pattern shared by `internal/feature/auth/oidc.go` (`OIDC.discover`) and `internal/feature/health/health.go` (`Handler.probe`) into one small, `testing/synctest`-verified generic type (`coalesce.Single[T]`) in `internal/platform/coalesce`.
  - Keep inline-leader semantics (no unbounded spawned goroutine) so handler panics remain recoverable by `httpserver.Recover` and `goleak` stays clean.
  - Check `ctx.Err()` on entry so an already-cancelled caller returns immediately without starting a slow probe (aligning `health.go` with `TestGetReadinessBoundsSlowChecks`).
- **Test concurrency and channel cleanup**:
  - `internal/app/app_test.go` (`TestManySignInsAtOnce`) + `internal/app/harness_test.go`: Add an error-returning HTTP call method on `harness` so concurrent tests never call `t.Fatalf` from child goroutines, and replace the manual `results := make(chan error, clients)` loop with `errgroup.Group`.
  - `internal/app/app_test.go` (`TestALongRequestLineIsAnsweredByTheAPI`), `internal/platform/httpserver/limits_test.go` (`serveValidated`), and `internal/platform/httpserver/server_test.go`: Replace the duplicated `done := make(chan error, 1)` + `done <- err` re-send pattern and single-result `slow`/`answered` channels with `errgroup.Group` / `sync.WaitGroup.Go` and local result variables; add `defer close(release)` in `TestRunServesAndDrainsOnShutdown`.
  - `internal/feature/health/health_test.go`: Replace the `time.Sleep(time.Millisecond)` spin loop with a channel signal.
  - `internal/testenv/fakeoidc.go`: Lock `f.mu` before reading `f.ClientID`/`f.ClientSecret` in `token()`, and change `randomHex` to return `(string, error)` instead of continuing after writing HTTP 500.

### 2. Go style, best practices, and linter alignment (`backend/`)

- **Logging & errors**:
  - Remove duplicate log-and-return in `internal/platform/postgres/migrate.go`, `cmd/api/main.go`, and `cmd/web/main.go` so each startup/migration failure is logged once at the boundary that handles it.
  - Remove redundant path/address and stop words in `internal/platform/webfiles/webfiles.go`, `internal/platform/httpserver/server.go`, and `internal/feature/diagnostics/forward.go`; replace `fmt.Errorf("...: %w", errors.New(...))` in `internal/feature/diagnostics/envelope.go` with `errors.New(...)`.
  - Return `(rewrittenHeader, items []byte, hasItems bool, err error)` from `prepareEnvelope` in `internal/feature/diagnostics/envelope.go` so callers never distinguish `nil` from an empty slice.
- **Naming, imports, and idioms**:
  - Remove the `openapi_types` underscore import alias in `internal/feature/user/user.go`.
  - Rename `completeOidcRedirect` to `completeOIDCRedirect` in `internal/feature/auth/handler.go`.
  - Replace `reflect.DeepEqual` in `internal/feature/diagnostics/diagnostics_test.go` with `github.com/google/go-cmp/cmp` (Google-team module, no 7-day wait) and replace `cmpOr` with stdlib `cmp.Or`.
  - Replace `wantVary := []string(nil)` with `var wantVary []string` and hand-rolled `equal` with `slices.Equal` in `internal/platform/webfiles/webfiles_test.go`.
  - Eliminate multi-line `if`/`case`/`for` indentation confusion across `backend/` (6 production sites and 10 test/testenv sites).
  - Replace `t.Fatalf` inside non-`t.Run` table loops (7 sites) with `t.Errorf` + `continue` or `t.Run`, and add field names to large/adjacent-same-typed table struct literals.
  - Move `clock.Fake` / `clock.NewFake` out of production `internal/platform/clock` into `internal/platform/clock/clocktest` (leaving `internal/platform/clock` purely production code).
- **Godoc polish**:
  - Document `Close()` / `Shutdown()` cleanup on `webfiles.Open`, `postgres.Open`, `valkey.Open`, `app.New`, and `telemetry.Setup`.
  - Document concurrency safety on `clock.Clock`, `auth.OIDC`, `auth.Hasher`, `health.Handler`, and `testenv.FakeOIDC`.
  - Remove the reference to unexported `errNoSession` from exported `(*Sessions).Lookup` doc comment.
  - Replace Markdown backticks in Go doc comments with standard godoc formatting.
- **Linter & architecture checks**:
  - Add `reflect.DeepEqual` to `forbidigo` in `backend/.golangci.yml` (directing to `google/go-cmp/cmp`).
  - Add AST architecture tests in `backend/internal/app/architecture_test.go` banning underscore import aliases in hand-written Go files and catching `make(chan error` manual error-channel wrangling.

### 3. Effective Dart fixes and analyzer alignment (`frontend/`)

- **Analyzer (`analysis_options.yaml`)**:
  - Enable the 7 non-deprecated Effective Dart lints that fit this codebase: `unnecessary_type_name_in_constructor`, `omit_local_variable_types`, `avoid_types_on_closure_parameters`, `avoid_equals_and_hash_code_on_mutable_classes`, `avoid_setters_without_getters`, `avoid_returning_this`, `prefer_mixin` (the remaining two Effective Dart lints — `avoid_null_checks_in_equality_operators` and `avoid_private_typedef_functions` — are deprecated in Dart 3.14).
  - Mark immutable domain models (`ServerState`, `SessionState`, `UserDiagnostics`, `User`) with `@immutable` and allow `package:meta/` in `domain/` in `test/architecture_test.dart`.
- **Usage & Style**:
  - Replace `== false` on nullable `bool?` in `lib/routing/router.dart` and `lib/ui/features/settings/views/settings_actions.dart`.
  - Remove the 4 redundant `async` functions (`tool/perf_check.dart`, `integration_test/support/harness.dart`, `test/data/repositories/session_repository_test.dart`, `test/ui/server_test.dart`).
  - Replace `+` string concatenation in `tool/generate_api.dart` with interpolation, remove `.cast<T>()` and `!` in `tool/deps_age.dart`, `tool/generate_api.dart`, and `tool/check_l10n.dart`.
  - Replace unused callback parameters (`context`, `state`) with `_` in `lib/routing/router.dart` and the 4 feature screens.
  - Rename `_IoLoopbackCallback` to `_IOLoopbackCallback` in `lib/data/services/platform/loopback_listener_io.dart`.
  - Wrap the ~27 non-comment code/string lines longer than 80 characters.
- **Design**:
  - Drop redundant inferred `Result` / `_attempt` type arguments in `lib/data/services/api/api_client.dart` (keeping explicit `Result<T>` inside record literals and `const <Duration>[]` where Dart strict-inference requires them).
  - Replace negative `required bool quiet` in `ApiClient` with a positive flag (`recorded`).
  - Make `Command<T>` in `lib/utils/command.dart` a `sealed class`.
  - Make `StartupGate.onChangeServer` (`lib/ui/features/shell/views/startup_gate.dart`) and `packed` (`tool/web_smoke.dart`) optional nullable parameters.
  - Rename non-verb boolean properties across `lib/` (and their callers/tests) to verb phrases: `choosable` → `canChoose`, `open` → `isOpen`, `running` → `isRunning`, `signingIn` → `isSigningIn`, `connecting` → `isConnecting`, `savingDiagnostics` → `isSavingDiagnostics`, `loaded` → `isLoaded`, `available` → `isAvailable` (`SingleSignOn` and `UserDiagnostics`), `optIn` → `isOptedIn` (`UserDiagnostics`), `password` / `singleSignOn` → `hasPassword` / `hasSingleSignOn` (`AuthMethods`), `diagnosticsOffered` → `offersDiagnostics`. Keep JSON wire names untouched.
- **Documentation**:
  - Fix misplaced `///` comments on non-field function parameters and local functions, regular `//` doc on `createApiHttpClient`, and misplaced doc in `test/architecture_test.dart`.
  - Replace backticks with `[identifier]` for in-scope symbols (`error_reporter.dart`, `server_url.dart`).
  - Separate multi-sentence opening doc paragraphs with a blank `///` line across `lib/` (and `tool/`/`testing/`/`integration_test/`).
  - Update verb-led public type docs in `lib/` to noun phrases and boolean property docs to start with `"Whether"`.

### 4. Documentation and skills updates

- **`backend/AGENTS.md`**: Add rules for `#synchronous-functions`, `#goroutine-lifetimes`, structured concurrency (`errgroup` / `sync.WaitGroup` over manual error/result channels), `google/go-cmp/cmp` over `reflect.DeepEqual`, no underscore import aliases, and keeping test doubles out of production packages.
- **`frontend/AGENTS.md`**: Add `dart-write-documentation` to the list of required Dart skills to read before writing Dart, and note the positive/verb-phrase boolean naming convention.

### 5. Deliberate repo conventions kept unchanged

- Go `gci` 3-group import ordering (`standard`, third-party, repo prefix).
- Flutter `always_use_package_imports`, `traceId`/`spanId` wire-consistent casing, static namespace classes (`AppTheme`, `Keys`, `Routes`), 1-member DI interfaces (`SystemBrowser`, `CrashReports`), and ~90-col prose comment wrapping.
- Existing `t.Run` prose subtest names in `backend/` and `h.expect` convenience helper (with `h.call` decoupled from `t.Fatalf` for concurrent callers).
- `auth/password.go`'s buffered `slots chan struct{}` counting semaphore.
