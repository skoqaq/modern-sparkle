#Requires -Version 7.0
param([string]$App,[string]$Work,[string]$Output,[switch]$ExpectService,[switch]$ClickClose,[string]$ProfilesOutput)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public class CfwTestWindow {
  [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
  [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr h,uint cmd);
  [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr h,out Rect r);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out Rect r);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr dc, uint flags);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h,uint msg,IntPtr w,IntPtr l);
  [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder sb, int max);
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc p, IntPtr l);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  public static IntPtr FindFlutterWindow(uint targetPid) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((hwnd, l) => {
      uint pid;
      GetWindowThreadProcessId(hwnd, out pid);
      if (pid == targetPid) {
        var sb = new StringBuilder(128);
        GetClassName(hwnd, sb, 128);
        if (sb.ToString() == "FLUTTER_RUNNER_WIN32_WINDOW") {
          found = hwnd;
          return false;
        }
      }
      return true;
    }, IntPtr.Zero);
    return found;
  }
}
'@
[void][CfwTestWindow]::SetThreadDpiAwarenessContext([IntPtr](-4))
$env:CFW_NATIVE_HOME = Join-Path $Work 'user'
$env:CFW_LEGACY_HOME = Join-Path $Work 'legacy'
$pro = Start-Process $App -PassThru
try {
  $h = [IntPtr]::Zero
  for ($i = 0; $i -lt 100; $i++) {
    $pro.Refresh()
    $h = [CfwTestWindow]::FindFlutterWindow([uint32]$pro.Id)
    if($h -eq [IntPtr]::Zero) { $h = $pro.MainWindowHandle }
    if($h -ne [IntPtr]::Zero) { break }
    if($pro.HasExited){throw "GUI exited $($pro.ExitCode)"}
    Start-Sleep -Milliseconds 150
  }
  if($h -eq [IntPtr]::Zero){throw 'Window did not appear'}
  Start-Sleep -Seconds 2
  $r=New-Object CfwTestWindow+Rect
  for ($i=0;$i -lt 50;$i++){
    $pro.Refresh()
    $fw = [CfwTestWindow]::FindFlutterWindow([uint32]$pro.Id)
    if($fw -ne [IntPtr]::Zero){ $h = $fw } else { $h = $pro.MainWindowHandle }
    if($h -ne [IntPtr]::Zero -and [CfwTestWindow]::GetWindowRect($h,[ref]$r) -and ($r.Right-$r.Left) -gt 500){break}
    Start-Sleep -Milliseconds 200
  }
  if(($r.Right-$r.Left) -le 500){throw 'No application window bounds'}
  $bmp=[Drawing.Bitmap]::new($r.Right-$r.Left,$r.Bottom-$r.Top)
  $g=[Drawing.Graphics]::FromImage($bmp)
  try {
    $ready = $false
    for($attempt=0; $attempt -lt 60; $attempt++){
      $dc=$g.GetHdc()
      try {if(![CfwTestWindow]::PrintWindow($h,$dc,2)){throw 'Window capture failed'}} finally {$g.ReleaseHdc($dc)}
      # Wait for the connected status dot and, when requested, for the service status dot.
      $side=$false; $service=$false
      for($x=8;$x -lt $bmp.Width*0.20;$x+=3){
        for($y=[int]($bmp.Height*0.91);$y -lt $bmp.Height;$y+=3){
          $c=$bmp.GetPixel($x,$y);if($c.R -eq 65 -and $c.G -eq 184 -and $c.B -eq 131){$side=$true;break}
        }
        if($side){break}
      }
      if($ExpectService -and $side){
        for($x=[int]($bmp.Width*0.28);$x -lt $bmp.Width*0.60;$x+=3){
          for($y=[int]($bmp.Height*0.18);$y -lt $bmp.Height*0.78;$y+=3){
            $c=$bmp.GetPixel($x,$y);if($c.R -eq 65 -and $c.G -eq 184 -and $c.B -eq 131){$service=$true;break}
          };if($service){break}
        }
      }
      if($side -and (!$ExpectService -or $service)){$ready=$true;break}
      Start-Sleep -Milliseconds 400
    }
    if(!$ready){$bmp.Save("$Output.failed.png",[Drawing.Imaging.ImageFormat]::Png);throw "Expected indicator missing, connection=$side service=$service"}
    $bmp.Save($Output,[Drawing.Imaging.ImageFormat]::Png)
    if($ProfilesOutput){
      $view=[CfwTestWindow]::GetWindow($h,5)
      $scale=[CfwTestWindow]::GetDpiForWindow($h)/96.0
      $y=[int](106*$scale+($bmp.Height-206*$scale)*2.5/7)
      $point=[IntPtr](($y -shl 16) -bor [int](85*$scale))
      foreach($msg in 512,513,514){$buttons=if($msg -eq 513){1}else{0};[void][CfwTestWindow]::PostMessage($view,$msg,[IntPtr]$buttons,$point)}
      Start-Sleep -Milliseconds 600
      $dc=$g.GetHdc()
      try {if(![CfwTestWindow]::PrintWindow($h,$dc,2)){throw 'Profiles capture failed'}} finally {$g.ReleaseHdc($dc)}
      $bmp.Save($ProfilesOutput,[Drawing.Imaging.ImageFormat]::Png)
    }
  } finally {$g.Dispose();$bmp.Dispose()}
  $watch=[Diagnostics.Stopwatch]::StartNew()
  if($ClickClose) {
    [void][CfwTestWindow]::SetForegroundWindow($h)
    Start-Sleep -Milliseconds 150
    $view=[CfwTestWindow]::GetWindow($h,5)
    if($view -eq [IntPtr]::Zero){$view=$h}
    $client=New-Object CfwTestWindow+Rect
    if(![CfwTestWindow]::GetClientRect($view,[ref]$client)){throw 'No Flutter client bounds'}
    $scale=[CfwTestWindow]::GetDpiForWindow($h)/96.0
    $x=$client.Right-[int](22*$scale);$y=[int](13*$scale)
    $point=[IntPtr](($y -shl 16) -bor $x)
    foreach($msg in 512,513,514){
      $buttons=if($msg -eq 513){1}else{0}
      if(![CfwTestWindow]::PostMessage($view,$msg,[IntPtr]$buttons,$point)){throw 'Close button input failed'}
      Start-Sleep -Milliseconds 50
    }
  } else {
    [void][CfwTestWindow]::PostMessage($h,274,[IntPtr]0xF060,[IntPtr]::Zero)
  }
  while([CfwTestWindow]::IsWindowVisible($h) -and $watch.ElapsedMilliseconds -lt 15000){Start-Sleep -Milliseconds 5}
  $hidden=$watch.ElapsedMilliseconds
  if([CfwTestWindow]::IsWindowVisible($h)){throw "Close did not hide the window to tray"}
  [PSCustomObject]@{WindowHiddenMs=$hidden;ProcessExitMs=$watch.ElapsedMilliseconds;App=$App}
} finally {
  if(!$pro.HasExited){
    $pro.Kill()
    [void]$pro.WaitForExit(3000)
  }
  Start-Sleep -Milliseconds 500
}


