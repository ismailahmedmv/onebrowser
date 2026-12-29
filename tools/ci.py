#!/usr/bin/env python3
"""Runs the tests on GitHub and says in a few lines how they went, so that nobody
has to choose workflows by hand or read their logs:

  tools/ci.py start             start the workflows that this branch's changes need
  tools/ci.py start --dry-run   only say which ones
  tools/ci.py start --also tunnels.yml    and this one
  tools/ci.py result            the newest runs of this branch's last commit
  tools/ci.py result 123456789  this run (or several)
  tools/ci.py again 123456789   repeat only the jobs that failed

"start" compares the pushed branch with main. What already ran or is running for
the same commit isn't started twice. The phone apps go first: Windows starts when
they have ended, so run "start" again then.

"result" ends with 0 if everything passed, 1 if something failed and 2 if something
hasn't finished. The whole log of a job that failed is kept in a temporary folder.

Needs `gh` signed in, and nothing else of this computer.
"""

import argparse
import re
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "release"))
from release import REPO, GitHub, Stop, no_mac_was_free, run  # noqa: E402

CHECKS, ANDROID, IOS, WINDOWS, TUNNELS = "checks.yml", "android.yml", "ios.yml", "windows.yml", "tunnels.yml"
APPS = {ANDROID, IOS, WINDOWS}
ALL = APPS | {CHECKS, TUNNELS}

# What a changed file needs. The first line that fits counts.
NEEDS = (
    (r"\.md$|^docs/|^design/|^LICENSE$|^\.gitignore$|^\.github/dependabot\.yml$", set()),
    (r"^netcore/lab_test\.go$|^tools/tunnels/|^\.github/workflows/tunnels\.yml$", {CHECKS, TUNNELS}),
    (r"^netcore/|^tools/(build_netcore|fetch_tor_assets)\.sh$", ALL),
    (r"^android/|^tools/(\w*android\w*\.sh|junit_summary\.py)$|^\.github/workflows/android\.yml$", {CHECKS, ANDROID}),
    (r"^ios/|^tools/(\w*(ios|mac)\w*\.sh|test_failures\.sh|get_xcodegen\.sh|tor-mac\.lock)$|^\.github/workflows/ios\.yml$", {CHECKS, IOS}),
    (r"^windows/|^tools/(\w*windows\w*\.ps1|tor-windows\.lock)$|^\.github/workflows/windows\.yml$", {CHECKS, WINDOWS}),
    (r"^tools/screenshots/|^\.github/workflows/screenshots\.yml$", {CHECKS, "screenshots.yml"}),
    # The apps have their own copies of the page scripts, in android/ and ios/.
    # Windows takes them from here.
    (r"^tools/pagescripts/\S+\.js$", {CHECKS, WINDOWS}),
    (r"^tools/|^\.github/workflows/", {CHECKS}),
    # Anything else goes into every app.
    (r"", APPS | {CHECKS}),
)
# In the apps: whatever decides how a page's requests travel. Those need the leak tests.
ROUTES = re.compile(r"^(android|ios|windows)/.*((?i:network|profile|tunnel|proxy|dns|webrtc|browsertab|"
                    r"tabmanager|tabsession|tabstore|download)|Tor[A-Z.]|/[Tt]or/)")


def needed(files: list[str]) -> set[str]:
    found = set()
    for name in files:
        found |= next(needs for pattern, needs in NEEDS if re.search(pattern, name))
        if ROUTES.search(name):
            found.add(TUNNELS)
    return found


def inputs(workflow: str, files: list[str]) -> dict:
    if workflow == CHECKS and any(name.endswith("cookie-banners.js") for name in files):
        return {"real_sites": "true"}
    return {}


# Reading a log

STAMP = re.compile(r"^\ufeff?\d{4}-\d\d-\d\dT[\d:.]+Z ?")
COLOR = re.compile(r"\x1b\[[\d;]*[A-Za-z]")
# A line that says what went wrong, and how many of the lines after it belong to it.
TELLS = (
    (re.compile(r"^Failed: \d+ passed"), 40),       # test_failures.sh, junit_summary.py
    (re.compile(r"^--- FAIL: "), 8),                 # Go
    (re.compile(r"^(panic: |fatal error: )|DATA RACE"), 12),
    (re.compile(r"^\* What went wrong:"), 8),        # Gradle
    (re.compile(r"FATAL EXCEPTION"), 10),            # a crash in the Android app
    (re.compile(r"\[FAIL\]"), 8),                    # .NET
    (re.compile(r"^Vulnerability #"), 8),            # govulncheck
    (re.compile(r"^\s*(WRONG |FAIL |Failed: )"), 0),   # the tunnel tests, the page scripts
    (re.compile(r"(^(\S*: )?|:\d+: |: )(fatal )?error( [A-Z]+\d+)?: "), 0),   # compilers
    (re.compile(r"^e: "), 0),                        # Kotlin
    (re.compile(r"^##\[error\](?!Process completed)"), 0),
)
# Where a block ends early.
OTHER = re.compile(r"^(--- |OK +|ok +|\* Try:|##\[|=== |Exported \d+ )")
# The engine's tests make bad connections on purpose.
NOISE = re.compile(r"http: TLS handshake error from")
MOST, WIDEST, LAST = 45, 400, 15


def clean(log: str) -> list[str]:
    return [COLOR.sub("", STAMP.sub("", line)).rstrip() for line in log.splitlines()]


def steps(lines: list[str]) -> list[tuple[str, list[str]]]:
    """The log in parts, one for each step: what it ran, and what that said."""
    found = [("setting up", [])]
    for line in lines:
        if line.startswith("##[group]Run "):
            found.append((line[len("##[group]Run "):], []))
        else:
            found[-1][1].append(line)
    return found


def wrong(lines: list[str]) -> list[str]:
    """The lines of a failed step that say why."""
    end = next((i for i, line in enumerate(lines) if line.startswith("##[error]")), len(lines) - 1)
    lines = [line for line in lines[:end + 1] if not NOISE.search(line) and not line.startswith("##[error]Process completed")]
    kept, i = [], 0
    while i < len(lines):
        after = next((after for tell, after in TELLS if tell.search(lines[i])), None)
        if after is None:
            i += 1
            continue
        kept.append(lines[i])
        i += 1
        while after and i < len(lines) and not OTHER.search(lines[i]):
            kept.append(lines[i])
            after -= 1
            i += 1
    kept = list(dict.fromkeys(line[:WIDEST] for line in kept if line.strip()))
    if not kept:
        kept = [line[:WIDEST] for line in lines if line.strip()][-LAST:]
    if len(kept) > MOST:
        kept = [*kept[:MOST], f"and {len(kept) - MOST} more lines"]
    return kept


def failure(log: str) -> list[str]:
    said = []
    for name, lines in steps(clean(log)):
        if any(line.startswith("##[error]") for line in lines):
            said += [f"in: {name[:120]}", *("  " + line for line in wrong(lines))]
    return said or [line[:WIDEST] for line in clean(log) if line.strip()][-LAST:]


def counts(log: str) -> tuple[list[str], list[str]]:
    """How much a job that passed has tested, and what is odd about it."""
    said, odd = [], []
    lines = clean(log)
    for line in lines:
        if found := re.match(r"Passed: (\d+) passed, 0 failed, (\d+) skipped", line):
            said.append(f"{found[1]} tests" + (f", {found[2]} skipped" if found[2] != "0" else ""))
            if found[1] == "0":
                odd.append("A test run passed without running a test.")
        elif found := re.match(r"Passed! .*Passed: +(\d+)", line):
            said.append(f"{found[1]} tests")
        elif line.startswith("No test results in "):
            odd.append(line)
        elif re.match(r"\s*WRONG ", line):
            odd.append(line.strip()[:WIDEST])
    if packages := sum(bool(re.match(r"ok  \t", line)) for line in lines):
        said.append(f"{packages} Go packages")
    if checks := sum(bool(re.match(r"(OK {4}|ok {3})\S", line)) for line in lines):
        said.append(f"{checks} checks")
    if known := len({line for line in lines if line.startswith("KNOWN ")}):
        said.append(f"{known} known gaps (docs/plan.md)")
    return said, list(dict.fromkeys(odd))


# The commands


def log_of(job: int) -> str:
    done = subprocess.run(["gh", "api", f"repos/{REPO}/actions/jobs/{job}/logs"], capture_output=True)
    if done.returncode:
        raise Stop(f"no log: {' '.join(done.stderr.decode(errors='replace').split())[:200]}")
    return done.stdout.decode(errors="replace")


def tell(github, item: dict, log=log_of) -> int:
    """Prints one run. 0: passed, 1: failed, 2: not finished."""
    done = item["status"] == "completed"
    word = {"success": "PASS"}.get(item["conclusion"], "FAIL") if done else "WAIT"
    print(f"{word}  {item['name']} ({item['head_branch']} {item['head_sha'][:7]})  {item['html_url']}")
    jobs = github.jobs(item["id"])
    bad, left_out = False, []
    for job in jobs:
        result = job["conclusion"]
        if result == "skipped":
            left_out.append(job["name"])
            continue
        if result is None:
            print(f"  {job['status']}: {job['name']}")
            continue
        try:
            text = log(job["id"]) if result in ("success", "failure", "timed_out") else ""
        except Stop as stop:
            print(f"  {result}: {job['name']} ({stop})")
            bad |= result != "success"
            continue
        if result == "success":
            tested, odd = counts(text)
            print(f"  passed: {job['name']}" + (f" ({', '.join(tested)})" if tested else ""))
            if odd:
                bad = True
                print(*("    LOOK: " + line for line in odd), sep="\n")
            continue
        bad = True
        print(f"  {result}: {job['name']}")
        if text:
            place = Path(tempfile.gettempdir()) / f"onebrowser-job-{job['id']}.log"
            place.write_text(text, encoding="utf-8")
            print(*("    " + line for line in failure(text)), f"    whole log: {place}", sep="\n")
    if left_out:
        print(f"  not run: {', '.join(left_out)}")
    if done and item["conclusion"] != "success" and no_mac_was_free(jobs):
        print(f"  GitHub had no free Mac. Nothing is wrong with the app: tools/ci.py again {item['id']}")
    return 1 if bad or word == "FAIL" else 0 if done else 2


def here() -> tuple[str, str]:
    """This branch, and its commit, which GitHub must have too."""
    branch, commit = run("git", "branch", "--show-current"), run("git", "rev-parse", "HEAD")
    if not branch:
        raise Stop("Not on a branch.")
    if run("git", "ls-remote", "origin", f"refs/heads/{branch}").split("\t")[0] != commit:
        raise Stop(f"GitHub doesn't have the last commit of {branch} yet: push it first.")
    return branch, commit


def runs_of(github, commit: str) -> dict[str, dict]:
    """The newest run of each workflow for this commit."""
    newest = {}
    for item in github.patient(f"actions/runs?head_sha={commit}&event=workflow_dispatch&per_page=100")["workflow_runs"]:
        newest.setdefault(item["path"].split("@")[0].rsplit("/", 1)[-1], item)
    return newest


def start(github, also: list[str], dry_run: bool) -> int:
    branch, commit = here()
    if branch == "main":
        raise Stop("This is main. Start from the branch with the change.")
    files = [name for item in github.patient(f"compare/main...{commit}?per_page=1")["files"]
             for name in (item["filename"], item.get("previous_filename")) if name]
    # GitHub names no more than 300.
    todo = (set(ALL) if len(files) >= 300 else needed(files)) | set(also)
    if not todo:
        print("Nothing here needs a test: only documents changed.")
        return 0
    earlier = runs_of(github, commit)
    phones_busy = False
    for workflow in (CHECKS, ANDROID, IOS, TUNNELS, *sorted(todo - ALL), WINDOWS):
        if workflow not in todo:
            continue
        if old := earlier.get(workflow):
            print(f"{workflow}: {old['conclusion'] or old['status']} already, {old['html_url']}")
            phones_busy |= workflow in (ANDROID, IOS) and old["status"] != "completed"
        elif workflow == WINDOWS and phones_busy:
            print(f"{workflow}: waits for the phone apps. Run this again when they have ended.")
        else:
            phones_busy |= workflow in (ANDROID, IOS)
            if dry_run:
                print(f"{workflow}: would start")
                continue
            answer = github.call(f"actions/workflows/{workflow}/dispatches", "POST",
                                 {"ref": branch, "inputs": inputs(workflow, files), "return_run_details": True})
            print(f"{workflow}: started, https://github.com/{REPO}/actions/runs/{answer.get('workflow_run_id', '')}")
    return 0


def result(github, numbers: list[int]) -> int:
    if numbers:
        items = [github.run(number) for number in numbers]
    else:
        items = list(runs_of(github, here()[1]).values())
        if not items:
            raise Stop("Nothing has run for this commit. Start with: tools/ci.py start")
    ends = [tell(github, item) for item in items]
    return 1 if 1 in ends else max(ends)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    one = commands.add_parser("start")
    one.add_argument("--also", action="append", default=[], metavar="WORKFLOW")
    one.add_argument("--dry-run", action="store_true")
    commands.add_parser("result").add_argument("runs", nargs="*", type=int)
    commands.add_parser("again").add_argument("run", type=int)
    asked = parser.parse_args()
    github = GitHub()
    if asked.command == "start":
        return start(github, asked.also, asked.dry_run)
    if asked.command == "result":
        return result(github, asked.runs)
    github.continue_run(asked.run)
    print(f"Repeating what failed: https://github.com/{REPO}/actions/runs/{asked.run}")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Stop as problem:
        sys.exit(str(problem))
