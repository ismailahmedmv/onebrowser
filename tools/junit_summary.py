#!/usr/bin/env python3
"""Says in a few lines how a run of the Android tests went, and for each test that
failed what went wrong, in the same form as tools/test_failures.sh:

  tools/junit_summary.py FOLDER    a folder with the JUnit files Gradle wrote
"""

import sys
import xml.etree.ElementTree as ET
from pathlib import Path


def summary(folder: Path) -> str:
    passed = skipped = 0
    failed = []
    for path in sorted(folder.rglob("*.xml")):
        for case in ET.parse(path).iter("testcase"):
            bad = case.findall("failure") + case.findall("error")
            if bad:
                text = "\n".join(item.text or item.get("message") or "" for item in bad)
                lines = [line.strip() for line in text.splitlines() if line.strip()]
                failed.append(["", f"{case.get('classname', '').split('.')[-1]}/{case.get('name')}",
                               *("  " + line for line in lines[:25])])
            elif case.find("skipped") is not None:
                skipped += 1
            else:
                passed += 1
    if not passed + skipped + len(failed):
        return f"No test results in {folder}"
    head = f"{'Failed' if failed else 'Passed'}: {passed} passed, {len(failed)} failed, {skipped} skipped"
    return "\n".join([head, *(line for case in failed for line in case)])


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    print(summary(Path(sys.argv[1])))
