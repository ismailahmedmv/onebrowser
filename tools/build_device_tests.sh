#!/bin/bash
# Builds the test copy of the app and all its tests for a real iPhone, not
# signed, and packs them with what a Mac needs to sign and run them:
#   tools/build_device_tests.sh one-browser-iphone-test.tar.gz
# The Mac then runs test_on_iphone.sh from the pack. It needs no Go, no
# source code and no build of its own. Run on GitHub by ios.yml (device: "real
# iPhone"). Needs the engine (tools/build_netcore.sh ios), the Tor country files
# (tools/fetch_tor_assets.sh) and xcodegen.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=${1:?where to put the pack}
stop() { echo "$*" >&2; exit 1; }

WORK=$(mktemp -d /tmp/onebrowser-device.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
(cd ios && xcodegen generate --quiet --spec device-test.yml)
(cd ios/DeviceSigner && xcodegen generate --quiet)

xcodebuild build-for-testing -project ios/PrivacyBrowser.xcodeproj -scheme PrivacyBrowser \
  -destination 'generic/platform=iOS' -derivedDataPath "$WORK/derived" \
  CODE_SIGNING_ALLOWED=NO DEBUG_INFORMATION_FORMAT=dwarf -quiet
# Only to know that the Mac will be able to build it.
xcodebuild build -project ios/DeviceSigner/Signer.xcodeproj -scheme Signer \
  -destination 'generic/platform=iOS' -derivedDataPath "$WORK/signer" CODE_SIGNING_ALLOWED=NO -quiet

PACK=$WORK/one-browser-iphone-test
PRODUCTS=$WORK/derived/Build/Products
mkdir -p "$PACK/build/Release-iphoneos"
cp "$PRODUCTS"/*.xctestrun "$PACK/build/"
cp -R "$PRODUCTS"/Release-iphoneos/*.app "$PACK/build/Release-iphoneos/"
# Both apps need Apple's test libraries inside. Xcode leaves them out of a
# build that isn't signed, so put in what is missing.
DEVELOPER=$(xcode-select -p)/Platforms/iPhoneOS.platform/Developer
for app in "$PACK"/build/Release-iphoneos/*.app; do
  mkdir -p "$app/Frameworks"
  for library in "$DEVELOPER"/Library/Frameworks/{XCTest,XCUIAutomation,Testing}.framework \
    "$DEVELOPER"/Library/Frameworks/_Testing_*.framework \
    "$DEVELOPER"/Library/PrivateFrameworks/{XCTestCore,XCTestSupport,XCTAutomationSupport,XCUnit}.framework \
    "$DEVELOPER"/usr/lib/{libXCTestBundleInject,libXCTestSwiftSupport,lib_TestingInterop}.dylib; do
    [[ -e $library ]] || { echo "This Xcode has no $(basename "$library")"; continue; }
    [[ -e $app/Frameworks/$(basename "$library") ]] || { cp -R "$library" "$app/Frameworks/"; echo "Added $(basename "$library") to $(basename "$app")"; }
  done
  # Only for building against them.
  find "$app/Frameworks" \( -name Headers -o -name Modules -o -name '*.tbd' \) -prune -exec rm -rf {} +
done
mkdir "$PACK/signer"
cp -R ios/DeviceSigner/Signer.xcodeproj ios/DeviceSigner/main.m "$PACK/signer/"
cp tools/test_on_iphone.sh tools/device_test_report.py "$PACK/"
git rev-parse HEAD > "$PACK/commit.txt"

# Only the test copy may be in here, never the real app's ID.
for app in "$PACK"/build/Release-iphoneos/*.app; do
  id=$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")
  echo "$(basename "$app"): $id, $(du -sh "$app" | cut -f1)"
  case $id in
    app.coralbrowser | app.coralbrowser.uitests.xctrunner) ;;
    *) stop "Unexpected bundle ID $id" ;;
  esac
done
[[ $(ls "$PACK"/build/*.xctestrun | wc -l) -eq 1 ]] || stop "Expected one .xctestrun file."
for app in "$PACK"/build/Release-iphoneos/*.app; do
  echo "In $(basename "$app"): $(ls "$app/Frameworks" "$app/PlugIns" | tr '\n' ' ')"
  for binary in "$app/$(plutil -extract CFBundleExecutable raw "$app/Info.plist")" "$app"/PlugIns/*.xctest/*Tests; do
    otool -L "$binary" | grep -E '@rpath|Developer' || true
  done
done
"$PACK/test_on_iphone.sh" --check

tar -czf "$OUT" -C "$WORK" one-browser-iphone-test
echo "Pack: $(du -h "$OUT" | cut -f1), unpacked $(du -sh "$PACK" | cut -f1)"
