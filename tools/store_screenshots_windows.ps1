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

function Shot([string] $Name, [string] $Url, [string[]] $Keys) {
  $argList = @(); if ($Url) { $argList = @($Url) }
  $p = if ($argList) { Start-Process -FilePath $App -ArgumentList $argList -PassThru } else { Start-Process -FilePath $App -PassThru }
  Start-Sleep -Seconds 8
  $p.Refresh()
  [Win]::ShowWindow($p.MainWindowHandle, 3) | Out-Null   # maximise
  [Win]::SetForegroundWindow($p.MainWindowHandle) | Out-Null
  $shell = New-Object -ComObject WScript.Shell
  foreach ($k in $Keys) { Start-Sleep -Seconds 2; $shell.SendKeys($k) }
  Start-Sleep -Seconds $Seconds
  # The maximised window fills the work area: capture that, without the taskbar.
  $area = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
  $bmp = New-Object System.Drawing.Bitmap $area.Width, $area.Height
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($area.Location, [System.Drawing.Point]::Empty, $area.Size)
  $file = Join-Path $OutDir "$Name.png"
  $bmp.Save($file, [System.Drawing.Imaging.ImageFormat]::Png)
  $g.Dispose(); $bmp.Dispose()
  Write-Host "Saved $file"
  $p.CloseMainWindow() | Out-Null; Start-Sleep -Seconds 5; if (-not $p.HasExited) { $p.Kill() }
  Start-Sleep -Seconds 3
}

Shot '1-browsing' 'https://en.wikipedia.org/wiki/Maldives' @()
# An ad-heavy news page, so the shield shows a high blocked count.
Shot '2-ad-blocking' 'https://edition.cnn.com/' @()
Shot '3-start-page' '' @()
Shot '4-private-tab' 'https://en.wikipedia.org/wiki/Privacy' @('^+n')
