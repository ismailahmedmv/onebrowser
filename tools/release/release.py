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

Builds are counted from 1 for each version: 0.3.0 (1), 0.3.0 (2), 0.4.0 (1). Every
app says the same. Some stores need a number that never goes back, and get another
one that people don't see in the app (MAINTENANCE.md, "Version and build numbers").

Stopped or failed? Start the same version again. What passed isn't repeated: only
the failed parts run. If main has changed since, everything runs, as the next build
if a store may have the last one.
"""

import argparse
import base64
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
UPLOADS = ("testflight.yml", PLAY)
USE_THE_BUTTON = 'Start "Release for testers" instead, which gives every build its number.'
# Planned, not made yet. The report says so, so that nobody thinks they were done.
NOT_YET = (
    "security review of what changed (before the builds)",
    "full test of every app (before the builds)",
    "a look at crashes 30 minutes and 24 hours later",
)


class Stop(Exception):
    """Something a person has to know."""


# The version


# Builds 1 to 103 went to stores up to this version, and Apple takes only higher ones for it.
OLD_NUMBERS = "0.2.0"


def windows_version(version: str, build: int) -> str:
    """The Store refuses a version that starts with 0, keeps the fourth part for itself,
    and takes each version once. So the third part holds the build too."""
    major, minor, patch = number(version)
    return f"{major + 1}.{minor}.{patch * 100 + build}.0"


def just_version(version: str, build: int) -> str:
    return version


def just_build(version: str, build: int) -> str:
    return str(build)


# File, what is around the number, and how it is written there.
VERSION_PLACE = ("ios/project.yml", r'(MARKETING_VERSION: ")([^"]+)(")', just_version)
BUILD_PLACE = ("ios/project.yml", r'(ONEBROWSER_BUILD: ")([^"]+)(")', just_build)
PLACES = (
    VERSION_PLACE,
    BUILD_PLACE,
    ("android/app/build.gradle.kts", r'(versionName = ")([^"]+)(")', just_version),
    ("android/app/build.gradle.kts", r"(val shortBuild = )(\d+)()", just_build),
    ("netcore/mobile.go", r'(const Version = ")([^"]+)(")', just_version),
    ("windows/Directory.Build.props", r"(<Version>)([^<]+)(</Version>)", lambda version, build: f"{version}.{build}"),
    ("windows/OneBrowser/Package.appxmanifest", r'(<Identity [^>]*\bVersion=")([^"]+)(")', windows_version),
)


def number(version: str) -> tuple[int, ...]:
    return tuple(int(part) for part in version.split("."))


def set_version(root: Path, version: str, build: int) -> list[str]:
    """Writes both numbers everywhere; returns the files that changed."""
    old = {name: (root / name).read_text(encoding="utf-8") for name, *_ in PLACES}
    new = dict(old)
    for name, pattern, form in PLACES:
        new[name], found = re.subn(pattern, lambda m, form=form: m[1] + form(version, build) + m[3], new[name])
        if found != 1:
            raise Stop(f"{name} has {pattern} in {found} places instead of one. Correct PLACES in tools/release/release.py.")
    changed = [name for name in old if new[name] != old[name]]
    for name in changed:
        (root / name).write_text(new[name], encoding="utf-8")
    return changed


def read_version(text: str) -> tuple[str, int]:
    """Version and build in the text of ios/project.yml. Build 0 if it is from before builds were counted like this."""
    version, build = re.search(VERSION_PLACE[1], text), re.search(BUILD_PLACE[1], text)
    if not version:
        raise Stop(f"{VERSION_PLACE[0]} has no version.")
    return version[2], int(build[2]) if build else 0


def current_version(root: Path) -> tuple[str, int]:
    return read_version((root / VERSION_PLACE[0]).read_text(encoding="utf-8"))


def check_version(version: str, current: str):
    if not re.fullmatch(r"(0|[1-9]\d{0,3})\.(0|[1-9]\d{0,3})\.(0|[1-9]\d{0,2})", version) or number(version)[2] > 600:
        raise Stop(f"{version!r} isn't a version. It has three numbers, such as 0.3.0.")
    if number(version) < number(current):
        raise Stop(f"{version} is lower than {current}, the version in the apps now.")
    if number(version) <= number(OLD_NUMBERS):
        raise Stop(f"{OLD_NUMBERS} has builds with the old, higher numbers. Choose a higher version.")


def may_be_in_a_store(github, run: dict) -> bool:
    """Whether this run got as far as sending a build, or still can."""
    return run["status"] != "completed" or any(
        job["name"].startswith("Sign and upload") and job["conclusion"] in ("success", "failure")
        for job in github.jobs(run["id"]))


def next_build(github, version: str, current: tuple[str, int], head: str, since: list[str]) -> int:
    """The build number for this commit. `since` is every commit since the current number
    was written, the newest included. A number that no store can have is used again, so
    that testers see no gaps."""
    if version != current[0]:
        return 1
    build = current[1]
    sent = [run for workflow in UPLOADS for run in github.runs(workflow, "per_page=30") if run["head_sha"] in since]
    # The same commit is the same build: what is missing of it is still to be done.
    if any(run["head_sha"] == head for run in sent) or not any(may_be_in_a_store(github, run) for run in sent):
        return build
    if build >= 99:
        raise Stop(f"{version} has had 99 builds. Choose a higher version.")
    return build + 1


def check_number(github, own_run: int, current: tuple[str, int]):
    """For testflight.yml, before hours of building: Apple takes a number once in each version."""
    if number(current[0]) <= number(OLD_NUMBERS):
        raise Stop(f"{current[0]} can't get another iPhone build. {USE_THE_BUTTON}")
    for earlier in github.runs("testflight.yml", "per_page=30"):
        if earlier["id"] == own_run or not any(
                job["name"].startswith("Sign and upload") and "(Mac)" not in job["name"] and job["conclusion"] == "success"
                for job in github.jobs(earlier["id"])):
            continue
        if read_version(github.file(VERSION_PLACE[0], earlier["head_sha"])) == current:
            raise Stop(f"TestFlight already has {current[0]} ({current[1]}). {USE_THE_BUTTON}")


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

    def file(self, path: str, commit: str) -> str:
        return base64.b64decode(self.patient(f"contents/{path}?ref={commit}")["content"]).decode()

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
                # With other workflows inside it, a run says "failure" when only their jobs were cancelled.
                if after["conclusion"] in ("cancelled", "failure") and again[name] < RERUNS_WITHOUT_A_MAC and \
                        no_mac_was_free(self.github.jobs(after["id"])):
                    again[name] += 1
                    self.github.continue_run(after["id"])
                    self.say(f"{name}: GitHub had no free computer for 15 minutes. Trying again.")
                    runs[name] = {**after, "status": "queued", "old_attempt": after["run_attempt"]}
                    continue
                self.say(f"{name}: {after['conclusion']}")
        return runs

    def build(self, phones: dict[str, str], others: dict[str, str]) -> dict[str, dict]:
        """The phone apps, and when those have ended the others."""
        return self.finish(phones) | self.finish(others)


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


def report(version: str, build: int, runs: dict[str, dict], notes: list[str], changed: list[str]) -> str:
    done = all(item["conclusion"] == "success" for item in runs.values())
    lines = [f"# One Browser {version} ({build}): {'ready for testers' if done else 'not finished'}", ""]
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


def notes(version: str, build: int, android: str) -> list[str]:
    found = [android] if android else []
    keys = (ROOT / "lists/list-keys.txt").read_text(encoding="utf-8")
    if not re.search(r"^[A-Za-z0-9+/]+=*$", keys, re.MULTILINE):
        found.append('The apps have no list keys yet, so phishing warnings don\'t work (MAINTENANCE.md, "Signed lists").')
    found.append(f"Every app calls itself {version} ({build}). TestFlight on a Mac and Play Console also have a number that "
                 f"only goes up, and the Windows package is {windows_version(version, build)}, because the stores want it so.")
    found.append("The Windows package is in the Windows run, for 7 days.")
    found.append("Not part of a release yet: " + "; ".join(NOT_YET) + ".")
    return found


def tags() -> list[str]:
    """Newest first, such as v0.3.0-2: version 0.3.0, build 2."""
    names = [name for name in run("git", "tag", "--list", "v*").splitlines() if re.fullmatch(r"v\d+\.\d+\.\d+-\d+", name)]
    return sorted(names, key=lambda name: number(name[1:].replace("-", ".")), reverse=True)


def since_last_number() -> list[str]:
    """Every commit since the one that wrote the current build number, that one included."""
    written = run("git", "log", "-1", "--format=%H", "-G", "ONEBROWSER_BUILD: ", "--", BUILD_PLACE[0])
    return [written, *run("git", "rev-list", f"{written}..HEAD").splitlines()] if written else []


def only_these(steps: dict[str, str], only: str) -> dict[str, str]:
    return {name: workflow for name, workflow in steps.items() if only in ("", name)}


def release(version: str, play: bool, dry_run: bool, only: str = "") -> int:
    deadline = time.time() + LONGEST
    github = GitHub()
    if not dry_run and run("git", "status", "--porcelain"):
        raise Stop("There are changes here that aren't committed.")
    current, known = current_version(ROOT), tags()
    check_version(version, current[0])
    head = run("git", "rev-parse", "HEAD")
    build = next_build(github, version, current, head, since_last_number())
    tag = f"v{version}-{build}"
    if tag in known:
        raise Stop(f"Testers already have {version} ({build}), and nothing has changed since.")
    steps, android = phones(github, play)
    steps, others = only_these(steps, only), only_these(OTHERS, only)
    if "Android" not in steps:
        android = ""
    if dry_run:
        print(f"One Browser {version} ({build}). The apps say {current[0]} ({current[1]}) now. Nothing is changed or started.\n")
        for number_, (name, workflow) in enumerate((*BEFORE.items(), *steps.items(), *others.items()), 1):
            print(f"{number_}. {name}: {workflow}")
        print("\n" + about(notes(version, build, android), changes(known)))
        return 0

    if head != github.main():
        raise Stop("This isn't the newest main. Start again.")
    changed = changes(known)
    if files := set_version(ROOT, version, build):
        run("git", "add", *files)
        run("git", "commit", "-m", f"Version {version} ({build})")
        run("git", "push", "origin", "HEAD:refs/heads/main")
        print(f"main is now version {version} ({build})")
    doing = Release(github, run("git", "rev-parse", "HEAD"), deadline, lambda text: print(text, flush=True))

    runs = doing.finish(BEFORE)
    if all(item["conclusion"] == "success" for item in runs.values()):
        runs |= doing.build(steps, others)
        ready = all(item["conclusion"] == "success" for item in runs.values())
    else:
        ready = False
        android = "No app was built, because a check before the builds didn't pass."
    text = report(version, build, runs, notes(version, build, android), changed)
    print("\n" + text)
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(summary, "a", encoding="utf-8") as file:
            file.write(text)
    if ready and not only:
        run("git", "tag", tag)
        run("git", "push", "origin", f"refs/tags/{tag}")
    return 0 if ready else 1


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("version", nargs="?", help="three numbers, such as 0.3.0")
    parser.add_argument("--no-play", action="store_true", help="build Android, but don't send it to Google Play")
    parser.add_argument("--only", default="", choices=["", *PHONES, "Android", *OTHERS], help="send only this app")
    parser.add_argument("--dry-run", action="store_true", help="only say what would happen")
    parser.add_argument("--here", action="store_true", help=argparse.SUPPRESS)  # what release.yml uses
    parser.add_argument("--check-number", type=int, metavar="RUN", help=argparse.SUPPRESS)  # what testflight.yml uses
    asked = parser.parse_args()
    if asked.check_number:
        current = current_version(ROOT)
        check_number(GitHub(), asked.check_number, current)
        print(f"One Browser {current[0]} ({current[1]})")
        return 0
    if not asked.version:
        parser.error("which version?")
    if asked.here or asked.dry_run:
        return release(asked.version, not asked.no_play, asked.dry_run, asked.only)
    run("git", "fetch", "--quiet", "--tags", "origin", "main")
    check_version(asked.version, read_version(run("git", "show", f"origin/main:{VERSION_PLACE[0]}"))[0])
    number_ = GitHub().start("release.yml", {"version": asked.version, "only": asked.only or "all",
                                             "play": "false" if asked.no_play else "true"})
    print(f"Started. Progress and the report: https://github.com/{REPO}/actions/runs/{number_}")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Stop as problem:
        sys.exit(f"{'::error::' if os.environ.get('GITHUB_ACTIONS') else ''}{problem}")
