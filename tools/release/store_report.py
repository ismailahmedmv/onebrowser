#!/usr/bin/env python3
"""Reads what testers and users report, for a major release review.

  python3 tools/release/store_report.py            last 30 days, both stores
  python3 tools/release/store_report.py --days 7
  python3 tools/release/store_report.py --apple    only App Store Connect
  python3 tools/release/store_report.py --google   only Google Play

Writes a Markdown report to build/release/store-report-<date>.md and prints
where it is. Read-only: it never replies, changes or uploads anything.

What it reads
  Apple  (App Store Connect API): TestFlight feedback (comments, screenshots'
         notes, crash feedback with the crash log's first lines), App Store
         reviews, and hang, launch and disk-write signatures for the newest
         builds (the same data as Xcode Organizer).
  Google (Play Developer API + Play Developer Reporting API): Play reviews
         (the API keeps one week), crash and ANR (freeze) rates per version
         code from Android vitals, and the top crash and ANR clusters.

Keys (kept outside the repo, never committed; see MAINTENANCE.md)
  ~/.store-keys/asc.json   {"key_id": "...", "issuer_id": "...", "key_file": "~/.store-keys/AuthKey_XXXX.p8"}
  ~/.store-keys/play.json  a Google Cloud service-account key (JSON)
  Override with ASC_CONFIG and PLAY_SERVICE_ACCOUNT.

No Python packages needed: signing uses the system's openssl.
Tester e-mail addresses are left out of the report on purpose.
"""
from __future__ import annotations

import argparse
import base64
import datetime as dt
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

BUNDLE_ID = "app.onebrowser"
PACKAGE = "app.onebrowser"
ROOT = Path(__file__).resolve().parents[2]
KEYS = Path.home() / ".store-keys"


# ---------- small helpers ----------

def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def openssl_sign(pem_path: str, data: bytes) -> bytes:
    """SHA-256 signature with the key in pem_path (RSA or EC), DER for EC."""
    return subprocess.run(["openssl", "dgst", "-sha256", "-sign", pem_path],
                          input=data, capture_output=True, check=True).stdout


def der_to_raw_ecdsa(der: bytes, size: int = 32) -> bytes:
    """ECDSA DER (SEQUENCE of two INTEGERs) to the raw r||s that JWT ES256 wants."""
    def read_len(buf: bytes, i: int) -> tuple[int, int]:
        n = buf[i]
        if n < 0x80:
            return n, i + 1
        count = n & 0x7F
        return int.from_bytes(buf[i + 1:i + 1 + count], "big"), i + 1 + count

    if der[0] != 0x30:
        raise ValueError("not an ECDSA signature")
    _, i = read_len(der, 1)
    out = b""
    for _ in range(2):
        if der[i] != 0x02:
            raise ValueError("not an ECDSA signature")
        n, i = read_len(der, i + 1)
        value = der[i:i + n].lstrip(b"\x00")
        out += value.rjust(size, b"\x00")
        i += n
    return out


def jwt(header: dict, claims: dict, pem_path: str, ec: bool) -> str:
    signing_input = (b64url(json.dumps(header, separators=(",", ":")).encode()) + "." +
                     b64url(json.dumps(claims, separators=(",", ":")).encode())).encode()
    sig = openssl_sign(pem_path, signing_input)
    if ec:
        sig = der_to_raw_ecdsa(sig)
    return signing_input.decode() + "." + b64url(sig)


def http(method: str, url: str, token: str | None = None, body: dict | None = None,
         form: dict | None = None, accept: str = "application/json") -> dict:
    headers = {"Accept": accept, "User-Agent": "onebrowser-release-check"}
    data = None
    if token:
        headers["Authorization"] = f"Bearer {token}"
    if body is not None:
        data = json.dumps(body).encode()
        headers["Content-Type"] = "application/json"
    if form is not None:
        data = urllib.parse.urlencode(form).encode()
        headers["Content-Type"] = "application/x-www-form-urlencoded"
    request = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            raw = response.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as error:
        detail = error.read().decode(errors="replace")[:400]
        raise RuntimeError(f"{method} {url.split('?')[0]} -> HTTP {error.code}: {detail}") from None


def one_line(text: str | None, limit: int = 400) -> str:
    text = " ".join((text or "").split())
    return text if len(text) <= limit else text[:limit - 1] + "…"


class Report:
    def __init__(self) -> None:
        self.lines: list[str] = []

    def add(self, line: str = "") -> None:
        self.lines.append(line)

    def section(self, title: str) -> None:
        self.add()
        self.add(f"## {title}")
        self.add()

    def problem(self, what: str, error: Exception) -> None:
        self.add(f"- Couldn't read {what}: {one_line(str(error), 300)}")


# ---------- Apple ----------

ASC = "https://api.appstoreconnect.apple.com"


def asc_token() -> str:
    config_path = Path(os.environ.get("ASC_CONFIG", KEYS / "asc.json")).expanduser()
    if not config_path.exists():
        raise FileNotFoundError(f"{config_path} is missing (see MAINTENANCE.md, 'Store report keys')")
    config = json.loads(config_path.read_text())
    key_file = str(Path(config["key_file"]).expanduser())
    now = int(time.time())
    return jwt({"alg": "ES256", "kid": config["key_id"], "typ": "JWT"},
               {"iss": config["issuer_id"], "iat": now, "exp": now + 15 * 60, "aud": "appstoreconnect-v1"},
               key_file, ec=True)


def asc_get(token: str, path: str, params: dict | None = None, limit_pages: int = 4) -> list[dict]:
    url = ASC + path + ("?" + urllib.parse.urlencode(params) if params else "")
    items: list[dict] = []
    for _ in range(limit_pages):
        page = http("GET", url, token)
        data = page.get("data", [])
        items.extend(data if isinstance(data, list) else [data])
        url = page.get("links", {}).get("next")
        if not url:
            break
    return items


def apple(report: Report, since: dt.datetime) -> None:
    report.section("Apple: TestFlight and App Store")
    try:
        token = asc_token()
        apps = asc_get(token, "/v1/apps", {"filter[bundleId]": BUNDLE_ID})
        if not apps:
            raise RuntimeError(f"no app with bundle id {BUNDLE_ID} on this team")
        app_id = apps[0]["id"]
    except Exception as error:  # noqa: BLE001 - the report says what failed and goes on
        report.problem("App Store Connect", error)
        return

    def recent(items: list[dict], field: str = "createdDate") -> list[dict]:
        out = []
        for item in items:
            stamp = item.get("attributes", {}).get(field)
            if stamp and dt.datetime.fromisoformat(stamp.replace("Z", "+00:00")) >= since:
                out.append(item)
        return out

    report.add("### TestFlight feedback")
    report.add()
    try:
        notes = recent(asc_get(token, f"/v1/apps/{app_id}/betaFeedbackScreenshotSubmissions",
                               {"limit": 50, "sort": "-createdDate"}))
        for item in notes:
            a = item["attributes"]
            report.add(f"- {a.get('createdDate', '')[:10]} · build {a.get('buildNumber', '?')} · "
                       f"{a.get('deviceModel', '')} iOS {a.get('osVersion', '')}: {one_line(a.get('comment')) or '(screenshot only)'}")
        if not notes:
            report.add("- No feedback with screenshots in this period.")
    except Exception as error:  # noqa: BLE001
        report.problem("TestFlight feedback", error)

    report.add()
    report.add("### TestFlight crash feedback")
    report.add()
    try:
        crashes = recent(asc_get(token, f"/v1/apps/{app_id}/betaFeedbackCrashSubmissions",
                                 {"limit": 50, "sort": "-createdDate"}))
        for item in crashes:
            a = item["attributes"]
            report.add(f"- {a.get('createdDate', '')[:10]} · build {a.get('buildNumber', '?')} · "
                       f"{a.get('deviceModel', '')} iOS {a.get('osVersion', '')}: {one_line(a.get('comment')) or '(no comment)'}")
            try:
                log = http("GET", f"{ASC}/v1/betaFeedbackCrashSubmissions/{item['id']}/crashLog", token)
                text = log.get("data", {}).get("attributes", {}).get("logText", "")
                head = [line for line in text.splitlines() if line.strip()][:12]
                if head:
                    report.add("  ```")
                    for line in head:
                        report.add("  " + line[:200])
                    report.add("  ```")
            except Exception as error:  # noqa: BLE001
                report.add(f"  (crash log not readable: {one_line(str(error), 120)})")
        if not crashes:
            report.add("- No crash feedback in this period.")
    except Exception as error:  # noqa: BLE001
        report.problem("TestFlight crash feedback", error)

    report.add()
    report.add("### App Store reviews")
    report.add()
    try:
        reviews = recent(asc_get(token, f"/v1/apps/{app_id}/customerReviews",
                                 {"limit": 100, "sort": "-createdDate"}))
        for item in reviews:
            a = item["attributes"]
            report.add(f"- {a.get('createdDate', '')[:10]} · {'★' * int(a.get('rating', 0))} · {a.get('territory', '')}: "
                       f"**{one_line(a.get('title'), 120)}** {one_line(a.get('body'))}")
        if not reviews:
            report.add("- No new reviews in this period.")
    except Exception as error:  # noqa: BLE001
        report.problem("App Store reviews", error)

    report.add()
    report.add("### Hangs, slow launches and disk writes (Xcode Organizer data)")
    report.add()
    try:
        builds = asc_get(token, "/v1/builds", {"filter[app]": app_id, "sort": "-uploadedDate", "limit": 3},
                         limit_pages=1)
        any_rows = False
        for build in builds:
            version = build["attributes"].get("version", "?")
            for kind in ("HANGS", "LAUNCHES", "DISK_WRITES"):
                signatures = asc_get(token, f"/v1/builds/{build['id']}/diagnosticSignatures",
                                     {"filter[diagnosticType]": kind, "limit": 5}, limit_pages=1)
                for sig in signatures:
                    a = sig["attributes"]
                    any_rows = True
                    report.add(f"- build {version} · {kind.lower()} · weight {a.get('weight', 0):.1%}: "
                               f"{one_line(a.get('signature'), 200)}")
        if not any_rows:
            report.add("- None reported for the newest builds (Apple needs enough users who share analytics).")
    except Exception as error:  # noqa: BLE001
        report.problem("diagnostic signatures", error)
    report.add()
    report.add("Crash reports from the App Store itself are in Xcode > Window > Organizer > Crashes "
               "(Apple has no API for them).")


# ---------- Google ----------

PUBLISHER = "https://androidpublisher.googleapis.com/androidpublisher/v3"
REPORTING = "https://playdeveloperreporting.googleapis.com/v1beta1"


def google_token() -> str:
    path = Path(os.environ.get("PLAY_SERVICE_ACCOUNT", KEYS / "play.json")).expanduser()
    if not path.exists():
        raise FileNotFoundError(f"{path} is missing (see MAINTENANCE.md, 'Store report keys')")
    account = json.loads(path.read_text())
    now = int(time.time())
    with tempfile.NamedTemporaryFile("w", suffix=".pem", delete=False) as pem:
        os.chmod(pem.name, 0o600)
        pem.write(account["private_key"])
    try:
        assertion = jwt({"alg": "RS256", "typ": "JWT", "kid": account.get("private_key_id", "")},
                        {"iss": account["client_email"],
                         "scope": "https://www.googleapis.com/auth/androidpublisher "
                                  "https://www.googleapis.com/auth/playdeveloperreporting",
                         "aud": account.get("token_uri", "https://oauth2.googleapis.com/token"),
                         "iat": now, "exp": now + 3600},
                        pem.name, ec=False)
    finally:
        os.unlink(pem.name)
    answer = http("POST", account.get("token_uri", "https://oauth2.googleapis.com/token"),
                  form={"grant_type": "urn:ietf:params:oauth:grant-type:jwt-bearer", "assertion": assertion})
    return answer["access_token"]


def metric_rows(token: str, metric_set: str, metrics: list[str], days: int) -> list[dict]:
    """Daily rows per version code, ending on the newest day Play has data for."""
    info = http("GET", f"{REPORTING}/apps/{PACKAGE}/{metric_set}", token)
    latest = None
    for fresh in info.get("freshnessInfo", {}).get("freshnesses", []):
        if fresh.get("aggregationPeriod") == "DAILY":
            latest = fresh.get("latestEndTime")
    if not latest:
        return []
    end = dt.date(latest["year"], latest["month"], latest["day"])
    start = end - dt.timedelta(days=days)
    zone = {"id": "America/Los_Angeles"}

    def day(d: dt.date) -> dict:
        return {"year": d.year, "month": d.month, "day": d.day, "timeZone": zone}

    answer = http("POST", f"{REPORTING}/apps/{PACKAGE}/{metric_set}:query", token, body={
        "timelineSpec": {"aggregationPeriod": "DAILY", "startTime": day(start), "endTime": day(end)},
        "dimensions": ["versionCode"],
        "metrics": metrics,
    })
    return answer.get("rows", [])


def summarise_rates(rows: list[dict], rate: str) -> list[str]:
    """Per version code: average daily rate, weighted by users, and users."""
    per_version: dict[str, list[float]] = {}
    for row in rows:
        version = next((d.get("stringValue") or d.get("int64Value") for d in row.get("dimensions", [])
                        if d.get("dimension") == "versionCode"), "?")
        values = {m["metric"]: float(m.get("decimalValue", {}).get("value", 0) or 0) for m in row.get("metrics", [])}
        users = values.get("distinctUsers", 0)
        total = per_version.setdefault(str(version), [0.0, 0.0])
        total[0] += values.get(rate, 0) * users
        total[1] += users
    out = []
    for version, (weighted, users) in sorted(per_version.items(), key=lambda kv: kv[0], reverse=True):
        share = weighted / users if users else 0
        out.append(f"- version code {version}: {share:.2%} ({int(users)} user-days)")
    return out


def google(report: Report, since: dt.datetime, days: int) -> None:
    report.section("Google Play")
    try:
        token = google_token()
    except Exception as error:  # noqa: BLE001
        report.problem("Google Play", error)
        return

    report.add("### Play reviews (Play keeps the last 7 days in the API)")
    report.add()
    try:
        answer = http("GET", f"{PUBLISHER}/applications/{PACKAGE}/reviews?maxResults=100", token)
        count = 0
        for review in answer.get("reviews", []):
            for comment in review.get("comments", []):
                user = comment.get("userComment")
                if not user:
                    continue
                when = dt.datetime.fromtimestamp(int(user.get("lastModified", {}).get("seconds", 0)), dt.timezone.utc)
                if when < since:
                    continue
                count += 1
                report.add(f"- {when:%Y-%m-%d} · {'★' * int(user.get('starRating', 0))} · "
                           f"{user.get('appVersionName', '?')} · Android {user.get('androidOsVersion', '?')} · "
                           f"{user.get('device', '')}: {one_line(user.get('text'))}")
        if not count:
            report.add("- No new reviews.")
    except Exception as error:  # noqa: BLE001
        report.problem("Play reviews", error)

    report.add()
    report.add("### Android vitals: crash and ANR (freeze) rates")
    report.add()
    report.add("Play's bad-behaviour lines: 1.09% user-perceived crash rate, 0.47% user-perceived ANR rate.")
    report.add()
    for title, metric_set, rate in (("User-perceived crash rate", "crashRateMetricSet", "userPerceivedCrashRate"),
                                    ("User-perceived ANR rate", "anrRateMetricSet", "userPerceivedAnrRate")):
        report.add(f"**{title}**, last {days} days with data:")
        try:
            rows = metric_rows(token, metric_set, [rate, "distinctUsers"], days)
            lines = summarise_rates(rows, rate)
            for line in lines or ["- No data yet (Play needs enough users)."]:
                report.add(line)
        except Exception as error:  # noqa: BLE001
            report.problem(title, error)
        report.add()

    report.add("### Top crash and ANR clusters")
    report.add()
    try:
        end = dt.datetime.now(dt.timezone.utc).replace(minute=0, second=0, microsecond=0) - dt.timedelta(hours=1)
        start = max(since.replace(minute=0, second=0, microsecond=0), end - dt.timedelta(days=30))
        params = {"pageSize": 15, "orderBy": "errorReportCount desc",
                  "filter": "errorIssueType = CRASH OR errorIssueType = ANR"}
        for prefix, moment in (("interval.startTime", start), ("interval.endTime", end)):
            params.update({f"{prefix}.year": moment.year, f"{prefix}.month": moment.month,
                           f"{prefix}.day": moment.day, f"{prefix}.hours": moment.hour,
                           f"{prefix}.timeZone.id": "UTC"})
        answer = http("GET", f"{REPORTING}/apps/{PACKAGE}/errorIssues:search?" + urllib.parse.urlencode(params), token)
        issues = answer.get("errorIssues", [])
        for issue in issues:
            last = issue.get("lastAppVersion", {}).get("versionCode", "?")
            report.add(f"- {issue.get('type', '?')} · {issue.get('errorReportCount', '?')} reports, "
                       f"{issue.get('distinctUsers', '?')} users · last in {last}: "
                       f"{one_line(issue.get('cause'), 160)} at {one_line(issue.get('location'), 160)}")
        if not issues:
            report.add("- None in this period.")
    except Exception as error:  # noqa: BLE001
        report.problem("crash and ANR clusters", error)
    report.add()
    report.add("The pre-launch report (Google's robot run on real phones) has no API: read it in Play Console > "
               "Test and release > Testing > Pre-launch report, for the build you just uploaded.")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--days", type=int, default=30)
    parser.add_argument("--apple", action="store_true")
    parser.add_argument("--google", action="store_true")
    args = parser.parse_args()
    both = not (args.apple or args.google)
    since = dt.datetime.now(dt.timezone.utc) - dt.timedelta(days=args.days)

    report = Report()
    report.add(f"# One Browser store report, {dt.date.today():%d %b %Y}")
    report.add()
    report.add(f"Last {args.days} days. Read-only; tester e-mail addresses left out.")
    if both or args.apple:
        apple(report, since)
    if both or args.google:
        google(report, since, args.days)

    out_dir = ROOT / "build" / "release"
    out_dir.mkdir(parents=True, exist_ok=True)
    out = out_dir / f"store-report-{dt.date.today():%Y-%m-%d}.md"
    out.write_text("\n".join(report.lines) + "\n")
    problems = sum(1 for line in report.lines if line.startswith("- Couldn't read"))
    print(f"Wrote {out.relative_to(ROOT)}" + (f" ({problems} part(s) couldn't be read; see the file)" if problems else ""))


if __name__ == "__main__":
    main()
