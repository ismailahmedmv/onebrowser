# Keeping One Browser running

One Browser is built to need little care. Most things look after
themselves; a few need a short visit once a year. Everything below runs
from one command, `tools/build.sh`.

## What runs by itself

| What | How | Where to look if it stops |
| --- | --- | --- |
| Ad, tracker and phishing lists, remote switches | GitHub rebuilds, signs and publishes them every Monday in [onebrowser-lists](https://github.com/ismailahmedmv/onebrowser-lists). The apps read one small signed file there once a day and download only what changed. The repo must be public, or the apps get "not found". | If a weekly run fails, GitHub opens an issue there and e-mails you. `python3 tools/check_lists.py --live` in onebrowser-lists says whether phones get a complete set. |
| Tor bridges | iPhone, iPad, Mac and Android ask the Tor Project for fresh bridges about once a day, through Tor itself, while the built-in bridges are in use. Windows asks when the person presses the button for newer bridges. | Nothing to do. |
| Tests | Started by hand: the workflows below, or `tools/build.sh test` on the Mac. | The run's page on GitHub, or the command's output. |
| Library updates | Dependabot opens grouped update PRs once a month (`.github/dependabot.yml`); free, no Actions minutes. | The repo's Pull requests and Security tabs. |

No paid services, API keys or certificates that expire are used, apart from
the Apple and Google developer accounts themselves.

## GitHub Actions

GitHub's standard machines are free and unlimited for public repos, and only
those are used. Never pick a "larger runner" (labels such as `-xlarge` or
`-large`): those always cost money. If this repo ever goes private again, its
runs count against the account's free minutes.

`tools/ci.py` starts the ones that a change needs and reads the results. It needs
only `gh` signed in:

    tools/ci.py start      on the pushed branch: starts what its changes need
    tools/ci.py result     passed or failed for each app, and why, in a few lines
    tools/ci.py again RUN  repeats only the jobs that failed

In this repo every workflow starts by hand, with that or in the Actions tab (the
workflow > Run workflow):

- **iPhone, iPad and Mac build:** builds the app, and runs its tests on an
  iPhone simulator, an iPad simulator and the Mac. The Mac waits for the other two,
  because GitHub's Macs are few and phones come first. A run of only the Mac
  (device: Mac) can't see other runs, so start it when no iPhone run is waiting.
  The network engine isn't built again if a run of the last 14 days built it from
  the same code (`tools/find_engine.sh`).
  GitHub's Intel Macs are often free sooner: they build the network engine, and
  with `intel` on also run the iPhone and iPad tests, on iOS 26. That's for a first
  look. It's slower, and some screen tests run out of time there.
- **Android build:** the app, unit tests, Android Lint, and UI tests on an emulator.
- **Windows build:** the app and its tests, and starts the zip and the Store package.
- **Checks:** the network engine, its libraries' known security problems, the
  licence list and the page scripts. With `real_sites` on, it also tries the cookie
  pop-up script on real websites, in the engines of Safari and Chrome.
- **Tunnel tests:** country profiles, Tor, private DNS and leaks in the real apps,
  against test servers that run in the same job. Run it after a change to the
  network engine, the profiles or Tor. It uses the real Tor network a little, so
  a slow day there can fail it.

- **Store screenshots:** the phone pictures for Google Play, taken in the real
  Android app with made-up websites (`tools/screenshots`). Run it when the screens
  change; the pictures are at the bottom of the run's page.

They sign nothing with the store keys and upload nothing to a store. What they
print and the builds they keep can be read by anyone.

Only these two sign and upload, both to testers only, and only from `main` after
the tests pass (below):

- **TestFlight**
- **Google Play testing**

**Release for testers** starts all of them in the right order. It is the one to use
for a new version.

In onebrowser-lists, **Rebuild lists** runs by itself every Monday.

## A new version for testers

Actions tab > **Release for testers** > Run workflow, type the version, such as
`0.3.0`, and press the button. Or, on a computer with `gh` signed in:

    python3 tools/release/release.py 0.3.0

That is all. No step waits for a person:

1. It writes the version and the build number into every app and commits that to `main`.
2. It runs **Checks**. If one fails, nothing is built.
3. It builds and tests the phone apps, side by side. The iPhone and iPad app goes to
   TestFlight and the Android app to Google Play's internal testing, each as soon as
   its own tests pass. When both have ended, the Windows app follows, also if one of
   them failed. It stays in its run as a package, because the
   Microsoft Store has no testers' track that works before the first release.
4. When everything passed, it puts the tag `v0.3.0-1` on the commit (version 0.3.0, build 1).

The run's page then has a report: what passed, what to know, and what changed since
the last version. The whole thing takes an hour or two. It is free, and it can't
release to the public.

- **Something failed, or it took too long:** fix it on `main` if need be, and start
  the same version again. It repeats only what failed, or everything if `main` has
  changed: then as the next build, if a store may have the last one. If GitHub had no free Mac, it tries again by itself.
- **To see what it would do:** tick "Only say what would happen", or add `--dry-run`.
- **Without Google Play:** take the tick away, or add `--no-play`. The first upload
  to Google Play is never part of a release: start **Google Play testing** by hand
  for that one (below).
- **Only one app:** choose it under "Which app to send", or add `--only TestFlight`.
  Such a release gets no tag.
- **To add a step,** such as a security review or a full test: make it a workflow
  that fails when something is wrong, and add one line to `BEFORE` in
  `tools/release/release.py`. Take its name out of `NOT_YET` there.

### Version and build numbers

Builds are counted from 1 for each version: 0.3.0 (1), 0.3.0 (2), then 0.4.0 (1).
Every app shows that in its settings. The release sets it, so there is nothing to
do by hand. Some stores want a number that never goes back, and get one beside it:

| Where | 0.3.0 (1) is there | Why |
| --- | --- | --- |
| TestFlight, iPhone and iPad | 0.3.0 (1) | Apple lets a new version start again at 1 |
| TestFlight, Mac | 0.3.0 (105), for example | [Mac builds have to go up across versions](https://developer.apple.com/library/archive/technotes/tn2420/_index.html). 100 + the number of the TestFlight run |
| Play Console | release "0.3.0 (1)", version code 102, for example | [Each version code has to be higher](https://developer.android.com/studio/publish/versioning). 100 + the number of the Google Play testing run. Google Play shows people only 0.3.0 |
| Microsoft Store package | 1.3.1.0 | [No version may start with 0, and the last part is the Store's](https://learn.microsoft.com/en-us/windows/apps/publish/publish-your-app/msix/app-package-requirements): first part + 1, third part x 100 + build |

Version 0.2.0 still had the old numbers, up to 103.

## TestFlight

**TestFlight** (Actions tab > TestFlight > Run workflow) builds the iPhone and
iPad app from `main`, runs their tests, and signs and sends the app to TestFlight
if they pass. Then it does the same for the Mac app, also when the phones failed. `app` sends only one of the two. On a Mac, TestFlight shows the Mac
app once there is one; before that it offers the iPad app. Nobody has to approve it. It is
free, and needs no Mac of your own.

The build is for testers in the team only (`testFlightInternalTestingOnly`).
Apple won't give it to outside testers or the App Store. An App Store build
still comes from `tools/build.sh ios` on a Mac.

Setting up, once. The order matters, because the key must never be in an
environment that every branch can use:

1. In this repo: Settings > Environments > New environment, called `testflight`.
2. Under **Deployment branches and tags**, choose "Selected branches and tags" and
   add the branch `main`.
3. In App Store Connect: Users and Access > Integrations > App Store Connect API >
   Team Keys > +, with the role **Admin**. Apple signs for the App Store only for
   that role. The `.p8` file can be downloaded once. If the page asks you to
   request access first, the Account Holder does that there.
4. Back in the environment, under **Environment secrets**, add:
   - `ASC_KEY_ID`: the key's ID
   - `ASC_ISSUER_ID`: the issuer ID above the list of keys
   - `ASC_KEY_P8`: the whole text of the `.p8` file
5. Move the `.p8` file to a password manager and delete the download.

Add them there, not under "Secrets and variables", where every workflow could read
them. The run checks first that only `main` can use the environment, and stops if
not. Anyone who can push to `main` can use the key, so be careful whom you give
write access. To approve each upload yourself, turn on **Required reviewers** in
the environment and add yourself.

One key works for every app in the same Apple team, and it doesn't expire. An
Admin key can change everything in the team's App Store Connect, so if it ever
gets out, revoke it there at once and make a new one. No certificate or profile
is needed: Apple keeps those and signs with them.

Started by itself, it sends the version and build that `main` has, and stops at once
if TestFlight already has that one for iPhone. **Release for testers** counts on.

Apple asks about encryption for every build. The app answers it:
`ITSAppUsesNonExemptEncryption` is false in both `Info.plist` files, because it uses
only standard encryption and isn't sold in France
([Apple's table](https://developer.apple.com/help/app-store-connect/reference/app-information/export-compliance-documentation-for-encryption/)).
Look at that answer again before adding France, or any encryption that isn't an
international standard. US rules can also ask the owner for a short self-classification
report once a year.

## Google Play testing

**Google Play testing** (Actions tab > Google Play testing > Run workflow) builds
the Android app from `main` and runs its tests. If they all pass, one last job
signs the app and puts it on Google Play's internal testing track, for the testers
on that list only. Nobody has to approve it. It is free.

It never touches another track. To release a build that was tested, promote it in
Play Console > Testing > Internal testing > Promote release.

**Look in Play Console > Publishing overview before you start a run.** With every
upload, Google also sends the other changes that are ready there for review, such
as a new store listing. No setting in the upload prevents that. Turn on **Managed
publishing** on that page, so that nothing goes live after a review until you say
so. Internal testing isn't held back by it.

Setting up, once. The order matters, because the key must never be in an
environment that every branch can use:

1. In this repo: Settings > Environments > New environment, called `play-testing`.
   Under **Deployment branches and tags**, choose "Selected branches and tags" and
   add the branch `main`.
2. Open [Google Cloud Shell](https://shell.cloud.google.com), signed in as an owner
   of a Google Cloud project (a free one will do), and run this with the project's
   ID in place of PROJECT:

       git clone --depth 1 https://github.com/ismailahmedmv/onebrowser
       onebrowser/tools/setup_play_testing.sh play-testing-uploads@PROJECT.iam.gserviceaccount.com

   It makes that service account if it isn't there yet, and prints two values. Add
   them in the environment, under **Environment secrets**, as
   `PLAY_WORKLOAD_PROVIDER` and `PLAY_SERVICE_ACCOUNT`.
3. In Play Console: Users and permissions > Invite new users, with that service
   account's address, and for One Browser only "View app information" and "Release
   apps to testing tracks". It can then never release to everyone. Don't use the
   account of the store report below: that one has a key file.
4. On the Mac that has the upload key, copy the key, add it there as
   `ANDROID_KEYSTORE_BASE64`, then do the same with its password as
   `ANDROID_KEYSTORE_PASSWORD`:

       base64 -i ~/.android-keys/onebrowser-upload.jks | pbcopy
       pbcopy < ~/.android-keys/onebrowser-upload.pass

Add them there, not under "Secrets and variables", where every workflow could read
them. The run checks first that only `main` can use the environment, and stops if
not. Anyone who can push to `main` can use the key, so be careful whom you give
write access. To approve each upload yourself, turn on **Required reviewers** in
the environment and add yourself.

Google needs no key file here. It lets in this one job, because GitHub vouches for
it, so there is no Google key that could expire or leak.

The upload key only proves to Google who uploads. Phones see another key, which
Google keeps (Play App Signing). If the upload key ever gets out, ask for a new one
in Play Console > Test and release > App integrity > Play app signing > Request
upload key reset.

GitHub's version codes go up from 101. Google Play takes only higher numbers than
it has had, so if you upload from a Mac after that, raise `versionCode` in
`android/app/build.gradle.kts` above the number Play Console shows.

While Google Play still counts One Browser as a draft app, uploads arrive as drafts.
The run says so. Finish each one in Play Console > Testing > Internal testing.

## Signed lists

The apps accept lists only if they are signed with a key they know. The public
halves are in `lists/list-keys.txt`, the same file here and in onebrowser-lists.
While that file has no keys, the apps download nothing and use the lists
that came with them. Setting up, once:

1. In a checkout of onebrowser-lists on the Mac, run `tools/make_keys.sh`. It makes a
   main key and a spare, and says where each one goes.
2. Put the two public lines in `lists/list-keys.txt` in both repos.
3. Add the main private key as the secret `LISTS_SIGNING_KEY` in onebrowser-lists
   (Settings > Secrets and variables > Actions). Keep the spare offline, in a
   password manager for example. Never put either in a repo.
4. In onebrowser-lists: Actions > Rebuild lists > Enable workflow, then Run workflow.

The keys don't expire. If the main key is lost or gets out, put the spare in
the secret, make a new pair, and ship its public half with the next version.

## Once a month or so (a few minutes, optional)

Look at Dependabot's update PRs (if any): start the build workflows on the
PR's branch and merge the ones that pass.

The list builder is edited only here (`tools/build_blocklists.py` and
`tools/blocklists/`). After a change, run `python3 tools/sync_from_app.py` in
onebrowser-lists, commit and push; the next Monday uses it. To publish at once,
start Rebuild lists by hand, or run `tools/publish_lists.sh` on the Mac.

## Once a year (about an hour)

Google Play asks every app to target a recent Android version each August,
and Apple asks for builds made with a recent Xcode each spring. Both are the
same small job:

1. **Update the tools.** Install the newest Xcode (Mac App Store; 27 or later,
   because Tor's Swift package needs it) and Android
   Studio. Run `brew upgrade go node xcodegen gitleaks swiftlint detekt`.
2. **Raise the Android target.** In `android/app/build.gradle.kts`, set
   `targetSdk` and `compileSdk` to the level Play asks for (Play Console shows
   it under Policy status).
3. **Refresh the pinned pieces** (optional, but keeps security fixes coming):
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
   - Tor exits that aren't in the country Tor's file says: Actions > Tor exit
     countries, then commit the file it keeps as `netcore/exit_countries.txt`.
     The engine finds these exits itself too, so this only saves time, and
     matters if the lookup services in `netcore/exit_check.go` are ever gone.
   - Windows: see "Once a year" in `windows/README.md`.
   - Then `python3 tools/build_licenses.py`, and commit the new licence list.
     Apart from Go modules, libraries are listed by hand in
     `legal/sources/extra.json`; their versions are read from the project
     files. The tool stops if a library brings GPL code
     into an app.
4. **Test:** `tools/build.sh test`. Then open canyoublockit.com, a country
   profile and a Tor tab in the simulators, and the "What sites see" check.
5. **Release:** a new version for testers, as above. When it is good, the store
   release: `tools/build.sh ios` for the App Store, and in Play Console Testing >
   Internal testing > Promote release.

## Crash reports

The apps send none and have no crash reporting library. The stores collect
their own, free, from people who share diagnostics:

- **iPhone, iPad and Mac:** Xcode > Window > Organizer > Crashes. TestFlight
  testers always share.
- **Android:** Play Console > Android vitals > Crashes and ANRs, for installs
  from Google Play. `CrashScrubber` takes addresses and names out of the error
  messages first. The bundle carries the code map and the engine's function
  names, so nothing has to be uploaded by hand.
- **Windows:** Partner Center > Health, for the Store version, for 30 days. The
  zip version reports nothing.

## Default browser

- **iPhone and iPad:** Apple has to allow it first. The Account Holder asks for the
  entitlement `com.apple.developer.web-browser` for `app.onebrowser` at
  https://developer.apple.com/contact/request/default-browser-entitlement/. Once granted,
  make the change described in `ios/project.yml` (look for DEFAULT_BROWSER).
- **Mac, Android and Windows:** nothing to do. Settings > Default browser opens
  the system's page.

## Every major release

A major release is a new feature version (0.3, 0.4, 1.0 …), not a quick fix.
Testers get it with the button above. Before the store release it goes through
every step below. No phased release: when it's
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
2. **Send it to testers:** the button above. Google's **pre-launch report** then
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
without a release. On GitHub: edit `switches.json` in onebrowser-lists, commit it
to `main`, and start Rebuild lists by hand. Or in a checkout of it on the Mac:

    python3 tools/switch.py videoAds off
    git commit -am "Turn videoAds off" && git push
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
  there), then in onebrowser-lists run `python3 tools/sync_from_app.py`, commit
  and push, and start Rebuild lists by hand.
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
  onebrowser-lists, commit and push, and start Rebuild lists by hand.
- **A cookie pop-up isn't rejected:** add its "reject" button to the list
  at the top of `tools/pagescripts/cookie-banners.js`, then the same steps.
- **A feature breaks sites for everyone:** turn it off with a remote switch
  (above), then fix it in the next version.
- **Rebuild lists or `tools/publish_lists.sh` fails:** one of the list sources
  has moved or is down. The error names it, and phones keep the last good
  lists. It often works again a week later. Otherwise fix the URL: `tools/build_blocklists.py` here (then `sync_from_app.py`
  there), or `tools/build_phishing.py` in onebrowser-lists.
- **"LISTS NOT OK":** a file is missing, cut off or doesn't match the manifest.
  The message names it. Phones skip such a set and keep the lists they have.

## Keys and accounts

- Android upload key: `~/.android-keys/onebrowser-upload.jks` on the Mac. Keep
  a copy somewhere safe: losing it means asking Google to reset it.
- Apple: the developer team in `ios/project.yml`, signed in to Xcode on the Mac. Signing is automatic.
- App Store Connect and Play read-only keys for the store report:
  `~/.store-keys/` on the Mac (see "Store report keys").
- List signing keys: the main one is the Actions secret `LISTS_SIGNING_KEY` in
  onebrowser-lists, the spare is offline (see "Signed lists").
- No other secrets. GitHub Actions use the built-in token, which never expires.

## Mac app (Mac Catalyst)

The Mac app is the iPhone/iPad app built for Mac Catalyst: one Xcode target,
one codebase, same bundle ID (`app.onebrowser`), so it's one App Store app on
iPhone, iPad and Mac. Apple-silicon Macs only (macOS 14 or later).

**Build:** `tools/build_mac.sh` (or `tools/build_mac.sh archive`). It fetches
the engine and tor if missing, builds, runs the unit tests on the Mac and
deletes its build folder afterwards. `tools/test_mac_ui.sh` then clicks through
the window and measures its spacing.

**What's Mac-specific, and where:**
- `ios/project.yml`: `SUPPORTS_MACCATALYST`, device family 6 (Mac interface),
  `ARCHS[sdk=macosx*] = arm64`, Mac entitlements, `TOR` flag for iOS only.
- `ios/PrivacyBrowser/Mac/Info.plist`: the Mac's own copy of `Info.plist`, which
  also opens HTML files.
- `ios/PrivacyBrowser/Mac/OneBrowser-Mac.entitlements`: the App Sandbox
  (required by the Mac App Store), network client and server (the engine
  listens on 127.0.0.1), ~/Downloads, uploads, camera, mic, location.
- Menus and shortcuts: `App/BrowserCommands.swift`. Windows: `App/BrowserWindow.swift`
  (each window has its own TabStore and its own saved-tabs file). Layout:
  `Browser/DesktopLayout.swift` and `DesktopTabStrip.swift`, also used when the
  iPad app runs on a Mac. Downloads go to ~/Downloads (`DownloadStore.folder`).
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
