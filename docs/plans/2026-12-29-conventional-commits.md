# Conventional Commits and Pull Request Standards

Enforce [Conventional Commits](https://www.conventionalcommits.org/) for both local
commits and pull request titles, align Renovate and GitHub merge settings with a
squash-only workflow, and provide repo-specific contribution and pull request guidance.
Existing git history is not rewritten; standards apply going forward.

## Design

### 1. Shared validator (`scripts/check-conventional-commit.sh`)
- Zero-dependency POSIX `sh` script shared by both the local `lefthook` `commit-msg` hook
  and the CI PR-title workflow.
- Two explicit modes:
  - `--title <subject>`: validates a single pull request title string (rejects empty,
    multi-line, or `fixup!`/`squash!`/`amend!` prefixes).
  - `--file <path>`: reads a commit message file, strips git `#` comment lines and
    everything below the git scissors line (`# ------------------------ >8 ------------------------`),
    and validates the subject line. Allows git-generated `fixup! `, `squash! `, and
    `amend! ` prefixes locally so interactive rebase workflows keep working.
- Subject validation rules:
  - Format: `<type>(<optional scope>)<!>: <description>`
  - Allowed types: `feat`, `fix`, `docs`, `style`, `refactor`, `perf`, `test`, `build`,
    `ci`, `chore`, `revert`.
  - Optional scope: lowercase `[a-z0-9._,/-]+` inside parentheses (recommended repo
    scopes documented in `AGENTS.md` and `CONTRIBUTING.md`; not a rigid allowlist so
    cross-cutting or new feature scopes are never blocked).
  - Optional breaking-change marker `!` immediately before `:`.
  - Exactly one ASCII space after `:`, followed by a non-whitespace character.
  - No trailing whitespace and no trailing period (`.`).
  - Maximum length: 100 characters (accommodating Renovate's long Go module and container
    digest titles without special-case exemptions while docs recommend keeping human
    titles concise at ~72 characters).
- On failure, prints clear remediation guidance to stderr without echoing untrusted input
  inside GitHub Actions workflow commands (`::error::`).

### 2. Automated self-test (`scripts/check-conventional-commit-test.sh`)
- POSIX `sh` unit test suite verifying:
  - Valid subjects across all allowed types, optional scopes (including multi-part scopes
    and Renovate `chore(deps):` titles), `!` breaking changes, exact 100-character
    boundary, and `--file` mode with commit bodies, leading `#` comments, scissors diffs,
    and local `fixup!`/`squash!`/`amend!` commits.
  - Invalid subjects: unknown type, uppercase type or scope, empty `()`, missing space or
    double space after `:`, empty description, trailing whitespace, trailing period,
    101-character subject, multi-line `--title`, and `fixup!`/`squash!`/`amend!` rejected
    in `--title` mode.
- Invoked from `scripts/repo-policy-check.sh` so `make check-fast`, `make check`,
  `pre-commit`, and CI always verify the validator.

### 3. Local git hook (`lefthook.yml`)
- Add a `commit-msg` hook running `scripts/check-conventional-commit.sh --file {1}`.
- Installed alongside `pre-commit` and `pre-push` by `make setup` (`.bin/lefthook install`).

### 4. GitHub Actions workflow (`.github/workflows/pr-title.yml`)
- Dedicated lightweight workflow separate from `.github/workflows/ci.yml` so editing a PR
  title re-validates in seconds without re-triggering the full CI pipeline.
- Triggers on `pull_request` types `[opened, edited, synchronize, reopened, ready_for_review]`.
- Top-level `permissions: {}`, `concurrency` (`group: pr-title-${{ github.ref }}`,
  `cancel-in-progress: true`), `runs-on: ubuntu-26.04`, `timeout-minutes: 5`, job
  `name: PR title`, skipped on draft PRs (`if: "!github.event.pull_request.draft"`).
- Checks out the repository with SHA-pinned `actions/checkout` (`persist-credentials: false`,
  job `permissions: { contents: read }`) and invokes
  `scripts/check-conventional-commit.sh --title "$PR_TITLE"`.
- Never uses `pull_request_target` or `workflow_run`; passes `make workflows-lint`
  (`actionlint` and `zizmor`).

### 5. CI path classifier (`scripts/ci-changes.sh` and `scripts/ci-changes-test.sh`)
- Classify `CONTRIBUTING.md`, `.github/pull_request_template.md`,
  `.github/workflows/pr-title.yml`, `scripts/check-conventional-commit.sh`, and
  `scripts/check-conventional-commit-test.sh` under the docs/repo-metadata bucket so PRs
  touching only those files run the mandatory `security` (`Secrets and workflows`, which
  executes `repo-policy-check.sh` and `workflows-lint`) and `CI` gate jobs without
  triggering unrelated heavy jobs.
- Add unit tests in `scripts/ci-changes-test.sh` for the newly classified paths.

### 6. Renovate alignment (`renovate.json`)
- Replace `":semanticCommitsDisabled"` with `":semanticCommits"` and
  `":semanticCommitTypeAll(chore)"` so every Renovate PR uses `chore(deps): ...`
  consistently (including auto-merging `ghcr.io/sideral-dev/garrison/**` digest updates),
  keeping `feat:` and `fix:` reserved for product changes.

### 7. Templates and documentation
- `.github/pull_request_template.md`: repo-specific summary, related issue, verification
  checklist mapped to garrison's real gates (`make check`, `make generate`, `docs/plans/`,
  and conditional `make e2e` / `api-fuzz` / `load-test` / `bench-compare` / `k8s-smoke`),
  and breaking changes / notes.
- `CONTRIBUTING.md` (linked from `README.md`): concise contributor guide covering
  Squash & Merge + Conventional Commits, recommended scopes, local setup (`make doctor`,
  `make setup`), quality gates (`make check-fast`, `make check`), and links to
  `docs/development.md`, `docs/engineering.md`, and `AGENTS.md`.
- `AGENTS.md` and `docs/engineering.md`: document Conventional Commits rules, recommended
  scopes, PR description expectations, the `commit-msg` hook, and
  `scripts/check-conventional-commit-test.sh` under automated checks / git hygiene.
- `docs/releasing.md`:
  - Section 2 (Pull requests): configure Squash & Merge only (uncheck **Allow rebase
    merging**, keep **Default commit message** set to **Pull request title and
    description**).
  - Section 6 (`Protect main` ruleset): require both `CI` and `PR title` status checks
    (noting `PR title` appears in GitHub's check picker after the first PR runs).
  - Reviewing untrusted pull requests: document `.github/workflows/pr-title.yml`
    alongside `.github/workflows/ci.yml` as the only workflows running on `pull_request`.
