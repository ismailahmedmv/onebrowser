# One Browser

A fast privacy browser for iPhone, iPad, Mac, Android and Windows. App ID `app.onebrowser`.
What is built, and what has not been tried on a real device yet, is in [docs/plan.md](docs/plan.md).

- **Blocking:** ads and trackers (EasyList and EasyPrivacy), cookie pop-ups answered with "reject", pop-ups, tracking links, HTTPS Only, video ads, phishing and malware warnings.
- **Privacy:** private tabs each sealed off, locked with Face ID or fingerprint if wanted, hidden in the app switcher; fingerprint protection; Fire button and "clear when leaving"; a "What sites see" check.
- **Network:** country profiles through the person's own proxy or server (SOCKS5, HTTP, SSH, VLESS/Reality, Webshare, NordVPN, PIA), built-in Tor with bridges, private DNS, per-site rules, tab groups. One Browser runs no servers or VPN of its own.
- **Everyday:** tabs that come back after a restart, bookmarks, history, downloads, Reader View, Find on Page, desktop mode.
- **Crash reports:** off unless the person turns them on (on at first in TestFlight). Addresses and names are removed first.

The Windows app is smaller: it has ad and tracker blocking, pop-up blocking, link cleaning, HTTPS Only, phishing warnings, private tabs, tab groups and the whole Network part, but not the other protections or the Everyday list.

## Layout

- `ios/` SwiftUI app with WKWebView, for iPhone, iPad and Mac (Mac Catalyst). The Xcode project is generated from `ios/project.yml` with XcodeGen.
- `android/` Kotlin and Jetpack Compose app with Android System WebView.
- `windows/` C# app with WinUI 3 and Microsoft Edge WebView2. See [windows/README.md](windows/README.md).
- `netcore/` The network engine in Go (country profiles, Tor transports, private DNS, downloads). gomobile builds it for the phones and the Mac; on Windows it runs as a small helper program.
- `tools/` Build scripts, page scripts (`tools/pagescripts`) and their checks.
- `docs/` Plan, blocking notes, and notes for the app stores' reviewers.
- `legal/` Privacy policy and the open-source licence list, shown in every app.
- `design/` Icon sources.
- `core/` An early Rust skeleton. Nothing uses it; the Go engine does its job.
- The downloadable lists live in a separate repo, [onebrowser-lists](https://github.com/ismailahmedmv/onebrowser-lists). It must be public for the apps to read it.

## Building

`tools/build.sh test` runs the engine, page script, licence and unit tests. `tools/build.sh ios`, `android` and `mac` make the builds; `tools/build_windows.ps1` makes the Windows one, on Windows. `tools/release/check.sh` is the full check before a release. See [MAINTENANCE.md](MAINTENANCE.md) for what needs doing each year.

## Rules for this project

- No GPL code copied (SnowHaze and others are used for ideas only). The apps link none either: `tools/build_licenses.py` and a test in `netcore/` stop the build if a library brings some. Check every library's and filter list's licence before adding it.
- The browser runs no VPN of its own. Country profiles use a proxy, server or Tor that the person adds.
- No paid services and no keys that expire.

## Licence

The code written for this project is under the MIT License, see [LICENSE](LICENSE). Some files and libraries come from others and keep their own licences:

- Filter rules converted from [EasyList and EasyPrivacy](https://easylist.to/), by The EasyList authors: Creative Commons Attribution-ShareAlike 3.0. This covers the converted files too (`filters.txt`, `cosmetic.txt`, `popup-domains.txt`, `rules-*.json` and the generated `blocklist-*` files), wherever they appear in the repository.
- Mozilla's [Readability.js](https://github.com/mozilla/readability), inside `reader.js`: Apache License 2.0.
- The Gradle wrapper (`gradlew`, `gradlew.bat`, `gradle-wrapper.jar`): Apache License 2.0.
- The Tor bridge library [lyrebird](https://gitlab.torproject.org/tpo/anti-censorship/pluggable-transports/lyrebird): BSD. The network engine uses only its Snowflake and WebTunnel parts. Its meek and obfs4 parts need GPL-3.0 code, so they are left out.
- Licence texts in `legal/sources/texts/` and every library the apps are built with: their own licences, listed in the apps under Settings > About.

Tor is a trademark of The Tor Project; all rights reserved. See [torproject.org](https://www.torproject.org/). This product is not endorsed or sponsored by, or affiliated with, the Tor Project. Other product names belong to their owners and are used only to say what the app works with.
