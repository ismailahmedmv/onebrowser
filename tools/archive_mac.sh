#!/bin/bash
# Makes the Mac app as an archive that isn't signed by Apple yet:
#   tools/archive_mac.sh OneBrowser-Mac.xcarchive [build number]
# tools/upload_testflight.sh signs it and sends it to TestFlight. Apart, for the
# same reason as tools/archive_ios.sh. Needs the engine, tor (tools/fetch_tor_mac.sh),
# the Tor country files (tools/fetch_tor_assets.sh) and xcodegen.
set -euo pipefail
cd "$(dirname "$0")/.."
ARCHIVE=${1:?where to put the archive, such as OneBrowser-Mac.xcarchive}
BUILD=${2:-}
stop() { echo "$*" >&2; exit 1; }
[[ -x ios/Frameworks/tor-macos/tor ]] || stop "Run tools/fetch_tor_mac.sh first, or the app has no Tor."

(cd ios && xcodegen generate --quiet)
DERIVED=$(mktemp -d /tmp/onebrowser-mac-archive.XXXXXX)
trap 'rm -rf "$DERIVED"' EXIT
rm -rf "$ARCHIVE"
# Signed for this Mac only ("-"), not unsigned: the signature is what holds the
# sandbox and its permissions, and Apple's signing copies them from there.
xcodebuild archive -project ios/PrivacyBrowser.xcodeproj -scheme PrivacyBrowser \
  -destination 'generic/platform=macOS,variant=Mac Catalyst' -derivedDataPath "$DERIVED" -archivePath "$ARCHIVE" \
  ${BUILD:+"CURRENT_PROJECT_VERSION=$BUILD"} CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= -quiet

# Apple refuses a Mac app with files that only their owner can read.
chmod -R go+rX "$ARCHIVE/Products"

APP=$ARCHIVE/Products/Applications/PrivacyBrowser.app/Contents
info() { plutil -extract "$1" raw "$APP/Info.plist"; }
[[ -f $APP/Info.plist ]] || stop "The archive has no app in it."
for file in PrivacyInfo.xcprivacy list-keys.txt privacy-policy.md licenses.json Tor/geoip; do
  [[ -s $APP/Resources/$file ]] || stop "The app is missing $file."
done
may() { [[ $(codesign -d --entitlements - --xml "$1" 2> /dev/null) == *"$2"* ]] || stop "$1 was signed without $2."; }
may "$APP/MacOS/PrivacyBrowser" com.apple.security.app-sandbox
may "$APP/MacOS/PrivacyBrowser" com.apple.security.network.client
may "$APP/MacOS/tor" com.apple.security.inherit
echo "One Browser for Mac $(info CFBundleShortVersionString) ($(info CFBundleVersion)), built with the $(info DTSDKName) SDK, not signed by Apple yet"
