# Engineering review hardening

Hardens policy gates, release signing, untrusted URI parsing, backend config and probe
clients, Valkey session revocation, API fuzzing secret handling, frontend consistency,
and documentation accuracy across the repository.

## 1. Pre-commit hygiene and policy gates

- **Gitleaks clean test fixture (`backend/internal/feature/diagnostics/diagnostics_test.go`).**
  Use a low-entropy 32-hex DSN public key (`00000000000000000000000000000001`) matching
  `dsnPublicKey` so `gitleaks` passes cleanly without allowlist entries. Document in
  root `AGENTS.md` that fixed loopback credentials in `backend/dev.env`, `compose.yaml`,
  and `deploy/compose/authelia/` are non-secret local development fixtures.
- **Plan immutability and `ca.key` mode checks (`scripts/repo-policy-check.sh`,
  `.github/workflows/ci.yml`).**
  - Keep the static `chmod 600` check on `scripts/dev-certs.sh` and additionally verify
    the live file mode of `deploy/compose/.generated/ca.key` (`0600`) whenever it exists
    on disk, using portable `stat`.
  - Log an explicit notice on stderr when `HEAD` does not exist yet so the skipped plan
    immutability check is visible.
  - Include `GITHUB_EVENT_BEFORE` (passed by CI on `push` when non-zero) and `HEAD~1`
    on `main` pushes in the compared refs, and diff `$ref` against `HEAD`, the working
    tree, and the index so committed modifications or deletions of past plans cannot
    bypass the check.
- **Clean plan documents (`docs/plans/`).** Remove `Status:` / `Date:` headers and
  changelog or audit phrasing from existing uncommitted plans, and state the root
  `AGENTS.md` size guideline qualitatively rather than as a fixed 100-line cap.

## 2. Frontend query parsing and Android release signing

- **Safe untrusted query parsing (`frontend/lib/utils/safe_uri.dart`).** Centralize
  malformed percent-encoding rejection and `FormatException` handling in
  `safeParseQuery(String)` / `safeQueryParameters(Uri)` (using
  `Uri.splitQueryString`), use them in `router.dart`, `browser_session_sign_on.dart`,
  and `loopback_listener_io.dart`, sanitize `platformDispatcher.defaultRouteName`
  before `GoRouter` constructs `GoRouteInformationProvider`, and enforce via
  `frontend/test/architecture_test.dart` that `.queryParameters` is read nowhere in
  `lib/`. Cover router handling of malformed `/sign-in?error=...` values in
  `frontend/test/routing/router_test.dart`.
- **Opt-in debug signing for Android release builds
  (`frontend/android/app/build.gradle.kts`, `frontend/Makefile`,
  `.github/workflows/release.yml`).**
  - Leave `signingConfig` unset when `GARRISON_ANDROID_KEYSTORE_PATH` is blank unless
    `GARRISON_ALLOW_DEBUG_SIGNING=true` (or `-Pgarrison.allowDebugSigning=true`) is
    explicitly set, and fail any release assemble/bundle/package task in
    `gradle.taskGraph.whenReady` without a keystore or explicit opt-in.
  - `make -C frontend build-android` passes `GARRISON_ALLOW_DEBUG_SIGNING=true` for
    local and CI verification builds; calling `build-android-release` directly requires
    a keystore unless opted in.
  - `.github/workflows/release.yml` fails when `GARRISON_ANDROID_KEYSTORE_BASE64` is
    empty on a `release` event, and opts into debug signing only on `workflow_dispatch`
    dry runs. Enforce both guards in `frontend/test/tool/checks_test.dart`.

## 3. Backend and tooling hardening

- **Loopback default for `DEBUG_ADDR` (`backend/internal/platform/config/config.go`,
  `compose.yaml`).** Reject non-loopback `DEBUG_ADDR` values unconditionally unless
  `ALLOW_NON_LOOPBACK_DEBUG_ADDR=true` is set with an `http://` `PUBLIC_BASE_URL`
  (used by `backend-e2e` for container port forwarding). Never permit non-loopback
  `DEBUG_ADDR` under `https://`.
- **Atomic single-session deletion (`backend/internal/feature/auth/session.go`).**
  Run `DEL` and `ZREM` inside a Lua script (`deleteSessionScript`) so session deletion
  matches the multi-key atomicity rule using commands already in `valkey.acl`. Check
  the validity boolean returned by `hashToken` in `Create`.
- **Rate-limit documentation (`config.go`, `httpserver/middleware.go`).** State that
  `RATE_LIMIT_API` keys per user (or per address when signed out), matching the
  implementation, and regenerate `backend/.env.example`.
- **Probe HTTP client (`backend/internal/platform/httpserver/probe.go`,
  `cmd/api/main.go`, `cmd/web/main.go`, `internal/app/architecture_test.go`).**
  Extract `httpserver.NewProbeClient(timeout)` with explicit `Timeout`, `Transport`,
  and `CheckRedirect`; remove `cmd/api/main.go` and `cmd/web/main.go` from the
  architecture test allowlist in favor of `internal/platform/httpserver/probe.go`; and
  verify every approved `http.Client` literal sets `Timeout`, `Transport`, and
  `CheckRedirect` explicitly.
- **Disabled-user SQL check (`backend/internal/app/architecture_test.go`).** Match
  table references with a case-insensitive regex covering `FROM`, `JOIN`, `UPDATE`,
  and `DELETE FROM` (with optional `public.` schema prefix), backed by unit tests.
- **Fail-closed API breaking-change check (`api/Makefile`).** Exit non-zero when the
  requested `BASE` ref does not contain `api/openapi.yaml`.
- **API fuzzer token handling (`scripts/api-fuzz.sh`, `scripts/api-fuzz.toml`).**
  Pass the bearer token through a Schemathesis config file referencing
  `${API_FUZZ_TOKEN}` supplied via a `0600` temp `--env-file` (cleaned up on exit)
  instead of a CLI `-H` argument.

## 4. Frontend consistency and maintainability

- **Unified server URL policy (`frontend/lib/utils/server_url_policy.dart`,
  `app_config.dart`, `server_url.dart`).** Share disallowed-character checking and
  `isAllowedHttpServerHost` between `AppConfig.parse` and `parseServerUrl` (rejecting
  all `http://` in release builds and allowing `10.0.2.2` only on non-release Android
  builds). Allow `config/app_config.dart` to import `utils/` in
  `test/architecture_test.dart`.
- **Value equality (`AuthMethods`, `InvalidServerAddress`, `NoServerAnswers`,
  `ApiError`).** Mark domain models `@immutable` with `operator ==` and `hashCode`,
  including element-wise comparison of `ApiError.fields`, and extend
  `test/architecture_test.dart` to cover all parameterized classes in
  `lib/domain/models/`.
- **`http.Client` ownership (`frontend/lib/config/dependencies.dart`).** Give the
  `http.Client` its own `Provider<http.Client>` placed first in `MultiProvider` so it
  closes last on dispose, decoupling its lifetime from `Tracer`.
- **`SingleSignOn.results` error contract (`single_sign_on.dart`,
  `session_repository.dart`).** Document that `results` never emits stream errors and
  attach a defensive `onError` handler forwarding unexpected errors to
  `FlutterError.reportError`.
- **`deps_age.dart` parsing (`frontend/tool/deps_age.dart`).** Replace unchecked casts
  in `publisherOf` with pattern matching and catch `FormatException` alongside
  `IOException` in `main()`.

## 5. Documentation updates

- Document the `0644` local-dev mount trade-off in `deploy/AGENTS.md`.
- Mark the plaintext client secret comment in
  `deploy/compose/authelia/configuration.yml` as local dev only.
- Clarify `Command` doc comments (`frontend/lib/utils/command.dart`) regarding
  `Exception` versus `Error`.
- Distinguish read caps from accepted body sizes in `docs/deploying.md`.
- Reword `kube-linter` references in `deploy/AGENTS.md` and `scripts/k8s-check.sh` to
  note the exclusions in `deploy/k8s/.kube-linter.yaml`.
- Align `User.diagnostics` field names in `frontend/AGENTS.md` with the domain model
  (`isAvailable`, `isOptedIn`).
- Comment `--min-severity low` on the `zizmor` invocation in `Makefile`.

## 6. Automated regression gates and `AGENTS.md`

- **Backend (`backend/internal/app/architecture_test.go`):** Add
  `TestNoValkeyDoMultiInFeatures` (enforcing Lua atomicity in feature packages) and
  `TestAccountMutationsRevokeSessions` (plus `TestQueryMutatesSessionSecurity`), flagging
  queries mutating `disabled_at`, `role`, or `password_hash` and feature functions
  calling account security mutations without `RevokeAll` (with the transparent login
  rehash explicitly allowlisted).
- **Frontend (`frontend/test/architecture_test.dart`, `frontend/tool/`):** Replace
  remaining unchecked `jsonDecode(...) as` casts in `deps_age.dart`, `pseudo_l10n.dart`,
  and `check_l10n.dart` with pattern matching; enforce `onError:` on every
  `Stream.listen(` call in `lib/` and ban unchecked `jsonDecode(...) as` casts across
  `lib/` and `tool/`.
- **Repo policy and working-tree secret scanning (`scripts/repo-policy-check.sh`,
  `scripts/secrets-scan.sh`, `Makefile`):** Reject `Status:`/`Date:` headers in
  `docs/plans/*.md`; reject `Authorization` headers and `--pass`/`--password` flags in
  `scripts/*.sh`; add `scripts/secrets-scan.sh` so `make check-fast` scans non-ignored
  working-tree files with `gitleaks` and `make secrets-scan` scans both history and the
  working tree.
- **`AGENTS.md`:** Tighten the plan-immutability rule so earlier dated plans are never
  edited (even when uncommitted) unless explicitly named by the operator; add a
  dedicated `## Preventing regressions` section in root `AGENTS.md` cataloging the
  automated gates and the prose-only repeatable rules (doc/comment sync, shared
  validation helpers, disposal ownership, and third-party boundary source verification).

