#!/bin/sh
# Fails unless the local GlitchTip holds the error each end-to-end run reported: proof
# that a report does not only leave the app but arrives as an issue.
# Usage (from the Makefile): scripts/e2e-crash-check.sh <run id> "<frontend e2e targets>"
set -eu

run="${1:?run id}"
targets="${2:-}"
root="$(cd "$(dirname "$0")/.." && pwd)"
token=$(cat "$root/deploy/compose/.generated/glitchtip-api-token")
url="${GLITCHTIP_URL:-http://localhost:8010}"

# What each target reports as: the web tests run on both compilers.
expected=""
for target in $targets; do
  case "$target" in
    e2e) expected="$expected js wasm" ;;
    e2e-desktop) expected="$expected linux" ;;
    e2e-device) expected="$expected android" ;;
  esac
done
[ -n "$expected" ] || exit 0

status=0
for platform in $expected; do
  marker="garrison e2e crash report $run $platform"
  found=""
  # GlitchTip's worker turns a report into an issue a moment after accepting it.
  attempt=0
  while [ "$attempt" -lt 15 ]; do
    issues=$(printf 'header = "Authorization: Bearer %s"\n' "$token" \
      | curl -fsS --max-time 15 -K - -G \
        --data-urlencode "query=\"$marker\"" \
        "$url/api/0/organizations/garrison/issues/" 2>/dev/null || true)
    if printf '%s' "$issues" | grep -qF -- "$marker"; then
      found=1
      break
    fi
    attempt=$((attempt + 1))
    sleep 1
  done
  if [ -z "$found" ]; then
    echo "e2e: GlitchTip has no error report from the $platform run ($url, run $run)"
    status=1
  fi
done
exit $status
