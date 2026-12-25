#!/bin/sh
# Fails when the e2e API holds a goroutine that can never run again: one blocked on a
# channel, lock or wait group that nothing else can reach. The Go runtime finds them
# (pprof profile `goroutineleak`); this prints their stacks.
# The API serves pprof on its debug address (DEBUG_ADDR), which compose.yaml publishes
# on the loopback interface for the e2e stack only.
# Usage: scripts/api-leak-check.sh [<base URL of the debug address>]
set -u

debug="${1:-http://127.0.0.1:16060}"
profile=$(curl -sS --fail --max-time 60 "$debug/debug/pprof/goroutineleak?debug=1" 2>&1) || {
  echo "leak-check: could not read the goroutine leak profile from $debug:"
  echo "$profile"
  echo "The e2e API must be running with DEBUG_ADDR set (compose.yaml, service backend-e2e)."
  exit 1
}

# First line: "goroutineleak profile: total <count>".
count=$(printf '%s\n' "$profile" | sed -n '1s/^goroutineleak profile: total \([0-9][0-9]*\)$/\1/p')
if [ -z "$count" ]; then
  echo "leak-check: $debug did not answer with a goroutine leak profile:"
  printf '%s\n' "$profile" | head -5 | cut -c1-200
  exit 1
fi

if [ "$count" -ne 0 ]; then
  echo "leak-check: the API leaked $count goroutine(s). Each stack below is blocked for ever;"
  echo "the number before @ is how many goroutines share it."
  printf '%s\n' "$profile" | tail -n +2
  echo "Fix the code that started them: give the goroutine a way to end (a context, a closed channel)."
  exit 1
fi
