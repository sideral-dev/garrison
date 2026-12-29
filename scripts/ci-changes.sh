#!/bin/sh
# Classifies changed repository paths into which GitHub Actions CI jobs must run.
#
# Fail-open by design: any unrecognized path, shared build file (Makefile, tools.mk,
# .dockerignore, .github/workflows/ci.yml), shared install script, or empty diff turns
# EVERY job on. Only explicitly scoped paths may leave unrelated jobs off.
#
# Usage:
#   scripts/ci-changes.sh --all                     # turn every job on (push/schedule)
#   scripts/ci-changes.sh --stdin                   # read repo-relative paths from stdin
#   scripts/ci-changes.sh <base-ref> [head-ref]     # read `git diff --name-only <base>...<head>`
#
# Prints `key=true|false` lines suitable for writing directly to $GITHUB_OUTPUT.
set -eu

api=false
backend=false
frontend=false
android=false
e2e=false
load=false
bench=false
kubernetes=false
image=false

enable_all() {
  api=true
  backend=true
  frontend=true
  android=true
  e2e=true
  load=true
  bench=true
  kubernetes=true
  image=true
}

print_outputs() {
  printf 'api=%s\n' "$api"
  printf 'backend=%s\n' "$backend"
  printf 'frontend=%s\n' "$frontend"
  printf 'android=%s\n' "$android"
  printf 'e2e=%s\n' "$e2e"
  printf 'load=%s\n' "$load"
  printf 'bench=%s\n' "$bench"
  printf 'kubernetes=%s\n' "$kubernetes"
  printf 'image=%s\n' "$image"
}

classify_path() {
  case "$1" in
    # Docs and editor/repo metadata: only mandatory `security` and `ci` gate jobs run.
    README.md | CONTRIBUTING.md | AGENTS.md | api/AGENTS.md | backend/AGENTS.md | \
      frontend/AGENTS.md | deploy/AGENTS.md | docs/* | backend/.agents/* | \
      .editorconfig | .gitattributes | .gitignore | .mcp.json | lefthook.yml | \
      .github/pull_request_template.md | .github/workflows/mutation.yml | \
      .github/workflows/pr-title.yml | .github/actionlint.yaml | \
      scripts/repo-policy-check.sh | scripts/secrets-scan.sh | \
      scripts/check-conventional-commit.sh | scripts/check-conventional-commit-test.sh | \
      scripts/doctor.sh | scripts/latest-go-module.sh | scripts/trace.sh)
      ;;

    # OpenAPI spec and Go module/toolchain files affect every job.
    api/openapi.yaml | backend/go.mod | backend/go.sum)
      enable_all
      ;;

    # Other API files (ruleset, lint fixtures, api/Makefile).
    api/*)
      api=true
      ;;

    # Load-test scripts only.
    backend/loadtest/*)
      load=true
      ;;

    # Backend Go code, migrations, Dockerfile: also affects frontend web image
    # (frontend/Dockerfile builds backend/cmd/web) and k8s-smoke (deploys API + web).
    backend/*)
      backend=true
      frontend=true
      e2e=true
      load=true
      bench=true
      kubernetes=true
      image=true
      ;;

    # Frontend agent skills and platform-only directories that do not affect web or
    # other CI build targets (still verified by frontend unit/policy tests).
    frontend/.agents/* | frontend/.config/* | \
      frontend/ios/* | frontend/macos/* | frontend/windows/*)
      frontend=true
      ;;
    frontend/android/*)
      frontend=true
      android=true
      ;;
    frontend/linux/*)
      frontend=true
      e2e=true
      ;;

    # Shared frontend Flutter code, web assets, Dockerfile, tools, and tests: also
    # built for Android, tested in e2e, and deployed by k8s-smoke.
    frontend/*)
      frontend=true
      android=true
      e2e=true
      kubernetes=true
      ;;

    # Repo-level agent skills are validated by frontend/test/skills_lint_test.dart.
    .agents/*)
      frontend=true
      ;;

    # Kubernetes manifests: backend architecture/config tests verify parity with them.
    deploy/k8s/*)
      kubernetes=true
      backend=true
      ;;

    # Local Compose stack: backend architecture tests verify Valkey ACL parity;
    # e2e and load tests run against this stack.
    compose.yaml | deploy/compose/*)
      backend=true
      e2e=true
      load=true
      ;;

    # Renovate config: both backend (scripts/go-deps-age.sh) and frontend
    # (frontend/tool/deps_age.dart) validate their no-wait lists against renovate.json.
    renovate.json)
      backend=true
      frontend=true
      ;;

    # Release workflow: frontend/test/tool/checks_test.dart guards its Android signing check.
    .github/workflows/release.yml)
      frontend=true
      ;;

    # Scoped helper scripts.
    scripts/k8s-check.sh | scripts/k8s-smoke.sh)
      kubernetes=true
      backend=true
      ;;
    scripts/bench.sh)
      bench=true
      ;;
    scripts/load-test.sh)
      load=true
      ;;
    scripts/api-fuzz* | scripts/e2e-*)
      e2e=true
      ;;
    scripts/api-leak-check.sh | scripts/dev-certs.sh)
      e2e=true
      load=true
      ;;
    scripts/go-deps-age.sh | scripts/go-team-modules.sh)
      backend=true
      ;;

    # Fail-open default: shared build/tooling files (Makefile, tools.mk, .dockerignore,
    # .github/workflows/ci.yml, scripts/install-*.sh, scripts/ci-changes*.sh, etc.) or
    # any newly added top-level path run every job.
    *)
      enable_all
      ;;
  esac
}

mode="${1:?usage: ci-changes.sh --all | --stdin | <base-ref> [head-ref]}"
if [ "$mode" = "--all" ]; then
  enable_all
  print_outputs
  exit 0
fi

count=0
if [ "$mode" = "--stdin" ]; then
  while IFS= read -r path; do
    [ -n "$path" ] || continue
    count=$((count + 1))
    classify_path "$path"
  done
else
  head_ref="${2:-HEAD}"
  # Fail loudly if the git refs cannot be diffed rather than silently skipping checks.
  # --no-renames reports both old and new paths on a move/rename (so moving code into
  # docs/ still triggers the code checks); core.quotepath=false preserves raw UTF-8 paths.
  changed="$(git -c core.quotepath=false diff --no-renames --name-only "$mode...$head_ref")"
  if [ -n "$changed" ]; then
    while IFS= read -r path; do
      [ -n "$path" ] || continue
      count=$((count + 1))
      classify_path "$path"
    done <<EOF
$changed
EOF
  fi
fi

# Empty diff (for example an empty commit): fail open so nothing is silently skipped.
if [ "$count" -eq 0 ]; then
  enable_all
fi

print_outputs
