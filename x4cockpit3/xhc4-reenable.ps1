<#
xhc4-reenable.ps1 - one-shot: switches the USB controllers of the laptop's two USB-C ports back on
(disabled on 2026-11-25 to stop the dock Dells' blackouts: XHC4 = the dock's port at 14:08, XHC3 = the
neighbouring USB-C port later that day). A controller that is already enabled is left alone.

Runs from the scheduled task "X4 dock USB re-enable" (SYSTEM, at startup and at logon).
  * Before -NotBefore (default 2026-11-26 00:00) it does nothing, so a crash/reboot on the 25th leaves the
    controllers disabled.
  * From that date on it enables them once and then deletes its own scheduled task.
Log: state\xhc4-reenable.log

  xhc4-reenable.ps1 -WhatIf    show what it would do, change nothing
Remove the task by hand (admin):  Unregister-ScheduledTask -TaskName 'X4 dock USB re-enable' -Confirm:$false
#>
param([datetime]$NotBefore = '2026-11-26 00:00', [switch]$WhatIf)
$ErrorActionPreference = 'Continue'
$ids = @(
    'PCI\VEN_1022&DEV_15D7&SUBSYS_201F1043&REV_00\4&31621E10&0&0443',   # XHC4: the dock's USB-C port
    'PCI\VEN_1022&DEV_15D6&SUBSYS_201F1043&REV_00\4&31621E10&0&0343'    # XHC3: the other USB-C port
)
$task = 'X4 dock USB re-enable'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$log = Join-Path $here 'state\xhc4-reenable.log'
function Log($m) { $l = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $m; Write-Host $l; try { Add-Content -LiteralPath $log -Value $l -Encoding UTF8 } catch {} }
function Status($id) { $d = Get-PnpDevice -InstanceId $id -ErrorAction SilentlyContinue; if ($d) { $d.Status } else { 'not found' } }

$now = Get-Date
$state = ($ids | ForEach-Object { ($_ -replace '.*DEV_(\w+).*', '$1') + '=' + (Status $_) }) -join ' '
if ($now -lt $NotBefore) { Log "too early (not before $($NotBefore.ToString('yyyy-MM-dd HH:mm'))): controllers stay as they are ($state)"; exit 0 }
if ($WhatIf) { Log "WhatIf: would enable every controller that is not OK ($state) and delete the task '$task'"; exit 0 }

$allOk = $true
foreach ($id in $ids) {
    $short = $id -replace '.*DEV_(\w+).*', '$1'
    if ((Status $id) -eq 'OK') { Log "${short}: already enabled"; continue }
    $out = (& pnputil.exe /enable-device $id 2>&1 | Out-String).Trim() -replace '\s+', ' '
    Log "${short}: pnputil /enable-device -> exit $LASTEXITCODE : $out"
    Start-Sleep -Seconds 3
    $s = Status $id; Log "${short}: status now $s"
    if ($s -ne 'OK') { $allOk = $false }
}
if ($allOk) {
    try { Unregister-ScheduledTask -TaskName $task -Confirm:$false -ErrorAction Stop; Log "task '$task' deleted (one-shot done)" } catch { Log "task not deleted: $($_.Exception.Message)" }
} else { Log 'not every controller is OK yet - the task stays and tries again at the next startup / logon' }
