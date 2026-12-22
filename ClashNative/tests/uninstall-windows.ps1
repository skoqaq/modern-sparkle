#Requires -Version 7.0
param([Parameter(Mandatory)][string]$Installed,[Parameter(Mandatory)][string]$Work,[switch]$Purge)
$ErrorActionPreference='Stop'
$Installed=[IO.Path]::GetFullPath($Installed)
$reg=(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\CFWNative_is1').InstallLocation
if([IO.Path]::TrimEndingDirectorySeparator($reg) -ne $Installed){throw 'Unexpected test installation.'}
$Work=[IO.Path]::GetFullPath($Work)
if(Test-Path $Work){throw 'Use a fresh test directory.'}
$env:APPDATA="$Work\roaming";$data="$env:APPDATA\CFW Native";$outside="$Work\original subscriptions"
New-Item -ItemType Directory -Force $data,$outside|Out-Null
[IO.File]::WriteAllText("$outside\keep.yml",'outside')
[IO.File]::WriteAllText("$data\settings.yaml",'owned')
New-Item -ItemType Junction -Path "$data\profiles" -Target $outside|Out-Null
$help=(& "$Installed\native\cfw-bridge.exe" --help 2>&1|Out-String)
if(!$help.Contains($data.Replace('\','\\')) -and !$help.Contains($data)){throw 'This bridge does not use the disposable profile.'}
$source=Get-Content -Raw -LiteralPath "$PSScriptRoot\installer-wizard.ps1"
Add-Type -TypeDefinition ([regex]::Match($source,"(?s)Add-Type @'\r?\n(.+?)\r?\n'@").Groups[1].Value)
$baseline=@([CfwWizard]::Windows([IntPtr]::Zero))
$proc=Start-Process "$Installed\unins000.exe" -ArgumentList '/NORESTART',('/LOG="{0}\uninstall.log"' -f $Work) -PassThru
$choiceMade=$false;$clicked=@{};$knownOwners=@{}
$deadline=[DateTime]::UtcNow.AddSeconds(45)
try{
 while([DateTime]::UtcNow -lt $deadline){
  if($choiceMade -and $proc.HasExited -and !(Test-Path $Installed) -and
    !($knownOwners.Keys|Where-Object {Get-Process -Id $_ -ErrorAction SilentlyContinue})){break}
  foreach($window in [CfwWizard]::Windows([IntPtr]::Zero)){
   if($baseline -contains $window){continue}
   $title=[CfwWizard]::Caption($window)
   [uint32]$owner=0;[void][CfwWizard]::GetWindowThreadProcessId($window,[ref]$owner)
   if($title -like '*Clash for Windows Native*' -and $title -match '卸载|Uninstall|解除安裝'){$knownOwners[$owner]=$true}
    if(!$knownOwners.ContainsKey($owner)){continue}
   $controls=@([CfwWizard]::Windows($window))
   $words=($controls|ForEach-Object {[CfwWizard]::Caption($_)}) -join ' '
   $fingerprint="$window|$words"
   if($clicked.ContainsKey($fingerprint)){continue}
    if([CfwWizard]::Class($window) -eq 'TSetupForm'){
     if(!$words.Contains($data)){throw 'The uninstaller offered to remove a different user profile.'}
     $checks=@($controls|Where-Object {[CfwWizard]::Class($_) -match 'CheckBox$'})
     if($checks.Count -ne 3){throw 'Missing cleanup choices.'}
     foreach($check in $checks){
      if([CfwWizard]::Msg($check,240,[IntPtr]::Zero,[IntPtr]::Zero).ToInt32()){throw 'Cleanup enabled by default'}
      if($Purge){[void][CfwWizard]::Msg($check,245,[IntPtr]::Zero,[IntPtr]::Zero)}
     }
     $next=$controls|Where-Object {[CfwWizard]::Caption($_) -match '^(Continue|继续)$'}|Select-Object -First 1
     if(!$next){throw 'Missing Continue button'}
     $choiceMade=$true
     [void][CfwWizard]::PostMessage($next,245,[IntPtr]::Zero,[IntPtr]::Zero)
     $clicked[$fingerprint]=$true
     continue
    }
    if([CfwWizard]::Class($window) -ne '#32770'){continue}
    if($controls|Where-Object {[CfwWizard]::Caption($_).Replace('&','') -match '^(Yes|是)'}){
     if(!$choiceMade){throw 'No isolated data choice before confirmation'}
    $id=6
   }elseif($controls|Where-Object {[CfwWizard]::Caption($_).Replace('&','') -match '^(OK|确定|確定)$'}){
    $id=1
   }else{continue}
   $clicked[$fingerprint]=$true
   if($id -eq 1){[void][CfwWizard]::PostMessage($window,16,[IntPtr]::Zero,[IntPtr]::Zero)}
   else{[void][CfwWizard]::PostMessage($window,273,[IntPtr]$id,[IntPtr]::Zero)}
  }
  Start-Sleep -Milliseconds 150
 }
 if(!$proc.HasExited -or $proc.ExitCode -ne 0 -or !$choiceMade){throw 'The data choice was not exercised to completion.'}
 if((Test-Path $Installed) -or (Test-Path "$env:ProgramFiles\CFW Native Service")){throw 'Program or service folder left behind.'}
 if((Test-Path "$data\settings.yaml") -eq [bool]$Purge -or [IO.File]::ReadAllText("$outside\keep.yml") -ne 'outside'){throw 'Wrong profile or external subscription lifetime.'}
 [PSCustomObject]@{InstallationRemoved=$true;DataRemoved=!(Test-Path $data);ExternalSubscriptionPreserved=$true}
} finally {
 if(!$proc.HasExited){foreach($w in [CfwWizard]::Windows([IntPtr]::Zero)){if($baseline -notcontains $w -and [CfwWizard]::Caption($w) -like '*Clash for Windows Native*'){[void][CfwWizard]::PostMessage($w,16,[IntPtr]::Zero,[IntPtr]::Zero)}}}
}
