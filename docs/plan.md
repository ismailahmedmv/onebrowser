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
| Cookie pop-ups rejected | Yes | Yes | Yes |
| Fingerprint protection | Yes | Yes | Yes |
| Video ads ([how](blocking.md#video-ads)) | Yes | Yes, two settings | Yes |
| Phishing and malware warnings | Yes | Yes | Yes |
| Remote switches | Yes | Yes | Yes |
| Private tabs, each sealed off | Yes | Yes, with a recent WebView | Yes |
| Private tabs lock (Face ID, fingerprint, Windows Hello) | Yes | Yes | Yes |
| Private and proxied tabs ask before opening another app | Yes | Yes | Yes |
| Clear when leaving | Yes | Yes | Yes |
| Tab groups with their own cookies and country | Yes | Yes, with a recent WebView | Yes |
| Country profiles and per-site rules | Yes | Yes | Yes |
| Built-in Tor and bridges | Yes | Yes | Yes |
| Private DNS | Yes | Yes | Yes |
| Tabs come back after a restart | Yes | Yes | Yes |
| Tab sleep | Yes | Yes | No |
| Bookmarks, history | Yes | Yes | Yes |
| Reader View, Find on Page | Yes | Yes | Yes |
| Desktop mode | Yes | Yes | Not needed |
| Downloads | Yes | Yes | WebView2's own |
| Several windows, menu bar | iPad and Mac | No | No |
| Tab sidebar | iPad | No | No |
| Tabs along the top | Mac | No | No |
| Can be the default browser | Mac; iPhone and iPad once Apple allows it | Yes | Yes |

More detail:
- **Search:** DuckDuckGo is the default. The person can pick Google, Startpage,
  Brave or Ecosia in Settings.
- **Crash reports:** the app sends none. Apple, Google Play and the Microsoft
  Store collect their own from people who share diagnostics.
- **Country profiles** use the person's own proxy or server: SOCKS5, HTTP,
  HTTPS, SSH, and VLESS with TLS or Reality (TCP, WebSocket, HTTPUpgrade, gRPC,
  XHTTP). Accounts can be added for Webshare, NordVPN and Private Internet
  Access. One Browser runs no servers.
- **Tor bridges:** Snowflake, WebTunnel and the person's own of those types. Tor comes
  from Tor.framework on iPhone and iPad, tor-android on Android, and the Tor
  Project's own program on Mac and Windows. The iPhone app needs Xcode 27 to
  build, because Tor.framework 409.18.1 does.
- **Lists:** each app has a bundled copy, and the apps download newer ones from
  onebrowser-lists once a day. They must be signed with a key in
  `lists/list-keys.txt`. See [blocking.md](blocking.md).
- **Blocked count:** exact on Android and Windows. On iPhone, iPad and Mac it
  comes from a script the page can't see, so it is close, not exact.

## Built, not yet tried by a person

About 15 branches were merged on 26 December 2026, and more on top of them.
GitHub's computers build every app and run its tests: on iPhone and iPad
simulators, an Android emulator, a Mac and a Windows computer. Nobody has used
the merged apps on a real phone, tablet, Mac or PC. The automatic tests don't
show how these behave:

- iPhone and iPad: everything merged since the first test build of 13 December.
  That is cookie pop-ups, fingerprint protection, video ads, phishing
  warnings, remote switches, tab groups, per-site rules, tabs that come back,
  the private tabs lock, Reader View, downloads, signed lists, asking before
  another app opens, and being the default browser.
- Android: the same list.
- Mac: the whole app, with its Tor helper, windows, menus and tab strip.
- Mac, with a signed app: saving server passwords in the keychain. GitHub's Mac
  can't sign the app, so those four tests are skipped there.
- Windows: the whole app. A build computer installs it, starts it and takes the
  store pictures.
- Video ads: tried only in a test page with a player that follows Google's
  guide, never on a real video site or on youtube.com, and never in Safari's
  engine.
- All: the new blockers with the full lists, and lists downloaded after the
  app is installed.
- All: account profiles (Webshare, NordVPN, PIA) with real accounts, and profiles
  against a real server far away. "Tunnel tests" (MAINTENANCE.md) try every other
  kind of profile, Tor and private DNS in the apps, against servers of their own.
- iPhone, iPad and Mac: the new icon (`AppIcon.icon`).
- iPhone and Android: the accessibility tests.
- The release tools on a Mac: `tools/release/check.sh` and the store report.

Take a line out when someone has tried it, and say here if it failed.

## Known gaps

- The apps can't download lists until `lists/list-keys.txt` has the signing keys
  and the first signed set is published (MAINTENANCE.md, "Signed lists"). Until
  then they use the lists inside the app, and phishing warnings have no list to
  work with.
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
- WebTunnel (built-in) can't connect: on 27 December 2026 the Tor Project's
  built-in list had only Snowflake bridges. A WebTunnel bridge of one's own
  still works.
- On Android, a page can name other sites to look up ahead of time
  (`<link rel=dns-prefetch>`), and WebView asks the network's DNS for them, also
  in a tab with a profile or Tor. The network sees the names. The sites don't
  see the phone's address, but one that makes up such a name can see which DNS
  server asks for it. WebView has no switch for it. WebKit in iOS 26 does the
  same (seen on an iOS 26.5 simulator on 29 December 2026, not on 27.2).
- A tab group or a single tab can leave Tor in a country of its own, several at
  once (`netcore/tor_countries.go`): the engine builds those circuits itself on
  Tor's control port, with Tor's own first two relays, and closes any connection
  that isn't on a circuit ending in that country. No exit there means the page
  doesn't open. The country is where Tor's country file puts the exit's address,
  but that file is wrong for some exits, so the engine asks through each new exit
  which country sites see (`netcore/exit_check.go`: two lookup services and
  Cloudflare's data centre, once a day for an exit) and takes another exit if
  it's a different one. If nobody answers, `netcore/exit_countries.txt` (for 180
  days after it was made) and Tor's file have to do. Lookup sites can still
  disagree with each other. The
  exit country in Settings goes the same way, because Tor itself keeps using some
  circuits of the country before after its `ExitNodes` changes (seen on the real
  network on 29 December 2026). `TestTorCountries` checks
  all this against a small Tor network of real tor programs, and
  `TestRealTorCountries` and `TestRealTorEveryCountry`, which goes through every
  country there is, on the real one (Tunnel tests, app `engine`); bridges
  aren't in them.
- A site rule to a server or Tor moves the whole tab, so everything the site's
  page loads goes along (`ruleAfter` in each app). It stays there while the page
  itself leads to another site (a sign-in, a payment, a redirect) and in windows
  the page opens, and goes back when the person taps a link to another site or
  types an address. What it doesn't cover:
  - The site in a frame of another site's page: only the site's own addresses go
    through the rule's profile there, and what the frame loads from elsewhere
    goes the tab's way. WebRTC is off in every tab for this reason.
  - A rule to Direct covers the site's own addresses only, on purpose: the rest
    of the page would lose its protection.
  - Android phones whose WebView has no profiles (`MULTI_PROFILE`): the site's
    own addresses only, as before.
  - On iPhone, iPad and Mac, a page's script can click its own link to another
    site, and WebKit doesn't say that nobody tapped it. The tab leaves the
    rule's profile then.
  - On Windows, a script that opens another site right after a click counts as
    the person's own choice, because WebView2 says only that. A sign-in or
    payment button that works that way leaves the rule's profile.
  - A form sent to a site with a rule, from a tab that isn't on the profile yet:
    the page opens, without what was in the form.
- Android plays HLS video (most live streams) with its own player, outside
  WebView's proxy. The app therefore refuses such video while any tab uses a
  profile, so a site that offers nothing else shows no video. With only private
  DNS on, that player still asks the network's DNS.
- On iPhone, iPad and Mac, WebKit may ask about passkeys that several sites
  share (iOS 18) outside a tab's proxy or Tor. Nobody has measured this here,
  so passkeys are off in tabs that use one. A tab without one keeps them, also
  for a site with a rule that is in a frame of the page there.
- WebKit's WebTransport goes around the proxy on some versions (seen on an iOS
  26.5 simulator, not on 27.2; reported for 26.4 and 27.3), which shows the site
  the real address. So the WebRTC guard takes it away in the same tabs. Web
  workers still have it: a site made to find the real address could use that.
- On Mac, an HTML file opens without the pictures and styles beside it: the App
  Sandbox lets the app read only the file the person opened.
- `core/` is an early Rust skeleton that nothing uses.

## Not built

- Scriptlets, extended CSS and regular expression rules from the filter lists.
- Skipping bounce trackers.
- Choosing filter lists, and reporting a broken site.
- Accounts for Mullvad and IVPN.
- Encrypted sync.
- A browser engine of our own on Android (GeckoView or Chromium), and another
  engine for people in the EU on iPhone.
