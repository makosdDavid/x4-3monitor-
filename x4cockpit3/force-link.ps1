<#
force-link.ps1 - keep re-connecting the dock IN SOFTWARE until its video link comes up fast enough for both
side monitors, then put both on the wanted resolution. Nobody has to touch a cable.

Why: the two Dells need about 7.1 Gbit/s on the dock's link for 2x 1920x1080 signals. Since 2026-11-23 22:48 the
link has come up slower than that on every connect, and then the graphics driver refuses the mode for one
monitor (answer -2) whatever asks for it. A fresh connect is the only thing that ever changed the link speed,
so this script repeats it: restart the laptop's USB Type-C connector manager (the software equivalent of
pulling the plug), wait for the monitors, ask the driver whether BOTH would take 1920x1080 now, and stop at the
first yes.

  force-link.ps1                 up to 6 tries, then fix-displays.ps1 -Sides dsr (both Dells 2560x1440)
  force-link.ps1 -Tries 12       more tries
  force-link.ps1 -Sides native   finish with 1920x1080 instead
  force-link.ps1 -WhatIf         show the side monitors and what the driver would take now; changes nothing

Needs administrator rights (asks via UAC). Everything is written to state\force-link.log.
#>
param([int]$Tries = 6, [ValidateSet('dsr', 'native')][string]$Sides = 'dsr', [int]$WaitSeconds = 45, [switch]$WhatIf)
$ErrorActionPreference = 'Continue'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$stateDir = Join-Path $here 'state'
if (-not (Test-Path $stateDir)) { New-Item -ItemType Directory -Force $stateDir | Out-Null }
$log = Join-Path $stateDir 'force-link.log'
function Say($t, $col = 'Gray') { $line = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + '  ' + $t; Write-Host $line -ForegroundColor $col; Add-Content -LiteralPath $log -Value $line -Encoding UTF8 }

$src = @'
using System; using System.Runtime.InteropServices; using System.Collections.Generic;
public class LinkForce {
 [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] public struct DEVMODE { [MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)] public string dmDeviceName; public short dmSpecVersion; public short dmDriverVersion; public short dmSize; public short dmDriverExtra; public int dmFields; public int dmPositionX; public int dmPositionY; public int dmDisplayOrientation; public int dmDisplayFixedOutput; public short dmColor; public short dmDuplex; public short dmYResolution; public short dmTTOption; public short dmCollate; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)] public string dmFormName; public short dmLogPixels; public int dmBitsPerPel; public int dmPelsWidth; public int dmPelsHeight; public int dmDisplayFlags; public int dmDisplayFrequency; public int a; public int b; public int c; public int d; public int e; public int f; public int g; public int h; }
 [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] public struct DISPLAY_DEVICE { public int cb; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)] public string DeviceName; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=128)] public string DeviceString; public int StateFlags; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=128)] public string DeviceID; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=128)] public string DeviceKey; }
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int ChangeDisplaySettingsEx(string dev, ref DEVMODE dm, IntPtr hwnd, int flags, IntPtr lp);
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern bool EnumDisplayDevices(string dev, int n, ref DISPLAY_DEVICE dd, int flags);
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern bool EnumDisplaySettingsEx(string dev, int n, ref DEVMODE dm, int flags);
 public static List<string> Outputs(){ var r=new List<string>(); for(int i=0;;i++){ var a=new DISPLAY_DEVICE(); a.cb=Marshal.SizeOf(typeof(DISPLAY_DEVICE)); if(!EnumDisplayDevices(null,i,ref a,0)) break; if((a.StateFlags & 1)==0) continue; var dm=new DEVMODE(); dm.dmSize=(short)Marshal.SizeOf(typeof(DEVMODE)); if(!EnumDisplaySettingsEx(a.DeviceName,-1,ref dm,0)) continue; r.Add(a.DeviceName+"|"+dm.dmPositionX+"|"+dm.dmPositionY+"|"+dm.dmPelsWidth+"|"+dm.dmPelsHeight+"|"+dm.dmDisplayFrequency); } return r; }
 // CDS_TEST (0x2): asks the driver whether it would take the mode. Nothing is changed.
 public static int Test(string dev,int w,int h,int hz){ var dm=new DEVMODE(); dm.dmSize=(short)Marshal.SizeOf(typeof(DEVMODE)); dm.dmPelsWidth=w; dm.dmPelsHeight=h; dm.dmDisplayFrequency=hz; dm.dmBitsPerPel=32; dm.dmFields=0x40000|0x80000|0x100000|0x400000; return ChangeDisplaySettingsEx(dev, ref dm, IntPtr.Zero, 0x2, IntPtr.Zero); }
}
'@
Add-Type -TypeDefinition $src

# side monitor = part of the desktop, not the main screen (0,0), not a 120+ Hz panel (the laptop's own)
function Get-Sides { @([LinkForce]::Outputs() | ForEach-Object { $p = $_ -split '\|'; [pscustomobject]@{ Dev = $p[0]; X = [int]$p[1]; Y = [int]$p[2]; W = [int]$p[3]; H = [int]$p[4]; Hz = [int]$p[5] } } | Where-Object { -not ($_.X -eq 0 -and $_.Y -eq 0) -and $_.Hz -lt 120 } | Sort-Object X) }
$ladder = @(@(1920, 1080), @(1600, 900), @(1280, 720), @(1024, 768), @(640, 480))
function Best($dev) { foreach ($m in $ladder) { if ([LinkForce]::Test($dev, $m[0], $m[1], 60) -eq 0) { return "$($m[0])x$($m[1])" } }; 'nothing' }
# true when two side monitors are there and the driver would take 1920x1080@60 on both
function Probe {
    $s = @(Get-Sides)
    $txt = @($s | ForEach-Object { ($_.Dev -replace '\\\\\.\\', '') + " at x=$($_.X): now $($_.W)x$($_.H), driver takes up to " + (Best $_.Dev) }) -join '   |   '
    $ok = ($s.Count -ge 2) -and (@($s | Where-Object { [LinkForce]::Test($_.Dev, 1920, 1080, 60) -eq 0 }).Count -eq $s.Count)
    [pscustomobject]@{ Ok = $ok; Count = $s.Count; Text = $(if ($txt) { $txt } else { 'no side monitor is part of the desktop' }) }
}

$ucsi = Get-PnpDevice -Class UCM -PresentOnly -ErrorAction SilentlyContinue | Select-Object -First 1
$p = Probe
Say ("start: " + $p.Text)
if ($WhatIf) { Say ("WhatIf: both would take 1920x1080 now = $($p.Ok); connector manager = " + $(if ($ucsi) { $ucsi.InstanceId } else { 'NOT FOUND' }) + "; nothing is changed."); exit 0 }

# ---------- administrator rights ----------
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-NoExit', '-File', ('"' + $PSCommandPath + '"'), '-Tries', $Tries, '-Sides', $Sides, '-WaitSeconds', $WaitSeconds)
    try { Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $a } catch { Say 'administrator rights were not given - nothing changed' 'Yellow' }
    exit 0
}
# one run at a time; shares the lock with dock-replug.ps1 so the two never restart devices under each other
$mx = New-Object System.Threading.Mutex($false, 'Global\x4cockpit3-dock-replug'); $gotMx = $false
try { $gotMx = $mx.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $gotMx = $true }
if (-not $gotMx) { Say 'another run is already working - this one stops' 'Yellow'; exit 0 }
if (-not $ucsi) { Say 'the USB Type-C connector manager was not found - cannot re-connect in software' 'Red'; exit 2 }

$try = 0
while (-not $p.Ok -and $try -lt $Tries) {
    $try++
    Say "try $try of $Tries : restarting $($ucsi.InstanceId)" 'Cyan'
    $out = & pnputil.exe /restart-device $ucsi.InstanceId 2>&1 | Out-String
    Say ("   pnputil exit $LASTEXITCODE : " + (($out -split "`r?`n" | Where-Object { $_.Trim() }) -join ' | '))
    Start-Sleep -Seconds 8
    $sw = [Diagnostics.Stopwatch]::StartNew()
    do { Start-Sleep -Seconds 3; $p = Probe } while ($p.Count -lt 2 -and $sw.Elapsed.TotalSeconds -lt $WaitSeconds)
    Start-Sleep -Seconds 4; $p = Probe
    Say ("   after $([int]$sw.Elapsed.TotalSeconds + 12) s: " + $p.Text) $(if ($p.Ok) { 'Green' } else { 'Gray' })
}
if ($p.Ok) {
    Say "LINK IS FAST: both side monitors take 1920x1080 (after $try re-connects). Setting them: -Sides $Sides" 'Green'
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $here 'fix-displays.ps1') -Sides $Sides -NoConfirm
    Start-Sleep -Seconds 3
    Say ("end: " + (Probe).Text) 'Green'
    exit 0
}
Say "NOT FAST after $try software re-connects: the link came up slow every time. Nothing else was changed." 'Red'
exit 1
