#!/bin/sh
# Validates a Conventional Commit subject line for PR titles and local commit messages.
#
# Usage:
#   scripts/check-conventional-commit.sh --title <subject>
#   scripts/check-conventional-commit.sh --file <commit-msg-file>
set -eu

MAX_LENGTH=100
TYPES='feat|fix|docs|style|refactor|perf|test|build|ci|chore|revert'
SUBJECT_REGEX="^(${TYPES})(\([a-z0-9._,/-]+\))?!?: [^[:space:]].*$"
AUTOSQUASH_REGEX='^(fixup|squash|amend)! [^[:space:]].*$'

usage() {
  echo "usage: scripts/check-conventional-commit.sh --title <subject> | --file <path>" >&2
  exit 2
}

fail_format() {
  reason="$1"
  subject="$2"
  echo "conventional-commit: $reason" >&2
  if [ -n "$subject" ]; then
    printf '  got:      %s\n' "$subject" >&2
  fi
  echo "  expected: <type>(<optional scope>)<!>: <description> (max ${MAX_LENGTH} chars, no trailing period)" >&2
  echo "  types:    feat, fix, docs, style, refactor, perf, test, build, ci, chore, revert" >&2
  echo "  example:  feat(auth): add OIDC login" >&2
  exit 1
}

[ "$#" -eq 2 ] || usage
mode="$1"
arg="$2"

allow_autosquash=false
case "$mode" in
  --title)
    nl='
'
    case "$arg" in
      *"$nl"*)
        fail_format "title must be a single line" ""
        ;;
    esac
    subject="$arg"
    ;;
  --file)
    if [ ! -f "$arg" ]; then
      echo "conventional-commit: file not found: $arg" >&2
      exit 2
    fi
    allow_autosquash=true
    subject="$(awk '
      /^# -+ >8 -+$/ { exit }
      /^#/ { next }
      { sub(/\r$/, ""); print; exit }
    ' "$arg")"
    ;;
  *)
    usage
    ;;
esac

if [ -z "$subject" ]; then
  fail_format "subject must not be empty" ""
fi

if [ "$allow_autosquash" = "true" ] && printf '%s\n' "$subject" | grep -Eq "$AUTOSQUASH_REGEX"; then
  if printf '%s\n' "$subject" | grep -Eq '[[:space:]]$'; then
    fail_format "subject must not have trailing whitespace" "$subject"
  fi
  exit 0
fi

if ! printf '%s\n' "$subject" | grep -Eq "$SUBJECT_REGEX"; then
  fail_format "subject does not follow Conventional Commits" "$subject"
fi

if printf '%s\n' "$subject" | grep -Eq '[[:space:]]$'; then
  fail_format "subject must not have trailing whitespace" "$subject"
fi

case "$subject" in
  *.)
    fail_format "subject must not end with a period" "$subject"
    ;;
esac

len="$(printf '%s' "$subject" | wc -m | tr -d '[:space:]')"
if [ "$len" -gt "$MAX_LENGTH" ]; then
  fail_format "subject is ${len} characters (max ${MAX_LENGTH})" "$subject"
fi
