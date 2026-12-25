#!/bin/sh
# Installs Chrome for Testing and the chromedriver of the same version into
# .bin/chrome-for-testing and refuses either archive unless its SHA-256 matches.
# `.bin/chrome` and `.bin/chromedriver` start them.
# Usage: scripts/install-chrome.sh <version> <platform> <chrome sha256> <chromedriver sha256>
set -eu

version="${1:?version}"
platform="${2:?platform}"
chrome_sha="${3:?chrome sha256}"
driver_sha="${4:?chromedriver sha256}"

bin="$(cd "$(dirname "$0")/.." && pwd)/.bin"
target="$bin/chrome-for-testing"
base="https://storage.googleapis.com/chrome-for-testing-public/$version/$platform"

mkdir -p "$bin"
download=$(mktemp -d "$bin/chrome-for-testing.download.XXXXXX")
trap 'rm -rf "$download"' EXIT

# fetch <name> <sha256>
fetch() {
  archive="$download/$1.zip"
  curl -sSfL --proto '=https' --tlsv1.2 --max-time 600 -o "$archive" "$base/$1-$platform.zip"
  if command -v sha256sum >/dev/null 2>&1; then
    got=$(sha256sum "$archive" | cut -d ' ' -f 1)
  else
    got=$(shasum -a 256 "$archive" | cut -d ' ' -f 1)
  fi
  if [ "$got" != "$2" ]; then
    echo "$1: checksum mismatch for $base/$1-$platform.zip" >&2
    echo "  want $2" >&2
    echo "  got  $got" >&2
    exit 1
  fi
  unzip -q "$archive" -d "$download"
  rm -f "$archive"
}

fetch chrome "$chrome_sha"
fetch chromedriver "$driver_sha"
rm -rf "$target"
mv "$download" "$target"
trap - EXIT

case "$platform" in
  mac-*) rel="chrome-for-testing/chrome-$platform/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing" ;;
  *) rel="chrome-for-testing/chrome-$platform/chrome" ;;
esac
cat > "$bin/chrome" <<EOF
#!/bin/sh
dir="\$(cd "\$(dirname "\$0")" && pwd)"
exec "\$dir/$rel" "\$@"
EOF
chmod +x "$bin/chrome"
ln -sf "chrome-for-testing/chromedriver-$platform/chromedriver" "$bin/chromedriver"
