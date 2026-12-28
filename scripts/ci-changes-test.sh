#!/bin/sh
# Unit tests for scripts/ci-changes.sh.
# Verifies scoped path filtering, cross-boundary dependencies, multi-file unions, and
# fail-open defaults on unknown/shared paths.
set -eu

root="$(cd "$(dirname "$0")/.." && pwd)"
script="$root/scripts/ci-changes.sh"
failed=0

assert_jobs() {
  name="$1"
  input="$2"
  want_true="$3"

  out="$(printf '%s' "$input" | "$script" --stdin)"
  for job in api backend frontend android e2e load bench kubernetes image; do
    got="$(printf '%s\n' "$out" | sed -n "s/^${job}=//p")"
    case " $want_true " in
      *" $job "*) want=true ;;
      *) want=false ;;
    esac
    if [ "$got" != "$want" ]; then
      echo "ci-changes-test: FAIL [$name]: $job=$got, want $want" >&2
      failed=1
    fi
  done
}

all_jobs="api backend frontend android e2e load bench kubernetes image"

# 1. --all always enables every job.
out_all="$("$script" --all)"
for job in $all_jobs; do
  got="$(printf '%s\n' "$out_all" | sed -n "s/^${job}=//p")"
  if [ "$got" != "true" ]; then
    echo "ci-changes-test: FAIL [--all]: $job=$got, want true" >&2
    failed=1
  fi
done

# 2. Docs and metadata only -> no heavy job triggered (mandatory security + ci still run).
assert_jobs "docs only" "docs/releasing.md
README.md
AGENTS.md
backend/AGENTS.md
frontend/AGENTS.md
deploy/AGENTS.md
api/AGENTS.md
.editorconfig
.github/actionlint.yaml
.github/workflows/mutation.yml
scripts/repo-policy-check.sh
" ""

# 3. OpenAPI spec -> every job.
assert_jobs "openapi spec" "api/openapi.yaml
" "$all_jobs"

# 4. API lint rules only -> api only.
assert_jobs "api ruleset" "api/ruleset.yaml
api/testdata/violations.yaml
" "api"

# 5. Backend Go code -> backend, frontend (web container), e2e, load, bench, kubernetes, image.
assert_jobs "backend code" "backend/internal/feature/auth/service.go
" "backend frontend e2e load bench kubernetes image"

# 6. Backend loadtest only -> load only.
assert_jobs "backend loadtest" "backend/loadtest/api.js
" "load"

# 7. Frontend Flutter code -> frontend, android, e2e, kubernetes.
assert_jobs "frontend code" "frontend/lib/ui/features/auth/views/sign_in_screen.dart
" "frontend android e2e kubernetes"

# 8. Root agent skills -> frontend (skills_lint_test.dart).
assert_jobs "root skills" ".agents/skills/add-endpoint/SKILL.md
" "frontend"

# 9. Kubernetes manifests -> kubernetes + backend (architecture/config parity tests).
assert_jobs "k8s manifests" "deploy/k8s/backend/deployment.yaml
" "kubernetes backend"

# 10. Compose stack -> backend (Valkey ACL parity) + e2e + load.
assert_jobs "compose" "compose.yaml
" "backend e2e load"

# 11. Renovate config -> frontend (deps-age checks renovate.json).
assert_jobs "renovate" "renovate.json
" "frontend"

# 12. Release workflow -> frontend (checks_test.dart verifies Android signing guard).
assert_jobs "release workflow" ".github/workflows/release.yml
" "frontend"

# 13. Scoped scripts.
assert_jobs "k8s-smoke script" "scripts/k8s-smoke.sh
" "kubernetes backend"
assert_jobs "bench script" "scripts/bench.sh
" "bench"
assert_jobs "e2e log script" "scripts/e2e-log-check.sh
" "e2e"
assert_jobs "dev-certs script" "scripts/dev-certs.sh
" "e2e load"

# 14. Multi-file union combines scopes accurately.
assert_jobs "api rules + k8s" "api/ruleset.yaml
deploy/k8s/web/deployment.yaml
docs/deploying.md
" "api kubernetes backend"

# 15. Fail-open on shared infrastructure files and unknown paths.
assert_jobs "Makefile" "Makefile
" "$all_jobs"
assert_jobs "tools.mk" "tools.mk
" "$all_jobs"
assert_jobs "ci workflow" ".github/workflows/ci.yml
" "$all_jobs"
assert_jobs "install-flutter" "scripts/install-flutter.sh
" "$all_jobs"
assert_jobs "ci-changes itself" "scripts/ci-changes.sh
" "$all_jobs"
assert_jobs "unknown top-level file" "brand-new-dir/something.txt
" "$all_jobs"
assert_jobs "empty input fail-open" "" "$all_jobs"

exit "$failed"
