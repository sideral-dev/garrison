#!/bin/sh
# Runs the end-to-end tests as a Linux desktop app, against the API at $E2E_API_URL.
# Called by `make e2e-desktop`; it needs the e2e stack.
#
# The app runs under a virtual display, with a session bus and an unlocked keyring
# (the session token lives in the system's secret store).
#
# Single sign-on opens the system browser, and no person is there to sign in. So for
# this run only, the default browser is a stand-in
# (integration_test/support/stand_in_browser.dart) that signs in at the identity
# provider of the local stack and follows the server back to the app's listener. It is
# registered the way a desktop registers a browser: a desktop entry, made the default
# for http and https, in a data and a config folder of this run.
set -eu

bin="${BIN:?}"
frontend=$(pwd)
home=$(mktemp -d)
trap 'rm -rf "$home"' EXIT INT TERM

export XDG_DATA_HOME="$home/data" XDG_CONFIG_HOME="$home/config"
mkdir -p "$XDG_DATA_HOME/applications" "$XDG_CONFIG_HOME"

cat >"$home/browser" <<SCRIPT
#!/bin/sh
cd "$frontend" && exec "$bin/dart" integration_test/support/stand_in_browser.dart "\$1" >>"$frontend/e2e-desktop-browser.log" 2>&1
SCRIPT
chmod +x "$home/browser"
cat >"$XDG_DATA_HOME/applications/garrison-e2e-browser.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=garrison e2e browser
Exec=$home/browser %u
MimeType=x-scheme-handler/http;x-scheme-handler/https;
NoDisplay=true
DESKTOP
cat >"$XDG_CONFIG_HOME/mimeapps.list" <<MIME
[Default Applications]
x-scheme-handler/http=garrison-e2e-browser.desktop
x-scheme-handler/https=garrison-e2e-browser.desktop
MIME
: >e2e-desktop-browser.log

export GARRISON_E2E_BIN="$bin" GARRISON_E2E_API_URL="${E2E_API_URL:?}" GARRISON_E2E_RUN_ID="${E2E_RUN_ID:-local}"
status=0
# The inner command is quoted as a whole: its variables are read inside the session.
# shellcheck disable=SC2016
dbus-run-session -- sh -c '
  printf garrison-e2e | gnome-keyring-daemon --unlock --components=secrets >/dev/null \
    && xvfb-run -a -s "-screen 0 1600x1024x24" "$GARRISON_E2E_BIN/flutter" test integration_test/e2e_test.dart -d linux \
      --dart-define=API_URL="$GARRISON_E2E_API_URL" \
      --dart-define=E2E_RUN_ID="$GARRISON_E2E_RUN_ID" \
      --dart-define=E2E_STAND_IN_BROWSER=true \
      --reporter failures-only
' || status=$?
if [ "$status" -ne 0 ] && [ -s e2e-desktop-browser.log ]; then
  echo "--- the stand-in browser (frontend/e2e-desktop-browser.log)"
  cat e2e-desktop-browser.log
fi
exit "$status"
