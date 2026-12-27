#!/bin/bash
# Opens the Mac app and checks its window by clicking and typing in it:
#   tools/test_mac_ui.sh [folder for the pictures it takes]
# It uses the screen, the pointer and the keyboard, so leave the Mac alone while
# it runs. Needs what tools/build_mac.sh fetches; run that first.
set -euo pipefail
cd "$(dirname "$0")/.."
(cd ios && xcodegen generate --quiet)
DERIVED=$(mktemp -d /tmp/onebrowser-mac-ui.XXXXXX)
trap 'rm -rf "$DERIVED"' EXIT

# GitHub's Macs have no Apple account, so there the app is signed for that Mac only.
SIGN=()
[[ -z ${GITHUB_ACTIONS:-} ]] || SIGN=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=)

RESULT=0
xcodebuild test -project ios/PrivacyBrowser.xcodeproj -scheme PrivacyBrowser \
  -destination 'platform=macOS,variant=Mac Catalyst,arch=arm64' -derivedDataPath "$DERIVED" \
  -only-testing:PrivacyBrowserUITests/DesktopLayoutTests -only-testing:PrivacyBrowserUITests/DiagTests \
  -resultBundlePath "$DERIVED/tests.xcresult" ${SIGN[@]+"${SIGN[@]}"} -quiet || RESULT=$?
if [[ -d $DERIVED/tests.xcresult ]]; then
  tools/test_failures.sh "$DERIVED/tests.xcresult" || true
  [[ -z ${1:-} ]] || xcrun xcresulttool export attachments --path "$DERIVED/tests.xcresult" --output-path "$1" || true
fi
exit "$RESULT"
