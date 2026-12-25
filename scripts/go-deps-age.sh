#!/bin/sh
# Fails when a Go module the repo pins is younger than MIN_AGE_DAYS (7): every
# requirement of backend/go.mod, and every tool `tools.mk` installs with `go install`.
# Modules of the Go and Google teams (go-team-modules.sh) are exempt, and so is the Go
# toolchain, which is not a module (AGENTS.md, "Versions").
# Usage: scripts/go-deps-age.sh
set -eu

root="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/go-team-modules.sh
. "$root/scripts/go-team-modules.sh"

# Renovate must not hold back what this gate lets through.
for prefix in $GO_TEAM_MODULES; do
  grep -qF "\"$prefix**\"" "$root/renovate.json" || {
    echo "go: renovate.json does not list \"$prefix**\" among the Go modules without a waiting period"
    exit 1
  }
done
days="${MIN_AGE_DAYS:-7}"
cutoff=$(date -u -d "$days days ago" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -v-"$days"d +%Y-%m-%dT%H:%M:%SZ)
format='{{.Path}} {{.Version}} {{if .Time}}{{.Time.Format "2006-01-02T15:04:05Z"}}{{end}}'

# go.mod: one `path@version` entry per requirement.
required=$(cd "$root/backend" && go mod edit -json \
  | jq -r '.Require[]? | "\(.Path)@\(.Version)"')
# tools.mk: every `# renovate: datasource=go depName=<module>` entry, plus manually
# pinned non-team Go tools such as NILAWAY_VERSION. (BENCHSTAT_VERSION uses
# golang.org/x/perf, a Go team module with no waiting period.)
tools=$(awk '/^# renovate: datasource=go depName=/ { sub(/.*depName=/, ""); module = $0; next }
  module != "" { print module "@" $3; module = "" }
  /^NILAWAY_VERSION[[:space:]]*:?=/ { print "go.uber.org/nilaway@" $3 }' "$root/tools.mk")

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
# shellcheck disable=SC2086 # one argument per module
dates=$(GOFLAGS=-mod=mod go list -m -f "$format" $required $tools)

young=$(printf '%s\n' "$dates" | awk -v cutoff="$cutoff" -v teams="$GO_TEAM_MODULES" '
  BEGIN { count = split(teams, team, " ") }
  {
    for (i = 1; i <= count; i++) if (index($1, team[i]) == 1) next
    if ($3 == "") {
      print "  " $1 " " $2 " (missing publish timestamp)"
      next
    }
    if ($3 > cutoff) {
      print "  " $1 " " $2 " (published " substr($3, 1, 10) ")"
    }
  }')
if [ -n "$young" ]; then
  echo "go: pinned versions younger than $days days:"
  echo "$young"
  echo "Pin the previous version (scripts/latest-go-module.sh <module>), or wait. Only modules"
  echo "under $GO_TEAM_MODULES are taken at once."
  exit 1
fi
