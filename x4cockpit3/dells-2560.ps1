<#
dells-2560.ps1 - one click: both Dells 2560x1440 @ 60 beside the ultrawide, laptop panel off.
Runs set-dells-dp.ps1 (which reads the result back) and, if that could not do it, says why in a message box.
Made for the Desktop shortcut "3 monitor 2560x1440"; nothing is shown when it worked.

  dells-2560.ps1            do it
  dells-2560.ps1 -WhatIf    only check (no change, no message box)
#>
param([switch]$WhatIf)
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $here 'set-dells-dp.ps1'))
if ($WhatIf) { $a += '-WhatIf' }
& powershell.exe @a
$rc = $LASTEXITCODE
if ($WhatIf -or $rc -eq 0) { exit $rc }
$why = switch ($rc) {
    2 { "A Windows nem latja mindket Dellt az asztalon.`nNezd meg, hogy az adapter be van-e dugva, aztan futtasd ujra." }
    4 { "Hianyzik a Dellek sorozatszama: tools\x4cockpit3\state\dells.local.json`nNaplo: tools\x4cockpit3\state\set-dells-dp.log" }
    3 { "A 2560x1440 nincs meg mindket Dellen, ezert nem valtoztattam semmit.`n`nNVIDIA App > Graphics > Global Settings > DSR - Factors:`nvedd ki a pipat az 1.78x-bol, Apply, aztan tedd vissza, Apply.`nUtana futtasd ujra ezt a parancsikont." }
    default { "A driver nem fogadta el a beallitast (kod $rc).`nNaplo: tools\x4cockpit3\state\set-dells-dp.log" }
}
Add-Type -AssemblyName System.Windows.Forms
$f = New-Object System.Windows.Forms.Form; $f.TopMost = $true
[void][System.Windows.Forms.MessageBox]::Show($f, $why, '3 monitor 2560x1440')
$f.Dispose()
exit $rc
