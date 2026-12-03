<#
  set-dock-56.ps1 - puts BOTH dock Dells on 1920x1080 @ 56 Hz in ONE driver commit
  (the 56 Hz modes come from edid-56hz.ps1). Both are staged first and applied together, so the
  driver validates the pair as one set and can pick YCbCr 4:2:2 for both.

  Default : test only (CDS_TEST per screen + current state), changes nothing.
  -Apply  : applies. If you do not press K within 20 s it switches back to the previous modes.

  Side screens = every desktop output except the one at 0,0 (ultrawide) and except >=120 Hz (laptop panel).
  Left one goes to x=-1920, right one to x=3440, both at y=180.
#>
param([switch]$Apply, [int]$Hz = 56)
$ErrorActionPreference = 'Stop'
$src = @'
using System; using System.Runtime.InteropServices; using System.Collections.Generic;
public static class D56 {
 [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] public struct DISPLAY_DEVICE { public int cb; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)] public string DeviceName; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=128)] public string DeviceString; public int StateFlags; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=128)] public string DeviceID; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=128)] public string DeviceKey; }
 [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] public struct DEVMODE { [MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)] public string dmDeviceName; public short dmSpecVersion; public short dmDriverVersion; public short dmSize; public short dmDriverExtra; public int dmFields; public int dmPositionX; public int dmPositionY; public int dmDisplayOrientation; public int dmDisplayFixedOutput; public short dmColor; public short dmDuplex; public short dmYResolution; public short dmTTOption; public short dmCollate; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)] public string dmFormName; public short dmLogPixels; public int dmBitsPerPel; public int dmPelsWidth; public int dmPelsHeight; public int dmDisplayFlags; public int dmDisplayFrequency; public int a; public int b; public int c; public int d; public int e; public int f; public int g; public int h; }
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern bool EnumDisplayDevices(string dev, int n, ref DISPLAY_DEVICE dd, int flags);
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern bool EnumDisplaySettingsEx(string dev, int n, ref DEVMODE dm, int flags);
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int ChangeDisplaySettingsEx(string dev, ref DEVMODE dm, IntPtr h, int flags, IntPtr l);
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int ChangeDisplaySettingsEx(string dev, IntPtr dm, IntPtr h, int flags, IntPtr l);
 public static DEVMODE Cur(string dev){ var dm=new DEVMODE(); dm.dmSize=(short)Marshal.SizeOf(typeof(DEVMODE)); EnumDisplaySettingsEx(dev,-1,ref dm,0); return dm; }
 public static List<string> Outputs(){ var r=new List<string>(); for(int i=0;;i++){ var a=new DISPLAY_DEVICE(); a.cb=Marshal.SizeOf(typeof(DISPLAY_DEVICE)); if(!EnumDisplayDevices(null,i,ref a,0)) break; if((a.StateFlags&1)==0) continue; r.Add(a.DeviceName);} return r; }
 public static int Stage(string dev,int w,int h,int hz,int x,int y,int flags){ var dm=new DEVMODE(); dm.dmSize=(short)Marshal.SizeOf(typeof(DEVMODE)); dm.dmPelsWidth=w; dm.dmPelsHeight=h; dm.dmDisplayFrequency=hz; dm.dmBitsPerPel=32; dm.dmPositionX=x; dm.dmPositionY=y; dm.dmFields=0x20|0x40000|0x80000|0x100000|0x400000; return ChangeDisplaySettingsEx(dev, ref dm, IntPtr.Zero, flags, IntPtr.Zero); }
 public static int Commit(){ return ChangeDisplaySettingsEx(null, IntPtr.Zero, IntPtr.Zero, 0, IntPtr.Zero); }
 // ---- NVAPI colour control (NV_COLOR_DATA_V5, 24 bytes) ----
 [DllImport("nvapi64.dll", EntryPoint="nvapi_QueryInterface", CallingConvention=CallingConvention.Cdecl)] static extern IntPtr NvQI(uint id);
 [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int D_Init();
 [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int D_IdPtr(uint id, IntPtr p);
 [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int D_IdByName(IntPtr name, out uint id);
 static T F<T>(uint id) where T : class { IntPtr p=NvQI(id); if(p==IntPtr.Zero) return null; return Marshal.GetDelegateForFunctionPointer(p, typeof(T)) as T; }
 static bool inited=false;
 public static uint NvId(string gdi){ if(!inited){ F<D_Init>(0x0150E828)(); inited=true; } IntPtr s=Marshal.StringToHGlobalAnsi(gdi); uint id; int r=F<D_IdByName>(0xAE457190)(s, out id); Marshal.FreeHGlobal(s); return r==0?id:0; }
 // cmd 1=GET 2=SET 3=IS_SUPPORTED. fmt 0=RGB 1=YUV422. cm 0=RGB 2=YCC709. rng 0=VESA(full) 1=CEA(limited). bpc 2=8. pol 0=USER 1=BEST_QUALITY(default)
 public static int Color(uint id, byte cmd, byte fmt, byte cm, byte rng, uint bpc, uint pol, out string got){
  IntPtr c=Marshal.AllocHGlobal(24); for(int i=0;i<24;i++) Marshal.WriteByte(c,i,0);
  Marshal.WriteInt32(c,0,24|(5<<16)); Marshal.WriteInt16(c,4,24); Marshal.WriteByte(c,6,cmd);
  Marshal.WriteByte(c,8,fmt); Marshal.WriteByte(c,9,cm); Marshal.WriteByte(c,10,rng); Marshal.WriteInt32(c,12,(int)bpc); Marshal.WriteInt32(c,16,(int)pol);
  int r=F<D_IdPtr>(0x92F9D80D)(id,c);
  got=string.Format("fmt={0} colorimetry={1} range={2} bpc={3} policy={4}", Marshal.ReadByte(c,8), Marshal.ReadByte(c,9), Marshal.ReadByte(c,10), Marshal.ReadInt32(c,12), Marshal.ReadInt32(c,16));
  Marshal.FreeHGlobal(c); return r; }
}
'@
if (-not ('D56' -as [type])) { Add-Type -TypeDefinition $src }

$sides = @()
foreach ($o in [D56]::Outputs()) { $c = [D56]::Cur($o); if (($c.dmPositionX -eq 0 -and $c.dmPositionY -eq 0) -or $c.dmDisplayFrequency -ge 120) { continue }; $sides += [pscustomobject]@{ Dev = $o; X = $c.dmPositionX; Y = $c.dmPositionY; W = $c.dmPelsWidth; H = $c.dmPelsHeight; Hz = $c.dmDisplayFrequency } }
if ($sides.Count -ne 2) { Write-Host "Expected 2 side screens, found $($sides.Count): $($sides | Out-String)" -ForegroundColor Red; exit 1 }
$sides = $sides | Sort-Object X
$target = @(@{ X = -1920; Y = 180 }, @{ X = 3440; Y = 180 })
for ($i = 0; $i -lt 2; $i++) { $s = $sides[$i]; Write-Host ("{0} {1}: now {2}x{3}@{4} at {5},{6}  -> 1920x1080@{7} at {8},{9}" -f ('LEFT ','RIGHT')[$i], $s.Dev, $s.W, $s.H, $s.Hz, $s.X, $s.Y, $Hz, $target[$i].X, $target[$i].Y) }

foreach ($s in $sides) {
  $s | Add-Member NvId ([D56]::NvId($s.Dev))
  $g = ''; $rc = [D56]::Color($s.NvId, 1, 0, 0, 0, 0, 0, [ref]$g); Write-Host ("   {0} nvId=0x{1:X8} colour now: {2} (rc {3})" -f $s.Dev, $s.NvId, $g, $rc)
  $g = ''; $rc = [D56]::Color($s.NvId, 3, 1, 2, 1, 2, 0, [ref]$g); Write-Host ("   {0} YCbCr 4:2:2 8bpc supported: rc {1} (0 = yes)" -f $s.Dev, $rc)
}

if (-not $Apply) {
  for ($i = 0; $i -lt 2; $i++) { $rc = [D56]::Stage($sides[$i].Dev, 1920, 1080, $Hz, $target[$i].X, $target[$i].Y, 0x2); Write-Host ("   CDS_TEST {0} 1920x1080@{1} alone (other one unchanged): {2}" -f $sides[$i].Dev, $Hz, $rc) }
  Write-Host 'Test only, nothing changed. (-2 here can just mean "does not fit while the other one stays as it is".)' -ForegroundColor Yellow
  exit 0
}

# 1) both Dells to YCbCr 4:2:2 8 bpc limited (half the bandwidth of RGB per pixel at 1080p)
foreach ($s in $sides) { $g = ''; $rc = [D56]::Color($s.NvId, 2, 1, 2, 1, 2, 0, [ref]$g); Write-Host ("colour SET 4:2:2 on {0}: rc {1}" -f $s.Dev, $rc) }
Start-Sleep -Seconds 2
# 2) stage both modes (CDS_UPDATEREGISTRY|CDS_NORESET), then one commit
$codes = @(); for ($i = 0; $i -lt 2; $i++) { $codes += [D56]::Stage($sides[$i].Dev, 1920, 1080, $Hz, $target[$i].X, $target[$i].Y, 0x10000001) }
$commit = [D56]::Commit()
Start-Sleep -Seconds 3
Write-Host ("stage codes: {0}   commit: {1}" -f ($codes -join ','), $commit)
foreach ($s in $sides) { $c = [D56]::Cur($s.Dev); Write-Host ("   {0} now {1}x{2}@{3} at {4},{5}" -f $s.Dev, $c.dmPelsWidth, $c.dmPelsHeight, $c.dmDisplayFrequency, $c.dmPositionX, $c.dmPositionY) }

Write-Host 'Press K within 20 s to KEEP. Otherwise it goes back.' -ForegroundColor Cyan
$keep = $false; $t0 = Get-Date
while (((Get-Date) - $t0).TotalSeconds -lt 20) { if ([Console]::KeyAvailable) { $k = [Console]::ReadKey($true); if ($k.Key -eq 'K') { $keep = $true; break } }; Start-Sleep -Milliseconds 200 }
if ($keep) { Write-Host 'KEPT.' -ForegroundColor Green; exit 0 }
foreach ($s in $sides) { [void][D56]::Stage($s.Dev, $s.W, $s.H, $s.Hz, $s.X, $s.Y, 0x10000001) }
$rb = [D56]::Commit()
foreach ($s in $sides) { $g = ''; [void][D56]::Color($s.NvId, 2, 0xFF, 0xFF, 0xFF, 0, 1, [ref]$g) }   # colour back to driver default (BEST_QUALITY)
Write-Host "Reverted (commit $rb, colour back to driver default)." -ForegroundColor Yellow
