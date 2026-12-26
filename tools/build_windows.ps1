<#
.SYNOPSIS
  Builds One Browser for Windows in one go. Runs on Windows (a PC or the
  GitHub Actions windows-latest runner); the Mac can't build it.

.DESCRIPTION
  1. Builds the network engine helper (netcore/cmd/onecore-host) with Go.
  2. Downloads the Tor Expert Bundle pinned in tools/tor-windows.lock and
     checks its SHA-256.
  3. Copies the filter lists (shared with Android) and the legal texts.
  4. Runs the core tests against the real engine helper.
  5. Makes a folder you can run without installing (out\OneBrowser-win-<arch>.zip)
     and, unless -SkipMsix, the Microsoft Store package (out\msix\*.msixupload).

  Needs: Go (version from netcore/go.mod), .NET SDK 10, and for the MSIX
  Visual Studio 2022 or newer with "Windows application development".

.EXAMPLE
  pwsh tools/build_windows.ps1
  pwsh tools/build_windows.ps1 -Arch arm64 -SkipMsix
  pwsh tools/build_windows.ps1 -IdentityName 12345OneBrowser.OneBrowser -Publisher "CN=ABCD-1234"
#>
param(
  [ValidateSet('x64', 'arm64')] [string] $Arch = 'x64',
  [switch] $SkipMsix,
  [switch] $SkipTests,
  # From Partner Center > the app > Product identity, once the name is reserved.
  [string] $IdentityName = '',
  [string] $Publisher = '',
  [string] $Version = ''
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$Root = Resolve-Path (Join-Path $PSScriptRoot '..')
$Win = Join-Path $Root 'windows'
$Out = Join-Path $Win 'out'
$Payload = Join-Path $Out 'payload'
$Cache = Join-Path $Out 'cache'
New-Item -ItemType Directory -Force -Path $Out, $Cache | Out-Null
if (Test-Path $Payload) { Remove-Item -Recurse -Force $Payload }
New-Item -ItemType Directory -Force -Path "$Payload/Engine", "$Payload/Tor", "$Payload/Lists", "$Payload/Legal", "$Payload/PageScripts" | Out-Null

function Step($text) { Write-Host "`n== $text" -ForegroundColor Cyan }

# 1. Network engine helper ---------------------------------------------------
Step 'Network engine'
Push-Location (Join-Path $Root 'netcore')
try {
  $env:CGO_ENABLED = '0'
  $env:GOOS = 'windows'
  $env:GOARCH = if ($Arch -eq 'x64') { 'amd64' } else { 'arm64' }
  go build -trimpath -ldflags '-s -w' -o "$Payload/Engine/onecore-host.exe" ./cmd/onecore-host
  if ($LASTEXITCODE) { throw 'go build failed' }
  # A copy for this machine, for the tests.
  Remove-Item Env:GOARCH
  go build -trimpath -o "$Out/onecore-host-test.exe" ./cmd/onecore-host
  if ($LASTEXITCODE) { throw 'go build (test copy) failed' }
  if (-not $SkipTests) {
    go test ./cmd/...
    if ($LASTEXITCODE) { throw 'engine helper tests failed' }
  }
} finally {
  Remove-Item Env:GOOS, Env:GOARCH, Env:CGO_ENABLED -ErrorAction SilentlyContinue
  Pop-Location
}

# 2. Tor ---------------------------------------------------------------------
Step 'Tor'
$lock = @{}
Get-Content (Join-Path $PSScriptRoot 'tor-windows.lock') | Where-Object { $_ -match '^\s*(\w+)\s*=\s*(\S*)' } | ForEach-Object {
  $null = $_ -match '^\s*(\w+)\s*=\s*(\S*)'; $lock[$Matches[1]] = $Matches[2]
}
$torVersion = $lock['version']
# The Tor Project builds tor for Windows x64 only; Windows on Arm runs it under emulation.
$torFile = "tor-expert-bundle-windows-x86_64-$torVersion.tar.gz"
$torPath = Join-Path $Cache $torFile
$urls = @(
  "https://archive.torproject.org/tor-package-archive/torbrowser/$torVersion/$torFile",
  "https://dist.torproject.org/torbrowser/$torVersion/$torFile"
)
if (-not (Test-Path $torPath)) {
  foreach ($u in $urls) {
    try { Invoke-WebRequest -Uri $u -OutFile $torPath -UseBasicParsing; break } catch { Write-Host "  $u failed: $($_.Exception.Message)" }
  }
  if (-not (Test-Path $torPath)) { throw "Couldn't download $torFile" }
}
$hash = (Get-FileHash -Algorithm SHA256 $torPath).Hash.ToLowerInvariant()
if ($lock['sha256']) {
  if ($hash -ne $lock['sha256'].ToLowerInvariant()) {
    Remove-Item $torPath
    throw "Tor download doesn't match tools/tor-windows.lock (got $hash)."
  }
} else {
  # First build of a new version: check against the Tor Project's signed-build list, then pin it.
  $sums = (Invoke-WebRequest -Uri "https://archive.torproject.org/tor-package-archive/torbrowser/$torVersion/sha256sums-signed-build.txt" -UseBasicParsing).Content
  if ($sums -notmatch "$hash\s+$([regex]::Escape($torFile))") { throw "Tor download isn't in the Tor Project's sha256sums ($hash)." }
  Write-Host "  Tor $torVersion matches the Tor Project's list. Pin it: sha256=$hash in tools/tor-windows.lock" -ForegroundColor Yellow
}
$torTmp = Join-Path $Out 'tor-unpacked'
if (Test-Path $torTmp) { Remove-Item -Recurse -Force $torTmp }
New-Item -ItemType Directory -Force -Path $torTmp | Out-Null
tar -xzf $torPath -C $torTmp
if ($LASTEXITCODE) { throw 'Unpacking Tor failed' }
Copy-Item -Recurse -Force "$torTmp/tor/*" "$Payload/Tor/"
New-Item -ItemType Directory -Force -Path "$Payload/Tor/data" | Out-Null
Copy-Item -Force "$torTmp/data/geoip", "$torTmp/data/geoip6" "$Payload/Tor/data/"
# The engine runs the bridge transports itself; only the bridge list is needed from here.
Get-ChildItem "$Payload/Tor/pluggable_transports" -Filter *.exe -ErrorAction SilentlyContinue | Remove-Item -Force
Remove-Item -Recurse -Force $torTmp
if (-not (Test-Path "$Payload/Tor/tor.exe")) { throw 'tor.exe is missing from the bundle' }

# 3. Filter lists and legal texts ---------------------------------------------
Step 'Filter lists and legal texts'
$assets = Join-Path $Root 'android/app/src/main/assets'
foreach ($f in 'filters.txt', 'cosmetic.txt', 'blocklist-domains.txt') {
  if (Test-Path "$assets/$f") { Copy-Item "$assets/$f" "$Payload/Lists/" }
}
if (-not (Test-Path "$Payload/Lists/filters.txt")) {
  Write-Warning 'filters.txt is missing (it comes with the stronger-blocking branch); only the starter domain list is bundled.'
}
Copy-Item (Join-Path $Root 'legal/app/licenses.json'), (Join-Path $Root 'legal/app/privacy-policy.md') "$Payload/Legal/"
# "Block video ads" page scripts, shared with the other apps (tools/pagescripts).
Copy-Item (Join-Path $Root 'tools/pagescripts/video-ads.js'), (Join-Path $Root 'tools/pagescripts/youtube.js'), (Join-Path $Root 'tools/pagescripts/cookie-banners.js'), (Join-Path $Root 'tools/pagescripts/fingerprint.js'), (Join-Path $Root 'android/app/src/main/assets/reader.js') "$Payload/PageScripts/"

# 4. Tests ---------------------------------------------------------------------
if (-not $SkipTests) {
  Step 'Core tests'
  $env:ONECORE_HOST = "$Out/onecore-host-test.exe"
  $env:ONEBROWSER_LISTS = "$Payload/Lists"
  dotnet test (Join-Path $Win 'OneBrowser.Core.Tests') -c Release
  if ($LASTEXITCODE) { throw 'core tests failed' }
}

# 5. App -----------------------------------------------------------------------
$manifest = Join-Path $Win 'OneBrowser/Package.appxmanifest'
$manifestBackup = "$manifest.orig"
Copy-Item $manifest $manifestBackup -Force
try {
  if ($IdentityName -or $Publisher -or $Version) {
    [xml]$xml = Get-Content $manifest
    if ($IdentityName) { $xml.Package.Identity.Name = $IdentityName }
    if ($Publisher) { $xml.Package.Identity.Publisher = $Publisher }
    if ($Version) { $xml.Package.Identity.Version = $Version }
    $xml.Save($manifest)
  }

  Step "Portable build (win-$Arch)"
  $portable = Join-Path $Out "OneBrowser-win-$Arch"
  if (Test-Path $portable) { Remove-Item -Recurse -Force $portable }
  dotnet publish (Join-Path $Win 'OneBrowser/OneBrowser.csproj') -c Release -r "win-$Arch" -p:Platform=$Arch `
    -p:WindowsPackageType=None -p:WindowsAppSDKSelfContained=true -p:SelfContained=true -o $portable
  if ($LASTEXITCODE) { throw 'dotnet publish failed' }
  $zip = "$portable.zip"
  if (Test-Path $zip) { Remove-Item $zip }
  Compress-Archive -Path "$portable/*" -DestinationPath $zip
  Write-Host "  $zip"

  if (-not $SkipMsix) {
    Step "Microsoft Store package ($Arch)"
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    $msbuild = & $vswhere -latest -requires Microsoft.Component.MSBuild -find 'MSBuild\**\Bin\MSBuild.exe' | Select-Object -First 1
    if (-not $msbuild) { throw 'MSBuild from Visual Studio is needed for the MSIX (or use -SkipMsix).' }
    & $msbuild (Join-Path $Win 'OneBrowser/OneBrowser.csproj') /restore /m /v:minimal `
      /p:Configuration=Release /p:Platform=$Arch /p:RuntimeIdentifier=win-$Arch `
      /p:GenerateAppxPackageOnBuild=true /p:UapAppxPackageBuildMode=StoreUpload /p:AppxPackageSigningEnabled=false `
      /p:SelfContained=true
    if ($LASTEXITCODE) { throw 'MSIX build failed' }
    Get-ChildItem -Recurse (Join-Path $Out 'msix') -Include *.msixupload, *.msix | ForEach-Object { Write-Host "  $($_.FullName)" }
  }
} finally {
  Move-Item -Force $manifestBackup $manifest
}
Step 'Done'
