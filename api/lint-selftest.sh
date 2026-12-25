#!/bin/sh
# Proves that every garrison-* rule in ruleset.yaml fires on testdata/violations.yaml.
# A rule whose JSONPath silently matches nothing would otherwise pass forever.
set -eu
cd "$(dirname "$0")"
vacuum="${VACUUM:-../.bin/vacuum}"

report=$("$vacuum" lint -r ruleset.yaml -b -q --no-update-check --format json testdata/violations.yaml 2>/dev/null || true)

failed=0
for rule in $(sed -n 's/^  \(garrison-[a-z0-9-]*\):$/\1/p' ruleset.yaml); do
  if ! printf '%s' "$report" | grep -q "\"code\": *\"$rule\""; then
    echo "api: lint rule $rule did not fire on api/testdata/violations.yaml. Fix the rule or the fixture."
    failed=1
  fi
done
exit "$failed"
