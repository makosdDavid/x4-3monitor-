<#
wake-port.ps1 - brings back the hub on the second USB-C port (xHCI controller at PCI 08.03 / 00.03) when
nothing shows up on it, e.g. after waking from hibernate / Modern Standby.

Measured 2026-12-03: the hub and the Logitech receivers on this port were removed at 07:37:13 when the laptop
woke from hibernate, and nothing came back; the controller and its root hub stayed OK, but empty.

What it does: waits up to 15 s for any device under that root hub. If none: stage 1 restarts that one USB
controller (only this port). If still empty: stage 2 restarts the USB Type-C connector manager (UCSI), which
re-links every USB-C plug - skipped while something is on the display USB-C port, unless -Force.
Windows cannot choose which port gets power first after resume; this runs right after resume instead.

  wake-port.ps1             check now, fix if the port is empty (admin)
  wake-port.ps1 -Force      also do stage 2 while a display adapter is on the other USB-C port
  wake-port.ps1 -WhatIf     only show whether the port is empty and which controller it would restart
  wake-port.ps1 -Install    register the scheduled task "x4cockpit3 wake-port" (SYSTEM, on resume and at boot)
  wake-port.ps1 -Uninstall  remove that task
Log: state\wake-port.log
#>
param([switch]$WhatIf, [switch]$Install, [switch]$Uninstall, [switch]$Force)
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$stateDir = Join-Path $here 'state'
if (-not (Test-Path $stateDir)) { New-Item -ItemType Directory -Force $stateDir | Out-Null }
$log = Join-Path $stateDir 'wake-port.log'
function Log($m) { $l = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $m; Write-Host $l; try { Add-Content -LiteralPath $log -Value $l -Encoding UTF8 } catch {} }
$portPath = 'PCIROOT(0)#PCI(0803)#PCI(0003)'
$taskName = 'x4cockpit3 wake-port'

function Get-LocPath($id) { (Get-PnpDeviceProperty -InstanceId $id -KeyName DEVPKEY_Device_LocationPaths -ErrorAction SilentlyContinue).Data | Select-Object -First 1 }
function Get-Controller { Get-PnpDevice -PresentOnly -Class USB | Where-Object { $_.InstanceId -like 'PCI\*' -and (Get-LocPath $_.InstanceId) -eq $portPath } | Select-Object -First 1 }
function Get-PortDevices { @(Get-PnpDevice -PresentOnly | Where-Object { $_.InstanceId -like 'USB\VID_*' } | Where-Object { (Get-LocPath $_.InstanceId) -like "$portPath#USBROOT(0)#*" }) }
function Wait-Devices($sec) { $sw = [Diagnostics.Stopwatch]::StartNew(); do { $d = Get-PortDevices; if ($d.Count -gt 0) { return $d }; Start-Sleep -Seconds 2 } while ($sw.Elapsed.TotalSeconds -lt $sec); return @() }

$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if ($Install -or $Uninstall) {
  if (-not $admin) { Log 'Install/Uninstall needs an ADMIN PowerShell - nothing changed'; exit 1 }
  if ($Uninstall) { Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue; Log "task '$taskName' removed"; exit 0 }
  $me = $MyInvocation.MyCommand.Path
  $xml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.4" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo><Description>Restarts the second USB-C port's controller when nothing shows up on it after resume or boot (wake-port.ps1).</Description></RegistrationInfo>
  <Triggers>
    <EventTrigger><Enabled>true</Enabled><Subscription>&lt;QueryList&gt;&lt;Query Id="0" Path="System"&gt;&lt;Select Path="System"&gt;*[System[Provider[@Name='Microsoft-Windows-Power-Troubleshooter'] and EventID=1]]&lt;/Select&gt;&lt;/Query&gt;&lt;/QueryList&gt;</Subscription></EventTrigger>
    <EventTrigger><Enabled>true</Enabled><Subscription>&lt;QueryList&gt;&lt;Query Id="0" Path="System"&gt;&lt;Select Path="System"&gt;*[System[Provider[@Name='Microsoft-Windows-Kernel-Power'] and EventID=507]]&lt;/Select&gt;&lt;/Query&gt;&lt;/QueryList&gt;</Subscription></EventTrigger>
    <BootTrigger><Enabled>true</Enabled><Delay>PT20S</Delay></BootTrigger>
  </Triggers>
  <Principals><Principal id="Author"><UserId>S-1-5-18</UserId><RunLevel>HighestAvailable</RunLevel></Principal></Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <ExecutionTimeLimit>PT5M</ExecutionTimeLimit>
    <Enabled>true</Enabled>
  </Settings>
  <Actions Context="Author"><Exec><Command>powershell.exe</Command><Arguments>-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "$me"</Arguments></Exec></Actions>
</Task>
"@
  Register-ScheduledTask -TaskName $taskName -Xml $xml -Force | Out-Null
  Log "task '$taskName' registered (SYSTEM; on resume: Power-Troubleshooter 1, Kernel-Power 507; at boot +20 s)"
  exit 0
}

$ctl = Get-Controller
if (-not $ctl) { Log "controller at $portPath not found - nothing done"; exit 2 }
$dev = Wait-Devices 15
if ($dev.Count -gt 0) { Log ("port OK: {0} device(s), e.g. {1}" -f $dev.Count, $dev[0].FriendlyName); exit 0 }
Log "port EMPTY after 15 s (controller $($ctl.InstanceId))"
if ($WhatIf) { Log 'WhatIf: would restart this controller - nothing changed'; exit 0 }
if (-not $admin) { Log 'restarting the controller needs admin - nothing changed'; exit 1 }
function Restart-Dev($id, $what) {
  $out = & pnputil.exe /restart-device $id 2>&1 | Out-String
  Log ("restart $what : pnputil exit $LASTEXITCODE : " + (($out -split "`r?`n" | Where-Object { $_.Trim() }) -join ' | '))
}
# stage 1: this port's USB controller (measured 2026-12-03 09:37: restarts fine, port stays empty)
Restart-Dev $ctl.InstanceId 'controller'
$dev = Wait-Devices 20
if ($dev.Count -gt 0) { Log ("port BACK after controller restart: {0} device(s), e.g. {1}" -f $dev.Count, $dev[0].FriendlyName); exit 0 }
Log '   still empty'
# stage 2: the USB Type-C connector manager (UCSI). Its start resets the port policy manager in the EC, the
# software equivalent of pulling every USB-C plug - so it also re-links a display adapter on the other USB-C port.
$ucsi = Get-PnpDevice -Class UCM -PresentOnly -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $ucsi) { Log 'USB Type-C connector manager not found - cannot do stage 2'; exit 3 }
$dpPort = @(Get-PnpDevice -PresentOnly | Where-Object { $_.InstanceId -like 'USB\VID_*' } | Where-Object { (Get-LocPath $_.InstanceId) -like 'PCIROOT(0)#PCI(0803)#PCI(0004)#USBROOT(0)#*' })
if ($dpPort.Count -gt 0 -and -not $Force) { Log "stage 2 SKIPPED: '$($dpPort[0].FriendlyName.Trim())' is on the display USB-C port and would be re-linked too. Run with -Force to do it anyway."; exit 4 }
Restart-Dev $ucsi.InstanceId 'connector manager'
$dev = Wait-Devices 25
if ($dev.Count -gt 0) { Log ("port BACK after connector manager restart: {0} device(s), e.g. {1}" -f $dev.Count, $dev[0].FriendlyName); exit 0 }
Log '   still empty'
Restart-Dev $ctl.InstanceId 'controller (after connector manager)'
$dev = Wait-Devices 20
if ($dev.Count -gt 0) { Log ("port BACK: {0} device(s), e.g. {1}" -f $dev.Count, $dev[0].FriendlyName); exit 0 }
Log 'port still EMPTY after controller + connector manager restarts - the port gets no power/connection from the EC, software cannot do more'
exit 3
