#!/bin/sh
# Load-tests the API with k6 (backend/loadtest/api.js) against the e2e stack. k6 runs as
# a container on the compose network and talks to the API container only: its usage
# report (stats.grafana.org) is switched off, and so is the look-up of extensions a
# script imports (ingest.k6.io).
# Fails when a budget is passed (the LOAD_* variables of the root Makefile become k6
# thresholds: failed requests, dropped iterations, the 95th and 99th percentile of each
# scenario) and on errors in the API's log.
# Usage (from the Makefile): scripts/load-test.sh "<compose command>" "<container engine>"
set -eu

compose="${1:?compose command}"
engine="${2:?container engine}"
root="$(cd "$(dirname "$0")/.." && pwd)"

# Pinned by tag and digest in tools.mk.
image="${K6_IMAGE:?K6_IMAGE: the k6 image pinned in tools.mk}"
inside="http://backend-e2e:8080"
network="garrison_default"

# The settings the script reads. `-e NAME` hands the variable to the container as it is.
set --
for name in LOAD_DURATION LOAD_MAX_FAILED_RATE LOAD_MAX_DROPPED_ITERATIONS \
  LOAD_HEALTH_P95_MS LOAD_HEALTH_P99_MS LOAD_METHODS_P95_MS LOAD_METHODS_P99_MS \
  LOAD_ME_P95_MS LOAD_ME_P99_MS LOAD_LOGIN_P95_MS LOAD_LOGIN_P99_MS \
  LOAD_UPDATE_ME_P95_MS LOAD_UPDATE_ME_P99_MS LOAD_TRACES_P95_MS LOAD_TRACES_P99_MS; do
  eval "value=\${$name:-}"
  if [ -z "$value" ]; then
    echo "load-test: $name is not set; run \`make load-test\` (the budgets are in the root Makefile)"
    exit 1
  fi
  set -- "$@" -e "$name"
done

status=0
# The bootstrap admin of the e2e stack (compose.yaml).
"$engine" run --rm --network "$network" -v "$root/backend/loadtest:/loadtest:ro,z" \
  -e K6_NO_USAGE_REPORT=true -e K6_AUTO_EXTENSION_RESOLUTION=false \
  -e API_URL="$inside" -e LOAD_USERNAME=admin -e LOAD_PASSWORD=garrison-dev-password "$@" \
  "$image" run --no-usage-report --no-color --quiet /loadtest/api.js || status=1

if [ "$status" -ne 0 ]; then
  echo "load-test: k6 failed. A line with ✗ above is a budget that was passed: find what made"
  echo "the API slower (\`make -C backend bench-compare\`); raising a budget needs operator approval."
fi

"$root/scripts/e2e-log-check.sh" "$compose" || status=1
exit "$status"
