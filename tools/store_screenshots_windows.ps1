<#
.SYNOPSIS
  Takes Microsoft Store screenshots (1920x1080 PNG) of the portable Windows
  build. Used by the Windows CI run when started with "screenshots"; works on
  any Windows PC with a 1920x1080 (or larger) screen too.
#>
param(
  [string] $App = (Join-Path $PSScriptRoot '..\windows\out\OneBrowser-win-x64\OneBrowser.exe'),
  [string] $OutDir = (Join-Path $PSScriptRoot '..\windows\out\store-screenshots'),
  [int] $Seconds = 25
)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force $OutDir | Out-Null

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class Win {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  public struct DEVMODE {
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
    public short dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra;
    public int dmFields, dmPositionX, dmPositionY, dmDisplayOrientation, dmDisplayFixedOutput;
    public short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
    public short dmLogPixels;
    public int dmBitsPerPel, dmPelsWidth, dmPelsHeight, dmDisplayFlags, dmDisplayFrequency;
    public int dmICMMethod, dmICMIntent, dmMediaType, dmDitherType, dmReserved1, dmReserved2, dmPanningWidth, dmPanningHeight;
  }
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern bool EnumDisplaySettings(string d, int mode, ref DEVMODE dm);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int ChangeDisplaySettings(ref DEVMODE dm, int flags);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  public static int SetResolution(int w, int h) {
    var dm = new DEVMODE(); dm.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
    if (!EnumDisplaySettings(null, -1, ref dm)) return -100;
    dm.dmPelsWidth = w; dm.dmPelsHeight = h; dm.dmFields = 0x80000 | 0x100000;
    return ChangeDisplaySettings(ref dm, 0);
  }
}
'@
[Win]::SetProcessDPIAware() | Out-Null
$rc = [Win]::SetResolution(1920, 1080)
Write-Host "Set 1920x1080: result $rc"
Start-Sleep -Seconds 3
$bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
Write-Host "Screen: $($bounds.Width)x$($bounds.Height)"
if ($bounds.Width -lt 1366 -or $bounds.Height -lt 768) { throw 'The Store needs screenshots of at least 1366x768; this screen is smaller.' }

$data = Join-Path $env:LOCALAPPDATA 'OneBrowser'
$log = Join-Path $data 'errors.log'
$problems = @()

# Rough checks, since the pictures may be used before anyone looks at them:
# One Browser's window is in front and fills the screen above the taskbar,
# the picture isn't blank, and the app logged no errors.
function Check([string] $Name, [System.Diagnostics.Process] $P, [System.Drawing.Bitmap] $Bmp) {
  $area = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
  $front = [Win]::GetForegroundWindow()
  if ($front -ne $P.MainWindowHandle) { $script:problems += "${Name}: another window was in front" }
  $r = New-Object Win+RECT
  [Win]::GetWindowRect($P.MainWindowHandle, [ref] $r) | Out-Null
  # A maximised window overhangs the screen edge by a few pixels.
  if ([Math]::Abs(($r.Right - $r.Left) - $area.Width) -gt 20 -or [Math]::Abs(($r.Bottom - $r.Top) - $area.Height) -gt 20) {
    $script:problems += "${Name}: the window wasn't maximised ($($r.Right - $r.Left)x$($r.Bottom - $r.Top))"
  }
  $counts = @{}
  for ($x = 0; $x -lt $Bmp.Width; $x += 16) { for ($y = 0; $y -lt $Bmp.Height; $y += 16) { $counts[$Bmp.GetPixel($x, $y).ToArgb()]++ } }
  $total = ($counts.Values | Measure-Object -Sum).Sum
  $top = ($counts.Values | Measure-Object -Maximum).Maximum
  $share = [Math]::Round(100 * $top / $total)
  Write-Host "${Name}: $($counts.Count) colours sampled, the commonest covers $share%"
  # The start page is mostly plain background by design (93% in CI), so only a
  # near-empty picture counts as blank.
  if ($counts.Count -lt 8 -or $share -gt 97) { $script:problems += "${Name}: looks blank" }
  if (Test-Path $log) { $script:problems += "${Name}: the app logged errors"; Get-Content $log; Remove-Item $log }
}

function Shot([string] $Name, [string] $Url, [string[]] $Keys) {
  # Each shot starts without the last one's tabs (they'd be restored).
  Remove-Item -Force -ErrorAction SilentlyContinue (Join-Path $data 'library\session.json')
  $argList = @(); if ($Url) { $argList = @($Url) }
  $p = if ($argList) { Start-Process -FilePath $App -ArgumentList $argList -PassThru } else { Start-Process -FilePath $App -PassThru }
  Start-Sleep -Seconds 8
  $p.Refresh()
  [Win]::ShowWindow($p.MainWindowHandle, 3) | Out-Null   # maximise
  [Win]::SetForegroundWindow($p.MainWindowHandle) | Out-Null
  Start-Sleep -Seconds $Seconds
  $shell = New-Object -ComObject WScript.Shell
  foreach ($k in $Keys) { [Win]::SetForegroundWindow($p.MainWindowHandle) | Out-Null; $shell.SendKeys($k); Start-Sleep -Seconds 4 }
  # The maximised window fills the work area: capture that, without the taskbar.
  $area = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
  $bmp = New-Object System.Drawing.Bitmap $area.Width, $area.Height
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($area.Location, [System.Drawing.Point]::Empty, $area.Size)
  $file = Join-Path $OutDir "$Name.png"
  $bmp.Save($file, [System.Drawing.Imaging.ImageFormat]::Png)
  Check $Name $p $bmp
  $g.Dispose(); $bmp.Dispose()
  Write-Host "Saved $file"
  $p.CloseMainWindow() | Out-Null; Start-Sleep -Seconds 5; if (-not $p.HasExited) { $p.Kill() }
  Start-Sleep -Seconds 3
}

if (Test-Path $log) { Remove-Item $log }
Shot '1-browsing' 'https://en.wikipedia.org/wiki/Maldives' @()
# An ad-heavy news page, so the shield shows a high blocked count.
Shot '2-ad-blocking' 'https://edition.cnn.com/' @()
Shot '3-start-page' '' @()
Shot '4-private-tab' 'https://en.wikipedia.org/wiki/Privacy' @('^+n')
# Bookmark the page (Ctrl+D), then open the bookmarks and history panel.
Shot '5-bookmarks-and-history' 'https://en.wikipedia.org/wiki/Coral_reef' @('^d', '^h')
Shot '6-reader-view' 'https://en.wikipedia.org/wiki/Indian_Ocean' @('{F9}')

if ($problems) {
  Write-Host '--- Screenshot problems ---'
  $problems | ForEach-Object { Write-Host $_ }
  throw "$($problems.Count) screenshot check(s) failed."
}
Write-Host 'All screenshots passed the basic checks. Nobody has looked at them yet.'
