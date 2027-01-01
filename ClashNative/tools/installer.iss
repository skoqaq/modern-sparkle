#define WizardTitle "ModernSparkle Native"
#define WizardExe "ModernSparkle-Native.exe"
#define WizardId "CFWNative"
#define DataFolder "CFW Native"
#define Brand "Native"
#define LegacyAppDir "CFW Native"
#define FreshAppDir "ModernSparkle-Native"
#define LegacyExe "cfw_native.exe"
#define LegacyShortcut "Clash for Windows Native"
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
AppName=ModernSparkle Native
AppVersion={#ReleaseVersion}
AppPublisher=ModernSparkle Native
DefaultDirName={autopf}\ModernSparkle-Native
DefaultGroupName=ModernSparkle Native
#include "..\..\ClashElectron\wizard-setup.iss"
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
SetupIconFile={#Icon}
UninstallDisplayIcon={app}\ModernSparkle-Native.exe
OutputBaseFilename=ModernSparkle-Native-{#ReleaseVersion}-windows-x64-setup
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
  Result := CompareText(ExpandConstant('{app}'), ExpandConstant('{commonpf64}\ModernSparkle-Native')) <> 0;
end;

function PrepareProduct: String;
begin
  Result := CheckDestination(ExpandConstant('{app}'));
  if (Result = '') and not SecureInstallDir(ExpandConstant('{app}')) then
    Result := 'Setup could not secure the selected application directory. Choose another directory with Windows file permissions.';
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
      DeleteFile(ExpandConstant('{commonprograms}\ModernSparkle Native.lnk'));
      RegDeleteKeyIncludingSubkeys(HKLM64, Key);
    end;
    UpgradeServiceAccount('CFWNativeMihomo');
    if RegQueryStringValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'CFW Native', OldCmd) then
      if (Pos('\cfw_native.exe', Lowercase(RemoveQuotes(OldCmd))) > 0) or
         (Pos('\modernsparkle-native.exe', Lowercase(RemoveQuotes(OldCmd))) > 0) then
        RegWriteStringValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'CFW Native',
          ExpandConstant('{app}\ModernSparkle-Native.exe'));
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
     ((CompareText(RemoveQuotes(ServiceImage), ExpandConstant('{app}\ModernSparkle-Native.exe')) = 0) or
      (CompareText(RemoveQuotes(ServiceImage), ExpandConstant('{app}\cfw_native.exe')) = 0)) then
    RegDeleteValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'CFW Native');
  CleanSelectedData;
end;
