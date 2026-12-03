<#
  edid-56hz.ps1 - adds a 1920x1080 @ 56 Hz CVT-RB2 mode (124.21 MHz) to both dock Dells
  through the Windows EDID override (the same registry place CRU writes):
    HKLM\SYSTEM\CurrentControlSet\Enum\DISPLAY\<id>\<instance>\Device Parameters\EDID_OVERRIDE\0,1

  Why: the slow dock link carries ~3.9-4.2 Gbit/s. Two 1080p @ 56 Hz reduced-blanking streams in
  YCbCr 4:2:2 need ~3.97 Gbit/s. 56 Hz is inside both Dells' 56-76 Hz range.

  Default      : preview only, writes nothing.
  -Apply       : writes the overrides (admin). Takes effect after a reboot.
  -Undo        : removes the overrides (admin). Takes effect after a reboot.
  -Reboot      : with -Apply / -Undo, reboots 15 s later.
#>
param([switch]$Apply, [switch]$Undo, [switch]$Reboot, [switch]$All)
$ErrorActionPreference = 'Stop'

$targets = @(
  @{ Name = 'P2714H (left, dock HDMI->DVI)'; Key = 'DELD05F\5&acf3954&2&UID4610'; RB = $true },
  @{ Name = 'P2714H (right, dock DP)';  Key = 'DELD05E\5&acf3954&2&UID4611'; RB = $false }
)
# -All: every port instance Windows ever saw for these two monitors (so a different dock port / replug is covered too)
if ($All) {
  $targets = @()
  foreach ($m in @(@{ Id = 'DELD05F'; N = 'P2714H left'; RB = $true }, @{ Id = 'DELD05E'; N = 'P2714H'; RB = $false })) {
    Get-ChildItem "HKLM:\SYSTEM\CurrentControlSet\Enum\DISPLAY\$($m.Id)" -ErrorAction SilentlyContinue | ForEach-Object {
      if ((Get-ItemProperty -LiteralPath (Join-Path $_.PSPath 'Device Parameters') -Name EDID -ErrorAction SilentlyContinue).EDID) {
        $targets += @{ Name = "$($m.N) $($_.PSChildName)"; Key = "$($m.Id)\$($_.PSChildName)"; RB = $m.RB } } } }
}

function Sum8([byte[]]$b, [int]$off) { $s = 0; for ($i = $off; $i -lt $off + 127; $i++) { $s += $b[$i] }; return [byte]((256 - ($s % 256)) % 256) }

# 1920x1080 @ 56 Hz.
#  RB2 (DP monitor):   H 1920+8+32+40  = 2000, V 1080+15+8+6 = 1109, 124.21 MHz, +H -V
#  RB  (HDMI monitor): H 1920+48+32+80 = 2080, V 1080+3+5+21 = 1109, 129.18 MHz, +H -V
#  HDMI needs the wider 160-pixel H blank (audio data islands); the driver dropped the RB2 mode on the HDMI U2518D.
function New-Dtd([byte[]]$sizeFrom, [bool]$rb) {
  $d = New-Object byte[] 18
  if ($rb) { $pclk = 12918; $hb = 160; $hfp = 48; $vfp = 3; $vsw = 5 } else { $pclk = 12421; $hb = 80; $hfp = 8; $vfp = 15; $vsw = 8 }
  $d[0] = $pclk -band 0xFF; $d[1] = $pclk -shr 8
  $d[2] = 0x80; $d[3] = $hb; $d[4] = 0x70          # H active 1920, H blank
  $d[5] = 0x38; $d[6] = 29; $d[7] = 0x40           # V active 1080, V blank 29
  $d[8] = $hfp; $d[9] = 32                         # H front porch, H sync 32
  $d[10] = ($vfp -shl 4) -bor $vsw; $d[11] = 0     # V front porch, V sync
  $d[12] = $sizeFrom[12]; $d[13] = $sizeFrom[13]; $d[14] = $sizeFrom[14]   # image size (mm) from the monitor's own DTD
  $d[15] = 0; $d[16] = 0
  $d[17] = 0x1A                                    # digital separate sync, H+, V-
  return ,$d
}

function Show-Dtd([byte[]]$b, [int]$o) {
  $pc = ($b[$o] + 256 * $b[$o+1]) / 100.0
  $ha = $b[$o+2] + (($b[$o+4] -shr 4) * 256); $hb = $b[$o+3] + (($b[$o+4] -band 15) * 256)
  $va = $b[$o+5] + (($b[$o+7] -shr 4) * 256); $vb = $b[$o+6] + (($b[$o+7] -band 15) * 256)
  $hz = $pc * 1e6 / (($ha + $hb) * ($va + $vb))
  '{0}x{1} total {2}x{3} {4:N2} MHz = {5:N3} Hz' -f $ha, $va, ($ha + $hb), ($va + $vb), $pc, $hz
}

if ($Apply -or $Undo) {
  $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
  if (-not $admin) { Write-Host 'Run this from an ADMIN PowerShell.' -ForegroundColor Red; exit 1 }
}

foreach ($t in $targets) {
  $dp = "HKLM:\SYSTEM\CurrentControlSet\Enum\DISPLAY\$($t.Key)\Device Parameters"
  $ov = Join-Path $dp 'EDID_OVERRIDE'
  Write-Host "== $($t.Name)  [$($t.Key)]"
  if ($Undo) {
    if (Test-Path $ov) { Remove-Item $ov -Recurse -Force; Write-Host '   override removed' -ForegroundColor Green } else { Write-Host '   no override present' }
    continue
  }
  $e = [byte[]](Get-ItemProperty $dp -Name EDID).EDID
  $base = [byte[]]$e[0..127]
  $dtd = New-Dtd ([byte[]]$base[54..71]) $t.RB
  if ($e.Length -ge 256 -and $e[128] -eq 0x02) {
    # existing CTA-861 block: put the new DTD into the first free 18-byte slot
    $ext = [byte[]]$e[128..255]
    $o = $ext[2]; $slot = -1
    # a slot is free if empty, or if it already holds one of this script's 56 Hz modes (re-run after an earlier -Apply:
    # Windows then reports the overridden EDID in the EDID value)
    while ($o + 18 -le 127) { $pc = $ext[$o] + 256 * $ext[$o+1]; if ($pc -eq 0 -or $pc -eq 12421 -or $pc -eq 12918) { $slot = $o; break }; $o += 18 }
    if ($slot -lt 0) { throw "no free DTD slot in the CTA-861 block of $($t.Name)" }
    for ($i = $slot; $i -lt 127; $i++) { $ext[$i] = 0 }
    [Array]::Copy($dtd, 0, $ext, $slot, 18)
    Write-Host "   existing CTA-861 block, new DTD at offset $slot"
  } elseif ($base[126] -eq 0) {
    # no extension: add a CTA-861 rev3 block that holds only the new DTD
    $ext = New-Object byte[] 128
    $ext[0] = 0x02; $ext[1] = 0x03; $ext[2] = 4
    $ext[3] = 0x30                                  # YCbCr 4:4:4 + 4:2:2 supported (matches the monitor's EDID 1.4 feature byte), no audio/underscan
    [Array]::Copy($dtd, 0, $ext, 4, 18)
    $base[126] = 1
    $base[127] = Sum8 $base 0
    Write-Host '   new CTA-861 block added (base extension count 0 -> 1)'
  } else { throw "unexpected EDID layout for $($t.Name)" }
  $ext[127] = Sum8 $ext 0

  # self-check: checksums and the mode decoded back from the bytes
  $ok0 = (($base | Measure-Object -Sum).Sum % 256) -eq 0
  $ok1 = (($ext | Measure-Object -Sum).Sum % 256) -eq 0
  Write-Host ("   checksums ok: block0={0} block1={1}" -f $ok0, $ok1)
  $o = $ext[2]; while ($o + 18 -le 127 -and ($ext[$o] -ne 0 -or $ext[$o+1] -ne 0)) { Write-Host ('   ext DTD @' + $o + ': ' + (Show-Dtd $ext $o)); $o += 18 }
  Write-Host ('   base DTD: ' + (Show-Dtd $base 54))
  if (-not ($ok0 -and $ok1)) { throw 'checksum error, nothing written' }

  if ($Apply) {
    if (-not (Test-Path $ov)) { New-Item -Path $ov -Force | Out-Null }
    New-ItemProperty -Path $ov -Name '0' -PropertyType Binary -Value $base -Force | Out-Null
    New-ItemProperty -Path $ov -Name '1' -PropertyType Binary -Value $ext -Force | Out-Null
    Write-Host '   override WRITTEN' -ForegroundColor Green
  } else { Write-Host '   preview only, nothing written' -ForegroundColor Yellow }
}

if (($Apply -or $Undo) -and $Reboot) { Write-Host 'Rebooting in 15 s (shutdown /a cancels)'; shutdown /r /t 15 }
elseif ($Apply -or $Undo) { Write-Host 'Reboot to take effect.' }
