#Requires -Version 7.0
param([Parameter(Mandatory)][string]$App,[Parameter(Mandatory)][string]$Output,[ValidateSet('en','zh-CN')][string]$Language='en')
$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Drawing
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class NativeLayout {
 [StructLayout(LayoutKind.Sequential)] public struct Rect {public int X,Y,Right,Bottom;}
 [StructLayout(LayoutKind.Sequential)] public struct Point {public int X,Y;}
 [DllImport("user32")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr ctx);
 [DllImport("user32")] public static extern IntPtr GetWindow(IntPtr hwnd,uint command);
 [DllImport("user32")] public static extern uint GetDpiForWindow(IntPtr hwnd);
 [DllImport("user32")] public static extern bool GetClientRect(IntPtr hwnd,out Rect rect);
 [DllImport("user32")] public static extern bool PrintWindow(IntPtr hwnd,IntPtr dc,uint flags);
 [DllImport("user32")] public static extern bool PostMessage(IntPtr hwnd,uint msg,IntPtr wp,IntPtr lp);
 [DllImport("user32")] public static extern bool GetCursorPos(out Point p);
 [DllImport("user32")] public static extern bool SetCursorPos(int x,int y);
 [DllImport("user32")] public static extern void mouse_event(uint flags,uint dx,uint dy,uint delta,UIntPtr extra);
 [DllImport("user32")] public static extern IntPtr GetForegroundWindow();
 [DllImport("user32")] public static extern bool ClientToScreen(IntPtr hwnd,ref Point p);
 [DllImport("user32")] public static extern bool SetWindowPos(IntPtr hwnd,IntPtr after,int x,int y,int width,int height,uint flags);
 [DllImport("user32")] public static extern bool SetForegroundWindow(IntPtr hwnd);
 [DllImport("user32")] public static extern bool IsWindowVisible(IntPtr hwnd);
}
'@
[void][NativeLayout]::SetThreadDpiAwarenessContext([IntPtr](-4))
$null=New-Item -ItemType Directory -Force "$Output/user","$Output/legacy/profiles"
$env:CFW_NATIVE_HOME=(Resolve-Path "$Output/user").Path
$env:CFW_LEGACY_HOME=(Resolve-Path "$Output/legacy").Path
$port=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
$port.Start();$mixed=$port.LocalEndpoint.Port;$port.Stop()
[IO.File]::WriteAllLines("$env:CFW_NATIVE_HOME/settings.yaml",@("mode: rule","log-level: info","mixed-port: $mixed","language: $Language","showNotifications: false"))
[IO.File]::WriteAllLines("$env:CFW_LEGACY_HOME/profiles/list.yml",@('index: 0','files:','  - {name: Local profile, time: local.yml, url: ""}','  - {name: Example subscription, time: remote.yml, url: "https://example.invalid/profile.yaml", homeWeb: "https://example.invalid/"}'))
foreach ($file in 'local.yml','remote.yml'){[IO.File]::WriteAllLines("$env:CFW_LEGACY_HOME/profiles/$file",@('proxies: [{name: Demo, type: http, server: 127.0.0.1, port: 65534}]','proxy-groups: [{name: Select, type: select, proxies: [DIRECT, REJECT, Demo]}]',"rules: ['DOMAIN-SUFFIX,example.invalid,Select', 'MATCH,Select']"))}
$savedCursor=[NativeLayout+Point]::new();[void][NativeLayout]::GetCursorPos([ref]$savedCursor)
$pro=Start-Process $App -PassThru
function Capture([IntPtr]$handle,[bool]$screen=$false) {
 $r=[NativeLayout+Rect]::new()
 if(![NativeLayout]::GetClientRect($handle,[ref]$r)){throw 'GetClientRect failed'}
 $bmp=[Drawing.Bitmap]::new($r.Right,$r.Bottom,[Drawing.Imaging.PixelFormat]::Format24bppRgb)
 $g=[Drawing.Graphics]::FromImage($bmp)
 if($screen){$at=[NativeLayout+Point]::new();[void][NativeLayout]::ClientToScreen($handle,[ref]$at);try{$g.CopyFromScreen($at.X,$at.Y,0,0,$bmp.Size)}finally{$g.Dispose()};return $bmp}
 $dc=$g.GetHdc()
 try {if(![NativeLayout]::PrintWindow($handle,$dc,3)){throw 'Window capture failed'}}
 finally {$g.ReleaseHdc($dc);$g.Dispose()}
 return $bmp
}
function HeaderHash($bmp,[double]$scale){
 $region=$bmp.Clone([Drawing.Rectangle]::new([int](172*$scale),[int](29*$scale),$bmp.Width-[int](177*$scale),[int](70*$scale)),[Drawing.Imaging.PixelFormat]::Format24bppRgb)
 $stream=[IO.MemoryStream]::new()
 try{$region.Save($stream,[Drawing.Imaging.ImageFormat]::Bmp);return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream.ToArray()))}
 finally{$region.Dispose();$stream.Dispose()}
}
function ClickView([IntPtr]$view,[int]$x,[int]$y) {
 $point=[IntPtr](($y -shl 16) -bor $x)
 foreach($m in 512,513,514){$buttons=if($m -eq 513){1}else{0};[void][NativeLayout]::PostMessage($view,$m,[IntPtr]$buttons,$point)}
}
function MenuClick([double]$x,[double]$y,[bool]$right=$false){
 $p=[NativeLayout+Point]::new();$p.X=[int]($x*$scale);$p.Y=[int]($y*$scale)
 [void][NativeLayout]::SetForegroundWindow($handle);if([NativeLayout]::GetForegroundWindow() -ne $handle){
   $shell=New-Object -ComObject WScript.Shell;[void]$shell.AppActivate($pro.Id);Start-Sleep -Milliseconds 160
   [void][NativeLayout]::SetForegroundWindow($handle)
 }
 if([NativeLayout]::GetForegroundWindow() -ne $handle){throw "Test window lost focus; active $([NativeLayout]::GetForegroundWindow()), expected $handle"}
 [void][NativeLayout]::ClientToScreen($view,[ref]$p);[void][NativeLayout]::SetCursorPos($p.X,$p.Y);Start-Sleep -Milliseconds 55
 $down,$up=if($right){8,16}else{2,4};[NativeLayout]::mouse_event($down,0,0,0,[UIntPtr]::Zero);Start-Sleep -Milliseconds 50;[NativeLayout]::mouse_event($up,0,0,0,[UIntPtr]::Zero);Start-Sleep -Milliseconds 300
}
function MenuFrame($name){$b=Capture $handle;$b.Save("$Output/$name.png",[Drawing.Imaging.ImageFormat]::Png);$b.Dispose()}
function Find-Line($bmp,[int]$start,[int]$end,[double]$scale) {
 foreach($y in ([int](98*$scale)..[int](110*$scale))){$hits=0;$total=0
   for($x=$start;$x -lt $end;$x+=4){$total++;$c=$bmp.GetPixel($x,$y);if($c.R -eq 220 -and $c.G -eq 220 -and $c.B -eq 220){$hits++}}
   if($hits -gt $total*.96){$y}
 }
}
try {
 $handle=[IntPtr]::Zero
 for($i=0;$i -lt 90;$i++){
   $pro.Refresh();$handle=$pro.MainWindowHandle
   if($handle -ne [IntPtr]::Zero){$r=[NativeLayout+Rect]::new();[void][NativeLayout]::GetClientRect($handle,[ref]$r);if($r.Right -gt 600){break}}
   if($pro.HasExited){throw 'Application terminated'}
   Start-Sleep -Milliseconds 180
 }
 if($handle -eq [IntPtr]::Zero){throw 'Missing application window'}
 $scale=[NativeLayout]::GetDpiForWindow($handle)/96.
 $view=[NativeLayout]::GetWindow($handle,5);if($view -eq [IntPtr]::Zero){$view=$handle}
 [void][NativeLayout]::SetWindowPos($handle,[IntPtr](-1),0,0,0,0,3)
 [void][NativeLayout]::SetForegroundWindow($handle)
 $ready=$false
 for($i=0;$i -lt 45;$i++){
   $bmp=Capture $handle
   $lines=@(Find-Line $bmp ([int](180*$scale)) ($bmp.Width-4) $scale)
   $badge=$false
   for($y=[int]($bmp.Height-37*$scale);$y -lt $bmp.Height;$y+=2){for($x=15;$x -lt 150*$scale;$x+=3){$c=$bmp.GetPixel($x,$y);if($c.R -eq 65 -and $c.G -eq 184 -and $c.B -eq 131){$badge=$true;break}};if($badge){break}}
   if($badge){$ready=$true;$bmp.Dispose();break}
   if($i -eq 44){$bmp.Save("$Output/capture-diagnostic.png")}
   $bmp.Dispose();Start-Sleep -Milliseconds 220
 }
 if(!$ready){throw 'The compositor did not return a connected dashboard frame'}
 $pages=@('general','proxies','profiles','logs','connections','settings','core')
 $hashes=@()
 for($i=0;$i -lt $pages.Count;$i++){
   [void][NativeLayout]::GetClientRect($handle,[ref]$r)
   $y=[int](105*$scale+[Math]::Min(399*$scale,$r.Bottom-171*$scale)*($i+.5)/7)
   MenuClick 85 ($y/$scale)
   $point=[IntPtr]((($r.Bottom-9) -shl 16) -bor ($r.Right-9));[void][NativeLayout]::PostMessage($view,512,[IntPtr]::Zero,$point)
   $settled=$false
   for($frame=0;$frame -lt 35;$frame++){
     if($frame -in 6,18){
       if([NativeLayout]::GetForegroundWindow() -ne $handle){[void][NativeLayout]::SetForegroundWindow($handle)}
       if([NativeLayout]::GetForegroundWindow() -eq $handle){
         $target=[NativeLayout+Point]::new();$target.X=[int](85*$scale);$target.Y=$y
         [void][NativeLayout]::ClientToScreen($view,[ref]$target);[void][NativeLayout]::SetCursorPos($target.X,$target.Y)
         Start-Sleep -Milliseconds 60;[NativeLayout]::mouse_event(2,0,0,0,[UIntPtr]::Zero);Start-Sleep -Milliseconds 50;[NativeLayout]::mouse_event(4,0,0,0,[UIntPtr]::Zero)
         $target=[NativeLayout+Point]::new();$target.X=$r.Right-12;$target.Y=$r.Bottom-12;[void][NativeLayout]::ClientToScreen($view,[ref]$target);[void][NativeLayout]::SetCursorPos($target.X,$target.Y)
       }
     }
     Start-Sleep -Milliseconds 180
     $bmp=Capture $handle ($frame % 2 -eq 1)
     $hash=HeaderHash $bmp $scale
     $rail=$bmp.GetPixel([int](7*$scale),$y)
     $header=@(Find-Line $bmp ([int](172*$scale)) ($bmp.Width-4) $scale)
     if((($i -eq 0 -and $header.Count -eq 0) -or ($i -gt 0 -and $header.Count -gt 0)) -and $rail.R -ne 245 -and $hashes -notcontains $hash){$settled=$true;break}
     if($frame -eq 34){$bmp.Save("$Output/settle-diagnostic.png");Write-Host "y=$y rail=$($rail.R) header=$header priorHashes=$($hashes.Count) geometry=$($r.Right)x$($r.Bottom)"}
     $bmp.Dispose()
   }
   if(!$settled){throw "The compositor did not present $($pages[$i])"}
   $hashes+=$hash
   try {
    $left=@(Find-Line $bmp ([int](2*$scale)) ([int](168*$scale)) $scale)
    $right=@(Find-Line $bmp ([int](172*$scale)) ($bmp.Width-4) $scale)
    if(!$left.Count -or ($i -eq 0 -and $right.Count) -or ($i -gt 0 -and ($left -join ',') -ne ($right -join ','))){throw "Divider mismatch $($pages[$i]): $left / $right"}
    $name=Join-Path $Output ($pages[$i]+'.png');$bmp.Save($name,[Drawing.Imaging.ImageFormat]::Png)
    "$($pages[$i]) $($bmp.Width)x$($bmp.Height), $($scale*100)%, divider $left"
   } finally {$bmp.Dispose()}
   if($pages[$i] -eq 'profiles'){
     MenuClick 571 139 $true; MenuFrame 'subscription-menu-lower'; MenuClick 178 545
     MenuClick 571 129 $true; MenuFrame 'subscription-menu'
     MenuClick 627 344; MenuFrame 'profile-proxies'; MenuClick 750 57
     MenuClick 571 139 $true; MenuClick 627 386; MenuFrame 'profile-rules'; MenuClick 750 57
     MenuClick 255 139 $true; MenuFrame 'local-menu'; MenuClick 178 545
   }
 }
 if(($hashes|Select-Object -Unique).Count -ne 7){throw 'Page headers did not change normally'}
 $watch=[Diagnostics.Stopwatch]::StartNew()
 ClickView $view ($r.Right-[int](22*$scale)) ([int](13*$scale))
 while([NativeLayout]::IsWindowVisible($handle) -and $watch.ElapsedMilliseconds -lt 3000){Start-Sleep -Milliseconds 8}
 $hidden=$watch.ElapsedMilliseconds
 if([NativeLayout]::IsWindowVisible($handle)){throw 'Close button did not hide the window'}
 "Close button hid window to tray in $hidden ms."
} finally {
 [void][NativeLayout]::SetCursorPos($savedCursor.X,$savedCursor.Y)
 if(!$pro.HasExited){[void][NativeLayout]::PostMessage($handle,274,[IntPtr]0xf060,[IntPtr]::Zero);if(!$pro.WaitForExit(5000)){$pro.Kill()}}
}



