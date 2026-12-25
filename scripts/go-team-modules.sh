#!/bin/sh
# Sourced by go-deps-age.sh and latest-go-module.sh.
#
# Module path prefixes of the Go and Google teams. Their modules are taken without the
# 7-day waiting period (AGENTS.md, "Versions"). renovate.json lists the same prefixes,
# each followed by `**`; go-deps-age.sh fails when one is missing there.
GO_TEAM_MODULES="golang.org/x/ google.golang.org/ github.com/golang/ github.com/google/"

# is_team_module <module path>
is_team_module() {
  for prefix in $GO_TEAM_MODULES; do
    case "$1" in "$prefix"*) return 0 ;; esac
  done
  return 1
}
