#!/bin/sh
# Plays the browser of an Android device for the single sign-on end-to-end test, where
# no person is there to sign in. Started by `make e2e-device` next to the tests, and
# stopped by it.
#
#   tool/e2e_device_browser.sh <device id> <output of the tests>
#
# The test prints which address the browser session opens, and the test runner brings
# that line to this machine with the rest of its output. This script then does here what the device's browser and a person would do
# (integration_test/support/stand_in_browser.dart): it follows the server to the
# identity provider of the local stack, signs in, and follows the server back, which
# ends at `<AUTH_CALLBACK_SCHEME>:/auth/callback?code=...`. That link is handed to the
# device as a browser hands it over: a VIEW intent, which Android gives to the app that
# claims the scheme.
#
# What this does not cover: the page of the provider in the device's own browser, and
# the direct return of an Auth Tab. The device's browser cannot reach the provider of
# the local stack (`authelia.localhost`, a certificate of a local CA).
set -eu

device="${1:?device id}"
output="${2:?output of the tests}"
bin="${BIN:?}"
adb="${ANDROID_HOME:+$ANDROID_HOME/platform-tools/}adb"
app_id="${APP_ID:-dev.sideral.garrison}"
callback_scheme="${AUTH_CALLBACK_SCHEME:-$app_id}"
marker=GARRISON_E2E_BROWSER_SESSION

# One line: the first that names a browser session.
url=""
while [ -z "$url" ]; do
  sleep 1
  url=$(sed -n "s/.*$marker //p" "$output" 2>/dev/null | tr -d '\r' | head -n 1)
done
echo "the app opened $url"
# The browser now covers the app, and a covered app draws no frame: its test would
# wait for ever. Whatever goes wrong from here, the app comes back to the front, where
# the test ends by its own deadline.
back_to_the_app() {
  "$adb" -s "$device" shell am start -n "$app_id/garrison.app.MainActivity" >/dev/null 2>&1 || true
}
handed_over=""
trap '[ -n "$handed_over" ] || back_to_the_app' EXIT
# The device reaches this machine's API as 10.0.2.2; this machine as localhost.
end=$(GARRISON_E2E_API_AS="${E2E_DEVICE_API_URL:?}=${E2E_API_URL:?}" \
  "$bin/dart" integration_test/support/stand_in_browser.dart "$url")
case "$end" in
  "link $callback_scheme:/auth/callback?"*) link=${end#link } ;;
  *) echo "the server did not end at the app's link: $end" >&2; exit 1 ;;
esac
echo "handing the answer to the device"
# The shell of the device gets the link as one word.
"$adb" -s "$device" shell am start -W \
  -a android.intent.action.VIEW -c android.intent.category.BROWSABLE \
  -d "'$link'"
handed_over=yes
