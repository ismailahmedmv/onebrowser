# Ad and tracker blocking

All the apps use EasyList (ads) and EasyPrivacy (trackers), plus the hand-written
`tools/blocklists/starter-domains.txt` and, if present, `tools/blocklists/extra-rules.txt`
(our own rules in the same Adblock Plus syntax). The Windows app reads the same
files as Android.

## Updating the lists

    python3 tools/build_blocklists.py --fetch --stats \
        --check-selectors node tools/blocklists/check_selectors.mjs

`--fetch` downloads fresh copies into `tools/blocklists/cache/` (not committed).
`--check-selectors` drops element-hiding selectors a browser rejects, because one bad
selector stops WebKit compiling a whole list; it needs Playwright with Chromium.

This refreshes the copies bundled in the apps. The lists that phones download are
built by the same script in the onebrowser-lists repo, which holds a copy of it:
after changing `tools/build_blocklists.py` or `tools/blocklists/`, run
`python3 tools/sync_from_app.py` there. See MAINTENANCE.md.

## What each app does with them

| | iPhone, iPad and Mac | Android |
|---|---|---|
| Requests | WebKit content rule lists (`rules-network-N.json`), several lists because WebKit allows 150,000 rules a list | `FilterEngine.kt` reads `assets/filters.txt`: domain sets plus pattern rules indexed by word, about 15 µs a check on a computer |
| Ad boxes (element hiding) | `css-display-none` rules (`rules-cosmetic-N.json`) | `CosmeticFilter.kt` builds a style sheet per site, added as the page starts |
| Pop-ups and pop-unders | Windows to listed ad domains are stopped; a window a page opens to another site without a tap on a link is stopped with a "Pop-up blocked, Open" banner | The same, with a snackbar |
| Push notification prompts | WKWebView has no web notifications | Android WebView has no web notifications |

Not converted yet: scriptlets (`##+js`), extended CSS (`#?#`, `:has-text`), regular
expression rules, `$csp`, `$redirect`, `$removeparam`. Run with `--stats` to see counts.

## Video ads

"Block video ads" turns on two scripts in `tools/pagescripts/`; the blocklists do
the rest. On Android the second script has a setting of its own, "Stronger video ad
blocking", which starts off.

- `video-ads.js` runs on every site and in frames. Most players that show ads load
  Google's IMA SDK. The blocklists stop it, and some players then never start. The
  script gives the page a small stand-in that always answers "no ads this time", so
  the player goes to the video. It does the same for Amazon's ad auction. A page
  that asks for neither is left exactly as it was.
- `youtube.js` runs only on YouTube, which uses neither. It takes the ads out of
  YouTube's video data before its player reads it, and hides ad boxes.

What it can't do:

- **YouTube with the general rules alone:** they stop ad reports and requests for
  more ad breaks, and hide most ad boxes. They can't remove ads that YouTube lists in
  its own video data and sends from the same servers as the videos. Only
  `youtube.js` does that, and it can stop working when YouTube changes its site.
- **Ads a site puts into the video itself on its server** stay on any site.
- **Some big TV and news sites** (EasyList lists them) may load the real IMA SDK,
  because their players broke without it. Ads can still play there.

The remote switches are `videoAds` for the first script and `youtube` for the second.

## Fingerprint protection and cookie pop-ups

- `fingerprint.js` makes tiny changes to pictures read back from a canvas and to sound
  rendered off-line, different on each site and at each launch. One-colour areas,
  small reads and graphics calculations stay exact. It doesn't reach web workers.
- `cookie-banners.js` presses "reject" in known consent tools, and elsewhere only in a
  box that talks about cookies and has nothing to type in. It never answers "Deny"
  on a page where an app asks to use an account. If the pop-up stays, it presses
  again, four times at most, and then hides a known tool's pop-up.

`node tools/pagescripts/test.mjs` checks all four scripts in Chromium. After a change,
run `sh tools/pagescripts/sync.sh` to copy them into the apps.

## Licence

EasyList and EasyPrivacy are by The EasyList authors (https://easylist.to/), dual
licensed under GPLv3 and Creative Commons Attribution-ShareAlike 3.0. Shipping them
needs an attribution line in the app (Settings > About) and the CC BY-SA licence
for the converted files. onebrowser-lists carries the same notice in
`THIRD-PARTY-NOTICES.md`, with the MIT notice of the phishing list.
