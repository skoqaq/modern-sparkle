#ifndef LegacyAppDir
#define LegacyAppDir
#endif
#ifndef LegacyExe
#define LegacyExe
#endif
#ifndef FreshAppDir
#define FreshAppDir
#endif
#ifndef LegacyShortcut
#define LegacyShortcut
#endif

var
  DesktopOption, MenuOption: TNewCheckBox;
  PreviousDirectory, PreviousVersion, PreviousServiceName: String;
  OptionsLoaded, ShortcutsApplied, Downgrade, LanguageChanged: Boolean;
  Customize, LaunchButton, Details, OpenLog, CopyLog, CopyPath: TNewButton;
  Languages: TNewComboBox;
  Heading, Subtitle, Summary, ProgressTitle, Percent: TNewStaticText;
  Rows, States: array[0..6] of TNewStaticText;
  History, LockedPath: TNewMemo;
  StageStatus: TNewStaticText;
  StageNames: array[0..6] of String;
  CurrentStage, InstalledFiles: Integer;
  LastPercent: String;

function Tr(const English, Chinese: String): String;
begin
  if IsUninstaller then begin
    if ActiveLanguage = 'chinesesimp' then Result := Chinese else Result := English;
  end else if Languages.ItemIndex = 1 then Result := Chinese else Result := English;
end;

function LegacyDefaultDir: String;
begin
  if '{#LegacyAppDir}' = '' then Result := ''
  else Result := RemoveBackslashUnlessRoot(ExpandConstant('{autopf}\{#LegacyAppDir}'));
end;

function FreshDefaultDir: String;
begin
  if '{#FreshAppDir}' = '' then Result := ''
  else Result := RemoveBackslashUnlessRoot(ExpandConstant('{autopf}\{#FreshAppDir}'));
end;

function IsLegacyDefaultDir(const Dir: String): Boolean;
begin
  Result := (LegacyDefaultDir <> '') and
    (CompareText(RemoveBackslashUnlessRoot(Dir), LegacyDefaultDir) = 0);
end;

function DesktopLink: String;
begin
  Result := ExpandConstant('{autodesktop}\{#WizardTitle}.lnk');
end;

function GroupRoot: String;
begin
  if IsUninstaller then
    Result := ExpandConstant('{group}')
  else
    // {group} is uninitialized before the program group page under /VERYSILENT.
    Result := ExpandConstant('{commonprograms}\' + WizardForm.GroupEdit.Text);
end;

function MenuLink: String;
begin
  Result := AddBackslash(GroupRoot) + '{#WizardTitle}.lnk';
end;

function LinkTargets(const LinkName, Directory: String): Boolean;
var
  Shell, Shortcut: Variant;
  Target: String;
begin
  Result := False;
  if (Directory = '') or not FileExists(LinkName) then Exit;
  try
    Shell := CreateOleObject('WScript.Shell');
    Shortcut := Shell.CreateShortcut(LinkName);
    Target := Shortcut.TargetPath;
    Result := CompareText(Target, AddBackslash(Directory) + '{#WizardExe}') = 0;
  except
    Log('Unable to read shortcut ' + LinkName);
  end;
end;

function OwnDesktopLink: Boolean;
begin
  Result := LinkTargets(DesktopLink, ExpandConstant('{app}'));
end;

function OwnMenuLink: Boolean;
begin
  Result := LinkTargets(MenuLink, ExpandConstant('{app}'));
end;

function HasArgument(const Name: String): Boolean;
var
  I: Integer;
begin
  Result := True;
  for I := 1 to ParamCount do
    if (CompareText(ParamStr(I), Name) = 0) or
       (Pos(Uppercase(Name) + '=', Uppercase(ParamStr(I))) = 1) then Exit;
  Result := False;
end;

function Choice(Host: TWinControl; const Caption: String): TNewCheckBox;
begin
  Result := TNewCheckBox.Create(Host);
  Result.Parent := Host;
  Result.Caption := Caption;
  Result.Width := Host.ClientWidth;
  Result.Height := ScaleY(20);
end;

function ShouldSkipPage(PageID: Integer): Boolean;
begin
  Result := (PageID = wpSelectProgramGroup) or (PageID = wpSelectTasks);
end;

procedure ReadTasks(const Value: String; Merge: Boolean);
var Names: String;
begin
  Names := ',' + Lowercase(Value) + ',';
  StringChangeEx(Names, ' ', '', True);
  StringChangeEx(Names, '*', '', True);
  if not Merge then begin
    DesktopOption.Checked := False;
    MenuOption.Checked := False;
  end;
  if Pos(',desktopicon,', Names) > 0 then DesktopOption.Checked := True;
  if Pos(',startmenuicon,', Names) > 0 then MenuOption.Checked := True;
  if Pos(',!desktopicon,', Names) > 0 then DesktopOption.Checked := False;
  if Pos(',!startmenuicon,', Names) > 0 then MenuOption.Checked := False;
end;

procedure LoadOptions;
var Inf, Tasks: String;
begin
  if OptionsLoaded then Exit;
  { Inno populates TasksList only after the destination page. }
  MenuOption.Checked := True;
  Inf := ExpandConstant('{param:LOADINF|}');
  if Inf <> '' then begin
    Tasks := GetIniString('Setup', 'Tasks', 'startmenuicon', Inf);
    ReadTasks(Tasks, False);
  end;
  if HasArgument('/TASKS') then ReadTasks(ExpandConstant('{param:TASKS|}'), False);
  if HasArgument('/MERGETASKS') then ReadTasks(ExpandConstant('{param:MERGETASKS|}'), True);
  if (PreviousDirectory <> '') and not HasArgument('/TASKS') and
     not HasArgument('/MERGETASKS') and not HasArgument('/LOADINF') then begin
    DesktopOption.Checked := LinkTargets(DesktopLink, PreviousDirectory);
    MenuOption.Checked := LinkTargets(MenuLink, PreviousDirectory);
  end;
  if HasArgument('/NOICONS') or WizardForm.NoIconsCheck.Checked then begin
    MenuOption.Checked := False;
    MenuOption.Enabled := False;
  end;
  OptionsLoaded := True;
end;

procedure SetShortcut(const LinkName: String; Wanted: Boolean);
var
  AppDir: String;
begin
  AppDir := ExpandConstant('{app}');
  if Wanted then begin
    if not ForceDirectories(ExtractFileDir(LinkName)) then
      RaiseException(FmtMessage(CustomMessage('CFWShortcutFailed'), [LinkName]));
    CreateShellLink(LinkName, '{#WizardTitle}',
      AddBackslash(AppDir) + '{#WizardExe}', '', AppDir,
      AddBackslash(AppDir) + '{#WizardExe}', 0, SW_SHOWNORMAL);
  end else if LinkTargets(LinkName, AppDir) or LinkTargets(LinkName, PreviousDirectory) then
    if not DeleteFile(LinkName) then
      RaiseException(FmtMessage(CustomMessage('CFWShortcutFailed'), [LinkName]));
end;

procedure ApplyShortcuts;
begin
  if ShortcutsApplied then Exit;
  LoadOptions;
  SetShortcut(DesktopLink, DesktopOption.Checked);
  SetShortcut(MenuLink, MenuOption.Checked);
  ShortcutsApplied := True;
end;

procedure LaunchClick(Sender: TObject);
var Code: Integer;
begin
  if WizardSilent or (WizardForm.CurPageID <> wpFinished) then Exit;
  if ExecAsOriginalUser(ExpandConstant('{app}\{#WizardExe}'), '',
    ExpandConstant('{app}'), SW_SHOWNORMAL, ewNoWait, Code) then
    WizardForm.NextButton.OnClick(WizardForm.NextButton)
  else MsgBox(SysErrorMessage(Code), mbError, MB_OK);
end;

procedure RemoveShortcuts;
begin
  if OwnDesktopLink then DeleteFile(DesktopLink);
  if OwnMenuLink then begin
    DeleteFile(MenuLink);
    RemoveDir(ExtractFileDir(MenuLink));
  end;
end;

function Button(Host: TWinControl; const Title: String; Handler: TNotifyEvent): TNewButton;
begin
  Result := TNewButton.Create(Host);
  Result.Parent := Host;
  Result.Caption := Title;
  Result.Height := ScaleY(25);
  Result.OnClick := Handler;
end;

function TextBlock(Host: TWinControl; const Title: String; Y, H: Integer): TNewStaticText;
begin
  Result := TNewStaticText.Create(Host);
  Result.Parent := Host;
  Result.AutoSize := False;
  Result.WordWrap := True;
  Result.ShowAccelChar := False;
  Result.SetBounds(0, Y, Host.ClientWidth, H);
  Result.Caption := Title;
end;

procedure ExpandOptions(Sender: TObject);
var Expanded: Boolean;
begin
  Expanded := not DesktopOption.Visible;
  DesktopOption.Visible := Expanded;
  MenuOption.Visible := Expanded;
  WizardForm.DirEdit.Visible := Expanded and (PreviousDirectory = '');
  if PreviousDirectory <> '' then LockedPath.Visible := Expanded;
  WizardForm.DirBrowseButton.Visible := Expanded and (PreviousDirectory = '');
  if Expanded then Customize.Caption := Tr('Hide options', '收起选项')
  else Customize.Caption := Tr('Customize installation', '自定义安装');
end;

procedure RecordAction(const S: String);
begin
  Log(S);
  if WizardSilent then Exit;
  if History.Lines.Count >= 500 then History.Lines.Delete(0);
  History.Lines.Add(GetDateTimeString('hh:nn:ss', ':', ':') + '  ' + S);
end;

procedure Stage(Index: Integer; const State: String);
begin
  CurrentStage := Index;
  StageStatus.Caption := StageNames[Index];
  RecordAction(StageNames[Index] + ': ' + State);
  States[Index].Caption := State;
  Rows[Index].Font.Style := [];
  if State = Tr('Running', '进行中') then Rows[Index].Font.Style := [fsBold];
  States[Index].Refresh;
  Rows[Index].Refresh;
end;

procedure StartStage(Index: Integer);
begin
  Stage(Index, Tr('Running', '进行中'));
end;

procedure DoneStage(Index: Integer);
begin
  Stage(Index, Tr('Done', '已完成'));
end;

procedure ShowDetails(Sender: TObject);
var I: Integer;
begin
  History.Visible := not History.Visible;
  ProgressTitle.Visible := not History.Visible;
  for I := 0 to 6 do begin
    States[I].Visible := not History.Visible;
    Rows[I].Visible := not History.Visible;
  end;
  CopyLog.Visible := History.Visible;
  if History.Visible then Details.Caption := Tr('Show stages', '显示流程')
  else Details.Caption := Tr('Show details', '查看详情');
end;

procedure CopyHistory(Sender: TObject);
begin
  History.SelectAll;
  SendMessage(History.Handle, $301, 0, 0);
end;

procedure ViewLog(Sender: TObject);
var Code: Integer;
begin
  if not ExecAsOriginalUser(ExpandConstant('{sys}\notepad.exe'), '"' + ExpandConstant('{log}') + '"',
    '', SW_SHOWNORMAL, ewNoWait, Code) then MsgBox(SysErrorMessage(Code), mbError, MB_OK);
end;

procedure CopyLogPath(Sender: TObject);
var Edit: TNewEdit;
begin
  Edit := TNewEdit.Create(WizardForm);
  try
    Edit.Parent := WizardForm;
    Edit.Visible := False;
    Edit.Text := ExpandConstant('{log}');
    Edit.SelectAll;
    SendMessage(Edit.Handle, $301, 0, 0);
  finally
    Edit.Free;
  end;
end;

procedure ReadPrevious;
var Key: String;
begin
  Key := 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{#WizardId}_is1';
  if not RegQueryStringValue(HKLM64, Key, 'InstallLocation', PreviousDirectory) then begin
    Key := 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{#WizardId}';
    RegQueryStringValue(HKLM64, Key, 'InstallLocation', PreviousDirectory);
  end;
  PreviousDirectory := RemoveBackslashUnlessRoot(PreviousDirectory);
  if PreviousDirectory = '' then Exit;
  RegQueryStringValue(HKLM64, Key, 'DisplayVersion', PreviousVersion);
end;

function InstallCaption: String;
var Old, Target: Int64; Comparison: Integer;
begin
  Result := Tr('Install now', '立即安装');
  if PreviousDirectory = '' then Exit;
  Result := Tr('Reinstall', '重新安装');
  if StrToVersion(PreviousVersion, Old) and StrToVersion('{#ReleaseVersion}', Target) then begin
    Comparison := ComparePackedVersion(Old, Target);
    Downgrade := Comparison > 0;
    if Downgrade then Result := Tr('Downgrade', '降级安装')
    else if Comparison < 0 then Result := Tr('Update now', '立即更新');
  end;
end;

procedure LocalizeDiskSpace;
var S, Size: String; I, Last: Integer;
begin
  // Preserve Inno's calculated size, including its rounding and unit.
  S := WizardForm.DiskSpaceLabel.Caption;
  Last := Pos(' MB', S);
  if Last = 0 then Last := Pos(' GB', S);
  if Last = 0 then Exit;
  I := 1;
  while (I < Last) and (Pos(S[I], '0123456789') = 0) do Inc(I);
  if I >= Last then Exit;
  Size := Copy(S, I, Last + 3 - I);
  WizardForm.DiskSpaceLabel.Caption := Tr('At least ' + Size + ' of free disk space is required.',
    '至少需要 ' + Size + ' 的可用磁盘空间。');
end;

procedure SwitchLanguage(Sender: TObject);
var I: Integer;
begin
  LanguageChanged := (Languages.ItemIndex = 1) <> (ActiveLanguage = 'chinesesimp');
  LocalizeDiskSpace;
  WizardForm.StatusLabel.Visible := not LanguageChanged;
  StageStatus.Visible := LanguageChanged;
  WizardForm.NextButton.Caption := InstallCaption;
  WizardForm.CancelButton.Caption := Tr('Cancel', '取消');
  WizardForm.DirBrowseButton.Caption := Tr('Browse…', '浏览…');
  WizardForm.Caption := Tr('Setup - ', '安装 - ') + '{#WizardTitle}';
  if DesktopOption.Visible then Customize.Caption := Tr('Hide options', '收起选项')
  else Customize.Caption := Tr('Customize installation', '自定义安装');
  if PreviousDirectory <> '' then
    Summary.Caption := Tr('The proxy may disconnect briefly. Uninstall first to change folders.',
      '更新可能短暂中断代理连接。如需更换目录，请先卸载。')
  else Summary.Caption := Tr('Install for all users on this computer.', '为此电脑上的所有用户安装。');
  DesktopOption.Caption := Tr('Create a desktop shortcut', '创建桌面快捷方式');
  MenuOption.Caption := Tr('Create a Start menu shortcut', '创建开始菜单快捷方式');
  ProgressTitle.Caption := Tr('Installing ', '正在安装 ') + '{#WizardTitle}';
  StageNames[0] := Tr('Check installation', '检查安装环境');
  StageNames[1] := Tr('Check space and destination', '检查磁盘空间和安装目录');
  StageNames[2] := Tr('Stop service', '停止关联服务');
  StageNames[3] := Tr('Close running applications', '关闭正在运行的客户端');
  StageNames[4] := Tr('Install application files', '解压并复制应用文件');
  StageNames[5] := Tr('Update shortcuts', '更新快捷方式');
  StageNames[6] := Tr('Finish installation', '完成安装');
  for I := 0 to 6 do Rows[I].Caption := StageNames[I];
  Details.Caption := Tr('Show details', '查看详情');
  CopyLog.Caption := Tr('Copy', '复制记录');
  OpenLog.Caption := Tr('Open log', '打开日志');
  CopyPath.Caption := Tr('Copy log path', '复制日志路径');
  LaunchButton.Caption := Tr('Launch ', '启动 ') + '{#WizardTitle}';
end;

procedure InitializeWizard;
var W, H, X, I: Integer; Home, Progress: TNewNotebookPage; Info: String;
begin
  ReadPrevious;
  Home := WizardForm.SelectDirPage;
  Progress := WizardForm.InstallingPage;
  WizardForm.MainPanel.Visible := False;
  WizardForm.Bevel1.Visible := False;
  H := WizardForm.InnerPage.ClientHeight;
  X := WizardForm.InnerPage.ClientWidth * 36 div 100;
  WizardForm.WizardBitmapImage.Parent := WizardForm.InnerPage;
  WizardForm.WizardBitmapImage.SetBounds(0, 0, X, H);
  WizardForm.WizardBitmapImage2.SetBounds(0, 0, X, H);
  X := X + ScaleX(24);
  W := WizardForm.InnerPage.ClientWidth - X - ScaleX(24);
  WizardForm.InnerNotebook.SetBounds(X, ScaleY(16), W, H - ScaleY(32));
  H := Home.ClientHeight;
  W := Home.ClientWidth;
  WizardForm.SelectDirBitmapImage.Visible := False;
  WizardForm.SelectDirLabel.Visible := False;
  WizardForm.SelectDirBrowseLabel.Visible := False;
  Heading := TextBlock(Home, '{#WizardTitle}', ScaleY(33), ScaleY(35));
  Heading.Font.Size := 16;
  Heading.Font.Style := [fsBold];
  Info := '{#ReleaseVersion}';
  if PreviousVersion <> '' then Info := PreviousVersion + '  →  ' + Info;
  Subtitle := TextBlock(Home, Info, ScaleY(68), ScaleY(19));
  Languages := TNewComboBox.Create(Home);
  Languages.Parent := Home;
  Languages.Style := csDropDownList;
  Languages.Items.Add('English');
  Languages.Items.Add('简体中文');
  if ActiveLanguage = 'english' then Languages.ItemIndex := 0 else Languages.ItemIndex := 1;
  Languages.SetBounds(W - ScaleX(100), 0, ScaleX(100), ScaleY(24));
  if PreviousDirectory <> '' then begin
    if not HasArgument('/DIR') then begin
      if IsLegacyDefaultDir(PreviousDirectory) and (FreshDefaultDir <> '') then
        WizardForm.DirEdit.Text := FreshDefaultDir
      else
        WizardForm.DirEdit.Text := PreviousDirectory;
    end;
    WizardForm.DirEdit.ReadOnly := True;
  end;
  Summary := TextBlock(Home, '', ScaleY(91), ScaleY(38));
  Customize := Button(Home, Tr('Customize installation', '自定义安装'), @ExpandOptions);
  Customize.SetBounds(0, ScaleY(133), ScaleX(155), ScaleY(25));
  WizardForm.DirEdit.SetBounds(0, ScaleY(169), W - ScaleX(85), WizardForm.DirEdit.Height);
  WizardForm.DirBrowseButton.SetBounds(W - ScaleX(78), ScaleY(168), ScaleX(78), ScaleY(25));
  if PreviousDirectory <> '' then begin
    LockedPath := TNewMemo.Create(Home);
    LockedPath.Parent := Home;
    LockedPath.SetBounds(0, ScaleY(165), W, ScaleY(52));
    LockedPath.ReadOnly := True;
    LockedPath.WordWrap := True;
    LockedPath.ScrollBars := ssVertical;
    LockedPath.Text := WizardForm.DirEdit.Text;
    LockedPath.SelStart := 0;
  end;
  DesktopOption := Choice(Home, CustomMessage('CFWDesktop'));
  MenuOption := Choice(Home, CustomMessage('CFWStartMenu'));
  DesktopOption.Top := ScaleY(202);
  MenuOption.Top := ScaleY(226);
  if PreviousDirectory <> '' then begin
    DesktopOption.Top := ScaleY(222);
    MenuOption.Top := ScaleY(246);
  end;
  WizardForm.DiskSpaceLabel.SetBounds(0, H - ScaleY(30), W, ScaleY(30));
  ExpandOptions(nil);
  if (PreviousDirectory <> '') or HasArgument('/DIR') then ExpandOptions(nil);

  ProgressTitle := TextBlock(Progress, Tr('Installing ', '正在安装 ') + '{#WizardTitle}', 0, ScaleY(38));
  ProgressTitle.Font.Size := 12;
  ProgressTitle.Font.Style := [fsBold];
  for I := 0 to 6 do begin
    Rows[I] := TextBlock(Progress, StageNames[I], ScaleY(40) + I * ((H - ScaleY(155)) div 7), ScaleY(22));
    Rows[I].Width := W - ScaleX(75);
    States[I] := TextBlock(Progress, Tr('Pending', '等待中'), Rows[I].Top, Rows[I].Height);
    States[I].Width := ScaleX(70);
    States[I].Left := W - States[I].Width;
    States[I].Alignment := taRightJustify;
  end;
  History := TNewMemo.Create(Progress);
  History.Parent := Progress;
  History.SetBounds(0, 0, W, H - ScaleY(115));
  History.ScrollBars := ssVertical;
  History.ReadOnly := True;
  History.Visible := False;
  WizardForm.StatusLabel.SetBounds(0, H - ScaleY(107), W - ScaleX(48), ScaleY(20));
  StageStatus := TextBlock(Progress, '', H - ScaleY(107), ScaleY(20));
  StageStatus.Width := W - ScaleX(48);
  Percent := TextBlock(Progress, '', H - ScaleY(107), ScaleY(20));
  Percent.Left := W - ScaleX(45);
  Percent.Width := ScaleX(45);
  WizardForm.ProgressGauge.SetBounds(0, H - ScaleY(84), W, ScaleY(14));
  WizardForm.FilenameLabel.SetBounds(0, H - ScaleY(64), W, ScaleY(22));
  Details := Button(Progress, Tr('Show details', '查看详情'), @ShowDetails);
  CopyLog := Button(Progress, Tr('Copy', '复制记录'), @CopyHistory);
  OpenLog := Button(Progress, Tr('Open log', '打开日志'), @ViewLog);
  Details.SetBounds(0, H - ScaleY(27), ScaleX(102), ScaleY(25));
  CopyLog.SetBounds(ScaleX(108), Details.Top, ScaleX(82), Details.Height);
  CopyLog.Visible := False;
  OpenLog.SetBounds(W - ScaleX(95), Details.Top, ScaleX(95), Details.Height);
  LaunchButton := Button(WizardForm.FinishedPage, CustomMessage('CFWLaunch'), @LaunchClick);
  LaunchButton.SetBounds(X, H div 2, W, ScaleY(30));
  CopyPath := Button(WizardForm.FinishedPage, Tr('Copy log path', '复制日志路径'), @CopyLogPath);
  CopyPath.SetBounds(X + ScaleX(104), LaunchButton.Top + LaunchButton.Height + ScaleY(12),
    ScaleX(122), OpenLog.Height);
  Languages.OnChange := @SwitchLanguage;
  SwitchLanguage(nil);
end;

procedure CurPageChanged(CurPageID: Integer);
begin
  if LanguageChanged then WizardForm.CancelButton.Caption := Tr('Cancel', '取消');
  if CurPageID = wpSelectDir then begin
    LocalizeDiskSpace;
    LoadOptions;
    WizardForm.NextButton.Caption := InstallCaption;
  end;
  if CurPageID = wpFinished then begin
    DoneStage(6);
    WizardForm.FinishedHeadingLabel.Left := LaunchButton.Left;
    WizardForm.FinishedHeadingLabel.Width := LaunchButton.Width;
    WizardForm.FinishedLabel.Left := LaunchButton.Left;
    WizardForm.FinishedLabel.Width := LaunchButton.Width;
    LaunchButton.Visible := not WizardForm.YesRadio.Visible;
    CopyPath.Visible := LaunchButton.Visible;
    OpenLog.Visible := LaunchButton.Visible;
    OpenLog.Parent := WizardForm.FinishedPage;
    OpenLog.Left := LaunchButton.Left;
    OpenLog.Top := LaunchButton.Top + LaunchButton.Height + ScaleY(12);
    if LanguageChanged and LaunchButton.Visible then begin
      WizardForm.FinishedHeadingLabel.Caption := Tr('Installation complete', '安装完成');
      WizardForm.FinishedLabel.Caption := '{#WizardTitle}' + Tr(' is installed.', ' 已安装。');
      WizardForm.NextButton.Caption := Tr('Finish', '完成');
    end;
    if not ShortcutsApplied then WizardForm.FinishedLabel.Caption :=
      Tr('Installation finished, but shortcuts could not be updated. See the log.',
        '安装完成，但快捷方式更新失败。请查看日志。');
  end;
end;

function NextButtonClick(CurPageID: Integer): Boolean;
begin
  Result := True;
  if (CurPageID = wpSelectDir) and Downgrade and not WizardSilent then
    Result := MsgBox(Tr('An older version may not read your settings. Downgrade anyway?',
      '旧版本可能无法读取当前配置。仍要降级吗？'), mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES;
end;

procedure CurInstallProgressChanged(CurProgress, MaxProgress: Integer);
var
  NewPercent: String;
begin
  if (MaxProgress > 0) and (CurrentStage = 4) then begin
    NewPercent := IntToStr(Int64(CurProgress) * 100 div MaxProgress) + '%';
    if NewPercent <> LastPercent then begin
      LastPercent := NewPercent;
      Percent.Caption := NewPercent;
    end;
  end;
end;

procedure FileInstalled;
begin
  Inc(InstalledFiles);
  { Inno calls AfterInstall once per file; logging every file duplicates the
    built-in setup log and makes the installing page stutter. }
  if (InstalledFiles <= 2) or (InstalledFiles mod 25 = 0) then
    RecordAction(Tr('Installed: ', '已写入：') + ExpandConstant(CurrentFilename));
end;

procedure TrackStep(Step: TSetupStep);
var
  Image: String;
  Code: Integer;
begin
  if Step = ssInstall then begin
    InstalledFiles := 0;
    LastPercent := '';
    Percent.Caption := '';
    StartStage(4);
  end;
  if Step = ssPostInstall then begin
    DoneStage(4);
    Percent.Caption := '';
    RecordAction(Tr('Installed files: ', '已写入文件数：') + IntToStr(InstalledFiles));
    if IsLegacyDefaultDir(PreviousDirectory) and
       (CompareText(PreviousDirectory, RemoveBackslashUnlessRoot(ExpandConstant('{app}'))) <> 0) then begin
      if (PreviousServiceName <> '') and
         RegQueryStringValue(HKLM64, 'SYSTEM\CurrentControlSet\Services\' + PreviousServiceName, 'ImagePath', Image) and
         (Pos(Lowercase(AddBackslash(PreviousDirectory)), Lowercase(Image)) > 0) then begin
        Exec(ExpandConstant('{sys}\sc.exe'), 'stop ' + PreviousServiceName, '', SW_HIDE, ewWaitUntilTerminated, Code);
        Sleep(1500);
        Exec(ExpandConstant('{sys}\sc.exe'), 'delete ' + PreviousServiceName, '', SW_HIDE, ewWaitUntilTerminated, Code);
      end;
      if not DelTree(PreviousDirectory, True, True, True) then
        Log('Failed to remove legacy install dir ' + PreviousDirectory)
      else
        RecordAction(Tr('Removed previous install folder.', '已删除旧安装目录。'));
    end;
    if '{#LegacyShortcut}' <> '' then begin
      DeleteFile(ExpandConstant('{autodesktop}\{#LegacyShortcut}.lnk'));
      DeleteFile(ExpandConstant('{commonprograms}\{#LegacyShortcut}.lnk'));
    end;
    StartStage(5);
    repeat
      try
        ApplyShortcuts;
      except
        Stage(5, Tr('Failed', '失败'));
        RecordAction(GetExceptionMessage);
        if WizardSilent then RaiseException(GetExceptionMessage);
        if MsgBox(GetExceptionMessage + #13#10 + ExpandConstant('{log}'), mbError,
          MB_RETRYCANCEL) <> IDRETRY then Break;
      end;
    until ShortcutsApplied;
    if ShortcutsApplied then DoneStage(5);
    StartStage(6);
  end;
  if (Step = ssDone) and WizardSilent then DoneStage(6);
end;

function CheckDestination(const Dir: String): String;
begin
  LoadOptions;
  if DesktopOption.Checked then WizardSelectTasks('desktopicon') else WizardSelectTasks('!desktopicon');
  if MenuOption.Checked then WizardSelectTasks('startmenuicon') else WizardSelectTasks('!startmenuicon');
  StartStage(0);
  if Downgrade and WizardSilent then begin
    Result := Tr('Silent downgrade is disabled.', '不允许静默降级。');
    Exit;
  end;
  DoneStage(0);
  StartStage(1);
  Result := '';
  if (PreviousDirectory <> '') and (CompareText(PreviousDirectory, RemoveBackslashUnlessRoot(Dir)) <> 0) then begin
    if not (IsLegacyDefaultDir(PreviousDirectory) and
       (CompareText(RemoveBackslashUnlessRoot(Dir), FreshDefaultDir) = 0)) then
      Result := Tr('Uninstall before changing the installation folder.', '请先卸载当前版本再更换安装目录。');
  end;
end;

function SecureInstallDir(const Dir: String): Boolean;
var
  Command: String;
  Code: Integer;
begin
  Command := '"' + Dir + '" /setowner *S-1-5-32-544';
  if not Exec(ExpandConstant('{sys}\icacls.exe'), Command, '', SW_HIDE, ewWaitUntilTerminated, Code) or (Code <> 0) then begin
    Result := False;
    Exit;
  end;
  Command := '"' + Dir + '" /inheritance:r /grant:r *S-1-5-18:(OI)(CI)F *S-1-5-32-544:(OI)(CI)F *S-1-5-32-545:(OI)(CI)RX';
  Result := Exec(ExpandConstant('{sys}\icacls.exe'), Command, '', SW_HIDE, ewWaitUntilTerminated, Code) and (Code = 0);
end;

function SetProcessVariable(Name, Value: String): Boolean;
  external 'SetEnvironmentVariableW@kernel32.dll stdcall';

type
  TProcessEntry32W = record
    dwSize: DWORD;
    cntUsage: DWORD;
    th32ProcessID: DWORD;
    th32DefaultHeapID: DWORD;
    th32ModuleID: DWORD;
    cntThreads: DWORD;
    th32ParentProcessID: DWORD;
    pcPriClassBase: Longint;
    dwFlags: DWORD;
    szExeFile: array[0..259] of Char;
  end;

function CreateToolhelpSnapshot(Flags, ProcessId: DWORD): DWORD;
  external 'CreateToolhelp32Snapshot@kernel32.dll stdcall';
function ProcessFirstW(Snapshot: DWORD; var Entry: TProcessEntry32W): Boolean;
  external 'Process32FirstW@kernel32.dll stdcall';
function ProcessNextW(Snapshot: DWORD; var Entry: TProcessEntry32W): Boolean;
  external 'Process32NextW@kernel32.dll stdcall';
function CloseSnap(Handle: DWORD): Boolean;
  external 'CloseHandle@kernel32.dll stdcall';

function ProcessEntryName(const Entry: TProcessEntry32W): String;
var I: Integer;
begin
  Result := '';
  for I := 0 to 259 do begin
    if Entry.szExeFile[I] = #0 then Break;
    Result := Result + Entry.szExeFile[I];
  end;
end;

function HasCandidateProcess: Boolean;
var
  Snap: DWORD;
  Entry: TProcessEntry32W;
  Name: String;
  I: Integer;
  Names: array[0..8] of String;
begin
  { Return True on any uncertainty so the full path-aware cleanup still runs. }
  Result := True;
  Names[0] := '{#WizardExe}';
  Names[1] := 'mihomo.exe';
  Names[2] := 'cfw-bridge.exe';
  Names[3] := 'cfw-system.exe';
  Names[4] := 'clashmodern-service.exe';
  Names[5] := 'MihomoService.exe';
  Names[6] := 'Clash for Windows.exe';
  Names[7] := 'cfw_native.exe';
  Names[8] := 'clashmodern.exe';
  try
    Snap := CreateToolhelpSnapshot(2, 0);
    if (Snap = 0) or (Snap = DWORD(-1)) then Exit;
    try
      Entry.dwSize := SizeOf(Entry);
      if ProcessFirstW(Snap, Entry) then
        repeat
          Name := ProcessEntryName(Entry);
          for I := 0 to GetArrayLength(Names) - 1 do
            if CompareText(Name, Names[I]) = 0 then Exit;
        until not ProcessNextW(Snap, Entry);
    finally
      CloseSnap(Snap);
    end;
  except
    Exit;
  end;
  Result := False;
end;

function PrepareProcesses(const Dir, ExtraDir, ServiceName: String): String;
var
  Image, Prefixes, PsExe, Args, Head: String;
  Code: Integer;
begin
  Result := '';
  PreviousServiceName := ServiceName;
  DoneStage(1);
  { 64-bit PowerShell: 32-bit Get-Process cannot read .Path of 64-bit apps. }
  PsExe := ExpandConstant('{win}\System32\WindowsPowerShell\v1.0\powershell.exe');
  Head := '-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "';
  if RegQueryStringValue(HKLM64, 'SYSTEM\CurrentControlSet\Services\' + ServiceName, 'ImagePath', Image)
     and ((Pos(Lowercase(AddBackslash(Dir)), Lowercase(RemoveQuotes(Image))) = 1) or
       (Pos(Lowercase('"' + AddBackslash(Dir)), Lowercase(Image)) = 1) or
       ((ExtraDir <> '') and (Pos(Lowercase('"' + AddBackslash(ExtraDir)), Lowercase(Image)) = 1)) or
       ((PreviousDirectory <> '') and ((Pos(Lowercase(AddBackslash(PreviousDirectory)), Lowercase(RemoveQuotes(Image))) = 1) or
         (Pos(Lowercase('"' + AddBackslash(PreviousDirectory)), Lowercase(Image)) = 1)))) then begin
    StartStage(2);
    if not ExecWithNativeSysDir(PsExe, Head + 'Stop-Service -Name ''' + ServiceName + ''' -ErrorAction Stop"',
       '', SW_HIDE, ewWaitUntilTerminated, Code) or (Code <> 0) then begin
      Result := Tr('Could not stop the service. Close the client and retry.', '停止服务失败，请退出客户端后重试。');
      Exit;
    end;
    DoneStage(2);
  end else Stage(2, Tr('Skipped', '已跳过'));
  if not FileExists(AddBackslash(Dir) + '{#WizardExe}') and
    not (('{#LegacyExe}' <> '') and (PreviousDirectory <> '') and
      FileExists(AddBackslash(PreviousDirectory) + '{#LegacyExe}')) and
    ((ExtraDir = '') or not DirExists(ExtraDir)) then begin
    Stage(3, Tr('Skipped', '已跳过'));
    Exit;
  end;
  { Most upgrades have no matching process; avoid starting PowerShell just to
    return exit code 3. Any uncertainty in the in-process scan still runs the
    full path-aware check. }
  if not HasCandidateProcess then begin
    Stage(3, Tr('Skipped', '已跳过'));
    Exit;
  end;
  StartStage(3);
  Prefixes := AddBackslash(Dir);
  if ExtraDir <> '' then Prefixes := Prefixes + '|' + AddBackslash(ExtraDir);
  if (PreviousDirectory <> '') and
     (CompareText(PreviousDirectory, RemoveBackslashUnlessRoot(Dir)) <> 0) then
    Prefixes := Prefixes + '|' + AddBackslash(PreviousDirectory);
  { Pass user-selected paths as data, never as PowerShell source. }
  if not SetProcessVariable('CFW_INSTALL_ROOTS', Prefixes) then begin
    Result := SysErrorMessage(DLLGetLastError);
    Exit;
  end;
  Args := Head + '$dirs = $env:CFW_INSTALL_ROOTS.Split(''|''); ' +
    '$names = @(''{#WizardExe}'',''mihomo.exe'',''cfw-bridge.exe'',''cfw-system.exe'',''clashmodern-service.exe'',''MihomoService.exe'',''Clash for Windows.exe'',''cfw_native.exe'',''clashmodern.exe'' | ForEach-Object { [IO.Path]::GetFileNameWithoutExtension($_) }); ' +
    '$targets = @(Get-Process -Name $names -ErrorAction SilentlyContinue | Where-Object { $p=$_.Path; $p -and ' +
    '([IO.Path]::GetFileName($p) -in @(''{#WizardExe}'',''mihomo.exe'',''cfw-bridge.exe'',''cfw-system.exe'',''clashmodern-service.exe'',''MihomoService.exe'',''Clash for Windows.exe'',''cfw_native.exe'',''clashmodern.exe'')) -and ' +
    '($dirs | Where-Object { $p.StartsWith($_,[StringComparison]::OrdinalIgnoreCase) }) }); ' +
    'if (!$targets.Count) { exit 3 }; foreach ($t in $targets) { try { [void]$t.CloseMainWindow() } catch {} }; ' +
    '$end=[DateTime]::UtcNow.AddMilliseconds(1500); foreach ($t in $targets) { try { ' +
    'if (!$t.WaitForExit([Math]::Max(0,[int]($end-[DateTime]::UtcNow).TotalMilliseconds))) { $t.Kill(); if (!$t.WaitForExit(2000)) {exit 1} } ' +
    '} catch { if (!$t.HasExited) {exit 1} } }; exit 0"';
  try
    if not ExecWithNativeSysDir(PsExe, Args, '', SW_HIDE, ewWaitUntilTerminated, Code) or ((Code <> 0) and (Code <> 3)) then
      Result := Tr('Close the application and retry.', '请退出客户端后重试。')
    else if Code = 3 then Stage(3, Tr('Skipped', '已跳过'))
    else DoneStage(3);
  finally
    SetProcessVariable('CFW_INSTALL_ROOTS', '');
  end;
end;

function PrepareProduct: String; forward;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var LastPage: TNewNotebookPage; I: Integer;
begin
  LastPage := WizardForm.InnerNotebook.ActivePage;
  for I := 0 to 6 do States[I].Caption := Tr('Pending', '等待中');
  try
    if not WizardSilent then begin
      WizardForm.InnerNotebook.ActivePage := WizardForm.InstallingPage;
      WizardForm.ProgressGauge.Style := npbstMarquee;
      WizardForm.Refresh;
    end;
    Result := PrepareProduct;
    if Result <> '' then begin
      Stage(CurrentStage, Tr('Failed', '失败'));
      RecordAction(Result);
      Result := StageNames[CurrentStage] + ': ' + Result + #13#10 + ExpandConstant('{log}');
    end;
  finally
    if not WizardSilent then begin
      WizardForm.ProgressGauge.Style := npbstNormal;
      WizardForm.InnerNotebook.ActivePage := LastPage;
    end;
  end;
end;

procedure UpgradeServiceAccount(const SvcName: String);
var
  SvcKey, ObjName, ScExe: String;
  HasPrivs, WasRunning, ConfigOk, SidOk: Boolean;
  Code: Integer;
begin
  SvcKey := 'SYSTEM\CurrentControlSet\Services\' + SvcName;
  if not RegKeyExists(HKLM64, SvcKey) then Exit;
  ObjName := '';
  RegQueryStringValue(HKLM64, SvcKey, 'ObjectName', ObjName);
  HasPrivs := RegValueExists(HKLM64, SvcKey, 'RequiredPrivileges');
  if (CompareText(ObjName, 'LocalSystem') <> 0) or HasPrivs then begin
    ScExe := ExpandConstant('{sys}\sc.exe');
    { sc stop returns 0 when the service was running and a stop was accepted (1062 if already stopped). }
    WasRunning := Exec(ScExe, 'stop ' + SvcName, '', SW_HIDE, ewWaitUntilTerminated, Code) and (Code = 0);
    try
      ConfigOk := Exec(ScExe, 'config ' + SvcName + ' obj= LocalSystem', '', SW_HIDE, ewWaitUntilTerminated, Code) and (Code = 0);
      if not ConfigOk then begin
        Log('UpgradeServiceAccount: sc config failed for ' + SvcName + ' (' + IntToStr(Code) + ')');
        Exit;
      end;
      SidOk := Exec(ScExe, 'sidtype ' + SvcName + ' none', '', SW_HIDE, ewWaitUntilTerminated, Code) and (Code = 0);
      if not SidOk then
        Log('UpgradeServiceAccount: sc sidtype failed for ' + SvcName + ' (' + IntToStr(Code) + ')');
      if HasPrivs and SidOk then
        RegDeleteValue(HKLM64, SvcKey, 'RequiredPrivileges');
    finally
      if WasRunning then begin
        if not Exec(ScExe, 'start ' + SvcName, '', SW_HIDE, ewWaitUntilTerminated, Code) or (Code <> 0) then
          Log('UpgradeServiceAccount: sc start failed for ' + SvcName + ' (' + IntToStr(Code) + ')');
      end;
    end;
  end;
end;

#include "wizard-cleanup.iss"
