#!/bin/sh
# Installs the Flutter SDK into .bin/flutter-sdk from its release tag and refuses it
# unless that tag is the pinned commit. The SDK then fetches the Dart SDK and the engine
# builds that this commit names. `.bin/flutter` and `.bin/dart` link into it.
# Usage: scripts/install-flutter.sh <version> <commit>
set -eu

version="${1:?version}"
want="${2:?commit}"

bin="$(cd "$(dirname "$0")/.." && pwd)/.bin"
sdk="$bin/flutter-sdk"

mkdir -p "$bin"
download=$(mktemp -d "$bin/flutter-sdk.download.XXXXXX")
trap 'rm -rf "$download"' EXIT
git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$version" \
  https://github.com/flutter/flutter.git "$download"

got=$(git -C "$download" rev-parse HEAD)
if [ "$got" != "$want" ]; then
  echo "flutter: tag $version is not the pinned commit" >&2
  echo "  want $want" >&2
  echo "  got  $got" >&2
  exit 1
fi

rm -rf "$sdk"
mv "$download" "$sdk"
trap - EXIT
ln -sf flutter-sdk/bin/flutter "$bin/flutter"
ln -sf flutter-sdk/bin/dart "$bin/dart"

# The first run downloads the Dart SDK and builds the tool.
FLUTTER_SUPPRESS_ANALYTICS=true DASH__SUPPRESS_ANALYTICS=true "$sdk/bin/flutter" --suppress-analytics --version >/dev/null
