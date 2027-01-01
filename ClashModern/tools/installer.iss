#define WizardTitle "ModernSparkle"
#define WizardExe "ModernSparkle.exe"
#define WizardId "ClashModern"
#define DataFolder "ClashModern"
#define Brand "Modern"
#define LegacyAppDir "ClashModern"
#define FreshAppDir "ModernSparkle"
#define LegacyExe "clashmodern.exe"
#define LegacyShortcut "ClashModern"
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
AppId=ClashModern
AppName=ModernSparkle
AppVersion={#ReleaseVersion}
AppPublisher=ModernSparkle
DefaultDirName={autopf}\ModernSparkle
DefaultGroupName=ModernSparkle
#include "..\..\ClashElectron\wizard-setup.iss"
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
SetupIconFile={#Icon}
UninstallDisplayIcon={app}\ModernSparkle.exe
OutputBaseFilename=ModernSparkle-{#ReleaseVersion}-windows-x64-setup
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
Source: "{#Bundle}\native\clashmodern-service.exe"; DestDir: "{commonpf64}\ClashModern Service"; Check: CustomLocation; Flags: ignoreversion; AfterInstall: FileInstalled
Source: "{#Bundle}\native\mihomo.exe"; DestDir: "{commonpf64}\ClashModern Service"; Check: CustomLocation; Flags: ignoreversion; AfterInstall: FileInstalled
Source: "{#Bundle}\native\wintun.dll"; DestDir: "{commonpf64}\ClashModern Service"; Check: CustomLocation; Flags: ignoreversion; AfterInstall: FileInstalled
Source: "{#Bundle}\native\service.ps1"; DestDir: "{commonpf64}\ClashModern Service"; Check: CustomLocation; Flags: ignoreversion; AfterInstall: FileInstalled
Source: "{#Bundle}\native\general-windows.ps1"; DestDir: "{commonpf64}\ClashModern Service"; Check: CustomLocation; Flags: ignoreversion; AfterInstall: FileInstalled
Source: "{#Bundle}\native\tap\*"; DestDir: "{commonpf64}\ClashModern Service\tap"; Check: CustomLocation; Flags: ignoreversion recursesubdirs createallsubdirs skipifsourcedoesntexist; AfterInstall: FileInstalled

[UninstallDelete]
Type: dirifempty; Name: "{app}\native"
Type: dirifempty; Name: "{app}"
Type: dirifempty; Name: "{commonpf64}\ClashModern Service"

[Code]
#include "..\..\ClashElectron\wizard-options.iss"

function CustomLocation: Boolean;
begin
  Result := CompareText(ExpandConstant('{app}'), ExpandConstant('{commonpf64}\ModernSparkle')) <> 0;
end;

function PrepareProduct: String;
begin
  Result := CheckDestination(ExpandConstant('{app}'));
  if (Result = '') and not SecureInstallDir(ExpandConstant('{app}')) then
    Result := 'Setup could not secure the selected application directory. Choose another directory with Windows file permissions.';
  if Result = '' then Result := PrepareProcesses(ExpandConstant('{app}'),
    ExpandConstant('{commonpf64}\ClashModern Service'), 'CFWModernMihomo');
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  Key, OldCmd: String;
begin
  { Remove the legacy uninstaller before TrackStep creates the new shortcut. }
  if CurStep = ssPostInstall then begin
    Key := 'Software\Microsoft\Windows\CurrentVersion\Uninstall\ClashModern';
    if RegQueryStringValue(HKLM64, Key, 'UninstallString', OldCmd) and
       (CompareText(OldCmd, '"' + ExpandConstant('{app}\Uninstall.exe') + '"') = 0) then begin
      DeleteFile(ExpandConstant('{app}\Uninstall.exe'));
      DeleteFile(ExpandConstant('{commonprograms}\ModernSparkle.lnk'));
      RegDeleteKeyIncludingSubkeys(HKLM64, Key);
    end;
    UpgradeServiceAccount('CFWModernMihomo');
    if RegQueryStringValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'ClashModern', OldCmd) then
      if (Pos('\clashmodern.exe', Lowercase(RemoveQuotes(OldCmd))) > 0) or
         (Pos('\modernsparkle.exe', Lowercase(RemoveQuotes(OldCmd))) > 0) then
        RegWriteStringValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'ClashModern',
          ExpandConstant('{app}\ModernSparkle.exe'));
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
  if CustomLocation then Helper := ExpandConstant('{commonpf64}\ClashModern Service\clashmodern-service.exe')
  else Helper := ExpandConstant('{app}\native\clashmodern-service.exe');
  if RegQueryStringValue(HKLM64, 'SYSTEM\CurrentControlSet\Services\CFWModernMihomo', 'ImagePath', ServiceImage) and
     (Pos(Lowercase('"' + Helper + '" service-host '), Lowercase(ServiceImage)) = 1) then begin
    Exec(ExpandConstant('{sys}\sc.exe'), 'stop CFWModernMihomo', '', SW_HIDE, ewWaitUntilTerminated, ExitCode);
    Exec(ExpandConstant('{sys}\sc.exe'), 'delete CFWModernMihomo', '', SW_HIDE, ewWaitUntilTerminated, ExitCode);
  end;
  if RegQueryStringValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'ClashModern', ServiceImage) and
     (CompareText(RemoveQuotes(ServiceImage), ExpandConstant('{app}\ModernSparkle.exe')) = 0) then
    RegDeleteValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'ClashModern');
  CleanSelectedData;
end;
