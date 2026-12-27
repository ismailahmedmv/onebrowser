#!/bin/bash
# Signs the test copy of One Browser, puts it on the iPhone on the cable and
# runs its tests there. Part of the pack that GitHub makes
# (tools/build_device_tests.sh); run it from the unpacked folder:
#   ./test_on_iphone.sh                 everything
#   ./test_on_iphone.sh PrivacyBrowserUITests/DeviceNetworkTests ...   only these tests
#   ./test_on_iphone.sh --remove        takes the test copy off the phone
#   ./test_on_iphone.sh --check         checks the pack, without a phone or an Apple account
# DEVICE=<udid> picks the phone when several are connected.
# It is a separate app, app.coralbrowser ("One Browser Test"). The installed
# One Browser, app.onebrowser, is never touched.
set -euo pipefail
cd "$(dirname "$0")"
HERE=$PWD
APP_ID=app.coralbrowser
RUNNER_ID=$APP_ID.uitests.xctrunner
TEAM=28N8SZTF84
APPS=$HERE/build/Release-iphoneos
APP=$APPS/PrivacyBrowser.app
RUNNER=$APPS/PrivacyBrowserUITests-Runner.app
WORK=$HERE/work
stop() { echo "$*" >&2; exit 1; }
bundle_id() { plutil -extract CFBundleIdentifier raw "$1/Info.plist"; }

[[ -d $APP && -d $RUNNER ]] || stop "The build isn't in $APPS."
[[ $(bundle_id "$APP") == "$APP_ID" && $(bundle_id "$RUNNER") == "$RUNNER_ID" ]] ||
  stop "This build doesn't have the test copy's bundle IDs."

# sign_app <app> <identity> [entitlements]: everything inside first, then the app.
sign_app() {
  local app=$1 identity=$2 entitlements=${3:-}
  while IFS= read -r inner; do
    codesign --force --sign "$identity" --timestamp=none "$inner"
  done < <(find "$app" -mindepth 1 -depth \( -name '*.framework' -o -name '*.dylib' -o -name '*.xctest' -o -name '*.appex' \))
  codesign --force --sign "$identity" --timestamp=none --generate-entitlement-der \
    ${entitlements:+--entitlements "$entitlements"} "$app"
  codesign --verify --deep --strict "$app"
}

if [[ ${1:-} == --check ]]; then
  CHECK=$(mktemp -d)
  trap 'rm -rf "$CHECK"' EXIT
  for app in "$APP" "$RUNNER"; do
    cp -R "$app" "$CHECK/"
    sign_app "$CHECK/$(basename "$app")" -
  done
  echo "The pack can be signed."
  exit 0
fi

mkdir -p "$WORK"
xcrun devicectl list devices --json-output "$WORK/devices.json" > /dev/null
UDID=$(python3 -I - "$WORK/devices.json" "${DEVICE:-}" <<'PY'
import json, sys
devices = json.load(open(sys.argv[1]))["result"]["devices"]
found = []
for d in devices:
    hardware, link = d.get("hardwareProperties", {}), d.get("connectionProperties", {})
    udid = hardware.get("udid", "")
    if sys.argv[2]:
        if udid == sys.argv[2]: found.append(udid)
    elif hardware.get("deviceType") == "iPhone" and link.get("transportType") == "wired":
        found.append(udid)
if len(found) != 1:
    sys.exit(f"Found {len(found)} iPhones on a cable. Connect and unlock one, or set DEVICE=<udid>.")
print(found[0])
PY
)

# Someone else's app with this ID must not be replaced.
installed_name() {
  xcrun devicectl device info apps --device "$UDID" --bundle-id "$1" --json-output "$WORK/apps.json" > /dev/null
  python3 -I -c '
import json, sys
apps = json.load(open(sys.argv[1]))["result"].get("apps", [])
print(apps[0].get("name", "?") if apps else "")' "$WORK/apps.json"
}
NAME=$(installed_name "$APP_ID")
[[ -z $NAME || $NAME == "One Browser Test" ]] || stop "The phone has another app with the ID $APP_ID, called $NAME. Nothing was changed."

remove() {
  [[ -z $(installed_name "$1") ]] || xcrun devicectl device uninstall app --device "$UDID" "$1"
}
if [[ ${1:-} == --remove ]]; then
  remove "$APP_ID"
  remove "$RUNNER_ID"
  echo "The test copy is off the phone."
  exit 0
fi

FREE=$(df -g "$HERE" | awk 'NR == 2 { print $4 }')
((FREE >= ${MIN_FREE_GB:-3})) || stop "Only $FREE GB free. The tests need about 3 GB."

echo "== Signing with team $TEAM"
xcodebuild build -project signer/Signer.xcodeproj -scheme Signer -destination "id=$UDID" \
  -derivedDataPath "$WORK/signer" -allowProvisioningUpdates -quiet
for pair in "SignerApp:$APP:$APP_ID" "SignerRunner:$RUNNER:$RUNNER_ID"; do
  IFS=: read -r stub app id <<< "$pair"
  stub=$(find "$WORK/signer/Build/Products" -maxdepth 2 -name "$stub.app")
  [[ -s $stub/embedded.mobileprovision ]] || stop "Xcode made no profile for $id."
  codesign -d --entitlements - --xml "$stub" > "$WORK/entitlements.plist" 2> /dev/null
  # Nothing the test copy could share with the installed app.
  python3 -I - "$WORK/entitlements.plist" "$TEAM.$id" <<'PY'
import plistlib, sys
e, own = plistlib.load(open(sys.argv[1], "rb")), sys.argv[2]
if e.get("application-identifier") != own:
    sys.exit(f"Signed as {e.get('application-identifier')}, not {own}.")
shared = [k for k in e if "group" in k.lower() or "container" in k.lower()]
if any(k != "keychain-access-groups" or e[k] != [own] for k in shared):
    sys.exit(f"The signature shares data with other apps: {shared}")
PY
  (cd "$WORK" && codesign -d --extract-certificates=cert "$stub" 2> /dev/null)
  identity=$(openssl x509 -inform DER -in "$WORK/cert0" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')
  cp "$stub/embedded.mobileprovision" "$app/embedded.mobileprovision"
  sign_app "$app" "$identity" "$WORK/entitlements.plist"
done
rm -rf "$WORK/signer"

ONLY=()
for test in "$@"; do ONLY+=("-only-testing:$test"); done
RESULTS=$HERE/results/$(date +%Y%m%d-%H%M%S)
mkdir -p "$RESULTS"
echo "== Testing. Keep the phone unlocked and on the cable, and don't touch it."
STATUS=0
xcodebuild test-without-building -xctestrun "$(ls "$HERE"/build/*.xctestrun)" -destination "id=$UDID" \
  -derivedDataPath "$WORK/derived" -resultBundlePath "$RESULTS/tests.xcresult" \
  -test-timeouts-enabled YES -default-test-execution-time-allowance 600 -maximum-test-execution-time-allowance 900 \
  ${ONLY[@]+"${ONLY[@]}"} > "$RESULTS/xcodebuild.log" 2>&1 || STATUS=$?
rm -rf "$WORK/derived"
[[ -d $RESULTS/tests.xcresult ]] || { tail -40 "$RESULTS/xcodebuild.log"; stop "The tests didn't start."; }
python3 -I device_test_report.py "$RESULTS/tests.xcresult" "$RESULTS/report"
echo "Report and pictures: $RESULTS/report. They show pages as seen from this phone's connection, so don't publish them."
exit "$STATUS"
