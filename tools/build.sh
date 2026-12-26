#!/bin/bash
# One command for checks and builds. Run from anywhere in the repo.
#
#   tools/build.sh test       Go engine tests, page-script and WebRTC checks,
#                             Android unit tests (and iOS tests on a Mac)
#   tools/build.sh android    signed Play bundle: android/app/build/outputs/bundle/release/
#                             (needs ONEBROWSER_KS_PASS and the upload key, see MAINTENANCE.md)
#   tools/build.sh ios        archive and upload to TestFlight (Mac with Xcode, see MAINTENANCE.md)
#   tools/build.sh lists      refresh the bundled page scripts and reader script
#                             (blocklists: tools/build_blocklists.py, see docs/blocking.md)
#   tools/build.sh mac        Mac app: build and unit tests (add "archive" for an archive)
#
# Each step prints what it runs; the first failure stops the script.
set -euo pipefail
cd "$(dirname "$0")/.."
WHAT=${1:-test}
step() { printf '\n== %s\n' "$*"; }
have() { command -v "$1" >/dev/null 2>&1; }
mac() { [[ $(uname) == Darwin ]]; }

engine() {
  local target=$1 out
  if [[ $target == ios ]]; then out=ios/Frameworks/Onecore.xcframework; else out=android/app/libs/onecore.aar; fi
  # Rebuild the engine only when netcore/ (code or library versions) or its
  # build script changed since the last build.
  if [[ -e $out && -z $(find netcore tools/build_netcore.sh -newer "$out" \( -name '*.go' -o -name go.mod -o -name go.sum -o -name build_netcore.sh \) -print -quit) ]]; then return; fi
  step "Network engine for $target"
  tools/build_netcore.sh "$target"
}

# Tor's country files aren't committed; without them "exit country" does
# nothing. An empty bridge list leaves no built-in bridges to pick.
tor_assets() {
  step "Tor country files and built-in bridges"
  tools/fetch_tor_assets.sh --missing
}

case $WHAT in
  test)
    step "Network engine tests (Go)"
    (cd netcore && go test ./...)
    step "Open-source licence list matches the code"
    python3 tools/build_licenses.py --check
    if have node; then
      step "Page scripts and WebRTC guard (Chromium)"
      node tools/pagescripts/test.mjs
      node tools/webrtc-guard-test.mjs
    else
      echo "Node isn't installed: page-script checks skipped (brew install node; npm install -g playwright; playwright install chromium)"
    fi
    step "Android unit tests"
    engine android
    (cd android && ./gradlew --no-daemon -q testDebugUnitTest)
    if mac; then
      step "iOS unit tests (simulator)"
      engine ios
      (cd ios && xcodegen generate -q && xcodebuild test -project PrivacyBrowser.xcodeproj -scheme PrivacyBrowser \
        -destination "platform=iOS Simulator,name=${IOS_SIMULATOR:-iPhone 17}" -only-testing:PrivacyBrowserTests -quiet)
    fi
    ;;
  android)
    [[ -n ${ONEBROWSER_KS_PASS:-} ]] || { echo "Set ONEBROWSER_KS_PASS to the upload key's password first."; exit 1; }
    engine android
    tor_assets
    # Uploads the code map to Sentry when the token is there.
    source tools/sentry-env.sh
    step "Play bundle"
    (cd android && ./gradlew --no-daemon :app:bundleRelease)
    ls -lh android/app/build/outputs/bundle/release/*.aab
    ;;
  ios)
    mac || { echo "iOS builds need a Mac with Xcode."; exit 1; }
    engine ios
    tor_assets
    step "Archive"
    ARCHIVE=$(mktemp -d)/OneBrowser.xcarchive
    (cd ios && xcodegen generate -q && xcodebuild archive -project PrivacyBrowser.xcodeproj -scheme PrivacyBrowser \
      -destination 'generic/platform=iOS' -archivePath "$ARCHIVE" -allowProvisioningUpdates -quiet)
    step "Upload to TestFlight"
    cat > "$(dirname "$ARCHIVE")/export.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
</dict></plist>
PLIST
    xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$(dirname "$ARCHIVE")/export.plist" \
      -allowProvisioningUpdates -quiet
    if [[ -r $HOME/.sentry/onebrowser.token ]] && command -v sentry-cli >/dev/null; then
      step "Crash symbols to Sentry"
      if ! tools/upload_ios_symbols.sh "$ARCHIVE"; then
        # The symbols are only in the archive, so it has to stay until they are uploaded.
        mkdir -p build
        KEPT=build/OneBrowser-$(date +%Y-%m-%d-%H%M).xcarchive
        mv "$ARCHIVE" "$KEPT"
        echo "Symbol upload failed; the build itself is fine. Try again, then delete the archive:"
        echo "  tools/upload_ios_symbols.sh $KEPT"
      fi
    fi
    rm -rf "$(dirname "$ARCHIVE")"
    echo "Uploaded. It shows in App Store Connect > TestFlight after processing."
    ;;
  mac)
    mac || { echo "Mac builds need a Mac with Xcode."; exit 1; }
    engine ios
    tools/build_mac.sh "${2:-}"
    ;;
  lists)
    step "Page scripts"
    sh tools/pagescripts/sync.sh
    step "Reader View script"
    sh tools/reader/update_reader.sh
    ;;
  *)
    sed -n '2,12p' "$0"
    exit 1
    ;;
esac
step "Done"
