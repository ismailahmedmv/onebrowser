# Keeping One Browser running

One Browser is built to need little care. Most things look after
themselves; a few need a short visit once a year. Everything below runs
from one command, `tools/build.sh`.

## What runs by itself

| What | How | Where to look if it stops |
| --- | --- | --- |
| Ad, tracker and phishing lists, remote switches | The apps read the small manifest in the repo [onebrowser-lists](https://github.com/ismailahmedmv/onebrowser-lists) once a day and download only what changed. The repo must be public, or the apps get "not found". | `python3 tools/check_lists.py --live` in onebrowser-lists says whether phones get a complete set. |
| Tor bridges | iPhone, iPad and Mac ask the Tor Project for fresh bridges at launch when Tor and bridges are on. Android and Windows ask when the person presses the button for newer bridges. | Nothing to do. |
| Tests | Run by hand on the Mac: `tools/build.sh test`. | The command's output. |
| Library updates | Dependabot opens grouped update PRs once a month (`.github/dependabot.yml`); free, no Actions minutes. | The repo's Pull requests and Security tabs. |

No paid services, API keys or certificates that expire are used, apart from
the Apple and Google developer accounts themselves.

## GitHub Actions: off on purpose

To keep GitHub billing at zero, nothing runs on GitHub by itself. Every
workflow is manual (`workflow_dispatch`) and switched off in the repo's
Actions settings: `Checks` and the Windows build here, and `Rebuild lists` in
onebrowser-lists. `ios.yml` and `android.yml` are manual builds too. To use
one, switch it on (Actions tab > the workflow > Enable workflow) and press
Run workflow. Nothing is lost by leaving them off: the Mac does the same work.

## Once a month or so (a few minutes)

Refresh the blocklists: in a checkout of onebrowser-lists next to this repo's
checkout on the Mac, run `tools/publish_lists.sh`. It rebuilds the lists from
EasyList, EasyPrivacy and the phishing list, checks that the set is complete,
and pushes it; phones pick it up within a day. `--build-only` does everything
but the push. It needs Node with Playwright (`npm install -g playwright && playwright
install chromium`).
The list builder is edited only here (`tools/build_blocklists.py` and
`tools/blocklists/`). After a change, run `python3 tools/sync_from_app.py` in
onebrowser-lists and commit; the build there stops when the two differ.
Look at Dependabot's update PRs (if any), run `tools/release/check.sh
--no-device` on the PR's branch and merge the ones that pass.
Skipping it for a while is fine: the apps keep the last lists they have.

## Once a year (about an hour)

Google Play asks every app to target a recent Android version each August,
and Apple asks for builds made with a recent Xcode each spring. Both are the
same small job:

1. **Update the tools.** Install the newest Xcode (Mac App Store; 27 or later,
   because Tor's Swift package needs it) and Android
   Studio. Run `brew upgrade go node xcodegen gitleaks swiftlint detekt`.
2. **Raise the Android target.** In `android/app/build.gradle.kts`, set
   `targetSdk` and `compileSdk` to the level Play asks for (Play Console shows
   it under Policy status). Raise `versionCode` by one and `versionName`.
3. **Raise the iOS build number.** In `ios/project.yml`, raise
   `CURRENT_PROJECT_VERSION` and `MARKETING_VERSION`.
4. **Refresh the pinned pieces** (optional, but keeps security fixes coming):
   - Go engine: `cd netcore && go get -u ./... && go mod tidy`, and set the
     newest `GOMOBILE` version in `tools/build_netcore.sh`
     (`go list -m golang.org/x/mobile@latest`).
   - Android libraries: the versions in `android/app/build.gradle.kts` and
     `android/build.gradle.kts` (Android Studio highlights the old ones).
   - Tor: `info.guardianproject:tor-android` (Android), Tor.framework in
     `ios/project.yml` (409.18.1 now; its product is called CTor), and
     `tools/fetch_tor_mac.sh --update` (Mac).
   - Reader View: the version in `tools/reader/update_reader.sh`, then
     `tools/build.sh lists`.
   - Tor bridges and country files: `tools/fetch_tor_assets.sh`. The country
     files come from the Tor version in `tools/tor-windows.lock`.
   - Windows: see "Once a year" in `windows/README.md`.
   - Then `python3 tools/build_licenses.py`, and commit the new licence list.
     Apart from Go modules, libraries are listed by hand in
     `legal/sources/extra.json`; their versions are read from the project
     files. The tool stops if a library brings GPL code
     into an app.
5. **Test:** `tools/build.sh test`. Then open canyoublockit.com, a country
   profile and a Tor tab in the simulators, and the "What sites see" check.
6. **Build and upload:** `tools/build.sh ios` (TestFlight) and
   `ONEBROWSER_KS_PASS=... tools/build.sh android` (upload the `.aab` in Play
   Console). Submit both for review.

## Crash reports (Sentry)

Crash reports go to Sentry (free Developer plan, org `delevance`, US region;
projects `onebrowser-apple`, `onebrowser-android`, `onebrowser-windows`) only when a user
turns on Settings > Send Crash Reports. It starts on in TestFlight builds and
off everywhere else. Each app removes URLs, host names, IP addresses, emails
and account names before sending (`CrashScrubber` in each app, same tests).

- **Setup, once (done for Apple and Android):** the DSN goes in `ios/PrivacyBrowser/Settings/CrashReporting.swift`,
  `android/gradle.properties` (`sentryDsn`, `sentryOrg`) and
  `windows/OneBrowser/CrashReporting.cs`. An empty DSN leaves crash
  reporting out of the app. The upload token (Sentry > Settings > Auth Tokens,
  org token) goes in `~/.sentry/onebrowser.token` on the Mac, never in the repo.
- **In Sentry project settings:** keep "Prevent Storing of IP Addresses" and
  "Data Scrubber" on, and data retention at the plan default.
- **Symbols:** `tools/build.sh ios` and `android` upload them when the token
  and `sentry-cli` (`brew install getsentry/tools/sentry-cli`) are there. For
  the Mac app: `tools/upload_ios_symbols.sh build/OneBrowser-Mac.xcarchive`.
- **Reading them:** the Sentry connector in Claude lists and explains new
  crashes. Yearly: update the Sentry versions with the other libraries
  (`ios/project.yml`, `android/app/build.gradle.kts`, `android/build.gradle.kts`,
  `windows/OneBrowser/OneBrowser.csproj`).

## Every major release

A major release is a new feature version (0.3, 0.4, 1.0 …), not a quick fix.
It goes through every step below before TestFlight and the Play testing
tracks, and again before the store release. No phased release: when it's
ready, it goes to everyone.

1. **Run the release check on the Mac:** `tools/release/check.sh`, with the
   iPhone simulator able to start and an Android emulator running (Android
   Studio > Device Manager). It runs, and lists PASS or FAIL for:
   - the secret scan (gitleaks, every branch and uncommitted files),
   - all unit tests (`tools/build.sh test`), and that the licence list matches the code,
   - SwiftLint, detekt and Android Lint (Lint treats missing labels as errors),
   - known security problems in the Go engine's libraries (govulncheck),
   - the published lists: complete, and reachable the way phones read them,
   - the accessibility audits: Xcode's audit on the start page, Settings,
     Shields and Tabs, and Google's Accessibility Test Framework on the
     Android start page, menu, Settings and a private tab,
   - the store report (step 3), if the keys are set up.
   Fix every FAIL. The full log is in `build/release/`.
2. **Upload test builds:** `tools/build.sh ios` (TestFlight) and the Android
   bundle to the internal testing track. Google's **pre-launch report** then
   runs the app on real phones by itself (free). After about an hour, open
   Play Console > Test and release > Testing > Pre-launch report and check
   crashes, ANRs, accessibility and security warnings for that version.
3. **Read what testers and users said:** `python3 tools/release/store_report.py`
   writes `build/release/store-report-<date>.md` with TestFlight feedback and
   crash feedback, App Store and Play reviews, iPhone hang and slow-launch
   signatures (the same data as Xcode Organizer), and Android vitals crash
   and ANR (freeze) rates with the top clusters. Then open Xcode > Window >
   Organizer > Crashes for crashes from App Store users (Apple has no API
   for those). Anything new gets fixed or noted before release.
4. **Accessibility by hand (10 minutes):** on a phone, turn on Google's
   Accessibility Scanner app and scan the start page, Settings and the tab
   switcher. On the Mac, Xcode > Open Developer Tool > Accessibility
   Inspector > the simulator > Run Audit, plus a quick pass with VoiceOver
   and the largest text size.
5. **Remote switches:** check `python3 tools/switch.py` in onebrowser-lists
   shows every switch `on`, unless one is off on purpose for this release.
6. Submit for review. After release, run step 3 again after a few days.

### Store report keys (one-time, free)

The store report needs two read-only keys, kept in `~/.store-keys/` on the
Mac (never in the repo).

- **Apple:** App Store Connect > Users and Access > Integrations > App Store
  Connect API > Team Keys > +, role *Developer* (reads TestFlight feedback and
  diagnostics) or *App Manager* if reviews come back as 403. Download the
  `.p8` once (Apple won't show it again) to `~/.store-keys/`, then write
  `~/.store-keys/asc.json`:
  `{"key_id": "ABC123", "issuer_id": "…", "key_file": "~/.store-keys/AuthKey_ABC123.p8"}`.
  These keys don't expire.
- **Google:** in Google Cloud (free), make a project, enable the *Google Play
  Android Developer API* and *Google Play Developer Reporting API*, create a
  service account and download its JSON key to `~/.store-keys/play.json`.
  In Play Console > Users and permissions, invite the service account's
  e-mail with *View app information (read-only)* for One Browser. The key
  doesn't expire unless the project's policy sets one.
- `chmod 600 ~/.store-keys/*`. The secret scan would catch them if they ever
  got copied into the repo.

### Remote switches

If a page script starts breaking sites (a video player or cookie pop-up
change, say) or the phishing list has a bad entry, turn that feature off for everyone
without a release. In a checkout of onebrowser-lists on the Mac:

    python3 tools/switch.py videoAds off
    tools/publish_lists.sh --switches-only

Phones pick it up within a day, at the next list check. Switches:
`cookieBanners`, `fingerprint`, `videoAds` (video ads on every site),
`youtube` (only the rules made for YouTube), `phishingWarnings`. A switch can
only turn a feature off, never on against a person's own setting. Turn it back
on (`on`) once the fixed version is out. The switches travel in the same file
as the lists, from the same place, so they add no request, account or
identifier (that's why this isn't Firebase Remote Config).

## When something breaks

- **A site breaks because of blocking:** the person can turn Shields off for
  that site. If many people hit it, add an exception line to
  `tools/blocklists/extra-rules.txt` in this repo (make the file if it isn't
  there), then in onebrowser-lists run `python3 tools/sync_from_app.py`, commit,
  and `tools/publish_lists.sh`.
- **Video ads come back on YouTube:** YouTube changes its pages a few times a
  year. Find the new names in YouTube's own pages and update the keys and boxes
  in `tools/pagescripts/youtube.js`. Don't copy uBlock Origin's rules: they are
  GPLv3, and this project copies no GPL code (README). Then run `node tools/pagescripts/test.mjs`
  and `tools/build.sh lists`, and ship an update.
- **A video player doesn't start on some site:** try it with "Block video ads"
  off. If it starts then, the player uses a part of Google's IMA SDK that
  `tools/pagescripts/video-ads.js` doesn't have. Google documents the SDK's
  public names; add the missing one, not Google's code. Then as above.
- **A good site gets the phishing warning:** if many people share its address
  (a blog host, a link shortener), add it to `tools/shared-hosts.txt` in
  onebrowser-lists, then run `tools/publish_lists.sh --keep-phishing`.
- **A cookie pop-up isn't rejected:** add its "reject" button to the list
  at the top of `tools/pagescripts/cookie-banners.js`, then the same steps.
- **A feature breaks sites for everyone:** turn it off with a remote switch
  (above), then fix it in the next version.
- **`tools/publish_lists.sh` fails:** one of the list sources has moved or
  is down. The error names it; nothing is pushed, and phones keep the last
  good lists. If it's only the phishing list, add `--keep-phishing`. Otherwise
  fix the URL: `tools/build_blocklists.py` here (then `sync_from_app.py`
  there), or `tools/build_phishing.py` in onebrowser-lists.
- **"LISTS NOT OK":** a file is missing, cut off or doesn't match the manifest.
  The message names it. Phones skip such a set and keep the lists they have.

## Keys and accounts

- Android upload key: `~/.android-keys/onebrowser-upload.jks` on the Mac. Keep
  a copy somewhere safe: losing it means asking Google to reset it.
- Apple: the developer team in `ios/project.yml`, signed in to Xcode on the Mac. Signing is automatic.
- App Store Connect and Play read-only keys for the store report:
  `~/.store-keys/` on the Mac (see "Store report keys").
- No other secrets. The (manual) GitHub Actions use the built-in token, which never expires.

## Mac app (Mac Catalyst)

The Mac app is the iPhone/iPad app built for Mac Catalyst: one Xcode target,
one codebase, same bundle ID (`app.onebrowser`), so it's one App Store app on
iPhone, iPad and Mac. Apple-silicon Macs only (macOS 14 or later).

**Build:** `tools/build_mac.sh` (or `tools/build_mac.sh archive`). It fetches
the engine and tor if missing, builds, runs the unit tests on the Mac and
deletes its build folder afterwards.

**What's Mac-specific, and where:**
- `ios/project.yml`: `SUPPORTS_MACCATALYST`, device family 6 (Mac interface),
  `ARCHS[sdk=macosx*] = arm64`, Mac entitlements, `TOR` flag for iOS only.
- `ios/PrivacyBrowser/Mac/OneBrowser-Mac.entitlements`: the App Sandbox
  (required by the Mac App Store), network client and server (the engine
  listens on 127.0.0.1), ~/Downloads, uploads, camera, mic, location.
- Menus and shortcuts: `App/BrowserCommands.swift`. Windows: `App/BrowserWindow.swift`
  (each window has its own TabStore and its own saved-tabs file). Sidebar:
  `Browser/TabSidebar.swift`. Downloads go to ~/Downloads (`DownloadStore.folder`).
- App icon: `AppIcon-Mac-*.png` in the AppIcon set, made from AppIcon-1024.png.

**Tor on Mac.** Tor.framework has no Mac Catalyst build, so on Mac the
network engine runs the Tor Project's own prebuilt tor (the Tor Expert
Bundle) from inside the app (`netcore/tor_process.go`; the Windows app uses
the same code). `tools/fetch_tor_mac.sh` downloads it into
`ios/Frameworks/tor-macos/`. The version and hash are pinned in
`tools/tor-mac.lock`; the Tor Project's signature is checked when they change.
The "Bundle tor
(Mac)" build step copies it into the app and signs it with
`Mac/tor-helper.entitlements` (sandbox + inherit). tor exits with the app.

**Yearly (or when Tor announces a security release):**
1. `tools/fetch_tor_mac.sh --update` for the newest tor (needs `brew install
   gnupg`), commit `tools/tor-mac.lock`, then `tools/build_mac.sh`
   and a Tor test in the app (Settings > Tor, then check.torproject.org).
2. Bump the iOS Tor.framework version in `ios/project.yml` at the same time.
3. Rebuild the engine (`tools/build_netcore.sh ios`) after Go or library updates.
4. With each new Xcode: build once for Mac and check the menus and windows.
5. If Tor.framework ever ships a Mac Catalyst build, the Mac could use it
   instead: remove `platformFilter: iOS` and the `[sdk=...]` TOR lines.
