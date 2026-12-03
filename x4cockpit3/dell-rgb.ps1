<#
dell-rgb.ps1 - puts ONE dock Dell back on RGB colour. Nothing else is touched (no mode, no position, no other monitor).

Why: the left P2714H (DELD05F) gets its picture on its DVI input, and DVI carries RGB only. Since the EDID override
became active (reboot 2026-11-25 17:53) the driver accepts the stored "YCbCr 4:2:2" colour for it, and the monitor
shows that as a red/green-tinted picture.

  dell-rgb.ps1                    read-only: the colour format of the monitor now
  dell-rgb.ps1 -Apply             RGB, full range, 8 bpc on the left Dell (DELD05F)
  dell-rgb.ps1 -Apply -Mon DELD05E   the same for the right Dell
No admin. Same NVAPI colour call as lock-displays.ps1 / dock-slim.ps1 (NV_COLOR_DATA_V5). Log: state\dell-rgb.log
#>
param([string]$Mon = 'DELD05F', [switch]$Apply)
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$log = Join-Path $here 'state\dell-rgb.log'
function Say($t, $c = 'Gray') { $l = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $t; Write-Host $l -ForegroundColor $c; try { Add-Content -LiteralPath $log -Value $l -Encoding UTF8 } catch {} }

$src = @'
using System; using System.Runtime.InteropServices;
public static class RgbFix {
 [DllImport("nvapi64.dll", EntryPoint="nvapi_QueryInterface", CallingConvention=CallingConvention.Cdecl)] static extern IntPtr NvQI(uint id);
 [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int D_Init();
 [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int D_IdPtr(uint id, IntPtr p);
 [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int D_IdByName(IntPtr name, out uint id);
 static T F<T>(uint id) where T : class { IntPtr p=NvQI(id); if(p==IntPtr.Zero) return null; return Marshal.GetDelegateForFunctionPointer(p, typeof(T)) as T; }
 static bool inited=false;
 public static uint NvId(string gdi){ if(!inited){ F<D_Init>(0x0150E828)(); inited=true; } IntPtr s=Marshal.StringToHGlobalAnsi(gdi); uint id; int r=F<D_IdByName>(0xAE457190)(s, out id); Marshal.FreeHGlobal(s); return r==0?id:0; }
 // NV_COLOR_DATA_V5: cmd 1 = get, 2 = set; fmt 0 RGB, 1 YUV422, 2 YUV444; range 0 full, 1 limited; bpc 2 = 8; policy 0 = user
 public static int Color(uint id, byte cmd, byte fmt, byte cm, byte rng, uint bpc, uint pol, out byte gotFmt){
  IntPtr c=Marshal.AllocHGlobal(24); for(int i=0;i<24;i++) Marshal.WriteByte(c,i,0);
  Marshal.WriteInt32(c,0,24|(5<<16)); Marshal.WriteInt16(c,4,24); Marshal.WriteByte(c,6,cmd);
  Marshal.WriteByte(c,8,fmt); Marshal.WriteByte(c,9,cm); Marshal.WriteByte(c,10,rng); Marshal.WriteInt32(c,12,(int)bpc); Marshal.WriteInt32(c,16,(int)pol);
  int r=F<D_IdPtr>(0x92F9D80D)(id,c); gotFmt=Marshal.ReadByte(c,8); Marshal.FreeHGlobal(c); return r; }
}
'@
Add-Type -TypeDefinition $src
Add-Type -TypeDefinition (Get-Content -Raw -LiteralPath (Join-Path $here 'diag\LinkProbe.cs'))
$names = @{ 0 = 'RGB'; 1 = 'YCbCr 4:2:2'; 2 = 'YCbCr 4:4:4' }
function Fmt($id) { $f = [byte]0; $rc = [RgbFix]::Color($id, 1, 0, 0, 0, 0, 0, [ref]$f); if ($rc -ne 0) { return "read rc $rc" }; if ($names.ContainsKey([int]$f)) { return $names[[int]$f] } else { return "format $f" } }

$dev = $null
foreach ($l in [LinkProbe]::DisplayConfigReport()) { if ($l -match ('^ACTIVE (\\\\\.\\DISPLAY\d+) <- target \S+ on .*?\| ' + [regex]::Escape($Mon) + ' ')) { $dev = $Matches[1] } }
if (-not $dev) { Say "$Mon is not part of the desktop right now - nothing changed" 'Yellow'; exit 2 }
$id = [RgbFix]::NvId($dev)
if (-not $id) { Say "$Mon ($dev): the NVIDIA display id could not be read - nothing changed" 'Red'; exit 2 }
Say ("{0} [{1}] id 0x{2:x8}: colour now = {3}" -f $Mon, ($dev -replace '\\\\\.\\', ''), $id, (Fmt $id))
if (-not $Apply) { Say 'read-only (add -Apply to set RGB); nothing changed'; exit 0 }

$g = [byte]0
$rc = [RgbFix]::Color($id, 2, 0, 0, 0, 2, 0, [ref]$g)
Say "$Mon : set RGB full 8 bpc -> rc $rc"
if ($rc -ne 0) { $rc = [RgbFix]::Color($id, 2, 0xFF, 0xFF, 0xFF, 0, 1, [ref]$g); Say "$Mon : fallback, colour to driver default -> rc $rc" }
Start-Sleep -Seconds 2
$now = Fmt $id
Say ("{0}: colour now = {1}" -f $Mon, $now) $(if ($now -eq 'RGB') { 'Green' } else { 'Red' })
if ($now -eq 'RGB') { exit 0 } else { exit 1 }
