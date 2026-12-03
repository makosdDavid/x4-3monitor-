<#
  lock-displays.ps1 - forces the WORKING layout of 2026-11-24 14:30 back, whatever Windows did.

    P2714H  (DELD05F, dock HDMI->DVI)  1920x1080 @ 56 Hz  at -1920,180   YCbCr 4:2:2 8 bpc limited
    VG34VQL3A (AUS3438, laptop HDMI) 3440x1440 @ 100 Hz at 0,0      primary
    P2714H  (DELD05E, dock DP)    1920x1080 @ 56 Hz  at  3440,180   YCbCr 4:2:2 8 bpc limited
    laptop panel (NCP004D)        off

  Steps, each one repeated until it holds (up to -Tries rounds, -Wait s apart):
    1. EDID overrides with the 56 Hz modes present on EVERY port instance of both Dells (needs admin;
       a NEWLY written override only works after a reboot - the script says so).
    2. waits until both Dells are seen by Windows (after a replug / wake).
    3. colour of both Dells -> YCbCr 4:2:2 8 bpc (NVAPI, user policy).
    4. all four outputs staged, then ONE commit (so the driver checks the whole set at once).
    5. reads back; if anything differs, starts again.

  lock-displays.ps1            -> do it
  lock-displays.ps1 -WhatIf    -> show what it would do, change nothing
#>
param([switch]$WhatIf, [int]$Tries = 8, [int]$Wait = 4)
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$log = Join-Path $here 'state\lock-displays.log'
function Log($m, $c = 'Gray') { $l = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $m; Write-Host $l -ForegroundColor $c; try { Add-Content -LiteralPath $log -Value $l } catch {} }

$want = @(
  @{ Mon = 'DELD05F'; Name = 'left P2714H';  W = 1920; H = 1080; Hz = 56;  X = -1920; Y = 180; Primary = $false; Yuv = $true },
  @{ Mon = 'AUS3438'; Name = 'ultrawide'; W = 3440; H = 1440; Hz = 100; X = 0; Y = 0; Primary = $true; Yuv = $false },
  @{ Mon = 'DELD05E'; Name = 'P2714H';  W = 1920; H = 1080; Hz = 56;  X = 3440; Y = 180; Primary = $false; Yuv = $true }
)
$off = @('NCP004D')   # laptop panel: off

$src = @'
using System; using System.Runtime.InteropServices; using System.Collections.Generic;
public static class L3 {
 [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] public struct DISPLAY_DEVICE { public int cb; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)] public string DeviceName; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=128)] public string DeviceString; public int StateFlags; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=128)] public string DeviceID; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=128)] public string DeviceKey; }
 [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] public struct DEVMODE { [MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)] public string dmDeviceName; public short dmSpecVersion; public short dmDriverVersion; public short dmSize; public short dmDriverExtra; public int dmFields; public int dmPositionX; public int dmPositionY; public int dmDisplayOrientation; public int dmDisplayFixedOutput; public short dmColor; public short dmDuplex; public short dmYResolution; public short dmTTOption; public short dmCollate; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)] public string dmFormName; public short dmLogPixels; public int dmBitsPerPel; public int dmPelsWidth; public int dmPelsHeight; public int dmDisplayFlags; public int dmDisplayFrequency; public int a; public int b; public int c; public int d; public int e; public int f; public int g; public int h; }
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern bool EnumDisplayDevices(string dev, int n, ref DISPLAY_DEVICE dd, int flags);
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern bool EnumDisplaySettingsEx(string dev, int n, ref DEVMODE dm, int flags);
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int ChangeDisplaySettingsEx(string dev, ref DEVMODE dm, IntPtr h, int flags, IntPtr l);
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int ChangeDisplaySettingsEx(string dev, IntPtr dm, IntPtr h, int flags, IntPtr l);
 // one line per GPU output that has a monitor: gdiName|attached|monitorInterfacePath|w|h|hz|x|y
 public static List<string> Map(){ var r=new List<string>();
  for(int i=0;;i++){ var a=new DISPLAY_DEVICE(); a.cb=Marshal.SizeOf(typeof(DISPLAY_DEVICE)); if(!EnumDisplayDevices(null,i,ref a,0)) break;
   var m=new DISPLAY_DEVICE(); m.cb=Marshal.SizeOf(typeof(DISPLAY_DEVICE)); if(!EnumDisplayDevices(a.DeviceName,0,ref m,1)) continue; if(string.IsNullOrEmpty(m.DeviceID)) continue;
   var dm=new DEVMODE(); dm.dmSize=(short)Marshal.SizeOf(typeof(DEVMODE)); bool att=(a.StateFlags&1)!=0; if(att) EnumDisplaySettingsEx(a.DeviceName,-1,ref dm,0);
   r.Add(a.DeviceName+"|"+(att?1:0)+"|"+m.DeviceID+"|"+dm.dmPelsWidth+"|"+dm.dmPelsHeight+"|"+dm.dmDisplayFrequency+"|"+dm.dmPositionX+"|"+dm.dmPositionY); }
  return r; }
 public static int Stage(string dev,int w,int h,int hz,int x,int y,bool primary,bool test){ var dm=new DEVMODE(); dm.dmSize=(short)Marshal.SizeOf(typeof(DEVMODE)); dm.dmPelsWidth=w; dm.dmPelsHeight=h; dm.dmDisplayFrequency=hz; dm.dmBitsPerPel=32; dm.dmPositionX=x; dm.dmPositionY=y; dm.dmFields=0x20|0x40000|0x80000|0x100000|0x400000;
  int f = test ? 0x2 : (0x1|0x10000000|(primary?0x10:0)); return ChangeDisplaySettingsEx(dev, ref dm, IntPtr.Zero, f, IntPtr.Zero); }
 public static int Detach(string dev){ var dm=new DEVMODE(); dm.dmSize=(short)Marshal.SizeOf(typeof(DEVMODE)); dm.dmFields=0x20|0x80000|0x100000; return ChangeDisplaySettingsEx(dev, ref dm, IntPtr.Zero, 0x1|0x10000000, IntPtr.Zero); }
 public static int Commit(){ return ChangeDisplaySettingsEx(null, IntPtr.Zero, IntPtr.Zero, 0, IntPtr.Zero); }
 [DllImport("user32.dll")] static extern int SetDisplayConfig(uint np, IntPtr p, uint nm, IntPtr m, uint flags);
 // SDC_TOPOLOGY_EXTEND | SDC_APPLY: puts every connected monitor on the desktop (used when a Dell is connected but off the desktop)
 public static int Extend(){ return SetDisplayConfig(0, IntPtr.Zero, 0, IntPtr.Zero, 0x04|0x80); }
 // ---- NVAPI colour (NV_COLOR_DATA_V5) ----
 [DllImport("nvapi64.dll", EntryPoint="nvapi_QueryInterface", CallingConvention=CallingConvention.Cdecl)] static extern IntPtr NvQI(uint id);
 [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int D_Init();
 [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int D_IdPtr(uint id, IntPtr p);
 [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int D_IdByName(IntPtr name, out uint id);
 static T F<T>(uint id) where T : class { IntPtr p=NvQI(id); if(p==IntPtr.Zero) return null; return Marshal.GetDelegateForFunctionPointer(p, typeof(T)) as T; }
 static bool inited=false;
 public static uint NvId(string gdi){ if(!inited){ F<D_Init>(0x0150E828)(); inited=true; } IntPtr s=Marshal.StringToHGlobalAnsi(gdi); uint id; int r=F<D_IdByName>(0xAE457190)(s, out id); Marshal.FreeHGlobal(s); return r==0?id:0; }
 public static int Color(uint id, byte cmd, byte fmt, byte cm, byte rng, uint bpc, uint pol, out byte gotFmt){
  IntPtr c=Marshal.AllocHGlobal(24); for(int i=0;i<24;i++) Marshal.WriteByte(c,i,0);
  Marshal.WriteInt32(c,0,24|(5<<16)); Marshal.WriteInt16(c,4,24); Marshal.WriteByte(c,6,cmd);
  Marshal.WriteByte(c,8,fmt); Marshal.WriteByte(c,9,cm); Marshal.WriteByte(c,10,rng); Marshal.WriteInt32(c,12,(int)bpc); Marshal.WriteInt32(c,16,(int)pol);
  int r=F<D_IdPtr>(0x92F9D80D)(id,c); gotFmt=Marshal.ReadByte(c,8); Marshal.FreeHGlobal(c); return r; }
}
'@
if (-not ('L3' -as [type])) { Add-Type -TypeDefinition $src }
# monitor <-> GDI output mapping comes from DisplayConfig (diag\LinkProbe.cs): the plain EnumDisplayDevices
# call reports the same monitor for every output on this machine.
if (-not ('LinkProbe' -as [type])) { Add-Type -TypeDefinition (Get-Content -Raw -LiteralPath (Join-Path $here 'diag\LinkProbe.cs')) }

# active outputs: Dev, Att=$true, Mon, mode. Connected-but-off-desktop monitors: Dev=$null, Att=$false.
function Get-Outputs {
  $rep = [LinkProbe]::DisplayConfigReport(); $seen = @{}
  $map = @{}; foreach ($l in [L3]::Map()) { $p = $l -split '\|'; $map[$p[0]] = $p }
  foreach ($l in $rep) {
    if ($l -match '^ACTIVE (\\\\\.\\DISPLAY\d+) <- target \S+ on .*?\| ([A-Z]{3}[0-9A-F]{4}) ') {
      $dev = $Matches[1]; $mon = $Matches[2]; $seen[$mon] = 1; $p = $map[$dev]
      [pscustomobject]@{ Dev = $dev; Att = $true; Mon = $mon; W = [int]$p[3]; H = [int]$p[4]; Hz = [int]$p[5]; X = [int]$p[6]; Y = [int]$p[7] } }
  }
  foreach ($l in $rep) { if ($l -match '^TARGET \S+ on .*? available \| ([A-Z]{3}[0-9A-F]{4}) .*status=0x1') { if (-not $seen[$Matches[1]]) { $seen[$Matches[1]] = 1; [pscustomobject]@{ Dev = $null; Att = $false; Mon = $Matches[1]; W = 0; H = 0; Hz = 0; X = 0; Y = 0 } } } }
}
function Get-Fmt($dev) { $id = [L3]::NvId($dev); if (-not $id) { return -1 }; $f = [byte]0; [void][L3]::Color($id, 1, 0, 0, 0, 0, 0, [ref]$f); return $f }
function Test-Locked($outs) {
  foreach ($w in $want) { $o = $outs | Where-Object { $_.Mon -eq $w.Mon -and $_.Att } | Select-Object -First 1
    if (-not $o) { return "$($w.Name) not on the desktop" }
    if ($o.W -ne $w.W -or $o.H -ne $w.H -or $o.Hz -ne $w.Hz -or $o.X -ne $w.X -or $o.Y -ne $w.Y) { return ("{0} is {1}x{2}@{3} at {4},{5}" -f $w.Name, $o.W, $o.H, $o.Hz, $o.X, $o.Y) }
    if ($w.Yuv -and (Get-Fmt $o.Dev) -ne 1) { return "$($w.Name) colour is not 4:2:2" } }
  foreach ($m in $off) { if ($outs | Where-Object { $_.Mon -eq $m -and $_.Att }) { return "$m is still on" } }
  return $null
}

# ---- 1. EDID overrides on every instance of both Dells ----
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$missing = @()
foreach ($m in 'DELD05F', 'DELD05E') { Get-ChildItem "HKLM:\SYSTEM\CurrentControlSet\Enum\DISPLAY\$m" -ErrorAction SilentlyContinue | ForEach-Object { if (-not (Test-Path -LiteralPath (Join-Path $_.PSPath 'Device Parameters\EDID_OVERRIDE'))) { $missing += "$m\$($_.PSChildName)" } } }
if ($missing.Count -eq 0) { Log 'EDID overrides: present on every instance of both Dells.' }
elseif ($WhatIf) { Log ("EDID overrides missing on: {0} (would write them)" -f ($missing -join ', ')) 'Yellow' }
elseif (-not $admin) { Log ("EDID overrides missing on: {0}. Run from an ADMIN PowerShell to write them." -f ($missing -join ', ')) 'Yellow' }
else { & (Join-Path $here 'edid-56hz.ps1') -Apply -All; Log 'EDID overrides WRITTEN for the missing instances. They work after the next reboot (no GPU restart).' 'Yellow' }

# ---- 2-5. force the layout ----
for ($round = 1; $round -le $Tries; $round++) {
  $outs = @(Get-Outputs)
  $diff = Test-Locked $outs
  if (-not $diff) { Log "LOCKED: everything matches (round $round)." 'Green'; exit 0 }
  Log "round ${round}: $diff"
  $dells = @($want | Where-Object { $_.Yuv } | ForEach-Object { $w = $_; $outs | Where-Object { $_.Mon -eq $w.Mon } | Select-Object -First 1 })
  if (($dells | Measure-Object).Count -lt 2) { Log 'waiting for both Dells to show up (replug / wake)...'; if (-not $WhatIf) { Start-Sleep -Seconds $Wait }; continue }
  $notOn = @($want | Where-Object { $w = $_; -not ($outs | Where-Object { $_.Mon -eq $w.Mon -and $_.Att }) })
  if ($notOn.Count -gt 0) {
    if ($WhatIf) { Log ("   would put on the desktop: {0} (extend all)" -f (($notOn | ForEach-Object { $_.Name }) -join ', ')); Log 'WhatIf: nothing changed.' 'Yellow'; exit 0 }
    $rc = [L3]::Extend(); Log ("   {0} connected but off the desktop -> extend all: rc {1}" -f (($notOn | ForEach-Object { $_.Name }) -join ', '), $rc)
    Start-Sleep -Seconds $Wait; $outs = @(Get-Outputs)
  }
  if ($WhatIf) {
    foreach ($w in $want) { $o = $outs | Where-Object { $_.Mon -eq $w.Mon } | Select-Object -First 1; if ($o) { Log ("   would set {0} [{1}] -> {2}x{3}@{4} at {5},{6}{7}; CDS_TEST alone = {8}" -f $w.Name, $o.Dev, $w.W, $w.H, $w.Hz, $w.X, $w.Y, $(if ($w.Yuv) { ', 4:2:2' } else { '' }), [L3]::Stage($o.Dev, $w.W, $w.H, $w.Hz, $w.X, $w.Y, $w.Primary, $true)) } }
    foreach ($m in $off) { $o = $outs | Where-Object { $_.Mon -eq $m -and $_.Att }; if ($o) { Log "   would switch off $m [$($o.Dev)]" } }
    Log 'WhatIf: nothing changed.' 'Yellow'; exit 0
  }
  # colour first: frees bandwidth before the modes are asked for
  foreach ($w in ($want | Where-Object { $_.Yuv })) { $o = $outs | Where-Object { $_.Mon -eq $w.Mon } | Select-Object -First 1; if ($o -and $o.Att) { $id = [L3]::NvId($o.Dev); $f = [byte]0; $rc = [L3]::Color($id, 2, 1, 2, 1, 2, 0, [ref]$f); if ($rc -ne 0) { Log "   colour 4:2:2 on $($w.Name): rc $rc" } } }
  Start-Sleep -Milliseconds 800
  # laptop panel off, the two Dells first (smaller), the ultrawide last as primary - then one commit
  foreach ($m in $off) { $o = $outs | Where-Object { $_.Mon -eq $m -and $_.Att }; if ($o) { [void][L3]::Detach($o.Dev) } }
  $codes = @()
  foreach ($w in ($want | Sort-Object { -not $_.Yuv })) { $o = $outs | Where-Object { $_.Mon -eq $w.Mon } | Select-Object -First 1; if ($o) { $codes += ('{0}={1}' -f $w.Name, [L3]::Stage($o.Dev, $w.W, $w.H, $w.Hz, $w.X, $w.Y, $w.Primary, $false)) } }
  $c = [L3]::Commit()
  Log ("   staged {0}; commit {1}" -f ($codes -join ' '), $c)
  Start-Sleep -Seconds $Wait
  # colour again after the mode change (the driver may reset it on a new mode)
  foreach ($w in ($want | Where-Object { $_.Yuv })) { $o = @(Get-Outputs) | Where-Object { $_.Mon -eq $w.Mon -and $_.Att } | Select-Object -First 1; if ($o -and (Get-Fmt $o.Dev) -ne 1) { $id = [L3]::NvId($o.Dev); $f = [byte]0; [void][L3]::Color($id, 2, 1, 2, 1, 2, 0, [ref]$f) } }
}
$diff = Test-Locked @(Get-Outputs)
if ($diff) { Log "NOT LOCKED after $Tries rounds: $diff" 'Red'; exit 1 } else { Log 'LOCKED.' 'Green'; exit 0 }
