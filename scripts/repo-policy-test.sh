#!/bin/sh
# Regression tests run outside the checkout and never change the user's index.
set -eu
scripts=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/backend" "$tmp/.github/workflows" "$tmp/docs/plans"
cp "$scripts/../Makefile" "$scripts/../lefthook.yml" "$tmp/"
cp "$scripts/../.github/workflows/ci.yml" "$tmp/.github/workflows/"
cp "$scripts/../backend/Makefile" "$tmp/backend/"
expect_failure() {
  reason=$1
  shift
  if output=$("$@" 2>&1) || ! printf '%s\n' "$output" | grep -Fq "$reason"; then
    echo "policy-test: expected '$reason', got '$output'" >&2
    exit 1
  fi
}
sh "$scripts/architecture-wiring.sh" "$tmp"
for target in check-fast check; do
  sed "/^$target:/s/ architecture-check//" "$scripts/../backend/Makefile" >"$tmp/backend/Makefile"
  expect_failure "backend $target must require" sh "$scripts/architecture-wiring.sh" "$tmp"
done
sed '/go vet -vettool=/d' "$scripts/../backend/Makefile" >"$tmp/backend/Makefile"
expect_failure "architecture-check must run" sh "$scripts/architecture-wiring.sh" "$tmp"
cp "$scripts/../backend/Makefile" "$tmp/backend/"
sed '/- run: make -C backend check$/d' "$scripts/../.github/workflows/ci.yml" >"$tmp/.github/workflows/ci.yml"
expect_failure "backend CI" sh "$scripts/architecture-wiring.sh" "$tmp"

rm "$tmp/backend/Makefile"
cd "$tmp"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GITHUB_BASE_REF GITHUB_EVENT_BEFORE CI
git init -q -b main
git config user.email test@example.invalid
git config user.name fixture
git config commit.gpgsign false
mkdir scripts
touch compose.yaml
cat >scripts/dev-certs.sh <<'FIXTURE'
chmod 600 "$out/ca.key"
FIXTURE
old=2026-12-14-bootstrap.md
new=00001-bootstrap.md
echo "$old" >"docs/plans/$old"
git add docs
git commit -qm historical
echo "$new" >"docs/plans/$new"
rm "docs/plans/$old"
policy() { sh "$scripts/repo-policy-check.sh" "$tmp"; }
policy
echo tampered >>"docs/plans/$new"
expect_failure "past plan" policy
echo "$new" >"docs/plans/$new"
git add -A docs
policy
git commit -qm migration
GITHUB_EVENT_BEFORE=$(git rev-parse HEAD~1)
export GITHUB_EVENT_BEFORE
policy
unset GITHUB_EVENT_BEFORE
for name in 2026-01-01-date 00001-duplicate 00003-gap 00002-Bad 0002-short; do
  touch "docs/plans/$name.md"
  expect_failure "policy: docs/plans/" policy
  rm "docs/plans/$name.md"
done
echo '**Status:** draft' >docs/plans/00002-second.md
expect_failure 'Status: or Date:' policy
rm docs/plans/00002-second.md
echo changed >"docs/plans/$new"
expect_failure "past plan" policy
git add docs
echo "$new" >"docs/plans/$new"
expect_failure "past plan" policy
