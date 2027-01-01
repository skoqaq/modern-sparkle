var
  UserRoot: String;
  PurgeAll, ClearSettings, ClearProfiles, ClearCaches: Boolean;

function PathHasReparsePoint(const Path: String): Boolean;
var
  Cur, Parent: String;
  Entry: TFindRec;
begin
  Result := False;
  Cur := RemoveBackslashUnlessRoot(Path);
  while Cur <> '' do begin
    if not FindFirst(Cur, Entry) then begin
      Result := True;
      Exit;
    end;
    FindClose(Entry);
    if (Entry.Attributes and $400) <> 0 then begin
      Result := True;
      Exit;
    end;
    Parent := ExtractFileDir(Cur);
    if (Parent = '') or (CompareText(Parent, Cur) = 0) then Break;
    Cur := Parent;
  end;
end;

function InitializeUninstall: Boolean;
var
  Form: TSetupForm;
  Settings, Profiles, Caches: TNewCheckBox;
  Next, Cancel: TNewButton;
  Folder: TNewEdit;
  Entry: TFindRec;
  ProfileRoot: String;
begin
  Result := True;
  UserRoot := GetEnv('APPDATA');
  ProfileRoot := GetEnv('USERPROFILE');
  if (UserRoot = '') or (ProfileRoot = '') then Exit;
  if Pos('..', UserRoot) > 0 then Exit;
  UserRoot := AddBackslash(UserRoot) + '{#DataFolder}';
  if CompareText(
    Copy(AddBackslash(UserRoot), 1, Length(AddBackslash(ProfileRoot))),
    AddBackslash(ProfileRoot)) <> 0 then Exit;
  { Never enumerate children of a redirected application home. }
  if not FindFirst(UserRoot, Entry) then Exit;
  FindClose(Entry);
  if PathHasReparsePoint(UserRoot) then Exit;
  PurgeAll := HasArgument('/PURGEUSERDATA');
  if PurgeAll or UninstallSilent then Exit;
  { The engine presents its own final confirmation after this options page.
    No service, file or shortcut changes until usUninstall. }
  Form := CreateCustomForm(454, 296, True, True);
  try
    Form.Caption := Tr('Uninstall ', '卸载 ') + '{#WizardTitle}';
    TextBlock(Form, Tr('Remove the application, shortcuts and associated service.',
      '将移除应用程序、快捷方式及关联的系统服务。'), ScaleY(12), ScaleY(36)).SetBounds(
        ScaleX(12), ScaleY(12), Form.ClientWidth - ScaleX(24), ScaleY(36));
    TextBlock(Form, Tr('Optional cleanup:', '可选清理：'), ScaleY(42), ScaleY(20)).Left := ScaleX(12);
    Folder := TNewEdit.Create(Form);
    Folder.Parent := Form;
    Folder.ReadOnly := True;
    Folder.Text := UserRoot;
    Folder.SetBounds(ScaleX(12), ScaleY(62), Form.ClientWidth - ScaleX(24), ScaleY(22));
    Settings := Choice(Form, Tr('Delete application settings', '删除应用设置'));
    Profiles := Choice(Form, Tr('Delete local profiles', '删除本地订阅配置'));
    Caches := Choice(Form, Tr('Delete logs and caches', '删除日志与缓存'));
    Settings.SetBounds(ScaleX(12), ScaleY(96), Form.ClientWidth - ScaleX(24), ScaleY(22));
    Profiles.SetBounds(Settings.Left, ScaleY(124), Settings.Width, Settings.Height);
    Caches.SetBounds(Settings.Left, ScaleY(152), Settings.Width, Settings.Height);
#ifdef Edition
    Profiles.Enabled := False;
#endif
    TextBlock(Form, Tr('Shared subscription folders are always kept.',
      '始终保留外部关联的订阅目录。'), ScaleY(190), ScaleY(40)).Left := Settings.Left;
    Cancel := Button(Form, Tr('Cancel', '取消'), nil);
    Cancel.SetBounds(ScaleX(238), ScaleY(249), ScaleX(92), ScaleY(27));
    Cancel.ModalResult := mrCancel;
    Cancel.Cancel := True;
    Next := Button(Form, Tr('Continue', '继续'), nil);
    Next.SetBounds(ScaleX(340), Cancel.Top, ScaleX(98), Cancel.Height);
    Next.ModalResult := mrOk;
    Form.ActiveControl := Cancel;
    Result := Form.ShowModal = mrOk;
    ClearSettings := Settings.Checked;
    ClearProfiles := Profiles.Checked;
    ClearCaches := Caches.Checked;
  finally
    Form.Free;
  end;
end;

procedure CleanSelectedData;
var
  Entry: TFindRec;
  OK: Boolean;
  Root: String;
#if Brand == "Native"
  Code: Integer;
#endif
begin
  if not (PurgeAll or ClearSettings or ClearProfiles or ClearCaches) then Exit;
  if not FindFirst(UserRoot, Entry) then Exit;
  FindClose(Entry);
  if PathHasReparsePoint(UserRoot) then Exit;
  Root := AddBackslash(UserRoot);
  OK := True;
  if PurgeAll then begin
#if Brand == "Native"
    { Run as the original user so a tampered bridge binary cannot execute with elevated rights. }
    OK := ExecAsOriginalUser(ExpandConstant('{app}\native\cfw-bridge.exe'), '--remove-user-data "' + UserRoot + '"',
      '', SW_HIDE, ewWaitUntilTerminated, Code) and (Code = 0);
#else
    OK := DelTree(UserRoot, True, True, True);
#endif
  end else begin
    if ClearSettings then begin
#ifdef Edition
      if DirExists(Root + 'Local Storage') then OK := DelTree(Root + 'Local Storage', True, True, True) and OK;
      if FileExists(Root + 'Preferences') then OK := DeleteFile(Root + 'Preferences') and OK;
#else
      if FileExists(Root + 'settings.yaml') then OK := DeleteFile(Root + 'settings.yaml') and OK;
#endif
    end;
    { Inno DelTree removes directory links without descending into them. }
    if ClearProfiles and DirExists(Root + 'profiles') then OK := DelTree(Root + 'profiles', True, True, True) and OK;
    if ClearCaches then begin
      if DirExists(Root + 'logs') then OK := DelTree(Root + 'logs', True, True, True) and OK;
      if DirExists(Root + 'Cache') then OK := DelTree(Root + 'Cache', True, True, True) and OK;
      if DirExists(Root + 'Code Cache') then OK := DelTree(Root + 'Code Cache', True, True, True) and OK;
      if DirExists(Root + 'GPUCache') then OK := DelTree(Root + 'GPUCache', True, True, True) and OK;
      if FileExists(Root + 'cache.db') then OK := DeleteFile(Root + 'cache.db') and OK;
    end;
  end;
  if not OK then SuppressibleMsgBox(Tr('Some data could not be removed. Check ', '部分数据清理失败，请检查：') +
    UserRoot, mbError, MB_OK, IDOK);
end;
