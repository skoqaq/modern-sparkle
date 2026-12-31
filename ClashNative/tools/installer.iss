#define WizardTitle "Clash for Windows Native"
#define WizardExe "cfw_native.exe"
#define WizardId "CFWNative"
#define DataFolder "CFW Native"
#define Brand "Native"
#define ArtDir "..\..\ClashElectron\assets\"
#ifndef ReleaseVersion
#error ReleaseVersion must be defined by tools/package-windows.ps1
#endif
#ifndef PeVersion
#error PeVersion must be defined by tools/package-windows.ps1
#endif
#ifndef VersionCode
#error VersionCode must be defined as yyyymmdd-hhmmss by tools/package-windows.ps1
#endif
[Setup]
AppId=CFWNative
AppName=Clash for Windows Native
AppVersion={#ReleaseVersion}
AppPublisher=Clash for Windows Native
DefaultDirName={autopf}\CFW Native
DefaultGroupName=Clash for Windows Native
#include "..\..\ClashElectron\wizard-setup.iss"
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
SetupIconFile={#Icon}
UninstallDisplayIcon={app}\cfw_native.exe
OutputBaseFilename=CFW.Native.Setup.{#ReleaseVersion}.windows-x64
; PE fixed version must be 4-part; release sequence (.NNN) stays in file name/text.
VersionInfoVersion={#PeVersion}
VersionInfoTextVersion={#VersionCode}
VersionInfoProductTextVersion={#ReleaseVersion}
; lzma2/normal is ~4% larger than /max, builds ~45% faster and installs faster.
Compression=lzma2/normal
SolidCompression=no
#ifndef SkipSign
SignTool=CFW
SignedUninstaller=yes
#endif
CloseApplications=yes
RestartApplications=no

#include "..\..\ClashElectron\wizard-text.iss"

[Files]
Source: "{#Bundle}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs; AfterInstall: FileInstalled
Source: "{#Bundle}\native\cfw-system.exe"; DestDir: "{commonpf64}\CFW Native Service"; Check: CustomLocation; Flags: ignoreversion; AfterInstall: FileInstalled
Source: "{#Bundle}\native\mihomo.exe"; DestDir: "{commonpf64}\CFW Native Service"; Check: CustomLocation; Flags: ignoreversion; AfterInstall: FileInstalled
Source: "{#Bundle}\native\wintun.dll"; DestDir: "{commonpf64}\CFW Native Service"; Check: CustomLocation; Flags: ignoreversion; AfterInstall: FileInstalled
Source: "{#Bundle}\native\service.ps1"; DestDir: "{commonpf64}\CFW Native Service"; Check: CustomLocation; Flags: ignoreversion; AfterInstall: FileInstalled

Source: "{#Bundle}\native\general-windows.ps1"; DestDir: "{commonpf64}\CFW Native Service"; Check: CustomLocation; Flags: ignoreversion; AfterInstall: FileInstalled
Source: "{#Bundle}\native\tap\*"; DestDir: "{commonpf64}\CFW Native Service\tap"; Check: CustomLocation; Flags: ignoreversion recursesubdirs createallsubdirs; AfterInstall: FileInstalled

[UninstallDelete]
Type: dirifempty; Name: "{app}\native"
Type: dirifempty; Name: "{app}"
Type: dirifempty; Name: "{commonpf64}\CFW Native Service"

[Code]
#include "..\..\ClashElectron\wizard-options.iss"

function CustomLocation: Boolean;
begin
  Result := CompareText(ExpandConstant('{app}'), ExpandConstant('{commonpf64}\CFW Native')) <> 0;
end;

function PrepareProduct: String;
begin
  Result := CheckDestination(ExpandConstant('{app}'));
  if Result = '' then Result := PrepareProcesses(ExpandConstant('{app}'),
    ExpandConstant('{commonpf64}\CFW Native Service'), 'CFWNativeMihomo');
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  Key, OldCmd: String;
begin
  { Remove the legacy uninstaller before TrackStep creates the new shortcut. }
  if CurStep = ssPostInstall then begin
    Key := 'Software\Microsoft\Windows\CurrentVersion\Uninstall\CFWNative';
    if RegQueryStringValue(HKLM64, Key, 'UninstallString', OldCmd) and
       (CompareText(OldCmd, '"' + ExpandConstant('{app}\Uninstall.exe') + '"') = 0) then begin
      DeleteFile(ExpandConstant('{app}\Uninstall.exe'));
      DeleteFile(ExpandConstant('{commonprograms}\Clash for Windows Native.lnk'));
      RegDeleteKeyIncludingSubkeys(HKLM64, Key);
    end;
    UpgradeServiceAccount('CFWNativeMihomo');
  end;
  TrackStep(CurStep);
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  ServiceImage, Helper: String;
  ExitCode: Integer;
begin
  if CurUninstallStep <> usUninstall then Exit;
  RemoveShortcuts;
  if CustomLocation then Helper := ExpandConstant('{commonpf64}\CFW Native Service\cfw-system.exe')
  else Helper := ExpandConstant('{app}\native\cfw-system.exe');
  if RegQueryStringValue(HKLM64, 'SYSTEM\CurrentControlSet\Services\CFWNativeMihomo', 'ImagePath', ServiceImage) and
     (Pos(Lowercase('"' + Helper + '" service-host '), Lowercase(ServiceImage)) = 1) then begin
    if not Exec(ExpandConstant('{sys}\sc.exe'), 'stop CFWNativeMihomo', '', SW_HIDE, ewWaitUntilTerminated, ExitCode) or (ExitCode <> 0) then
      Log(Format('sc stop CFWNativeMihomo exited with code %d', [ExitCode]));
    if not Exec(ExpandConstant('{sys}\sc.exe'), 'delete CFWNativeMihomo', '', SW_HIDE, ewWaitUntilTerminated, ExitCode) or (ExitCode <> 0) then
      Log(Format('sc delete CFWNativeMihomo exited with code %d', [ExitCode]));
  end;
  if RegQueryStringValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'CFW Native', ServiceImage) and
     (CompareText(RemoveQuotes(ServiceImage), ExpandConstant('{app}\cfw_native.exe')) = 0) then
    RegDeleteValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'CFW Native');
  CleanSelectedData;
end;
