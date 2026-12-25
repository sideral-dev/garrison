#!/bin/sh
# Downloads a release binary into .bin/ and refuses it unless its SHA-256 matches.
# Usage: scripts/install-binary.sh <name> <url> <sha256>
set -eu

name="${1:?name}"
url="${2:?url}"
want="${3:?sha256}"

bin="$(cd "$(dirname "$0")/.." && pwd)/.bin"
target="$bin/$name"

mkdir -p "$bin"
download=$(mktemp "$bin/$name.download.XXXXXX")
trap 'rm -f "$download"' EXIT
curl -sSfL --proto '=https' --tlsv1.2 --max-time 300 -o "$download" "$url"

if command -v sha256sum >/dev/null 2>&1; then
  got=$(sha256sum "$download" | cut -d ' ' -f 1)
else
  got=$(shasum -a 256 "$download" | cut -d ' ' -f 1)
fi

if [ "$got" != "$want" ]; then
  echo "$name: checksum mismatch for $url" >&2
  echo "  want $want" >&2
  echo "  got  $got" >&2
  exit 1
fi

chmod +x "$download"
mv -f "$download" "$target"
trap - EXIT
