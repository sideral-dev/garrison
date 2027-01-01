#!/bin/sh
# Exercise the compiled vet driver as well as the analyzer unit tests.
set -eu
driver="$1"
fixtures=./tools/architecture/testdata/src
go vet -vettool="$driver" "$fixtures/good"
for rule in garrisonhttp garrisontls; do
  if output=$(go vet -vettool="$driver" "$fixtures/$rule" 2>&1); then
    echo "architecture: $rule failed to reject the invalid package" >&2
    exit 1
  fi
  if ! printf '%s\n' "$output" | grep -Eq "/$rule/bad.go:[0-9]+:[0-9]+: $rule:"; then
    printf 'architecture: missing %s diagnostic\n%s\n' "$rule" "$output" >&2
    exit 1
  fi
done
