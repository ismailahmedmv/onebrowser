#!/usr/bin/env python3
"""Turns the results of the iPhone tests into a short report with pictures:
    device_test_report.py tests.xcresult report
Makes report/report.md and report/pictures/. Prints the report as well.
"""
import json
import re
import subprocess
import sys
from pathlib import Path


def xcresult(*words):
    return subprocess.run(["xcrun", "xcresulttool", *words], check=True, capture_output=True, text=True).stdout


def cases(node, found):
    if node.get("nodeType") == "Test Case":
        said = []

        def failures(n):
            if n.get("nodeType") in ("Failure Message", "Skip Message", "Test Case Run Skipped"):
                said.append(n["name"])
            for child in n.get("children", []):
                failures(child)

        failures(node)
        found.append((node.get("nodeIdentifier") or node["name"], node.get("result", "?"), node.get("duration", ""), said))
        return
    for child in node.get("children", []):
        cases(child, found)


def main():
    bundle, out = sys.argv[1], Path(sys.argv[2])
    raw, pictures = out / "raw", out / "pictures"
    pictures.mkdir(parents=True)
    tests = []
    for node in json.loads(xcresult("get", "test-results", "tests", "--path", bundle))["testNodes"]:
        cases(node, tests)
    xcresult("export", "attachments", "--path", bundle, "--output-path", str(raw))

    notes, shots = {}, {}
    for entry in json.loads((raw / "manifest.json").read_text()):
        test = entry["testIdentifier"]
        for item in sorted(entry["attachments"], key=lambda a: a.get("timestamp", 0)):
            file = raw / item["exportedFileName"]
            # "note_0_4F1B….txt": the name the test gave, a number and an ID.
            name = re.sub(r"_\d+_[0-9A-F-]{36}(\.\w+)?$", "", item.get("suggestedHumanReadableName", file.name))
            if name == "note":
                notes.setdefault(test, []).append(file.read_text(errors="replace"))
            elif file.suffix.lower() in (".png", ".jpg", ".jpeg", ".heic"):
                label = re.sub(r"[^\w.-]+", "-", f"{test.split('/')[-1].rstrip('()')}-{len(shots.get(test, [])) + 1}-{name}")
                file.rename(pictures / (label + file.suffix))
                shots.setdefault(test, []).append(label + file.suffix)

    lines = ["# One Browser on a real iPhone", ""]
    results = [t[1] for t in tests]
    lines += [", ".join(f"{results.count(r)} {r.lower()}" for r in sorted(set(results))), ""]
    for test, result, duration, said in tests:
        details = said + notes.get(test, [])
        # The unit tests only when something is wrong.
        if result == "Passed" and not details and test not in shots:
            continue
        lines.append(f"## {result}: {test} ({duration})")
        for text in details:
            text = text.strip()
            # Xcode can list every element on the screen; the rest is in the .xcresult.
            lines += ["- " + (text if len(text) < 1500 else text[:1500] + " ...").replace("\n", "\n  ")]
        if test in shots:
            lines.append(f"- {len(shots[test])} pictures: " + ", ".join(shots[test]))
        lines.append("")
    report = "\n".join(lines)
    (out / "report.md").write_text(report)
    print(report)
    # Names without pictures or notes, such as Xcode's own logs, aren't needed.
    for file in raw.iterdir():
        file.unlink()
    raw.rmdir()


main()
