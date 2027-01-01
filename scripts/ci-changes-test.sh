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
CONTRIBUTING.md
AGENTS.md
backend/AGENTS.md
frontend/AGENTS.md
deploy/AGENTS.md
api/AGENTS.md
.editorconfig
.github/actionlint.yaml
.github/pull_request_template.md
.github/workflows/mutation.yml
.github/workflows/pr-title.yml
scripts/repo-policy-check.sh
scripts/check-conventional-commit.sh
scripts/check-conventional-commit-test.sh
" ""

# 3. OpenAPI spec and Go module/toolchain files -> every job.
assert_jobs "openapi spec" "api/openapi.yaml
" "$all_jobs"
assert_jobs "go.mod" "backend/go.mod
" "$all_jobs"
assert_jobs "go.sum" "backend/go.sum
" "$all_jobs"

# 4. API lint rules only -> api only.
assert_jobs "api ruleset" "api/ruleset.yaml
api/testdata/violations.yaml
" "api"

# 5. Backend Go code -> backend, frontend (web container), e2e, load, bench, kubernetes, image.
assert_jobs "backend code" "backend/internal/feature/auth/service.go
" "backend frontend e2e load bench kubernetes image"

for path in backend/tools/architecture/main.go backend/tools/architecture/testdata/src/good/good.go backend/Makefile; do
  assert_jobs "$path" "$path
" "backend frontend e2e load bench kubernetes image"
done
for path in tools.mk .github/workflows/ci.yml; do
  assert_jobs "$path" "$path
" "$all_jobs"
done

# 6. Backend loadtest only -> load only.
assert_jobs "backend loadtest" "backend/loadtest/api.js
" "load"

# 7. Frontend Flutter code -> frontend, android, e2e, kubernetes.
assert_jobs "frontend code" "frontend/lib/ui/features/auth/views/sign_in_screen.dart
" "frontend android e2e kubernetes"
assert_jobs "frontend skills" "frontend/.agents/skills/flutter-add-widget-test/SKILL.md
frontend/.config/dart_skills/lock.json
" "frontend"
assert_jobs "frontend ios/macos/windows" "frontend/ios/Runner/Info.plist
frontend/macos/Runner/Info.plist
frontend/windows/runner/main.cpp
" "frontend"
assert_jobs "frontend android" "frontend/android/app/build.gradle.kts
" "frontend android"
assert_jobs "frontend linux" "frontend/linux/CMakeLists.txt
" "frontend e2e"

# 8. Root agent skills -> frontend (skills_lint_test.dart).
assert_jobs "root skills" ".agents/skills/add-endpoint/SKILL.md
" "frontend"

# 9. Kubernetes manifests -> kubernetes + backend (architecture/config parity tests).
assert_jobs "k8s manifests" "deploy/k8s/backend/deployment.yaml
" "kubernetes backend"

# 10. Compose stack -> backend (Valkey ACL parity) + e2e + load.
assert_jobs "compose" "compose.yaml
" "backend e2e load"

# 11. Renovate config -> backend (go-deps-age.sh) + frontend (deps_age.dart).
assert_jobs "renovate" "renovate.json
" "backend frontend"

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
assert_jobs "unknown nested AGENTS.md" "brand-new-dir/AGENTS.md
" "$all_jobs"
assert_jobs "backend nested AGENTS.md" "backend/internal/AGENTS.md
" "backend frontend e2e load bench kubernetes image"
assert_jobs "empty input fail-open" "" "$all_jobs"

# 16. Verify .github/workflows/ci.yml stays in sync with scripts/ci-changes.sh and the
#     final `ci` gate job (no new job can be added without being gated by `ci`, and no
#     referenced `needs.changes.outputs.<key>` can be misspelled or missing).
ci_yml="$root/.github/workflows/ci.yml"
if [ -f "$ci_yml" ]; then
  # Every top-level job under `jobs:` (two-space indent) except `ci` must appear in `ci.needs`.
  ci_needs="$(awk '
    /^  ci:/ { in_ci = 1; next }
    in_ci && /^  [a-zA-Z0-9_-]+:/ { in_ci = 0 }
    in_ci && /^    needs:/ {
      sub(/^    needs:[[:space:]]*\[/, "")
      sub(/\][[:space:]]*$/, "")
      gsub(/[[:space:],]+/, " ")
      print
    }
  ' "$ci_yml")"
  all_ci_jobs="$(awk '
    /^jobs:/ { in_jobs = 1; next }
    in_jobs && /^[^[:space:]]/ { in_jobs = 0 }
    in_jobs && /^  [a-zA-Z0-9_-]+:/ {
      job = $1
      sub(/:$/, "", job)
      if (job != "ci") print job
    }
  ' "$ci_yml")"
  for job in $all_ci_jobs; do
    case " $ci_needs " in
      *" $job "*) ;;
      *)
        echo "ci-changes-test: FAIL [ci.yml]: job '$job' is missing from ci.needs ($ci_needs)" >&2
        failed=1
        ;;
    esac
  done

  # Every `needs.changes.outputs.<key>` referenced in ci.yml must be emitted by ci-changes.sh.
  referenced_keys="$(grep -oE 'needs\.changes\.outputs\.[a-zA-Z0-9_-]+' "$ci_yml" | sed 's/^needs\.changes\.outputs\.//' | sort -u)"
  for key in $referenced_keys; do
    if ! printf '%s\n' "$out_all" | grep -q "^${key}="; then
      echo "ci-changes-test: FAIL [ci.yml]: referenced output '$key' is not emitted by scripts/ci-changes.sh" >&2
      failed=1
    fi
  done

  # Reverse check: every output emitted by ci-changes.sh must be referenced in ci.yml.
  emitted_keys="$(printf '%s\n' "$out_all" | sed 's/=.*$//' | sort -u)"
  for key in $emitted_keys; do
    if ! printf '%s\n' "$referenced_keys" | grep -qx "$key"; then
      echo "ci-changes-test: FAIL [ci.yml]: emitted output '$key' is never referenced in ci.yml" >&2
      failed=1
    fi
  done

  # Per-job check: each job referencing needs.changes.outputs.<key> must reference its own job ID.
  mismatched_jobs="$(awk '
    /^jobs:/ { in_jobs = 1; next }
    in_jobs && /^[^[:space:]]/ { in_jobs = 0; job = "" }
    in_jobs && /^  [a-zA-Z0-9_-]+:/ {
      job = $1
      sub(/:$/, "", job)
      next
    }
    in_jobs && job != "" && /needs\.changes\.outputs\./ {
      line = $0
      while (match(line, /needs\.changes\.outputs\.[a-zA-Z0-9_-]+/)) {
        key = substr(line, RSTART + 22, RLENGTH - 22)
        if (key != job) {
          print job " -> " key
        }
        line = substr(line, RSTART + RLENGTH)
      }
    }
  ' "$ci_yml")"
  if [ -n "$mismatched_jobs" ]; then
    printf '%s\n' "$mismatched_jobs" | while IFS= read -r mismatch; do
      echo "ci-changes-test: FAIL [ci.yml]: job output mismatch ($mismatch)" >&2
    done
    failed=1
  fi
fi

exit "$failed"
