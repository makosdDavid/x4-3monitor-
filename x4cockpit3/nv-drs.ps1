<#
nv-drs.ps1 - read / set / remove one DWORD setting of the NVIDIA global (base) driver profile (NVAPI DRS, no admin).
Uses the C# block of nv-pstate.ps1. Setting ids from NVIDIA's public NvApiDriverSettings.h (read 2026-11-25).

  nv-drs.ps1 -Name present                 read "Vulkan/OpenGL present method"
  nv-drs.ps1 -Name present -Value 1        1 = prefer layered on DXGI swapchain, 0 = prefer native, 2 = auto (default)
  nv-drs.ps1 -Name present -Remove         back to the driver default
Other names: pstate (Power management mode: 1 = prefer maximum performance, default 0 adaptive)
A change applies to programs started afterwards. Log: state\nv-drs.log
#>
param([Parameter(Mandatory = $true)][ValidateSet('present', 'pstate')][string]$Name, [int]$Value = -1, [switch]$Remove)
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$log = Join-Path $here 'state\nv-drs.log'
function Say($t, $col = 'Gray') { $line = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + '  ' + $t; Write-Host $line -ForegroundColor $col; try { Add-Content -LiteralPath $log -Value $line -Encoding UTF8 } catch {} }
$ids = @{ present = [uint32]0x20D690F8; pstate = [uint32]0x1057EB71 }
$src = Get-Content -Raw -LiteralPath (Join-Path $here 'nv-pstate.ps1')
if ($src -notmatch "(?s)Add-Type -TypeDefinition @'\r?\n(.*?)\r?\n'@") { throw 'cannot find the C# block in nv-pstate.ps1' }
Add-Type -TypeDefinition $Matches[1]
$id = $ids[$Name]
function Show($tag) {
  $v = [uint32]0; $d = [uint32]0; $l = 0; $rc = [Drs]::Get($id, [ref]$v, [ref]$d, [ref]$l)
  if ($rc -ne 0) { Say "$tag ${Name}: not set in the base profile (rc $rc) -> driver default" } else { Say "$tag $Name = $v (driver default $d, location $l)" }
}
$rc = [Drs]::Open(); if ($rc -ne 0) { Say "NVAPI DRS open failed: $rc - nothing changed" 'Red'; exit 3 }
try {
  Show 'now  '
  if ($Remove) { Say ("removed -> rc " + [Drs]::Delete($id)); Show 'after' }
  elseif ($Value -ge 0) { $rc = [Drs]::Set($id, [uint32]$Value); Say "set $Name = $Value -> rc $rc" $(if ($rc -eq 0) { 'Green' } else { 'Red' }); Show 'after' }
} finally { [Drs]::Close() }
