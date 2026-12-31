# One Browser Privacy Policy

Effective 31 December 2026

One Browser is made by Ismail Ahmed. This policy covers the One Browser apps for iPhone, iPad, Mac, Android and Windows.

## The short version

One Browser does not collect any data about you. We have no accounts, no analytics, no advertising and no servers that your browsing goes through. Your browsing history, tabs, settings, server details and account passwords stay on your device.

The app sends us nothing. If it crashes, Apple, Google or Microsoft may show us where in the app's code it stopped, if you allowed that in your device's own settings (see "Crash reports" below).

## What stays on your device

- Open tabs, bookmarks, history, downloads, settings and the sites where you turned Shields off.
- Cookies, cache and site data from normal tabs, until you clear them. Private tabs keep nothing after you close them, except on older Android phones whose WebView can't keep tabs apart: there, private tabs keep no history but share cookies with normal tabs, and the app tells you so.
- Country profiles you add: server addresses, user names, passwords and keys. These are encrypted on the device (in the Keychain on iPhone, iPad and Mac, with a key held in the Android Keystore, or by Windows for your Windows account).
- Accounts you add for Webshare, NordVPN, Private Internet Access or a custom provider.

We can't see any of this, and it is never sent to us.

## Who the app connects to

One Browser only connects to the places you choose or that a feature needs:

- Websites you visit, and the search engine you pick (DuckDuckGo by default; you can change it in Settings).
- Your own proxy or server, when a tab uses a country profile. That server's owner can see the traffic it carries, as with any proxy or VPN.
- The account provider you add (for example Webshare, NordVPN or Private Internet Access), to fetch your server list using the details you entered.
- The Tor network, when you use Tor. If you use Tor's bridges, the app connects to the servers those bridges need, and may ask the Tor Project's bridge service (bridges.torproject.org) for current ones: directly when you choose or refresh bridges, and through Tor about once a day on iPhone, iPad, Mac and Android.
- The private DNS provider you pick (for example Quad9, Cloudflare, Mullvad, AdGuard or NextDNS), which then answers the app's DNS lookups.
- Cloudflare (www.cloudflare.com/cdn-cgi/trace), only when you test a connection or open "What sites see", to show which IP address and country websites see.
- ipinfo.io, get.geojs.io and Cloudflare (www.cloudflare.com/cdn-cgi/trace), when you choose a country for Tor: the app asks them which country the Tor exit it's about to use is in, so you get the country you chose. It asks through Tor, so they see the exit's address and not yours, and nothing about you or the page you're opening.
- GitHub (raw.githubusercontent.com), about once a day, to check for updated ad, tracker and phishing lists and feature switches. This is a plain download that sends nothing about you; like any website, GitHub sees the IP address it comes from.
- On iPhone, iPad and Mac, pages are drawn by Apple's WebKit, a part of the system. Its own check for fraudulent websites may contact Apple or the safe-browsing service Apple uses; Apple's privacy policy covers it.
- On Android, pages are drawn by Android System WebView, a part of Android that Google updates. Its Safe Browsing check may contact Google, and WebView may send Google usage and diagnostic data if you allowed that on your phone; Google's privacy policy covers both.
- On Windows, pages are drawn by Microsoft Edge WebView2, a part of Windows that Microsoft updates. Its Microsoft Defender SmartScreen check, on unless you turn off "Microsoft SmartScreen" in Settings, sends the addresses of sites you open and files you download to Microsoft to warn you about phishing and malware; Microsoft's privacy statement covers it. Windows may also send Microsoft its own diagnostic data under your Windows privacy settings.
- Another app, when a page wants to open one (for example a phone number, a map or an app store). In private tabs, and in tabs that use Tor or a proxy, One Browser asks first, because the other app connects without your private tab's protection.

These services have their own privacy policies. One Browser does not send them anything about you beyond what each connection needs.

## Crash reports

One Browser sends no crash reports itself. Your device may do so for every app, if you allowed that in its own settings:

- **iPhone, iPad and Mac:** Apple shares crash reports with app makers from people who turned that on in the privacy settings, and from everyone who tests an app with TestFlight.
- **Android:** Google shares crash reports with app makers from people who allowed usage and diagnostic data, for apps installed from Google Play. One Browser first takes web addresses, host names, IP addresses, email addresses and account names out of the error messages.
- **Windows:** Microsoft shares crash reports with app makers for apps from the Microsoft Store, as your diagnostic data setting allows.

These reports say where in the app's code it stopped, with the version of the app and the system and the model of the device. The system sends them, not One Browser, so they don't go through your country profile or Tor. We use them only to fix the app, and we can't tell from them who you are. You can change your choice in your device's settings. Apple's, Google's and Microsoft's own privacy policies cover how they handle the reports.

## Camera, microphone, location and Face ID

The app asks for camera, microphone or location access only when a website you are using asks for it, and passes it only to that website while you allow it. Face ID, fingerprint or Windows Hello unlock for private tabs is checked by your device; the app never sees your biometric data.

## Blocking and protection

Blocking, video ad blocking, phishing warnings, cookie pop-up rejection and fingerprint protection all run on your device. One Browser's own phishing check compares the site you open against a downloaded list on the device; it never sends the address anywhere. The safe-browsing checks built into the system's page engine are separate and are described above. The app does not report which sites you visit or what it blocked.

## Children

One Browser is not directed at children under 13 and collects no personal data from anyone.

## Changes

If this policy changes, we will update this page and the date at the top.

## Contact

Questions about privacy: ismailahmedmv@gmail.com
