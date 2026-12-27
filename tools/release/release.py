#!/usr/bin/env python3
"""A release for testers, from a version number to every app:

  python3 tools/release/release.py 0.3.0             start it on GitHub
  python3 tools/release/release.py 0.3.0 --dry-run   say what it would do

The same as the button: Actions tab > Release for testers > Run workflow. It
needs `gh` signed in here, and nothing else of this computer.

On GitHub it writes the version into every app, commits that to main, runs the
checks, then builds and tests the phone apps, and the other apps after them.
TestFlight and Google Play's internal testing get theirs as soon as that app's
tests pass. When every app is ready, the
commit gets the tag v0.3.0. No step waits for a person, and nothing here can
reach a public store.

Stopped or failed? Start the same version again. What passed isn't repeated: only
the failed parts run, or everything if main has changed since.
"""

import argparse
import json
import os
import re
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
REPO = "ismailahmedmv/onebrowser"
WAIT = 60  # seconds between two looks
# GitHub ends the job, and its pass, after six hours.
LONGEST = 5.5 * 3600
# A failed run can be continued only while the files its jobs hand on are kept:
# the network engine for one day (ios.yml).
CONTINUE_WITHIN = 20 * 3600
RERUNS_WITHOUT_A_MAC = 4

# The steps, in order. One is a workflow that starts by hand on main and fails if
# something is wrong.
#
# First these. Nothing is built or uploaded until all of them pass.
BEFORE = {
    "Checks": "checks.yml",
    # Their place when they exist:
    # "Security review": "….yml",      a second reader of everything since the last tag
    # "Full release test": "….yml",    every screen and setting, on every app
}
# Then the phone apps, side by side. Android is added in phones().
PHONES = {
    "TestFlight": "testflight.yml",
}
# When those have ended, the other computers' apps, also if a phone app failed: each
# one's result is worth having, and the release is only ready if all of them passed.
OTHERS = {
    "Windows": "windows.yml",
}
PLAY, ANDROID = "play-testing.yml", "android.yml"
# Planned, not made yet. The report says so, so that nobody thinks they were done.
NOT_YET = (
    "security review of what changed (before the builds)",
    "full test of every app (before the builds)",
    "a look at crashes 30 minutes and 24 hours later",
)


class Stop(Exception):
    """Something a person has to know."""


# The version


def windows_version(version: str) -> str:
    """The Store refuses a version that starts with 0, and keeps the fourth part."""
    major, minor, patch = version.split(".")
    return f"{int(major) + 1}.{minor}.{patch}.0"


# File, what is around the version, and how it is written there.
PLACES = (
    ("ios/project.yml", r'(MARKETING_VERSION: ")([^"]+)(")', str),
    ("android/app/build.gradle.kts", r'(versionName = ")([^"]+)(")', str),
    ("netcore/mobile.go", r'(const Version = ")([^"]+)(")', str),
    ("windows/Directory.Build.props", r"(<Version>)([^<]+)(</Version>)", str),
    ("windows/OneBrowser/Package.appxmanifest", r'(<Identity [^>]*\bVersion=")([^"]+)(")', windows_version),
)


def number(version: str) -> tuple[int, ...]:
    return tuple(int(part) for part in version.split("."))


def set_version(root: Path, version: str) -> list[str]:
    """Writes the version everywhere; returns the files that changed."""
    texts = {}
    for name, pattern, form in PLACES:
        text = (root / name).read_text(encoding="utf-8")
        new, found = re.subn(pattern, lambda m, form=form: m[1] + form(version) + m[3], text)
        if found != 1:
            raise Stop(f"{name} has the version in {found} places instead of one. Correct PLACES in tools/release/release.py.")
        if new != text:
            texts[name] = new
    for name, text in texts.items():
        (root / name).write_text(text, encoding="utf-8")
    return list(texts)


def current_version(root: Path) -> str:
    name, pattern, _ = PLACES[0]
    found = re.search(pattern, (root / name).read_text(encoding="utf-8"))
    if not found:
        raise Stop(f"{name} has no version.")
    return found[2]


def check_version(version: str, current: str, tags: list[str]):
    if not re.fullmatch(r"(0|[1-9]\d{0,3})(\.(0|[1-9]\d{0,3})){2}", version):
        raise Stop(f"{version!r} isn't a version. It has three numbers, such as 0.3.0.")
    if f"v{version}" in tags:
        raise Stop(f"Testers already have {version}. Choose a higher version.")
    if number(version) < number(current):
        raise Stop(f"{version} is lower than {current}, the version in the apps now.")


# Git and GitHub


def run(*command: str) -> str:
    done = subprocess.run(command, cwd=ROOT, capture_output=True, text=True)
    if done.returncode:
        raise Stop(f"{' '.join(command[:2])} failed: {' '.join((done.stderr or done.stdout).split())[:400]}")
    return done.stdout.strip()


class GitHub:
    def call(self, path: str, method: str = "GET", body: dict | None = None):
        command = ["gh", "api", "-X", method, f"repos/{REPO}/{path}"]
        if body is not None:
            command += ["--input", "-"]
        done = subprocess.run(command, input=json.dumps(body) if body is not None else None,
                              capture_output=True, text=True)
        if done.returncode:
            raise Stop(f"GitHub didn't answer {path.split('?')[0]}: {' '.join(done.stderr.split())[:300]}")
        return json.loads(done.stdout) if done.stdout.strip() else {}

    def patient(self, path: str):
        """For looking only: hours of waiting shouldn't end with one lost answer."""
        for pause in (5, 30, 120, None):
            try:
                return self.call(path)
            except Stop:
                if pause is None:
                    raise
                time.sleep(pause)

    def main(self) -> str:
        return self.patient("commits/main")["sha"]

    def runs(self, workflow: str, query: str) -> list[dict]:
        return self.patient(f"actions/workflows/{workflow}/runs?event=workflow_dispatch&{query}")["workflow_runs"]

    def run(self, number: int) -> dict:
        return self.patient(f"actions/runs/{number}")

    def jobs(self, number: int) -> list[dict]:
        return self.patient(f"actions/runs/{number}/jobs?per_page=100")["jobs"]

    def start(self, workflow: str, inputs: dict | None = None) -> int:
        answer = self.call(f"actions/workflows/{workflow}/dispatches", "POST",
                           {"ref": "main", "inputs": inputs or {}, "return_run_details": True})
        if not answer.get("workflow_run_id"):
            raise Stop(f"GitHub started {workflow} but didn't say which run it is. Look in the Actions tab.")
        return answer["workflow_run_id"]

    def continue_run(self, number: int):
        self.call(f"actions/runs/{number}/rerun-failed-jobs", "POST")

    def cancel(self, number: int):
        self.call(f"actions/runs/{number}/cancel", "POST")


# Running the steps


def seconds(start: str, end: str | None = None) -> float:
    def moment(text: str) -> datetime:
        return datetime.fromisoformat(text.replace("Z", "+00:00"))
    return ((moment(end) if end else datetime.now(timezone.utc)) - moment(start)).total_seconds()


def no_mac_was_free(jobs: list[dict]) -> bool:
    """GitHub cancels a job that got no computer for 15 minutes. If a person cancelled,
    or anything failed, that is left alone."""
    stopped = [job for job in jobs if job["conclusion"] not in ("success", "skipped", None)]
    waited = [job for job in stopped if job["conclusion"] == "cancelled" and not job.get("runner_id")
              and job.get("completed_at") and 14.5 * 60 <= seconds(job["started_at"], job["completed_at"]) <= 20 * 60]
    # A job that only waited for those has no length.
    others = [job for job in stopped if job not in waited
              and not (job["conclusion"] == "cancelled" and not job.get("runner_id")
                       and job.get("completed_at") and seconds(job["started_at"], job["completed_at"]) < 5)]
    return bool(waited) and not others


class Release:
    def __init__(self, github, commit: str, deadline: float, say=print):
        self.github, self.commit, self.deadline, self.say = github, commit, deadline, say

    def begin(self, name: str, workflow: str) -> dict:
        """The run of this workflow for this commit: a finished or running one if there is one."""
        earlier = self.github.runs(workflow, f"head_sha={self.commit}&per_page=1")
        if earlier:
            run = earlier[0]
            if run["status"] != "completed":
                self.say(f"{name}: already running, {run['html_url']}")
                return run
            if run["conclusion"] == "success":
                self.say(f"{name}: passed before, {run['html_url']}")
                return run
            if seconds(run["created_at"]) < CONTINUE_WITHIN:
                self.github.continue_run(run["id"])
                self.say(f"{name}: running the failed parts again, {run['html_url']}")
                return {**run, "status": "queued", "old_attempt": run["run_attempt"]}
        # A workflow starts on main as it is at that moment.
        if self.github.main() != self.commit:
            raise Stop("main changed during the release. Start the same version again to release what is there now.")
        run = self.github.run(self.github.start(workflow))
        if run["head_sha"] != self.commit:
            self.github.cancel(run["id"])
            raise Stop("main changed during the release. Start the same version again to release what is there now.")
        self.say(f"{name}: started, {run['html_url']}")
        return run

    def finish(self, steps: dict[str, str]) -> dict[str, dict]:
        """Starts the steps side by side and waits for all of them."""
        runs = {}
        for name, workflow in steps.items():
            try:
                runs[name] = self.begin(name, workflow)
            except Stop as stop:
                # The ones that did start still get watched and reported.
                self.say(f"{name}: not started. {stop}")
                runs[name] = {"status": "completed", "conclusion": "not started", "html_url": ""}
        again = dict.fromkeys(steps, 0)
        while waiting := [name for name in steps if runs[name]["status"] != "completed"]:
            if time.time() > self.deadline:
                for name in waiting:
                    runs[name] = {**runs[name], "conclusion": "still running"}
                break
            time.sleep(WAIT)
            for name in waiting:
                before = runs[name]
                after = self.github.run(before["id"])
                # Just after "continue", GitHub can still show how it ended before.
                if after["status"] != "completed" or after["run_attempt"] == before.get("old_attempt"):
                    continue
                runs[name] = after
                if after["conclusion"] == "cancelled" and again[name] < RERUNS_WITHOUT_A_MAC and \
                        no_mac_was_free(self.github.jobs(after["id"])):
                    again[name] += 1
                    self.github.continue_run(after["id"])
                    self.say(f"{name}: GitHub had no free computer for 15 minutes. Trying again.")
                    runs[name] = {**after, "status": "queued", "old_attempt": after["run_attempt"]}
                    continue
                self.say(f"{name}: {after['conclusion']}")
        return runs

    def build(self, phones: dict[str, str]) -> dict[str, dict]:
        """The phone apps, and when those have ended the others."""
        return self.finish(phones) | self.finish(OTHERS)


def phones(github, play: bool) -> tuple[dict[str, str], str]:
    """The phone apps to build, and why Android isn't uploaded if it isn't."""
    if not play:
        return {**PHONES, "Android": ANDROID}, "Google Play was left out this time."
    # The very first upload is the owner's to start: with it, Google also sends whatever
    # is ready in Play Console for review.
    if not github.runs(PLAY, "status=success&per_page=1"):
        return {**PHONES, "Android": ANDROID}, ("Google Play has had no upload from GitHub yet. Start the first one by hand "
                                              "(MAINTENANCE.md, \"Google Play testing\"). After that it is part of every release.")
    return {**PHONES, "Android": PLAY}, ""


# The report


def changes(tags: list[str]) -> list[str]:
    since = f"{tags[0]}..HEAD" if tags else "-30"
    return [line for line in run("git", "log", "--format=%s", "--no-merges", since).splitlines()
            if not line.startswith("Version ")]


def report(version: str, runs: dict[str, dict], notes: list[str], changed: list[str]) -> str:
    done = all(item["conclusion"] == "success" for item in runs.values())
    lines = [f"# One Browser {version}: {'ready for testers' if done else 'not finished'}", ""]
    for name, item in runs.items():
        result = {"success": "passed"}.get(item["conclusion"], item["conclusion"])
        lines.append(f"- {name}: [{result}]({item['html_url']})" if item["html_url"] else f"- {name}: {result}")
    if not done:
        lines += ["", f"Start {version} again to run only what is missing."]
    return "\n".join(lines) + "\n\n" + about(notes, changed)


def about(notes: list[str], changed: list[str]) -> str:
    lines = ["## Good to know", "", *(f"- {note}" for note in notes)]
    if changed:
        lines += ["", "## Changes since the last release", "", *(f"- {line}" for line in changed[:60])]
    return "\n".join(lines) + "\n"


def notes(version: str, android: str) -> list[str]:
    found = [android] if android else []
    keys = (ROOT / "lists/list-keys.txt").read_text(encoding="utf-8")
    if not re.search(r"^[A-Za-z0-9+/]+=*$", keys, re.MULTILINE):
        found.append('The apps have no list keys yet, so phishing warnings don\'t work (MAINTENANCE.md, "Signed lists").')
    found.append(f"The Windows app calls itself {version}, and its Store package {windows_version(version)}, because the "
                 "Store takes no version that starts with 0. The package is in the Windows run, for 7 days.")
    found.append("Not part of a release yet: " + "; ".join(NOT_YET) + ".")
    return found


def tags() -> list[str]:
    """Newest version first."""
    names = [name for name in run("git", "tag", "--list", "v*").splitlines() if re.fullmatch(r"v\d+\.\d+\.\d+", name)]
    return sorted(names, key=lambda name: number(name[1:]), reverse=True)


def release(version: str, play: bool, dry_run: bool) -> int:
    deadline = time.time() + LONGEST
    github = GitHub()
    if not dry_run and run("git", "status", "--porcelain"):
        raise Stop("There are changes here that aren't committed.")
    current, known = current_version(ROOT), tags()
    check_version(version, current, known)
    steps, android = phones(github, play)
    if dry_run:
        print(f"One Browser {version} (the apps say {current} now). Nothing is changed or started.\n")
        for number_, (name, workflow) in enumerate((*BEFORE.items(), *steps.items(), *OTHERS.items()), 1):
            print(f"{number_}. {name}: {workflow}")
        print("\n" + about(notes(version, android), changes(known)))
        return 0

    if run("git", "rev-parse", "HEAD") != github.main():
        raise Stop("This isn't the newest main. Start again.")
    changed = changes(known)
    if files := set_version(ROOT, version):
        run("git", "add", *files)
        run("git", "commit", "-m", f"Version {version}")
        run("git", "push", "origin", "HEAD:refs/heads/main")
        print(f"main is now version {version}")
    doing = Release(github, run("git", "rev-parse", "HEAD"), deadline, lambda text: print(text, flush=True))

    runs = doing.finish(BEFORE)
    if all(item["conclusion"] == "success" for item in runs.values()):
        runs |= doing.build(steps)
        ready = all(item["conclusion"] == "success" for item in runs.values())
    else:
        ready = False
        android = "No app was built, because a check before the builds didn't pass."
    text = report(version, runs, notes(version, android), changed)
    print("\n" + text)
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(summary, "a", encoding="utf-8") as file:
            file.write(text)
    if ready:
        run("git", "tag", f"v{version}")
        run("git", "push", "origin", f"refs/tags/v{version}")
    return 0 if ready else 1


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("version", help="three numbers, such as 0.3.0")
    parser.add_argument("--no-play", action="store_true", help="build Android, but don't send it to Google Play")
    parser.add_argument("--dry-run", action="store_true", help="only say what would happen")
    parser.add_argument("--here", action="store_true", help=argparse.SUPPRESS)  # what release.yml uses
    asked = parser.parse_args()
    if asked.here or asked.dry_run:
        return release(asked.version, not asked.no_play, asked.dry_run)
    run("git", "fetch", "--quiet", "--tags", "origin", "main")
    now = re.search(PLACES[0][1], run("git", "show", f"origin/main:{PLACES[0][0]}"))
    check_version(asked.version, now[2] if now else "0.0.0", tags())
    number_ = GitHub().start("release.yml", {"version": asked.version, "play": "false" if asked.no_play else "true"})
    print(f"Started. Progress and the report: https://github.com/{REPO}/actions/runs/{number_}")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Stop as problem:
        sys.exit(f"{'::error::' if os.environ.get('GITHUB_ACTIONS') else ''}{problem}")
