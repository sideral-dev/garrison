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
if ! grep -Eq 'chmod 600 .*"\$out/ca\.key"' "$root/scripts/dev-certs.sh"; then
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

# 4. Plans in docs/plans/ must use YYYY-MM-DD-<slug>.md naming and omit Status:/Date: headers.
if [ -d "$root/docs/plans" ]; then
  for plan in "$root"/docs/plans/*; do
    [ -e "$plan" ] || continue
    name="$(basename "$plan")"
    if ! printf '%s\n' "$name" | grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}-[a-z0-9-]+\.md$'; then
      echo "policy: docs/plans/$name must match YYYY-MM-DD-<slug>.md (lowercase letters, digits, hyphens)" >&2
      failed=1
    fi
    if grep -Eiq '^[#*[:space:]-]*(Status|Date)[*[:space:]]*:' "$plan"; then
      echo "policy: docs/plans/$name must not contain Status: or Date: headers" >&2
      failed=1
    fi
  done
fi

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

  changed="$(
    for ref in $refs; do
      git -C "$root" diff --no-renames --diff-filter=MDT --name-only "$ref" HEAD -- docs/plans/
      git -C "$root" diff --no-renames --diff-filter=MDT --name-only "$ref" -- docs/plans/
      git -C "$root" diff --cached --no-renames --diff-filter=MDT --name-only "$ref" -- docs/plans/
    done | sort -u
  )"
  if [ -n "$changed" ]; then
    printf '%s\n' "$changed" | while IFS= read -r path; do
      echo "policy: past plan $path must not be modified or deleted; write a new docs/plans/<YYYY-MM-DD>-<slug>.md plan instead" >&2
    done
    failed=1
  fi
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

exit "$failed"
