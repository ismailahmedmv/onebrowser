#!/bin/bash
# Takes the phone screenshots for Google Play in the real app, on an emulator:
#   tools/screenshots/android.sh FOLDER
# GitHub runs this (.github/workflows/screenshots.yml). Needs what
# tools/test_android_ui.sh needs, and Linux with sudo, dnsmasq and microsocks.
# Made for GitHub's throwaway machines: it changes /etc/hosts.
set -euo pipefail
OUT=$(mkdir -p "${1:?Say where to put the pictures}" && cd "$1" && pwd)
cd "$(dirname "$0")/../.."
SDK=${ANDROID_HOME:?Set ANDROID_HOME to the Android SDK}
BIN=$SDK/cmdline-tools/latest/bin
ADB=$SDK/platform-tools/adb
IMAGE="system-images;android-36;google_apis;x86_64"
APP=app.onebrowser
WORK=$(mktemp -d)

(cd android && ./gradlew --no-daemon -q :app:assembleDebug :app:assembleDebugAndroidTest)

# The websites, with a certificate from an authority that only this emulator trusts.
mapfile -t NAMES < <(tools/screenshots/sites.py --names)
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=Screenshot test authority" \
  -keyout "$WORK/ca.key" -out "$WORK/ca.pem" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -subj "/CN=${NAMES[0]}" -keyout "$WORK/site.key" -out "$WORK/site.csr" 2>/dev/null
printf 'subjectAltName=%s\nextendedKeyUsage=serverAuth\n' "$(printf 'DNS:%s,' "${NAMES[@]}" | sed 's/,$//')" >"$WORK/site.ext"
openssl x509 -req -in "$WORK/site.csr" -CA "$WORK/ca.pem" -CAkey "$WORK/ca.key" -CAcreateserial -days 2 \
  -extfile "$WORK/site.ext" -out "$WORK/site.pem" 2>/dev/null
sudo python3 tools/screenshots/sites.py "$WORK/site.pem" "$WORK/site.key" >"$WORK/sites.log" 2>&1 &
# Every .example name is this computer: 10.0.2.2 as the emulator sees it.
UPSTREAM=$(awk '/^nameserver/ && $2 !~ /^127/ {print $2; exit}' /run/systemd/resolve/resolv.conf)
sudo dnsmasq --no-daemon --no-resolv --no-hosts --listen-address=127.0.0.1 --bind-interfaces \
  --address=/example/10.0.2.2 --server="$UPSTREAM" >"$WORK/dns.log" 2>&1 &
# The SOCKS5 server behind the "London server" profile looks names up here.
printf '127.0.0.1 %s\n' "${NAMES[@]}" | sudo tee -a /etc/hosts >/dev/null
microsocks -i 127.0.0.1 -p 1080 >"$WORK/socks.log" 2>&1 &
sleep 2
curl -fsS --cacert "$WORK/ca.pem" "https://${NAMES[0]}/" >/dev/null || { cat "$WORK"/*.log; exit 1; }

ANDROID_AVD_HOME=$WORK/avd
mkdir "$ANDROID_AVD_HOME"
export ANDROID_AVD_HOME
yes 2>/dev/null | "$BIN/sdkmanager" --licenses >/dev/null || true
"$BIN/sdkmanager" --install platform-tools emulator "$IMAGE" >/dev/null
echo no | "$BIN/avdmanager" create avd --force --name shots --package "$IMAGE" --device pixel_6 >/dev/null
"$SDK/emulator/emulator" -avd shots -no-window -no-audio -no-boot-anim -no-snapshot \
  -gpu swiftshader_indirect -memory 3072 -dns-server 127.0.0.1 >"$WORK/emulator.log" 2>&1 &
EMULATOR=$!
trap 'kill "$EMULATOR" 2>/dev/null || true' EXIT
for _ in $(seq 120); do
  [[ $("$ADB" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r') == 1 ]] && break
  kill -0 "$EMULATOR" 2>/dev/null || { cat "$WORK/emulator.log"; exit 1; }
  sleep 5
done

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
HASH=$(openssl x509 -subject_hash_old -noout -in "$WORK/ca.pem")
"$ADB" push "$WORK/ca.pem" "/data/local/tmp/$HASH.0" >/dev/null
CERTS=/data/misc/user/0/cacerts-added
"$ADB" shell "mkdir -p $CERTS && cp /data/local/tmp/$HASH.0 $CERTS/ && chown -R system:system $CERTS && chmod 755 $CERTS && chmod 644 $CERTS/$HASH.0 && restorecon -R $CERTS"
become unroot shell

for scale in window_animation_scale transition_animation_scale animator_duration_scale; do
  "$ADB" shell settings put global "$scale" 0
done
"$ADB" shell settings put global private_dns_mode off
# 9:16, as Google Play asks, and a clean status bar with full signs.
"$ADB" shell wm size 1080x1920
"$ADB" shell wm density 420
"$ADB" shell cmd uimode night no
# The emulator's mobile signal is never full, and Google wants full signs or none.
"$ADB" shell settings put secure icon_blacklist mobile
"$ADB" shell settings put global sysui_demo_allowed 1
demo() { "$ADB" shell am broadcast -p com.android.systemui -a com.android.systemui.demo -e command "$@" >/dev/null; }
demo enter
demo clock -e hhmm 1000
demo battery -e level 100 -e plugged false
demo notifications -e visible false

"$ADB" install -r -g android/app/build/outputs/apk/debug/app-debug.apk >/dev/null
"$ADB" install -r android/app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk >/dev/null
"$ADB" shell pm clear $APP >/dev/null
"$ADB" logcat -c || true
RESULT=$(timeout 900 "$ADB" shell am instrument -w -r -e shots 1 -e class app.privacybrowser.StoreScreenshots \
  $APP.test/androidx.test.runner.AndroidJUnitRunner || true)
# Also when a later one failed.
for name in $("$ADB" shell run-as $APP ls files/shots 2>/dev/null | tr -d '\r'); do
  "$ADB" exec-out run-as $APP cat "files/shots/$name" >"$OUT/$name"
done
ls -l "$OUT"
if ! grep -q '^OK (1 test' <<<"$RESULT"; then
  grep -A25 'stack=' <<<"$RESULT" | head -40 || tail -20 <<<"$RESULT"
  "$ADB" logcat -d -b crash | tail -n 40
  cat "$WORK/sites.log" "$WORK/socks.log"
  exit 1
fi
# The sites write down every request that isn't one of their pages: an ad that got through.
if [[ -s $WORK/sites.log ]]; then
  cat "$WORK/sites.log"
  echo "The app let these through, so the pictures would say something untrue."
  exit 1
fi
