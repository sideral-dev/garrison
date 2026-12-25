#!/bin/sh
# Runs the end-to-end tests in the pinned Chrome, against the API at $E2E_API_URL.
# Called by `make e2e`; it needs the e2e stack, which `make e2e` at the root starts.
#
#   tool/e2e_web.sh js|wasm     the compiler the app is built with
set -eu

bin="${BIN:?}"
case "${1:-js}" in
  js) compiler="--no-deprecated-js-interop --dart-define=E2E_WASM=false" ;;
  wasm) compiler="--wasm --dart-define=E2E_WASM=true" ;;
  *) echo "usage: tool/e2e_web.sh js|wasm" >&2; exit 64 ;;
esac
port="${CHROMEDRIVER_PORT:-4444}"

"$bin/chromedriver" --port="$port" >chromedriver.log 2>&1 &
driver=$!
trap 'kill "$driver" 2>/dev/null || true' EXIT INT TERM

# A debug build: Flutter's test tools (text entry, the contrast check) need one. The
# release build is checked by `make build-web` and `make web-smoke`.
# The app is served on the port the e2e API allows as a web origin.
# $compiler is a few flags, split on purpose.
# shellcheck disable=SC2086
"$bin/flutter" drive \
  --driver=test_driver/integration_test.dart \
  --target="${E2E_TARGET:-integration_test/e2e_test.dart}" \
  -d web-server \
  --no-web-resources-cdn \
  --browser-name=chrome \
  --chrome-binary="$bin/chrome" \
  --headless \
  --browser-dimension=1600x1024 \
  --web-browser-flag=--disable-component-update \
  --web-browser-flag=--disable-features=NetworkTimeServiceQuerying \
  --web-browser-flag=--disable-features=OptimizationHints \
  --web-browser-flag=--disable-features=MediaRouter \
  --driver-port="$port" \
  --web-port="${E2E_WEB_PORT:?}" \
  --dart-define=API_URL="${E2E_API_URL:?}" \
  --dart-define=E2E_RUN_ID="${E2E_RUN_ID:-local}" \
  $compiler
