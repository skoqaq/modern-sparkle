#define Title "CFW Mihomo " + Edition
#define ServiceName "CFWMihomo" + Edition
#define OldKey "Software\Microsoft\Windows\CurrentVersion\Uninstall\" + ServiceName
#define WizardTitle "ModernSparkle " + Edition
#define WizardId ServiceName
#define WizardExe "ModernSparkle-" + Edition + ".exe"
#define Brand Edition
#define ArtDir "assets\"
#define DataFolder Title
#define LegacyAppDir Title
#define FreshAppDir "ModernSparkle-" + Edition
#define LegacyExe "Clash for Windows.exe"
#define LegacyShortcut Title
#ifndef VersionCode
#error VersionCode must be defined as yyyymmdd-HHmmss by ClashElectron/build-inno.ps1
#endif
#ifndef Arch
#define Arch "x64"
#endif
[Setup]
AppId={#ServiceName}
AppName={#WizardTitle}
AppVersion={#ReleaseVersion}
AppPublisher={#WizardTitle}
#ifndef PeVersion
#error PeVersion must be defined as a 4-part version by ClashElectron/build-inno.ps1
#endif
; PE fixed version must be 4-part; release sequence (.NNN) stays in file name/text.
VersionInfoVersion={#PeVersion}
VersionInfoTextVersion={#VersionCode}
VersionInfoProductTextVersion={#ReleaseVersion}
VersionInfoProductName={#WizardTitle}
DefaultDirName={autopf}\{#FreshAppDir}
DefaultGroupName={#WizardTitle}
#include "wizard-setup.iss"
AppendDefaultDirName=yes
#if Arch == "arm64"
ArchitecturesAllowed=arm64
ArchitecturesInstallIn64BitMode=arm64
#else
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
#endif
PrivilegesRequired=admin
OutputDir={#OutputPath}
OutputBaseFilename=ModernSparkle-{#Edition}-{#ReleaseVersion}-windows-{#Arch}-setup
SetupIconFile=app.ico
UninstallDisplayIcon={app}\{#WizardExe}
; lzma2/normal is ~4% larger than /max, builds ~45% faster and installs faster.
Compression=lzma2/normal
SolidCompression=no
#ifndef SkipSign
SignTool=CFWSigner
SignedUninstaller=yes
#endif
CloseApplications=yes
RestartApplications=no

#include "wizard-text.iss"

[Files]
Source: "{#Runtime}\*"; DestDir: "{app}"; Excludes: "\data,\data\*,\resources\subconverter,\resources\subconverter\*,\resources\static\files\win\common\tun2socks\tap-windows-installer.exe,\resources\static\files\win\common\tun2socks\i386\*,\resources\static\files\win\common\tun2socks\*.bat,\resources\app.asar,\resources\maintenance\maintenance.ps1,\resources\maintenance\general-windows.ps1,\Clash for Windows.exe"; Flags: ignoreversion recursesubdirs createallsubdirs; AfterInstall: FileInstalled
Source: "{#Branded}"; DestDir: "{app}"; DestName: "{#WizardExe}"; Flags: ignoreversion; AfterInstall: FileInstalled
Source: "{#Archive}"; DestDir: "{app}\resources"; DestName: "app.asar"; Flags: ignoreversion; AfterInstall: FileInstalled
Source: "{#Maintenance}"; DestDir: "{app}\resources\maintenance"; DestName: "maintenance.ps1"; Flags: ignoreversion; AfterInstall: FileInstalled

Source: "{#GeneralScript}"; DestDir: "{app}\resources\maintenance"; DestName: "general-windows.ps1"; Flags: ignoreversion; AfterInstall: FileInstalled
#ifdef CatalogFile
Source: "{#CatalogFile}"; DestDir: "{app}"; DestName: "resources.cat"; Flags: ignoreversion; AfterInstall: FileInstalled
#endif

[InstallDelete]
Type: dirifempty; Name: "{app}\data"

[UninstallDelete]
Type: dirifempty; Name: "{app}"
Type: files; Name: "{app}\resources\maintenance\last-error.txt"
Type: files; Name: "{app}\resources\maintenance\MihomoService.xml"
Type: files; Name: "{app}\resources\static\files\win\x64\mihomo.exe.staged.exe"
Type: files; Name: "{app}\resources\static\files\win\x64\mihomo.exe.previous"
Type: files; Name: "{app}\resources\static\files\win\x64\mihomo.exe.displaced"

[Code]
#include "wizard-options.iss"

function LegacyInstallAt(const Dir: String): Boolean;
var Command, Publisher: String;
begin
  Result := RegQueryStringValue(HKLM64, '{#OldKey}', 'UninstallString', Command)
    and RegQueryStringValue(HKLM64, '{#OldKey}', 'Publisher', Publisher)
    and ((Publisher = '{#Title}') or (Publisher = 'Moecloud Information (Shanghai) Co Ltd'))
    and (CompareText(RemoveQuotes(Command), AddBackslash(Dir) + 'Uninstall.exe') = 0);
end;

function HasEntries(const Dir: String): Boolean;
var Entry: TFindRec;
begin
  Result := False;
  if FindFirst(AddBackslash(Dir) + '*', Entry) then
  try
    repeat
      if (Entry.Name <> '.') and (Entry.Name <> '..') then begin
        Result := True;
        Break;
      end;
    until not FindNext(Entry);
  finally
    FindClose(Entry);
  end;
end;

function PrepareProduct: String;
var Dir, Previous, Command: String; Code: Integer;
begin
  Dir := ExpandConstant('{app}');
  Result := CheckDestination(Dir);
  if Result <> '' then Exit;
  if RegQueryStringValue(HKLM64, '{#OldKey}_is1', 'InstallLocation', Previous) and
     (CompareText(RemoveBackslashUnlessRoot(Previous), Dir) <> 0) and
     not IsLegacyDefaultDir(Previous) then begin
    Result := CustomMessage('RemovePrevious');
    Exit;
  end;
  if DirExists(Dir) and HasEntries(Dir) and not LegacyInstallAt(Dir) and
     (CompareText(RemoveBackslashUnlessRoot(Previous), Dir) <> 0) then begin
    Result := CustomMessage('UseEmptyFolder');
    Exit;
  end;
  if not ForceDirectories(Dir) then begin
    Result := FmtMessage(SetupMessage(msgErrorCreatingDir), [Dir]);
    Exit;
  end;
  { Install executable files in a directory owned by administrators. }
  Command := '"' + Dir + '" /setowner *S-1-5-32-544';
  if not Exec(ExpandConstant('{sys}\icacls.exe'), Command, '', SW_HIDE, ewWaitUntilTerminated, Code) or (Code <> 0) then begin
    Result := CustomMessage('FolderPermissions');
    Exit;
  end;
  Command := '"' + Dir + '" /inheritance:r /grant:r *S-1-5-18:(OI)(CI)F *S-1-5-32-544:(OI)(CI)F *S-1-5-32-545:(OI)(CI)RX';
  if not Exec(ExpandConstant('{sys}\icacls.exe'), Command, '', SW_HIDE, ewWaitUntilTerminated, Code) or (Code <> 0) then
    Result := CustomMessage('FolderPermissions')
  else Result := PrepareProcesses(Dir, '', '{#ServiceName}');
end;

procedure CurStepChanged(CurStep: TSetupStep);
var Dir: String; Code: Integer;
begin
  Dir := ExpandConstant('{app}');
  { Remove the legacy uninstaller before TrackStep creates the new shortcut. }
  if (CurStep = ssPostInstall) and LegacyInstallAt(Dir) then begin
    DeleteFile(AddBackslash(Dir) + 'Uninstall.exe');
    DeleteFile(ExpandConstant('{commonprograms}\{#Title}.lnk'));
    RegDeleteKeyIncludingSubkeys(HKLM64, '{#OldKey}');
  end;
  TrackStep(CurStep);
  if CurStep = ssPostInstall then begin
    UpgradeServiceAccount('{#ServiceName}');
    { Wait for LZX so sc start cannot race compact.exe, then leave the SCM host
      and core uncompressed (Windows services loading LZX images fail to start). }
    Exec(ExpandConstant('{sys}\compact.exe'), '/c /s:"' + Dir + '" /a /i /exe:lzx', '', SW_HIDE, ewWaitUntilTerminated, Code);
    Exec(ExpandConstant('{sys}\compact.exe'), '/u /a /i "' + Dir + '\resources\maintenance\MihomoService.exe"', '', SW_HIDE, ewWaitUntilTerminated, Code);
    Exec(ExpandConstant('{sys}\compact.exe'), '/u /a /i "' + Dir + '\resources\static\files\win\x64\mihomo.exe"', '', SW_HIDE, ewWaitUntilTerminated, Code);
  end;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var Image: String; Code: Integer;
begin
  if CurUninstallStep <> usUninstall then Exit;
  if RegQueryStringValue(HKLM64, 'SYSTEM\CurrentControlSet\Services\{#ServiceName}', 'ImagePath', Image)
     and (CompareText(RemoveQuotes(Image), ExpandConstant('{app}\resources\maintenance\MihomoService.exe')) = 0) then begin
    Exec(ExpandConstant('{sys}\sc.exe'), 'stop {#ServiceName}', '', SW_HIDE, ewWaitUntilTerminated, Code);
    if not Exec(ExpandConstant('{sys}\sc.exe'), 'delete {#ServiceName}', '', SW_HIDE, ewWaitUntilTerminated, Code) or (Code <> 0) then
      RaiseException(CustomMessage('RemoveServiceError'));
  end;
  RemoveShortcuts;
  CleanSelectedData;
end;

[CustomMessages]
english.ShortcutError=Cannot update the desktop shortcut.
chinesesimp.ShortcutError=无法更新桌面快捷方式。
english.UseEmptyFolder=Select an empty application folder or the existing installation directory.
chinesesimp.UseEmptyFolder=请选择空的应用安装目录或此版本已有的安装目录。
english.RemovePrevious=Uninstall this edition before moving it to another directory.
chinesesimp.RemovePrevious=如需迁移到另一个目录，请先卸载当前版本。
english.FolderPermissions=Setup could not secure the selected application directory. Choose another directory with Windows file permissions.
chinesesimp.FolderPermissions=无法设置安装目录权限。请选择支持 Windows 文件权限的目录。
english.RemoveServiceError=Windows could not remove the Mihomo service. Close the application and retry.
chinesesimp.RemoveServiceError=Windows 无法移除 Mihomo 服务。请关闭应用后重试。
