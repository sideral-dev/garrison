#!/bin/sh
# Prints the newest stable version of a Go module that is at least MIN_AGE_DAYS old.
# A module of the Go or Google teams (go-team-modules.sh) does not wait: its newest
# stable version is printed.
# Usage: scripts/latest-go-module.sh <module path>
set -eu

mod="${1:?usage: latest-go-module.sh <module path>}"
days="${MIN_AGE_DAYS:-7}"
# shellcheck source=scripts/go-team-modules.sh
. "$(cd "$(dirname "$0")" && pwd)/go-team-modules.sh"
if is_team_module "$mod"; then days=0; fi
cutoff=$(date -u -d "$days days ago" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -v-"$days"d +%Y-%m-%dT%H:%M:%SZ)

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
for v in $(go list -m -versions "$mod" | tr ' ' '\n' | tail -n +2 | grep -Ev -- '-(rc|beta|alpha|pre|dev|preview|snapshot)|-0\.[0-9]{14}-' | sort -rV | head -20); do
  t=$(go list -m -json "$mod@$v" | sed -n 's/.*"Time": "\(.*\)".*/\1/p')
  if [ -n "$t" ] && awk -v t="$t" -v c="$cutoff" 'BEGIN { exit !(t < c) }'; then
    echo "$mod@$v  (published $t)"
    exit 0
  fi
done
echo "$mod: no stable version older than $days days" >&2
exit 1
