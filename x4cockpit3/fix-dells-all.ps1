<#
fix-dells-all.ps1 - one command for the 3-monitor layout, built only from the steps that worked:

    left Dell  (DELD05F)  2560x1440 @ 56 Hz  at -2560,0
    ultrawide  (AUS3438)  3440x1440 @ 100 Hz at 0,0   primary
    right Dell (DELD05E)  2560x1440 @ 56 Hz  at 3440,0
    laptop panel          off

Steps:
  1. stops the running keep-dells watcher (it would fight the fix),
  2. runs keep-dells.ps1 -Once until the layout reads back correct (up to -Tries rounds): extends the desktop if a
     Dell is connected but off it, switches the laptop panel off, stages all three monitors and commits ONCE,
  3. asks the graphics driver (test only) what each side monitor would take now - this shows a slow dock link,
  4. starts the keep-dells watcher again, hidden, so the layout is held from then on.

No administrator rights needed. Left out on purpose (they made things worse on this machine):
  graphics driver restart (pnputil on the GPU froze the PC 2026-11-23; Win+Ctrl+Shift+B tore the layout apart),
  USB-C connector restart (12 tries 2026-11-24 re-connected nothing).

  fix-dells-all.ps1            do it
  fix-dells-all.ps1 -WhatIf    show the difference and the driver's answer, change nothing
  fix-dells-all.ps1 -Tries 10  more rounds
Log of the layout steps: state\keep-dells.log
#>
param([int]$Tries = 6, [switch]$WhatIf)
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$keep = Join-Path $here 'keep-dells.ps1'
$probe = Join-Path $here 'force-link.ps1'
function Say($t, $c = 'Gray') { Write-Host ((Get-Date -Format 'HH:mm:ss') + '  ' + $t) -ForegroundColor $c }
function Watchers { @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -like '*keep-dells.ps1*' -and $_.CommandLine -notlike '*-Once*' -and $_.CommandLine -notlike '*-WhatIf*' }) }

if ($WhatIf) {
    Say 'WhatIf: layout check' 'Cyan'
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $keep -WhatIf
    Say 'WhatIf: what the driver would take on each side monitor' 'Cyan'
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $probe -WhatIf
    Say ('keep-dells watcher running: ' + $(if (@(Watchers).Count) { 'yes' } else { 'NO' }))
    exit 0
}

# 1. stop the watcher
foreach ($w in Watchers) { Stop-Process -Id $w.ProcessId -Force -ErrorAction SilentlyContinue; Say "stopped keep-dells watcher (pid $($w.ProcessId))" }
Start-Sleep -Seconds 1

# 2. fix until it reads back correct
$ok = $false
for ($i = 1; $i -le $Tries -and -not $ok; $i++) {
    Say "round $i of $Tries" 'Cyan'
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $keep -Once
    if ($LASTEXITCODE -eq 0) { $ok = $true } else { Start-Sleep -Seconds 4 }
}

# 3. what the driver takes now (test only)
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $probe -WhatIf

# 4. watcher back on, detached and hidden
# same command line as the Startup shortcut "Keep Dells.lnk" (conhost --headless: no window flashes up)
$cmd = 'C:\Windows\System32\conhost.exe --headless "C:\WINDOWS\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $keep + '"'
$r = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $cmd }
Say ("keep-dells watcher started again (pid $($r.ProcessId), rc $($r.ReturnValue))")

if ($ok) { Say 'DONE: the layout reads back correct (2560x1440@56 / 3440x1440@100 / 2560x1440@56, laptop panel off).' 'Green'; exit 0 }
Say "NOT DONE after $Tries rounds - see the lines above: a Dell is missing, or the driver refuses its mode (slow dock link)." 'Red'
exit 1
