#!/bin/bash
# Puts XcodeGen on GitHub's Macs, unless it's there already. The finished
# program, because Homebrew builds it from source on Intel Macs, which takes minutes.
#   tools/get_xcodegen.sh
# On your own Mac: brew install xcodegen
set -euo pipefail
VERSION=2.49.1
SHA256=85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b
if command -v xcodegen > /dev/null; then exit 0; fi
DIR=$(mktemp -d "${RUNNER_TEMP:?only for GitHub}/xcodegen.XXXXXX")
curl -fsSL --retry 3 -o "$DIR/xcodegen.zip" "https://github.com/yonaskolb/XcodeGen/releases/download/$VERSION/xcodegen.zip"
echo "$SHA256  $DIR/xcodegen.zip" | shasum -a 256 -c -
unzip -q "$DIR/xcodegen.zip" -d "$DIR"
echo "$DIR/xcodegen/bin" >> "$GITHUB_PATH"
