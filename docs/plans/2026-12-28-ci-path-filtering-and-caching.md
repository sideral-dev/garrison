# CI Path Filtering, Single Gate Job, and Dependency Caching

Reduce redundant GitHub Actions work on pull requests without weakening any merge gate or
risking skipped checks on cross-boundary changes.

## Design

### 1. Fail-open path classifier (`scripts/ci-changes.sh`)
- On `pull_request` events, a lightweight `changes` job runs `scripts/ci-changes.sh`
  against `git -c core.quotepath=false diff --no-renames --name-only origin/$BASE_REF...HEAD`
  (reporting both old and new paths on renames/moves) and emits boolean outputs for
  each heavy job (`api`, `backend`, `frontend`, `android`, `e2e`, `load`, `bench`,
  `kubernetes`, `image`).
- On `push` to `main`, weekly `schedule`, and `workflow_dispatch`, the `changes` job
  outputs `true` for every job so `main` and scheduled scans always run every
  non-PR-only job (`bench` runs only on `pull_request` because it compares against a
  target branch).
- **Fail-open default:** any unrecognized file, shared build file (`Makefile`, `tools.mk`,
  `.dockerignore`, `.github/workflows/ci.yml`), shared install script, or empty diff sets
  all 9 heavy jobs to `true`. Only explicitly known, scoped paths may leave unrelated
  jobs `false`.
- **Cross-boundary dependencies encoded explicitly:**
  - `api/openapi.yaml`, `backend/go.mod`, `backend/go.sum` → all 9 heavy jobs.
  - Other `api/*` (ruleset, fixtures, `api/Makefile`) → `api`.
  - `backend/loadtest/*` → `load`.
  - Other `backend/*` → `backend`, `frontend` (`frontend/Dockerfile` builds
    `backend/cmd/web`), `e2e`, `load`, `bench`, `kubernetes` (`k8s-smoke` deploys API and
    web containers), `image`.
  - `frontend/.agents/*`, `frontend/.config/*`, `frontend/ios/*`, `frontend/macos/*`,
    `frontend/windows/*` → `frontend`.
  - `frontend/android/*` → `frontend`, `android`.
  - `frontend/linux/*` → `frontend`, `e2e`.
  - Other `frontend/*` → `frontend`, `android`, `e2e`, `kubernetes` (`k8s-smoke` deploys web).
  - `.agents/*` → `frontend` (`skills_lint_test.dart` validates `/.agents/skills`).
  - `deploy/k8s/*` → `kubernetes`, `backend` (`architecture_test.go` and `config_test.go`
    enforce Kubernetes manifest parity).
  - `compose.yaml` and `deploy/compose/*` → `backend` (`architecture_test.go` checks
    Valkey ACL parity), `e2e`, `load`.
  - `renovate.json` → `backend` (`scripts/go-deps-age.sh` checks Go team prefixes) and
    `frontend` (`deps_age.dart` validates the no-wait pub package list).
  - `.github/workflows/release.yml` → `frontend` (`checks_test.dart` verifies the Android
    release signing guard).
  - `scripts/k8s-check.sh`, `scripts/k8s-smoke.sh` → `kubernetes`, `backend` (Valkey ACL
    parity check reads `scripts/k8s-smoke.sh`).
  - `scripts/bench.sh` → `bench`; `scripts/load-test.sh` → `load`; `scripts/api-fuzz*`,
    `scripts/e2e-*` → `e2e`; `scripts/api-leak-check.sh`, `scripts/dev-certs.sh` → `e2e`,
    `load`; `scripts/go-deps-age.sh`, `scripts/go-team-modules.sh` → `backend`.
  - Docs and editor/repo metadata (`README.md`, `AGENTS.md`, `api/AGENTS.md`,
    `backend/AGENTS.md`, `frontend/AGENTS.md`, `deploy/AGENTS.md`, `docs/*`,
    `backend/.agents/*`, `.editorconfig`, `.gitattributes`, `.gitignore`, `.mcp.json`,
    `lefthook.yml`, `.github/workflows/mutation.yml`, `.github/actionlint.yaml`,
    `scripts/repo-policy-check.sh`, `scripts/secrets-scan.sh`, `scripts/doctor.sh`,
    `scripts/latest-go-module.sh`, `scripts/trace.sh`) → only the mandatory `security`
    (`Secrets and workflows`) and `ci` gate jobs run.
- **Automated self-test (`scripts/ci-changes-test.sh`):** tests every path category,
  multi-file unioning, cross-boundary triggers, fail-open behavior on unknown files, and
  bidirectional drift checks against `.github/workflows/ci.yml` (every job must be listed
  in `ci.needs`, emitted and referenced `needs.changes.outputs.<key>` keys must match in
  both directions, and each job must reference its own matching output key); invoked from
  `scripts/repo-policy-check.sh` so `make check-fast`, `make check`, `pre-commit`, and CI
  always verify the classifier.
- **Maintenance rule for future changes:** whenever a test or build gains a new
  cross-directory file dependency (for example a backend test reading a file under
  `frontend/`), update `scripts/ci-changes.sh` and `scripts/ci-changes-test.sh` in the
  same change.

### 2. Mandatory jobs and single `CI` gate
- `security` (`Secrets and workflows`) runs unconditionally on every PR and push.
- Jobs with upstream dependencies (`e2e` depending on `backend` + `frontend`, `load`
  depending on `backend`) use `always() && !cancelled()` with explicit checks that every
  needed job is `success` or `skipped` so skipping an unaffected upstream job never
  blocks a triggered downstream job, while an upstream failure still short-circuits.
- A final `ci` (`CI`) aggregator job (`if: always()`, `permissions: {}`) depends on
  `changes`, `security`, and all 9 conditional jobs. It fails if `changes` or `security`
  is not `success`, or if any job's result is neither `success` nor `skipped`.
- Branch rulesets on `main` require the single `CI` check instead of 10 individual checks,
  allowing skipped jobs on scoped PRs while enforcing every triggered check.

### 3. GitHub Actions caching (`ci.yml` only)
- Use SHA-pinned `actions/cache` (`v6.1.0`) in read-only `ci.yml` jobs only — never in
  `release.yml`, keeping published release builds and provenance attestations cache-free.
- Cache:
  - Per-job pinned `.bin/` tools keyed strictly on `tools.mk` and `backend/go.mod`.
  - Per-target Flutter SDK, `~/.pub-cache`, and `frontend/web/fallback-fonts` (still
    SHA-256 verified against `web_fonts.lock`) keyed on `tools.mk`,
    `frontend/pubspec.lock`, and `frontend/web_fonts.lock`.
  - Gradle wrapper and dependency caches in `Android build` (still SHA-256 verified
    against `frontend/android/gradle/verification-metadata.xml`).
  - Chrome for Testing in `End-to-end and API fuzzing` keyed strictly on `tools.mk`.

### 4. Documentation updates
- Update `docs/releasing.md` to reflect:
  - Leaving **Require branches to be up to date before merging** unchecked on
    `Protect main` to avoid redundant sequential CI reruns across unrelated PRs.
  - Requiring the single `CI` gate check on `Protect main` (with a note explaining that
    `CI` enforces all triggered checks and always runs the full suite on `main`).
