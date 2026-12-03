<#
uw-hz.ps1 - puts the ultrawide (AUS3438, laptop HDMI) on the same refresh rate as the dock Dells, to test whether
the Dells' blackouts under a running game come from mixed refresh rates (100 Hz next to 56 Hz).
Windows lists only 60 / 75 / 100 Hz for 3440x1440, so the rate is added as an NVIDIA custom mode
(same NVAPI calls as dell-hz.ps1: current blanking kept, pixel clock lowered). No admin, no reboot.

  uw-hz.ps1              read-only: current timing and the plan
  uw-hz.ps1 -Apply       3440x1440 @ -Hz (default 56): test, save, switch to it
  uw-hz.ps1 -Undo        back to 3440x1440 @ 100 and delete the saved custom mode
keep-dells.ps1 must run with the same -UwHz, otherwise it puts the ultrawide back on 100 Hz within 5 s.
Log: state\uw-hz.log
#>
param([int]$Hz = 56, [switch]$Apply, [switch]$Undo)
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$log = Join-Path $here 'state\uw-hz.log'
function Say($t, $col = 'Gray') { $line = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + '  ' + $t; Write-Host $line -ForegroundColor $col; try { Add-Content -LiteralPath $log -Value $line -Encoding UTF8 } catch {} }

$src = Get-Content -Raw -LiteralPath (Join-Path $here 'dell-hz.ps1')
if ($src -notmatch "(?s)\`$src = @'\r?\n(.*?)\r?\n'@") { throw 'cannot find the C# block in dell-hz.ps1' }
Add-Type -TypeDefinition $Matches[1]
Add-Type -TypeDefinition (Get-Content -Raw -LiteralPath (Join-Path $here 'diag\LinkProbe.cs'))
if ([Nv]::SizeTiming -ne 96 -or [Nv]::SizeCustom -ne 144 -or [Nv]::SizeInput -ne 32) { Say 'struct size mismatch - nothing changed' 'Red'; exit 3 }
if ([Nv]::Init() -ne 0) { Say 'NvAPI_Initialize failed - nothing changed' 'Red'; exit 3 }

$dev = $null
foreach ($l in [LinkProbe]::DisplayConfigReport()) { if ($l -match '^\s*ACTIVE (\\\\\.\\DISPLAY\d+) .*\| AUS3438 ') { $dev = $Matches[1]; break } }
if (-not $dev) { Say 'the ultrawide (AUS3438) is not on the desktop - nothing changed' 'Red'; exit 2 }
$id = [uint32]0; if ([Nv]::IdByName($dev, [ref]$id) -ne 0) { Say 'no NVAPI id for the ultrawide' 'Red'; exit 2 }
$o = ([Win]::Outputs() | Where-Object { $_ -like "$dev|*" } | Select-Object -First 1) -split '\|'
$cur = New-Object Nv+NV_TIMING; $rc = [Nv]::CurrentTiming($id, [ref]$cur)
Say ("now   {0} id 0x{1:x8}: desktop {2}x{3}@{4}; signal {5}" -f ($dev -replace '\\\\\.\\', ''), $id, $o[3], $o[4], $o[5], $(if ($rc -eq 0) { [Nv]::Show($cur) } else { "GetTiming rc $rc" }))
foreach ($c in [Nv]::Saved($id)) { Say ("saved custom: {0}x{1} | {2}" -f $c.width, $c.height, [Nv]::Show($c.timing)) }

if ($Undo) {
  $rc = [Win]::Stage($dev, 3440, 1440, 100, 0, 0); $ap = [Win]::ApplyStaged(); Say "3440x1440@100: stage $rc apply $ap"
  Start-Sleep -Seconds 3
  foreach ($c in [Nv]::Saved($id)) { if ($c.width -eq 3440 -and $c.timing.etc.rr -eq $Hz) { Say ("deleted saved 3440x1440@$Hz -> " + [Nv]::Delete($id, $c)) } }
  exit 0
}
if ($rc -ne 0) { Say 'cannot read the current timing - nothing changed' 'Red'; exit 2 }
$plan = [Nv]::Build($cur, $Hz)
Say ("plan  " + [Nv]::Show($plan.timing))
if (-not $Apply) { Say 'Read-only run, nothing changed. Use -Apply.' 'Yellow'; exit 0 }

$rc = [Nv]::Try($id, $plan)
if ($rc -ne 0) { Say "TryCustomDisplay refused ($rc) - reverting" 'Red'; [void][Nv]::Revert($id); exit 1 }
Start-Sleep -Seconds 3
$rc = [Nv]::Save($id)
if ($rc -ne 0) { Say "SaveCustomDisplay failed ($rc) - reverting" 'Red'; [void][Nv]::Revert($id); exit 1 }
Say "3440x1440@$Hz tested and saved" 'Green'
Start-Sleep -Seconds 2
if (-not [Win]::HasMode($dev, 3440, 1440, $Hz)) { Say "Windows does not list 3440x1440@$Hz" 'Red'; exit 1 }
$rc = [Win]::Stage($dev, 3440, 1440, $Hz, 0, 0); $ap = [Win]::ApplyStaged(); Say "3440x1440@${Hz}: stage $rc apply $ap"
Start-Sleep -Seconds 3
$o = ([Win]::Outputs() | Where-Object { $_ -like "$dev|*" } | Select-Object -First 1) -split '\|'
$t = New-Object Nv+NV_TIMING; [void][Nv]::CurrentTiming($id, [ref]$t)
Say ("after desktop {0}x{1}@{2}; signal {3}" -f $o[3], $o[4], $o[5], [Nv]::Show($t)) 'Green'
