#!/bin/sh
# Fuzzes the API from its OpenAPI spec with Schemathesis, against the e2e stack.
# Fails on any 5xx, any response that breaks the contract, any request the contract
# forbids that the API accepts, and on errors in the API's log.
# Usage (from the Makefile): scripts/api-fuzz.sh "<compose command>" "<container engine>"
set -eu

compose="${1:?compose command}"
engine="${2:?container engine}"
root="$(cd "$(dirname "$0")/.." && pwd)"

# Pinned by tag and digest. Renovate keeps it current.
image="docker.io/schemathesis/schemathesis:v4.36.2@sha256:ccccf0d63018d7905cab8bb507f54fe92242cc30788c49cd31d2da5f63669cee"
api="http://localhost:18080"
inside="http://backend-e2e:8080"
network="garrison_default"
examples="${API_FUZZ_EXAMPLES:-100}"
# Replays a run: every run prints its seed ("Seed: ..."), and the same seed generates
# the same requests. Empty lets Schemathesis pick one.
seed="${API_FUZZ_SEED:-}"

sign_in() {
  curl -sS --fail --max-time 15 -X POST "$api/v1/auth/login" -H 'content-type: application/json' \
    -d '{"username":"admin","password":"garrison-dev-password","sessionMode":"token"}' \
    | sed -n 's/.*"token":"\([^"]*\)".*/\1/p'
}

token=$(sign_in)
if [ -z "$token" ]; then
  echo "api-fuzz: could not sign in to the e2e API at $api"
  exit 1
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/garrison-api-fuzz.XXXXXX")"
trap 'rm -rf "$work"' EXIT

fuzz() {
  auth_token="$1"
  shift
  # positive_data_acceptance is left out: it expects every schema-valid request to
  # succeed, but a valid-looking random one-time code or password is rightly refused.
  if [ -n "$seed" ]; then
    set -- --seed "$seed" "$@"
  fi
  (umask 077 && printf 'API_FUZZ_TOKEN=%s\n' "$auth_token" > "$work/env")
  "$engine" run --rm --network "$network" --env-file "$work/env" \
    -v "$root/api:/api:ro,z" \
    -v "$root/scripts/api-fuzz-hooks.py:/hooks/api-fuzz-hooks.py:ro,z" \
    -v "$root/scripts/api-fuzz.toml:/hooks/api-fuzz.toml:ro,z" \
    -e SCHEMATHESIS_HOOKS=/hooks/api-fuzz-hooks.py "$image" \
    --config-file /hooks/api-fuzz.toml \
    run /api/openapi.yaml --url "$inside" \
    --checks all --exclude-checks positive_data_acceptance \
    --max-examples "$examples" --workers 2 --no-color "$@"
}

status=0
# Everything but sign-out first: a fuzzed sign-out would end the session the rest uses.
fuzz "$token" --exclude-operation-id logout || status=1
logout_token=$(sign_in)
fuzz "${logout_token:-$token}" --include-operation-id logout || status=1

"$root/scripts/e2e-log-check.sh" "$compose" || status=1
exit "$status"
