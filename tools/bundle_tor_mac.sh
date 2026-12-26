#!/bin/bash
# Xcode build step, Mac app only: copies tor (tools/fetch_tor_mac.sh) into
# the app next to its executable and signs it to run in the app's sandbox.
set -euo pipefail
[[ ${EFFECTIVE_PLATFORM_NAME:-} == "-maccatalyst" ]] || exit 0

SRC="$SRCROOT/Frameworks/tor-macos"
if [[ ! -x $SRC/tor ]]; then
  echo "warning: tor isn't fetched (run tools/fetch_tor_mac.sh), so Tor won't work in this Mac build."
  exit 0
fi
DEST="$TARGET_BUILD_DIR/$EXECUTABLE_FOLDER_PATH"
mkdir -p "$DEST"
cp -f "$SRC/tor" "$DEST/tor"
for lib in "$SRC"/*.dylib; do
  [[ -e $lib ]] || continue
  cp -f "$lib" "$DEST/"
done

IDENTITY=${EXPANDED_CODE_SIGN_IDENTITY:-}
[[ -n $IDENTITY ]] || IDENTITY=-
for lib in "$DEST"/*.dylib; do
  [[ -e $lib ]] || continue
  codesign --force --sign "$IDENTITY" --timestamp=none "$lib"
done
codesign --force --sign "$IDENTITY" --options runtime --timestamp=none \
  --entitlements "$SRCROOT/PrivacyBrowser/Mac/tor-helper.entitlements" "$DEST/tor"
