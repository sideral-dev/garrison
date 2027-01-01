#!/bin/sh
# Check the actual Make prerequisites and the backend job, even on docs-only PRs.
set -eu
root="$1"
for target in check-fast check; do
  grep -Eq "^$target:([[:blank:]]+[^#[:blank:]]+)*[[:blank:]]+architecture-check([[:blank:]]|$)" "$root/backend/Makefile" ||
    { echo "policy: backend $target must require architecture-check" >&2; exit 1; }
  awk -v target="$target" '
    /^[^[:blank:]]/ { active=($1 == target ":") }
    active && /-C backend / && $NF == target { found=1 }
    END { exit !found }
  ' "$root/Makefile" || { echo "policy: root $target must run backend $target" >&2; exit 1; }
done
awk '
  /^[^[:blank:]]/ { active=($1 == "architecture-check:") }
  active && /^[[:blank:]]+@go vet -vettool=.*garrison-architecture" \.\/\.\.\.$/ { vet=1 }
  active && /^[[:blank:]]+@sh tools\/architecture\/check\.sh / { fixtures=1 }
  END { exit !(vet && fixtures) }
' "$root/backend/Makefile" || { echo "policy: architecture-check must run the vet driver and fixtures" >&2; exit 1; }
awk '
  /^  [^ ]/ { active=($1 == "backend:") }
  active && /^      - run: make -C backend check[[:space:]]*$/ { found=1 }
  END { exit !found }
' "$root/.github/workflows/ci.yml" || { echo "policy: backend CI must run make -C backend check" >&2; exit 1; }
grep -Eq '^[[:space:]]+run: make --no-print-directory -C backend check-fast$' "$root/lefthook.yml" ||
  { echo "policy: pre-commit must run backend check-fast" >&2; exit 1; }
