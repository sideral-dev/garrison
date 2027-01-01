# garrison

Go API (`backend/`) and Flutter app for iOS, Android, web and desktop (`frontend/`).

## Folders

| Path | Holds |
|---|---|
| `api/` | `openapi.yaml`, the contract both apps are generated from, and its lint rules |
| `backend/` | Go API |
| `frontend/` | Flutter app |
| `deploy/` | Config for the local services in `compose.yaml` (`compose/`), Kubernetes example (`k8s/`) |
| `docs/` | Project documentation (`development.md`, `engineering.md`, `deploying.md`, `releasing.md`) and agreed plans (`plans/`) |
| `scripts/` | Helper scripts called by the Makefile |
| `tools.mk` | Pinned developer tools, installed into `.bin/`: Go tools, the Flutter SDK, Chrome for Testing |
| `.agents/skills/` | Step-by-step procedures: add-endpoint, add-migration, add-screen, add-component, debug-failure, use-modern-go |
| `frontend/.agents/skills/` | Official Flutter and Dart skills, and those of the app's packages |
| `.mcp.json` | Starts the Dart and Flutter MCP server from the pinned SDK |
| `.github/workflows/` | CI: the same `make` targets |

A folder with its own `AGENTS.md` has more rules. Read it before changing files there.

## Commands

| Command | Does |
|---|---|
| `make help` | Lists every root target |
| `make doctor` / `make setup` | Checks local prerequisites / installs pinned tools, dependencies and git hooks |
| `make check-fast` | Fast checks, no network; run after every step |
| `make check` | Every check that needs no running stack; must pass before a change is done |
| `make e2e` | Builds the release web app, then on a fresh stack whose API serves it (http://localhost:18080): the app in Chrome (JavaScript and WebAssembly), the release build, the API log, error report and goroutine leak checks |
| `make api-fuzz` | Fuzzes the API from its spec (Schemathesis); the API runs without the web build and without relay targets |
| `make load-test` | Load-tests the API with k6 at a constant arrival rate on a fresh stack; fails past the `LOAD_*` budgets, on an error in the API log or on a leaked goroutine |
| `make -C frontend perf-device` / `perf-desktop` | Start-up time and frame times of the app in profile mode on Android / Linux, against the budgets in `frontend/Makefile` |
| `make -C backend bench` / `bench-compare` | Runs the API benchmarks / compares them with `BASE` (default: the merge base with `origin/main`) and fails on one over 10% slower or allocating more |
| `make generate` | Regenerates code from the spec and the config struct |
| `make dev-backend` | Runs the API on the host against `make up` |
| `make dev-web` / `make dev-android` / `make dev-desktop` | Runs the app in Chrome / on Android / as a desktop app |
| `make trace ID=<trace id>` | Prints the spans and logs of one request |
| `make up` / `make down` | Starts / stops Postgres, Valkey, Authelia, Grafana, GlitchTip |
| `make reset` | Stops the services and deletes their data |
| `make logs SERVICE=<name>` | Prints recent service logs |
| `make image-scan` / `image-scan-web` | Builds the API / static web container image, scans it, writes its SBOM |
| `make k8s-check` / `make k8s-smoke` | Lints the Kubernetes example / deploys it to a throwaway kind cluster |

Local services (`make up`): Grafana http://localhost:3000 (traces, logs, metrics),
GlitchTip http://localhost:8010 (the app's uncaught errors, relayed by the API for people
who opted in; its password is in `deploy/compose/.generated/glitchtip-password`).

## Rules

- Keep `README.md` clean and concise (overview, quick start, and links to `docs/`). Put detailed guides, commands, deployment steps, and conventions in `docs/`, linked from `README.md`.
- Once a feature or request is agreed with the operator, write a new plan to
  `docs/plans/NNNNN-<slug>.md` before writing code. Use the next unused five-digit
  number after the highest existing plan, starting at 00001, with no gaps or duplicate IDs. Implement from it.
- Past plans are immutable: never edit, rename or delete any earlier numbered plan file in
  `docs/plans/` (whether committed or uncommitted) for a new feature, follow-up request
  or design change — write a new numbered plan file instead. Only edit the single new plan
  file created for the current task while that task is being drafted or implemented, or
  edit an earlier plan when the operator explicitly names that specific file.
  `scripts/repo-policy-check.sh` enforces committed-plan immutability and forbids
  `Status:`/`Date:` headers in `make check-fast`, `make check`, pre-commit and CI.
- A plan describes the design, not its history. While drafting or implementing a new
  plan, keep it reading cleanly as the agreed design — no progress logs, dated entries,
  test results or "the operator asked"; those belong in commits and pull requests.
- The OpenAPI spec changes first; then regenerate; never edit generated code.
- `make check` must pass before a change is done. The git hooks run `check-fast` on
  commit for the paths a commit touches, validate commit messages against Conventional
  Commits (`commit-msg`), and run `make check` on push; never skip them
  (`--no-verify`, `LEFTHOOK=0`).
- A bug fix starts with a failing test that reproduces it.
- Every error is handled, in both languages: returned or shown as a value where it is
  expected, caught by a net and reported where it is not. None is dropped. The how is in
  `backend/AGENTS.md` ("Rules") and `frontend/AGENTS.md` ("Errors").
- Container images: fully qualified name, pinned by tag and digest. Never `latest`.
- Valkey, not Redis.
- No secrets in the repo. Local ones are generated by `make certs` into a git-ignored folder.
  Fixed loopback credentials in `backend/dev.env`, `backend/db/bootstrap/`, `compose.yaml`,
  and `deploy/compose/authelia/` are non-secret local development fixtures.
- No address of a server is compiled into a release build of the app: the web app talks
  to the origin it was loaded from, the others ask the person.
- The app's traces and error reports reach the collector and GlitchTip only through the
  API (`/v1/diagnostics/...`), and only for people who opted in. The relays add nothing
  about the person and log no body.
- No personal data in logs, telemetry or error reports. No user input in the text of an
  error or exception: it travels to logs and to the crash reporting server. RFC 9457
  `Problem.instance` echoes the bounded request path to the caller only and is never
  logged or reported.
- Traced API error responses carry a trace ID (`Trace-Id` header, and `traceId` in the
  body when tracing is active). Probes (`/healthz`, `/readyz`) and static files served
  from `WEB_DIR` are untraced. Debug a failure with `make trace ID=<trace id>` before
  guessing.

## Commits and pull requests

- Pull requests are **Squash & Merge** only, using the PR title and description. Both
  local commit subjects (`lefthook.yml` `commit-msg`) and PR titles
  (`.github/workflows/pr-title.yml`) must follow
  [Conventional Commits](https://www.conventionalcommits.org/), enforced by
  `scripts/check-conventional-commit.sh`:
  - Format: `<type>(<optional scope>)<!>: <description>`
  - Allowed types: `feat`, `fix`, `docs`, `style`, `refactor`, `perf`, `test`, `build`,
    `ci`, `chore`, `revert`
  - Recommended lowercase scopes: `api`, `backend`, `frontend`, `deploy`, `k8s`, `ci`,
    `deps`, `docs`, `scripts`, `release`, or feature names (`auth`, `diagnostics`, etc.)
  - Breaking changes: append `!` before `:` (e.g. `feat(api)!: remove v1 endpoint`) and
    describe migration steps in the PR description.
  - Use imperative, present tense; aim for ~72 characters (enforced max 100); no trailing
    period or trailing whitespace.
- Fill out `.github/pull_request_template.md`, explain **why** the change is needed, and
  list the exact commands run and their results. Keep PRs focused on one logical change.

## Versions

- Latest stable, pinned exactly, at least 7 days old. `make check` enforces the age
  (`deps-age` in `backend/` and `frontend/`): for every Go module in `go.mod`, every Go
  tool in `tools.mk` and every package in `pubspec.lock`, transitive ones included.
- No waiting period for what the Go, Dart, Flutter and Google teams release, since it
  goes through a release process of their own:
  - the Flutter SDK (and the Dart SDK inside it), the Go toolchain, Chrome for Testing;
  - pub.dev packages whose verified publisher is `dart.dev`, `tools.dart.dev`,
    `flutter.dev` or `google.dev`;
  - Go modules under `golang.org/x/`, `google.golang.org/`, `github.com/golang/` or
    `github.com/google/`.

  Everything else waits. The two lists are in `frontend/tool/deps_age.dart` and
  `scripts/go-team-modules.sh`; adding to either needs operator approval.
- Go modules: `scripts/latest-go-module.sh <module>` prints the newest version that is
  old enough. Dart packages: `make -C frontend add PACKAGE=<name>[:<version>]`.
- When `deps-age` fails, pin the previous version or wait. When a security fix is
  younger than 7 days, stop and ask the operator.
- A downloaded binary is pinned by SHA-256 (`scripts/install-binary.sh`), Go tools
  installed via `go install` in `tools.mk` are verified through `sum.golang.org` (with
  `GONOSUMDB=` and `GOPRIVATE=` cleared), the Flutter SDK by commit, the web app's
  fallback fonts by SHA-256 (`frontend/web_fonts.lock`), the Gradle distribution and every
  artifact Gradle downloads for the Android build by SHA-256 (`frontend/android/gradle/`).
  GitHub Actions are pinned by commit SHA. CI runners install distro-signed `apt-get`
  packages for Linux desktop builds and set
  `kernel.apparmor_restrict_unprivileged_userns=0` so Chrome's sandbox runs.
- A package or module from a publisher the repo does not use yet needs operator
  approval. Prefer the standard library, then the language's own team.
- Renovate opens the update pull requests (`renovate.json`). Its pull request says what
  must change by hand with it: the Flutter commit, the SDK constraint, the font lock and
  the Gradle checksums with a Flutter update; the checksums with Chrome, squawk,
  kubescape, Gradle and the Android Gradle plugin.
- Renovate cannot see who published a pub.dev package, so `renovate.json` names the
  app's direct dependencies that do not wait. `deps-age` prints the list when it is out
  of date: after adding or removing a Dart package, copy it there.

## Network

The app, the API and every tool the repo runs contact nothing on their own account: no
usage statistics, no update checks, no vendor crash reports.

- The app talks to its server only: the origin it was loaded from on the web, the
  server the person chose elsewhere. Its traces and error reports go through that
  server, and only after the signed-in person opted in (`frontend/AGENTS.md`).
- The API talks to Postgres, Valkey, the OIDC issuer, and the collector and error
  tracker its settings name. An empty setting means no connection.
- The switches that keep the tools quiet, and where they are set:

  | Tool | Switch | Where |
  |---|---|---|
  | `flutter`, `dart`, pub, the skills CLI, the Dart MCP server | `FLUTTER_SUPPRESS_ANALYTICS`, `DASH__SUPPRESS_ANALYTICS` (each tool reads only its own) | `tools.mk`, CI, `.mcp.json`, `scripts/install-flutter.sh` |
  | `dart` typed by hand, the IDE's analysis server | `reporting=0` in the user's Dart settings | `make setup`; `make doctor` checks it |
  | Go tools | `go telemetry off` | `make setup`, `backend/Dockerfile`; `make doctor` checks it |
  | dart_code_linter (asks pub.dev for updates, no switch) | Run through `frontend/tool/lint_metrics.dart`, which refuses its requests | `frontend/Makefile` |
  | Trivy | `TRIVY_DISABLE_TELEMETRY`, `TRIVY_SKIP_VERSION_CHECK` | `backend/Makefile`, `scripts/k8s-check.sh` |
  | kubescape | `KS_SKIP_UPDATE_CHECK` | `scripts/k8s-check.sh` |
  | vacuum, zizmor | `--no-update-check`, `--offline` | `api/Makefile`, `Makefile` |
  | k6 | `K6_NO_USAGE_REPORT`, `K6_AUTO_EXTENSION_RESOLUTION=false` | `scripts/load-test.sh` |
  | Chrome in tests and `dev-web` | `--disable-component-update`, `--disable-features=...`, `--no-web-resources-cdn` | `frontend/tool/e2e_web.sh`, `frontend/tool/web_smoke.dart`, `frontend/Makefile` |
  | Grafana, Loki, Tempo, Pyroscope, Authelia | `GF_*`, `*_EXTRA_ARGS`, `ntp.disable_startup_check` | `compose.yaml`, `deploy/compose/authelia/` |

- What remains is a tool doing its job: downloads of pinned versions (the Go proxy,
  pub.dev, Maven, GitHub releases, container registries, Google's font server), the
  release-age questions, Kubernetes schemas (kubeconform), and vulnerability lookups
  (govulncheck, Trivy's database, and osv-scanner, which sends the names and versions in
  `pubspec.lock` to api.osv.dev).
- Before adding a tool, a package, a service or a GitHub Action, read its source or
  documentation for usage reporting, update checks and anything it fetches at run time.
  Turn it off in the same change and add the switch to the table. Something that
  reports with no way to stop it needs operator approval.

## Gates

`make check` and CI are the definition of correct. Work with them, not around them.

- Run `make check-fast` after each step, `make check` before calling a change done, and
  `make e2e` when the change is something a user can see, touches the web build, sign-in,
  the API contract, or anything under `compose.yaml`.
- A failed `make api-fuzz` run is replayed with
  `API_FUZZ_SEED=<seed from api-fuzz.log> make api-fuzz`.
- Read the first failure. Every gate prints what failed and how to fix it; the skill
  `debug-failure` lists where each kind of evidence is.
- Fix the code, never the gate. Each of these needs operator approval, asked for with
  the reason and what was tried: a lower coverage floor, a higher size or performance budget, a rule
  removed or relaxed in a linter config, a `nolint` or `ignore` on more than the one line
  that needs it, a skipped or deleted test, a new entry in a scanner's exception file, a
  new origin in the web Content-Security-Policy, a dependency exempted from a rule.
- A rule a tool can check gets a check. When you add a rule to an `AGENTS.md`, add the
  lint rule, architecture test or script that enforces it, and prove it fires by breaking
  the rule once. Leave to prose only what no tool can see.
- A test must be able to fail. See a new test fail without the change it covers, then
  pass with it. An assertion-free test, or one that would pass with the code deleted, is
  not a test.
- A comment or document that says the code handles a case ("works without a keyring",
  "when storage is blocked") is a claim. It needs a test that produces the case.
- Before relying on what a library does at a boundary (what it throws, what it sends,
  what it loads at run time or downloads at build time), read its source in the module
  or package cache. Documentation leaves these out.
- Speed is checked like correctness (`docs/plans/00004-performance-baseline.md`).
  After implementing a feature, or changing code every request runs through, run
  `make -C backend bench-compare` and `make load-test`, on a machine doing nothing else,
  and state the result in your report. After a change to the app's start-up, navigation
  or a list, run `make -C frontend perf-device` or `perf-desktop` and state the numbers. A regression is fixed, or
  explained to the operator before the change is called done. A new endpoint gets a
  load-test scenario when people call it often and a benchmark when it adds work to
  every request. Raising a `LOAD_*` budget, a size or start-up budget or
  `BENCH_MAX_REGRESSION` needs operator approval.
- Test where the code runs. A change to platform code or to a package with native or
  browser parts is run on that platform: `make e2e` for the web (both compilers),
  `make -C frontend e2e-device` for Android, `e2e-desktop` for Linux. Say in your report
  what you could not run; macOS, iOS and Windows are built nowhere yet.
- CI runs more than `make check`: `make e2e`, `make api-fuzz`, `make load-test`,
  `make image-scan`, `make k8s-smoke`, an Android build, and on pull requests a
  breaking-change check of the API and the benchmark comparison (allocations gate, times
  are printed); also a scan of the git history for secrets. Run the ones your change touches
  before pushing.

## Preventing regressions

Whenever a bug fix, audit, or review uncovers a **repeatable** mistake (anything a new
endpoint, SQL query, screen, model, or script could repeat), add an **automated check**
(lint rule, architecture test, or `scripts/repo-policy-check.sh` rule) and prove it
fires once. Only when no tool can reliably check the rule, add concise prose here or in
the relevant folder's `AGENTS.md`.

**Automated checks (enforced in `make check-fast`, `make check`, and CI):**

- **Backend (`backend/tools/architecture`, `backend/internal/app/architecture_test.go`, `backend/internal/platform/config/config_test.go`):**
  Valkey ACL parity (`probe` user, no wildcards, no `+scan`/`+mget`), Postgres bootstrap
  SQL parity (`roles.sql` vs `deploy/k8s/postgres/configmap.yaml`), typed HTTP client construction checks
  (`garrisonhttp`), shared TLS 1.3 + post-quantum `X25519MLKEM768` client policy
  via `internal/platform/tlsconfig` (no raw `tls.Config` literals, `CurvePreferences`
  overrides, or `tlsmlkem=0` flags, checked by `garrisontls` and `TestTLSConfigUsesSharedPolicy`), `disabled_at IS NULL`
  in SQL queries touching `users` (`FROM`, `JOIN`, `UPDATE`, `DELETE FROM`), no `DoMulti`
  in feature packages (Lua atomicity),
  account security mutations (`disabled_at`, `role`, `password_hash`) requiring
  `Sessions.RevokeAll` (including `internal/feature/user/`), `pgErr.ConstraintName` on
  `23505`, no manual `make(chan error)`, no underscore import aliases, OS socket deadlines
  using `clock.System{}`, and no `secret.Value` keys in `deploy/k8s/backend/configmap.yaml`
  (`TestNoSecretsInKubernetesConfigMap`).
- **Frontend (`frontend/test/architecture_test.dart`, `frontend/test/tool/checks_test.dart`):**
  layering and package confinement, no raw `.queryParameters` reads in `lib/`, every
  `Stream.listen(` specifying `onError:`, no unchecked `jsonDecode(...) as` casts in
  `lib/` or `tool/`, `@immutable` + `==`/`hashCode` on parameterized domain models,
  `@useResult` on `Result` methods, `_disposed` guards on async `ChangeNotifier`s,
  confinement of `dart:io` `HttpClient`/`IOClient`/`SecurityContext`/`http.Client` to
  `http_client_io.dart` (enforcing TLS 1.3 + `X25519MLKEM768`),
  Android release signing opt-in guard (`release.yml` + `build.gradle.kts`), and
  platform manifest/CSP/pin checks.
- **Repository (`scripts/repo-policy-check.sh`, `scripts/secrets-scan.sh`):** individual
  `.generated/` file mounts, `ca.key` mode `0600` (script and live file), pinned GitHub
  raw URLs, sequential five-digit plan IDs and no `Status:`/`Date:` headers (case-insensitive, including
  Markdown heading/bold/list markers), committed-plan immutability (including
  `GITHUB_EVENT_BEFORE` and `HEAD~1` in CI), no secret-bearing CLI flags (`Authorization`
  headers, `--pass`/`--password`, `-u user:pass`) in `scripts/*.sh` or `--pass`/`--password`
  in `compose.yaml`, `scripts/ci-changes-test.sh` fail-open CI path-filtering unit tests,
  `scripts/check-conventional-commit-test.sh` Conventional Commits validator unit tests
  (shared by `lefthook.yml` `commit-msg` and `.github/workflows/pr-title.yml`),
  and working-tree + history `gitleaks` scanning (`make check-fast`
  scans the working tree; `make check` and CI scan history and working tree).

**Prose-only rules (not reliably tool-checkable):**

- **Doc and comment sync:** update `doc:` tags (and regenerate `.env.example`), doc
  comments, `docs/`, and `AGENTS.md` in the same change whenever behavior, limits,
  rate-limit keys, error handling, or field names change.
- **Single source of truth for validation:** share cross-boundary validation (for
  example build-time config and runtime input) through one helper in `lib/utils/`
  rather than duplicating policy logic.
- **Resource disposal ownership:** attach `dispose:`/`Close` to the provider or owner
  that creates and owns the resource (never to an unrelated provider), ordered so
  shared transports/clients close last.
- **Library boundary verification:** read third-party source in the module or package
  cache before relying on edge-case behavior at untrusted boundaries (for example
  `go_router` reading query parameters internally).

## Done means

Spec updated and code regenerated; tests added (unit, integration, and e2e when a user
can see the change), each seen failing first; every changed Go file checked against
`make -C backend modern-go`, each guideline applied or skipped for a stated reason (skill
`use-modern-go`); Dart written as `frontend/AGENTS.md` and the official skills say;
`make check` green, and `make e2e` when the change calls for it; the new plan for this
change (never an earlier plan), the `AGENTS.md` files and the skills updated to match;
a report that says what was verified, where, and what was not.
