<#
force-mode.ps1 - send ONE resolution straight to the side screens, no pre-test and no mode-list check.

  force-mode.ps1                          every side screen -> 1920x1080@60
  force-mode.ps1 -W 2560 -H 1440          another resolution
  force-mode.ps1 -Device DISPLAY2         only this output

Side screen = every output of the desktop except the main one (the one at 0,0) and except a panel running at
120 Hz or more (the laptop's own 144 Hz panel). Outputs are picked by position, not by monitor name: the
plain Windows call reports the same monitor name for all of them on this machine.

The call is ChangeDisplaySettingsEx with CDS_UPDATEREGISTRY: if the graphics driver takes the mode it is
applied at once; if the driver answers -2 nothing changes. The answer printed is the driver's own.
#>
param([string]$Device = '', [int]$W = 1920, [int]$H = 1080, [int]$Hz = 60)

$src = @'
using System; using System.Runtime.InteropServices; using System.Collections.Generic;
public class ForceMode {
 [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] public struct DEVMODE { [MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)] public string dmDeviceName; public short dmSpecVersion; public short dmDriverVersion; public short dmSize; public short dmDriverExtra; public int dmFields; public int dmPositionX; public int dmPositionY; public int dmDisplayOrientation; public int dmDisplayFixedOutput; public short dmColor; public short dmDuplex; public short dmYResolution; public short dmTTOption; public short dmCollate; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)] public string dmFormName; public short dmLogPixels; public int dmBitsPerPel; public int dmPelsWidth; public int dmPelsHeight; public int dmDisplayFlags; public int dmDisplayFrequency; public int a; public int b; public int c; public int d; public int e; public int f; public int g; public int h; }
 [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] public struct DISPLAY_DEVICE { public int cb; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=32)] public string DeviceName; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=128)] public string DeviceString; public int StateFlags; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=128)] public string DeviceID; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=128)] public string DeviceKey; }
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int ChangeDisplaySettingsEx(string dev, ref DEVMODE dm, IntPtr hwnd, int flags, IntPtr lp);
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern bool EnumDisplayDevices(string dev, int n, ref DISPLAY_DEVICE dd, int flags);
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern bool EnumDisplaySettingsEx(string dev, int n, ref DEVMODE dm, int flags);
 public static List<string> Outputs(){ var r=new List<string>(); for(int i=0;;i++){ var a=new DISPLAY_DEVICE(); a.cb=Marshal.SizeOf(typeof(DISPLAY_DEVICE)); if(!EnumDisplayDevices(null,i,ref a,0)) break; if((a.StateFlags & 1)==0) continue; var dm=new DEVMODE(); dm.dmSize=(short)Marshal.SizeOf(typeof(DEVMODE)); if(!EnumDisplaySettingsEx(a.DeviceName,-1,ref dm,0)) continue; r.Add(a.DeviceName+"|"+dm.dmPositionX+"|"+dm.dmPositionY+"|"+dm.dmPelsWidth+"|"+dm.dmPelsHeight+"|"+dm.dmDisplayFrequency); } return r; }
 public static string Current(string dev){ var dm=new DEVMODE(); dm.dmSize=(short)Marshal.SizeOf(typeof(DEVMODE)); if(!EnumDisplaySettingsEx(dev,-1,ref dm,0)) return "?"; return dm.dmPelsWidth+"x"+dm.dmPelsHeight+"@"+dm.dmDisplayFrequency; }
 public static int Set(string dev,int w,int h,int hz){ var dm=new DEVMODE(); dm.dmSize=(short)Marshal.SizeOf(typeof(DEVMODE)); dm.dmPelsWidth=w; dm.dmPelsHeight=h; dm.dmDisplayFrequency=hz; dm.dmBitsPerPel=32; dm.dmFields=0x40000|0x80000|0x100000|0x400000; return ChangeDisplaySettingsEx(dev, ref dm, IntPtr.Zero, 0x1, IntPtr.Zero); }
}
'@
Add-Type -TypeDefinition $src

$outs = @([ForceMode]::Outputs() | ForEach-Object { $p = $_ -split '\|'; [pscustomobject]@{ Dev = $p[0]; X = [int]$p[1]; Y = [int]$p[2]; W = [int]$p[3]; H = [int]$p[4]; Hz = [int]$p[5] } })
if ($Device) { $targets = @($outs | Where-Object { $_.Dev -like "*$Device" }) }
else { $targets = @($outs | Where-Object { -not ($_.X -eq 0 -and $_.Y -eq 0) -and $_.Hz -lt 120 } | Sort-Object X) }
if (-not $targets.Count) { Write-Host 'No side screen is part of the desktop right now.' -ForegroundColor Yellow; exit 2 }
$exit = 0
foreach ($t in $targets) {
    $rc = [ForceMode]::Set($t.Dev, $W, $H, $Hz)
    Start-Sleep -Seconds 2
    $after = [ForceMode]::Current($t.Dev)
    $what = switch ($rc) { 0 { 'APPLIED' } 1 { 'needs a restart' } -1 { 'FAILED (driver error)' } -2 { 'REFUSED by the graphics driver (bad mode for this output right now)' } default { "code $rc" } }
    $col = if ($rc -eq 0) { 'Green' } else { 'Red' }
    Write-Host ("{0} at x={1} : asked {2}x{3}@{4} -> driver answer {5} = {6}   [before {7}x{8}@{9}, now {10}]" -f ($t.Dev -replace '\\\\\.\\', ''), $t.X, $W, $H, $Hz, $rc, $what, $t.W, $t.H, $t.Hz, $after) -ForegroundColor $col
    if ($rc -ne 0) { $exit = 1 }
}
exit $exit
