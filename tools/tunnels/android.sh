#!/bin/bash
# Tests country profiles, Tor and private DNS in the real Android app, on an
# emulator, against test servers on this computer:
#   tools/tunnels/android.sh                    all of TunnelUiTest
#   tools/tunnels/android.sh t06_leaks ...      only these
# GitHub runs this (.github/workflows/tunnels.yml). Needs what
# tools/test_android_ui.sh needs, and Linux with sudo.
set -euo pipefail
cd "$(dirname "$0")/../.."
# shellcheck source=tools/tunnels/lab.sh
source tools/tunnels/lab.sh
SDK=${ANDROID_HOME:?Set ANDROID_HOME to the Android SDK}
BIN=$SDK/cmdline-tools/latest/bin
ADB=$SDK/platform-tools/adb
IMAGE="system-images;android-36;google_apis;x86_64"
APP=app.onebrowser

(cd android && ./gradlew --no-daemon -q :app:assembleDebug :app:assembleDebugAndroidTest)

# 10.0.2.2 is this computer, seen from the emulator: its 127.0.0.1. Not every
# address, because some of GitHub's machines have a service of their own on
# 127.0.0.2:443.
start_lab 10.0.2.2 127.0.0.1 127.0.0.1:53 "$(awk '/^nameserver/ && $2 !~ /^127/ {print $2; exit}' /run/systemd/resolve/resolv.conf):53"

ANDROID_AVD_HOME=$(mktemp -d)
export ANDROID_AVD_HOME
yes 2>/dev/null | "$BIN/sdkmanager" --licenses >/dev/null || true
"$BIN/sdkmanager" --install platform-tools emulator "$IMAGE" >/dev/null
echo no | "$BIN/avdmanager" create avd --force --name tunnels --package "$IMAGE" --device pixel_6 >/dev/null
"$SDK/emulator/emulator" -avd tunnels -no-window -no-audio -no-boot-anim -no-snapshot \
  -gpu swiftshader_indirect -memory 3072 -dns-server 127.0.0.1 >"$LAB_DIR/emulator.log" 2>&1 &
EMULATOR=$!
trap 'kill "$EMULATOR" 2>/dev/null || true' EXIT
for _ in $(seq 120); do
  [[ $("$ADB" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r') == 1 ]] && break
  kill -0 "$EMULATOR" 2>/dev/null || { cat "$LAB_DIR/emulator.log"; exit 1; }
  sleep 5
done
for scale in window_animation_scale transition_animation_scale animator_duration_scale; do
  "$ADB" shell settings put global "$scale" 0
done
"$ADB" shell settings put global private_dns_mode off

# Trust the lab's certificates: once for web pages, once for the engine, which
# is written in Go and reads its own folder.
# adb often drops the connection while it changes between root and not.
become() {
  for _ in $(seq 10); do
    "$ADB" wait-for-device
    [[ $("$ADB" shell id -un 2>/dev/null | tr -d '\r') == "$2" ]] && return
    "$ADB" "$1" >/dev/null 2>&1 || true
    sleep 3
  done
  echo "adb didn't become $2"
  return 1
}
become root root
HASH=$(openssl x509 -inform PEM -subject_hash_old -noout -in "$LAB_DIR/ca.pem")
"$ADB" push "$LAB_DIR/ca.pem" "/data/local/tmp/$HASH.0" >/dev/null
for folder in /data/misc/user/0/cacerts-added /data/misc/keychain/certs-added; do
  "$ADB" shell "mkdir -p $folder && cp /data/local/tmp/$HASH.0 $folder/ && chown -R system:system $folder && chmod 755 $folder && chmod 644 $folder/$HASH.0 && restorecon -R $folder"
done
"$ADB" shell "chmod o+x /data/misc/keychain /data/misc/user /data/misc/user/0; ls -lZ /data/misc/keychain/certs-added"
become unroot shell

"$ADB" install -r -g android/app/build/outputs/apk/debug/app-debug.apk >/dev/null
"$ADB" install -r android/app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk >/dev/null
"$ADB" shell dumpsys webviewupdate | grep -i 'current webview' || true

TESTS=("$@")
if (( ${#TESTS[@]} == 0 )); then
  mapfile -t TESTS < <(grep -o 'fun t[0-9][0-9]_[A-Za-z0-9]*' android/app/src/androidTest/java/app/privacybrowser/TunnelUiTest.kt | cut -c5-)
fi
FAILED=()
for test in "${TESTS[@]}"; do
  echo "::group::$test"
  # Each test starts with an empty app, except the one about restarting it.
  [[ $test == t04_* ]] || "$ADB" shell pm clear $APP >/dev/null
  "$ADB" logcat -c || true
  OUT=$(timeout 1500 "$ADB" shell am instrument -w -r -e lab 1 -e class "app.privacybrowser.TunnelUiTest#$test" \
    $APP.test/androidx.test.runner.AndroidJUnitRunner || true)
  "$ADB" logcat -d -s Tunnels:I | sed -n 's/^.*Tunnels *: //p'
  if ! grep -q '^OK (1 test' <<<"$OUT"; then
    FAILED+=("$test")
    sed -n 's/^INSTRUMENTATION_STATUS: stack=//p' <<<"$OUT" | head -5
    grep -A25 'stack=' <<<"$OUT" | head -40 || tail -20 <<<"$OUT"
    "$ADB" logcat -d -b crash | tail -n 40
  fi
  echo "::endgroup::"
done
echo "Failed: ${FAILED[*]:-none}"
(( ${#FAILED[@]} == 0 ))
