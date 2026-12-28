#!/usr/bin/env python3
"""Tests of tools/ci.py and tools/junit_summary.py: python3 tools/test_ci.py"""

import contextlib
import io
import tempfile
import unittest
from pathlib import Path

import ci
from junit_summary import summary


def log(*lines: str) -> str:
    return "\n".join("2026-12-28T12:02:39.0101234Z " + line for line in lines)


class Needed(unittest.TestCase):
    def test_each_part(self):
        for files, workflows in (
            (["docs/plan.md", "windows/README.md"], set()),
            (["ios/PrivacyBrowser/Reader/ReaderView.swift"], {ci.CHECKS, ci.IOS}),
            (["android/app/src/main/java/app/privacybrowser/ui/HistoryScreen.kt"], {ci.CHECKS, ci.ANDROID}),
            (["windows/OneBrowser/MainWindow.xaml.cs"], {ci.CHECKS, ci.WINDOWS}),
            (["netcore/server.go"], ci.ALL),
            (["netcore/lab_test.go"], {ci.CHECKS, ci.TUNNELS}),
            (["tools/release/release.py"], {ci.CHECKS}),
            (["lists/list-keys.txt"], ci.APPS | {ci.CHECKS}),
        ):
            self.assertEqual(ci.needed(files), workflows, files)

    def test_what_carries_pages_gets_the_leak_tests(self):
        for name in ("ios/PrivacyBrowser/Networking/TorService.swift", "ios/PrivacyBrowser/Browser/BrowserTab.swift",
                     "android/app/src/main/java/app/privacybrowser/network/AppNetwork.kt",
                     "windows/OneBrowser.Core/Network/NetworkStore.cs"):
            self.assertIn(ci.TUNNELS, ci.needed([name]), name)


class Logs(unittest.TestCase):
    def test_only_the_step_that_failed_and_only_why(self):
        said = ci.failure(log(
            "##[group]Run go test ./...", "http: TLS handshake error from 127.0.0.1:1: remote error: tls: bad certificate",
            "--- FAIL: TestClose (3.21s)", "    safety_test.go:940: stayed open", "ok  \tnetcore/cmd\t0.02s",
            "##[error]Process completed with exit code 1.",
            "##[group]Run node test.mjs", "ok   fine", "WRONG but this step passed"))
        self.assertEqual(said, ["in: go test ./...", "  --- FAIL: TestClose (3.21s)", "      safety_test.go:940: stayed open"])

    def test_a_leak_is_named(self):
        said = ci.failure(log("##[group]Run tools/tunnels/android.sh", "OK    Tab one: no WebRTC", "WRONG Tab two: goes around the profile",
                              "Failed: t06_leaks", "##[error]Process completed with exit code 1."))
        self.assertEqual(said[1:], ["  WRONG Tab two: goes around the profile", "  Failed: t06_leaks"])

    def test_xcode_summary_and_compiler(self):
        said = ci.failure(log("##[group]Run tools/test_ios.sh", "/x/A.swift:3:1: error: no such thing", "Failed: 2 passed, 1 failed, 0 skipped",
                              "", "BrowserUITests/testTabs()", "  No matches found", "Exported 3 attachments", "  File: a.png",
                              "##[error]Process completed with exit code 65."))
        self.assertEqual([line.strip() for line in said[1:]], ["/x/A.swift:3:1: error: no such thing", "Failed: 2 passed, 1 failed, 0 skipped",
                                                               "BrowserUITests/testTabs()", "No matches found"])

    def test_an_unknown_failure_still_says_something(self):
        said = ci.failure(log("##[group]Run x", *(f"line {n}" for n in range(50)), "##[error]Process completed with exit code 1."))
        self.assertEqual(len(said), 1 + ci.LAST)
        self.assertEqual(said[-1], "  line 49")

    def test_long_failures_are_cut(self):
        said = ci.failure(log("##[group]Run x", *(f"WRONG {n}" for n in range(200)), "##[error]Process completed with exit code 1."))
        self.assertEqual(said[-1], "  and 155 more lines")

    def test_counts(self):
        said, odd = ci.counts(log("Passed: 104 passed, 0 failed, 4 skipped", "OK    a", "KNOWN gap", "KNOWN gap", "ok  \tnetcore\t1s"))
        self.assertEqual(said, ["104 tests, 4 skipped", "1 Go packages", "1 checks", "1 known gaps (docs/plan.md)"])
        self.assertEqual(odd, [])


class FakeGitHub:
    def __init__(self, conclusion):
        self.conclusion = conclusion

    def jobs(self, _):
        return [{"id": 1, "name": "Android", "status": "completed", "conclusion": self.conclusion, "runner_id": 1,
                 "started_at": "2026-12-28T12:00:00Z", "completed_at": "2026-12-28T12:10:00Z"}]


class Tell(unittest.TestCase):
    def tell(self, conclusion, text):
        item = {"id": 5, "name": "Tunnel tests", "status": "completed", "conclusion": conclusion, "head_branch": "b",
                "head_sha": "abcdef1234", "html_url": "https://example.test/5"}
        with contextlib.redirect_stdout(io.StringIO()) as out:
            return ci.tell(FakeGitHub(conclusion), item, lambda _: text), out.getvalue()

    def test_passed(self):
        code, out = self.tell("success", log("OK    a", "OK    b"))
        self.assertEqual((code, out.splitlines()[1]), (0, "  passed: Android (2 checks)"))

    def test_green_but_wrong(self):
        for text in ("WRONG a leak", "Passed: 0 passed, 0 failed, 0 skipped", "No test results in x"):
            code, out = self.tell("success", log(text))
            self.assertEqual(code, 1, text)
            self.assertIn("LOOK: ", out)

    def test_cancelled_is_not_a_pass(self):
        self.assertEqual(self.tell("cancelled", "")[0], 1)


class Android(unittest.TestCase):
    def test_summary(self):
        with tempfile.TemporaryDirectory() as folder:
            self.assertIn("No test results", summary(Path(folder)))
            (Path(folder) / "TEST-a.xml").write_text(
                '<testsuite><testcase name="ok" classname="app.A"/><testcase name="off" classname="app.A"><skipped/></testcase>'
                '<testcase name="bad" classname="app.A"><failure message="m">expected 1\n\tat app.A.bad(A.kt:3)</failure></testcase></testsuite>',
                encoding="utf-8")
            self.assertEqual(summary(Path(folder)).splitlines(),
                             ["Failed: 1 passed, 1 failed, 1 skipped", "", "A/bad", "  expected 1", "  at app.A.bad(A.kt:3)"])


if __name__ == "__main__":
    unittest.main()
