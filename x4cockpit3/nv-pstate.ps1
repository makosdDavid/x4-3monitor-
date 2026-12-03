<#
nv-pstate.ps1 - NVIDIA "Power management mode" of the global (base) driver profile, through NVAPI DRS
(the same setting as NVIDIA Control Panel > Manage 3D settings > Power management mode). No admin.

Why: while X4 runs, the GPU memory clock hops between P0 (7151 MHz) and P3 (6001 MHz) every few seconds
(measured 2026-11-25, state\gpu-clocks.csv). A memory-clock change can blank displays for a moment; the fix is to
keep the clock from changing. "Prefer maximum performance" keeps the GPU on its top clock while a 3D app runs.

  nv-pstate.ps1            read-only: the current value
  nv-pstate.ps1 -Max       set "Prefer maximum performance" (1); applies to programs started afterwards
  nv-pstate.ps1 -Undo      remove the setting from the base profile (back to the driver default)
Function ids and setting id from NVIDIA's public SDK (nvapi_interface.h, NvApiDriverSettings.h), read 2026-11-25.
Log: state\nv-pstate.log
#>
param([switch]$Max, [switch]$Undo)
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$log = Join-Path $here 'state\nv-pstate.log'
function Say($t, $col = 'Gray') { $line = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + '  ' + $t; Write-Host $line -ForegroundColor $col; try { Add-Content -LiteralPath $log -Value $line -Encoding UTF8 } catch {} }

Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class Drs {
 [DllImport("nvapi64.dll", EntryPoint="nvapi_QueryInterface", CallingConvention=CallingConvention.Cdecl)] static extern IntPtr QI(uint id);
 [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int D0();
 [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int DOut(out IntPtr h);
 [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int DH(IntPtr h);
 [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int DHOut(IntPtr h, out IntPtr p);
 [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int DGet(IntPtr h, IntPtr p, uint id, IntPtr s);
 [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int DSet(IntPtr h, IntPtr p, IntPtr s);
 [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int DDel(IntPtr h, IntPtr p, uint id);
 static T F<T>(uint id) where T : class { IntPtr p = QI(id); if (p == IntPtr.Zero) throw new Exception("NVAPI function 0x" + id.ToString("x8") + " not found"); return Marshal.GetDelegateForFunctionPointer(p, typeof(T)) as T; }
 // NVDRS_SETTING_V1, #pragma pack(4): version 4 + name 4096 + id 4 + type 4 + location 4 + isCurrentPredefined 4
 //   + isPredefinedValid 4 = 4120; predefined union 4100; current union 4100  => 12320 bytes
 const int Size = 12320; const int OffId = 4100, OffType = 4104, OffLoc = 4108, OffPre = 4120, OffCur = 8220;
 public const uint PSTATE = 0x1057EB71;
 public static IntPtr Session, Profile;
 public static int Open() { int r = F<D0>(0x0150e828)(); if (r != 0) return r; r = F<DOut>(0x0694d52e)(out Session); if (r != 0) return r; r = F<DH>(0x375dbd6b)(Session); if (r != 0) return r; return F<DHOut>(0xda8466a0)(Session, out Profile); }
 public static void Close() { if (Session != IntPtr.Zero) F<DH>(0xdad9cff8)(Session); }
 // returns rc; value = current, def = predefined (driver default), loc = where the current value comes from
 public static int Get(uint id, out uint value, out uint def, out int loc) { IntPtr s = Marshal.AllocHGlobal(Size); for (int i = 0; i < Size; i += 4) Marshal.WriteInt32(s, i, 0); Marshal.WriteInt32(s, 0, Size | (1 << 16));
  int r = F<DGet>(0x73bf8338)(Session, Profile, id, s); value = (uint)Marshal.ReadInt32(s, OffCur); def = (uint)Marshal.ReadInt32(s, OffPre); loc = Marshal.ReadInt32(s, OffLoc); Marshal.FreeHGlobal(s); return r; }
 public static int Set(uint id, uint value) { IntPtr s = Marshal.AllocHGlobal(Size); for (int i = 0; i < Size; i += 4) Marshal.WriteInt32(s, i, 0); Marshal.WriteInt32(s, 0, Size | (1 << 16));
  Marshal.WriteInt32(s, OffId, (int)id); Marshal.WriteInt32(s, OffType, 0); Marshal.WriteInt32(s, OffCur, (int)value);
  int r = F<DSet>(0x577dd202)(Session, Profile, s); Marshal.FreeHGlobal(s); if (r != 0) return r; return F<DH>(0xfcbc7e14)(Session); }
 public static int Delete(uint id) { int r = F<DDel>(0xe4a26362)(Session, Profile, id); if (r != 0) return r; return F<DH>(0xfcbc7e14)(Session); }
}
'@
$names = @{ 0 = 'Adaptive'; 1 = 'Prefer maximum performance'; 2 = 'Driver controlled'; 3 = 'Prefer consistent performance'; 4 = 'Prefer minimum'; 5 = 'Optimal power (driver default)' }
function Show($tag) {
  $v = [uint32]0; $d = [uint32]0; $l = 0; $rc = [Drs]::Get([Drs]::PSTATE, [ref]$v, [ref]$d, [ref]$l)
  if ($rc -ne 0) { Say "$tag power management mode: not set in the base profile (rc $rc) -> driver default" }
  else { Say ("$tag power management mode = {0} ({1}); driver default {2} ({3}); location {4}" -f $v, $names[[int]$v], $d, $names[[int]$d], $l) }
}
$rc = [Drs]::Open(); if ($rc -ne 0) { Say "NVAPI DRS open failed: $rc - nothing changed" 'Red'; exit 3 }
try {
  Show 'now  '
  if ($Max) { $rc = [Drs]::Set([Drs]::PSTATE, 1); Say "set Prefer maximum performance -> rc $rc" $(if ($rc -eq 0) { 'Green' } else { 'Red' }); Show 'after' }
  elseif ($Undo) { $rc = [Drs]::Delete([Drs]::PSTATE); Say "setting removed from the base profile -> rc $rc"; Show 'after' }
  else { Say 'Read-only run, nothing changed. Use -Max or -Undo.' 'Yellow' }
} finally { [Drs]::Close() }
