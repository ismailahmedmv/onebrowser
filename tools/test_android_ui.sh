#!/bin/bash
# Runs the Android UI and accessibility tests on an emulator it starts itself,
# with no window:
#   tools/test_android_ui.sh
# Needs the Android SDK's command-line tools and the engine
# (tools/build_netcore.sh android). GitHub runs this; on the Mac, starting an
# emulator in Android Studio and tools/release/check.sh do the same.
set -euo pipefail
cd "$(dirname "$0")/.."
SDK=${ANDROID_HOME:?Set ANDROID_HOME to the Android SDK}
BIN=$SDK/cmdline-tools/latest/bin
case $(uname -m) in arm64|aarch64) ABI=arm64-v8a ;; *) ABI=x86_64 ;; esac
IMAGE="system-images;android-36;google_apis;$ABI"
NAME=onebrowser-tests
# Its own folder, because avdmanager and the emulator don't always look in the same one.
ANDROID_AVD_HOME=$(mktemp -d)
export ANDROID_AVD_HOME

yes 2>/dev/null | "$BIN/sdkmanager" --licenses >/dev/null || true
"$BIN/sdkmanager" --install platform-tools emulator "$IMAGE" >/dev/null
echo no | "$BIN/avdmanager" create avd --force --name "$NAME" --package "$IMAGE" --device pixel_6 >/dev/null
"$SDK/emulator/emulator" -avd "$NAME" -no-window -no-audio -no-boot-anim -no-snapshot \
  -gpu swiftshader_indirect -memory 3072 >"${TMPDIR:-/tmp}/emulator.log" 2>&1 &
EMULATOR=$!
ADB=$SDK/platform-tools/adb
trap 'kill "$EMULATOR" 2>/dev/null || true; wait "$EMULATOR" 2>/dev/null || true; rm -rf "$ANDROID_AVD_HOME"' EXIT

for _ in $(seq 120); do
  [[ $("$ADB" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r') == 1 ]] && break
  kill -0 "$EMULATOR" 2>/dev/null || { cat "${TMPDIR:-/tmp}/emulator.log"; exit 1; }
  sleep 5
done
[[ $("$ADB" shell getprop sys.boot_completed | tr -d '\r') == 1 ]] || { echo "The emulator didn't start in 10 minutes."; exit 1; }
for scale in window_animation_scale transition_animation_scale animator_duration_scale; do
  "$ADB" shell settings put global "$scale" 0
done

RESULT=0
(cd android && ./gradlew --no-daemon :app:connectedDebugAndroidTest) || RESULT=$?
# What went wrong in each test that failed.
(( RESULT == 0 )) || find android/app/build/outputs/androidTest-results -name '*.xml' -exec \
  python3 -c '
import sys, xml.etree.ElementTree as ET
for path in sys.argv[1:]:
    for case in ET.parse(path).iter("testcase"):
        for bad in case.findall("failure") + case.findall("error"):
            print("\n" + case.get("name") + ":", *(bad.text or "").splitlines()[:25], sep="\n  ")' {} +
# A crash in the app itself, if there was one.
"$ADB" logcat -d -b crash | tail -n 60 || true
exit "$RESULT"
