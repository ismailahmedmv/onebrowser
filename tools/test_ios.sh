#!/bin/bash
# Builds the iPhone and iPad app and runs its unit and UI tests on a simulator:
#   tools/test_ios.sh         on the newest iPhone simulator
#   tools/test_ios.sh iPad    on the newest iPad simulator
#   tools/test_ios.sh "iPhone 17 Pro"    on the simulator with this exact name
# A second value runs only part of the tests, for example:
#   tools/test_ios.sh iPhone PrivacyBrowserTests    the unit tests
# Needs the engine (tools/build_netcore.sh ios) and xcodegen. Build outputs go
# to a temporary folder that is deleted at the end.
set -euo pipefail
cd "$(dirname "$0")/.."
WANT=${1:-iPhone}
ONLY=()
[[ -z ${2:-} ]] || ONLY=("-only-testing:$2")

(cd ios && xcodegen generate --quiet)

# The last match in the newest iOS version Xcode has.
SIMULATOR=$(xcrun simctl list devices available -j | python3 -c '
import json, re, sys
want = sys.argv[1]
found = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    m = re.search(r"\.iOS-(\d+)-(\d+)", runtime)
    if not m: continue
    for d in devices:
        if d["name"] == want or (want in ("iPhone", "iPad") and d["name"].startswith(want)):
            found.append(((int(m[1]), int(m[2])), d["name"], d["udid"]))
if not found: sys.exit("No simulator called " + want)
newest = max(f[0] for f in found)
version, name, udid = [f for f in found if f[0] == newest][-1]
print(f"{name}, iOS {version[0]}.{version[1]}", file=sys.stderr)
print(udid)' "$WANT")

DERIVED=$(mktemp -d /tmp/onebrowser-ios.XXXXXX)
trap 'rm -rf "$DERIVED"' EXIT
RESULT=0
xcodebuild test -project ios/PrivacyBrowser.xcodeproj -scheme PrivacyBrowser \
  -destination "id=$SIMULATOR" -derivedDataPath "$DERIVED" \
  -resultBundlePath "$DERIVED/tests.xcresult" ${ONLY[@]+"${ONLY[@]}"} -quiet || RESULT=$?
[[ ! -d $DERIVED/tests.xcresult ]] || xcrun xcresulttool get test-results summary --path "$DERIVED/tests.xcresult" || true
exit "$RESULT"
