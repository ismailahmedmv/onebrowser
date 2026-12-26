#!/bin/bash
# Says in a few lines how a run of the iPhone, iPad or Mac tests went, and for
# each test that failed what went wrong and where:
#   tools/test_failures.sh tests.xcresult
# tools/test_ios.sh and tools/build_mac.sh call it.
set -euo pipefail
xcrun xcresulttool get test-results summary --path "$1" | python3 -c '
import json, sys
s = json.load(sys.stdin)
for d in s.get("devicesAndConfigurations", []):
    print(d["device"]["deviceName"], d["device"].get("platform", ""), d["device"].get("osVersion", ""))
print(s["result"] + ":", s["passedTests"], "passed,", s["failedTests"], "failed,", s["skippedTests"], "skipped")'
xcrun xcresulttool get test-results tests --path "$1" | python3 -c '
import json, sys
def walk(node, test=""):
    kind = node.get("nodeType")
    if kind == "Test Case":
        test = node.get("nodeIdentifier") or node["name"]
    elif kind == "Failure Message":
        said.setdefault(test, []).append(node["name"])
    for child in node.get("children", []):
        walk(child, test)
said = {}
for node in json.load(sys.stdin)["testNodes"]:
    walk(node)
for test, messages in said.items():
    print("\n" + test)
    different = list(dict.fromkeys(messages))
    for message in different[:40]:
        print("  " + message)
    if len(different) > 40:
        print(f"  and {len(different) - 40} more")'
