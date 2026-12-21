#define WizardTitle "ClashModern"
#define WizardExe "clashmodern.exe"
#define WizardId "ClashModern"
#ifndef VersionCode
#error VersionCode must be defined as yyyymmdd-hhmmss by tools/package-windows.ps1
#endif
[Setup]
AppId=ClashModern
AppName=ClashModern
AppVersion=2026.12
AppPublisher=Moecloud Information (Shanghai) Co Ltd
DefaultDirName={autopf}\ClashModern
DefaultGroupName=ClashModern
DisableWelcomePage=no
DisableDirPage=no
DisableProgramGroupPage=no
DisableReadyPage=yes
DisableFinishedPage=no
ShowLanguageDialog=no
LanguageDetectionMethod=uilanguage
UsePreviousTasks=no
AllowNoIcons=yes
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
WizardStyle=modern
SetupIconFile={#Icon}
UninstallDisplayIcon={app}\clashmodern.exe
OutputBaseFilename=ClashModern.Setup.2026.12.windows-x64
VersionInfoVersion=2026.12.0.0
VersionInfoTextVersion={#VersionCode}
Compression=lzma2/max
SolidCompression=yes
LZMAUseSeparateProcess=yes
#ifndef SkipSign
SignTool=CFW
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
english.CFWLaunch=Launch ClashModern
chinesesimp.CFWLaunch=启动 ClashModern
english.CFWShortcutFailed=Unable to update the shortcut at %1.
chinesesimp.CFWShortcutFailed=无法更新位于 %1 的快捷方式。

english.RemoveModernData=Also delete this user's ClashModern settings, local profiles, logs and cache from %1? Linked subscription folders will be kept.
chinesesimp.RemoveModernData=是否同时删除 %1 中此用户的设置、本地配置、日志和缓存？链接到外部的订阅文件夹会保留。
english.RemoveModernDataFailed=Could not remove the user data. Close ClashModern and check the folder.
chinesesimp.RemoveModernDataFailed=无法清理用户数据。请关闭 ClashModern 并检查该目录。

[Tasks]
Name: "desktopicon"; Description: "{cm:CFWDesktop}"; Flags: unchecked
Name: "startmenuicon"; Description: "{cm:CFWStartMenu}"

[Files]
Source: "{#Bundle}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#Bundle}\native\clashmodern-service.exe"; DestDir: "{commonpf64}\ClashModern Service"; Check: CustomLocation; Flags: ignoreversion
Source: "{#Bundle}\native\mihomo.exe"; DestDir: "{commonpf64}\ClashModern Service"; Check: CustomLocation; Flags: ignoreversion
Source: "{#Bundle}\native\wintun.dll"; DestDir: "{commonpf64}\ClashModern Service"; Check: CustomLocation; Flags: ignoreversion
Source: "{#Bundle}\native\service.ps1"; DestDir: "{commonpf64}\ClashModern Service"; Check: CustomLocation; Flags: ignoreversion
Source: "{#Bundle}\native\general-windows.ps1"; DestDir: "{commonpf64}\ClashModern Service"; Check: CustomLocation; Flags: ignoreversion
Source: "{#Bundle}\native\tap\*"; DestDir: "{commonpf64}\ClashModern Service\tap"; Check: CustomLocation; Flags: ignoreversion recursesubdirs createallsubdirs skipifsourcedoesntexist

[UninstallDelete]
Type: dirifempty; Name: "{app}\native"
Type: dirifempty; Name: "{app}"
Type: dirifempty; Name: "{commonpf64}\ClashModern Service"

[Code]
#include "..\..\ClashElectron\wizard-options.iss"

function CustomLocation: Boolean;
begin
  Result := CompareText(ExpandConstant('{app}'), ExpandConstant('{commonpf64}\ClashModern')) <> 0;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  CloseInstallDirProcesses(ExpandConstant('{app}'), 'CFWModernMihomo');
  CloseInstallDirProcesses(ExpandConstant('{commonpf64}\ClashModern Service'), 'CFWModernMihomo');
  Result := '';
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  Key, OldCmd: String;
begin
  if CurStep = ssDone then begin
    FinishInstallation;
    Exit;
  end;
  if CurStep <> ssPostInstall then Exit;
  Key := 'Software\Microsoft\Windows\CurrentVersion\Uninstall\ClashModern';
  if RegQueryStringValue(HKLM64, Key, 'UninstallString', OldCmd) and
     (CompareText(OldCmd, '"' + ExpandConstant('{app}\Uninstall.exe') + '"') = 0) then begin
    DeleteFile(ExpandConstant('{app}\Uninstall.exe'));
    DeleteFile(ExpandConstant('{commonprograms}\ClashModern.lnk'));
    RegDeleteKeyIncludingSubkeys(HKLM64, Key);
  end;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  ServiceImage, Helper, UserData: String;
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
     (CompareText(RemoveQuotes(ServiceImage), ExpandConstant('{app}\clashmodern.exe')) = 0) then
    RegDeleteValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'ClashModern');
  UserData := GetEnv('APPDATA');
  if UserData <> '' then UserData := AddBackslash(UserData) + 'ClashModern';
  if (UserData <> '') and DirExists(UserData) and
     (HasArgument('/PURGEUSERDATA') or (not UninstallSilent and
       (SuppressibleMsgBox(FmtMessage(CustomMessage('RemoveModernData'), [UserData]),
       mbConfirmation, MB_YESNO or MB_DEFBUTTON2, IDNO) = IDYES))) then begin
    if not DelTree(UserData, True, True, True) then
      SuppressibleMsgBox(CustomMessage('RemoveModernDataFailed'), mbError, MB_OK, IDOK);
  end;
end;
