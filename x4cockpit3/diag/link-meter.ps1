<#
link-meter.ps1 - continuous, PASSIVE meter of what the USB-C dock link carries (version 2, 2026-11-25).

It makes no driver test and sets nothing. It uses only:
  * Windows' DisplayConfig query (the same call keep-dells.ps1 makes every 5 s),
  * a PnP presence query of the dock's USB devices,
  * the System / UcmUcsiCx event logs.
No CDS_TEST, no NVAPI, no DDC/CI (version 1 asked the driver with CDS_TEST every minute; that is off unless
-TestEvery is given).

Every -Every seconds (default 2) it reads every monitor on the dock (tech = DP-external): resolution, refresh,
pixel clock, colour encoding, and the data rate that signal needs. The sum is what the dock link carries.
  link_floor  = the slowest link that can carry this sum: 'HBR2x2' (needs more than 4.32 Gbit/s, so the link is
                on its fast rate) or 'HBRx2-ok' (fits the slow 4.32 Gbit/s link too, so the rate is not provable).
Every 30 s: dock USB2 hub (214B:7250), dock USB3 hub (05E3:0625), dock inner hub (05E3:0610 ok / failed / none).
Every 60 s: new error events (nvlddmkm, UcmUcsiCx, Kernel-PnP, WHEA, USBHUB3, Kernel-Power 41).
A row is written when anything changes, and every 30 s as a heartbeat (a gap in the rows = PC frozen / off).

State: FULL = both dock monitors at 1920x1080 or more, DEGRADED = both there but lower, ONE, NONE.

  link-meter.ps1            run in this window (Ctrl+C stops)
  link-meter.ps1 -Once      print one sample and exit (writes nothing)
  link-meter.ps1 -Report    statistics from state\link-meter.csv   (-Hours 24 = only the last 24 h)
  link-meter.ps1 -Stop      stop the background copy
Output: state\link-meter.csv (';'-separated), state\link-meter.pid
#>
param([int]$Every = 2, [int]$TestEvery = 0, [switch]$Once, [switch]$Report, [switch]$Stop, [double]$Hours = 0)
$ErrorActionPreference = 'Continue'
[Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::InvariantCulture
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$state = Join-Path (Split-Path -Parent $here) 'state'
if (-not (Test-Path $state)) { New-Item -ItemType Directory -Force $state | Out-Null }
$csv = Join-Path $state 'link-meter.csv'
$pidFile = Join-Path $state 'link-meter.pid'
$head = 'time;state;n_dock;total_gbit;link_floor;monitors;usb2;usb3;inner_hub;events'
$f = 'yyyy-MM-dd HH:mm:ss'
$slowLink = 4.32   # 2 lanes x HBR (2.7 Gbit/s) x 0.8

if ($Stop) {
    if (Test-Path $pidFile) { $p = [int](Get-Content $pidFile); Stop-Process -Id $p -ErrorAction SilentlyContinue; Remove-Item $pidFile -ErrorAction SilentlyContinue; "stopped pid $p" } else { 'not running' }
    exit 0
}

if ($Report) {
    if (-not (Test-Path $csv)) { 'no data yet'; exit 1 }
    $rows = @(Import-Csv -LiteralPath $csv -Delimiter ';')
    if ($Hours -gt 0) { $from = (Get-Date).AddHours(-$Hours); $rows = @($rows | Where-Object { [datetime]::ParseExact($_.time, $f, $null) -ge $from }) }
    if ($rows.Count -lt 2) { 'too little data'; exit 1 }
    $dur = @{}; $fast = 0.0; $obs = 0.0; $gaps = New-Object System.Collections.Generic.List[string]; $trans = New-Object System.Collections.Generic.List[string]
    for ($i = 0; $i -lt $rows.Count - 1; $i++) {
        $a = [datetime]::ParseExact($rows[$i].time, $f, $null); $b = [datetime]::ParseExact($rows[$i + 1].time, $f, $null)
        $d = ($b - $a).TotalSeconds
        if ($d -gt 90) { $gaps.Add(("{0} -> {1}  ({2:N0} min not measured: PC off / frozen / meter stopped)" -f $rows[$i].time, $rows[$i + 1].time, ($d / 60))); continue }
        $dur[$rows[$i].state] = [double]$dur[$rows[$i].state] + $d; $obs += $d
        if ($rows[$i].link_floor -eq 'HBR2x2') { $fast += $d }
        if ($rows[$i + 1].state -ne $rows[$i].state) { $trans.Add(("{0}  {1} -> {2}   {3}" -f $rows[$i + 1].time, $rows[$i].state, $rows[$i + 1].state, $rows[$i + 1].monitors)) }
    }
    if ($obs -le 0) { 'too little data'; exit 1 }
    $tot = @($rows | ForEach-Object { [double]$_.total_gbit })
    "measured: {0} .. {1}  ({2:N1} h, {3} rows)" -f $rows[0].time, $rows[-1].time, ($obs / 3600), $rows.Count
    foreach ($k in 'FULL', 'DEGRADED', 'ONE', 'NONE') { if ($dur.ContainsKey($k)) { "  {0,-9} {1,6:N1} %   {2:N1} min" -f $k, (100 * $dur[$k] / $obs), ($dur[$k] / 60) } }
    "carried now: {0:N2} Gbit/s   min {1:N2}   max {2:N2}" -f $tot[-1], ($tot | Measure-Object -Minimum).Minimum, ($tot | Measure-Object -Maximum).Maximum
    "link provably on the fast rate (more than $slowLink Gbit/s carried): {0:N1} % of the time" -f (100 * $fast / $obs)
    $u = @($rows | Where-Object { $_.usb3 -ne '' })
    "dock USB3 hub present in {0} of {1} rows; inner hub failed in {2}" -f @($u | Where-Object { $_.usb3 -eq '1' }).Count, $u.Count, @($u | Where-Object { $_.inner_hub -eq 'failed' }).Count
    $ev = @($rows | Where-Object { $_.events })
    "rows with new error events: $($ev.Count)"; $ev | Select-Object -Last 15 | ForEach-Object { "  {0}  {1}" -f $_.time, $_.events }
    "gaps: $($gaps.Count)"; $gaps | Select-Object -Last 10 | ForEach-Object { "  $_" }
    "state changes: $($trans.Count)"; $trans | Select-Object -Last 30 | ForEach-Object { "  $_" }
    exit 0
}

if (-not ('LinkProbe' -as [type])) { Add-Type -TypeDefinition (Get-Content -Raw -LiteralPath (Join-Path $here 'LinkProbe.cs')) }

function Get-Dock {
    $list = @(); $cur = $null
    foreach ($l in [LinkProbe]::DisplayConfigReport()) {
        if ($l -match '^\s*ACTIVE (\\\\\.\\DISPLAY\d+) .*\| (\S+) .*tech=(\S+)') { $cur = [ordered]@{ Dev = $Matches[1]; Code = $Matches[2]; Tech = $Matches[3]; W = 0; H = 0; Hz = 0.0; Mhz = 0.0; Enc = 'RGB'; Bpc = 8 }; $list += $cur; continue }
        if ($l -match '^\s*(TARGET|QueryDisplayConfig\(ALL)') { $cur = $null; continue }
        if (-not $cur) { continue }
        if ($l -match 'signal: active (\d+)x(\d+) .*pixelclock ([\d.]+) MHz\s+vsync ([\d.]+) Hz') { $cur.W = [int]$Matches[1]; $cur.H = [int]$Matches[2]; $cur.Mhz = [double]$Matches[3]; $cur.Hz = [double]$Matches[4] }
        elseif ($l -match 'color: .*encoding=(\S+) bpc=(\d+)') { $cur.Enc = $Matches[1]; $cur.Bpc = [int]$Matches[2] }
    }
    @($list | Where-Object { $_.Tech -eq 'DP-external' } | Sort-Object { $_.Code } | ForEach-Object {
        $mult = switch -Regex ($_.Enc) { '422' { 2.0 } '420' { 1.5 } default { 3.0 } }
        [pscustomobject]@{ Dev = $_.Dev; Code = $_.Code; W = $_.W; H = $_.H; Hz = $_.Hz; Mhz = $_.Mhz; Enc = $_.Enc; Gbit = [math]::Round($_.Mhz * $mult * $_.Bpc / 1000, 2) } })
}
function Get-Usb {
    $d = @(Get-CimInstance Win32_PnPEntity -Filter "DeviceID LIKE 'USB\\VID_214B&PID_7250%' OR DeviceID LIKE 'USB\\VID_05E3&PID_06%' OR DeviceID LIKE 'USB\\VID_0000&PID_000%'" -ErrorAction SilentlyContinue)
    $u2 = [int][bool]@($d | Where-Object { $_.DeviceID -like '*VID_214B*' }).Count
    $u3 = [int][bool]@($d | Where-Object { $_.DeviceID -like '*PID_0625*' }).Count
    $inner = if (@($d | Where-Object { $_.DeviceID -like '*PID_0610*' }).Count) { 'ok' } elseif (@($d | Where-Object { $_.DeviceID -like '*VID_0000*' }).Count) { 'failed' } else { 'none' }
    return @($u2, $u3, $inner)
}
function Get-Events([datetime]$since) {
    $out = @()
    $sys = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; StartTime = $since; Level = 1, 2, 3 } -ErrorAction SilentlyContinue | Where-Object { $_.ProviderName -match 'nvlddmkm|Kernel-PnP|WHEA|USBHUB3|USBXHCI|Kernel-Power|Ucm' })
    $ucsi = @(Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-USB-UCMUCSICX/Operational'; StartTime = $since; Level = 1, 2, 3 } -ErrorAction SilentlyContinue)
    foreach ($g in (@($sys) + @($ucsi) | Group-Object { ($_.ProviderName -replace 'Microsoft-Windows-', '') + '#' + $_.Id })) { $out += ('{0}x{1}' -f $g.Name, $g.Count) }
    return ($out -join ' ')
}
function Get-Sample {
    $dock = @(Get-Dock)
    $total = [math]::Round((($dock | Measure-Object -Property Gbit -Sum).Sum) + 0, 2)
    $ok = @($dock | Where-Object { $_.W -ge 1920 -and $_.H -ge 1080 }).Count
    $st = if ($dock.Count -ge 2 -and $ok -eq $dock.Count) { 'FULL' } elseif ($dock.Count -ge 2) { 'DEGRADED' } elseif ($dock.Count -eq 1) { 'ONE' } else { 'NONE' }
    $floor = if ($dock.Count -eq 0) { '-' } elseif ($total -gt $slowLink) { 'HBR2x2' } else { 'HBRx2-ok' }
    $mon = ($dock | ForEach-Object { "{0}={1}x{2}@{3:N0}/{4}/{5}G" -f $_.Code, $_.W, $_.H, $_.Hz, $_.Enc, $_.Gbit }) -join ' '
    return [pscustomobject]@{ State = $st; N = $dock.Count; Total = $total; Floor = $floor; Mon = $mon; Dock = $dock }
}

if ($Once) {
    $s = Get-Sample; $u = Get-Usb
    "{0}  {1}  {2} dock monitor(s)  {3:N2} Gbit/s  link_floor={4}" -f (Get-Date).ToString($f), $s.State, $s.N, $s.Total, $s.Floor
    "  $($s.Mon)"
    "  dock USB2 hub={0}  USB3 hub={1}  inner hub={2}" -f $u[0], $u[1], $u[2]
    "  error events, last 60 min: " + (Get-Events (Get-Date).AddMinutes(-60))
    exit 0
}

# ---------- one copy at a time ----------
$mx = New-Object System.Threading.Mutex($false, 'Local\x4cockpit3-link-meter'); $got = $false
try { $got = $mx.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $got = $true }
if (-not $got) { 'link-meter is already running'; exit 0 }
Set-Content -LiteralPath $pidFile -Value $PID

# version 1 wrote other columns: keep its file under another name
if ((Test-Path $csv) -and ((Get-Content -LiteralPath $csv -TotalCount 1) -replace '^﻿', '') -ne $head) { Move-Item -LiteralPath $csv -Destination (Join-Path $state ('link-meter-v1-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.csv')) }
if (-not (Test-Path $csv)) { Add-Content -LiteralPath $csv -Value $head -Encoding UTF8 }

$cds = $null
if ($TestEvery -gt 0) {
    Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public class LinkMeterCds {
 [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] public struct DEVMODE { [MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)] public string dmDeviceName; public short dmSpecVersion; public short dmDriverVersion; public short dmSize; public short dmDriverExtra; public int dmFields; public int dmPositionX; public int dmPositionY; public int dmDisplayOrientation; public int dmDisplayFixedOutput; public short dmColor; public short dmDuplex; public short dmYResolution; public short dmTTOption; public short dmCollate; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)] public string dmFormName; public short dmLogPixels; public int dmBitsPerPel; public int dmPelsWidth; public int dmPelsHeight; public int dmDisplayFlags; public int dmDisplayFrequency; public int a; public int b; public int c; public int d; public int e; public int f; public int g; public int h; }
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int ChangeDisplaySettingsEx(string dev, ref DEVMODE dm, IntPtr hwnd, int flags, IntPtr lp);
 public static int Test(string dev,int w,int h,int hz){ var dm=new DEVMODE(); dm.dmSize=(short)Marshal.SizeOf(typeof(DEVMODE)); dm.dmPelsWidth=w; dm.dmPelsHeight=h; dm.dmDisplayFrequency=hz; dm.dmBitsPerPel=32; dm.dmFields=0x40000|0x80000|0x100000|0x400000; return ChangeDisplaySettingsEx(dev, ref dm, IntPtr.Zero, 0x2, IntPtr.Zero); }
}
'@
    $cds = $true
}

Write-Host "link-meter: sample every $Every s, passive -> $csv   (Ctrl+C stops)"
$lastKey = ''; $lastRow = [datetime]::MinValue; $lastUsb = [datetime]::MinValue; $lastEv = Get-Date; $lastTest = Get-Date
$usb = @('', '', ''); $usbKey = ''
while ($true) {
    $now = Get-Date
    try {
        $s = Get-Sample
        $events = ''; $extra = ''
        if (($now - $lastUsb).TotalSeconds -ge 30) { $usb = Get-Usb; $lastUsb = $now }
        if (($now - $lastEv).TotalSeconds -ge 60) { $events = Get-Events $lastEv; $lastEv = $now }
        if ($cds -and ($now - $lastTest).TotalSeconds -ge $TestEvery) { $lastTest = $now; $extra = ' test:' + (($s.Dock | ForEach-Object { "{0}={1}" -f $_.Code, [LinkMeterCds]::Test($_.Dev, 1920, 1080, 60) }) -join ',') }
        $key = "{0}|{1}|{2}|{3}" -f $s.State, $s.Mon, ($usb -join ','), $s.Floor
        if ($key -ne $lastKey -or $events -or $extra -or ($now - $lastRow).TotalSeconds -ge 30) {
            Add-Content -LiteralPath $csv -Value ("{0};{1};{2};{3};{4};{5};{6};{7};{8};{9}" -f $now.ToString($f), $s.State, $s.N, $s.Total, $s.Floor, $s.Mon, $usb[0], $usb[1], $usb[2], ($events + $extra).Trim()) -Encoding UTF8
            if ($key -ne $lastKey -or $events) { Write-Host ("{0}  {1,-8} {2,5:N2} Gbit/s  {3,-8}  {4}  usb3={5} inner={6}  {7}" -f $now.ToString('HH:mm:ss'), $s.State, $s.Total, $s.Floor, $s.Mon, $usb[1], $usb[2], $events) }
            $lastKey = $key; $lastRow = $now
        }
    } catch { Write-Host ("{0}  sample failed: {1}" -f $now.ToString('HH:mm:ss'), $_.Exception.Message) }
    Start-Sleep -Seconds $Every
}
