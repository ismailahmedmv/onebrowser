#!/usr/bin/env python3
"""python3 tools/release/test_release.py: the release button without GitHub."""

import shutil
import sys
import tempfile
import time
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import release  # noqa: E402

release.WAIT = 0


def ago(**time_) -> str:
    return (datetime.now(timezone.utc) - timedelta(**time_)).strftime("%Y-%m-%dT%H:%M:%SZ")


def job(conclusion: str, minutes: float = 5, runner: int = 7) -> dict:
    start = datetime(2026, 12, 27, tzinfo=timezone.utc)
    return {"conclusion": conclusion, "runner_id": runner, "started_at": start.isoformat(),
            "completed_at": (start + timedelta(minutes=minutes)).isoformat()}


class Fake:
    """GitHub, with the ends of each workflow's attempts written down beforehand."""

    def __init__(self, ends: dict[str, list[str]], head="abc", earlier=(), waiting_jobs=()):
        self.ends, self.head, self.waiting_jobs = ends, head, list(waiting_jobs)
        self.all = {run["id"]: run for run in earlier}
        self.log = []

    def main(self):
        return self.head

    def runs(self, workflow, query):
        found = [run for run in self.all.values() if run["workflow"] == workflow]
        if "status=success" in query:
            found = [run for run in found if run["conclusion"] == "success"]
        return [dict(run) for run in found[-1:]]

    def start(self, workflow, inputs=None):
        self.log.append(f"start {workflow}")
        number = len(self.all) + 1
        self.all[number] = made(number, workflow, "queued", None, self.head)
        return number

    def run(self, number):
        run = self.all[number]
        if run["status"] == "queued":
            run["status"] = "in_progress"
        elif run["status"] == "in_progress":
            run.update(status="completed", conclusion=self.ends[run["workflow"]].pop(0))
        return dict(run)

    def jobs(self, number):
        return self.waiting_jobs

    def file(self, path, commit):
        return self.files[commit]

    def continue_run(self, number):
        run = self.all[number]
        self.log.append(f"continue {run['workflow']}")
        run.update(status="queued", run_attempt=run["run_attempt"] + 1)

    def cancel(self, number):
        self.log.append(f"cancel {self.all[number]['workflow']}")


def made(number, workflow, status, conclusion, sha="abc", created=None):
    return {"id": number, "workflow": workflow, "status": status, "conclusion": conclusion, "head_sha": sha,
            "run_attempt": 1, "created_at": created or ago(minutes=1), "html_url": f"https://example.com/{number}"}


def finish(fake, *workflows, hours=0.002):
    doing = release.Release(fake, "abc", time.time() + hours * 3600, lambda text: None)
    return {name: run["conclusion"] for name, run in doing.finish({name: name for name in workflows}).items()}


class Versions(unittest.TestCase):
    def test_every_place_gets_it(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            for name, *_ in release.PLACES:
                (root / name).parent.mkdir(parents=True, exist_ok=True)
                shutil.copy(release.ROOT / name, root / name)
            self.assertEqual(len(release.set_version(root, "7.8.9", 12)), len({name for name, *_ in release.PLACES}))
            self.assertEqual(release.current_version(root), ("7.8.9", 12))
            self.assertEqual(release.set_version(root, "7.8.9", 12), [])
            self.assertIn("<Version>7.8.9.12</Version>", (root / "windows/Directory.Build.props").read_text())
            self.assertIn(' Version="8.8.912.0"', (root / "windows/OneBrowser/Package.appxmanifest").read_text())
            self.assertIn('MinVersion="10.0.17763.0"', (root / "windows/OneBrowser/Package.appxmanifest").read_text())

    def test_windows_goes_up_with_it(self):
        rising = [release.number(release.windows_version(*pair)) for pair in
                  (("0.3.0", 1), ("0.3.0", 2), ("0.3.0", 99), ("0.3.1", 1), ("0.9.600", 99), ("1.0.0", 1))]
        self.assertEqual(rising, sorted(set(rising)))
        self.assertLessEqual(max(part for one in rising for part in one), 65535)

    def test_which_versions_are_refused(self):
        release.check_version("0.3.0", "0.2.0")
        release.check_version("0.3.0", "0.3.0")
        release.check_version("0.10.0", "0.9.0")
        for version in ("0.3", "v0.3.0", "0.03.0", "0.3.0\n", "0.3.0-beta", "$(id)", "0.1.9", "0.2.0"):
            with self.assertRaises(release.Stop, msg=version):
                release.check_version(version, "0.2.0")
        with self.assertRaises(release.Stop):
            release.check_version("0.3.0", "0.4.0")


class Builds(unittest.TestCase):
    """Version 0.3.0 (1) was written in commit "one"; "abc" is main now."""

    def build(self, fake, version="0.3.0", since=("one", "abc")):
        return release.next_build(fake, version, ("0.3.0", 1), "abc", list(since))

    def sent(self, sha, conclusion, workflow="testflight.yml", name="Sign and upload (iPhone and iPad)"):
        return Fake({}, earlier=[made(1, workflow, "completed", "failure", sha)],
                    waiting_jobs=[{**job("success"), "name": "Build"}, {**job(conclusion), "name": name}])

    def test_a_new_version_starts_at_one(self):
        self.assertEqual(self.build(self.sent("one", "success"), "0.4.0"), 1)

    def test_the_next_build_after_one_was_sent(self):
        self.assertEqual(self.build(self.sent("one", "success")), 2)
        self.assertEqual(self.build(self.sent("one", "success", "play-testing.yml", "Sign and upload")), 2)
        # Apple may have taken it all the same.
        self.assertEqual(self.build(self.sent("one", "failure")), 2)

    def test_no_gap_if_nothing_was_sent(self):
        self.assertEqual(self.build(Fake({})), 1)
        self.assertEqual(self.build(self.sent("one", "skipped")), 1)
        self.assertEqual(self.build(self.sent("before", "success")), 1)

    def test_the_same_commit_is_the_same_build(self):
        self.assertEqual(self.build(self.sent("abc", "success")), 1)

    def test_one_on_its_way_counts(self):
        self.assertEqual(self.build(Fake({}, earlier=[made(1, "testflight.yml", "in_progress", None, "one")])), 2)

    def test_testflight_alone_stops_at_a_used_number(self):
        fake = self.sent("one", "success")
        text = 'MARKETING_VERSION: "0.3.0"\nONEBROWSER_BUILD: "%s"\n'
        fake.files = {"one": text % 1}
        with self.assertRaises(release.Stop):
            release.check_number(fake, 9, ("0.3.0", 1))
        release.check_number(fake, 9, ("0.3.0", 2))
        release.check_number(fake, 9, ("0.4.0", 1))
        release.check_number(fake, 1, ("0.3.0", 1))  # itself, repeated
        fake.files = {"one": 'MARKETING_VERSION: "0.3.0"\n'}  # from before
        release.check_number(fake, 9, ("0.3.0", 1))
        with self.assertRaises(release.Stop):
            release.check_number(fake, 9, ("0.2.0", 3))
        # The Mac's number never repeats, so its uploads don't count.
        mac = self.sent("one", "success", name="Sign and upload (Mac)")
        release.check_number(mac, 9, ("0.3.0", 1))


class Steps(unittest.TestCase):
    def test_new_ones_start_and_are_waited_for(self):
        fake = Fake({"a.yml": ["success"], "b.yml": ["failure"]})
        self.assertEqual(finish(fake, "a.yml", "b.yml"), {"a.yml": "success", "b.yml": "failure"})
        self.assertEqual(fake.log, ["start a.yml", "start b.yml"])

    def test_what_passed_is_not_repeated(self):
        fake = Fake({}, earlier=[made(1, "a.yml", "completed", "success")])
        self.assertEqual(finish(fake, "a.yml"), {"a.yml": "success"})
        self.assertEqual(fake.log, [])

    def test_a_running_one_is_joined(self):
        fake = Fake({"a.yml": ["success"]}, earlier=[made(1, "a.yml", "in_progress", None)])
        self.assertEqual(finish(fake, "a.yml"), {"a.yml": "success"})
        self.assertEqual(fake.log, [])

    def test_a_failed_one_is_continued_while_its_files_are_kept(self):
        fake = Fake({"a.yml": ["success"]}, earlier=[made(1, "a.yml", "completed", "failure")])
        self.assertEqual(finish(fake, "a.yml"), {"a.yml": "success"})
        self.assertEqual(fake.log, ["continue a.yml"])
        fake = Fake({"a.yml": ["success"]}, earlier=[made(1, "a.yml", "completed", "failure", created=ago(hours=30))])
        self.assertEqual(finish(fake, "a.yml"), {"a.yml": "success"})
        self.assertEqual(fake.log, ["start a.yml"])

    def test_no_free_mac_is_tried_again(self):
        fake = Fake({"a.yml": ["cancelled", "success"]},
                    waiting_jobs=[job("success"), job("cancelled", 15.5, 0), job("cancelled", 0, 0), job("skipped", 0, 0)])
        self.assertEqual(finish(fake, "a.yml"), {"a.yml": "success"})
        self.assertEqual(fake.log, ["start a.yml", "continue a.yml"])
        # What GitHub said of 0.3.0's TestFlight run on 31 December 2026.
        fake = Fake({"a.yml": ["failure", "success"]}, waiting_jobs=[job("success"), job("cancelled", 15.0, 0)])
        self.assertEqual(finish(fake, "a.yml"), {"a.yml": "success"})
        fake = Fake({"a.yml": ["cancelled"] * 9}, waiting_jobs=[job("cancelled", 15.5, 0)])
        self.assertEqual(finish(fake, "a.yml"), {"a.yml": "cancelled"})
        self.assertEqual(fake.log.count("continue a.yml"), release.RERUNS_WITHOUT_A_MAC)

    def test_a_person_who_cancels_is_obeyed(self):
        for jobs in ([job("cancelled", 3, 0)], [job("cancelled", 15.5, 9)], [job("cancelled", 15.5, 0), job("cancelled", 6)]):
            fake = Fake({"a.yml": ["cancelled"]}, waiting_jobs=jobs)
            self.assertEqual(finish(fake, "a.yml"), {"a.yml": "cancelled"})
            self.assertEqual(fake.log, ["start a.yml"])

    def test_nothing_starts_when_main_has_changed(self):
        fake = Fake({}, head="other")
        self.assertEqual(finish(fake, "a.yml"), {"a.yml": "not started"})
        self.assertEqual(fake.log, [])

    def test_a_run_of_other_code_is_cancelled(self):
        fake = Fake({}, head="other")
        fake.main = lambda: "abc"  # main changes between looking and starting
        self.assertEqual(finish(fake, "a.yml"), {"a.yml": "not started"})
        self.assertEqual(fake.log, ["start a.yml", "cancel a.yml"])

    def test_it_stops_waiting_before_github_ends_the_job(self):
        self.assertEqual(finish(Fake({}), "a.yml", hours=-1), {"a.yml": "still running"})

    def test_google_play_joins_after_its_first_upload(self):
        self.assertEqual(release.phones(Fake({}), True)[0]["Android"], "android.yml")
        first = Fake({}, earlier=[made(1, "play-testing.yml", "completed", "success", "old")])
        self.assertEqual(release.phones(first, True), ({**release.PHONES, "Android": "play-testing.yml"}, ""))
        self.assertEqual(release.phones(first, False)[0]["Android"], "android.yml")

    def test_the_phones_go_first_and_one_that_fails_drops_nothing(self):
        fake = Fake({"testflight.yml": ["failure"], "android.yml": ["success"], "windows.yml": ["success"]})
        ended = []
        doing = release.Release(fake, "abc", time.time() + 60, ended.append)
        runs = doing.build(release.phones(fake, False)[0], release.OTHERS)
        self.assertEqual({name: run["conclusion"] for name, run in runs.items()},
                         {"TestFlight": "failure", "Android": "success", "Windows": "success"})
        self.assertEqual(fake.log, ["start testflight.yml", "start android.yml", "start windows.yml"])
        started = next(i for i, text in enumerate(ended) if text.startswith("Windows: started"))
        self.assertLess(max(ended.index("TestFlight: failure"), ended.index("Android: success")), started)

    def test_the_mac_waits_for_the_iphone_and_ipad(self):
        text = (release.ROOT / ".github/workflows/ios.yml").read_text(encoding="utf-8")
        phones, mac = text.split("\n  app:\n")[1].split("\n  mac:\n")
        self.assertIn("""'["iPhone", "iPad"]'""", phones)
        self.assertNotIn("build_mac.sh", phones)
        self.assertIn("needs: [find, engine, app]", mac)
        self.assertIn("build_mac.sh", mac)

    def test_every_step_exists(self):
        for workflow in (*release.BEFORE.values(), *release.PHONES.values(), *release.OTHERS.values(),
                         release.PLAY, release.ANDROID, "release.yml"):
            text = (release.ROOT / ".github/workflows" / workflow).read_text(encoding="utf-8")
            self.assertIn("  workflow_dispatch:", text, workflow)


class Reports(unittest.TestCase):
    def test_it_says_what_did_not_pass(self):
        runs = {"Checks": made(1, "a", "completed", "success"), "Windows": made(2, "b", "completed", "failure")}
        text = release.report("0.3.0", 1, runs, ["A note"], ["A change"])
        self.assertIn("not finished", text)
        self.assertIn("- Windows: [failure](https://example.com/2)", text)
        runs.pop("Windows")
        self.assertIn("ready for testers", release.report("0.3.0", 1, runs, [], []))


if __name__ == "__main__":
    unittest.main()
