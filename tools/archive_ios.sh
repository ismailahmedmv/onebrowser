#!/bin/bash
# Makes the iPhone and iPad app as an archive that isn't signed yet:
#   tools/archive_ios.sh OneBrowser.xcarchive [build number]
# tools/upload_testflight.sh signs it and sends it to TestFlight. Apart, so that
# the Apple key is never on a computer that is also running the libraries' build
# code. Needs the engine (tools/build_netcore.sh ios), the Tor country files
# (tools/fetch_tor_assets.sh) and xcodegen.
set -euo pipefail
cd "$(dirname "$0")/.."
ARCHIVE=${1:?where to put the archive, such as OneBrowser.xcarchive}
BUILD=${2:-}
stop() { echo "$*" >&2; exit 1; }

(cd ios && xcodegen generate --quiet)
# The app's entitlements are part of its signature, so an unsigned archive has
# none, and Apple would sign the app without them.
if grep -q 'CODE_SIGN_ENTITLEMENTS\[sdk=iphone' ios/PrivacyBrowser.xcodeproj/project.pbxproj; then
  stop "The iPhone app has entitlements now. Sign the archive with them first (CODE_SIGN_IDENTITY=- and AD_HOC_CODE_SIGNING_ALLOWED=YES), then take this check out."
fi

DERIVED=$(mktemp -d /tmp/onebrowser-archive.XXXXXX)
trap 'rm -rf "$DERIVED"' EXIT
rm -rf "$ARCHIVE"
xcodebuild archive -project ios/PrivacyBrowser.xcodeproj -scheme PrivacyBrowser \
  -destination 'generic/platform=iOS' -derivedDataPath "$DERIVED" -archivePath "$ARCHIVE" \
  ${BUILD:+"CURRENT_PROJECT_VERSION=$BUILD"} CODE_SIGNING_ALLOWED=NO -quiet

APP=$ARCHIVE/Products/Applications/PrivacyBrowser.app
info() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Info.plist"; }
[[ -f $APP/Info.plist ]] || stop "The archive has no app in it."
[[ $(info CFBundleIdentifier) == app.onebrowser ]] || stop "The archive is of another app: $(info CFBundleIdentifier)"
for file in PrivacyInfo.xcprivacy list-keys.txt privacy-policy.md licenses.json Tor/geoip; do
  [[ -s $APP/$file ]] || stop "The app is missing $file."
done
# Everything the app needs is built into it. App Store Connect refuses
# frameworks that weren't signed in the archive.
NESTED=$(find "$APP" -name '*.framework' -o -name '*.dylib' -o -name '*.appex')
[[ -z $NESTED ]] || stop "The app has code inside it that needs its own signature: $NESTED"
echo "One Browser $(info CFBundleShortVersionString) ($(info CFBundleVersion)), built with the $(info DTSDKName) SDK, not signed yet"
