#!/usr/bin/env python3
"""Signs One Browser's Play bundle and puts it on Google Play's internal testing
track, never on another one. Used by .github/workflows/play-testing.yml; setting
up is in MAINTENANCE.md, "Google Play testing".

  python3 tools/upload_play_testing.py app-release.aab          sign and upload
  python3 tools/upload_play_testing.py --check app-release.aab  only look inside

Needs, from the environment "play-testing":
  ANDROID_KEYSTORE_BASE64    the upload key's file, as base64
  ANDROID_KEYSTORE_PASSWORD  its password
  PLAY_WORKLOAD_PROVIDER     projects/…/providers/…, from tools/setup_play_testing.sh
  PLAY_SERVICE_ACCOUNT       the e-mail address of the service account

There is no Google key to keep. GitHub vouches for this run, and Google answers
with a pass that works for half an hour.

The log is public, so this prints no names, addresses or IDs of the account.
"""

import base64
import json
import os
import re
import subprocess
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path

PACKAGE = "app.onebrowser"
KEY_ALIAS = "upload"  # as in android/app/build.gradle.kts
API = "androidpublisher/v3/applications/" + PACKAGE
GOOGLE = "https://androidpublisher.googleapis.com/"
SECRETS = ("ANDROID_KEYSTORE_BASE64", "ANDROID_KEYSTORE_PASSWORD", "PLAY_WORKLOAD_PROVIDER", "PLAY_SERVICE_ACCOUNT")


class Stop(Exception):
    """Something the owner has to know or do."""


class GoogleError(Stop):
    pass


# What is in the bundle


def fields(data: bytes):
    """The fields of one protobuf message: (number, value)."""
    at = 0

    def varint() -> int:
        nonlocal at
        value = shift = 0
        while True:
            byte = data[at]
            at += 1
            value |= (byte & 127) << shift
            shift += 7
            if byte < 128:
                return value

    while at < len(data):
        tag = varint()
        kind = tag & 7
        if kind == 0:
            yield tag >> 3, varint()
            continue
        size = {1: 8, 5: 4}.get(kind)
        if size is None:
            if kind != 2:
                raise ValueError("not a protobuf message")
            size = varint()
        yield tag >> 3, data[at:at + size]
        at += size


def manifest(data: bytes) -> dict[str, str]:
    """Attributes of <manifest> and <application> (XmlNode in AAPT2's Resources.proto)."""
    found = {}

    def element(node: bytes):
        return next((value for number, value in fields(node) if number == 1), None)

    def read(node: bytes, depth: int):
        parts = list(fields(node))
        name = next(value for number, value in parts if number == 3).decode()
        for number, value in parts:
            if number == 4:
                attribute = dict(fields(value))
                found[f"{name}.{attribute[2].decode()}"] = attribute.get(3, b"").decode()
            elif number == 5 and depth == 0 and (child := element(value)) is not None:
                if any(n == 3 and v == b"application" for n, v in fields(child)):
                    read(child, 1)

    read(element(data), 0)
    return found


def look_inside(bundle: Path) -> tuple[int, str]:
    with zipfile.ZipFile(bundle) as archive:
        names = archive.namelist()
        about = manifest(archive.read("base/manifest/AndroidManifest.xml"))
    modules = {name.split("/")[0] for name in names if "/" in name} - {"BUNDLE-METADATA", "META-INF"}
    if modules != {"base"}:
        raise Stop(f"The bundle has parts that don't belong there: {', '.join(sorted(modules - {'base'}))}")
    if any(re.fullmatch(r"META-INF/[^/]+\.(SF|RSA|DSA|EC)", name) for name in names):
        raise Stop("The bundle is already signed.")
    if about.get("manifest.package") != PACKAGE:
        raise Stop(f"The bundle isn't {PACKAGE}.")
    for flag in ("debuggable", "testOnly"):
        if about.get(f"application.{flag}", "false") != "false":
            raise Stop(f"The bundle is a test build ({flag}).")
    code, version = int(about["manifest.versionCode"]), about["manifest.versionName"]
    print(f"One Browser {version} ({code}), {bundle.stat().st_size / 1e6:.0f} MB, not signed yet")
    return code, version


def short_build() -> str:
    """The build number people see: 1 in 0.3.0 (1). The version code only ever goes up."""
    gradle = Path(__file__).resolve().parents[1] / "android/app/build.gradle.kts"
    return re.search(r"val shortBuild = (\d+)", gradle.read_text(encoding="utf-8"))[1]


# Signing


def sign(bundle: Path, folder: Path):
    """Signs with the upload key. Google checks it, then signs with the key phones see."""
    try:
        key = base64.b64decode(os.environ["ANDROID_KEYSTORE_BASE64"])
    except ValueError:
        key = b""
    # A Java key file starts with FEEDFEED, a PKCS 12 one with 30.
    if not key.startswith((b"\xfe\xed\xfe\xed", b"\x30")):
        raise Stop("ANDROID_KEYSTORE_BASE64 isn't a key file in base64.")
    keystore = folder / "upload.jks"
    with open(os.open(keystore, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb") as file:
        file.write(key)
    # jarsigner reads the password from its environment, so it is on no command line.
    environment = {name: value for name, value in os.environ.items() if name not in SECRETS}
    environment["PASSWORD"] = os.environ["ANDROID_KEYSTORE_PASSWORD"].strip("\r\n")
    java = Path(os.environ["JAVA_HOME"], "bin", "jarsigner") if os.environ.get("JAVA_HOME") else "jarsigner"
    try:
        signed = subprocess.run(
            [java, "-keystore", keystore, "-storepass:env", "PASSWORD", "-keypass:env", "PASSWORD",
             "-sigalg", "SHA256withRSA", "-digestalg", "SHA-256", bundle, KEY_ALIAS],
            env=environment, capture_output=True, text=True)
    finally:
        keystore.unlink()
    if signed.returncode:
        if "password was incorrect" in signed.stdout or "Cannot recover key" in signed.stdout:
            raise Stop("ANDROID_KEYSTORE_PASSWORD isn't the password of that key file.")
        if "Certificate chain not found" in signed.stdout:
            raise Stop(f'The key file has no key called "{KEY_ALIAS}".')
        raise Stop("jarsigner couldn't sign the bundle.")
    with zipfile.ZipFile(bundle) as archive:
        if not any(re.fullmatch(r"META-INF/[^/]+\.(RSA|EC)", name) for name in archive.namelist()):
            raise Stop("jarsigner didn't sign the bundle.")
    print("Signed with the upload key.")


# Google


def private(text: str) -> str:
    """Google's own words, without what names the account."""
    account, provider = os.environ["PLAY_SERVICE_ACCOUNT"].strip(), os.environ["PLAY_WORKLOAD_PROVIDER"].strip()
    project = account.partition("@")[2].partition(".")[0]
    for secret in (account, provider, project, *re.findall(r"projects/(\d+)", provider)):
        if secret:
            text = text.replace(secret, "…")
    text = re.sub(r"[\w.+-]+@[\w-]+\.[\w.-]+", "…", text)
    return re.sub(r"\d{9,}", "…", text)


def http(method: str, url: str, token: str | None = None, body: dict | Path | None = None) -> dict:
    request = urllib.request.Request(url, method=method)
    if token:
        request.add_header("Authorization", f"Bearer {token}")
    if isinstance(body, dict):
        request.data = json.dumps(body).encode()
        request.add_header("Content-Type", "application/json")
    elif body:
        request.data = body.read_bytes()
        request.add_header("Content-Type", "application/octet-stream")
    elif method == "POST":
        request.data = b""
    try:
        with urllib.request.urlopen(request, timeout=900 if isinstance(body, Path) else 60) as answer:
            text = answer.read()
    except urllib.error.HTTPError as error:
        text = error.read().decode(errors="replace")
        try:
            detail = json.loads(text)
            detail = detail.get("error_description") or detail["error"]["message"]
        except (ValueError, KeyError, TypeError, AttributeError):
            detail = "no reason given"
        raise GoogleError(f"{error.code}: {' '.join(private(str(detail)).split())}") from None
    except (urllib.error.URLError, TimeoutError) as error:
        raise GoogleError(f"no answer ({private(str(error))})") from None
    return json.loads(text) if text else {}


def google_pass() -> str:
    """Trades GitHub's word for this run for a short pass as the service account."""
    provider, account = os.environ["PLAY_WORKLOAD_PROVIDER"].strip(), os.environ["PLAY_SERVICE_ACCOUNT"].strip()
    if not re.fullmatch(r"projects/\d+/locations/global/workloadIdentityPools/[\w-]+/providers/[\w-]+", provider):
        raise Stop("PLAY_WORKLOAD_PROVIDER should look like projects/123/locations/global/workloadIdentityPools/…/providers/…")
    if not re.fullmatch(r"[\w-]+@[\w-]+\.iam\.gserviceaccount\.com", account):
        raise Stop("PLAY_SERVICE_ACCOUNT should look like name@project.iam.gserviceaccount.com")
    if "ACTIONS_ID_TOKEN_REQUEST_URL" not in os.environ:
        raise Stop("GitHub gave this job no way to prove who it is (permission id-token).")
    audience = urllib.parse.quote(f"https://iam.googleapis.com/{provider}", safe="")
    word = http("GET", f"{os.environ['ACTIONS_ID_TOKEN_REQUEST_URL']}&audience={audience}",
                os.environ["ACTIONS_ID_TOKEN_REQUEST_TOKEN"])["value"]
    try:
        federated = http("POST", "https://sts.googleapis.com/v1/token", body={
            "audience": f"//iam.googleapis.com/{provider}",
            "grantType": "urn:ietf:params:oauth:grant-type:token-exchange",
            "requestedTokenType": "urn:ietf:params:oauth:token-type:access_token",
            "scope": "https://www.googleapis.com/auth/cloud-platform",
            "subjectTokenType": "urn:ietf:params:oauth:token-type:jwt",
            "subjectToken": word})["access_token"]
        return http("POST", f"https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/{account}:generateAccessToken",
                    federated, {"scope": ["https://www.googleapis.com/auth/androidpublisher"], "lifetime": "1800s"})["accessToken"]
    except GoogleError as error:
        raise Stop(f"Google didn't let this run in ({error}). Run tools/setup_play_testing.sh again, "
                   "and wait five minutes: new settings take a while to work.") from None


def publish(bundle: Path, code: int, version: str, token: str):
    try:
        edit = http("POST", f"{GOOGLE}{API}/edits", token, {})["id"]
    except GoogleError as error:
        raise Stop(f"Google Play didn't open the app ({error}). Check in Play Console > Users and permissions that the "
                   "service account may release One Browser to testing tracks, and that the app has had a first upload "
                   "by hand.") from None
    here = f"{API}/edits/{edit}"
    try:
        used = [item["versionCode"] for kind in ("bundles", "apks") for item in http("GET", f"{GOOGLE}{here}/{kind}", token).get(kind, [])]
        if used and code <= max(used):
            raise Stop(f"Google Play already has version code {max(used)}, and this is {code}. "
                       "Raise the 100 in .github/workflows/android.yml.")
        # Google's documents call the internal testing track "qa", its answers "internal".
        tracks = [item["track"] for item in http("GET", f"{GOOGLE}{here}/tracks", token).get("tracks", [])]
        track = next((name for name in ("internal", "qa") if name in tracks), "qa")
        print("Uploading…", flush=True)
        uploaded = http("POST", f"{GOOGLE}upload/{here}/bundles?uploadType=media", token, bundle)["versionCode"]
        if uploaded != code:
            raise Stop(f"Google Play read version code {uploaded} instead of {code}.")

        def release(status: str, *options: str):
            http("PUT", f"{GOOGLE}{here}/tracks/{track}", token, {"track": track, "releases": [
                {"name": f"{version} ({short_build()})", "status": status, "versionCodes": [str(code)]}]})
            # Never pull back something Google is reviewing. Changes that are ready in Play
            # Console go to review with this, whatever is asked here (MAINTENANCE.md).
            query = "&".join(("changesInReviewBehavior=ERROR_IF_IN_REVIEW", *options))
            http("POST", f"{GOOGLE}{here}:commit?{query}", token)

        try:
            release("completed")
            print("Uploaded. Testers on the internal testing track get it from Google Play.")
        except GoogleError as error:
            if "draft app" in str(error):
                # An app that was never published takes only drafts from outside Play Console.
                release("draft")
                print("::warning::Uploaded as a draft, because Google Play still counts One Browser as a draft app. To give "
                      "it to testers: Play Console > Testing > Internal testing > Edit release > Next > Save and publish.")
            elif "changesNotSentForReview" in str(error):
                release("completed", "changesNotSentForReview=true")
                print("::warning::Uploaded, but Google wants to review it first. It waits in Play Console > Publishing "
                      "overview until you send it.")
            else:
                raise
    except Stop:
        try:
            http("DELETE", f"{GOOGLE}{here}", token)
        except GoogleError:
            pass  # An unfinished edit changes nothing, and Google drops it by itself.
        raise


def main():
    arguments = sys.argv[1:]
    check = arguments[:1] == ["--check"]
    if len(arguments) != 1 + check:
        sys.exit(__doc__)
    bundle = Path(arguments[-1])
    code, version = look_inside(bundle)
    if check:
        print("Ready to sign and upload.")
        return
    if missing := [name for name in SECRETS if not os.environ.get(name, "").strip()]:
        raise Stop(f"Missing in the environment play-testing: {', '.join(missing)}")
    with tempfile.TemporaryDirectory() as folder:
        sign(bundle, Path(folder))
    publish(bundle, code, version, google_pass())


if __name__ == "__main__":
    try:
        main()
    except GoogleError as problem:
        sys.exit(f"::error::Google Play said {problem}")
    except Stop as problem:
        sys.exit(f"::error::{problem}")
