# Notes for store reviewers

Text to paste into App Store Connect (App Review Information > Notes), Play
Console and Partner Center (Notes for certification). It must stay true: when
the app changes, change this page before the next upload. Leave out the lines
in brackets that don't apply to the store.

## The notes

One Browser is a web browser with privacy protection. There is no account and
no sign-in, and nothing to buy. The app has no advertising and no analytics,
and we run no servers that browsing goes through.

**Pages** are drawn by the system's own engine: WebKit on Apple devices,
Android System WebView, and Microsoft Edge WebView2 on Windows.

**Ad and tracker blocking.** The app blocks requests and hides page parts using
the public filter lists EasyList and EasyPrivacy. A person can turn it off for
one site (Shields) or for all sites (Settings). The app downloads new copies of
the lists about once a day from a public GitHub address. They are data, not
code: all scripts and code are inside the app you are reviewing. The same file
can carry switches that turn one of the app's protections off if it breaks
websites. A switch can't add or unlock anything.

[Not on Google Play:] **Block video ads** is one setting, on by default.
It works on video players on any website: when a page asks for a common video ad
script that the filter lists block, the app answers "no ad available" so that
the video starts. It includes rules made for YouTube's website, which take out
the ads that YouTube lists in its page data. It changes only what this browser
shows. It doesn't download videos, get around payments, sign-ins or copy
protection, or change any other app. The setting can be turned off.

[Google Play only:] **Video ads** have two settings. "Block video ads" is on by
default and works on video players on any website: when a page asks for a common
video ad script that the filter lists block, the app answers "no ad available"
so that the video starts. "Stronger video ad blocking" is off until the person
turns it on. It includes rules made for YouTube's website, which take out the
ads that YouTube lists in its page data. Both change only what this browser
shows. They don't download videos, get around payments, sign-ins or copy
protection, or change any other app.

**Phishing warnings.** The app compares the site being opened with a list stored
on the device and shows a warning first. The address isn't sent anywhere. The
person can still continue.

**Country profiles** are proxy servers that the person adds: their own server
(SOCKS5, HTTP, SSH or VLESS), or their existing account with a provider such as
Webshare, NordVPN or Private Internet Access. We don't sell, supply or run
servers. A profile works only for tabs in this app. It isn't a device-wide VPN
and installs no VPN profile. Everything else in the app works without one, so a
review doesn't need a server.

**Tor** is built in and off until the person turns it on in Settings. It uses the Tor Project's software and public network, for tabs in this
app only. Bridges (Snowflake, WebTunnel) help where Tor is blocked. To
try it, turn Tor on, wait up to a minute, and open check.torproject.org.

**Private tabs** keep nothing after they are closed. (On older Android phones
whose WebView can't keep tabs apart, they share cookies with normal tabs, and the
app says so.) They can be locked with Face ID or a fingerprint; the device does
that check. [Not on Windows.]

**Camera, microphone and location** are used only when a website asks, and only
after the person agrees.

**Other apps.** When a page in a private tab, or in a tab that uses Tor or a
proxy, wants to open another app, One Browser asks the person first.

**Default browser.** The app opens web links and can be chosen as the default
browser in the system's settings. [On iPhone and iPad only once Apple has
granted the default browser entitlement.]

**Crash reports.** The app sends none and has no crash reporting library. We see
only what the store itself shows us.

The privacy policy and the open-source licences are in Settings > About.

## For us, not for pasting

- **Countries at first release:** all except Russia, mainland China and France
  (decided 26 December 2026). Set this in App Store Connect (Pricing and
  Availability), Play Console (Countries / regions) and Partner Center
  (Markets). France is left out because Apple asks for a French encryption
  declaration there.
- **App Store privacy answers:** the app no longer sends crash reports, so it
  collects no crash data. Take "Crash Data" out of the App Privacy answers,
  and "Crash logs" out of Play's Data safety form, when this version ships.
- Say "Block video ads" and "Stronger video ad blocking" the same way in the app,
  the store page and these notes.
  The app's screens and the store page don't name YouTube; these notes do, so a
  reviewer isn't surprised by it.
- YouTube says ad blockers break its terms of service. A store may ask for that part to
  be removed. It can be turned off for everyone without an update: the `youtube`
  switch (MAINTENANCE.md, "Remote switches").
