#!/bin/sh
# Fails when the API logged at error level or panicked during an e2e run: a test can pass
# while the server hides a bug behind a retry or a generic message.
# Usage: scripts/e2e-log-check.sh "<compose command>"
set -eu

compose="${1:?compose command}"
logs=$($compose --profile e2e logs --no-color --no-log-prefix backend-e2e)
errors=$(printf '%s\n' "$logs" | grep -E '"level":"ERROR"|panic:|fatal error:' || true)

if [ -n "$errors" ]; then
  echo "e2e: the API logged errors during the run:"
  printf '%s\n' "$errors" | cut -c1-400
  printf '%s\n' "$errors" | grep -oE '"trace_id":"[0-9a-f]{32}"' | sort -u | sed -E 's/"trace_id":"([0-9a-f]+)"/  debug with: make trace ID=\1/' || true
  exit 1
fi
