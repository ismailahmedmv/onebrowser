#!/bin/bash
# Builds and checks the Mac app (Mac Catalyst) in one go, on the Mac:
#   tools/build_mac.sh          build, run the unit tests on the Mac
#   tools/build_mac.sh archive  also make an App Store archive (not uploaded)
# Fetches the engine and tor first if they're missing. Build outputs go to a
# temporary folder that is deleted at the end, because disk space is short.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD

[[ -d ios/Frameworks/Onecore.xcframework/ios-arm64_x86_64-maccatalyst || -d ios/Frameworks/Onecore.xcframework/ios-arm64-maccatalyst ]] \
  || tools/build_netcore.sh ios
[[ -x ios/Frameworks/tor-macos/tor ]] || tools/fetch_tor_mac.sh
tools/fetch_tor_assets.sh --missing
command -v xcodegen >/dev/null || { echo "xcodegen isn't installed: brew install xcodegen"; exit 1; }
(cd ios && xcodegen generate --quiet)

DERIVED=$(mktemp -d /tmp/onebrowser-mac.XXXXXX)
trap 'rm -rf "$DERIVED"' EXIT
DEST='platform=macOS,variant=Mac Catalyst,arch=arm64'

# GitHub's Macs have no Apple account, so there the app is signed for that Mac only.
SIGN=()
if [[ -n ${GITHUB_ACTIONS:-} ]]; then
  SIGN=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=)
  # Such an app gets no keychain. xcodebuild hands this to the tests as NO_KEYCHAIN.
  export TEST_RUNNER_NO_KEYCHAIN=1
fi

# tools/tunnels/mac.sh runs only its own tests.
ONLY=()
for test in ${ONLY_TESTS:-PrivacyBrowserTests}; do ONLY+=("-only-testing:$test"); done

RESULT=0
xcodebuild test -test-iterations 10 -project ios/PrivacyBrowser.xcodeproj -scheme PrivacyBrowser \
  -destination "$DEST" -derivedDataPath "$DERIVED" "${ONLY[@]}" \
  -resultBundlePath "$DERIVED/tests.xcresult" ${SIGN[@]+"${SIGN[@]}"} -quiet || RESULT=$?
[[ ! -d $DERIVED/tests.xcresult ]] || tools/test_failures.sh "$DERIVED/tests.xcresult" || true
[[ $RESULT == 0 ]] || exit "$RESULT"

if [[ ${1:-} == archive ]]; then
  mkdir -p "$ROOT/build"
  xcodebuild archive -project ios/PrivacyBrowser.xcodeproj -scheme PrivacyBrowser \
    -destination 'generic/platform=macOS,variant=Mac Catalyst' -derivedDataPath "$DERIVED" \
    -archivePath "$ROOT/build/OneBrowser-Mac.xcarchive" -quiet
  APP="$ROOT/build/OneBrowser-Mac.xcarchive/Products/Applications/One Browser.app"
  [[ -d $APP ]] || APP=$(find "$ROOT/build/OneBrowser-Mac.xcarchive/Products/Applications" -maxdepth 1 -name '*.app' | head -1)
  echo "Checking the sandbox on the app and on tor:"
  codesign -d --entitlements - "$APP" 2>/dev/null | grep -c app-sandbox
  codesign -d --entitlements - "$APP/Contents/MacOS/tor" 2>/dev/null | grep -c inherit
  echo "Archive: build/OneBrowser-Mac.xcarchive"
fi
echo "Mac build OK."
