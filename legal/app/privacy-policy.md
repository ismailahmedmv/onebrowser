# One Browser Privacy Policy

Effective 26 December 2026

One Browser is made by Ismail Ahmed. This policy covers the One Browser apps for iPhone, iPad, Mac, Android and Windows.

## The short version

One Browser does not collect any data about you. We have no accounts, no analytics, no advertising and no servers that your browsing goes through. Your browsing history, tabs, settings, server details and account passwords stay on your device.

The only thing the app can send us is a crash report, and only if you turn on "Send crash reports" in Settings. It is off unless you turn it on (test versions from Apple TestFlight start with it on). A crash report describes the app's code, not you.

## What stays on your device

- Open tabs, bookmarks, history, downloads, settings and the sites where you turned Shields off.
- Cookies, cache and site data from normal tabs, until you clear them. Private tabs keep nothing after you close them, except on older Android phones whose WebView can't keep tabs apart: there, private tabs keep no history but share cookies with normal tabs, and the app tells you so.
- Country profiles you add: server addresses, user names, passwords and keys. These are encrypted on the device (in the Keychain on iPhone, iPad and Mac, with a key held in the Android Keystore, or by Windows for your Windows account).
- Accounts you add for Webshare, NordVPN, Private Internet Access or a custom provider.

We can't see any of this, and it is never sent to us.

## Who the app connects to

One Browser only connects to the places you choose or that a feature needs:

- Websites you visit, and the search engine you pick (Google by default; you can change it in Settings).
- Your own proxy or server, when a tab uses a country profile. That server's owner can see the traffic it carries, as with any proxy or VPN.
- The account provider you add (for example Webshare, NordVPN or Private Internet Access), to fetch your server list using the details you entered.
- The Tor network, when you use Tor. If you use Tor's bridges, the app may ask the Tor Project's bridge service (bridges.torproject.org) for current ones, and connects to the servers those bridges need.
- The private DNS provider you pick (for example Quad9, Cloudflare, Mullvad, AdGuard or NextDNS), which then answers the app's DNS lookups.
- Cloudflare (www.cloudflare.com/cdn-cgi/trace), only when you test a connection or open "What sites see", to show which IP address and country websites see.
- GitHub (raw.githubusercontent.com), about once a day, to check for updated ad, tracker and phishing lists and feature switches. This is a plain download that sends nothing about you; like any website, GitHub sees the IP address it comes from.
- On iPhone, iPad and Mac, pages are drawn by Apple's WebKit, a part of the system. Its own check for fraudulent websites may contact Apple or the safe-browsing service Apple uses; Apple's privacy policy covers it.
- On Android, pages are drawn by Android System WebView, a part of Android that Google updates. Its Safe Browsing check may contact Google, and WebView may send Google usage and diagnostic data if you allowed that on your phone; Google's privacy policy covers both.
- On Windows, pages are drawn by Microsoft Edge WebView2, a part of Windows that Microsoft updates. Its Microsoft Defender SmartScreen check, on unless you turn off "Microsoft SmartScreen" in Settings, sends the addresses of sites you open and files you download to Microsoft to warn you about phishing and malware; Microsoft's privacy statement covers it. Windows may also send Microsoft its own diagnostic data under your Windows privacy settings.
- Sentry (sentry.io), only if you turn on crash reports (see below).

These services have their own privacy policies. One Browser does not send them anything about you beyond what each connection needs.

## Crash reports (optional)

If you turn on "Send crash reports" in Settings, and One Browser crashes or hits a serious error, the app sends a report to help us fix it. You can turn it off at any time; nothing is sent while it is off.

A crash report contains:

- Where in the app's code the problem happened (the stack trace) and the error message.
- The app version, the operating system and its version, the device model, its state at that moment (such as free memory and storage, battery level and screen size), and the language and time zone setting.

Before a report leaves your device, the app removes web addresses, host names, IP addresses, email addresses and account names from its text. A crash report never contains the sites you visit, page titles, what you type or search for, your bookmarks or history, your country profiles, servers, user names, passwords or keys, or any identifier for you or your device. Reports are not linked to you and are not used for tracking or advertising.

Reports go to Sentry (Functional Software, Inc., United States, sentry.io), a crash-reporting service that stores them for us and has its own privacy policy. On iPhone, iPad, Mac and Android they are sent directly, not through your country profile or Tor. On Windows they go through your default country profile. Sentry, like any server, sees the internet address the report comes from; we have set Sentry not to store IP addresses. Reports are deleted automatically after at most 90 days.

## Camera, microphone, location and Face ID

The app asks for camera, microphone or location access only when a website you are using asks for it, and passes it only to that website while you allow it. Face ID or fingerprint unlock for private tabs is checked by your device; the app never sees your biometric data.

## Blocking and protection

Blocking, video ad blocking, phishing warnings, cookie pop-up rejection and fingerprint protection all run on your device. (The Windows app blocks ads, trackers and video ads and warns about phishing; it doesn't have the other two.) One Browser's own phishing check compares the site you open against a downloaded list on the device; it never sends the address anywhere. The safe-browsing checks built into the system's page engine are separate and are described above. The app does not report which sites you visit or what it blocked.

## Children

One Browser is not directed at children under 13 and collects no personal data from anyone.

## Changes

If this policy changes, we will update this page and the date at the top.

## Contact

Questions about privacy: ismailahmedmv@gmail.com
