#!/bin/sh
# Enforces repository-wide policy invariants from AGENTS.md and deploy/AGENTS.md.
# Usage: scripts/repo-policy-check.sh [repo-root]
set -eu

root="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
failed=0

# 1. Compose services must mount individual files from .generated/, never the whole directory.
if grep -En '\.generated[[:space:]]*:' "$root/compose.yaml" >/dev/null; then
  echo "policy: compose.yaml must mount individual files from deploy/compose/.generated/, never the whole directory" >&2
  failed=1
fi

# 2. dev-certs.sh must keep ca.key owner-only (0600), and verify the live file if present.
if ! grep -Eq 'chmod 600 .*"[$]out/ca\.key"' "$root/scripts/dev-certs.sh"; then
  echo "policy: scripts/dev-certs.sh must keep ca.key mode 0600" >&2
  failed=1
fi
ca_key="$root/deploy/compose/.generated/ca.key"
if [ -e "$ca_key" ]; then
  ca_mode="$(stat -c %a "$ca_key" 2>/dev/null || stat -f %Lp "$ca_key" 2>/dev/null || true)"
  if [ "$ca_mode" != "600" ]; then
    echo "policy: deploy/compose/.generated/ca.key has mode ${ca_mode:-unknown}, expected 600" >&2
    failed=1
  fi
fi

# 3. External URLs in scripts/ must never pin floating branch names (/main/, /master/).
if grep -rnE 'raw\.githubusercontent\.com/[^/]+/[^/]+/(main|master)/' "$root/scripts" >/dev/null; then
  echo "policy: scripts/ must pin GitHub raw URLs by commit SHA or release tag, not /main/ or /master/" >&2
  failed=1
fi

# 4. Five-digit plan IDs form a single sequence, including local drafts.
export LC_ALL=C
if [ -d "$root/docs/plans" ]; then
  next=1
  for plan in "$root"/docs/plans/* "$root"/docs/plans/.[!.]* "$root"/docs/plans/..?*; do
    [ -e "$plan" ] || [ -L "$plan" ] || continue
    name=${plan##*/}
    prefix=$(printf '%05d' "$next")
    if [ "$next" -gt 99999 ] || [ ! -f "$plan" ] || [ -L "$plan" ] || ! printf '%s\n' "$name" | grep -Eq "^${prefix}-[a-z0-9]+(-[a-z0-9]+)*\.md$"; then
      echo "policy: docs/plans/$name must match $prefix-<slug>.md (unique sequential five-digit number, lowercase letters, digits, hyphens)" >&2
      failed=1
      continue
    fi
    next=$((next + 1))
    if grep -Eiq '^[#*[:space:]-]*(Status|Date)[*[:space:]]*:' "$plan"; then
      echo "policy: docs/plans/$name must not contain Status: or Date: headers" >&2
      failed=1
    fi
  done
fi

# The only allowed historical move is the exact dated-to-numbered migration.
# Compare the old bytes after replacing only known plan references. Numbered
# files can never use this path, including subsequent edits on the same branch.
scripts=$(cd "$(dirname "$0")" && pwd)
plan_migration() {
  old=${path##*/}
  case "$old" in
    20??-??-??-*.md) ;;
    *) return 1 ;;
  esac
  # Derive reference changes from the base tree and unique matching slugs.
  # Never interpret arbitrary paths as substitution expressions.
  if [ -z "$renames" ]; then
    for dated in $(git -C "$root" ls-tree --name-only "$ref:docs/plans" | grep -E '^20[0-9]{2}-[0-9]{2}-[0-9]{2}-[a-z0-9-]+\.md$'); do
      set -- "$root"/docs/plans/?????-"${dated#??????????-}"
      [ "$#" -eq 1 ] && [ -f "$1" ] || return 1
      numbered=${1##*/}
      printf '%s\n' "$numbered" | grep -Eq '^[0-9]{5}-[a-z0-9-]+\.md$' || return 1
      renames="${renames}s/${dated%.md}[.]md/$numbered/g
"
    done
  fi
  new=$(printf '%s\n' "$old" | sed "$renames")
  [ "$new" != "$old" ] || return 1
  dest="docs/plans/$new"
  expected=$(git -C "$root" show "$ref:$path" | sed "$renames" | git -C "$root" hash-object --stdin)
  case "$snapshot" in
    worktree)
      [ ! -e "$root/$path" ] && [ -f "$root/$dest" ] &&
        [ "$(git -C "$root" hash-object "$dest")" = "$expected" ] ;;
    index)
      [ -z "$(git -C "$root" ls-files -- "$path")" ] &&
        [ "$(git -C "$root" rev-parse --verify ":$dest" 2>/dev/null)" = "$expected" ] ;;
    HEAD)
      ! git -C "$root" cat-file -e "HEAD:$path" 2>/dev/null &&
        [ "$(git -C "$root" rev-parse --verify "HEAD:$dest" 2>/dev/null)" = "$expected" ] ;;
  esac
}

# 5. Past (committed) plans in docs/plans/ are immutable: new features get a new plan file.
if git -C "$root" rev-parse --verify HEAD >/dev/null 2>&1; then
  branch="$(git -C "$root" symbolic-ref --short -q HEAD 2>/dev/null || true)"
  refs=""
  zero_sha1="0000000000000000000000000000000000000000"
  zero_sha256="0000000000000000000000000000000000000000000000000000000000000000"
  if [ -n "${GITHUB_BASE_REF:-}" ] && git -C "$root" rev-parse --verify "origin/$GITHUB_BASE_REF" >/dev/null 2>&1; then
    refs="$(git -C "$root" merge-base "origin/$GITHUB_BASE_REF" HEAD)"
  elif [ -n "${GITHUB_EVENT_BEFORE:-}" ] && [ "$GITHUB_EVENT_BEFORE" != "$zero_sha1" ] && [ "$GITHUB_EVENT_BEFORE" != "$zero_sha256" ] && git -C "$root" rev-parse --verify "${GITHUB_EVENT_BEFORE}^{commit}" >/dev/null 2>&1; then
    refs="$GITHUB_EVENT_BEFORE"
  elif [ -n "$branch" ] && [ "$branch" != "main" ]; then
    if git -C "$root" rev-parse --verify origin/main >/dev/null 2>&1; then
      refs="$(git -C "$root" merge-base origin/main HEAD)"
    elif git -C "$root" rev-parse --verify main >/dev/null 2>&1; then
      refs="$(git -C "$root" merge-base main HEAD)"
    else
      refs="HEAD"
    fi
  else
    refs="HEAD"
    if git -C "$root" rev-parse --verify origin/main >/dev/null 2>&1; then
      base="$(git -C "$root" merge-base origin/main HEAD)"
      head="$(git -C "$root" rev-parse HEAD)"
      if [ "$base" != "$head" ]; then
        refs="$refs $base"
      elif [ "${CI:-}" = "true" ] && git -C "$root" rev-parse --verify HEAD~1 >/dev/null 2>&1; then
        refs="$refs HEAD~1"
      fi
    elif [ "${CI:-}" = "true" ] && git -C "$root" rev-parse --verify HEAD~1 >/dev/null 2>&1; then
      refs="$refs HEAD~1"
    fi
  fi

  for ref in $refs; do
    renames=""
    for snapshot in HEAD index worktree; do
      case "$snapshot" in
        HEAD) set -- "$ref" HEAD ;;
        index) set -- --cached "$ref" ;;
        worktree) set -- "$ref" ;;
      esac
      changed=$(git -C "$root" diff --no-renames --diff-filter=MDT --name-only "$@" -- docs/plans/)
      while IFS= read -r path; do
        [ -n "$path" ] || continue
        if ! plan_migration; then
          echo "policy: past plan $path must not be modified or deleted ($snapshot); write a new docs/plans/NNNNN-<slug>.md plan instead" >&2
          failed=1
        fi
      done <<EOF
$changed
EOF
    done
  done
else
  echo "policy: no commits yet; plan immutability check skipped" >&2
fi

# 6. Shell scripts in scripts/ and compose.yaml must never pass secrets or auth headers on the CLI.
if [ -d "$root/scripts" ]; then
  for script in "$root"/scripts/*.sh; do
    [ -e "$script" ] || continue
    [ "$(basename "$script")" = "repo-policy-check.sh" ] && continue
    if sed 's/#.*//' "$script" | grep -Eq '(-H|--header)[^|;&]*Authorization|--pass(word)?[=[:space:]]|(-u|--user)[[:space:]=]+[^[:space:]|;&]*:'; then
      echo "policy: scripts/$(basename "$script") must not pass Authorization headers, passwords, or user:pass credentials as CLI arguments" >&2
      failed=1
    fi
  done
fi
if [ -f "$root/compose.yaml" ]; then
  if sed 's/#.*//' "$root/compose.yaml" | grep -Eq -- '--pass(word)?[=[:space:]]'; then
    echo "policy: compose.yaml must not pass passwords as CLI arguments" >&2
    failed=1
  fi
fi

# 7. CI path classifier unit tests must pass so no job can be silently skipped on PRs.
if [ -x "$root/scripts/ci-changes-test.sh" ]; then
  if ! "$root/scripts/ci-changes-test.sh"; then
    failed=1
  fi
fi

# 8. Conventional Commit validator unit tests must pass.
if [ -x "$root/scripts/check-conventional-commit-test.sh" ]; then
  if ! "$root/scripts/check-conventional-commit-test.sh"; then
    failed=1
  fi
fi

if [ -f "$root/backend/Makefile" ] || [ "$root" = "$(dirname "$scripts")" ]; then
  sh "$scripts/architecture-wiring.sh" "$root" || failed=1
  sh "$scripts/repo-policy-test.sh" || failed=1
fi

exit "$failed"
