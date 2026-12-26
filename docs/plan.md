# Plan summary

One Browser is a privacy browser for iPhone, iPad, Mac, Android and Windows.
This page says what the code does today, what nobody has tried on a real
device yet, and what isn't built. Last checked against the code on
26 December 2026.

Speed targets: open the app in under 0.5 s on iPhone 13 and under 0.8 s on a
mid-range Android phone; under 0.1 ms per request check; under 600 MB with 20
tabs. None of these has been measured on a device.

## What is in the code

| | iPhone, iPad, Mac | Android | Windows |
|---|---|---|---|
| Pages are drawn by | WebKit | Android System WebView | Microsoft Edge WebView2 |
| Ads and trackers blocked (EasyList, EasyPrivacy) | Yes | Yes | Yes |
| Ad boxes hidden | Yes | Yes | Yes |
| Pop-ups and pop-unders blocked | Yes | Yes | Yes |
| Tracking links cleaned, HTTPS Only | Yes | Yes | Yes |
| Cookie pop-ups rejected | Yes | Yes | No |
| Fingerprint protection | Yes | Yes | No |
| Video ads, one setting ([how](blocking.md#video-ads)) | Yes | Yes | No |
| Phishing and malware warnings | Yes | Yes | Yes |
| Remote switches | Yes | Yes | For phishing warnings only |
| Private tabs, each sealed off | Yes | Yes, with a recent WebView | Yes |
| Private tabs lock (Face ID, fingerprint) | Yes | Yes | No |
| Clear when leaving | Yes | Yes | Yes |
| Tab groups with their own cookies and country | Yes | Yes, with a recent WebView | Yes |
| Country profiles and per-site rules | Yes | Yes | Yes |
| Built-in Tor and bridges | Yes | Yes | Yes |
| Private DNS | Yes | Yes | Yes |
| Tabs come back after a restart, tab sleep | Yes | Yes | No |
| Bookmarks, history | Yes | Yes | No |
| Reader View, Find on Page, desktop mode | Yes | Yes | No |
| Downloads | Yes | Yes | WebView2's own |
| Several windows, menu bar, tab sidebar | iPad and Mac | No | No |
| Crash reports, if turned on | Yes | Yes | Yes |

More detail:
- **Search:** Google is the default. The person can pick DuckDuckGo, Startpage,
  Brave or Ecosia in Settings.
- **Country profiles** use the person's own proxy or server: SOCKS5, HTTP,
  HTTPS, SSH, and VLESS with TLS or Reality (TCP, WebSocket, HTTPUpgrade, gRPC,
  XHTTP). Accounts can be added for Webshare, NordVPN and Private Internet
  Access. One Browser runs no servers.
- **Tor bridges:** Snowflake, WebTunnel and the person's own of those types. Tor comes
  from Tor.framework on iPhone and iPad, tor-android on Android, and the Tor
  Project's own program on Mac and Windows. The iPhone app needs Xcode 27 to
  build, because Tor.framework 409.18.1 does.
- **Lists:** each app has a bundled copy, and the apps download newer ones from
  onebrowser-lists once a day. See [blocking.md](blocking.md).
- **Blocked count:** exact on Android and Windows. On iPhone, iPad and Mac it
  comes from a script the page can't see, so it is close, not exact.

## Built, not yet run on a device

About 15 branches were merged on 26 December 2026. Nobody has run the merged
apps on a real phone, tablet, Mac or PC. Tests on a build computer don't show
how these behave:

- iPhone and iPad: everything merged since the first test build of 13 December.
  That is cookie pop-ups, fingerprint protection, video ads, phishing
  warnings, remote switches, tab groups, per-site rules, tabs that come back,
  the private tabs lock, Reader View, downloads, and crash reports.
- Android: the same list.
- Mac: the whole app, with its Tor helper, windows, menus and sidebar.
- Windows: the whole app. A build computer has started it once for 30 seconds.
- Video ads: tried only in a test page with a player that follows Google's
  guide, never on a real video site or on youtube.com, and never in Safari's
  engine.
- All: the new blockers with the full lists, and lists downloaded after the
  app is installed.
- All: Tor bridges, and VLESS, SSH and account profiles against real servers.
- iPhone, iPad and Mac: the new icon (`AppIcon.icon`).
- iPhone and Android: the accessibility tests.
- The release tools on a Mac: `tools/release/check.sh`, the store report, and
  the crash symbol upload.

Take a line out when someone has tried it, and say here if it failed.

## Known gaps

- The apps can't download lists until onebrowser-lists is public and a complete
  set is published. Until then they use the lists inside the app, and phishing
  warnings have no list to work with.
- Page scripts don't run in web workers. A page can read its canvas or the core
  count there and get the real answer, so fingerprint protection has a gap.
- A page can make an empty frame and use the frame's own functions before the
  page scripts reach them. The fingerprint script doesn't stop this. The WebRTC
  guard stops the ways in tools/webrtc-guard-test.mjs, but not a script that
  runs while a frame is being added, such as a frame and a script in one
  fragment. A site made to find the real address behind a proxy could use that.
- obfs4 and meek Tor bridges don't work. The only library for them has GPL-3.0
  code, so it was taken out on 26 December 2026. An obfs4 choice saved in an
  older test build becomes Snowflake.
- WebTunnel (built-in) works only if the Tor Project's built-in list has
  WebTunnel bridges. If it has none, the app says so. Nobody has checked this
  against the live list.
- `core/` is an early Rust skeleton that nothing uses.

## Not built

- Scriptlets, extended CSS and regular expression rules from the filter lists.
- Skipping bounce trackers.
- Choosing filter lists, and reporting a broken site.
- Accounts for Mullvad and IVPN (Mullvad's DNS is there).
- Encrypted sync.
- A browser engine of our own on Android (GeckoView or Chromium), and another
  engine for people in the EU on iPhone.
