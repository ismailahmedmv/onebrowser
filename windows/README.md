# One Browser for Windows

WinUI 3 app on Microsoft Edge WebView2, C# (.NET 10 LTS). Windows 10 1809 or
later, x64 and Arm64. Free on the Microsoft Store.

## Build

On a Windows PC (the usual way), or on GitHub by hand (Actions > Windows
build > Run workflow; it never starts by itself, as Windows minutes cost
double):

```
pwsh tools/build_windows.ps1            # x64, with tests and the Store package
pwsh tools/build_windows.ps1 -Arch arm64 -SkipMsix
```

Outputs in `windows/out/`:
- `OneBrowser-win-x64.zip`: unzip and run `OneBrowser.exe`. Nothing to install
  (WebView2 is part of Windows 10 and 11).
- `msix/.../*.msixupload`: upload this in Partner Center. The Store app is
  "One Browser - Private & Fast" (Store ID 9MZQ218K8M7H, publisher DELEVANCE);
  its identity is already in `OneBrowser/Package.appxmanifest`. Its
  version is set by each release (MAINTENANCE.md, "A new version for testers").

Needs Go (the version in `netcore/go.mod`), the .NET 10 SDK, and Visual
Studio 2022 or newer with "Windows application development" for the MSIX.
The Mac can't build it.

## How it fits together

- `OneBrowser.Core/` has no Windows code and no packages, so its tests run
  anywhere (`dotnet test windows/OneBrowser.Core.Tests`). The filter engine
  is a line-for-line port of Android's `FilterEngine.kt` and reads the same
  `filters.txt` and `cosmetic.txt`.
- `OneBrowser/` is the Windows app.
- The network engine (`netcore/`) runs as a small helper,
  `netcore/cmd/onecore-host`, that the app talks to over stdin/stdout (JSON
  lines). No C compiler needed, and it quits when the app does.
- WebView2 takes a proxy per browser process and can't sign in to it, so
  tabs are grouped by sign-in name ("app", a country profile, or a tab group).
  Each name gets its own browser data folder and its own local port, where
  the helper adds the sign-in before passing requests to the engine. Private
  tabs use a throwaway InPrivate profile each.
- Tor: the Tor Project's `tor.exe` from the Tor Expert Bundle, run by the
  engine (`netcore/tor_process.go`, shared with the Mac app). The version and
  checksum are pinned in `tools/tor-windows.lock`.
- Block lists: bundled from `android/app/src/main/assets/`, then updated
  daily from the public onebrowser-lists repo (same files as Android), with the
  phishing list and remote switches. The manifest must be signed by a key in
  `lists/list-keys.txt` (copied into the app at build time) and be at least as
  new as the last one used; with no keys there, nothing is downloaded.
- Local ports: each asks for a password made fresh at every launch (realm
  "One Browser <random>"), so other programs on the PC can't use them; tabs
  answer the challenge in `BasicAuthenticationRequested`.
- Page scripts, copied in by the build script: `tools/pagescripts/video-ads.js`
  (every site) and `youtube.js` (youtube.com only) for "Block video ads",
  `cookie-banners.js` (cookie pop-ups), `fingerprint.js` (seed made fresh each
  launch) and Android's `reader.js` (Mozilla Readability) for reader view.
- Bookmarks, history (90 days, 5,000 visits) and the last session's tabs are
  in `library\` under the app's data folder (`OneBrowser.Core/Browsing/Library.cs`),
  never synced; private tabs don't reach them. Closed tabs are kept in memory.
- Find on page uses WebView2's find API with its own bar; the private-tab lock
  uses Windows Hello (`UserConsentVerifierInterop`).

## Once a year

1. Versions: nothing to do. `tools/release/release.py` raises them with every
   release, here and in the Store package (MAINTENANCE.md, "A new version for testers").
2. Update the pinned pieces, then build and run the tests on the Windows PC:
   - `Microsoft.WindowsAppSDK` in `OneBrowser/OneBrowser.csproj` and `MSTest`
     in the tests project (newest stable on nuget.org).
   - .NET: stay on an LTS. .NET 10 is supported until November 2028; move to
     .NET 12 (LTS, November 2027) during 2028 by changing the target
     frameworks and `global.json`.
   - Tor: newest Tor Browser version in `tools/tor-windows.lock` (empty the
     hash, run once, paste the printed hash). Also do this whenever the Tor
     Project announces a security release.
3. Test the zip on a Windows PC: canyoublockit.com, a country profile, a Tor
   tab (check.torproject.org), a private tab, a tab group.
4. Upload the `.msixupload` in Partner Center and submit.

WebView2 updates itself with Windows, so web security fixes need no release.

## Crash reports

The app sends none itself. Windows Error Reporting sends
real crashes and hangs to Microsoft when the PC's diagnostic data setting
allows it, and Partner Center > Health shows them for 30 days. The Store
upload carries the symbols (`.appxsym`, `AppxSymbolPackageEnabled`) so those
stacks show function names. Errors the app survives stay in the local
`errors.log`.

## Default browser

The package registers for `http`, `https`, `.htm` and `.html`, so Windows
lists One Browser under Settings > Apps > Default apps. Settings > Default
browser opens that page; Windows doesn't let an app make itself the default.
