<#
x4cockpit3 automated tests. They never touch the real game, its window, its config or the companion:
  A  layout logic against synthetic monitor topologies (in-process, pure functions + the CLI with -MonitorsJson)
  B  the config switcher against COPIES of a config.xml in a temp folder, with a fake "X4.exe" process
  C  the real window-move code against an invisible dummy window this script creates and stops by PID
Usage: powershell -ExecutionPolicy Bypass -File tests\run-tests.ps1 [-WorkDir <dir>] [-SourceConfig <config.xml>] [-SkipWindow]
#>
[CmdletBinding()]
param([string]$WorkDir = '', [string]$SourceConfig = '', [switch]$SkipWindow)
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$root = Split-Path -Parent $here
. (Join-Path $root 'lib\Common.ps1')
. (Join-Path $root 'lib\Layout.ps1')
. (Join-Path $root 'lib\Config.ps1')
. (Join-Path $root 'lib\Native.ps1')

if (-not $WorkDir) { $WorkDir = Join-Path $here '_work' }
$run = Join-Path $WorkDir ('run-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
New-Item -ItemType Directory -Force -Path $run | Out-Null
$script:pass = 0; $script:fail = 0; $script:skip = 0; $script:failed = @()
$script:started = @()   # PIDs this script started (stopped at the end, by PID only)

function Assert([bool]$Cond, [string]$Name, [string]$Detail = '') {
  if ($Cond) { $script:pass++; Write-Host "  PASS $Name" }
  else { $script:fail++; $script:failed += $Name; Write-Host "  FAIL $Name $Detail" }
}
function Skip([string]$Name, [string]$Why) { $script:skip++; Write-Host "  SKIP $Name ($Why)" }
function Invoke-Tool([string]$Script, [string[]]$ToolArgs) {
  $p = Join-Path $root $Script
  $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $p @ToolArgs 2>&1 | Out-String
  return [pscustomobject]@{ Code = $LASTEXITCODE; Out = $out }
}
function Hash([string]$p) { return (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash }
function M($dev, $code, $name, $x, $y, $w, $h, $prim, $wmm, $hmm, $hz) {
  return [pscustomobject]@{ Device = "\\.\$dev"; Name = $name; Code = $code; Primary = $prim; X = $x; Y = $y; W = $w; H = $h; Hz = $hz
    WidthMm = $wmm; HeightMm = $hmm; PitchMm = [Math]::Round($wmm / [double]$w, 4) }
}
function UW([int]$x = 0, [int]$y = 0) { return (M 'DISPLAY2' 'AUS3438' 'VG34VQL3A' $x $y 3440 1440 $true 797 334 100) }
function Dell([string]$dev, [int]$x, [int]$y) { return (M $dev 'DELD05F' 'DELL P2714H' $x $y 1920 1080 $false 598 336 60) }
function Laptop([int]$x, [int]$y) { return (M 'DISPLAY1' 'NCP004D' '' $x $y 1920 1080 $false 344 194 144) }
function RectIs($r, $x, $y, $w, $h) { return ($r -and $r.X -eq $x -and $r.Y -eq $y -and $r.W -eq $w -and $r.H -eq $h) }
function Has($list, [string]$pattern) { return [bool](@($list | Where-Object { $_ -match $pattern }).Count) }

$S = Get-DefaultSettings
$S.sideMatch = 'DELD05F|P2714H'
$Sany = Get-DefaultSettings

try {
  # ================================================================== A: layout
  Write-Host '== A: layout logic (synthetic topologies)'
  $bothLeft = @((Dell 'DISPLAY1' -3840 126), (Dell 'DISPLAY3' -1920 126), (UW))
  $p = Get-CockpitPlan -Mons $bothLeft -Preset 'triple' -Settings $S
  Assert (-not $p.Ok) 'A1 both Dells left: triple does not match'
  Assert ($p.Left.Device -eq '\\.\DISPLAY3') 'A1 left = the Dell already touching the centre'
  Assert (Has $p.Problems 'RIGHT: DISPLAY1 .* x=3440, y=180') 'A1 tells to move DISPLAY1 right to x=3440 y=180' ($p.Problems -join ' | ')
  Assert (RectIs $p.Rect -1920 0 7280 1440) 'A1 triple rect (-1920,0) 7280x1440'
  $p = Get-CockpitPlan -Mons $bothLeft -Preset 'uw-left-only' -Settings $S
  Assert ($p.Ok) 'A2 both Dells left: uw-left-only matches' ($p.Problems -join ' | ')
  Assert (RectIs $p.Rect -1920 0 7280 1440) 'A2 uw-left-only rect (-1920,0) 7280x1440'
  Assert (Has $p.Notes '54 px higher') 'A2 reports the 54 px Y offset'
  $p = Get-CockpitPlan -Mons $bothLeft -Preset 'single' -Settings $S
  Assert (RectIs $p.Rect 0 0 3440 1440) 'A3 single rect = centre monitor'

  $target = @((Dell 'DISPLAY3' -1920 180), (UW), (Dell 'DISPLAY1' 3440 180))
  $p = Get-CockpitPlan -Mons $target -Preset 'triple' -Settings $S
  Assert ($p.Ok) 'A4 target arrangement: triple matches' ($p.Problems -join ' | ')
  Assert (RectIs $p.Rect -1920 0 7280 1440) 'A4 triple rect (-1920,0) 7280x1440'
  Assert ($p.Left.Device -eq '\\.\DISPLAY3' -and $p.Right.Device -eq '\\.\DISPLAY1') 'A4 left/right assignment'
  Assert ((@($p.Notes | Where-Object { $_ -match 'position OK' })).Count -eq 2) 'A4 both sides position OK'
  $p = Get-CockpitPlan -Mons $target -Preset 'uw-left-only' -Settings $S
  Assert ($p.Ok -and (Has $p.Notes 'triple')) 'A5 target: uw-left-only matches and points to triple'

  $swapped = @((Dell 'DISPLAY1' -1920 180), (UW), (Dell 'DISPLAY3' 3440 180))
  $p = Get-CockpitPlan -Mons $swapped -Preset 'triple' -Settings $S
  Assert ($p.Ok -and $p.Left.Device -eq '\\.\DISPLAY1' -and $p.Right.Device -eq '\\.\DISPLAY3') 'A6 swapped Dells: matches, sides follow the arrangement'

  $yoff = @((Dell 'DISPLAY3' -1920 0), (UW), (Dell 'DISPLAY1' 3440 360))
  $p = Get-CockpitPlan -Mons $yoff -Preset 'triple' -Settings $S
  Assert ($p.Ok -and (Has $p.Notes '180 px higher') -and (Has $p.Notes '180 px lower')) 'A7 top/bottom aligned sides: complete image, offsets reported' (($p.Problems + $p.Notes) -join ' | ')
  $p = Get-CockpitPlan -Mons @((Dell 'DISPLAY3' -1920 180), (UW), (Dell 'DISPLAY1' 3440 400)) -Preset 'triple' -Settings $S
  Assert ((-not $p.Ok) -and (Has $p.Problems '40 of its rows lie outside')) 'A8 side below the window: mismatch' ($p.Problems -join ' | ')
  $p = Get-CockpitPlan -Mons @((Dell 'DISPLAY3' -1920 -20), (UW), (Dell 'DISPLAY1' 3440 180)) -Preset 'triple' -Settings $S
  Assert (-not $p.Ok) 'A9 side above the window: mismatch'
  $p = Get-CockpitPlan -Mons @((Dell 'DISPLAY3' -1920 185), (UW), (Dell 'DISPLAY1' 3440 180)) -Preset 'triple' -Settings $S
  Assert ($p.Ok -and (Has $p.Notes 'position OK')) 'A10 5 px offset is within tolerance'

  $missing = @((Dell 'DISPLAY3' -1920 180), (UW))
  $p = Get-CockpitPlan -Mons $missing -Preset 'triple' -Settings $S
  Assert ((-not $p.Ok) -and (Has $p.Problems 'Only 1 side monitor')) 'A11 missing monitor: triple mismatch'
  $p = Get-CockpitPlan -Mons $missing -Preset 'uw-left-only' -Settings $S
  Assert ($p.Ok) 'A11 missing monitor: uw-left-only still matches'
  $p = Get-CockpitPlan -Mons @((UW), (Dell 'DISPLAY3' 3440 180)) -Preset 'uw-left-only' -Settings $S
  Assert (-not $p.Ok) 'A12 only a right side monitor: uw-left-only mismatch'

  $real = @((Laptop -3840 126), (Dell 'DISPLAY3' -1920 126), (UW))
  $p = Get-CockpitPlan -Mons $real -Preset 'triple' -Settings $S
  Assert ((-not $p.Ok) -and (Has $p.Problems 'NCP004D')) 'A13 laptop panel instead of a Dell: named as not a side monitor' ($p.Problems -join ' | ')
  $p = Get-CockpitPlan -Mons $real -Preset 'triple' -Settings $Sany
  Assert ((-not $p.Ok) -and (Has $p.Problems 'RIGHT: DISPLAY1')) 'A14 sideMatch empty: laptop panel is a candidate for the right side'

  $p = Get-CockpitPlan -Mons @((Dell 'DISPLAY3' -1920 180), (UW), (Dell 'DISPLAY1' 3500 180)) -Preset 'triple' -Settings $S
  Assert ((-not $p.Ok) -and (Has $p.Problems 'RIGHT: .* x=3440')) 'A15 gap between monitors: mismatch'

  $sim = @(Get-SimulatedTarget $bothLeft $S)
  $p = Get-CockpitPlan -Mons $sim -Preset 'triple' -Settings $S
  Assert ($p.Ok -and (RectIs $p.Rect -1920 0 7280 1440)) 'A16 simulated target from "both left" matches'

  $noPrim = @((M 'DISPLAY5' 'XXX0001' 'wide' 0 0 3440 1440 $false 797 334 100), (Dell 'DISPLAY3' -1920 180))
  $c = Resolve-CentreMonitor $noPrim $S
  Assert ($c.Device -eq '\\.\DISPLAY5') 'A17 no primary flag: widest aspect is the centre'

  $p = Get-CockpitPlan -Mons $target -Preset 'triple' -Settings $S
  $an = (Get-CockpitAnalysis -Plan $p -Mons $target -FovSetting 0.6667 -BaseAspect 1.7778) -join "`n"
  Assert ($an -match 'horizontal 117\.3deg') 'A18 fov 0.6667: whole window 117.3 deg'
  Assert ($an -match '\(20\.9deg wide\)' -and $an -match '\(75\.6deg wide\)') 'A18 per monitor: Dell 20.9 deg, UW 75.6 deg'
  Assert ($an -match '514 mm in front') 'A18 eye point 514 mm'
  Assert ($an -match '1\.344x') 'A18 Dell image scale 1.344x'
  Assert ($an -match '13%') 'A18 13% rendered but not visible'
  $fs = Get-FovForSeat 514 720 0.2317 1.7778
  Assert ([Math]::Abs($fs - 0.6667) -lt 0.002) 'A19 seat 514 mm -> fov 0.6667' "got $fs"

  # EDID identity (bug of 2026-11-23: every display got the inactive laptop panel's EDID, read as child 0 of each
  # display) and the geometry fallback when names are missing or unreliable. Children = the real read-out of that day.
  $kids = @([pscustomobject]@{ Flags = 2; Id = '\\?\DISPLAY#NCP004D#5&acf3954&2&UID4354#{e6f07b5f-ee97-4a90-b076-33f57bf4eaa7}' },
    [pscustomobject]@{ Flags = 3; Id = '\\?\DISPLAY#AUS3438#5&acf3954&2&UID4355#{e6f07b5f-ee97-4a90-b076-33f57bf4eaa7}' })
  $sel = Select-MonitorInterface -QdcPath '' -Children $kids
  Assert ($sel.Path -match 'AUS3438' -and $sel.Source -eq 'active') 'A22 inactive panel listed first: the ACTIVE child is used, not child 0' "$($sel.Path) $($sel.Source)"
  $sel = Select-MonitorInterface -QdcPath '\\?\DISPLAY#DELD05F#5&acf3954&2&UID4610#{e6f07b5f-ee97-4a90-b076-33f57bf4eaa7}' -Children $kids
  Assert ($sel.Path -match 'DELD05F' -and $sel.Source -eq 'qdc') 'A23 the QueryDisplayConfig target path wins over EnumDisplayDevices'
  $sel = Select-MonitorInterface -QdcPath '' -Children @([pscustomobject]@{ Flags = 2; Id = '\\?\DISPLAY#ABC0001#1#g' })
  $sel2 = Select-MonitorInterface -QdcPath '' -Children @()
  Assert ($sel.Source -eq 'first' -and $sel2.Source -eq 'none' -and -not $sel2.Path) 'A24 no active child: first child as last resort; no child: none'
  function Bug([string]$dev, [int]$x, [int]$y, [int]$w, [int]$h, [bool]$prim) { return (M $dev 'NCP004D' '' $x $y $w $h $prim 344 194 60) }
  $buggy = @((Bug 'DISPLAY2' -1920 180 1920 1080 $false), (Bug 'DISPLAY1' 0 0 3440 1440 $true), (Bug 'DISPLAY3' 3440 180 1920 1080 $false))
  $p = Get-CockpitPlan -Mons $buggy -Preset 'triple' -Settings $S
  Assert ($p.Ok -and (Has $p.Notes 'recognised by geometry') -and $p.Left.Device -eq '\\.\DISPLAY2' -and $p.Right.Device -eq '\\.\DISPLAY3' -and (RectIs $p.Rect -1920 0 7280 1440)) 'A25 the 2026-11-23 read-out (one EDID on all three displays): triple OK by geometry, with a note' (($p.Problems + $p.Notes) -join ' | ')
  function Anon([string]$dev, [int]$x, [int]$y, [int]$w, [int]$h, [bool]$prim) { return [pscustomobject]@{ Device = "\\.\$dev"; Name = ''; Code = '?'; Primary = $prim; X = $x; Y = $y; W = $w; H = $h; Hz = 60; WidthMm = 0; HeightMm = 0; PitchMm = 0.0 } }
  $p = Get-CockpitPlan -Mons @((Anon 'DISPLAY2' -1920 180 1920 1080 $false), (Anon 'DISPLAY1' 0 0 3440 1440 $true), (Anon 'DISPLAY3' 3440 180 1920 1080 $false)) -Preset 'triple' -Settings $S
  Assert ($p.Ok -and (Has $p.Notes 'recognised by geometry')) 'A26 no EDID names or codes at all: triple OK by geometry' (($p.Problems + $p.Notes) -join ' | ')
  $p = Get-CockpitPlan -Mons @((Anon 'DISPLAY2' -1920 180 1920 1080 $false), (Anon 'DISPLAY1' 0 0 3440 1440 $true), (Anon 'DISPLAY3' 3440 0 2560 1440 $false)) -Preset 'triple' -Settings $S
  Assert (-not $p.Ok) 'A27 geometry fallback needs two equal side monitors (1920x1080 vs 2560x1440: refused)'
  $p = Get-CockpitPlan -Mons @((Anon 'DISPLAY2' -3840 180 1920 1080 $false), (Anon 'DISPLAY1' 0 0 3440 1440 $true), (Anon 'DISPLAY3' 3440 180 1920 1080 $false)) -Preset 'triple' -Settings $S
  Assert (-not $p.Ok) 'A28 geometry fallback needs both sides adjacent (left one not touching: refused)'
  $p = Get-CockpitPlan -Mons @((Dell 'DISPLAY3' -1920 180), (UW), (Laptop 3440 180)) -Preset 'triple' -Settings $S
  Assert ((-not $p.Ok) -and (Has $p.Problems 'NCP004D')) 'A29 a reliably identified non-matching monitor is not taken by geometry' ($p.Problems -join ' | ')
  # live, read-only: every display maps to its own monitor device (the bug mapped all three to one)
  $live = @(Get-LiveMonitors)
  $paths = @($live | Where-Object { $_.MonitorPath } | ForEach-Object { $_.MonitorPath })
  Assert ($live.Count -ge 1 -and $paths.Count -eq $live.Count -and @($paths | Select-Object -Unique).Count -eq $paths.Count) "A30 live: $($live.Count) display(s), each with its own monitor device ($((@($live | ForEach-Object { "$($_.Name)[$($_.Code)]/$($_.PathSource)" })) -join ', '))"
  $bj = Join-Path $run 'topo-buggy.json'; $buggy | ConvertTo-Json | Set-Content -LiteralPath $bj -Encoding UTF8
  $r = Invoke-Tool 'x4cockpit3.ps1' @('-Json', '-MonitorsJson', $bj)
  $jl = @($r.Out -split "`r?`n" | Where-Object { $_ -like '@@X4JSON *' }) | Select-Object -Last 1
  $j = $null; if ($jl) { $j = $jl.Substring(9) | ConvertFrom-Json }
  Assert ($j -and $j.triple.ok -and $j.triple.rect.w -eq 7280 -and @($j.monitors | Where-Object { $_.role -eq 'left' }).Count -eq 1 -and @($j.monitors | Where-Object { $_.role -eq 'right' }).Count -eq 1) 'A31 x4cockpit3.ps1 -Json: one machine-readable line (triple ok, rect, roles)' $r.Out

  # DSR side monitors (fix-displays.ps1 -Sides dsr): both Dells 2560x1440 at y=0 next to the 3440x1440 ultrawide
  function DellD([string]$dev, [int]$x, [int]$y) { return (M $dev 'DELD05F' 'DELL P2714H' $x $y 2560 1440 $false 598 336 60) }
  $dsr = @((DellD 'DISPLAY3' -2560 0), (UW), (DellD 'DISPLAY1' 3440 0))
  $p = Get-CockpitPlan -Mons $dsr -Preset 'triple' -Settings $S
  Assert ($p.Ok -and (RectIs $p.Rect -2560 0 8560 1440) -and $p.Left.Device -eq '\\.\DISPLAY3' -and $p.Right.Device -eq '\\.\DISPLAY1' -and (@($p.Notes | Where-Object { $_ -match 'position OK \(y=0, centred = 0\)' })).Count -eq 2) 'A32 DSR sides 2560x1440 at y=0: triple OK, rect (-2560,0) 8560x1440, both positions OK' (($p.Problems + $p.Notes) -join ' | ')
  $an = (Get-CockpitAnalysis -Plan $p -Mons $dsr -FovSetting 0.6667 -BaseAspect 1.7778) -join "`n"
  Assert ($an -match 'image scale vs centre 1\.008x' -and $an -match 'rendered but not visible: 0\.00 MP \(0%\)') 'A33 DSR sides: image scale 1.008x (matches the ultrawide), nothing rendered off-screen' $an
  $p = Get-CockpitPlan -Mons @((Anon 'DISPLAY2' -2560 0 2560 1440 $false), (Anon 'DISPLAY1' 0 0 3440 1440 $true), (Anon 'DISPLAY3' 3440 0 2560 1440 $false)) -Preset 'triple' -Settings $S
  Assert ($p.Ok -and (Has $p.Notes 'recognised by geometry') -and (RectIs $p.Rect -2560 0 8560 1440)) 'A34 geometry fallback accepts two equal 2560x1440 sides (no EDID identity)' (($p.Problems + $p.Notes) -join ' | ')
  $p = Get-CockpitPlan -Mons @((Bug 'DISPLAY2' -2560 0 2560 1440 $false), (Bug 'DISPLAY1' 0 0 3440 1440 $true), (Bug 'DISPLAY3' 3440 0 2560 1440 $false)) -Preset 'triple' -Settings $S
  Assert ($p.Ok -and (Has $p.Notes 'recognised by geometry') -and (RectIs $p.Rect -2560 0 8560 1440)) 'A35 the one-EDID-on-all-displays read-out with 2560x1440 sides: OK by geometry'
  $p = Get-CockpitPlan -Mons @((DellD 'DISPLAY3' -2560 0), (UW), (Dell 'DISPLAY1' 3440 180)) -Preset 'triple' -Settings $S
  Assert ($p.Ok -and (RectIs $p.Rect -2560 0 7920 1440) -and (Has $p.Notes 'Side widths differ')) 'A36 EDID-identified mixed sides (one DSR, one native): unchanged behaviour - accepted with the side-width note' (($p.Problems + $p.Notes) -join ' | ')
  Assert ((Get-MenuWidthScale 7280 3440) -eq '0.47' -and (Get-MenuWidthScale 8560 3440) -eq '0.4' -and (Get-MenuWidthScale 3440 3440) -eq '1' -and (Get-MenuWidthScale 640 3440) -eq '1') 'A37 menuwidthscale auto: 7280 -> 0.47, 8560 -> 0.4, capped at 1'
  $v = Resolve-CockpitValues (Get-DefaultSettings).cockpit ([pscustomobject]@{ X = -2560; Y = 0; W = 8560; H = 1440 }) 3440
  Assert ($v.res_width -eq '8560' -and $v.res_height -eq '1440' -and $v.menuwidthscale -eq '0.4' -and $v.fov -eq '0.6667' -and $v.fullscreen -eq 'false') 'A38 default (auto) cockpit values for the DSR window: 8560x1440, menuwidthscale 0.4, fov unchanged'
  $ok = $false; try { Resolve-CockpitValues (Get-DefaultSettings).cockpit $null 0 | Out-Null } catch { $ok = $_.Exception.Message -match 'not known' }
  Assert $ok 'A38 auto values without a known window: error, no guess'
  $dj = Join-Path $run 'topo-dsr.json'; $dsr | ConvertTo-Json | Set-Content -LiteralPath $dj -Encoding UTF8
  $r = Invoke-Tool 'x4cockpit3.ps1' @('-Json', '-MonitorsJson', $dj)
  $jl = @($r.Out -split "`r?`n" | Where-Object { $_ -like '@@X4JSON *' }) | Select-Object -Last 1
  $j = $null; if ($jl) { $j = $jl.Substring(9) | ConvertFrom-Json }
  Assert ($r.Code -eq 0 -and $j -and $j.triple.ok -and $j.triple.rect.x -eq -2560 -and $j.triple.rect.w -eq 8560 -and $j.triple.rect.h -eq 1440) 'A39 x4cockpit3.ps1 -Json with DSR sides: triple ok, rect -2560,0,8560,1440' $r.Out

  # CLI with synthetic topologies (implies WhatIf - never moves a window)
  $tj = Join-Path $run 'topo-bothleft.json'; $bothLeft | ConvertTo-Json | Set-Content -LiteralPath $tj -Encoding UTF8
  $gj = Join-Path $run 'topo-target.json'; $target | ConvertTo-Json | Set-Content -LiteralPath $gj -Encoding UTF8

  # ================================================================== B: config switcher
  Write-Host '== B: config switcher (copies in a temp folder, fake X4 process)'
  if (-not $SourceConfig) {
    $f = Find-X4ProfileDir
    if ($f) { $SourceConfig = Join-Path $f.Dir 'config.xml' }
  }
  $prof = Join-Path $run 'profile\4242'
  New-Item -ItemType Directory -Force -Path $prof | Out-Null
  $cfg = Join-Path $prof 'config.xml'
  if ($SourceConfig -and (Test-Path -LiteralPath $SourceConfig)) {
    [IO.File]::WriteAllBytes($cfg, [IO.File]::ReadAllBytes($SourceConfig))   # read-only use of the source
    Write-Host "  (copy of $SourceConfig)"
  } else {
    Write-Host '  (no source config found - using a synthetic one)'
    [IO.File]::WriteAllText($cfg, "<?xml version=`"1.0`" encoding=`"UTF-8`"?>`r`n<root>`r`n  <!-- graphic options -->`r`n  <fullscreen>true</fullscreen>`r`n  <borderless>false</borderless>`r`n  <fov>1.3333</fov>`r`n  <confinemouse>false</confinemouse>`r`n  <res_width>3440</res_width>`r`n  <res_height>1440</res_height>`r`n</root>`r`n")
  }
  # The source may already be in cockpit mode: normalise the copy to a typical non-cockpit state first.
  $c0 = Read-ConfigFile $cfg
  $pre = Get-ConfigEdit -Text $c0.Text -Values ([ordered]@{ fullscreen = 'false'; borderless = 'true'; res_width = '3440'; res_height = '1440'; fov = '1.3333'; confinemouse = 'false' })
  $t0 = $pre.NewText
  if (@(Find-ConfigElement $t0 'menuwidthscale').Count -eq 1) { $t0 = Remove-ElementLine $t0 'menuwidthscale' }
  if ($t0 -cne $c0.Text) { Write-ConfigFile $cfg $t0 $c0.Bom; Write-Host '  (copy normalised to a non-cockpit state)' }
  $orig = Hash $cfg
  $origBytes = [IO.File]::ReadAllBytes($cfg)

  # fake game: a tiny console exe named X4.exe that just sleeps (compiled here, started hidden, stopped by PID)
  $fakeDir = Join-Path $run 'fakegame'; New-Item -ItemType Directory -Force -Path $fakeDir | Out-Null
  $fakeExe = Join-Path $fakeDir 'X4.exe'
  Add-Type -OutputType ConsoleApplication -OutputAssembly $fakeExe -TypeDefinition 'public static class P { public static void Main(string[] a) { int s = 60; if (a.Length > 0) int.TryParse(a[0], out s); System.Threading.Thread.Sleep(s * 1000); } }'

  $bk = Join-Path $run 'backups'; $st = Join-Path $run 'state'; $flag = Join-Path $st 'cockpit-active.flag'
  $sf = Join-Path $run 'settings-test.json'
  ([ordered]@{ profileDir = $prof; gameExe = $fakeExe; backupDir = $bk; stateDir = $st; companionSkipFlag = $flag
      companionWindowTitle = 'x4cockpit3-test-no-such-window'; sideMatch = 'DELD05F|P2714H'
      cockpit = [ordered]@{ res_width = '7280'; res_height = '1440'; menuwidthscale = '0.47' } } | ConvertTo-Json) | Set-Content -LiteralPath $sf -Encoding UTF8   # explicit values: independent of the live monitors
  $stateFile = Join-Path $st 'cockpit-state.json'
  function BackupCount { if (Test-Path -LiteralPath $bk) { return @(Get-ChildItem -LiteralPath $bk -File).Count } else { return 0 } }

  $r = Invoke-Tool 'x4cockpit3.ps1' @('-Preset', 'triple', '-MonitorsJson', $tj, '-SettingsFile', $sf)
  Assert ($r.Code -eq 2 -and $r.Out -match 'DOES NOT MATCH') 'A20 CLI synthetic both-left: triple exit 2' $r.Out
  $r = Invoke-Tool 'x4cockpit3.ps1' @('-Preset', 'triple', '-MonitorsJson', $gj, '-SettingsFile', $sf)
  Assert ($r.Code -eq 0 -and $r.Out -match 'ARRANGEMENT: OK' -and $r.Out -match 'WhatIf: nothing changed') 'A21 CLI synthetic target: triple OK, WhatIf implied' $r.Out

  $r = Invoke-Tool 'cockpit.ps1' @('status', '-SettingsFile', $sf)
  Assert ($r.Code -eq 0 -and $r.Out -match 'mode   : OFF' -and $r.Out -match 'not running') 'B1 status: OFF, fake game not running' $r.Out

  $r = Invoke-Tool 'cockpit.ps1' @('on', '-WhatIf', '-SettingsFile', $sf)
  Assert ($r.Code -eq 0 -and $r.Out -match 'WhatIf: nothing written') 'B2 on -WhatIf exit 0' $r.Out
  Assert ((Hash $cfg) -eq $orig -and (BackupCount) -eq 0 -and -not (Test-Path -LiteralPath $stateFile) -and -not (Test-Path -LiteralPath $flag)) 'B2 on -WhatIf changed nothing (file, backups, state, flag)'

  $r = Invoke-Tool 'cockpit.ps1' @('on', '-SettingsFile', $sf)
  Assert ($r.Code -eq 0) 'B3 on exit 0' $r.Out
  $after = Read-ConfigFile $cfg
  $want = (Read-CockpitSettings -ToolRoot $root -SettingsFile $sf).cockpit
  Assert ((@(Test-ConfigValues $after.Text $want)).Count -eq 0) 'B3 all cockpit values present in the written file'
  $oldLines = (New-Object Text.UTF8Encoding($false)).GetString($origBytes) -split "`r?`n"
  $newLines = $after.Text -split "`r?`n"
  $keyRx = '<(' + (($want.Keys) -join '|') + ')[ />]'
  $foreign = @(Compare-Object $oldLines $newLines | Where-Object { $_.InputObject -notmatch $keyRx })
  Assert ($foreign.Count -eq 0) 'B3 no line other than the cockpit keys changed' (($foreign | ForEach-Object { $_.InputObject }) -join ' | ')
  Assert ((BackupCount) -eq 1) 'B3 one backup written'
  $b1 = @(Get-ChildItem -LiteralPath $bk -File)[0]
  Assert ((Hash $b1.FullName) -eq $orig -and $b1.Name -match '^config\.xml\.\d{8}-\d{6}\.before-cockpit-on$') 'B3 backup = original bytes, timestamped name' $b1.Name
  Assert ((Test-Path -LiteralPath $stateFile) -and (Test-Path -LiteralPath $flag)) 'B3 state file and companion flag created'
  $stateBefore = Get-Content -LiteralPath $stateFile -Raw

  $r = Invoke-Tool 'cockpit.ps1' @('on', '-SettingsFile', $sf)
  Assert ($r.Code -eq 0 -and $r.Out -match 'already ON' -and (Get-Content -LiteralPath $stateFile -Raw) -eq $stateBefore -and (BackupCount) -eq 1) 'B4 on twice: idempotent, originals kept, no extra backup' $r.Out

  $h = Hash $cfg
  $r = Invoke-Tool 'cockpit.ps1' @('off', '-WhatIf', '-SettingsFile', $sf)
  Assert ($r.Code -eq 0 -and (Hash $cfg) -eq $h -and (Test-Path -LiteralPath $stateFile)) 'B5 off -WhatIf changed nothing' $r.Out

  $r = Invoke-Tool 'cockpit.ps1' @('off', '-SettingsFile', $sf)
  Assert ($r.Code -eq 0) 'B6 off exit 0' $r.Out
  Assert ((Hash $cfg) -eq $orig) 'B6 round trip on/off: byte-identical to the original'
  Assert (-not (Test-Path -LiteralPath $stateFile) -and -not (Test-Path -LiteralPath $flag)) 'B6 state and flag removed'
  Assert ((BackupCount) -eq 2) 'B6 second backup written, first one kept'

  $r = Invoke-Tool 'cockpit.ps1' @('off', '-SettingsFile', $sf)
  Assert ($r.Code -eq 2 -and $r.Out -match 'Nothing to restore' -and (Hash $cfg) -eq $orig) 'B7 off without state: refused, unchanged' $r.Out

  # -Json contract (used by the x4switch manager): one "@@X4JSON {...}" line, exit codes unchanged
  function J($out) { $l = @($out -split "`r?`n" | Where-Object { $_ -like '@@X4JSON *' }) | Select-Object -Last 1; if (-not $l) { return $null }; return ($l.Substring(9) | ConvertFrom-Json) }
  $r = Invoke-Tool 'cockpit.ps1' @('status', '-Json', '-SettingsFile', $sf); $j = J $r.Out
  Assert ($r.Code -eq 0 -and $j -and $j.result -eq 'off' -and $j.mode -eq 'off' -and -not $j.gameRunning -and -not $j.valuesMatch -and $j.configPath -eq $cfg) 'B10 status -Json: result off, config path' $r.Out
  $r = Invoke-Tool 'cockpit.ps1' @('off', '-Json', '-SettingsFile', $sf); $j = J $r.Out
  Assert ($r.Code -eq 2 -and $j.result -eq 'already-off' -and $j.exit -eq 2) 'B10 off -Json without state: already-off, exit 2' $r.Out
  $r = Invoke-Tool 'cockpit.ps1' @('on', '-Json', '-WhatIf', '-SettingsFile', $sf); $j = J $r.Out
  Assert ($r.Code -eq 0 -and $j.result -eq 'whatif' -and $j.changed -gt 0 -and (Hash $cfg) -eq $orig) 'B10 on -Json -WhatIf: whatif, changes counted, nothing written' $r.Out
  $r = Invoke-Tool 'cockpit.ps1' @('on', '-Json', '-SettingsFile', $sf); $j = J $r.Out
  Assert ($r.Code -eq 0 -and $j.result -eq 'on' -and $j.mode -eq 'on' -and $j.valuesMatch -and $j.flagPresent -and $j.backup -and (Test-Path -LiteralPath $j.backup)) 'B10 on -Json: on, values match, flag present, backup path' $r.Out
  $r = Invoke-Tool 'cockpit.ps1' @('off', '-Json', '-SettingsFile', $sf); $j = J $r.Out
  Assert ($r.Code -eq 0 -and $j.result -eq 'off' -and -not $j.flagPresent -and -not $j.valuesMatch -and (Hash $cfg) -eq $orig) 'B10 off -Json: off, flag gone, file back to the original bytes' $r.Out

  $fake = Start-Process -FilePath $fakeExe -ArgumentList '120' -WindowStyle Hidden -PassThru
  $script:started += $fake.Id
  Start-Sleep -Milliseconds 500
  $r = Invoke-Tool 'cockpit.ps1' @('on', '-SettingsFile', $sf)
  Assert ($r.Code -eq 2 -and $r.Out -match 'REFUSED: the game is running' -and (Hash $cfg) -eq $orig -and -not (Test-Path -LiteralPath $stateFile)) 'B8 on refused while fake X4 runs, nothing changed' $r.Out
  $r = Invoke-Tool 'cockpit.ps1' @('on', '-WhatIf', '-SettingsFile', $sf)
  Assert ($r.Code -eq 0 -and $r.Out -match 'a real run would be refused' -and (Hash $cfg) -eq $orig) 'B8 on -WhatIf allowed while it runs'
  $r = Invoke-Tool 'cockpit.ps1' @('off', '-SettingsFile', $sf)
  Assert ($r.Code -eq 2 -and $r.Out -match 'REFUSED: the game is running') 'B8 off refused while fake X4 runs' $r.Out
  $r = Invoke-Tool 'cockpit.ps1' @('on', '-Json', '-SettingsFile', $sf); $j = J $r.Out
  Assert ($r.Code -eq 2 -and $j.result -eq 'refused-game-running' -and $j.gameRunning -and @($j.gamePids) -contains $fake.Id) 'B8 on -Json while it runs: refused-game-running with the pid' $r.Out
  Stop-Process -Id $fake.Id -ErrorAction SilentlyContinue
  $fake.WaitForExit(5000) | Out-Null

  # the game rewrites values between on and off -> off still restores the originals
  $r = Invoke-Tool 'cockpit.ps1' @('on', '-SettingsFile', $sf)
  $t = (Read-ConfigFile $cfg).Text.Replace('<res_width>7280</res_width>', '<res_width>3440</res_width>').Replace('<fov>0.6667</fov>', '<fov>0.9000</fov>')
  Write-ConfigFile $cfg $t $false
  $r = Invoke-Tool 'cockpit.ps1' @('off', '-SettingsFile', $sf)
  Assert ($r.Code -eq 0 -and (Hash $cfg) -eq $orig) 'B9 values changed by the game in between: off restores the original file' $r.Out

  # synthetic variant: LF line endings, BOM, a self-closing element, keys missing entirely
  $prof2 = Join-Path $run 'profile2\77'; New-Item -ItemType Directory -Force -Path $prof2 | Out-Null
  $cfg2 = Join-Path $prof2 'config.xml'
  $txt2 = "<?xml version=`"1.0`" encoding=`"UTF-8`"?>`n<root>`n`t<!-- options -->`n`t<fullscreen>true</fullscreen>`n`t<sounddevice/>`n`t<confinemouse/>`n</root>"
  [IO.File]::WriteAllBytes($cfg2, (ConvertTo-ConfigBytes $txt2 $true))
  $orig2 = Hash $cfg2
  $sf2 = Join-Path $run 'settings-test2.json'
  ([ordered]@{ profileDir = $prof2; gameExe = $fakeExe; backupDir = (Join-Path $run 'backups2'); stateDir = (Join-Path $run 'state2'); companionSkipFlag = 'none'; companionWindowTitle = 'x4cockpit3-test-no-such-window' } | ConvertTo-Json) | Set-Content -LiteralPath $sf2 -Encoding UTF8
  # (settings-test2.json has no cockpit section: the default 'auto' values, here from the synthetic target topology)
  $r = Invoke-Tool 'cockpit.ps1' @('on', '-SettingsFile', $sf2, '-MonitorsJson', $gj)
  $a2 = Read-ConfigFile $cfg2
  Assert ($r.Code -eq 0 -and $a2.Bom -and -not $a2.Text.Contains("`r`n") -and $a2.Text -match "`t<menuwidthscale>0\.47</menuwidthscale>`n</root>" -and $a2.Text -match '<confinemouse>true</confinemouse>') 'B10 BOM, LF, tab indent and self-closing element handled' $r.Out
  $r = Invoke-Tool 'cockpit.ps1' @('off', '-SettingsFile', $sf2, '-MonitorsJson', $gj)
  Assert ($r.Code -eq 0 -and (Hash $cfg2) -eq $orig2) 'B10 round trip byte-identical (no final newline, BOM kept)' $r.Out

  # 'auto' values follow the cockpit window: native sides 7280x1440 / 0.47, DSR sides 8560x1440 / 0.4
  $r = Invoke-Tool 'cockpit.ps1' @('on', '-Json', '-SettingsFile', $sf2, '-MonitorsJson', $dj); $j = J $r.Out
  $a2 = (Read-ConfigFile $cfg2).Text
  Assert ($r.Code -eq 0 -and $j.result -eq 'on' -and $j.rect.x -eq -2560 -and $j.rect.w -eq 8560 -and $j.rectSource -eq 'layout' -and $a2 -match '<res_width>8560</res_width>' -and $a2 -match '<res_height>1440</res_height>' -and $a2 -match '<menuwidthscale>0\.4</menuwidthscale>' -and $a2 -match '<fov>0\.6667</fov>') 'B14 on with DSR sides (auto): config 8560x1440, menuwidthscale 0.4, rect in -Json' $r.Out
  $r = Invoke-Tool 'cockpit.ps1' @('status', '-Json', '-SettingsFile', $sf2, '-MonitorsJson', $dj); $j = J $r.Out
  $r2 = Invoke-Tool 'cockpit.ps1' @('status', '-Json', '-SettingsFile', $sf2, '-MonitorsJson', $gj); $j2 = J $r2.Out
  Assert ($j.valuesMatch -and -not $j2.valuesMatch -and @($j2.mismatch) -contains 'res_width' -and @($j2.mismatch) -contains 'menuwidthscale') 'B14 status follows the arrangement: matches the DSR layout, differs (res_width, menuwidthscale) for the native one' ($r.Out + $r2.Out)
  $r = Invoke-Tool 'cockpit.ps1' @('on', '-SettingsFile', $sf2, '-MonitorsJson', $gj)
  $a2 = (Read-ConfigFile $cfg2).Text
  Assert ($r.Code -eq 0 -and $r.Out -match 'already ON' -and $a2 -match '<res_width>7280</res_width>' -and $a2 -match '<menuwidthscale>0\.47</menuwidthscale>') 'B14 on again after switching back to native sides: 7280 / 0.47 re-applied, originals kept' $r.Out
  $r = Invoke-Tool 'cockpit.ps1' @('off', '-SettingsFile', $sf2, '-MonitorsJson', $dj)
  Assert ($r.Code -eq 0 -and (Hash $cfg2) -eq $orig2) 'B14 off after both layouts: byte-identical original' $r.Out
  $r = Invoke-Tool 'cockpit.ps1' @('on', '-Json', '-SettingsFile', $sf2, '-MonitorsJson', $tj); $j = J $r.Out
  Assert ($r.Code -eq 2 -and $j.result -eq 'refused-layout' -and $r.Out -match "are 'auto'" -and (Hash $cfg2) -eq $orig2 -and -not (Test-Path -LiteralPath (Join-Path $run 'state2\cockpit-state.json'))) 'B15 auto values + mismatching arrangement: on refused (refused-layout), nothing written' $r.Out
  $r = Invoke-Tool 'cockpit.ps1' @('status', '-Json', '-SettingsFile', $sf2, '-MonitorsJson', $tj); $j = J $r.Out
  Assert ($r.Code -eq 0 -and $j.result -eq 'off' -and $j.message -match 'auto values unknown') 'B15 status still works and says why the auto values are unknown' $r.Out
  $r = Invoke-Tool 'cockpit.ps1' @('on', '-WhatIf', '-Json', '-SettingsFile', $sf2, '-MonitorsJson', $tj, '-Rect:-2560,0,8560,1440'); $j = J $r.Out
  Assert ($r.Code -eq 0 -and $j.result -eq 'whatif' -and $j.rectSource -eq 'rect' -and $j.values.res_width.cockpit -eq '8560' -and $j.values.menuwidthscale.cockpit -eq '0.4' -and (Hash $cfg2) -eq $orig2) 'B16 -Rect: auto values from that window (centre width from the monitors), WhatIf' $r.Out

  $dup = "<?xml version=`"1.0`"?>`r`n<root>`r`n  <fov>1.0</fov>`r`n  <fov>1.2</fov>`r`n</root>`r`n"
  [IO.File]::WriteAllText($cfg2, $dup)
  $hd = Hash $cfg2
  $r = Invoke-Tool 'cockpit.ps1' @('on', '-SettingsFile', $sf2, '-MonitorsJson', $gj)
  Assert ($r.Code -eq 1 -and $r.Out -match '2 times' -and (Hash $cfg2) -eq $hd) 'B11 duplicated key: refused, unchanged' $r.Out

  $docs = Join-Path $run 'docs'
  foreach ($n in '111', '222', 'save', '333') { New-Item -ItemType Directory -Force -Path (Join-Path $docs $n) | Out-Null }
  foreach ($n in '111', '222', 'save') { Set-Content -LiteralPath (Join-Path $docs "$n\config.xml") -Value '<root/>' }
  (Get-Item -LiteralPath (Join-Path $docs '111\config.xml')).LastWriteTime = (Get-Date).AddDays(-2)
  (Get-Item -LiteralPath (Join-Path $docs '222\config.xml')).LastWriteTime = (Get-Date).AddDays(-1)
  (Get-Item -LiteralPath (Join-Path $docs 'save\config.xml')).LastWriteTime = (Get-Date)
  $f = Find-X4ProfileDir -BaseDir $docs
  Assert ($f -and (Split-Path -Leaf $f.Dir) -eq '222' -and $f.Candidates.Count -eq 2) 'B12 profile auto-detect: newest numeric folder with a config.xml'

  $bad = Join-Path $run 'settings-bad.json'
  '{ "cockpit": { "dlssmode": "performance" } }' | Set-Content -LiteralPath $bad -Encoding UTF8
  $ok = $false; try { Read-CockpitSettings -ToolRoot $root -SettingsFile $bad | Out-Null } catch { $ok = $_.Exception.Message -match 'not allowed' }
  Assert $ok 'B13 settings: a key outside the allowed set is rejected'
  '{ "cockpit": { "fov": "2.5" } }' | Set-Content -LiteralPath $bad -Encoding UTF8
  $ok = $false; try { Read-CockpitSettings -ToolRoot $root -SettingsFile $bad | Out-Null } catch { $ok = $_.Exception.Message -match 'outside' }
  Assert $ok 'B13 settings: fov out of range is rejected'

  # ================================================================== F: fix-displays.ps1 -Sides (synthetic monitor lists = WhatIf only)
  Write-Host '== F: fix-displays -Sides (synthetic outputs, never applied)'
  function O($dev, $code, $via, $w, $h, $hz, $x, $y, $modes) { [pscustomobject]@{ Dev = "\\.\$dev"; Code = $code; Via = $via; W = $w; H = $h; Hz = $hz; X = $x; Y = $y; Modes = @($modes | ForEach-Object { $q = $_ -split 'x|@'; [pscustomobject]@{ W = [int]$q[0]; H = [int]$q[1]; Hz = [int]$q[2] } }) } }
  $uwModes = @('3440x1440@100', '3440x1440@60', '2560x1080@60', '1920x1080@60')
  $dellNative = @('1920x1080@60', '1680x1050@60', '1280x720@60')
  $dellDsr = $dellNative + @('2560x1440@60')
  function OJ([string]$name, $list) { $f = Join-Path $run $name; @($list) | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $f -Encoding UTF8; return $f }
  function FD([string[]]$A) { $r = Invoke-Tool 'fix-displays.ps1' $A; $l = @($r.Out -split "`r?`n" | Where-Object { $_ -like '@@X4JSON *' }) | Select-Object -Last 1; $jj = $null; if ($l) { $jj = $l.Substring(9) | ConvertFrom-Json }; return [pscustomobject]@{ Code = $r.Code; Out = $r.Out; J = $jj } }
  $oNat = OJ 'outputs-native.json' @((O 'DISPLAY1' 'AUS3438' 'laptop-hdmi' 3440 1440 100 0 0 $uwModes), (O 'DISPLAY2' 'DELD05F' 'dock' 1920 1080 60 -1920 180 $dellDsr), (O 'DISPLAY3' 'DELD05E' 'dock' 1920 1080 60 3440 180 $dellDsr))
  $r = FD @('-Sides', 'dsr', '-Json', '-OutputsJson', $oNat)
  $plan1 = @($r.J.planned)
  $pL = $plan1 | Where-Object { $_.dev -eq '\\.\DISPLAY2' }; $pR = $plan1 | Where-Object { $_.dev -eq '\\.\DISPLAY3' }; $pU = $plan1 | Where-Object { $_.dev -eq '\\.\DISPLAY1' }
  Assert ($r.Code -eq 0 -and $r.J.result -eq 'whatif' -and $r.J.available -and $r.J.target -eq '2560x1440' -and $pL.w -eq 2560 -and $pL.h -eq 1440 -and $pL.x -eq -2560 -and $pL.y -eq 0 -and $pR.x -eq 3440 -and $pR.y -eq 0 -and $pR.hz -eq 60 -and $pU.w -eq 3440 -and $pU.hz -eq 100 -and $pU.primary) 'F1 -Sides dsr, DSR offered: plan left 2560x1440@60 at -2560,0, right at 3440,0, ultrawide unchanged and main' $r.Out
  Assert ($r.J.rect.x -eq -2560 -and $r.J.rect.y -eq 0 -and $r.J.rect.w -eq 8560 -and $r.J.rect.h -eq 1440 -and $r.Out -match 'WhatIf - would set' -and $r.Out -match 'DISPLAY2\s+DELD05F\s+2560x1440@60 at -2560,0') 'F1 WhatIf output: the modes to set and the cockpit rectangle -2560,0,8560,1440' $r.Out
  $oNoDsr = OJ 'outputs-nodsr.json' @((O 'DISPLAY1' 'AUS3438' 'laptop-hdmi' 3440 1440 100 0 0 $uwModes), (O 'DISPLAY2' 'DELD05F' 'dock' 1920 1080 60 -1920 180 $dellDsr), (O 'DISPLAY3' 'DELD05E' 'dock' 1920 1080 60 3440 180 $dellNative))
  $r = FD @('-Sides', 'dsr', '-Json', '-OutputsJson', $oNoDsr)
  Assert ($r.Code -eq 4 -and $r.J.result -eq 'dsr-unavailable' -and -not $r.J.available -and $r.Out -match 'DSR is not enabled' -and $r.Out -match 'DISPLAY3' -and $r.Out -notmatch 'DISPLAY2 \(DELD05F\)' -and @($r.J.planned).Count -eq 0) 'F2 DSR offered on one Dell only: dsr-unavailable (exit 4), names the other one, plans nothing' $r.Out
  $oDsr = OJ 'outputs-dsr.json' @((O 'DISPLAY1' 'AUS3438' 'laptop-hdmi' 3440 1440 100 0 0 $uwModes), (O 'DISPLAY2' 'DELD05F' 'dock' 2560 1440 60 -2560 0 $dellDsr), (O 'DISPLAY3' 'DELD05E' 'dock' 2560 1440 60 3440 0 $dellDsr))
  $r = FD @('-Sides', 'dsr', '-Json', '-OutputsJson', $oDsr)
  Assert ($r.Code -eq 0 -and $r.J.result -eq 'already') 'F3 already in the DSR layout: already, nothing to change' $r.Out
  $r = FD @('-Sides', 'native', '-Json', '-OutputsJson', $oDsr)
  $pL = @($r.J.planned) | Where-Object { $_.dev -eq '\\.\DISPLAY2' }; $pR = @($r.J.planned) | Where-Object { $_.dev -eq '\\.\DISPLAY3' }
  Assert ($r.Code -eq 0 -and $r.J.result -eq 'whatif' -and $pL.w -eq 1920 -and $pL.h -eq 1080 -and $pL.x -eq -1920 -and $pL.y -eq 180 -and $pR.x -eq 3440 -and $pR.y -eq 180 -and $r.J.rect.w -eq 7280) 'F4 -Sides native from DSR: 1920x1080 at -1920,180 and 3440,180 (rect 7280)' $r.Out
  $r = FD @('-Sides', 'native', '-Json', '-OutputsJson', $oNat)
  Assert ($r.Code -eq 0 -and $r.J.result -eq 'already') 'F4 -Sides native when native: already' $r.Out
  $oLap = OJ 'outputs-laptop.json' @((O 'DISPLAY4' 'NCP004D' 'internal' 1920 1080 144 -3840 180 @('1920x1080@144')), (O 'DISPLAY1' 'AUS3438' 'laptop-hdmi' 3440 1440 100 0 0 $uwModes), (O 'DISPLAY2' 'DELD05F' 'dock' 1920 1080 60 -1920 180 $dellDsr), (O 'DISPLAY3' 'DELD05E' 'dock' 1920 1080 60 3440 180 $dellDsr))
  $r = FD @('-Sides', 'dsr', '-Json', '-OutputsJson', $oLap)
  $pP = @($r.J.planned) | Where-Object { $_.dev -eq '\\.\DISPLAY4' }
  Assert ($r.Code -eq 0 -and $r.J.result -eq 'whatif' -and $pP.x -eq -4480 -and $pP.w -eq 1920 -and $pP.hz -eq 144) 'F5 laptop panel on: kept in its mode, moved left of the wider left side monitor (x=-4480)' $r.Out
  $oNoUw = OJ 'outputs-nouw.json' @((O 'DISPLAY2' 'DELD05F' 'dock' 1920 1080 60 0 0 $dellDsr), (O 'DISPLAY3' 'DELD05E' 'dock' 1920 1080 60 1920 0 $dellDsr))
  $r = FD @('-Sides', 'dsr', '-Json', '-OutputsJson', $oNoUw)
  Assert ($r.Code -eq 2 -and $r.J.result -eq 'refused-layout') 'F6 no ultrawide on the desktop: refused-layout (exit 2)' $r.Out
  $r = FD @('-Sides', 'dsr', '-Revert', '-OutputsJson', $oNat)
  Assert ($r.Code -eq 1 -and $r.Out -match 'cannot be combined') 'F7 -Sides with -Revert: refused as a usage error' $r.Out
  # live, read-only: -WhatIf only asks the driver (CDS_TEST); the arrangement must be exactly the same afterwards
  $before = @(Get-LiveMonitors | ForEach-Object { "$($_.Device) $($_.W)x$($_.H) $($_.X),$($_.Y)" }) -join '; '
  $r = FD @('-Sides', 'dsr', '-WhatIf', '-Json')
  $after = @(Get-LiveMonitors | ForEach-Object { "$($_.Device) $($_.W)x$($_.H) $($_.X),$($_.Y)" }) -join '; '
  Assert ($r.J -and @('whatif', 'already', 'dsr-unavailable', 'refused-layout') -contains $r.J.result -and $before -eq $after -and $r.Out -notmatch 'refused \(') "F8 live -Sides dsr -WhatIf: $($r.J.result) (DSR offered: $($r.J.available)); driver accepts every planned mode; arrangement unchanged" $r.Out

  # ================================================================== C: real window code on a dummy window
  Write-Host '== C: window code on an invisible dummy window'
  if ($SkipWindow) { Skip 'C*' '-SkipWindow' }
  else {
    $hf = Join-Path $run 'dummy.hwnd'
    $dp = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$(Join-Path $here 'dummywin.ps1')`"", '-HandleFile', "`"$hf`"", '-Seconds', '90') -WindowStyle Hidden -PassThru
    $script:started += $dp.Id
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while (-not (Test-Path -LiteralPath $hf) -and $sw.Elapsed.TotalSeconds -lt 30) { Start-Sleep -Milliseconds 200 }
    if (-not (Test-Path -LiteralPath $hf)) { Assert $false 'C0 dummy window started' }
    else {
      $hs = (Get-Content -LiteralPath $hf -Raw).Trim()
      $hw = ConvertTo-Hwnd $hs
      $w0 = Get-WinInfo $hw
      Assert ($w0.W -gt 0) "C0 dummy window $hs started (pid $($dp.Id))"
      $live = @(Get-LiveMonitors)
      $common = @('-Handle', $hs, '-NoActivate', '-ZBottom', '-SettingsFile', $sf)

      foreach ($pre in 'uw-left-only', 'single') {
        $pl = Get-CockpitPlan -Mons $live -Preset $pre -Settings (Read-CockpitSettings -ToolRoot $root -SettingsFile $sf)
        $r = Invoke-Tool 'x4cockpit3.ps1' (@('-Preset', $pre) + $common)
        if ($pl.Ok) {
          $w = Get-WinInfo $hw
          Assert ($r.Code -eq 0 -and $w.ClientX -eq $pl.Rect.X -and $w.ClientY -eq $pl.Rect.Y -and $w.ClientW -eq $pl.Rect.W -and $w.ClientH -eq $pl.Rect.H) "C1 $pre on the live topology: client exactly ($($pl.Rect.X),$($pl.Rect.Y)) $($pl.Rect.W)x$($pl.Rect.H)" $r.Out
          $r = Invoke-Tool 'x4cockpit3.ps1' @('-Restore', '-Handle', $hs, '-NoActivate', '-SettingsFile', $sf)
          $w = Get-WinInfo $hw
          Assert ($r.Code -eq 0 -and $w.X -eq $w0.X -and $w.Y -eq $w0.Y -and $w.W -eq $w0.W -and $w.H -eq $w0.H -and $w.Style -eq $w0.Style) "C2 $pre -Restore: original rect and style back" $r.Out
        } else {
          Assert ($r.Code -eq 2) "C1 $pre live arrangement does not match: refused" $r.Out
        }
      }

      $vx = ($live | ForEach-Object { $_.X } | Measure-Object -Minimum).Minimum; $vy = ($live | ForEach-Object { $_.Y } | Measure-Object -Minimum).Minimum
      $vw = ($live | ForEach-Object { $_.X + $_.W } | Measure-Object -Maximum).Maximum - $vx
      $vh = ($live | ForEach-Object { $_.Y + $_.H } | Measure-Object -Maximum).Maximum - $vy
      $area = "$vx,$vy,$($vw + 1322),$($vh + 10)"
      $r = Invoke-Tool 'x4cockpit3.ps1' (@('-Preset', 'custom', '-Area', $area) + $common)
      $w = Get-WinInfo $hw
      Assert ($r.Code -eq 0 -and $w.ClientW -eq ($vw + 1322) -and $w.ClientH -eq ($vh + 10) -and (($w.Style -band 0x80000000) -ne 0)) "C3 custom larger than the desktop ($area): exact, WS_POPUP added" $r.Out
      $r = Invoke-Tool 'x4cockpit3.ps1' @('-Restore', '-Handle', $hs, '-NoActivate', '-SettingsFile', $sf)
      $w = Get-WinInfo $hw
      Assert ($r.Code -eq 0 -and $w.Style -eq $w0.Style -and $w.W -eq $w0.W) 'C3 -Restore after custom'

      $pl = Get-CockpitPlan -Mons $live -Preset 'triple' -Settings (Read-CockpitSettings -ToolRoot $root -SettingsFile $sf)
      $r = Invoke-Tool 'x4cockpit3.ps1' (@('-Preset', 'triple') + $common)
      $w = Get-WinInfo $hw
      if ($pl.Ok) {
        Assert ($r.Code -eq 0 -and $w.ClientW -eq $pl.Rect.W) 'C4 triple on the live topology: applied' $r.Out
        Invoke-Tool 'x4cockpit3.ps1' @('-Restore', '-Handle', $hs, '-NoActivate', '-SettingsFile', $sf) | Out-Null
      } else {
        Assert ($r.Code -eq 2 -and $r.Out -match 'REFUSED' -and $w.X -eq $w0.X -and $w.W -eq $w0.W) 'C4 triple over the mismatching live arrangement: refused, window untouched' $r.Out
      }

      # without -Handle the tool may only pick the configured exe (the fake one, not running) - never the real game
      $pre = @(Get-GameProcesses $fakeExe -RequirePathMatch)
      if ($pre.Count -eq 0) {
        $r = Invoke-Tool 'x4cockpit3.ps1' @('-Preset', 'single', '-NoActivate', '-SettingsFile', $sf)
        Assert ($r.Code -eq 1 -and $r.Out -match 'no running game window found') 'C5 no -Handle: only the configured exe is eligible (real game ignored)' $r.Out
      } else { Skip 'C5' 'a process matches the fake exe path' }

      $r = Invoke-Tool 'diag\x4winprobe.ps1' @('-Experiments', '-Handle', $hs, '-SettingsFile', $sf, '-LogDir', (Join-Path $run 'probe'))
      $w = Get-WinInfo $hw
      Assert ($r.Code -eq 0 -and $r.Out -match 'E4 SetWindowPos target rect -> returned True, call took \d+ ms, CHANGED' -and $w.X -eq $w0.X -and $w.W -eq $w0.W -and $w.Style -eq $w0.Style) 'C6 probe on a cooperative window: E4 changes it, original state put back' $r.Out
    }

    # a window that enforces its own rectangle/style, like X4 9.00 did in the live test
    $hf2 = Join-Path $run 'dummy-enforce.hwnd'
    $dp2 = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$(Join-Path $here 'dummywin.ps1')`"", '-HandleFile', "`"$hf2`"", '-Seconds', '90', '-Enforce') -WindowStyle Hidden -PassThru
    $script:started += $dp2.Id
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while (-not (Test-Path -LiteralPath $hf2) -and $sw.Elapsed.TotalSeconds -lt 30) { Start-Sleep -Milliseconds 200 }
    if (-not (Test-Path -LiteralPath $hf2)) { Assert $false 'C7 enforcing dummy window started' }
    else {
      $hs2 = (Get-Content -LiteralPath $hf2 -Raw).Trim(); $hw2 = ConvertTo-Hwnd $hs2; $e0 = Get-WinInfo $hw2
      $r = Invoke-Tool 'x4cockpit3.ps1' @('-Preset', 'single', '-Handle', $hs2, '-NoActivate', '-ZBottom', '-SettingsFile', $sf)
      $w = Get-WinInfo $hw2
      Assert ($r.Code -eq 3 -and $r.Out -match 'REFUSED BY THE APPLICATION' -and $r.Out -notmatch 'Applied' -and $w.X -eq $e0.X -and $w.W -eq $e0.W -and $w.Style -eq $e0.Style) 'C7 window that keeps its own rect: reported as REFUSED, exit 3' $r.Out
      Assert (-not (Test-Path -LiteralPath (Get-WindowStatePath $st $hw2))) 'C7 no stale restore state left behind'
      $r = Invoke-Tool 'diag\x4winprobe.ps1' @('-Experiments', '-Handle', $hs2, '-SettingsFile', $sf, '-LogDir', (Join-Path $run 'probe'))
      Assert ($r.Code -eq 0 -and $r.Out -match 'E4 SetWindowPos target rect -> returned True, call took \d+ ms, UNCHANGED' -and $r.Out -match 'E8 SetWindowLongPtr[^\n]*UNCHANGED') 'C8 probe on the enforcing window: moves and style change reported UNCHANGED' $r.Out
    }
  }
} catch {
  $script:fail++; $script:failed += "unexpected error: $($_.Exception.Message) at $($_.InvocationInfo.PositionMessage)"
  Write-Host "ERROR: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)"
} finally {
  foreach ($id in $script:started) { Stop-Process -Id $id -ErrorAction SilentlyContinue }
}

Write-Host ''
Write-Host ("RESULT: {0} passed, {1} failed, {2} skipped   (work dir: {3})" -f $script:pass, $script:fail, $script:skip, $run)
foreach ($f in $script:failed) { Write-Host "  failed: $f" }
if ($script:fail -gt 0) { exit 1 } else { exit 0 }
