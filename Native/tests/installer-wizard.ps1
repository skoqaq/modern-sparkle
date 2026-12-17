#Requires -Version 7.0
param(
  [Parameter(Mandatory)][string]$Installer,
  [Parameter(Mandatory)][string]$Destination,
  [Parameter(Mandatory)][string]$GroupName,
  [Parameter(Mandatory)][string]$Work,
  [ValidateSet('Native','Classic','MIUIX')][string]$Edition='Native',
  [ValidateSet('english','chinesesimp')][string]$Language='chinesesimp',
  [switch]$DesktopShortcut,[switch]$StartMenuShortcut,[switch]$Launch,[switch]$Fresh
)
$ErrorActionPreference='Stop'
$title=if($Edition -eq 'Native'){'Clash for Windows Native'}else{"CFW Mihomo $Edition"}
$exeName=if($Edition -eq 'Native'){'cfw_native.exe'}else{'Clash for Windows.exe'}
Add-Type -AssemblyName System.Drawing
Add-Type @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
public static class CfwWizard {
  public delegate bool EnumCb(IntPtr window,IntPtr data);
  [DllImport("user32")] static extern bool EnumWindows(EnumCb cb,IntPtr data);
  [DllImport("user32")] static extern bool EnumChildWindows(IntPtr parent,EnumCb cb,IntPtr data);
  [DllImport("user32",CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h,StringBuilder text,int size);
  [DllImport("user32",CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr h,StringBuilder text,int size);
  [DllImport("user32",CharSet=CharSet.Unicode)] public static extern IntPtr SendMessage(IntPtr h,uint m,IntPtr w,StringBuilder b);
  [DllImport("user32",CharSet=CharSet.Unicode,EntryPoint="SendMessageW")] public static extern IntPtr SetText(IntPtr h,uint m,IntPtr w,string s);
  [DllImport("user32",EntryPoint="SendMessageW")] public static extern IntPtr Msg(IntPtr h,uint m,IntPtr w,IntPtr l);
  [DllImport("user32")] public static extern bool PostMessage(IntPtr h,uint m,IntPtr w,IntPtr l);
  [DllImport("user32")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32")] public static extern uint GetWindowThreadProcessId(IntPtr h,out uint id);
  [DllImport("user32")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr v);
  [DllImport("user32")] public static extern bool PrintWindow(IntPtr h,IntPtr dc,uint flags);
  [StructLayout(LayoutKind.Sequential)] public struct Rect { public int L,T,R,B; }
  [DllImport("user32")] public static extern bool GetWindowRect(IntPtr h,out Rect r);
  public static IntPtr[] Windows(IntPtr parent){
    var result=new List<IntPtr>(); EnumCb cb=(w,d)=>{if(IsWindowVisible(w)) result.Add(w);return true;};
    if(parent==IntPtr.Zero)EnumWindows(cb,IntPtr.Zero);else EnumChildWindows(parent,cb,IntPtr.Zero);return result.ToArray();
  }
  public static string Class(IntPtr h){var b=new StringBuilder(128);GetClassName(h,b,128);return b.ToString();}
  public static string Caption(IntPtr h){var b=new StringBuilder(1024);SendMessage(h,13,(IntPtr)b.Capacity,b);return b.ToString();}
}
'@
[void][CfwWizard]::SetThreadDpiAwarenessContext([IntPtr](-4))
$null=New-Item -ItemType Directory -Path $Work -Force
$Work=(Resolve-Path $Work).Path
if($Launch) {
  $env:CFW_NATIVE_HOME="$Work/user";$env:CFW_LEGACY_HOME="$Work/legacy"
  $null=New-Item -ItemType Directory -Force $env:CFW_NATIVE_HOME,$env:CFW_LEGACY_HOME
  $l=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0);$l.Start();$port=$l.LocalEndpoint.Port;$l.Stop()
  [IO.File]::WriteAllText("$env:CFW_NATIVE_HOME/settings.yaml","mixed-port: $port")
}
function Wait-For([scriptblock]$Probe,[string]$Label,[int]$Seconds=20) {
  $until=[DateTime]::UtcNow.AddSeconds($Seconds)
  do {$v=& $Probe;if($v){return $v};if($proc -and $proc.HasExited){throw "Setup exited before $Label ($($proc.ExitCode))"};Start-Sleep -Milliseconds 100}while([DateTime]::UtcNow -lt $until)
  $visible=if($wizard){([CfwWizard]::Windows($wizard)|ForEach-Object {([CfwWizard]::Class($_))+' '+([CfwWizard]::Caption($_))}) -join ' | '}
  throw "Missing $Label. Visible controls: $visible"
}
function Control([string]$Class,[string]$Name) {
  foreach($c in [CfwWizard]::Windows($wizard)){
    if([CfwWizard]::Class($c) -match $Class -and [CfwWizard]::Caption($c).Replace('&','') -match $Name){return $c}
  }
}
function Click([IntPtr]$h){if(!$h -or ![CfwWizard]::PostMessage($h,245,[IntPtr]::Zero,[IntPtr]::Zero)){throw 'Cannot click the control'}}
function Select-Check([IntPtr]$h,[bool]$Wanted){
  if(([CfwWizard]::Msg($h,240,[IntPtr]::Zero,[IntPtr]::Zero).ToInt32() -eq 1) -ne $Wanted){Click $h}
  $null=Wait-For {if(([CfwWizard]::Msg($h,240,[IntPtr]::Zero,[IntPtr]::Zero).ToInt32() -eq 1) -eq $Wanted){return $true}} 'checkbox selection'
}
function Screenshot([string]$Name) {
  $r=[CfwWizard+Rect]::new();[void][CfwWizard]::GetWindowRect($wizard,[ref]$r)
  $bmp=[Drawing.Bitmap]::new($r.R-$r.L,$r.B-$r.T,[Drawing.Imaging.PixelFormat]::Format24bppRgb)
  $g=[Drawing.Graphics]::FromImage($bmp);$dc=$g.GetHdc()
  try{if(![CfwWizard]::PrintWindow($wizard,$dc,2)){throw 'Cannot capture installer'}}finally{$g.ReleaseHdc($dc);$g.Dispose()}
  try{$bmp.Save("$Work/$Name.png",[Drawing.Imaging.ImageFormat]::Png)}finally{$bmp.Dispose()}
}
$desktop=Join-Path ([Environment]::GetFolderPath('CommonDesktopDirectory')) "$title.lnk"
$menu=Join-Path ([Environment]::GetFolderPath('CommonPrograms')) "$GroupName/$title.lnk"
$baseline=@([CfwWizard]::Windows([IntPtr]::Zero)|Where-Object {[CfwWizard]::Class($_) -eq 'TWizardForm'})
$proc=Start-Process $Installer -ArgumentList "/LANG=$Language",('/GROUP="{0}"' -f $GroupName),('/LOG="{0}/setup.log"' -f $Work),'/NORESTART' -PassThru
$wizard=[IntPtr]::Zero
try {
  $wizard=Wait-For {[CfwWizard]::Windows([IntPtr]::Zero)|Where-Object {[CfwWizard]::Class($_) -eq 'TWizardForm' -and $baseline -notcontains $_ -and [CfwWizard]::Caption($_) -like "*$title*"}|Select-Object -First 1} 'welcome page'
  [void][CfwWizard]::SetForegroundWindow($wizard)
  $next=Wait-For {Control 'Button$' '^(Next|下一步)'} 'welcome Next button'
  if(Control 'Edit$' '^[a-zA-Z]:\\'){throw 'Directory page appeared before Welcome'}
  Screenshot 'welcome';Click $next
  $edit=Wait-For {Control 'Edit$' '^[a-zA-Z]:\\'} 'installation folder field'
  if(!(Control 'Button$' '^(Browse|浏览)')){throw 'Missing Browse button'}
  if(![CfwWizard]::SetText($edit,12,[IntPtr]::Zero,$Destination)){throw 'Custom path entry failed'}
  if([CfwWizard]::Caption($edit) -ne $Destination){throw 'Custom path entry differs'}
  $install=Wait-For {Control 'Button$' '^(Install|安装)'} 'Install button on directory page'
  Screenshot 'location';Click $install
  [uint32]$wizardOwner=0;[void][CfwWizard]::GetWindowThreadProcessId($wizard,[ref]$wizardOwner)
  $done=Wait-For {
    $finish=Control 'Button$' '^(Finish|完成)';if($finish){return $finish}
    foreach($dlg in [CfwWizard]::Windows([IntPtr]::Zero)){
      [uint32]$ownerId=0;[void][CfwWizard]::GetWindowThreadProcessId($dlg,[ref]$ownerId)
      if($dlg -eq $wizard -or $ownerId -ne $wizardOwner){continue}
      $controls=[CfwWizard]::Windows($dlg)
      $message=($controls|ForEach-Object {[CfwWizard]::Caption($_)}) -join ' '
      if($message.Contains($Destination) -and $message -match '已经存在|already exists'){
        $yes=$controls|Where-Object {[CfwWizard]::Caption($_).Replace('&','') -match '^(是|Yes)'}|Select-Object -First 1
        if($yes){[void][CfwWizard]::SetForegroundWindow($dlg);[void][CfwWizard]::PostMessage($dlg,273,[IntPtr]6,[IntPtr]::Zero)}
      }
    }
  } 'Finish page' 100
  $d=Wait-For {Control 'CheckBox$' '^(Create a desktop shortcut|创建桌面快捷方式)$'} 'desktop option'
  $m=Wait-For {Control 'CheckBox$' '^(Create a Start menu shortcut|创建开始菜单快捷方式)$'} 'Start menu option'
  $launchCheck=Wait-For {Control 'CheckBox$' "^(Launch|启动) $([regex]::Escape($title))$"} 'launch option'
  if($Fresh -and ((Test-Path $desktop) -or (Test-Path $menu))){throw 'A shortcut was created before Finish'}
  Select-Check $d ([bool]$DesktopShortcut);Select-Check $m ([bool]$StartMenuShortcut);Select-Check $launchCheck ([bool]$Launch)
  Screenshot 'finish';Click $done
  if(!$proc.WaitForExit(30000) -or $proc.ExitCode -ne 0){throw 'Installer did not complete successfully'}
  $executable=Join-Path $Destination $exeName
  if(!(Test-Path -LiteralPath $executable)){throw 'Files are missing from the selected location'}
  $shell=New-Object -ComObject WScript.Shell
  foreach($entry in @(@($desktop,[bool]$DesktopShortcut),@($menu,[bool]$StartMenuShortcut))){
    if((Test-Path -LiteralPath $entry[0]) -ne $entry[1]){throw "Wrong shortcut state: $($entry[0])"}
    if($entry[1] -and $shell.CreateShortcut($entry[0]).TargetPath -ne $executable){throw "Wrong shortcut target: $($entry[0])"}
  }
  if($Launch){
    $running=$null;for($i=0;$i -lt 80;$i++){$running=Get-Process ([IO.Path]::GetFileNameWithoutExtension($exeName)) -ErrorAction SilentlyContinue|Where-Object Path -eq $executable|Select-Object -First 1;if($running -and $running.MainWindowHandle -ne 0){break};Start-Sleep -Milliseconds 150}
    if(!$running -or !$running.MainWindowHandle){throw 'Finish did not launch the installed client'}
    $ready=$false
    for($i=0;$i -lt 50;$i++){if(Test-Path "$env:CFW_NATIVE_HOME/runtime.yaml"){$ready=$true;break};Start-Sleep -Milliseconds 100}
    if(!$ready){throw 'Launched dashboard did not use the isolated profile'}
    Start-Sleep -Milliseconds 650
    for($i=0;$i -lt 5 -and !$running.HasExited;$i++){$running.Refresh();[void]$running.CloseMainWindow();[void]$running.WaitForExit(1800)}
    if(!$running.HasExited){throw 'Test dashboard did not quit'}
  }
  [PSCustomObject]@{Pages='Welcome, Destination, Installing, Finish';Directory=$Destination;Desktop=[bool]$DesktopShortcut;StartMenu=[bool]$StartMenuShortcut;Launch=[bool]$Launch}
} finally {
  if(!$proc.HasExited -and $wizard -ne [IntPtr]::Zero){
    [uint32]$owner=0;[void][CfwWizard]::GetWindowThreadProcessId($wizard,[ref]$owner)
    [void][CfwWizard]::PostMessage($wizard,16,[IntPtr]::Zero,[IntPtr]::Zero)
    for($try=0;$try -lt 25 -and !$proc.HasExited;$try++){
      Start-Sleep -Milliseconds 150
      foreach($dlg in [CfwWizard]::Windows([IntPtr]::Zero)){
        [uint32]$ownerId=0;[void][CfwWizard]::GetWindowThreadProcessId($dlg,[ref]$ownerId)
        if($owner -eq $ownerId -and $dlg -ne $wizard){
          foreach($btn in [CfwWizard]::Windows($dlg)){if([CfwWizard]::Class($btn) -match 'Button$' -and [CfwWizard]::Caption($btn).Replace('&','') -match '^(Yes|是)'){Click $btn}}
        }
      }
    }
  }
}
