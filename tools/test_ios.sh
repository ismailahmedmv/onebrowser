#!/bin/bash
# Builds the iPhone and iPad app and runs its unit and UI tests on a simulator:
#   tools/test_ios.sh         on the newest iPhone simulator
#   tools/test_ios.sh iPad    on the newest iPad simulator
#   tools/test_ios.sh "iPhone 17 Pro"    on the simulator with this exact name
# More values run only those tests, for example:
#   tools/test_ios.sh iPhone PrivacyBrowserTests    the unit tests
#   tools/test_ios.sh iPhone PrivacyBrowserUITests/AccessibilityAuditTests/testShields
# SPEC=device-test.yml tests the copy for real iPhones, with the tests in
# ios/DeviceTests, and REPORT=folder keeps their notes and pictures.
# Needs the engine (tools/build_netcore.sh ios) and xcodegen. Build outputs go
# to a temporary folder that is deleted at the end.
set -euo pipefail
cd "$(dirname "$0")/.."
WANT=${1:-iPhone}
ONLY=()
for test in "${@:2}"; do ONLY+=("-only-testing:$test"); done

(cd ios && xcodegen generate --quiet --spec "${SPEC:-project.yml}")

# The last match in the newest iOS version Xcode has.
SIMULATOR=$(xcrun simctl list devices available -j | python3 -c '
import json, re, sys
want = sys.argv[1]
# "iPhone" is one with a number, such as iPhone 17 Pro, not a special model.
KINDS = {"iPhone": r"iPhone \d", "iPad": r"iPad"}
found = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    m = re.search(r"\.iOS-(\d+)-(\d+)", runtime)
    if not m: continue
    for d in devices:
        if d["name"] == want or (want in KINDS and re.match(KINDS[want], d["name"])):
            found.append(((int(m[1]), int(m[2])), d["name"], d["udid"]))
if not found: sys.exit("No simulator called " + want)
newest = max(f[0] for f in found)
version, name, udid = [f for f in found if f[0] == newest][-1]
print(f"{name}, iOS {version[0]}.{version[1]}", file=sys.stderr)
print(udid)' "$WANT")

# tools/tunnels/ios.sh gets the simulator ready first.
[[ -z ${PREPARE_SIMULATOR:-} ]] || "$PREPARE_SIMULATOR" "$SIMULATOR"

DERIVED=$(mktemp -d /tmp/onebrowser-ios.XXXXXX)
trap 'rm -rf "$DERIVED"' EXIT
FLAGS=(-project ios/PrivacyBrowser.xcodeproj -scheme PrivacyBrowser
  -destination "id=$SIMULATOR" -derivedDataPath "$DERIVED" -quiet)
# Built before the simulator starts, so that the two don't slow each other down.
xcodebuild build-for-testing "${FLAGS[@]}"
xcrun simctl bootstatus "$SIMULATOR" -b > /dev/null
RESULT=0
xcodebuild test-without-building "${FLAGS[@]}" \
  -resultBundlePath "$DERIVED/tests.xcresult" ${ONLY[@]+"${ONLY[@]}"} || RESULT=$?
[[ ! -d $DERIVED/tests.xcresult ]] || tools/test_failures.sh "$DERIVED/tests.xcresult" || true
[[ -z ${REPORT:-} || ! -d $DERIVED/tests.xcresult ]] || python3 -I tools/device_test_report.py "$DERIVED/tests.xcresult" "$REPORT" || true
exit "$RESULT"
