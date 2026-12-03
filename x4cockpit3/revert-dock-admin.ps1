<#
revert-dock-admin.ps1 - removes the registry leftovers of the dock work (2026-11-22 .. 11-26). Needs administrator
rights (asks via UAC). Every key is exported to .claude\backups\revert-all-20261127 before it is deleted.

  1. MPO switch          HKLM\SOFTWARE\Microsoft\Windows\Dwm\OverlayTestMode                      -> deleted
  2. EDID overrides      HKLM\SYSTEM\CurrentControlSet\Enum\DISPLAY\<monitor>\<port>\Device Parameters\EDID_OVERRIDE
                         (every one found: they belong to the old dock's ports)                   -> deleted
  3. NVIDIA custom modes value "CustomDisplay" of the graphics card's class key (the saved 56 / 50 Hz modes)
                                                                                                   -> deleted
  4. scheduled task      'X4 dock USB re-enable'                                                   -> unregistered
  5. check               no device on the PC is disabled

1 and 3 take effect after a Windows restart.
  revert-dock-admin.ps1            do it
  revert-dock-admin.ps1 -WhatIf    show what is there, change nothing (no admin needed)
Log: state\revert-dock-admin.log
#>
param([switch]$WhatIf)
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$log = Join-Path $here 'state\revert-dock-admin.log'
$bk = [IO.Path]::GetFullPath((Join-Path $here '..\..\.claude\backups\revert-all-20261127'))   # the toolkit's own backup folder
function Say($t, $c = 'Gray') { $l = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $t; Write-Host $l -ForegroundColor $c; try { Add-Content -LiteralPath $log -Value $l -Encoding UTF8 } catch {} }
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $WhatIf -and -not $isAdmin) {
    try { Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-NoExit', '-File', ('"' + $PSCommandPath + '"')) } catch { Say 'administrator rights were not given - nothing changed' 'Yellow' }
    exit 0
}
if (-not (Test-Path $bk)) { New-Item -ItemType Directory -Force $bk | Out-Null }
$left = 0
function Export($regPath, $file) { $f = Join-Path $bk $file; & reg.exe export $regPath $f /y 2>&1 | Out-Null; return (Test-Path $f) }

# 1. MPO
$dwm = 'HKLM:\SOFTWARE\Microsoft\Windows\Dwm'
$mpo = (Get-ItemProperty $dwm -ErrorAction SilentlyContinue).OverlayTestMode
if ($null -eq $mpo) { Say '1. MPO switch: not set (ok)' 'Green' }
elseif ($WhatIf) { Say "1. MPO switch: OverlayTestMode = $mpo -> would be deleted"; $left++ }
else { [void](Export 'HKLM\SOFTWARE\Microsoft\Windows\Dwm' 'dwm-key.reg'); Remove-ItemProperty -Path $dwm -Name OverlayTestMode -ErrorAction SilentlyContinue
       if ($null -eq (Get-ItemProperty $dwm -ErrorAction SilentlyContinue).OverlayTestMode) { Say "1. MPO switch: OverlayTestMode $mpo deleted" 'Green' } else { Say '1. MPO switch: STILL there' 'Red'; $left++ } }

# 2. EDID overrides
$found = @()
Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Enum\DISPLAY' -ErrorAction SilentlyContinue | ForEach-Object { $m = $_.PSChildName; Get-ChildItem $_.PSPath -ErrorAction SilentlyContinue | ForEach-Object { if (Test-Path (Join-Path $_.PSPath 'Device Parameters\EDID_OVERRIDE')) { $found += "$m\$($_.PSChildName)" } } }
if (-not $found.Count) { Say '2. EDID overrides: none (ok)' 'Green' }
foreach ($f in $found) {
    if ($WhatIf) { Say "2. EDID override: $f -> would be deleted"; $left++; continue }
    $reg = "HKLM\SYSTEM\CurrentControlSet\Enum\DISPLAY\$f\Device Parameters\EDID_OVERRIDE"
    $ok = Export $reg ('edid-override-' + ($f -replace '[\\&]', '_') + '.reg')
    Remove-Item -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Enum\DISPLAY\$f\Device Parameters\EDID_OVERRIDE" -Recurse -Force -ErrorAction SilentlyContinue
    if (Test-Path "HKLM:\SYSTEM\CurrentControlSet\Enum\DISPLAY\$f\Device Parameters\EDID_OVERRIDE") { Say "2. EDID override: $f STILL there" 'Red'; $left++ } else { Say "2. EDID override: $f deleted (backup written: $ok)" 'Green' }
}

# 3. NVIDIA saved custom modes
$cls = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
$gk = Get-ChildItem $cls -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^\d{4}$' -and (Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue).DriverDesc -match 'NVIDIA' } | Select-Object -First 1
if (-not $gk) { Say '3. NVIDIA custom modes: graphics card key not found' 'Red'; $left++ }
elseif ($null -eq (Get-ItemProperty $gk.PSPath -ErrorAction SilentlyContinue).CustomDisplay) { Say '3. NVIDIA custom modes: none saved (ok)' 'Green' }
elseif ($WhatIf) { Say ("3. NVIDIA custom modes: CustomDisplay present (" + (Get-ItemProperty $gk.PSPath).CustomDisplay.Length + " bytes) -> would be deleted"); $left++ }
else { $ok = Export ('HKLM\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}\' + $gk.PSChildName) ('nvidia-' + $gk.PSChildName + '-before-customdisplay-delete.reg')
       if (-not $ok) { Say '3. NVIDIA custom modes: backup failed - NOT deleted' 'Red'; $left++ }
       else { Remove-ItemProperty -Path $gk.PSPath -Name CustomDisplay -ErrorAction SilentlyContinue
              if ($null -eq (Get-ItemProperty $gk.PSPath -ErrorAction SilentlyContinue).CustomDisplay) { Say '3. NVIDIA custom modes: CustomDisplay deleted (backup written)' 'Green' } else { Say '3. NVIDIA custom modes: STILL there' 'Red'; $left++ } } }

# 4. scheduled task
$t = Get-ScheduledTask -TaskName 'X4 dock USB re-enable' -ErrorAction SilentlyContinue
if (-not $t) { Say ('4. scheduled task: not registered' + $(if ($isAdmin) { ' (ok)' } else { ' as far as a non-admin can see' })) 'Green' }
elseif ($WhatIf) { Say '4. scheduled task X4 dock USB re-enable: registered -> would be removed'; $left++ }
else { Unregister-ScheduledTask -TaskName 'X4 dock USB re-enable' -Confirm:$false -ErrorAction SilentlyContinue
       if (Get-ScheduledTask -TaskName 'X4 dock USB re-enable' -ErrorAction SilentlyContinue) { Say '4. scheduled task: STILL registered' 'Red'; $left++ } else { Say '4. scheduled task X4 dock USB re-enable: removed' 'Green' } }

# 5. nothing disabled
$dis = @(Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object { $_.Problem -eq 'CM_PROB_DISABLED' })
if ($dis.Count) { foreach ($d in $dis) { Say "5. DISABLED device: $($d.FriendlyName)  $($d.InstanceId)" 'Red' }; $left++ } else { Say '5. disabled devices: none (ok)' 'Green' }

if ($WhatIf) { Say "WhatIf: $left item(s) would be changed; nothing changed."; exit 0 }
if ($left) { Say "NOT FINISHED: $left item(s) left - see the red lines." 'Red'; exit 1 }
Say 'DONE. Restart Windows once so the MPO switch and the removed custom modes take effect.' 'Green'
exit 0
