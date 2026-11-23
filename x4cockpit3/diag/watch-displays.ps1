<#
watch-displays.ps1 - READ-ONLY continuous log of everything that connects, disconnects or changes:
  monitors (connected / part of the desktop / mode / position), USB devices (present + status),
  and new warnings/errors of the graphics driver, USB and Type-C (UCSI) in the System event log.
Writes only when something changes: state\watch-displays.log (one timestamped line per change).

Since 2026-11-23 it is also the dropout listener: every time the dock Dells lose their picture it stores
one record with the circumstances in state\dock-events.jsonl (what changed on USB in the 2 minutes before,
mains/battery, power plan, GPU temperature and load, is the game running, last user input, system events),
one record when the picture is back (how long it was dark, did the dock re-enumerate), a heartbeat every
5 minutes and a record for every sleep/stall gap. diag\dropout-stats.ps1 turns that file into statistics.
It changes nothing on the machine: it only reads.

Start:  powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File diag\watch-displays.ps1
Stop :  diag\watch-displays.ps1 -Stop
#>
param([int]$EverySeconds = 3, [int]$ExpectDells = 2, [int]$HeartbeatMinutes = 5, [switch]$Stop, [string]$SelfTest = '')
$ErrorActionPreference = 'Continue'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$stateDir = Join-Path (Split-Path -Parent $here) 'state'
if (-not (Test-Path $stateDir)) { New-Item -ItemType Directory -Force $stateDir | Out-Null }
$log = Join-Path $stateDir 'watch-displays.log'
$evt = Join-Path $stateDir 'dock-events.jsonl'
$pidFile = Join-Path $stateDir 'watch-displays.pid'
if ($Stop) {
    if (Test-Path $pidFile) { $p = [int](Get-Content $pidFile); $proc = Get-CimInstance Win32_Process -Filter "ProcessId=$p" -ErrorAction SilentlyContinue
        if ($proc -and $proc.CommandLine -match 'watch-displays') { Stop-Process -Id $p -Force; 'stopped' } else { 'not running' }; Remove-Item $pidFile -ErrorAction SilentlyContinue } else { 'not running' }
    exit 0
}
if ($SelfTest) { $evt = $SelfTest; $log = $SelfTest + '.log' }
else {
    $mutex = New-Object System.Threading.Mutex($false, 'Local\x4cockpit3-watch-displays')
    $got = $false; try { $got = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $got = $true }
    if (-not $got) { exit 0 }
    Set-Content -LiteralPath $pidFile -Value $PID
}
function Log($t) { Add-Content -LiteralPath $log -Value ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + '  ' + $t) -Encoding UTF8 }

# the same reader the fix-displays script uses (first Add-Type block of that file)
$src = Get-Content -Raw -LiteralPath (Join-Path (Split-Path -Parent $here) 'fix-displays.ps1')
$a = $src.IndexOf("Add-Type @'"); $b = $src.IndexOf("'@", $a)
Add-Type -TypeDefinition $src.Substring($a + 11, $b - $a - 11)

Add-Type -TypeDefinition (Get-Content -Raw -LiteralPath (Join-Path $here 'MonDdc.cs'))
Add-Type -AssemblyName System.Windows.Forms
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class WdUser {
    [StructLayout(LayoutKind.Sequential)] struct LII { public uint cb; public uint t; }
    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LII l);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    public static int IdleSeconds() { LII l = new LII(); l.cb = 8; if (!GetLastInputInfo(ref l)) return -1; return (int)(((uint)Environment.TickCount - l.t) / 1000); }
    public static int ForegroundPid() { uint p; GetWindowThreadProcessId(GetForegroundWindow(), out p); return (int)p; }
}
'@

$script:tick = 0; $script:pic = @{}; $script:picFresh = $false
function Snapshot {
    $s = @{}
    # what each monitor says about itself (picture / dark) - asked only every 10th round (about every 30 s)
    $script:picFresh = $false
    if (($script:tick++ % 10) -eq 0) {
        $script:pic = @{}
        try { foreach ($l in [MonDdc]::Read()) { $p = $l -split '\|'
            $script:pic["PICTURE monitor at $($p[0])"] = $(if ($p[1] -eq '1') { 'shows a picture' } elseif ($p[1] -eq '-1') { 'does not answer' } else { "DARK (power state $($p[1]))" }) + " input=$($p[2])" }
            $script:picFresh = $true } catch { }
    }
    foreach ($k in $script:pic.Keys) { $s[$k] = $script:pic[$k] }
    try {
        foreach ($line in [DispFix]::ActiveOutputs()) {
            $p = $line -split '\|', 3; $c = [DispFix]::Current($p[0]) -split '\|'
            if ($c.Count -ge 5) { $s["DESKTOP $($p[1]) [$($p[0] -replace '\\\\\.\\','')]"] = "$($c[0])x$($c[1])@$($c[2]) at $($c[3]),$($c[4])" }
        }
    } catch { $s['DESKTOP read error'] = $_.Exception.Message }
    try {
        $tech = @{}
        Get-CimInstance -Namespace root\wmi -ClassName WmiMonitorConnectionParams -ErrorAction Stop | ForEach-Object { $tech[$_.InstanceName] = [int]$_.VideoOutputTechnology }
        Get-CimInstance -Namespace root\wmi -ClassName WmiMonitorID -ErrorAction Stop | ForEach-Object {
            $t = $tech[$_.InstanceName]; $via = $(if ($t -eq 5) { 'laptop-hdmi' } elseif ($t -eq 10) { 'dock-dp' } elseif ($t -eq 11 -or $t -lt 0) { 'internal' } else { "tech$t" })
            $s["MONITOR $(($_.InstanceName -split '\\')[1]) ($via) $(($_.InstanceName -split '\\')[2])"] = "connected, active=$($_.Active)"
        }
    } catch { }
    try {
        Get-CimInstance Win32_PnPEntity -Filter "PNPDeviceID LIKE 'USB\\%'" -ErrorAction Stop | ForEach-Object {
            $s["USB $($_.PNPDeviceID)"] = "$($_.Name) | status=$($_.Status)" + $(if ($_.ConfigManagerErrorCode) { " error=$($_.ConfigManagerErrorCode)" } else { '' })
        }
    } catch { }
    $s
}

# ---------- dropout listener: structured records for the statistics ----------
function Emit([string]$type, $data) {
    $o = [ordered]@{ ts = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'); type = $type }
    foreach ($k in $data.Keys) { $o[$k] = $data[$k] }
    try { Add-Content -LiteralPath $evt -Value (([pscustomobject]$o) | ConvertTo-Json -Compress -Depth 6) -Encoding UTF8 } catch { Log "  ! could not write event record: $($_.Exception.Message)" }
}
# each Dell that is part of the desktop -> picture / dark / no-answer (its own answer over DDC)
function DellStates($s) {
    $r = [ordered]@{}
    foreach ($k in @($s.Keys | Sort-Object)) {
        if ($k -like 'DESKTOP DELD*') {
            $id = ($k -split ' ')[1]; $pos = ($s[$k] -split ' at ')[1]; $pk = "PICTURE monitor at $pos"
            if ($s.ContainsKey($pk)) { $v = $s[$pk]; $r[$id] = $(if ($v -like 'shows a picture*') { 'picture' } elseif ($v -like 'does not answer*') { 'no-answer' } else { 'dark' }) }
            else { $r[$id] = 'no-ddc' }
        }
    }
    $r
}
function StateOf($s) { $d = DellStates $s; $n = @($d.Values | Where-Object { $_ -eq 'picture' }).Count; @{ dells = $d; ok = ($n -ge $ExpectDells) } }
function DockFacts($s) {
    $k = @($s.Keys)
    [ordered]@{
        dockHub         = [bool]@($k -like '*VID_214B&PID_7250*').Count      # the dock's own USB2 hub = dock is attached
        ssHub           = [bool]@($k -like '*VID_05E3&PID_0625*').Count      # dock USB3 hub (2 video lanes + USB3); absent = USB2 only
        billboard       = [bool]@($k -like '*VID_2109&PID_0102*').Count
        dockAudio       = [bool]@($k -like '*VID_0C76&PID_153F*').Count
        portResetFailed = [bool]@($k -like '*VID_0000&PID_0001*').Count
        wdDrive         = [bool]@($k -like '*VID_7825&PID_A2A4*').Count
        usbStorage      = @($k | Where-Object { $s[$_] -like 'USB Mass Storage*' -or $s[$_] -like '*UAS*' -or $s[$_] -like '*SCSI*' } | ForEach-Object { ($_ -split ' ', 2)[1] })
    }
}
function Ctx {
    $c = [ordered]@{}
    try { $ps = [System.Windows.Forms.SystemInformation]::PowerStatus; $c.ac = "$($ps.PowerLineStatus)"; $c.battery = [int]($ps.BatteryLifePercent * 100) } catch { }
    try { $pl = (& powercfg /getactivescheme) -join ' '; if ($pl -match '\((.+)\)') { $c.plan = $Matches[1] } } catch { }
    try { $g = ((& nvidia-smi --query-gpu=temperature.gpu,utilization.gpu,power.draw,memory.used --format=csv,noheader,nounits 2>$null) | Select-Object -First 1) -split ',\s*'
        try { $c.gpuTemp = [int]$g[0] } catch { }; try { $c.gpuUtil = [int]$g[1] } catch { }; try { $c.gpuWatt = [double]$g[2] } catch { }; try { $c.gpuMemMB = [int]$g[3] } catch { } } catch { }
    try { $c.cpuLoad = [int](Get-CimInstance Win32_Processor | Measure-Object LoadPercentage -Average).Average } catch { }
    try { $x = Get-Process X4 -ErrorAction SilentlyContinue | Select-Object -First 1; $c.x4 = [bool]$x; if ($x) { $c.x4Minutes = [int]((Get-Date) - $x.StartTime).TotalMinutes } } catch { }
    try { $c.idleSec = [WdUser]::IdleSeconds(); $fp = [WdUser]::ForegroundPid(); if ($fp) { $c.foreground = "$((Get-Process -Id $fp -ErrorAction SilentlyContinue).ProcessName)" } } catch { }
    try { $c.uptimeMin = [int]((Get-Date) - (Get-CimInstance Win32_OperatingSystem).LastBootUpTime).TotalMinutes } catch { }
    $c
}
function SysEvents($from) {
    try {
        @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; StartTime = $from } -ErrorAction SilentlyContinue |
            Where-Object { $_.ProviderName -match 'Kernel-Power|Power-Troubleshooter|UserModePowerService|Ucm|UCSI|nvlddmkm|Display|USB|Kernel-PnP|WHEA|Kernel-Boot|ACPI' -or $_.Level -eq 1 -or $_.Level -eq 2 } |
            Sort-Object TimeCreated | Select-Object -Last 25 | ForEach-Object {
                $m = ($_.Message -split "`r?`n")[0]; if ($m -and $m.Length -gt 160) { $m = $m.Substring(0, 160) }
                "$($_.TimeCreated.ToString('HH:mm:ss')) $($_.ProviderName) id=$($_.Id) L$($_.Level): $m" })
    } catch { @() }
}
$script:recent = New-Object System.Collections.ArrayList
function Note($line) {
    Log $line
    [void]$script:recent.Add([pscustomobject]@{ t = Get-Date; s = $line.Trim() })
    while ($script:recent.Count -gt 600) { $script:recent.RemoveAt(0) }
}
function RecentSince($t) { @($script:recent | Where-Object { $_.t -ge $t } | ForEach-Object { $_.t.ToString('HH:mm:ss') + ' ' + $_.s } | Select-Object -Last 60) }
function DropoutRecord($s, $st, $lastGood, $okSince, $t) {
    $from = $lastGood.AddSeconds(-120)
    $gapAgo = -1; if ($script:lastGap -and ($t - $script:lastGap).TotalSeconds -lt 180) { $gapAgo = [int]($t - $script:lastGap).TotalSeconds }
    [ordered]@{
        lastGood      = $lastGood.ToString('yyyy-MM-dd HH:mm:ss')          # last reading with a picture on every Dell
        heldSec       = $(if ($okSince) { [int]($lastGood - $okSince).TotalSeconds } else { -1 })
        dells         = $st.dells
        dock          = (DockFacts $s)
        afterGapSec   = $gapAgo                                             # >= 0: a sleep/stall gap ended that many seconds ago
        recentChanges = @(RecentSince $from)                                # everything that changed from 2 minutes before
        sysEvents     = @(SysEvents $from)
        ctx           = (Ctx)
    }
}
function RecoveryRecord($s, $st, $downSince, $darkFrom, $t) {
    $ch = @(); if ($darkFrom) { $ch = @(RecentSince $darkFrom) }
    [ordered]@{
        darkSec          = $(if ($downSince) { [int]($t - $downSince).TotalSeconds } else { -1 })
        dells            = $st.dells
        dock             = (DockFacts $s)
        dockReenumerated = [bool]@(@($ch) -match '[+-] USB .*(VID_214B&PID_7250|VID_2109&PID_0102)').Count   # true = replug or dock reset; false = came back by itself
        changesWhileDark = @($ch)
        sysEvents        = @(SysEvents $(if ($darkFrom) { $darkFrom } else { $t.AddMinutes(-3) }))
        ctx              = (Ctx)
    }
}

Log "===== watch started (pid $PID, every $EverySeconds s) ====="
$prev = Snapshot
foreach ($k in ($prev.Keys | Sort-Object)) { Log ("  = $k : $($prev[$k])") }
$st = StateOf $prev
$t = Get-Date; $okSince = $null; $downSince = $null; $darkFrom = $null; $lastGood = $null; $pending = $false; $script:lastGap = $null
if ($st.ok) { $state = 'ok'; $okSince = $t; $lastGood = $t } else { $state = 'down'; $downSince = $t; $darkFrom = $t }
Emit 'start' ([ordered]@{ pid = $PID; state = $state; dells = $st.dells; dock = (DockFacts $prev); ctx = (Ctx) })
if ($SelfTest) {
    Note '  + USB USB\VID_TEST&PID_TEST\1 : selftest line | status=OK'
    Emit 'dropout' (DropoutRecord $prev $st $t.AddSeconds(-30) $t.AddMinutes(-90) $t)
    Emit 'recovery' (RecoveryRecord $prev $st $t.AddSeconds(-45) $t.AddSeconds(-75) $t)
    Emit 'heartbeat' ([ordered]@{ state = $state; dells = $st.dells; dock = (DockFacts $prev); ctx = (Ctx) })
    Emit 'gap' ([ordered]@{ seconds = 1234 })
    'selftest written'; exit 0
}
$lastEvt = Get-Date; $lastBeat = Get-Date; $lastLoop = Get-Date
while ($true) {
    Start-Sleep -Seconds $EverySeconds
    $t = Get-Date; $gap = ($t - $lastLoop).TotalSeconds; $lastLoop = $t
    if ($gap -gt 45) {
        Log "  # GAP of $([int]$gap) s (sleep / hibernate / stall)"
        Emit 'gap' ([ordered]@{ seconds = [int]$gap }); $script:lastGap = $t; $script:tick = 0
    }
    $now = Snapshot
    foreach ($k in ($now.Keys | Sort-Object)) {
        if (-not $prev.ContainsKey($k)) { Note ("  + $k : $($now[$k])") }
        elseif ($prev[$k] -ne $now[$k]) { Note ("  ~ $k : $($prev[$k])  ->  $($now[$k])") }
    }
    foreach ($k in ($prev.Keys | Sort-Object)) { if (-not $now.ContainsKey($k)) { Note ("  - $k (was: $($prev[$k]))") } }
    $prev = $now

    if ($script:picFresh) {
        $st = StateOf $now
        if ($st.ok) {
            $pending = $false
            if ($state -ne 'ok') {
                $rec = RecoveryRecord $now $st $downSince $darkFrom $t
                Log "  # RECOVERED: picture on every Dell again after $($rec.darkSec) s (dock re-enumerated: $($rec.dockReenumerated))"
                Emit 'recovery' $rec
                $state = 'ok'; $okSince = $t; $downSince = $null; $darkFrom = $null
            }
            $lastGood = $t
        }
        elseif ($state -eq 'ok') {
            # one bad reading can be a missed DDC answer: read again on the next round before calling it a dropout
            if (-not $pending) { $pending = $true; $script:tick = 0 }
            else {
                $pending = $false
                $rec = DropoutRecord $now $st $lastGood $okSince $t
                Log "  # DROPOUT: $(($st.dells.Keys | ForEach-Object { "$_=$($st.dells[$_])" }) -join ' ') after $($rec.heldSec) s of picture"
                Emit 'dropout' $rec
                $state = 'down'; $downSince = $t; $darkFrom = $lastGood
            }
        }
    }
    if (($t - $lastBeat).TotalMinutes -ge $HeartbeatMinutes) {
        $lastBeat = $t
        Emit 'heartbeat' ([ordered]@{ state = $state; dells = (DellStates $now); dock = (DockFacts $now); ctx = (Ctx) })
    }
    try {
        $since = $lastEvt; $lastEvt = Get-Date
        Get-WinEvent -FilterHashtable @{ LogName = 'System'; StartTime = $since; Level = 1, 2, 3 } -ErrorAction SilentlyContinue |
            Where-Object { $_.ProviderName -match 'nvlddmkm|Display|Ucm|UCSI|USB|Kernel-PnP|amdkmdag|WHEA' } | Sort-Object TimeCreated | ForEach-Object {
                $m = ($_.Message -split "`r?`n")[0]; if ($m.Length -gt 200) { $m = $m.Substring(0, 200) }
                Log ("  ! EVENT $($_.TimeCreated.ToString('HH:mm:ss')) $($_.ProviderName) id=$($_.Id) $($_.LevelDisplayName): $m")
            }
    } catch { }
}
