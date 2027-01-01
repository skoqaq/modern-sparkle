#Requires -Version 7.0
# Compile and exercise the shared wizard without writing product registry keys,
# common shortcuts, services or user profiles. Leave screenshots in a fresh folder.
param(
  [ValidateSet('Classic','MIUIX','Native','Modern')] [string]$Brand='Classic',
  [ValidateSet('english','chinesesimp')] [string]$Language='chinesesimp',
  [switch]$Dark,
  [switch]$SwitchLanguage
)
$ErrorActionPreference='Stop'
$root=Split-Path (Split-Path $PSScriptRoot)
. (Join-Path $root '.build-tool/scripts/resolve-build-tool.lib.ps1')
$wizardLayout = Get-CfwBuildToolLayout -Root $root
$wizardIscc = if ($wizardLayout.InnoRoot.Path) { Join-Path $wizardLayout.InnoRoot.Path 'compiler/ISCC.exe' } else { Join-Path $root '.build/inno/compiler/ISCC.exe' }
$src=Join-Path $root ClashElectron
$work=Join-Path $env:TEMP ('opencode\wizard-'+[guid]::NewGuid().ToString('N'))
$null=New-Item -Type Directory -Path $work
Write-Host $work
$id=Split-Path $work -Leaf
$title=@{Classic='ModernSparkle Classic';MIUIX='ModernSparkle MIUIX';Native='ModernSparkle Native';Modern='ModernSparkle'}[$Brand]
$dir=Join-Path $work 'application'
$homePath=Join-Path $work 'home'
$key="HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\${id}_is1"
$setup=Get-Content -Encoding utf8 -Raw "$src/wizard-setup.iss"
if($Dark){
  $setup=$setup.Replace('modern dynamic','modern dark').Replace('-light-','-dark-')
}else{
  $setup=$setup.Replace('modern dynamic','modern')
}
$setup=$setup -replace '(?m)^Wizard(Small)?ImageFileDynamicDark=.*$',''
$options=(Get-Content -Encoding utf8 -Raw "$src/wizard-options.iss").Replace('HKLM64, Key','HKCU64, Key').
  Replace("ExpandConstant('{commonprograms}\' + WizardForm.GroupEdit.Text)","'$work\menu'").
  Replace('{autodesktop}',"$work\desktop").Replace('{group}',"$work\menu")
$cleanup=(Get-Content -Encoding utf8 -Raw "$src/wizard-cleanup.iss").Replace("AddBackslash(UserRoot) + '{#DataFolder}'","'$homePath'")
if(!$cleanup.Contains("'$homePath'")){throw 'User home isolation failed'}
Set-Content "$work/wizard-cleanup.iss" $cleanup -Encoding utf8
$text=Get-Content -Encoding utf8 -Raw "$src/wizard-text.iss"
$editionDefine=if($Brand -in 'Classic','MIUIX'){"#define Edition `"$Brand`""}else{''}
@"
$editionDefine
#define WizardTitle "$title"
#define WizardId "$id"
#define WizardExe "dummy.txt"
#define ReleaseVersion "2027.01.001"
#define Brand "$Brand"
#define ArtDir "$src\assets\"
[Setup]
AppId=$id
AppName=$title
AppVersion=2027.01.001
DefaultDirName=$dir
DefaultGroupName=$id
PrivilegesRequired=lowest
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=$work
OutputBaseFilename=preview
DirExistsWarning=no
Compression=none
CloseApplications=no
$setup
$text
[Files]
Source: "$work\dummy.txt"; DestDir: "{app}"; Flags: ignoreversion; AfterInstall: FileInstalled
[Code]
$options
function PrepareProduct: String;
begin
  Result := CheckDestination(ExpandConstant('{app}'));
  if Result = '' then Result := PrepareProcesses(ExpandConstant('{app}'), '', '$id');
end;
procedure CurStepChanged(Step: TSetupStep);
begin
  TrackStep(Step);
  if (Step = ssInstall) and not WizardSilent then begin WizardForm.Refresh; Sleep(900); end;
end;
procedure CurUninstallStepChanged(Step: TUninstallStep);
begin
  if Step = usUninstall then begin RemoveShortcuts; CleanSelectedData; end;
end;
"@ | Set-Content -Encoding utf8 "$work/preview.iss"
Set-Content "$work/dummy.txt" 'fixture'
& $wizardIscc /Q "$work/preview.iss"
if($LASTEXITCODE){throw "ISCC failed: $LASTEXITCODE"}
$helpers=Get-Content -Raw -Encoding utf8 "$root/ClashNative/tests/installer-wizard.ps1"
. ([scriptblock]::Create($helpers.Substring($helpers.IndexOf('Add-Type -AssemblyName'),$helpers.IndexOf('$desktop=')-$helpers.IndexOf('Add-Type -AssemblyName'))))
function Invoke-Fixture($Exe,$Flags,$Expected=0){
  $p=Start-Process $Exe -ArgumentList "/VERYSILENT /NORESTART /SUPPRESSMSGBOXES $Flags" -PassThru -Wait
  if($p.ExitCode -ne $Expected){throw "Exit $($p.ExitCode), expected $Expected for $Flags"}
}
$baseline=[CfwWizard]::Windows([IntPtr]::Zero)
$proc=Start-Process "$work/preview.exe" -ArgumentList "/LANG=$Language /NORESTART" -PassThru
try {
  $wizard=Wait-For {[CfwWizard]::Windows([IntPtr]::Zero) | Where-Object {
    $_ -notin $baseline -and [CfwWizard]::Class($_) -eq 'TWizardForm' -and [CfwWizard]::Caption($_).Contains($title)
  } | Select-Object -First 1} 'home'
  if(!$wizard){throw 'No wizard window'}
  $expand=Wait-For {Control 'Button$' 'Customize|自定义'} 'options'
  Screenshot 'home'
  Click $expand
  $null=Wait-For {Control 'Edit$' '^[a-zA-Z]:\\'} 'directory'
  Screenshot 'options'
  if($SwitchLanguage){
    Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class ComboChange {
  [DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr h);
  [DllImport("user32.dll")] public static extern int GetDlgCtrlID(IntPtr h);
}
'@
    $combo=Wait-For {Control 'ComboBox$' '.*'} 'language menu'
    $index=if($Language -eq 'english'){1}else{0}
    [void][CfwWizard]::Msg($combo,334,[IntPtr]$index,[IntPtr]::Zero)
    $notice=65536 + ([ComboChange]::GetDlgCtrlID($combo) -band 65535)
    [void][CfwWizard]::PostMessage([ComboChange]::GetParent($combo),273,[IntPtr]$notice,$combo)
    $expected=if($Language -eq 'english'){'立即安装'}else{'Install now'}
    $null=Wait-For {Control 'Button$' $expected} 'new language'
    if(!(Control 'Edit$' ([regex]::Escape($dir)))){throw 'Lost directory on language change'}
    $disk=if($index){'至少需要 .+ [MG]B'}else{'At least .+ [MG]B'}
    if(!(Control '.*' $disk)){throw 'Disk space language did not change'}
    Screenshot 'switched'
  }
  Click (Control 'Button$' 'Install now|立即安装')
  $null=Wait-For {Control 'Button$' 'Show details|查看详情'} 'progress'
  Screenshot 'progress'
  if($SwitchLanguage){
    $cancel=if($index){'^取消$'}else{'^Cancel$'}
    if(!(Control 'Button$' $cancel)){throw 'Progress cancel language reverted'}
    if(Control '.*' 'Extracting files|正在解压缩文件'){throw 'Unexpected built-in extraction status'}
  }
  $done=Wait-For {Control 'Button$' 'Finish|完成'} 'finish'
  Screenshot 'finish'
  Click $done
  if(!$proc.WaitForExit(8000) -or $proc.ExitCode){throw 'Setup failed'}
  if(!(Test-Path "$work/menu/$title.lnk") -or (Test-Path "$work/desktop/$title.lnk")){throw 'Shortcut defaults'}
  if((Get-ItemProperty $key).InstallLocation.TrimEnd('\') -ne $dir){throw 'Wrong fixture path'}
  Invoke-Fixture "$work/preview.exe" '/TASKS=desktopicon'
  Set-ItemProperty $key DisplayVersion '2026.11'
  $proc=Start-Process "$work/preview.exe" -ArgumentList "/LANG=$Language /NORESTART" -PassThru
  $wizard=Wait-For {[CfwWizard]::Windows([IntPtr]::Zero) | Where-Object {
    $_ -notin $baseline -and [CfwWizard]::Class($_) -eq 'TWizardForm' -and [CfwWizard]::Caption($_).Contains($title)
  } | Select-Object -First 1} 'update'
  $null=Wait-For {Control 'Button$' 'Update now|立即更新'} 'update action'
  if(Control 'Button$' 'Browse|浏览'){throw 'Upgrade path is editable'}
  if(!(Control 'Memo$' ([regex]::Escape($dir)))){throw 'Missing full upgrade path'}
  Screenshot 'update'
  Click (Control 'Button$' 'Cancel|取消')
  $yes=Wait-For {
    foreach($win in [CfwWizard]::Windows([IntPtr]::Zero)){
      if($win -in $baseline -or $win -eq $wizard){continue}
      [uint32]$owner=0; [uint32]$dialog=0
      [void][CfwWizard]::GetWindowThreadProcessId($wizard,[ref]$owner)
      [void][CfwWizard]::GetWindowThreadProcessId($win,[ref]$dialog)
      if($dialog -eq $owner){
        $answer=[CfwWizard]::Windows($win)|Where-Object {[CfwWizard]::Caption($_).Replace('&','') -match '^(Yes|是)'}|Select-Object -First 1
        if($answer){return $answer}
      }
    }
  } 'cancel confirmation'
  Click $yes
  if(!$proc.WaitForExit(8000) -or (Get-ItemProperty $key).DisplayVersion -ne '2026.11'){throw 'Update cancel failed'}
  Invoke-Fixture "$work/preview.exe" ''
  if(!(Test-Path "$work/desktop/$title.lnk") -or (Test-Path "$work/menu/$title.lnk")){throw 'Upgrade shortcuts'}
  Set-ItemProperty $key DisplayVersion '2027.01'
  Invoke-Fixture "$work/preview.exe" '' 7
  $null=New-Item -ItemType Directory -Path $homePath,"$work/outside"
  Set-Content "$homePath/settings.yaml" 'owned'
  Set-Content "$work/outside/keep.yml" 'outside'
  $null=New-Item -ItemType Junction -Path "$homePath/profiles" -Target "$work/outside"
  $proc=Start-Process "$dir/unins000.exe" -ArgumentList '/NORESTART' -PassThru
  $wizard=Wait-For {[CfwWizard]::Windows([IntPtr]::Zero) | Where-Object {
    $_ -notin $baseline -and [CfwWizard]::Class($_) -eq 'TSetupForm' -and [CfwWizard]::Caption($_).Contains($title)
  } | Select-Object -First 1} 'uninstall options'
  Screenshot 'uninstall'
  Click (Control 'Button$' 'Cancel|取消')
  if(!$proc.WaitForExit(8000) -or !(Test-Path "$dir/dummy.txt") -or !(Test-Path "$homePath/settings.yaml")){throw 'Cancel failed'}
  Invoke-Fixture "$dir/unins000.exe" ''
  if(!(Test-Path "$homePath/settings.yaml") -or !(Test-Path "$work/outside/keep.yml")){throw 'Default retention failed'}
  if($Brand -ne 'Native'){
    Invoke-Fixture "$work/preview.exe" ''
    Invoke-Fixture "$dir/unins000.exe" '/PURGEUSERDATA'
    if((Test-Path $homePath) -or !(Test-Path "$work/outside/keep.yml")){throw 'Purge failed'}
  }
  Write-Host "PASS $Brand $Language dark=$Dark"
} finally {
  if($proc -and !$proc.HasExited){ Stop-Process -Id $proc.Id -Force }
}
