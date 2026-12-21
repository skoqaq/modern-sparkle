#define Title "CFW Mihomo " + Edition
#define ServiceName "CFWMihomo" + Edition
#define OldKey "Software\Microsoft\Windows\CurrentVersion\Uninstall\" + ServiceName
#define WizardTitle Title
#define WizardId ServiceName
#define WizardExe "Clash for Windows.exe"
#ifndef VersionCode
#error VersionCode must be defined as yyyymmdd-HHmmss by ClashElectron/build-inno.ps1
#endif
[Setup]
AppId={#ServiceName}
AppName={#Title}
AppVersion={#ReleaseVersion}
AppPublisher=Moecloud Information (Shanghai) Co Ltd
VersionInfoVersion={#ReleaseVersion}.0.0
VersionInfoTextVersion={#VersionCode}
VersionInfoProductTextVersion={#ReleaseVersion}
VersionInfoProductName={#Title}
DefaultDirName={autopf}\{#Title}
DefaultGroupName={#Title}
DisableWelcomePage=no
DisableDirPage=no
DisableProgramGroupPage=no
DisableReadyPage=yes
DisableFinishedPage=no
ShowLanguageDialog=no
AllowNoIcons=yes
UsePreviousTasks=no
LanguageDetectionMethod=uilanguage
UsePreviousAppDir=yes
AppendDefaultDirName=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequired=admin
WizardStyle=modern
OutputDir={#OutputPath}
OutputBaseFilename=CFW.Mihomo.{#Edition}.Setup.{#ReleaseVersion}.x64
SetupIconFile=app.ico
UninstallDisplayIcon={app}\Clash for Windows.exe
Compression=lzma2/max
SolidCompression=yes
LZMAUseSeparateProcess=yes
#ifndef SkipSign
SignTool=CFWSigner
SignedUninstaller=yes
#endif
CloseApplications=yes
RestartApplications=no

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "chinesesimp"; MessagesFile: "compiler:Languages\ChineseSimplified.isl"

[Messages]
english.SelectDirBrowseLabel=To choose a different folder, click Browse. Click Install to begin.
chinesesimp.SelectDirBrowseLabel=如需更换文件夹，请点击“浏览”。选好位置后点击“安装”。
english.FinishedLabel=Setup has finished installing [name] on your computer.
chinesesimp.FinishedLabel=安装程序已在您的计算机上安装了 [name]。

[CustomMessages]
english.CFWDesktop=Create a desktop shortcut
chinesesimp.CFWDesktop=创建桌面快捷方式
english.CFWStartMenu=Create a Start menu shortcut
chinesesimp.CFWStartMenu=创建开始菜单快捷方式
english.CFWLaunch=Launch {#Title}
chinesesimp.CFWLaunch=启动 {#Title}
english.CFWShortcutFailed=Unable to update the shortcut at %1.
chinesesimp.CFWShortcutFailed=无法更新位于 %1 的快捷方式。

[Tasks]
Name: "desktopicon"; Description: "{cm:CFWDesktop}"; Flags: unchecked
Name: "startmenuicon"; Description: "{cm:CFWStartMenu}"

[Files]
Source: "{#Runtime}\*"; DestDir: "{app}"; Excludes: "\data,\data\*,\resources\subconverter,\resources\subconverter\*,\resources\static\files\win\common\tun2socks\tap-windows-installer.exe,\resources\static\files\win\common\tun2socks\i386\*,\resources\static\files\win\common\tun2socks\*.bat,\resources\app.asar,\resources\maintenance\maintenance.ps1,\Clash for Windows.exe"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#Branded}"; DestDir: "{app}"; DestName: "Clash for Windows.exe"; Flags: ignoreversion
Source: "{#Archive}"; DestDir: "{app}\resources"; DestName: "app.asar"; Flags: ignoreversion
Source: "{#Maintenance}"; DestDir: "{app}\resources\maintenance"; DestName: "maintenance.ps1"; Flags: ignoreversion

Source: "{#GeneralScript}"; DestDir: "{app}\resources\maintenance"; DestName: "general-windows.ps1"; Flags: ignoreversion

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

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usUninstall then RemoveShortcuts;
end;

function LegacyInstallAt(const Dir: String): Boolean;
var Command, Publisher: String;
begin
  Result := RegQueryStringValue(HKLM64, '{#OldKey}', 'UninstallString', Command)
    and RegQueryStringValue(HKLM64, '{#OldKey}', 'Publisher', Publisher)
    and (Publisher = 'Moecloud Information (Shanghai) Co Ltd')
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

function PrepareToInstall(var NeedsRestart: Boolean): String;
var Dir, Previous, Command: String; Code: Integer;
begin
  Dir := ExpandConstant('{app}');
  if RegQueryStringValue(HKLM64, '{#OldKey}_is1', 'InstallLocation', Previous) and
     (CompareText(RemoveBackslashUnlessRoot(Previous), Dir) <> 0) then begin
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
  CloseInstallDirProcesses(Dir, '{#ServiceName}');
  { Install executable files in a directory owned by administrators. }
  Command := '"' + Dir + '" /setowner *S-1-5-32-544';
  if not Exec(ExpandConstant('{sys}\icacls.exe'), Command, '', SW_HIDE, ewWaitUntilTerminated, Code) or (Code <> 0) then begin
    Result := CustomMessage('FolderPermissions');
    Exit;
  end;
  Command := '"' + Dir + '" /inheritance:r /grant:r *S-1-5-18:(OI)(CI)F *S-1-5-32-544:(OI)(CI)F *S-1-5-32-545:(OI)(CI)RX';
  if not Exec(ExpandConstant('{sys}\icacls.exe'), Command, '', SW_HIDE, ewWaitUntilTerminated, Code) or (Code <> 0) then
    Result := CustomMessage('FolderPermissions');
end;

procedure CurStepChanged(CurStep: TSetupStep);
var Dir: String;
begin
  Dir := ExpandConstant('{app}');
  if CurStep = ssDone then FinishInstallation;
  if (CurStep = ssPostInstall) and LegacyInstallAt(Dir) then begin
    DeleteFile(AddBackslash(Dir) + 'Uninstall.exe');
    DeleteFile(ExpandConstant('{commonprograms}\{#Title}.lnk'));
    RegDeleteKeyIncludingSubkeys(HKLM64, '{#OldKey}');
  end;
end;

function InitializeUninstall(): Boolean;
var Image: String; Code: Integer;
begin
  Result := True;
  if RegQueryStringValue(HKLM64, 'SYSTEM\CurrentControlSet\Services\{#ServiceName}', 'ImagePath', Image)
     and (CompareText(RemoveQuotes(Image), ExpandConstant('{app}\resources\maintenance\MihomoService.exe')) = 0) then begin
    Exec(ExpandConstant('{sys}\sc.exe'), 'stop {#ServiceName}', '', SW_HIDE, ewWaitUntilTerminated, Code);
    Result := Exec(ExpandConstant('{sys}\sc.exe'), 'delete {#ServiceName}', '', SW_HIDE, ewWaitUntilTerminated, Code) and (Code = 0);
    if not Result then SuppressibleMsgBox(CustomMessage('RemoveServiceError'), mbError, MB_OK, IDOK);
  end;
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
