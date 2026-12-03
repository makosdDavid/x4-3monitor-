<#
dell-colour.ps1 - picture settings of the two Dell P2714H over DDC/CI (the same thing as their on-screen menu),
always the SAME values on both, so they can be brought close to the ultrawide by eye. The ultrawide is only read.

  dell-colour.ps1                        read-only: brightness, contrast, colour preset, RGB gain, picture mode of all screens
  dell-colour.ps1 -Match                 both Dells: picture mode Standard, 6500K, contrast 75, brightness 85
  dell-colour.ps1 -Brightness 80         both Dells: brightness 0..100
  dell-colour.ps1 -Contrast 75           both Dells: contrast 0..100
  dell-colour.ps1 -R 100 -G 98 -B 94     both Dells: own colour mix (switches them to the "Custom Color" preset);
                                         less blue = warmer, less red = cooler; give all three or only the ones to change
  dell-colour.ps1 -Kelvin 6500|9300      both Dells: back to a fixed colour temperature preset
  dell-colour.ps1 -UwBrightness 55       the ULTRAWIDE's brightness (the only thing this script ever sets on it)
  dell-colour.ps1 -Undo                  both Dells (and the ultrawide's brightness) back to the values saved before the FIRST change
The values in use before the first change are saved once to state\dell-colour-before.json. No admin.
Log: state\dell-colour.log
#>
param([switch]$Match, [int]$Brightness = -1, [int]$Contrast = -1, [int]$R = -1, [int]$G = -1, [int]$B = -1, [int]$Kelvin = 0, [int]$UwBrightness = -1, [switch]$Undo)
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$log = Join-Path $here 'state\dell-colour.log'; $bkFile = Join-Path $here 'state\dell-colour-before.json'
function Say($t, $c = 'Gray') { $l = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $t; Write-Host $l -ForegroundColor $c; try { Add-Content -LiteralPath $log -Value $l -Encoding UTF8 } catch {} }

$src = @'
using System; using System.Runtime.InteropServices; using System.Collections.Generic;
public static class Ddc {
 [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
 [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] public struct PHYS { public IntPtr h; [MarshalAs(UnmanagedType.ByValTStr, SizeConst=128)] public string desc; }
 delegate bool MonProc(IntPtr hMon, IntPtr hdc, ref RECT r, IntPtr d);
 [DllImport("user32.dll")] static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip, MonProc cb, IntPtr d);
 [DllImport("dxva2.dll")] static extern bool GetNumberOfPhysicalMonitorsFromHMONITOR(IntPtr hMon, out uint n);
 [DllImport("dxva2.dll")] static extern bool GetPhysicalMonitorsFromHMONITOR(IntPtr hMon, uint n, [Out] PHYS[] a);
 [DllImport("dxva2.dll")] static extern bool GetVCPFeatureAndVCPFeatureReply(IntPtr h, byte code, out uint type, out uint cur, out uint max);
 [DllImport("dxva2.dll")] static extern bool SetVCPFeature(IntPtr h, byte code, uint value);
 [DllImport("dxva2.dll")] static extern bool DestroyPhysicalMonitors(uint n, PHYS[] a);
 public class Mon { public int X, Y, W, H; public IntPtr Handle; }
 static List<PHYS[]> keep = new List<PHYS[]>();
 public static List<Mon> Open() { var o = new List<Mon>();
  EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (IntPtr hMon, IntPtr hdc, ref RECT r, IntPtr d) => { uint n; if (!GetNumberOfPhysicalMonitorsFromHMONITOR(hMon, out n) || n == 0) return true; var a = new PHYS[n]; if (!GetPhysicalMonitorsFromHMONITOR(hMon, n, a)) return true; keep.Add(a);
   foreach (var p in a) o.Add(new Mon { X = r.L, Y = r.T, W = r.R - r.L, H = r.B - r.T, Handle = p.h }); return true; }, IntPtr.Zero); return o; }
 public static void Close() { foreach (var a in keep) DestroyPhysicalMonitors((uint)a.Length, a); keep.Clear(); }
 public static int Get(IntPtr h, byte code) { uint t, cur, max; for (int i = 0; i < 3; i++) { if (GetVCPFeatureAndVCPFeatureReply(h, code, out t, out cur, out max)) return (int)cur; System.Threading.Thread.Sleep(80); } return -1; }
 public static bool Set(IntPtr h, byte code, int value) { for (int i = 0; i < 3; i++) { if (SetVCPFeature(h, code, (uint)value)) { System.Threading.Thread.Sleep(150); return true; } System.Threading.Thread.Sleep(120); } return false; }
}
'@
Add-Type -TypeDefinition $src
$codes = [ordered]@{ brightness = 0x10; contrast = 0x12; preset = 0x14; red = 0x16; green = 0x18; blue = 0x1A; mode = 0xDC }
$presetName = @{ 4 = '5000K'; 5 = '6500K'; 8 = '9300K'; 11 = 'Custom Color'; 12 = 'Custom 2' }
function Read-All($m) { $v = [ordered]@{}; foreach ($k in $codes.Keys) { $v[$k] = [Ddc]::Get($m.Handle, [byte]$codes[$k]) }; $v }
function Name($m) { if ($m.X -eq 0 -and $m.Y -eq 0) { 'ultrawide ' } elseif ($m.X -lt 0) { 'left Dell ' } else { 'right Dell' } }
function Show($tag, $mons) { foreach ($m in $mons) { $v = Read-All $m; $p = [int]$v.preset; Say ("{0} {1}: brightness {2}, contrast {3}, colour {4}, R/G/B {5}/{6}/{7}, picture mode {8}" -f $tag, (Name $m), $v.brightness, $v.contrast, $(if ($presetName.ContainsKey($p)) { $presetName[$p] } else { "code $p" }), $v.red, $v.green, $v.blue, $v.mode) } }

$mons = @([Ddc]::Open() | Sort-Object X)
try {
  $dells = @($mons | Where-Object { -not ($_.X -eq 0 -and $_.Y -eq 0) })
  Show 'now  ' $mons
  $change = $Match -or $Undo -or $Brightness -ge 0 -or $Contrast -ge 0 -or $R -ge 0 -or $G -ge 0 -or $B -ge 0 -or $Kelvin -ne 0 -or $UwBrightness -ge 0
  # the ultrawide: only its brightness, only when asked for (-UwBrightness) or on -Undo; its first value is kept in state\dell-colour-uw-before.txt
  $uw = $mons | Where-Object { $_.X -eq 0 -and $_.Y -eq 0 } | Select-Object -First 1
  $uwFile = Join-Path $here 'state\dell-colour-uw-before.txt'
  if ($uw -and $UwBrightness -ge 0) {
    if (-not (Test-Path $uwFile)) { Set-Content -LiteralPath $uwFile -Value ([Ddc]::Get($uw.Handle, 0x10)) -Encoding ASCII; Say "saved the ultrawide's brightness to $uwFile" }
    Say ("ultrawide : set brightness $UwBrightness" + $(if ([Ddc]::Set($uw.Handle, 0x10, $UwBrightness)) { '' } else { ' FAILED' }))
  }
  if ($uw -and $Undo -and (Test-Path $uwFile)) { $old = [int](Get-Content -LiteralPath $uwFile | Select-Object -First 1); Say ("ultrawide : brightness back to $old" + $(if ([Ddc]::Set($uw.Handle, 0x10, $old)) { '' } else { ' FAILED' })) }
  if (-not $change) { Say 'read-only run, nothing changed'; exit 0 }
  if ($dells.Count -ne 2) { Say "found $($dells.Count) side monitor(s) that answer - need both Dells; nothing changed" 'Yellow'; exit 2 }
  if (-not (Test-Path $bkFile)) { $bk = [ordered]@{ saved = (Get-Date -Format 's') }; foreach ($m in $dells) { $bk[(Name $m).Trim()] = Read-All $m }; ($bk | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath $bkFile -Encoding UTF8; Say "saved the current values to $bkFile" }

  foreach ($m in $dells) {
    $n = (Name $m).Trim(); $set = @()
    if ($Undo) { $o = (Get-Content -Raw -LiteralPath $bkFile | ConvertFrom-Json).$n; if (-not $o) { Say "$n : no saved values" 'Yellow'; continue }
      $set = @(@(0xDC, [int]$o.mode)); if ([int]$o.preset -gt 0) { $set += , @(0x14, [int]$o.preset) }
      if ([int]$o.preset -ge 11) { $set += , @(0x16, [int]$o.red); $set += , @(0x18, [int]$o.green); $set += , @(0x1A, [int]$o.blue) }
      $set += , @(0x12, [int]$o.contrast); $set += , @(0x10, [int]$o.brightness) }
    else {
      if ($Match) { $set += , @(0xDC, 0); $set += , @(0x14, 5); $set += , @(0x12, 75); $set += , @(0x10, 85) }
      if ($Kelvin -eq 6500) { $set += , @(0x14, 5) } elseif ($Kelvin -eq 9300) { $set += , @(0x14, 8) } elseif ($Kelvin -ne 0) { Say 'Kelvin: only 6500 or 9300 exist on this monitor' 'Yellow' }
      if ($R -ge 0 -or $G -ge 0 -or $B -ge 0) { $set += , @(0x14, 11); if ($R -ge 0) { $set += , @(0x16, $R) }; if ($G -ge 0) { $set += , @(0x18, $G) }; if ($B -ge 0) { $set += , @(0x1A, $B) } }
      if ($Contrast -ge 0) { $set += , @(0x12, $Contrast) }
      if ($Brightness -ge 0) { $set += , @(0x10, $Brightness) }
    }
    $res = @(); foreach ($s in $set) { $ok = [Ddc]::Set($m.Handle, [byte]$s[0], [int]$s[1]); $res += ('{0:X2}={1}{2}' -f $s[0], $s[1], $(if ($ok) { '' } else { ' FAILED' })); if ($s[0] -eq 0xDC -or $s[0] -eq 0x14) { Start-Sleep -Milliseconds 700 } }
    Say ("$n : set " + ($res -join ' '))
  }
  Start-Sleep -Milliseconds 800
  Show 'after' $mons
} finally { [Ddc]::Close() }
