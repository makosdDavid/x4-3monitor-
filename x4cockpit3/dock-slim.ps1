<#
dock-slim.ps1 - makes the two dock Dells' 1920x1080 @ 56 Hz signal as light as possible, so both fit the dock link
even when it comes up slow (about 4.1-4.3 Gbit/s). No admin, no reboot, no registry write by this script.

  What it changes (only with -Apply):
    1. colour of both Dells -> YCbCr 4:2:2 8 bpc limited (NVAPI, the call lock-displays.ps1 makes)
    2. the saved NVIDIA custom mode 1920x1080 @ 56 Hz of each Dell is replaced by a reduced-blanking one:
         left  (DELD05F, DVI/TMDS leg): CVT-RB   total 2080x1109, 129.18 MHz -> 2.07 Gbit/s in 4:2:2
         right (DELD05E, DP leg):       CVT-RB2  total 2000x1109, 124.21 MHz -> 1.99 Gbit/s in 4:2:2
       (the mode it replaces: total 2200x1125, 138.60 MHz -> 2.22 Gbit/s in 4:2:2, 3.33 in RGB)
    3. both Dells back on their desktop mode and position (2560x1440 @ 56 DSR if Windows lists it)
  The desktop resolution, refresh rate and layout stay the same; only the blanking and the colour encoding change.

  dock-slim.ps1            read-only: current timing, saved custom modes, colour, the plan
  dock-slim.ps1 -Apply     do it (each Dell blanks for a few seconds)
  dock-slim.ps1 -Undo      back: saved 56 Hz mode with the old blanking (2200x1125), colour to driver default
Before every change the saved custom modes are written to state\dock-slim.log (full timing), so they can be rebuilt.
#>
param([switch]$Apply, [switch]$Undo)
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$log = Join-Path $here 'state\dock-slim.log'
function Say($t, $col = 'Gray') { $line = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + '  ' + $t; Write-Host $line -ForegroundColor $col; try { Add-Content -LiteralPath $log -Value $line -Encoding UTF8 } catch {} }

# NVAPI + Win helpers: the C# block of dell-hz.ps1 (one source of truth), plus the colour call of lock-displays.ps1
$hz = Get-Content -Raw -LiteralPath (Join-Path $here 'dell-hz.ps1')
if ($hz -notmatch "(?s)\`$src = @'\r?\n(.*?)\r?\n'@") { throw 'cannot find the C# block in dell-hz.ps1' }
Add-Type -TypeDefinition $Matches[1]
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class SlimColor {
 [DllImport("nvapi64.dll", EntryPoint="nvapi_QueryInterface", CallingConvention=CallingConvention.Cdecl)] static extern IntPtr NvQI(uint id);
 [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int D_IdPtr(uint id, IntPtr p);
 // NV_COLOR_DATA_V5: cmd 1 = get, 2 = set; fmt 0 RGB, 1 YUV422, 2 YUV444
 public static int Color(uint id, byte cmd, byte fmt, byte cm, byte rng, uint bpc, uint pol, out byte gotFmt){
  IntPtr c=Marshal.AllocHGlobal(24); for(int i=0;i<24;i++) Marshal.WriteByte(c,i,0);
  Marshal.WriteInt32(c,0,24|(5<<16)); Marshal.WriteInt16(c,4,24); Marshal.WriteByte(c,6,cmd);
  Marshal.WriteByte(c,8,fmt); Marshal.WriteByte(c,9,cm); Marshal.WriteByte(c,10,rng); Marshal.WriteInt32(c,12,(int)bpc); Marshal.WriteInt32(c,16,(int)pol);
  var f=(D_IdPtr)Marshal.GetDelegateForFunctionPointer(NvQI(0x92F9D80D), typeof(D_IdPtr));
  int r=f(id,c); gotFmt=Marshal.ReadByte(c,8); Marshal.FreeHGlobal(c); return r; }
}
'@
Add-Type -TypeDefinition (Get-Content -Raw -LiteralPath (Join-Path $here 'diag\LinkProbe.cs'))

if ([Nv]::SizeTiming -ne 96 -or [Nv]::SizeCustom -ne 144 -or [Nv]::SizeInput -ne 32) { Say 'struct size mismatch - nothing changed' 'Red'; exit 3 }
$rc = [Nv]::Init(); if ($rc -ne 0) { Say "NvAPI_Initialize failed: $rc - nothing changed" 'Red'; exit 3 }

# timing per monitor: HFrontPorch, HSync, HTotal, VFrontPorch, VSync, VTotal, pclk (10 kHz)
$slim = @{ 'DELD05F' = @(48, 32, 2080, 3, 5, 1109, 12918); 'DELD05E' = @(8, 32, 2000, 15, 8, 1109, 12421) }
$wide = @(88, 44, 2200, 4, 5, 1125, 13860)   # the mode in use on 2026-11-25 (CTA blanking at 56 Hz)

function Get-Dells {
  $r = @()
  foreach ($l in [LinkProbe]::DisplayConfigReport()) {
    if ($l -match '^\s*ACTIVE (\\\\\.\\DISPLAY\d+) .*\| (DELD05[EF]) ') {
      $dev = $Matches[1]; $mon = $Matches[2]; $id = [uint32]0
      if ([Nv]::IdByName($dev, [ref]$id) -ne 0) { Say "${mon}: no NVAPI id" 'Red'; continue }
      $o = [Win]::Outputs() | Where-Object { $_ -like "$dev|*" } | Select-Object -First 1; $p = $o -split '\|'
      $r += [pscustomobject]@{ Mon = $mon; Dev = $dev; Id = $id; X = [int]$p[1]; Y = [int]$p[2]; W = [int]$p[3]; H = [int]$p[4]; Hz = [int]$p[5] }
    }
  }
  return $r
}
function Get-Fmt($id) { $f = [byte]0; [void][SlimColor]::Color($id, 1, 0, 0, 0, 0, 0, [ref]$f); return $f }
function New-Custom($cur, $t) {
  $c = [Nv]::Build($cur, 56)
  $x = $c.timing
  $x.HVisible = 1920; $x.HBorder = 0; $x.HFrontPorch = $t[0]; $x.HSyncWidth = $t[1]; $x.HTotal = $t[2]; $x.HSyncPol = 0
  $x.VVisible = 1080; $x.VBorder = 0; $x.VFrontPorch = $t[3]; $x.VSyncWidth = $t[4]; $x.VTotal = $t[5]; $x.VSyncPol = 1
  $x.interlaced = 0; $x.pclk = $t[6]
  $c.timing = $x; $c.width = 1920; $c.height = 1080
  return $c
}
function Show-State($dells, $tag) {
  foreach ($d in $dells) {
    $t = New-Object Nv+NV_TIMING; $rc = [Nv]::CurrentTiming($d.Id, [ref]$t)
    Say ("{0} {1} [{2}] id 0x{3:x8}: desktop {4}x{5}@{6} at {7},{8}; signal {9}; colour fmt {10} (0 RGB, 1 4:2:2)" -f $tag, $d.Mon, ($d.Dev -replace '\\\\\.\\', ''), $d.Id, $d.W, $d.H, $d.Hz, $d.X, $d.Y, $(if ($rc -eq 0) { [Nv]::Show($t) } else { "GetTiming rc $rc" }), (Get-Fmt $d.Id))
    foreach ($c in [Nv]::Saved($d.Id)) { $x = $c.timing; Say ("{0} {1} saved custom: {2}x{3} | {4} | HFP {5} HSW {6} pol {7} | VFP {8} VSW {9} pol {10}" -f $tag, $d.Mon, $c.width, $c.height, [Nv]::Show($x), $x.HFrontPorch, $x.HSyncWidth, $x.HSyncPol, $x.VFrontPorch, $x.VSyncWidth, $x.VSyncPol) }
  }
}

$dells = @(Get-Dells)
if ($dells.Count -lt 1) { Say 'no dock Dell is on the desktop - nothing changed' 'Red'; exit 2 }
Show-State $dells 'now  '
if (-not $Apply -and -not $Undo) {
  foreach ($d in $dells) { $t = $slim[$d.Mon]; Say ("plan  {0}: 1920x1080@56 total {1}x{2} pclk {3:N2} MHz, 4:2:2 -> {4:N2} Gbit/s" -f $d.Mon, $t[2], $t[5], ($t[6] / 100), ($t[6] * 16 / 100000)) }
  Say 'Read-only run, nothing changed. Use -Apply.' 'Yellow'; exit 0
}

$failed = 0
foreach ($d in $dells) {
  $t = if ($Undo) { $wide } else { $slim[$d.Mon] }
  $cur = New-Object Nv+NV_TIMING; if ([Nv]::CurrentTiming($d.Id, [ref]$cur) -ne 0) { Say "$($d.Mon): GetTiming failed - skipped" 'Red'; $failed++; continue }
  # colour first (frees bandwidth); on -Undo back to the driver default
  $g = [byte]0
  if ($Undo) { $rc = [SlimColor]::Color($d.Id, 2, 0xFF, 0xFF, 0xFF, 0, 1, [ref]$g); Say "$($d.Mon): colour -> driver default: rc $rc" }
  else { $rc = [SlimColor]::Color($d.Id, 2, 1, 2, 1, 2, 0, [ref]$g); Say "$($d.Mon): colour -> YCbCr 4:2:2 8 bpc limited: rc $rc" }
  Start-Sleep -Seconds 2
  # the saved 56 Hz mode can only be replaced while the monitor is not using it: go to 1920x1080@60 for a moment
  $rc = [Win]::Stage($d.Dev, 1920, 1080, 60, $d.X, $d.Y); $ap = [Win]::ApplyStaged(); Say "$($d.Mon): 1920x1080@60 for the swap: stage $rc apply $ap"
  if ($rc -ne 0 -or $ap -ne 0) { Say "$($d.Mon): cannot leave the 56 Hz mode - skipped, nothing deleted" 'Red'; $failed++; continue }
  Start-Sleep -Seconds 3
  foreach ($c in [Nv]::Saved($d.Id)) { if ($c.timing.etc.rr -eq 56 -and $c.width -eq 1920) { $rc = [Nv]::Delete($d.Id, $c); Say ("$($d.Mon): deleted saved 1920x1080@56 (total {0}x{1}) -> {2}" -f $c.timing.HTotal, $c.timing.VTotal, $rc) } }
  $plan = New-Custom $cur $t
  $rc = [Nv]::Try($d.Id, $plan)
  if ($rc -ne 0) { Say "$($d.Mon): TryCustomDisplay refused ($rc) - reverting this monitor" 'Red'; [void][Nv]::Revert($d.Id); $failed++; continue }
  Start-Sleep -Seconds 3
  $rc = [Nv]::Save($d.Id)
  if ($rc -ne 0) { Say "$($d.Mon): SaveCustomDisplay failed ($rc) - reverting this monitor" 'Red'; [void][Nv]::Revert($d.Id); $failed++; continue }
  Say ("$($d.Mon): saved " + [Nv]::Show($plan.timing)) 'Green'
}
Start-Sleep -Seconds 2
foreach ($d in $dells) {
  $w = $d.W; $h = $d.H
  if (-not [Win]::HasMode($d.Dev, $w, $h, 56)) { Say "$($d.Mon): Windows does not list ${w}x${h}@56 - trying 1920x1080@56" 'Yellow'; $w = 1920; $h = 1080 }
  $rc = [Win]::Stage($d.Dev, $w, $h, 56, $d.X, $d.Y); Say "$($d.Mon): stage ${w}x${h}@56 at $($d.X),$($d.Y) -> $rc"
}
Say ("apply -> " + [Win]::ApplyStaged())
Start-Sleep -Seconds 4
Show-State @(Get-Dells) 'after'
exit $failed
