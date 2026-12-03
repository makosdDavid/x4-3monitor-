<#
set-dells-dp.ps1 - 3-monitor layout for the USB-C -> 2x DisplayPort adapter (both Dells on DisplayPort).

On DisplayPort both P2714H report the same monitor code (DELD05E), so they are told apart by their serial number,
kept on this machine only in state\dells.local.json: { "left": "<serial>", "right": "<serial>" }
(the serials are in each Dell's on-screen menu, or in the -WhatIf output):
    left  Dell   -> x = -(its width), y = 0
    right Dell   -> x = 3440,        y = 0
    ultrawide (AUS3438) stays where and how it is (0,0, main screen, its current refresh rate)
    laptop panel off
Mode per Dell: the best one Windows offers, in this order: 2560x1440@-Hz (default 60), 2560x1440@60, 1920x1080@60
(a 1920x1080 Dell is put at y = 180 so it is centred next to the 1440-high ultrawide).
If Windows offers 2560x1440 on only one of the two Dells, nothing is changed (-AllowUneven overrides that).

One run: if a Dell is connected but not on the desktop it extends the desktop first; then all monitors are staged
and committed ONCE; the result is read back. At most -Tries rounds, no endless loop. No admin.

  set-dells-dp.ps1            do it
  set-dells-dp.ps1 -WhatIf    show what Windows sees and what would be set; changes nothing
  set-dells-dp.ps1 -Swap      the two Dells the other way round
Log: state\set-dells-dp.log
#>
param([switch]$WhatIf, [switch]$Swap, [int]$Tries = 3, [int]$Hz = 60, [switch]$AllowUneven)
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$log = Join-Path $here 'state\set-dells-dp.log'
function Say($t, $c = 'Gray') { $l = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $t; Write-Host $l -ForegroundColor $c; try { Add-Content -LiteralPath $log -Value $l -Encoding UTF8 } catch {} }
$serialFile = Join-Path $here 'state\dells.local.json'
if (-not (Test-Path -LiteralPath $serialFile)) { Say "missing $serialFile - write the two Dell serials there: { `"left`": `"...`", `"right`": `"...`" }; nothing changed" 'Red'; exit 4 }
$serials = Get-Content -Raw -Encoding UTF8 -LiteralPath $serialFile | ConvertFrom-Json
$leftSerial = [string]$serials.left; $rightSerial = [string]$serials.right
if (-not $leftSerial -or -not $rightSerial) { Say "$serialFile needs both `"left`" and `"right`"; nothing changed" 'Red'; exit 4 }
if ($Swap) { $leftSerial, $rightSerial = $rightSerial, $leftSerial }

$src = @'
using System; using System.Runtime.InteropServices;
public static class DP2 {
 [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] public struct DEVMODE { [MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)] public string dmDeviceName; public short dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra; public int dmFields; public int dmPositionX, dmPositionY; public int dmDisplayOrientation, dmDisplayFixedOutput; public short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)] public string dmFormName; public short dmLogPixels; public int dmBitsPerPel, dmPelsWidth, dmPelsHeight, dmDisplayFlags, dmDisplayFrequency; public int a, b, c, d, e, f, g, h; }
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern bool EnumDisplaySettingsEx(string dev, int n, ref DEVMODE dm, int flags);
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int ChangeDisplaySettingsEx(string dev, ref DEVMODE dm, IntPtr h, int flags, IntPtr l);
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int ChangeDisplaySettingsEx(string dev, IntPtr dm, IntPtr h, int flags, IntPtr l);
 [DllImport("user32.dll")] static extern int SetDisplayConfig(uint np, IntPtr p, uint nm, IntPtr m, uint flags);
 static DEVMODE New() { var d = new DEVMODE(); d.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE)); return d; }
 public static string Current(string dev) { var d = New(); if (!EnumDisplaySettingsEx(dev, -1, ref d, 0)) return ""; return d.dmPelsWidth + "|" + d.dmPelsHeight + "|" + d.dmDisplayFrequency + "|" + d.dmPositionX + "|" + d.dmPositionY; }
 public static bool HasMode(string dev, int w, int h, int hz) { var d = New(); for (int i = 0; EnumDisplaySettingsEx(dev, i, ref d, 0); i++) { if (d.dmPelsWidth == w && d.dmPelsHeight == h && d.dmDisplayFrequency == hz) return true; d = New(); } return false; }
 // CDS_UPDATEREGISTRY | CDS_NORESET (+ CDS_SET_PRIMARY)
 public static int Stage(string dev, int w, int h, int hz, int x, int y, bool primary) { var d = New(); d.dmPositionX = x; d.dmPositionY = y; d.dmPelsWidth = w; d.dmPelsHeight = h; d.dmDisplayFrequency = hz; d.dmBitsPerPel = 32; d.dmFields = 0x20 | 0x40000 | 0x80000 | 0x100000 | 0x400000; return ChangeDisplaySettingsEx(dev, ref d, IntPtr.Zero, 0x1 | 0x10000000 | (primary ? 0x10 : 0), IntPtr.Zero); }
 public static int Detach(string dev) { var d = New(); d.dmFields = 0x20 | 0x80000 | 0x100000; return ChangeDisplaySettingsEx(dev, ref d, IntPtr.Zero, 0x1 | 0x10000000, IntPtr.Zero); }
 public static int Commit() { return ChangeDisplaySettingsEx(null, IntPtr.Zero, IntPtr.Zero, 0, IntPtr.Zero); }
 public static int Extend() { return SetDisplayConfig(0, IntPtr.Zero, 0, IntPtr.Zero, 0x04 | 0x80); }
}
'@
Add-Type -TypeDefinition $src
Add-Type -TypeDefinition (Get-Content -Raw -LiteralPath (Join-Path $here 'diag\LinkProbe.cs'))

function Serial($code, $inst) {
  $e = (Get-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Enum\DISPLAY\$code\$inst\Device Parameters" -Name EDID -ErrorAction SilentlyContinue).EDID
  if (-not $e) { return '' }
  for ($o = 54; $o -le 108; $o += 18) { if ($e[$o] -eq 0 -and $e[$o + 1] -eq 0 -and $e[$o + 3] -eq 0xFF) { return (-join ($e[($o + 5)..($o + 17)] | Where-Object { $_ -ge 32 -and $_ -lt 127 } | ForEach-Object { [char]$_ })).Trim() } }
  return ''
}
# active outputs: Dev, Code, Inst, Serial ; plus the count of monitors that are connected but not on the desktop
function Get-State {
  $act = @(); $cur = $null; $avail = @{}
  foreach ($l in [LinkProbe]::DisplayConfigReport()) {
    if ($l -match '^ACTIVE (\\\\\.\\DISPLAY\d+) <- target (\S+) on .*?\| ([A-Z]{3}[0-9A-F]{4}) ') { $cur = [pscustomobject]@{ Dev = $Matches[1]; Target = $Matches[2]; Code = $Matches[3]; Inst = ''; Serial = '' }; $act += $cur }
    elseif ($cur -and $l -match 'path: \\\\\?\\DISPLAY#([A-Za-z0-9]+)#([^#]+)#') { $cur.Inst = $Matches[2]; $cur.Serial = Serial $Matches[1] $Matches[2]; $cur = $null }
    elseif ($l -match '^TARGET (\S+) on .*? available \| ([A-Z]{3}[0-9A-F]{4}) .*status=0x1') { $avail[$Matches[1]] = $Matches[2] }
  }
  $off = @($avail.Keys | Where-Object { $t = $_; -not @($act | Where-Object { $_.Target -eq $t }).Count -and $avail[$t] -ne 'NCP004D' })
  [pscustomobject]@{ Active = $act; OffDesktop = $off.Count }
}
function Best($dev) { foreach ($m in @(@(2560, 1440, $Hz), @(2560, 1440, 60), @(1920, 1080, 60))) { if ([DP2]::HasMode($dev, $m[0], $m[1], $m[2])) { return $m } }; return $null }
function Describe($st) { ($st.Active | ForEach-Object { $c = [DP2]::Current($_.Dev) -split '\|'; "{0} {1}{2}: {3}x{4}@{5} at {6},{7}" -f ($_.Dev -replace '\\\\\.\\', ''), $_.Code, $(if ($_.Serial) { " [$($_.Serial)]" } else { '' }), $c[0], $c[1], $c[2], $c[3], $c[4] }) -join '   |   ' }

for ($round = 1; $round -le $Tries; $round++) {
  $st = Get-State
  Say ("round $round - now: " + (Describe $st))
  $dells = @($st.Active | Where-Object { $_.Code -like 'DELD05*' })
  if ($dells.Count -lt 2 -and $st.OffDesktop -gt 0 -and -not $WhatIf) { Say ("   a monitor is connected but not on the desktop -> extend: rc " + [DP2]::Extend()); Start-Sleep -Seconds 5; $st = Get-State; $dells = @($st.Active | Where-Object { $_.Code -like 'DELD05*' }) }
  if ($dells.Count -lt 2) { Say ("Windows sees " + $dells.Count + " Dell(s) on the desktop - both are needed. Nothing changed.") 'Yellow'; if ($WhatIf -or $round -eq $Tries) { exit 2 }; Start-Sleep -Seconds 5; continue }
  $left = $dells | Where-Object { $_.Serial -eq $leftSerial } | Select-Object -First 1
  $right = $dells | Where-Object { $_.Serial -eq $rightSerial } | Select-Object -First 1
  if (-not $left -or -not $right) { Say ("the serial numbers do not match (found: " + (($dells | ForEach-Object { $_.Serial }) -join ', ') + ") - taking them in output order") 'Yellow'; $left = $dells[0]; $right = $dells[1] }
  $uw = $st.Active | Where-Object { $_.Code -eq 'AUS3438' } | Select-Object -First 1
  $lap = $st.Active | Where-Object { $_.Code -eq 'NCP004D' } | Select-Object -First 1
  $ml = Best $left.Dev; $mr = Best $right.Dev
  if (-not $ml -or -not $mr) { Say 'Windows offers none of the wanted modes on a Dell - nothing changed.' 'Red'; exit 1 }
  # never leave the two Dells on different resolutions: if only one of them is offered 2560x1440, change nothing
  if (($ml[0] -ne $mr[0]) -and -not $AllowUneven) { Say ("Windows offers {0}x{1} on the left Dell but {2}x{3} on the right one - nothing changed (the two would differ)." -f $ml[0], $ml[1], $mr[0], $mr[1]) 'Yellow'; exit 3 }
  $uwX = 0; $uwW = 3440
  $plan = @(
    @{ N = 'left Dell';  Dev = $left.Dev;  W = $ml[0]; H = $ml[1]; Hz = $ml[2]; X = - $ml[0]; Y = $(if ($ml[1] -eq 1080) { 180 } else { 0 }); P = $false },
    @{ N = 'right Dell'; Dev = $right.Dev; W = $mr[0]; H = $mr[1]; Hz = $mr[2]; X = $uwW;     Y = $(if ($mr[1] -eq 1080) { 180 } else { 0 }); P = $false }
  )
  if ($uw) { $c = [DP2]::Current($uw.Dev) -split '\|'; $plan += @{ N = 'ultrawide'; Dev = $uw.Dev; W = [int]$c[0]; H = [int]$c[1]; Hz = [int]$c[2]; X = 0; Y = 0; P = $true } }
  Say ("   plan: " + (($plan | ForEach-Object { "$($_.N) $($_.W)x$($_.H)@$($_.Hz) at $($_.X),$($_.Y)" }) -join ' | ') + $(if ($lap) { ' | laptop panel off' } else { '' }))
  if ($WhatIf) { Say 'WhatIf: nothing changed.'; exit 0 }
  if ($lap) { [void][DP2]::Detach($lap.Dev) }
  $codes = @(); foreach ($p in ($plan | Sort-Object { $_.P })) { $codes += ("{0}={1}" -f $p.N, [DP2]::Stage($p.Dev, $p.W, $p.H, $p.Hz, $p.X, $p.Y, $p.P)) }
  Say ("   staged " + ($codes -join ' ') + "; commit " + [DP2]::Commit())
  Start-Sleep -Seconds 4
  $bad = @(); foreach ($p in $plan) { $c = [DP2]::Current($p.Dev) -split '\|'; if ([int]$c[0] -ne $p.W -or [int]$c[1] -ne $p.H -or [int]$c[2] -ne $p.Hz -or [int]$c[3] -ne $p.X -or [int]$c[4] -ne $p.Y) { $bad += "$($p.N) is $($c[0])x$($c[1])@$($c[2]) at $($c[3]),$($c[4])" } }
  if (-not $bad.Count) { Say ("DONE: " + (Describe (Get-State))) 'Green'; exit 0 }
  Say ("   still differs: " + ($bad -join '; ')) 'Yellow'
}
Say "NOT DONE after $Tries rounds." 'Red'
exit 1
