<#
dell-hz.ps1 - give both side Dells a lower refresh rate (default 50 Hz) through NVIDIA's own API (NVAPI), so the
two 1920x1080 signals need less bandwidth on the dock's slow link. DSR (1.78x) then offers 2560x1440 at the same rate.

Same calls the NVIDIA App's "Customize resolution > Test > Save" makes:
  NvAPI_DISP_GetTiming (read the current 1080p timing) -> same blanking, pixel clock lowered for the new rate
  NvAPI_DISP_TryCustomDisplay (apply as a test) -> NvAPI_DISP_SaveCustomDisplay (keep it, this monitor only)
Function IDs from NVIDIA's public SDK (github.com/NVIDIA/nvapi, nvapi_interface.h), checked 2026-11-24.

  dell-hz.ps1                 both side Dells -> 1920x1080 @ 50 Hz saved, then 2560x1440 @ 50 Hz on the desktop
  dell-hz.ps1 -Hz 55          another rate
  dell-hz.ps1 -Sides native   finish with 1920x1080 instead of 2560x1440
  dell-hz.ps1 -WhatIf         show side monitors, their current timing and the planned one; changes nothing
  dell-hz.ps1 -Undo           delete the saved custom modes at -Hz and put the Dells back on 1920x1080 @ 60

Side monitor = part of the desktop, not at (0,0), under 120 Hz (same rule as force-link.ps1).
Everything is written to state\dell-hz.log.
#>
param([int]$Hz = 50, [ValidateSet('dsr', 'native')][string]$Sides = 'dsr', [switch]$WhatIf, [switch]$Undo)
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$stateDir = Join-Path $here 'state'
if (-not (Test-Path $stateDir)) { New-Item -ItemType Directory -Force $stateDir | Out-Null }
$log = Join-Path $stateDir 'dell-hz.log'
function Say($t, $col = 'Gray') { $line = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + '  ' + $t; Write-Host $line -ForegroundColor $col; Add-Content -LiteralPath $log -Value $line -Encoding UTF8 }

$src = @'
using System; using System.Runtime.InteropServices; using System.Collections.Generic;
public static class Nv {
  [StructLayout(LayoutKind.Sequential)] public struct NV_TIMINGEXT { public uint flag; public ushort rr; public uint rrx1k; public uint aspect; public ushort rep; public uint status; [MarshalAs(UnmanagedType.ByValArray, SizeConst=40)] public byte[] name; }
  [StructLayout(LayoutKind.Sequential)] public struct NV_TIMING {
    public ushort HVisible, HBorder, HFrontPorch, HSyncWidth, HTotal; public byte HSyncPol;
    public ushort VVisible, VBorder, VFrontPorch, VSyncWidth, VTotal; public byte VSyncPol;
    public ushort interlaced; public uint pclk; public NV_TIMINGEXT etc; }
  // NV_TIMING_FLAG = 3 x NvU32 under MSVC (bitfields, anonymous union, bitfield)
  [StructLayout(LayoutKind.Sequential)] public struct NV_TIMING_INPUT { public uint version, width, height; public float rr; public uint flag0, flag1, flag2; public int type; }
  [StructLayout(LayoutKind.Sequential)] public struct NV_CUSTOM_DISPLAY {
    public uint version, width, height, depth; public int colorFormat;
    public float srcX, srcY, srcW, srcH; public float xRatio, yRatio;
    public NV_TIMING timing; public uint hwModeSetOnly; }

  [DllImport("nvapi64.dll", EntryPoint="nvapi_QueryInterface", CallingConvention=CallingConvention.Cdecl)] static extern IntPtr QI(uint id);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int D_Init();
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int D_IdByName([MarshalAs(UnmanagedType.LPStr)] string name, out uint id);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int D_GetTiming(uint id, ref NV_TIMING_INPUT inp, ref NV_TIMING t);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int D_Try([In] uint[] ids, uint count, [In] NV_CUSTOM_DISPLAY[] cd);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int D_Save([In] uint[] ids, uint count, uint outOnly, uint monOnly);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int D_Revert([In] uint[] ids, uint count);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int D_Enum(uint id, uint index, ref NV_CUSTOM_DISPLAY cd);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int D_Delete([In] uint[] ids, uint count, ref NV_CUSTOM_DISPLAY cd);
  static T F<T>(uint id) where T : class { IntPtr p = QI(id); if (p == IntPtr.Zero) throw new Exception("NVAPI function 0x" + id.ToString("x8") + " not found"); return Marshal.GetDelegateForFunctionPointer(p, typeof(T)) as T; }

  public static int SizeTiming { get { return Marshal.SizeOf(typeof(NV_TIMING)); } }
  public static int SizeCustom { get { return Marshal.SizeOf(typeof(NV_CUSTOM_DISPLAY)); } }
  public static int SizeInput  { get { return Marshal.SizeOf(typeof(NV_TIMING_INPUT)); } }
  public static uint Ver(int size) { return (uint)size | (1u << 16); }

  public static int Init() { return F<D_Init>(0x0150e828)(); }
  public static int IdByName(string name, out uint id) { return F<D_IdByName>(0xae457190)(name, out id); }
  public static int CurrentTiming(uint id, out NV_TIMING t) {
    var inp = new NV_TIMING_INPUT(); inp.version = Ver(SizeInput); inp.type = 0; // NV_TIMING_OVERRIDE_CURRENT
    t = new NV_TIMING(); t.etc.name = new byte[40];
    return F<D_GetTiming>(0x175167e9)(id, ref inp, ref t); }
  public static NV_CUSTOM_DISPLAY Build(NV_TIMING cur, int hz) {
    var c = new NV_CUSTOM_DISPLAY(); c.version = Ver(SizeCustom);
    c.width = cur.HVisible; c.height = cur.VVisible; c.depth = 32; c.colorFormat = 0;
    c.srcX = 0; c.srcY = 0; c.srcW = 1; c.srcH = 1; c.xRatio = 1; c.yRatio = 1;
    var t = cur; t.etc.name = new byte[40];
    t.pclk = (uint)Math.Round((double)cur.HTotal * cur.VTotal * hz / 10000.0); // 10 kHz units, blanking unchanged
    t.etc.rr = (ushort)hz; t.etc.rrx1k = (uint)(hz * 1000);
    c.timing = t; c.hwModeSetOnly = 0; return c; }
  public static int Try(uint id, NV_CUSTOM_DISPLAY c) { return F<D_Try>(0x1f7db630)(new uint[] { id }, 1, new NV_CUSTOM_DISPLAY[] { c }); }
  public static int Save(uint id) { return F<D_Save>(0x49882876)(new uint[] { id }, 1, 0, 1); }
  public static int Revert(uint id) { return F<D_Revert>(0xcbbd40f0)(new uint[] { id }, 1); }
  public static List<NV_CUSTOM_DISPLAY> Saved(uint id) {
    var r = new List<NV_CUSTOM_DISPLAY>(); var en = F<D_Enum>(0xa2072d59);
    for (uint i = 0; i < 64; i++) { var c = new NV_CUSTOM_DISPLAY(); c.version = Ver(SizeCustom); c.timing.etc.name = new byte[40]; if (en(id, i, ref c) != 0) break; r.Add(c); }
    return r; }
  public static int Delete(uint id, NV_CUSTOM_DISPLAY c) { return F<D_Delete>(0x552e5b9b)(new uint[] { id }, 1, ref c); }
  public static string Show(NV_TIMING t) { return t.HVisible + "x" + t.VVisible + " total " + t.HTotal + "x" + t.VTotal + " pclk " + (t.pclk / 100.0).ToString("0.00") + " MHz rr " + t.etc.rr + " (" + (t.etc.rrx1k / 1000.0).ToString("0.000") + " Hz)"; }
}
public static class Win {
  [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] public struct DEVMODE { [MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)] public string dmDeviceName; public short dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra; public int dmFields; public int dmPositionX, dmPositionY; public int dmDisplayOrientation, dmDisplayFixedOutput; public short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)] public string dmFormName; public short dmLogPixels; public int dmBitsPerPel, dmPelsWidth, dmPelsHeight, dmDisplayFlags, dmDisplayFrequency; public int a, b, c, d, e, f, g, h; }
  [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] public struct DISPLAY_DEVICE { public int cb; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)] public string DeviceName; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=128)] public string DeviceString; public int StateFlags; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=128)] public string DeviceID; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=128)] public string DeviceKey; }
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int ChangeDisplaySettingsEx(string dev, ref DEVMODE dm, IntPtr hwnd, int flags, IntPtr lp);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int ChangeDisplaySettingsEx(string dev, IntPtr dm, IntPtr hwnd, int flags, IntPtr lp);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern bool EnumDisplayDevices(string dev, int n, ref DISPLAY_DEVICE dd, int flags);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern bool EnumDisplaySettingsEx(string dev, int n, ref DEVMODE dm, int flags);
  static DEVMODE New() { var d = new DEVMODE(); d.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE)); return d; }
  public static List<string> Outputs() { var r = new List<string>(); for (int i = 0; ; i++) { var a = new DISPLAY_DEVICE(); a.cb = Marshal.SizeOf(typeof(DISPLAY_DEVICE)); if (!EnumDisplayDevices(null, i, ref a, 0)) break; if ((a.StateFlags & 1) == 0) continue; var dm = New(); if (!EnumDisplaySettingsEx(a.DeviceName, -1, ref dm, 0)) continue; r.Add(a.DeviceName + "|" + dm.dmPositionX + "|" + dm.dmPositionY + "|" + dm.dmPelsWidth + "|" + dm.dmPelsHeight + "|" + dm.dmDisplayFrequency); } return r; }
  public static bool HasMode(string dev, int w, int h, int hz) { var d = New(); for (int i = 0; EnumDisplaySettingsEx(dev, i, ref d, 0); i++) { if (d.dmPelsWidth == w && d.dmPelsHeight == h && d.dmDisplayFrequency == hz) return true; d = New(); } return false; }
  // stage one monitor (mode + its old position) without applying: CDS_UPDATEREGISTRY | CDS_NORESET
  public static int Stage(string dev, int w, int h, int hz, int x, int y) { var d = New(); d.dmPelsWidth = w; d.dmPelsHeight = h; d.dmDisplayFrequency = hz; d.dmBitsPerPel = 32; d.dmPositionX = x; d.dmPositionY = y; d.dmFields = 0x20 | 0x40000 | 0x80000 | 0x100000 | 0x400000; return ChangeDisplaySettingsEx(dev, ref d, IntPtr.Zero, 0x1 | 0x10000000, IntPtr.Zero); }
  public static int ApplyStaged() { return ChangeDisplaySettingsEx(null, IntPtr.Zero, IntPtr.Zero, 0, IntPtr.Zero); }
}
'@
Add-Type -TypeDefinition $src

function Get-Sides { @([Win]::Outputs() | ForEach-Object { $p = $_ -split '\|'; [pscustomobject]@{ Dev = $p[0]; X = [int]$p[1]; Y = [int]$p[2]; W = [int]$p[3]; H = [int]$p[4]; Hz = [int]$p[5] } } | Where-Object { -not ($_.X -eq 0 -and $_.Y -eq 0) -and $_.Hz -lt 120 } | Sort-Object X) }

# struct sizes must match nvapi.h, otherwise stop before calling anything that changes the display
if ([Nv]::SizeTiming -ne 96 -or [Nv]::SizeCustom -ne 144 -or [Nv]::SizeInput -ne 32) { Say "struct size mismatch: timing $([Nv]::SizeTiming)/96 custom $([Nv]::SizeCustom)/144 input $([Nv]::SizeInput)/32 - nothing changed" 'Red'; exit 3 }
$rc = [Nv]::Init(); if ($rc -ne 0) { Say "NvAPI_Initialize failed: $rc - nothing changed" 'Red'; exit 3 }

$sideList = @(Get-Sides)
if ($sideList.Count -lt 1) { Say 'no side monitor is part of the desktop - nothing changed' 'Red'; exit 2 }
Say ("start: " + (@($sideList | ForEach-Object { ($_.Dev -replace '\\\\\.\\', '') + " at x=$($_.X) $($_.W)x$($_.H)@$($_.Hz)" }) -join ' | ') + "  (wanted: $Hz Hz, sides $Sides)")

$work = @()
foreach ($s in $sideList) {
  $id = [uint32]0; $rc = [Nv]::IdByName($s.Dev, [ref]$id)
  if ($rc -ne 0) { Say "$($s.Dev): no NVAPI display id ($rc) - skipped" 'Red'; continue }
  $t = New-Object Nv+NV_TIMING; $rc = [Nv]::CurrentTiming($id, [ref]$t)
  if ($rc -ne 0) { Say "$($s.Dev): GetTiming failed ($rc) - skipped" 'Red'; continue }
  $plan = [Nv]::Build($t, $Hz)
  Say ("$($s.Dev) id 0x{0:x8}: now   {1}" -f $id, [Nv]::Show($t))
  Say ("$($s.Dev) id 0x{0:x8}: plan  {1}" -f $id, [Nv]::Show($plan.timing))
  $work += [pscustomobject]@{ S = $s; Id = $id; Cur = $t; Plan = $plan }
}
if ($WhatIf) { Say 'WhatIf: nothing changed.' 'Yellow'; exit 0 }

if ($Undo) {
  foreach ($w in $work) {
    foreach ($c in [Nv]::Saved($w.Id)) { if ($c.timing.etc.rr -eq $Hz) { $rc = [Nv]::Delete($w.Id, $c); Say "$($w.S.Dev): deleted saved $($c.width)x$($c.height)@$Hz -> $rc" } }
    $rc = [Win]::Stage($w.S.Dev, 1920, 1080, 60, $w.S.X, $w.S.Y); Say "$($w.S.Dev): stage 1920x1080@60 -> $rc"
  }
  Say ("apply -> " + [Win]::ApplyStaged()); exit 0
}

$failed = 0
foreach ($w in $work) {
  $rc = [Nv]::Try($w.Id, $w.Plan)
  if ($rc -ne 0) { Say "$($w.S.Dev): TryCustomDisplay $($Hz) Hz refused ($rc) - reverting this monitor" 'Red'; [void][Nv]::Revert($w.Id); $failed++; continue }
  Start-Sleep -Seconds 3
  $rc = [Nv]::Save($w.Id)
  if ($rc -ne 0) { Say "$($w.S.Dev): SaveCustomDisplay failed ($rc) - reverting this monitor" 'Red'; [void][Nv]::Revert($w.Id); $failed++; continue }
  Say "$($w.S.Dev): $($w.Plan.width)x$($w.Plan.height)@$Hz tested and saved" 'Green'
}

# put every side monitor back where it was, on the wanted mode
Start-Sleep -Seconds 2
$tw = 1920; $th = 1080; if ($Sides -eq 'dsr') { $tw = 2560; $th = 1440 }
foreach ($w in $work) {
  $hzUse = $Hz; if (-not [Win]::HasMode($w.S.Dev, $tw, $th, $Hz)) { Say "$($w.S.Dev): Windows does not list ${tw}x${th}@$Hz" 'Yellow'; continue }
  $rc = [Win]::Stage($w.S.Dev, $tw, $th, $hzUse, $w.S.X, $w.S.Y); Say "$($w.S.Dev): stage ${tw}x${th}@$hzUse at x=$($w.S.X) -> $rc"
}
Say ("apply -> " + [Win]::ApplyStaged())
Start-Sleep -Seconds 3
Say ("end: " + (@(Get-Sides | ForEach-Object { ($_.Dev -replace '\\\\\.\\', '') + " at x=$($_.X) $($_.W)x$($_.H)@$($_.Hz)" }) -join ' | ')) $(if ($failed) { 'Yellow' } else { 'Green' })
exit $failed
