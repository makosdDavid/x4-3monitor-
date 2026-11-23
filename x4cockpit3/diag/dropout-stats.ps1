<#
dropout-stats.ps1 - statistics from the records of diag\watch-displays.ps1 (state\dock-events.jsonl).
READ-ONLY: reads the event file (and the old text log for the history), prints a Hungarian report and
saves the same text to state\dropout-report.txt.
Run:  powershell -NoProfile -ExecutionPolicy Bypass -File diag\dropout-stats.ps1
#>
param([string]$Events = '', [switch]$NoSave)
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$stateDir = Join-Path (Split-Path -Parent $here) 'state'
$isDefault = -not $Events
if ($isDefault) { $Events = Join-Path $stateDir 'dock-events.jsonl' }
if (-not (Test-Path -LiteralPath $Events)) { "Nincs még eseményfájl: $Events"; exit 1 }

$recs = New-Object System.Collections.ArrayList
foreach ($line in (Get-Content -LiteralPath $Events -Encoding UTF8)) {
    if (-not $line.Trim()) { continue }
    try {
        $r = $line | ConvertFrom-Json
        $r | Add-Member -NotePropertyName t -NotePropertyValue ([datetime]::ParseExact($r.ts, 'yyyy-MM-dd HH:mm:ss', $null))
        [void]$recs.Add($r)
    } catch { }
}
$recs = @($recs | Sort-Object t)
if (-not $recs.Count) { 'Az eseményfájl üres.'; exit 1 }

function Dur($s) {
    if ($null -eq $s -or $s -lt 0) { return '?' }
    if ($s -lt 90) { return "$([int]$s) mp" }
    if ($s -lt 5400) { return "$([int][math]::Round($s / 60)) p" }
    $h = [math]::Floor($s / 3600); $m = [int][math]::Round(($s - $h * 3600) / 60)
    return "$h ó $m p"
}
function Median($a) {
    $a = @($a | Sort-Object); $n = $a.Count
    if (-not $n) { return $null }
    if ($n % 2) { return $a[[int](($n - 1) / 2)] }
    return ($a[[int]($n / 2) - 1] + $a[[int]($n / 2)]) / 2
}
function Hours($s) { [math]::Round($s / 3600, 1) }
function Rate($n, $sec) { if ($sec -lt 600) { return 'túl kevés megfigyelt idő' }; return ('{0:0.00} / óra' -f ($n / ($sec / 3600))) }

# what was visible around a dropout. Cause and effect cannot be separated inside the ~30 s detection window,
# so the labels say what happened TOGETHER with the dropout, in this order of precedence.
function Trigger($d) {
    $rc = @($d.recentChanges); $ev = @($d.sysEvents)
    if (@($rc -match ' \+ USB .*VID_7825&PID_A2A4').Count) { return 'WD lemez bedugása' }
    if (($null -ne $d.afterGapSec -and $d.afterGapSec -ge 0) -or @($ev -match 'Power-Troubleshooter').Count) { return 'ébredés alvásból' }
    if (@($ev -match 'Kernel-Power id=105|UserModePowerService id=12').Count) { return 'tápváltás / energiaséma-váltás' }
    if (@($rc -match ' [+-] USB .*(VID_05E3&PID_0625|VID_0000&PID_0001|VID_214B&PID_7250|VID_2109&PID_0102|VID_0C76&PID_153F)').Count) { return 'a dokkoló USB-je is újraindult' }
    if (@($rc -match ' [+-] USB ' -notmatch 'VID_046D').Count) { return 'más USB-eszköz ki/be' }
    if ($d.dock -and $d.dock.wdDrive) { return 'WD lemez csatlakoztatva volt' }
    return 'nincs látható kiváltó'
}

$obs = @{ ok = 0.0; down = 0.0; okX4 = 0.0; okNoX4 = 0.0; okSS = 0.0; okNoSS = 0.0 }
$state = $null; $x4 = $false; $ss = $false
$drops = New-Object System.Collections.ArrayList; $open = $null
$gaps = 0; $gapSec = 0; $baseTemp = New-Object System.Collections.ArrayList
for ($i = 0; $i -lt $recs.Count; $i++) {
    $r = $recs[$i]
    switch ($r.type) {
        'start' {
            if ($r.state -eq 'ok' -and $open) { $open.back = 'nem tudni (a naplózó közben nem futott)'; $open = $null }
            if ($r.state -eq 'down' -and -not $open) { $open = [pscustomobject]@{ rec = $null; t = $r.t; trigger = ''; darkSec = $null; back = '' } }
            $state = $r.state
        }
        'heartbeat' { $state = $r.state; if ($r.state -eq 'ok' -and $r.ctx -and $null -ne $r.ctx.gpuTemp) { [void]$baseTemp.Add([int]$r.ctx.gpuTemp) } }
        'dropout' {
            $d = [pscustomobject]@{ rec = $r; t = $r.t; trigger = (Trigger $r); darkSec = $null; back = 'még sötét / nincs adat'; x4 = [bool]($r.ctx -and $r.ctx.x4); ss = [bool]($r.dock -and $r.dock.ssHub) }
            [void]$drops.Add($d); $open = $d; $state = 'down'
        }
        'recovery' {
            if ($open) {
                $open.darkSec = ($r.t - $open.t).TotalSeconds
                $open.back = $(if ($r.dockReenumerated) { 'dokkoló újradugva / újraindult' } else { 'magától' })
                $open = $null
            }
            $state = 'ok'
        }
        'gap' { $gaps++; $gapSec += [int]$r.seconds }
    }
    if ($r.ctx -and $null -ne $r.ctx.x4) { $x4 = [bool]$r.ctx.x4 }
    if ($r.dock -and $null -ne $r.dock.ssHub) { $ss = [bool]$r.dock.ssHub }
    if ($i -lt $recs.Count - 1) {
        $n = $recs[$i + 1]; $dt = ($n.t - $r.t).TotalSeconds
        if ($dt -gt 0 -and $dt -le 400 -and $n.type -ne 'gap') {
            if ($state -eq 'ok') {
                $obs.ok += $dt
                if ($x4) { $obs.okX4 += $dt } else { $obs.okNoX4 += $dt }
                if ($ss) { $obs.okSS += $dt } else { $obs.okNoSS += $dt }
            } elseif ($state -eq 'down') { $obs.down += $dt }
        }
    }
}

$o = New-Object System.Collections.ArrayList
function P($s) { [void]$o.Add([string]$s) }
$total = $obs.ok + $obs.down; $nd = $drops.Count
P "DOKKOLÓ-KIESÉSEK STATISZTIKÁJA   (készült: $((Get-Date).ToString('yyyy-MM-dd HH:mm')))"
P "Naplózott időszak: $($recs[0].ts)  –  $($recs[$recs.Count - 1].ts)"
P "Megfigyelt idő (a gép ébren volt, a naplózó futott): $(Dur $total)"
if ($total -gt 0) {
    P ("  mindkét Dellen volt kép: {0}  ({1:0} %)" -f (Dur $obs.ok), (100 * $obs.ok / $total))
    P ("  legalább az egyik sötét:  {0}  ({1:0} %)" -f (Dur $obs.down), (100 * $obs.down / $total))
}
P "Alvás / szünet a naplóban: $gaps alkalom, összesen $(Dur $gapSec)"
P ''
P "KIESÉSEK SZÁMA: $nd"
if ($nd -and $obs.ok -ge 600) { P "  átlagosan: $(Rate $nd $obs.ok) (a képes időre vetítve)" }
$held = @($drops | Where-Object { $_.rec.heldSec -ge 0 } | ForEach-Object { [double]$_.rec.heldSec })
if ($held.Count) { P "  Meddig bírta kiesés előtt:  legrövidebb $(Dur ($held | Measure-Object -Minimum).Minimum), medián $(Dur (Median $held)), leghosszabb $(Dur ($held | Measure-Object -Maximum).Maximum)" }
$dark = @($drops | Where-Object { $null -ne $_.darkSec } | ForEach-Object { [double]$_.darkSec })
if ($dark.Count) { P "  Meddig volt sötét:          legrövidebb $(Dur ($dark | Measure-Object -Minimum).Minimum), medián $(Dur (Median $dark)), leghosszabb $(Dur ($dark | Measure-Object -Maximum).Maximum)" }
if ($nd) {
    P ''
    P 'HOGYAN JÖTT VISSZA'
    $drops | Group-Object back | Sort-Object Count -Descending | ForEach-Object { P ("  {0,3} db  {1}" -f $_.Count, $_.Name) }
    P ''
    P 'MI TÖRTÉNT VELE EGYÜTT (a kiesés előtti 2 percben)'
    $drops | Group-Object trigger | Sort-Object Count -Descending | ForEach-Object { P ("  {0,3} db  {1}" -f $_.Count, $_.Name) }
    P ''
    P 'A JÁTÉK (X4) SZERINT'
    $nx = @($drops | Where-Object { $_.x4 }).Count
    P ("  X4 futott:      {0,3} kiesés, {1} óra képes idő  ->  {2}" -f $nx, (Hours $obs.okX4), (Rate $nx $obs.okX4))
    P ("  X4 nem futott:  {0,3} kiesés, {1} óra képes idő  ->  {2}" -f ($nd - $nx), (Hours $obs.okNoX4), (Rate ($nd - $nx) $obs.okNoX4))
    P ''
    P 'A DOKKOLÓ USB-MÓDJA SZERINT (USB3 hub látszik = 2 sáv megy a képre; nem látszik = 4 sáv)'
    $ns = @($drops | Where-Object { $_.ss }).Count
    P ("  USB3 hub látszott:      {0,3} kiesés, {1} óra  ->  {2}" -f $ns, (Hours $obs.okSS), (Rate $ns $obs.okSS))
    P ("  USB3 hub nem látszott:  {0,3} kiesés, {1} óra  ->  {2}" -f ($nd - $ns), (Hours $obs.okNoSS), (Rate ($nd - $ns) $obs.okNoSS))
    P ''
    $dt = @($drops | Where-Object { $_.rec.ctx -and $null -ne $_.rec.ctx.gpuTemp } | ForEach-Object { [int]$_.rec.ctx.gpuTemp })
    P 'GPU-HŐMÉRSÉKLET'
    if ($dt.Count) { P ("  kieséskor:   átlag {0:0} °C  ({1}–{2} °C, {3} mérés)" -f ($dt | Measure-Object -Average).Average, ($dt | Measure-Object -Minimum).Minimum, ($dt | Measure-Object -Maximum).Maximum, $dt.Count) } else { P '  kieséskor:   nincs mérés' }
    if ($baseTemp.Count) { P ("  egyébként:   átlag {0:0} °C  ({1}–{2} °C, {3} mérés, 5 percenként)" -f ($baseTemp | Measure-Object -Average).Average, ($baseTemp | Measure-Object -Minimum).Minimum, ($baseTemp | Measure-Object -Maximum).Maximum, $baseTemp.Count) }
    P ''
    P 'NAPSZAK SZERINT'
    $drops | Group-Object { $_.t.ToString('HH') } | Sort-Object Name | ForEach-Object { P ("  {0}:00–{0}:59   {1} db" -f $_.Name, $_.Count) }
    P ''
    P 'KIESÉSEK EGYENKÉNT'
    P '  mikor              bírta     sötét     X4   GPU   tétlen   visszajött / mi történt vele együtt'
    foreach ($d in $drops) {
        $c = $d.rec.ctx
        $gt = $(if ($c -and $null -ne $c.gpuTemp) { "$($c.gpuTemp)°" } else { '-' })
        $idle = $(if ($c -and $null -ne $c.idleSec) { Dur $c.idleSec } else { '-' })
        P ("  {0}   {1,-8}  {2,-8}  {3,-3}  {4,-4}  {5,-7}  {6} / {7}" -f $d.t.ToString('MM-dd HH:mm:ss'), (Dur $d.rec.heldSec), (Dur $d.darkSec), $(if ($d.x4) { 'igen' } else { 'nem' }), $gt, $idle, $d.back, $d.trigger)
    }
}

# history from the old text log (before the event file existed): times only
try {
    $txt = Join-Path $stateDir 'watch-displays.log'
    if ($isDefault -and (Test-Path -LiteralPath $txt)) {
        $first = $recs[0].t
        $old = @(Select-String -LiteralPath $txt -Pattern '^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)\s+~ PICTURE monitor at \S+ : shows a picture.*->\s+DARK' | ForEach-Object { $_.Matches[0].Groups[1].Value } | Sort-Object -Unique | Where-Object { [datetime]::ParseExact($_, 'yyyy-MM-dd HH:mm:ss', $null) -lt $first })
        $known = @($drops | ForEach-Object { $_.t.ToString('yyyy-MM-dd HH:mm') })
        $old = @($old | Where-Object { $known -notcontains $_.Substring(0, 16) })
        if ($old.Count) { P ''; P "ELŐZMÉNY a régi szöveges naplóból (csak időpontok, körülmények nélkül): $($old.Count) elsötétülés"; P ('  ' + ($old -join ', ')) }
    }
} catch { }

P ''
P 'OLVASAT (együttjárás, nem bizonyíték)'
if (-not $nd) { P "  A megfigyelt $(Dur $total) alatt nem volt kiesés." }
else {
    $none = @($drops | Where-Object { $_.trigger -eq 'nincs látható kiváltó' }).Count
    P ("  {0} kiesésből {1} ({2:0} %) látható kiváltó nélkül történt." -f $nd, $none, (100 * $none / $nd))
    if ($nd -lt 5) { P "  Ez még kevés eset ($nd) ahhoz, hogy okot lehessen mondani belőle." }
    elseif ($none / $nd -ge 0.5) { P '  A többségnél semmi nem változott a gépen a kiesés előtt: ez a csatlakozás (aljzat / dokkoló / kábel) hibájára utal, nem beállításra.' }
    else { P '  A többség valamilyen eseménnyel együtt történt: a fenti lista mutatja, melyikkel.' }
    if ($obs.okX4 -ge 7200 -and $obs.okNoX4 -ge 7200) {
        $ra = $nx / ($obs.okX4 / 3600); $rb = ($nd - $nx) / ($obs.okNoX4 / 3600)
        if ($ra -gt 2 * $rb -and $nx -ge 3) { P '  Játék közben több mint kétszer olyan gyakori: terhelés / melegedés gyanús.' }
        elseif ($rb -gt 2 * $ra -and ($nd - $nx) -ge 3) { P '  Játék nélkül gyakoribb: a terhelés nem magyarázza.' }
        else { P '  Játékkal és játék nélkül nagyjából egyforma gyakori: a terhelés nem magyarázza.' }
    } else { P '  Játék / nem játék összevetéshez még kevés a megfigyelt idő (mindkettőből legalább 2 óra kell).' }
    if ($held.Count -ge 4) {
        $md = Median $held; $spread = (($held | Measure-Object -Maximum).Maximum - ($held | Measure-Object -Minimum).Minimum)
        if ($md -gt 0 -and $spread / $md -lt 0.3) { P "  A kiesések közel szabályos időközönként jönnek (kb. $(Dur $md)): ez időzítőre utal (energiagazdálkodás, újratárgyalás)." }
        else { P '  A kiesések között szabálytalan idő telik el: nem időzítő okozza.' }
    }
    if ($dt.Count -ge 3 -and $baseTemp.Count -ge 10) {
        $diff = ($dt | Measure-Object -Average).Average - ($baseTemp | Measure-Object -Average).Average
        if ($diff -ge 8) { P ("  Kieséskor a GPU átlagosan {0:0} °C-kal melegebb volt, mint egyébként." -f $diff) } else { P '  A GPU hőmérséklete kieséskor nem tér el érdemben a szokásostól.' }
    }
}

$o | ForEach-Object { $_ }
if (-not $NoSave -and $isDefault) { try { Set-Content -LiteralPath (Join-Path $stateDir 'dropout-report.txt') -Value $o -Encoding UTF8 } catch { } }
