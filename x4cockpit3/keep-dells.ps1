<#
keep-dells.ps1 - keeps the 3-monitor layout of 2026-11-25 11:34 in place. Runs hidden from the Startup folder.

    DELL P2714H  DELD05F  2560x1440 @ 56 Hz  at -2560,0   (left,  dock DP)
    VG34VQL3A    AUS3438  3440x1440 @ 100 Hz at 0,0       (middle, laptop HDMI, primary)
    DELL P2714H  DELD05E  2560x1440 @ 56 Hz  at  3440,0   (right, dock DP)
    laptop panel NCP004D  off

Every 5 s it reads the layout (monitor -> output mapping from diag\LinkProbe.cs). If it differs and all three
monitors are connected, it stages all of them and commits once (no admin needed). A Dell that is connected but off
the desktop is put back with "extend". It does nothing while a monitor is missing (dock unplugged / relinking).
The 56 Hz modes come from NVIDIA custom resolutions saved per output (dell-hz.ps1 history); if Windows does not
offer 2560x1440@56 for a Dell it logs that and leaves that Dell's mode alone.
After 3 failed fixes in a row it waits 60 s before the next try.

  keep-dells.ps1          watch forever
  keep-dells.ps1 -Once    fix once and exit
  keep-dells.ps1 -WhatIf  show the difference, change nothing
Log: state\keep-dells.log
#>
param([switch]$Once, [switch]$WhatIf, [int]$Every = 5, [int]$UwHz = 100)   # -UwHz 56: ultrawide on the Dells' rate (uw-hz.ps1 test)
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$stateDir = Join-Path $here 'state'
if (-not (Test-Path $stateDir)) { New-Item -ItemType Directory -Force $stateDir | Out-Null }
$log = Join-Path $stateDir 'keep-dells.log'
function Log($m) { $l = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $m; Write-Host $l; try { Add-Content -LiteralPath $log -Value $l -Encoding UTF8 } catch {} }

$want = @(
  @{ Mon = 'DELD05F'; Name = 'left Dell';  W = 2560; H = 1440; Hz = 56;  X = -2560; Y = 0; Primary = $false },
  @{ Mon = 'DELD05E'; Name = 'right Dell'; W = 2560; H = 1440; Hz = 56;  X = 3440;  Y = 0; Primary = $false },
  @{ Mon = 'AUS3438'; Name = 'ultrawide';  W = 3440; H = 1440; Hz = $UwHz; X = 0;     Y = 0; Primary = $true }
)
$off = @('NCP004D')

$src = @'
using System; using System.Runtime.InteropServices; using System.Collections.Generic;
public static class KD {
 [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] public struct DEVMODE { [MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)] public string dmDeviceName; public short dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra; public int dmFields; public int dmPositionX, dmPositionY; public int dmDisplayOrientation, dmDisplayFixedOutput; public short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)] public string dmFormName; public short dmLogPixels; public int dmBitsPerPel, dmPelsWidth, dmPelsHeight, dmDisplayFlags, dmDisplayFrequency; public int a, b, c, d, e, f, g, h; }
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern bool EnumDisplaySettingsEx(string dev, int n, ref DEVMODE dm, int flags);
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int ChangeDisplaySettingsEx(string dev, ref DEVMODE dm, IntPtr h, int flags, IntPtr l);
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int ChangeDisplaySettingsEx(string dev, IntPtr dm, IntPtr h, int flags, IntPtr l);
 [DllImport("user32.dll")] static extern int SetDisplayConfig(uint np, IntPtr p, uint nm, IntPtr m, uint flags);
 static DEVMODE New() { var d = new DEVMODE(); d.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE)); return d; }
 public static string Current(string dev) { var d = New(); if (!EnumDisplaySettingsEx(dev, -1, ref d, 0)) return ""; return d.dmPelsWidth + "|" + d.dmPelsHeight + "|" + d.dmDisplayFrequency + "|" + d.dmPositionX + "|" + d.dmPositionY; }
 public static bool HasMode(string dev, int w, int h, int hz) { var d = New(); for (int i = 0; EnumDisplaySettingsEx(dev, i, ref d, 0); i++) { if (d.dmPelsWidth == w && d.dmPelsHeight == h && d.dmDisplayFrequency == hz) return true; d = New(); } return false; }
 // CDS_UPDATEREGISTRY | CDS_NORESET (+ CDS_SET_PRIMARY); position only when the mode is not offered
 public static int Stage(string dev, int w, int h, int hz, int x, int y, bool primary, bool modeToo) { var d = New(); d.dmPositionX = x; d.dmPositionY = y; d.dmFields = 0x20; if (modeToo) { d.dmPelsWidth = w; d.dmPelsHeight = h; d.dmDisplayFrequency = hz; d.dmBitsPerPel = 32; d.dmFields |= 0x40000 | 0x80000 | 0x100000 | 0x400000; } return ChangeDisplaySettingsEx(dev, ref d, IntPtr.Zero, 0x1 | 0x10000000 | (primary ? 0x10 : 0), IntPtr.Zero); }
 public static int Detach(string dev) { var d = New(); d.dmFields = 0x20 | 0x80000 | 0x100000; return ChangeDisplaySettingsEx(dev, ref d, IntPtr.Zero, 0x1 | 0x10000000, IntPtr.Zero); }
 public static int Commit() { return ChangeDisplaySettingsEx(null, IntPtr.Zero, IntPtr.Zero, 0, IntPtr.Zero); }
 public static int Extend() { return SetDisplayConfig(0, IntPtr.Zero, 0, IntPtr.Zero, 0x04 | 0x80); }
}
'@
Add-Type -TypeDefinition $src
Add-Type -TypeDefinition (Get-Content -Raw -LiteralPath (Join-Path $here 'diag\LinkProbe.cs'))

# Mon -> @{Dev; Active}; connected-but-off-desktop monitors have Dev = $null
function Get-Map {
  $m = @{}
  foreach ($l in [LinkProbe]::DisplayConfigReport()) {
    if ($l -match '^ACTIVE (\\\\\.\\DISPLAY\d+) <- target \S+ on .*?\| ([A-Z]{3}[0-9A-F]{4}) ') { $m[$Matches[2]] = @{ Dev = $Matches[1]; Active = $true } }
  }
  foreach ($l in [LinkProbe]::DisplayConfigReport()) {
    if ($l -match '^TARGET \S+ on .*? available \| ([A-Z]{3}[0-9A-F]{4}) .*status=0x1') { if (-not $m.ContainsKey($Matches[1])) { $m[$Matches[1]] = @{ Dev = $null; Active = $false } } }
  }
  return $m
}
function Get-Diff($map) {
  $d = @()
  foreach ($w in $want) {
    $o = $map[$w.Mon]
    if (-not $o) { return 'MISSING:' + $w.Name }
    if (-not $o.Active) { $d += "$($w.Name) off the desktop"; continue }
    $c = [KD]::Current($o.Dev) -split '\|'
    if ([int]$c[0] -ne $w.W -or [int]$c[1] -ne $w.H -or [int]$c[2] -ne $w.Hz -or [int]$c[3] -ne $w.X -or [int]$c[4] -ne $w.Y) { $d += ("{0} is {1}x{2}@{3} at {4},{5}" -f $w.Name, $c[0], $c[1], $c[2], $c[3], $c[4]) }
  }
  foreach ($m in $off) { if ($map[$m] -and $map[$m].Active) { $d += "$m is on" } }
  return ($d -join '; ')
}
function Fix($map) {
  if (@($want | Where-Object { -not $map[$_.Mon].Active }).Count -gt 0) { Log ("   extend all -> rc {0}" -f [KD]::Extend()); Start-Sleep -Seconds 3; $map = Get-Map }
  foreach ($m in $off) { if ($map[$m] -and $map[$m].Active) { [void][KD]::Detach($map[$m].Dev) } }
  $codes = @()
  foreach ($w in ($want | Sort-Object { $_.Primary })) {
    $o = $map[$w.Mon]; if (-not $o -or -not $o.Active) { continue }
    $modeOk = [KD]::HasMode($o.Dev, $w.W, $w.H, $w.Hz)
    if (-not $modeOk) { Log "   $($w.Name): Windows does not offer $($w.W)x$($w.H)@$($w.Hz) - only its position is set" }
    $codes += ('{0}={1}' -f $w.Name, [KD]::Stage($o.Dev, $w.W, $w.H, $w.Hz, $w.X, $w.Y, $w.Primary, $modeOk))
  }
  Log ("   staged {0}; commit {1}" -f ($codes -join ' '), [KD]::Commit())
}

$mx = New-Object System.Threading.Mutex($false, 'Global\x4cockpit3-keep-dells'); $got = $false
try { $got = $mx.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $got = $true }
if (-not $got -and -not $WhatIf) { Log 'another keep-dells is already running - this one stops'; exit 0 }

Log ("start (pid $PID)" + $(if ($Once) { ', once' } elseif ($WhatIf) { ', WhatIf' } else { ", every $Every s" }))
$fails = 0; $lastMissing = ''
while ($true) {
  $map = Get-Map
  $diff = Get-Diff $map
  if ($diff -like 'MISSING:*') {
    if ($diff -ne $lastMissing) { Log "waiting: $($diff.Substring(8)) is not connected"; $lastMissing = $diff }
  } elseif ($diff) {
    $lastMissing = ''
    Log "differs: $diff"
    if ($WhatIf) { Log 'WhatIf: nothing changed.'; exit 0 }
    Fix $map
    Start-Sleep -Seconds 3
    $after = Get-Diff (Get-Map)
    if ($after) { $fails++; Log "   still differs: $after (fail $fails)" } else { $fails = 0; Log '   OK' }
  } else {
    $lastMissing = ''; $fails = 0
    if ($Once -or $WhatIf) { Log 'layout is correct'; exit 0 }
  }
  if ($Once -or $WhatIf) { exit $(if ($diff) { 1 } else { 0 }) }
  if ($fails -ge 3) { Log 'three fails in a row - pausing 60 s'; Start-Sleep -Seconds 60; $fails = 0 } else { Start-Sleep -Seconds $Every }
}
