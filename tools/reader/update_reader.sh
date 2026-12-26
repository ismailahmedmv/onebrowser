#!/bin/sh
# Rebuilds the Reader View script from Mozilla's Readability (Apache-2.0)
# at a pinned version, for iOS and Android. Run from the repo root:
#   sh tools/reader/update_reader.sh
set -eu
VERSION=0.6.0
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
(cd "$tmp" && npm pack "@mozilla/readability@$VERSION" >/dev/null && tar xzf mozilla-readability-$VERSION.tgz)
out_ios=ios/PrivacyBrowser/Resources/reader.js
out_android=android/app/src/main/assets/reader.js
{
  echo "// Mozilla Readability $VERSION, Apache License 2.0, https://github.com/mozilla/readability"
  cat "$tmp/package/Readability.js"
  cat tools/reader/wrapper.js
} > "$out_ios"
cp "$out_ios" "$out_android"
echo "Wrote $out_ios and $out_android (Readability $VERSION)"
