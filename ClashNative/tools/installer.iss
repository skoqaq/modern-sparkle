#define WizardTitle "Clash for Windows Native"
#define WizardExe "cfw_native.exe"
#define WizardId "CFWNative"
#ifndef VersionCode
#error VersionCode must be defined as yyyymmdd-hhmmss by tools/package-windows.ps1
#endif
[Setup]
AppId=CFWNative
AppName=Clash for Windows Native
AppVersion=2026.12
AppPublisher=Moecloud Information (Shanghai) Co Ltd
DefaultDirName={autopf}\CFW Native
DefaultGroupName=Clash for Windows Native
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
UninstallDisplayIcon={app}\cfw_native.exe
OutputBaseFilename=CFW.Native.Setup.2026.12.windows-x64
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
english.CFWLaunch=Launch Clash for Windows Native
chinesesimp.CFWLaunch=启动 Clash for Windows Native
english.CFWShortcutFailed=Unable to update the shortcut at %1.
chinesesimp.CFWShortcutFailed=无法更新位于 %1 的快捷方式。

english.RemoveNativeData=Also delete this user's CFW Native settings, local profiles, logs and cache from %1? Linked subscription folders will be kept.
chinesesimp.RemoveNativeData=是否同时删除 %1 中此用户的设置、本地配置、日志和缓存？链接到外部的订阅文件夹会保留。
english.RemoveNativeDataFailed=Could not remove the user data. Close CFW Native and check the folder.
chinesesimp.RemoveNativeDataFailed=无法清理用户数据。请关闭 CFW Native 并检查该目录。

[Tasks]
Name: "desktopicon"; Description: "{cm:CFWDesktop}"; Flags: unchecked
Name: "startmenuicon"; Description: "{cm:CFWStartMenu}"

[Files]
Source: "{#Bundle}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#Bundle}\native\cfw-system.exe"; DestDir: "{commonpf64}\CFW Native Service"; Check: CustomLocation; Flags: ignoreversion
Source: "{#Bundle}\native\mihomo.exe"; DestDir: "{commonpf64}\CFW Native Service"; Check: CustomLocation; Flags: ignoreversion
Source: "{#Bundle}\native\wintun.dll"; DestDir: "{commonpf64}\CFW Native Service"; Check: CustomLocation; Flags: ignoreversion
Source: "{#Bundle}\native\service.ps1"; DestDir: "{commonpf64}\CFW Native Service"; Check: CustomLocation; Flags: ignoreversion

Source: "{#Bundle}\native\general-windows.ps1"; DestDir: "{commonpf64}\CFW Native Service"; Check: CustomLocation; Flags: ignoreversion
Source: "{#Bundle}\native\tap\*"; DestDir: "{commonpf64}\CFW Native Service\tap"; Check: CustomLocation; Flags: ignoreversion recursesubdirs createallsubdirs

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

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  CloseInstallDirProcesses(ExpandConstant('{app}'), 'CFWNativeMihomo');
  CloseInstallDirProcesses(ExpandConstant('{commonpf64}\CFW Native Service'), 'CFWNativeMihomo');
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
  Key := 'Software\Microsoft\Windows\CurrentVersion\Uninstall\CFWNative';
  if RegQueryStringValue(HKLM64, Key, 'UninstallString', OldCmd) and
     (CompareText(OldCmd, '"' + ExpandConstant('{app}\Uninstall.exe') + '"') = 0) then begin
    DeleteFile(ExpandConstant('{app}\Uninstall.exe'));
    DeleteFile(ExpandConstant('{commonprograms}\Clash for Windows Native.lnk'));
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
  if CustomLocation then Helper := ExpandConstant('{commonpf64}\CFW Native Service\cfw-system.exe')
  else Helper := ExpandConstant('{app}\native\cfw-system.exe');
  if RegQueryStringValue(HKLM64, 'SYSTEM\CurrentControlSet\Services\CFWNativeMihomo', 'ImagePath', ServiceImage) and
     (Pos(Lowercase('"' + Helper + '" service-host '), Lowercase(ServiceImage)) = 1) then begin
    Exec(ExpandConstant('{sys}\sc.exe'), 'stop CFWNativeMihomo', '', SW_HIDE, ewWaitUntilTerminated, ExitCode);
    Exec(ExpandConstant('{sys}\sc.exe'), 'delete CFWNativeMihomo', '', SW_HIDE, ewWaitUntilTerminated, ExitCode);
  end;
  if RegQueryStringValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'CFW Native', ServiceImage) and
     (CompareText(RemoveQuotes(ServiceImage), ExpandConstant('{app}\cfw_native.exe')) = 0) then
    RegDeleteValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'CFW Native');
  UserData := GetEnv('APPDATA');
  if UserData <> '' then UserData := AddBackslash(UserData) + 'CFW Native';
  if (UserData <> '') and DirExists(UserData) and
     (HasArgument('/PURGEUSERDATA') or (not UninstallSilent and
       (SuppressibleMsgBox(FmtMessage(CustomMessage('RemoveNativeData'), [UserData]),
       mbConfirmation, MB_YESNO or MB_DEFBUTTON2, IDNO) = IDYES))) then begin
    if not Exec(ExpandConstant('{app}\native\cfw-bridge.exe'), '--remove-user-data "' + UserData + '"',
       '', SW_HIDE, ewWaitUntilTerminated, ExitCode) or (ExitCode <> 0) then
      SuppressibleMsgBox(CustomMessage('RemoveNativeDataFailed'), mbError, MB_OK, IDOK);
  end;
end;
