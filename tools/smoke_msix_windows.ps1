<#
.SYNOPSIS
  Installs the Microsoft Store package the build made, starts it the way the
  Start menu does, and checks it keeps running with its engine helper and
  nothing in its error log. Then removes it again.

  The Store signs the real package. To install it here, the script signs a
  copy with a throwaway certificate made for this run (same publisher name as
  the Store identity), trusts that certificate on this PC only for the test,
  and deletes both afterwards. The signed copy is never uploaded.

  Used by the Windows CI run (needs an administrator shell). It refuses to
  run elsewhere unless started with -Force, and never on a PC where One
  Browser is already installed: it trusts a certificate while it runs.
#>
param(
  [string] $MsixFolder = (Join-Path $PSScriptRoot '..\windows\out\msix'),
  [string] $Screenshot = (Join-Path $PSScriptRoot '..\windows\out\smoke-msix.png'),
  [string] $Arch = 'x64',
  [int] $Seconds = 30,
  [switch] $Force
)
$ErrorActionPreference = 'Stop'
$work = Join-Path ([IO.Path]::GetTempPath()) ("onebrowser-msix-" + [Guid]::NewGuid().ToString('n'))
New-Item -ItemType Directory $work | Out-Null
if (-not $env:CI -and -not $Force) { throw 'This test installs and removes One Browser and trusts a temporary certificate. It runs on CI; on your own PC, add -Force.' }
$started = Get-Date

# The .msix itself: next to the upload, or inside the .msixupload (a zip).
$msix = Get-ChildItem -Recurse $MsixFolder -Filter *.msix | Where-Object { $_.Name -like "*_$Arch*" } | Select-Object -First 1
if (-not $msix) {
  $upload = Get-ChildItem -Recurse $MsixFolder -Filter *.msixupload | Select-Object -First 1
  if (-not $upload) { throw "No .msix or .msixupload in $MsixFolder" }
  Copy-Item $upload.FullName (Join-Path $work 'upload.zip')
  Expand-Archive (Join-Path $work 'upload.zip') (Join-Path $work 'upload')
  $msix = Get-ChildItem -Recurse (Join-Path $work 'upload') -Filter *.msix | Select-Object -First 1
  if (-not $msix) { throw 'The .msixupload has no .msix inside.' }
}
$package = Join-Path $work 'OneBrowser-test.msix'
Copy-Item $msix.FullName $package
Write-Host "Package: $($msix.FullName)"

# Its publisher name, from the manifest inside.
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [IO.Compression.ZipFile]::OpenRead($package)
try {
  $reader = New-Object IO.StreamReader ($zip.GetEntry('AppxManifest.xml').Open())
  [xml] $manifest = $reader.ReadToEnd()
  $reader.Dispose()
} finally { $zip.Dispose() }
$publisher = $manifest.Package.Identity.Publisher
$name = $manifest.Package.Identity.Name
$deps = @($manifest.Package.Dependencies.PackageDependency | ForEach-Object { $_.Name })
Write-Host "Identity: $name, publisher $publisher. Needs: $($deps -join ', ')"
if (Get-AppxPackage -Name $name) {
  Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
  throw "One Browser ($name) is already installed here; this test would remove it. Use a PC without it."
}

$cert = $null
$trusted = $null
$installed = $false
try {
  # Throwaway code-signing certificate with the Store publisher's name.
  $cert = New-SelfSignedCertificate -Type Custom -Subject $publisher -KeyUsage DigitalSignature `
    -FriendlyName 'One Browser package test (temporary)' -CertStoreLocation 'Cert:\CurrentUser\My' `
    -TextExtension @('2.5.29.37={text}1.3.6.1.5.5.7.3.3', '2.5.29.19={text}') -NotAfter (Get-Date).AddDays(1)
  $cer = Join-Path $work 'test.cer'
  Export-Certificate -Cert $cert -FilePath $cer | Out-Null
  $trusted = Import-Certificate -FilePath $cer -CertStoreLocation 'Cert:\LocalMachine\TrustedPeople'

  $kits = "${env:ProgramFiles(x86)}\Windows Kits\10\bin"
  $signtool = Get-ChildItem -Recurse $kits -Filter signtool.exe | Where-Object { $_.FullName -match '\\x64\\' } |
    Sort-Object FullName -Descending | Select-Object -First 1
  if (-not $signtool) { throw 'signtool.exe not found (Windows SDK).' }
  & $signtool.FullName sign /fd SHA256 /sha1 $cert.Thumbprint $package
  if ($LASTEXITCODE) { throw 'Signing the test copy failed.' }

  # The Store installs the Windows App SDK runtime by itself; here it comes
  # from the NuGet package the build used.
  $dependencyPaths = @()
  foreach ($dep in $deps) {
    $found = Get-ChildItem -Recurse (Join-Path $env:USERPROFILE '.nuget\packages') -Filter "$dep*.msix" -ErrorAction SilentlyContinue |
      Where-Object { $_.FullName -match "\\win10-$Arch\\" -and $_.BaseName -eq $dep } | Select-Object -First 1
    if (-not $found) {
      $found = Get-ChildItem -Recurse (Join-Path $env:USERPROFILE '.nuget\packages') -Filter '*.msix' -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -match "\\win10-$Arch\\" -and $_.BaseName -like "$dep*" } | Select-Object -First 1
    }
    if ($found) { $dependencyPaths += $found.FullName; Write-Host "Dependency: $($found.FullName)" }
    elseif (Get-AppxPackage -Name $dep) { Write-Host "Dependency already installed: $dep" }
    else { Write-Host "Dependency not found locally: $dep (installing may fail)" }
  }
  if ($dependencyPaths) { Add-AppxPackage -Path $package -DependencyPath $dependencyPaths -ForceApplicationShutdown }
  else { Add-AppxPackage -Path $package -ForceApplicationShutdown }
  $installed = $true
  $pkg = Get-AppxPackage -Name $name
  Write-Host "Installed: $($pkg.PackageFullName)"

  # Start it as the Start menu does.
  Start-Process "shell:AppsFolder\$($pkg.PackageFamilyName)!App"
  Start-Sleep -Seconds $Seconds

  Add-Type -AssemblyName System.Windows.Forms, System.Drawing
  $bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $bmp = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
  $bmp.Save($Screenshot, [System.Drawing.Imaging.ImageFormat]::Png)
  $g.Dispose(); $bmp.Dispose()
  Write-Host "Screenshot: $Screenshot"

  # Only this package's own processes: never another copy, or Tor Browser's tor.
  $ours = { Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith($pkg.InstallLocation, [StringComparison]::OrdinalIgnoreCase) } }
  $app = & $ours | Where-Object { $_.Name -eq 'OneBrowser' }
  $helper = & $ours | Where-Object { $_.Name -eq 'onecore-host' }
  Write-Host "Installed app running: $([bool]$app). Engine helper running: $([bool]$helper)."
  # Errors written since this test started (an older log of a portable copy is left alone).
  $logs = @(
    (Join-Path $env:LOCALAPPDATA "Packages\$($pkg.PackageFamilyName)\LocalCache\Local\OneBrowser\errors.log"),
    (Join-Path $env:LOCALAPPDATA 'OneBrowser\errors.log')
  ) | Where-Object { (Test-Path $_) -and (Get-Item $_).LastWriteTime -ge $started }
  foreach ($l in $logs) { Write-Host "--- $l ---"; Get-Content $l }

  if ($app) { $app | ForEach-Object { $_.CloseMainWindow() | Out-Null }; Start-Sleep -Seconds 5 }
  & $ours | Stop-Process -Force -ErrorAction SilentlyContinue

  if (-not $app) { throw 'The installed package did not keep running.' }
  if (-not $helper) { throw 'The installed package did not start its engine helper.' }
  if ($logs) { throw 'The installed package wrote errors.' }
  Write-Host 'Installed package: OK'
} finally {
  if ($installed) { Get-AppxPackage -Name $name | Remove-AppxPackage -ErrorAction SilentlyContinue }
  if ($trusted) { Remove-Item "Cert:\LocalMachine\TrustedPeople\$($trusted.Thumbprint)" -ErrorAction SilentlyContinue }
  if ($cert) { Remove-Item "Cert:\CurrentUser\My\$($cert.Thumbprint)" -ErrorAction SilentlyContinue }
  Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}
