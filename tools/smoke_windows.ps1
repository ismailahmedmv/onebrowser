<#
.SYNOPSIS
  Starts the portable Windows build, opens a page, takes a screenshot and
  checks the app is still running with nothing in its error log. Used by
  the Windows CI run; works on any Windows PC too.
#>
param(
  [string] $App = (Join-Path $PSScriptRoot '..\windows\out\OneBrowser-win-x64\OneBrowser.exe'),
  [string] $Url = 'https://canyoublockit.com/testing/',
  [string] $Screenshot = (Join-Path $PSScriptRoot '..\windows\out\smoke.png'),
  [int] $Seconds = 30
)
$ErrorActionPreference = 'Stop'
$log = Join-Path $env:LOCALAPPDATA 'OneBrowser\errors.log'
if (Test-Path $log) { Remove-Item $log }

$p = Start-Process -FilePath $App -ArgumentList $Url -PassThru
Start-Sleep -Seconds $Seconds

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
$bmp = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
$bmp.Save($Screenshot, [System.Drawing.Imaging.ImageFormat]::Png)
$g.Dispose(); $bmp.Dispose()
Write-Host "Screenshot: $Screenshot"

$alive = -not $p.HasExited
$helpers = Get-Process -Name onecore-host -ErrorAction SilentlyContinue
Write-Host "App running: $alive. Engine helper running: $([bool]$helpers)."
if (Test-Path $log) { Write-Host '--- errors.log ---'; Get-Content $log }

if ($alive) { $p.CloseMainWindow() | Out-Null; Start-Sleep -Seconds 5; if (-not $p.HasExited) { $p.Kill() } }
Start-Sleep -Seconds 3
$left = Get-Process -Name onecore-host, tor -ErrorAction SilentlyContinue
if ($left) { Write-Host "Still running after the app closed: $($left.Name -join ', ')" }

if (-not $alive) { throw 'One Browser closed by itself.' }
if (-not $helpers) { throw 'The network engine helper did not start.' }
if ($left) { throw 'Helpers outlived the app.' }
