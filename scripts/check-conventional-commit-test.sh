#!/bin/sh
# Unit tests for scripts/check-conventional-commit.sh.
# Verifies valid and invalid Conventional Commit subjects in both --title and --file modes.
set -eu

root="$(cd "$(dirname "$0")/.." && pwd)"
script="$root/scripts/check-conventional-commit.sh"
failed=0

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

assert_valid_title() {
  name="$1"
  title="$2"
  if ! "$script" --title "$title" >/dev/null 2>&1; then
    echo "check-conventional-commit-test: FAIL [$name]: expected valid title: $title" >&2
    failed=1
  fi
}

assert_invalid_title() {
  name="$1"
  title="$2"
  if "$script" --title "$title" >/dev/null 2>&1; then
    echo "check-conventional-commit-test: FAIL [$name]: expected invalid title: $title" >&2
    failed=1
  fi
}

assert_valid_file() {
  name="$1"
  content="$2"
  file="$tmpdir/msg.txt"
  printf '%s' "$content" > "$file"
  if ! "$script" --file "$file" >/dev/null 2>&1; then
    echo "check-conventional-commit-test: FAIL [$name]: expected valid commit file" >&2
    failed=1
  fi
}

assert_invalid_file() {
  name="$1"
  content="$2"
  file="$tmpdir/msg.txt"
  printf '%s' "$content" > "$file"
  if "$script" --file "$file" >/dev/null 2>&1; then
    echo "check-conventional-commit-test: FAIL [$name]: expected invalid commit file" >&2
    failed=1
  fi
}

# 1. Valid titles across all allowed types, scopes, breaking marker, and Renovate formats.
for type in feat fix docs style refactor perf test build ci chore revert; do
  assert_valid_title "type $type" "$type: add example change"
done
assert_valid_title "with simple scope" "feat(auth): add OIDC login"
assert_valid_title "with multi-part scope" "fix(backend/auth,frontend): handle expired cookie"
assert_valid_title "with dotted scope" "chore(k8s.prod): pin API image digest"
assert_valid_title "breaking without scope" "feat!: drop deprecated session header"
assert_valid_title "breaking with scope" "feat(api)!: remove v1 legacy endpoint"
assert_valid_title "renovate long go module" "chore(deps): update dependency github.com/JetBrains/go-modern-guidelines to v0.2.0"
assert_valid_title "renovate container digest" "chore(deps): update ghcr.io/sideral-dev/garrison/api docker digest to 1234567"

# Exact 100-character boundary (13-char prefix + 87 'a's = 100).
len100="chore(deps): $(printf '%087d' 0 | tr '0' 'a')"
assert_valid_title "exact 100 chars" "$len100"

# 2. Invalid titles.
assert_invalid_title "empty title" ""
assert_invalid_title "missing type" "add OIDC login"
assert_invalid_title "unknown type" "update(auth): add OIDC login"
assert_invalid_title "uppercase type" "Feat(auth): add OIDC login"
assert_invalid_title "uppercase scope" "feat(Auth): add OIDC login"
assert_invalid_title "empty scope" "feat(): add OIDC login"
assert_invalid_title "space in scope" "feat(my auth): add OIDC login"
assert_invalid_title "missing space after colon" "feat(auth):add OIDC login"
assert_invalid_title "double space after colon" "feat(auth):  add OIDC login"
assert_invalid_title "empty description" "feat(auth): "
assert_invalid_title "trailing period" "feat(auth): add OIDC login."
assert_invalid_title "trailing space" "feat(auth): add OIDC login "
assert_invalid_title "trailing tab" "feat(auth): add OIDC login	"
assert_invalid_title "101 chars" "${len100}a"
assert_invalid_title "multiline title" "feat(auth): add OIDC login
second line"
assert_invalid_title "fixup rejected in PR title" "fixup! feat(auth): add OIDC login"
assert_invalid_title "squash rejected in PR title" "squash! feat(auth): add OIDC login"
assert_invalid_title "amend rejected in PR title" "amend! feat(auth): add OIDC login"
assert_invalid_title "default git revert format" 'Revert "feat(auth): add OIDC login"'

# 3. --file mode: commit body, comments, scissors, and local fixup/squash/amend commits.
assert_valid_file "subject with body and comments" "feat(api): add health endpoint

Body text can end with a period and exceed 100 characters without causing a failure in the subject validator.

# Please enter the commit message for your changes.
# On branch feat/health
"
assert_valid_file "comments and scissors diff" "# leading comment
fix(frontend): prevent duplicate sign-in tap

# ------------------------ >8 ------------------------
# Do not modify or remove the line above.
diff --git a/foo b/foo
+not a conventional commit.
"
assert_valid_file "local fixup commit" "fixup! feat(auth): add OIDC login
"
assert_valid_file "local squash commit" "squash! feat(auth): add OIDC login
"
assert_valid_file "local amend commit" "amend! feat(auth): add OIDC login
"

assert_invalid_file "empty file" ""
assert_invalid_file "comments only" "# only comments
# nothing else
"
assert_invalid_file "leading blank line" "
feat(auth): add OIDC login
"
assert_invalid_file "invalid subject in file" "Add OIDC login

Some body.
"
assert_invalid_file "empty fixup target" "fixup! 
"

exit "$failed"
