#!/bin/sh
# Scans repository files for secrets with gitleaks.
# Usage: scripts/secrets-scan.sh [--working-tree] [repo-root]
#   --working-tree  scan only tracked and untracked non-ignored files in the working tree
#   (default)       scan full git history (when commits exist) and the working tree
set -eu

mode="all"
if [ "${1:-}" = "--working-tree" ]; then
  mode="working-tree"
  shift
fi

root="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
gitleaks="$root/.bin/gitleaks"
if [ ! -x "$gitleaks" ]; then
  echo "secrets-scan: $gitleaks is missing; run make setup" >&2
  exit 1
fi

scan_working_tree() {
  work="$(mktemp -d "${TMPDIR:-/tmp}/garrison-gitleaks.XXXXXX")"
  trap 'rm -rf "$work"' EXIT
  git -C "$root" ls-files -z --cached --others --exclude-standard | while IFS= read -r -d '' rel; do
    src="$root/$rel"
    [ -e "$src" ] || continue
    dst="$work/$rel"
    mkdir -p "$(dirname "$dst")"
    ln -s "$src" "$dst"
  done
  "$gitleaks" dir --follow-symlinks --redact --no-banner --log-level warn "$work"
}

if [ "$mode" = "working-tree" ]; then
  scan_working_tree
  exit 0
fi

if git -C "$root" rev-parse --verify HEAD >/dev/null 2>&1; then
  "$gitleaks" git --redact --no-banner --log-level warn "$root"
fi
scan_working_tree
