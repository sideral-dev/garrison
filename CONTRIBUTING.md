# Contributing

Thanks for your interest in contributing to **garrison**. Both human and AI-assisted
contributions are welcome, provided every change is understood, reviewed, and verified
against the repository's quality gates.

## Getting Started

1. Read [docs/development.md](docs/development.md), [docs/engineering.md](docs/engineering.md),
   and [AGENTS.md](AGENTS.md) (plus the `AGENTS.md` inside any folder you modify).
2. Fork the repository and create a branch from `main`.
3. Check prerequisites and install pinned tools and git hooks:
   ```sh
   make doctor
   make setup
   ```
4. For new features, write a design plan in `docs/plans/NNNNN-<slug>.md` before
   writing code. Increment the highest five-digit ID by one. Past plans are immutable.
5. Run `make check-fast` as you work and `make check` before opening a pull request
   (plus `make e2e` for user-visible, web, sign-in, API contract, or `compose.yaml`
   changes).

## Commit Messages & Pull Request Titles

This repository uses **Squash & Merge** with
[Conventional Commits](https://www.conventionalcommits.org/). Both local commit subjects
(via the `lefthook` `commit-msg` hook) and pull request titles (via the `PR title` CI
check) are validated by `scripts/check-conventional-commit.sh`.

```text
<type>(<optional scope>)<!>: <description>
```

**Allowed types:** `feat`, `fix`, `docs`, `style`, `refactor`, `perf`, `test`, `build`,
`ci`, `chore`, `revert`

**Recommended scopes:** `api`, `backend`, `frontend`, `deploy`, `k8s`, `ci`, `deps`,
`docs`, `scripts`, `release`, or a feature area such as `auth` or `diagnostics`.

**Examples:**
- `feat(auth): add OIDC login`
- `fix(frontend): prevent duplicate sign-in tap`
- `docs: update local setup instructions`
- `feat(api)!: drop deprecated v1 endpoint` (append `!` for breaking changes and document
  migration steps in the PR description)

**Subject rules:**
- Use imperative, present tense ("add", not "added" or "adds").
- Use lowercase for types and scopes.
- Keep titles concise (aim for ~72 characters; enforced maximum is 100 characters).
- Do not end with a period or trailing whitespace.

## Pull Request Descriptions

Fill out [.github/pull_request_template.md](.github/pull_request_template.md), explain
**why** the change is needed, and list the exact verification commands you ran and their
results. Keep pull requests focused on a single logical change.
