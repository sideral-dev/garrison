#!/bin/sh
# Checks local prerequisites. Exit 1 when something required is missing.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
failed=0

ok()   { printf '  ok       %-18s %s\n' "$1" "$2"; }
miss() { printf '  MISSING  %-18s %s\n' "$1" "$2"; failed=1; }
skip() { printf '  optional %-18s %s\n' "$1" "$2"; }

# version_ge <have> <want>
version_ge() {
  [ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -n 1)" = "$2" ]
}

# need <label> <command> <minimum version> <how to install>
need() {
  if ! command -v "$2" >/dev/null 2>&1; then
    miss "$1" "$4"
    return
  fi
  have=$("$2" $5 2>/dev/null | grep -Eo '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -n 1)
  if version_ge "${have:-0}" "$3"; then
    ok "$1" "$have"
  else
    miss "$1" "found $have, need >= $3. $4"
  fi
}

echo "required:"
need git git 2.40 "install git" --version
need go go 1.27 "install Go from https://go.dev/dl" version
need openssl openssl 3.0 "install openssl" version
need make make 3.81 "install make" --version
need jq jq 1.6 "install jq" --version
need curl curl 7.76 "install curl" --version
need unzip unzip 6.0 "install unzip" -v

if engine=$("$root/scripts/container-engine.sh" 2>/dev/null); then
  if "$engine" compose version >/dev/null 2>&1; then
    ok "container engine" "$engine (compose available)"
  else
    miss "container engine" "$engine is running but '$engine compose' does not work; install the compose plugin"
  fi
else
  miss "container engine" "start docker, or run: podman machine start"
fi

if [ -x "$root/.bin/lefthook" ] && [ -x "$root/.bin/gitleaks" ]; then
  ok "pinned tools" ".bin/"
else
  miss "pinned tools" "run: make setup"
fi

# The Go and Dart tools send no usage data (AGENTS.md, "Network"). Both settings are
# per user, outside the repo; `make setup` writes them.
case "$(go env GOTELEMETRY 2>/dev/null)" in
  off) ok "Go telemetry" "off" ;;
  *) miss "Go telemetry" "run: make setup (or: go telemetry off)" ;;
esac
if grep -qs '^reporting=0' "$HOME/.dart-tool/dart-flutter-telemetry.config"; then
  ok "Dart analytics" "off"
else
  miss "Dart analytics" "run: make setup (or: .bin/dart --disable-analytics)"
fi

# The Flutter SDK is one of the pinned tools; no Flutter or Dart of the system is used.
if [ -x "$root/.bin/flutter" ]; then
  ok "Flutter SDK" "$(sed -n 's/.*"flutterVersion": "\(.*\)".*/\1/p' "$root/.bin/flutter-sdk/bin/cache/flutter.version.json" 2>/dev/null) (.bin/flutter)"
else
  miss "Flutter SDK" "run: make setup"
fi

echo "optional (Android, make dev-android):"
java_home="${JAVA_HOME:-}"
if [ -z "$java_home" ] && [ -d /opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home ]; then
  java_home=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home
fi
if [ -n "$java_home" ] && [ -x "$java_home/bin/java" ]; then
  skip "JDK" "$("$java_home/bin/java" -version 2>&1 | head -n 1) ($java_home)"
else
  skip "JDK" "not found: install JDK 17 and set JAVA_HOME"
fi
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
if [ -z "$sdk" ]; then
  for candidate in /opt/homebrew/share/android-commandlinetools "$HOME/Library/Android/sdk" "$HOME/Android/Sdk"; do
    if [ -d "$candidate/platforms" ]; then sdk="$candidate"; break; fi
  done
fi
if [ -n "$sdk" ] && [ -d "$sdk/platforms" ]; then
  skip "Android SDK" "$sdk (platforms: $(ls "$sdk/platforms" | tr '\n' ' '))"
else
  skip "Android SDK" "not found: install it and set ANDROID_HOME"
fi

echo "optional (desktop and iOS, make dev-desktop):"
case "$(uname -s)" in
  Darwin)
    if xcodebuild -version >/dev/null 2>&1; then
      skip "Xcode" "$(xcodebuild -version 2>/dev/null | head -n 1)"
    else
      skip "Xcode" "not found: macOS and iOS builds need Xcode, not only the command line tools"
    fi
    ;;
  Linux)
    if pkg-config --exists gtk+-3.0 libsecret-1 webkit2gtk-4.1 libsoup-3.0 2>/dev/null; then
      skip "Linux desktop" "GTK 3, libsecret, WebKitGTK 4.1 and libsoup 3 development files found"
    else
      skip "Linux desktop" "not found: install clang cmake ninja-build pkg-config libgtk-3-dev libsecret-1-dev libwebkit2gtk-4.1-dev libsoup-3.0-dev"
    fi
    ;;
esac

if [ "$failed" -ne 0 ]; then
  echo "doctor: fix the MISSING items above"
  exit 1
fi
echo "doctor: ok"
