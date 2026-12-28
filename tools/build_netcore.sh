#!/bin/bash
# Builds the network engine (netcore/) for both apps with gomobile:
#   ios/Frameworks/Onecore.xcframework   (device + simulator + Mac Catalyst)
#   android/app/libs/onecore.aar
# Usage: tools/build_netcore.sh [ios|android|all]
#
# Go's caches go to a temporary folder that is deleted afterwards, because the
# Mac is short of disk space. Needs Go 1.24 or newer (it fetches the exact
# version go.mod asks for), Xcode for iOS, and the Android NDK for Android.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
WHAT=${1:-all}

command -v go >/dev/null || { echo "Go isn't installed: brew install go"; exit 1; }

SCRATCH=$(mktemp -d /tmp/onecore-build.XXXXXX)
trap 'chmod -R u+w "$SCRATCH" 2>/dev/null; rm -rf "$SCRATCH"' EXIT
export GOPATH="$SCRATCH/gopath" GOMODCACHE="$SCRATCH/gopath/pkg/mod" GOCACHE="$SCRATCH/cache"
export GOFLAGS=-trimpath
export PATH="$GOPATH/bin:$PATH"

cd netcore
# Pinned, so a build next year makes the same engine. Update with MAINTENANCE.md.
GOMOBILE=v0.0.0-20261210021432-8278c22f72ca
go install golang.org/x/mobile/cmd/gomobile@$GOMOBILE golang.org/x/mobile/cmd/gobind@$GOMOBILE
gomobile init

if [[ $WHAT == ios || $WHAT == all ]]; then
  mkdir -p "$ROOT/ios/Frameworks"
  rm -rf "$ROOT/ios/Frameworks/Onecore.xcframework"
  # arm64 only: every supported iPhone and iPad, Apple-silicon simulators,
  # and the Mac app (Mac Catalyst on Apple-silicon Macs).
  # INTEL_SIMULATOR=1 adds the simulator of an Intel Mac, for tests only.
  gomobile bind -target="ios/arm64,iossimulator/arm64${INTEL_SIMULATOR:+,iossimulator/amd64},maccatalyst/arm64" -iosversion=17.0 \
    -ldflags="-s -w" -o "$ROOT/ios/Frameworks/Onecore.xcframework" .
  du -sh "$ROOT/ios/Frameworks/Onecore.xcframework"
fi
if [[ $WHAT == android || $WHAT == all ]]; then
  # shellcheck source=tools/android_ndk.sh
  source "$ROOT/tools/android_ndk.sh"
  mkdir -p "$ROOT/android/app/libs"
  # Snowflake's WebRTC (pion) reads Android's network interfaces through
  # github.com/wlynxg/anet, which links into Go's net package. Go 1.23+ refuses
  # that link unless -checklinkname=0 is given. Android only.
  # The function names stay in (no -s): Gradle takes them out of the app and
  # puts them in the Play bundle, so crash reports show where the engine stopped.
  # Google Play wants libraries that work on phones with 16 KB memory pages.
  gomobile bind -target=android/arm64,android/arm,android/amd64 -androidapi 26 \
    -ldflags="-w -checklinkname=0 -extldflags=-Wl,-z,max-page-size=16384" -o "$ROOT/android/app/libs/onecore.aar" .
  rm -f "$ROOT/android/app/libs/onecore-sources.jar"
  du -sh "$ROOT/android/app/libs/onecore.aar"
fi
