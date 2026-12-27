<#
.SYNOPSIS
  Tests country profiles, Tor and private DNS in the real Windows app, against
  test servers on this PC (netcore/lab_test.go).

.DESCRIPTION
  Writes the app's saved profiles and choices, opens pages from the command
  line, and reads from the servers how each page came. GitHub runs this
  (.github/workflows/tunnels.yml) after tools/build_windows.ps1. It changes
  the PC's DNS and trusted certificates, so it refuses to run anywhere else.
  Its screens aren't tested here: TunnelUiTest.kt and TunnelUITests.swift do
  that for the phones.
#>
$ErrorActionPreference = 'Stop'
if (-not $env:GITHUB_ACTIONS) { throw "This changes the PC's DNS and trust settings: only for GitHub's machines." }
$Root = Resolve-Path (Join-Path $PSScriptRoot '../..')
$App = Join-Path $Root 'windows/out/OneBrowser-win-x64/OneBrowser.exe'
$Data = Join-Path $env:LOCALAPPDATA 'OneBrowser'
$Lab = 'https://control.lab.test:8900'
$script:wrong = 0
Add-Type -AssemblyName System.Security

# The test servers ------------------------------------------------------------
$route = Get-NetRoute -DestinationPrefix '0.0.0.0/0' | Sort-Object RouteMetric | Select-Object -First 1
$address = (Get-NetIPAddress -InterfaceIndex $route.InterfaceIndex -AddressFamily IPv4)[0].IPAddress
$upstream = (Get-DnsClientServerAddress -InterfaceIndex $route.InterfaceIndex -AddressFamily IPv4).ServerAddresses[0]
Write-Host "This PC is $address, DNS $upstream"
Get-Service W3SVC -ErrorAction SilentlyContinue | Stop-Service -Force
$labDir = Join-Path $env:RUNNER_TEMP 'lab'
New-Item -ItemType Directory -Force $labDir | Out-Null
Push-Location (Join-Path $Root 'netcore')
go test -c -o "$labDir/lab.exe" .
if ($LASTEXITCODE) { throw 'The test servers did not build' }
$env:LAB_DIR = $labDir; $env:LAB_HOST = $address; $env:LAB_DNS = '127.0.0.1:53'; $env:LAB_UPSTREAM_DNS = "${upstream}:53"
$servers = Start-Process "$labDir/lab.exe" -ArgumentList '-test.run', 'TestLab$', '-test.timeout', '0' -PassThru -NoNewWindow `
  -RedirectStandardOutput "$labDir/lab.log" -RedirectStandardError "$labDir/lab.err"
Pop-Location
for ($i = 0; $i -lt 60 -and -not (Test-Path "$labDir/ready") -and -not $servers.HasExited; $i++) { Start-Sleep 1 }
if (-not (Test-Path "$labDir/ready")) { Get-Content "$labDir/lab.log", "$labDir/lab.err"; throw 'The test servers did not start' }
certutil -addstore Root "$labDir/ca.pem" | Out-Null
Set-DnsClientServerAddress -InterfaceIndex $route.InterfaceIndex -ServerAddresses 127.0.0.1
Clear-DnsClientCache
$exits = Invoke-RestMethod "$Lab/exits"
Write-Host "The test servers answer: $($exits.Count) kinds"

function Events([int] $After = 0) { @(Invoke-RestMethod "$Lab/events?after=$After" | ForEach-Object { $_ }) }
function Now { (Events).Count }
function Check([bool] $Ok, [string] $What) {
  Write-Host "$(if ($Ok) { 'OK    ' } else { 'WRONG ' })$What"
  if (-not $Ok) { $script:wrong++ }
}
function Wait-For([int] $Seconds, [scriptblock] $Ok) {
  $end = (Get-Date).AddSeconds($Seconds)
  while ((Get-Date) -lt $end) { if (& $Ok) { return $true }; Start-Sleep -Milliseconds 500 }
  return $false
}

# The app ----------------------------------------------------------------------
function Stop-App {
  $p = Get-Process OneBrowser -ErrorAction SilentlyContinue
  if ($p) {
    $p.CloseMainWindow() | Out-Null
    if (-not $p.WaitForExit(8000)) { $p.Kill() }
    Start-Sleep 2
  }
}
# Saves servers and choices as the app does (NetworkStore.cs, DpapiSealer.cs).
function Set-Network([string[]] $Names, [hashtable] $Prefs) {
  Stop-App
  $folder = Join-Path $Data 'network'
  New-Item -ItemType Directory -Force $folder | Out-Null
  Remove-Item -Force -ErrorAction SilentlyContinue (Join-Path $Data 'library/session.json')
  $list = @($exits | Where-Object { $Names -contains $_.name } | ForEach-Object { $_.profile })
  $json = ConvertTo-Json -InputObject $list -Depth 8 -Compress
  $sealed = [System.Security.Cryptography.ProtectedData]::Protect([Text.Encoding]::UTF8.GetBytes($json),
    [Text.Encoding]::UTF8.GetBytes('One Browser country profiles'), 'CurrentUser')
  [IO.File]::WriteAllBytes((Join-Path $folder 'profiles.sealed'), $sealed)
  ConvertTo-Json $Prefs -Depth 5 | Set-Content (Join-Path $folder 'network.json')
}
function Open([string] $Url) { Start-Process $App -ArgumentList $Url }
function Visit([string] $Through, [string] $Name, [string] $What) {
  $start = Now
  Open "https://$Name/"
  Wait-For 40 { Events $start | Where-Object { $_.kind -eq 'http' -and $_.host -eq $Name } } | Out-Null
  $seen = Events $start | Where-Object { $_.kind -eq 'http' -and $_.host -eq $Name } | Select-Object -First 1
  Check ($seen.exit -eq $Through) "${What}: the site is visited through $Through$(if ($seen.exit -ne $Through) { ", not '$($seen.exit)'" })"
  if ($Through -ne 'direct') { Only-Through $Through $start $Name $What }
}
function Only-Through([string] $Through, [int] $After, [string] $Mark, [string] $What) {
  $seen = Events $After
  $around = @($seen | Where-Object { "$($_.host)".Contains($Mark) -and $_.exit -ne $Through -and $_.kind -ne 'doh' } |
    ForEach-Object { "`n        $($_.kind) $($_.exit) $($_.host) $($_.note)" } | Sort-Object -Unique)
  Check ($around.Count -eq 0) "${What}: nothing goes around the profile$around"
  $udp = @($seen | Where-Object { $_.kind -eq 'udp' } | ForEach-Object { $_.host })
  Check ($udp.Count -eq 0) "${What}: no WebRTC or QUIC packets $udp"
}
function Probe([string] $Id, [string] $Through) {
  $start = Now
  Open "https://probe-$Id.lab.test/probe?id=$Id"
  $done = Wait-For 60 { Events $start | Where-Object { $_.note -eq 'finished' } }
  Check $done "The page with every kind of request ran through $Through"
  Start-Sleep 8
  $arrived = Events $start | Where-Object { $_.kind -eq 'http' -and $_.exit -eq $Through -and "$($_.host)".Contains("-$Id.") } | ForEach-Object { $_.host.Split('-')[0] } | Sort-Object -Unique
  Write-Host "Arrived through ${Through}: $arrived"
  $start
}

# Tests ------------------------------------------------------------------------
try {
  Write-Host '--- Every kind of server'
  foreach ($x in $exits) {
    Set-Network @($x.name) @{ defaultProfileId = $x.name }
    Visit $x.name "shop-$($x.name).lab.test" $x.name
  }

  Write-Host '--- Site rules'
  Set-Network @('lab-socks5', 'lab-tcp-reality') @{ defaultProfileId = 'lab-socks5'; rules = @(@{ site = 'ruled.lab.test'; profileId = 'lab-tcp-reality' }) }
  Visit 'lab-tcp-reality' 'ruled.lab.test' 'A site with its own profile'
  Visit 'lab-socks5' 'unruled.lab.test' 'Another site'

  Write-Host '--- Leaks'
  Set-Network @() @{}
  $open = Probe 'open' 'direct'
  Check ([bool](Events $open | Where-Object { $_.kind -eq 'dns' -and $_.host -eq 'fetch-open.lab.test' })) 'Without a profile, the lab sees DNS questions'
  foreach ($name in 'lab-socks5', 'lab-tcp-reality') {
    $id = $name.Substring(4).Replace('-', '')
    Set-Network @($name) @{ defaultProfileId = $name }
    $start = Probe $id $name
    Only-Through $name $start "-$id.lab.test" "Every kind of request with $name"
  }

  Write-Host '--- The server stops'
  foreach ($name in 'lab-socks5', 'lab-ws-tls', 'lab-https') {
    $id = 'stop' + $name.Substring(4).Replace('-', '')
    Set-Network @($name) @{ defaultProfileId = $name }
    Visit $name "before-$id.lab.test" $name
    Invoke-RestMethod "$Lab/stop?exit=$name" | Out-Null
    $start = Now
    Open "https://off-$id.lab.test/"
    Open "https://probe-$id.lab.test/probe?id=$id"
    Start-Sleep 25
    $reached = @(Events $start | Where-Object { "$($_.host)".Contains("-$id.") })
    Check ($reached.Count -eq 0) "$name is off: nothing reaches the site $($reached | ForEach-Object { "$($_.kind) $($_.exit) $($_.host)" })"
    Invoke-RestMethod "$Lab/start?exit=$name" | Out-Null
    Visit $name "on-$id.lab.test" "$name is on again"
  }

  Write-Host '--- Private DNS'
  Set-Network @() @{ dnsMode = 'Custom'; dnsCustomUrl = 'https://dns.lab.test/dns-query' }
  $start = Now
  Open 'https://owndns.lab.test/'
  Wait-For 40 { Events $start | Where-Object { $_.kind -eq 'http' -and $_.host -eq 'owndns.lab.test' } } | Out-Null
  $kinds = @(Events $start | Where-Object { $_.host -eq 'owndns.lab.test' } | ForEach-Object { $_.kind } | Sort-Object -Unique)
  Check ($kinds -contains 'http' -and $kinds -contains 'doh' -and $kinds -notcontains 'dns') "Private DNS: only that server is asked ($kinds)"

  # The real Tor network, lightly: a few small pages.
  Write-Host '--- Tor'
  # What a page shows, read through WebView2's debugging port.
  $env:WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS = '--remote-debugging-port=9222'
  function Pages { try { @(Invoke-RestMethod 'http://127.0.0.1:9222/json/list' -TimeoutSec 5 -NoProxy | ForEach-Object { $_ }) } catch { @() } }
  function Page-Text([string] $Word) {
    foreach ($page in Pages | Where-Object { $_.type -eq 'page' }) {
      $socket = [Net.WebSockets.ClientWebSocket]::new()
      try {
        $socket.ConnectAsync($page.webSocketDebuggerUrl, [Threading.CancellationToken]::None).Wait(5000) | Out-Null
        $ask = [Text.Encoding]::UTF8.GetBytes('{"id":1,"method":"Runtime.evaluate","params":{"expression":"document.body.innerText","returnByValue":true}}')
        $socket.SendAsync([ArraySegment[byte]]::new($ask), 'Text', $true, [Threading.CancellationToken]::None).Wait(5000) | Out-Null
        $buffer = [byte[]]::new(65536)
        $got = $socket.ReceiveAsync([ArraySegment[byte]]::new($buffer), [Threading.CancellationToken]::None)
        if (-not $got.Wait(5000)) { continue }
        $text = ([Text.Encoding]::UTF8.GetString($buffer, 0, $got.Result.Count) | ConvertFrom-Json).result.result.value
        if ("$text".Contains($Word)) { return [string]$text }
      } catch { } finally { $socket.Dispose() }
    }
    return ''
  }
  function Country-Of([string] $Ip) {
    try { [regex]::Match((Invoke-WebRequest "https://stat.ripe.net/data/maxmind-geo-lite/data.json?resource=$Ip" -TimeoutSec 30).Content, '"country": *"([A-Z]{2})"').Groups[1].Value } catch { "$_" }
  }
  foreach ($code in 'DE', 'NL') {
    $start = Now
    Set-Network @() @{ torEnabled = $true; torExitCountry = $code; defaultProfileId = 'tor' }
    Open 'https://check.torproject.org/api/ip'
    $script:text = ''
    # Pages opened before Tor is connected fail, so ask again now and then.
    for ($i = 0; $i -lt 8 -and -not $script:text; $i++) {
      Wait-For 25 { $script:text = Page-Text 'IsTor'; $script:text } | Out-Null
      if (-not $script:text) { Open 'https://check.torproject.org/api/ip' }
    }
    if (-not $script:text) { Write-Host "      Open pages: $((Pages | ForEach-Object { "$($_.url) '$($_.title)'" }) -join ' | ')" }
    Check ($script:text -match '"IsTor":\s*true') "Exit country ${code}: the Tor Project says this is Tor ($script:text)"
    $script:text = ''
    Open 'https://api.country.is/'
    Wait-For 60 { $script:text = Page-Text 'country'; $script:text } | Out-Null
    $ip = [regex]::Match($script:text, '"ip":\s*"([^"]+)"').Groups[1].Value
    # That site says T1 for every Tor address, so RIPE is asked where it is.
    $country = Country-Of $ip
    Check ($country -eq $code) "Exit country ${code}: a site sees $ip in $country"
    $asked = @(Events $start | Where-Object { $_.kind -eq 'dns' -and ($_.host -like '*torproject*' -or $_.host -like '*country.is*') })
    Check ($asked.Count -eq 0) "The network's DNS isn't asked for sites opened with Tor $($asked | ForEach-Object { $_.host })"
  }
} finally {
  Stop-App
  $log = Join-Path $Data 'errors.log'
  if (Test-Path $log) { Write-Host '--- errors.log'; Get-Content $log | Select-Object -First 60 }
  Set-DnsClientServerAddress -InterfaceIndex $route.InterfaceIndex -ResetServerAddresses
  $servers.Kill()
}
if ($script:wrong) { throw "$script:wrong check(s) went wrong." }
Write-Host 'All checks passed.'
