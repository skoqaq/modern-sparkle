var
  DesktopOption, MenuOption, LaunchOption: TNewCheckBox;
  PreviousDirectory: String;
  OptionsLoaded, ShortcutsApplied: Boolean;

function DesktopLink: String;
begin
  Result := ExpandConstant('{autodesktop}\{#WizardTitle}.lnk');
end;

function MenuLink: String;
begin
  Result := ExpandConstant('{group}\{#WizardTitle}.lnk');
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

function FinishOption(const Caption: String): TNewCheckBox;
begin
  Result := TNewCheckBox.Create(WizardForm);
  Result.Parent := WizardForm.FinishedPage;
  Result.Caption := Caption;
  Result.Left := WizardForm.FinishedLabel.Left;
  Result.Width := WizardForm.FinishedLabel.Width;
  Result.Height := ScaleY(20);
end;

procedure InitializeWizard;
begin
  RegQueryStringValue(HKLM64,
    'Software\Microsoft\Windows\CurrentVersion\Uninstall\{#WizardId}_is1',
    'InstallLocation', PreviousDirectory);
  DesktopOption := FinishOption(CustomMessage('CFWDesktop'));
  MenuOption := FinishOption(CustomMessage('CFWStartMenu'));
  LaunchOption := FinishOption(CustomMessage('CFWLaunch'));
end;

function ShouldSkipPage(PageID: Integer): Boolean;
begin
  Result := (PageID = wpSelectProgramGroup) or (PageID = wpSelectTasks);
end;

procedure LoadFinishOptions;
var
  Top, Step: Integer;
begin
  if OptionsLoaded then Exit;
  DesktopOption.Checked := WizardIsTaskSelected('desktopicon');
  MenuOption.Checked := WizardIsTaskSelected('startmenuicon');
  if (PreviousDirectory <> '') and not HasArgument('/TASKS') and
     not HasArgument('/MERGETASKS') and not HasArgument('/LOADINF') then begin
    DesktopOption.Checked := LinkTargets(DesktopLink, PreviousDirectory);
    MenuOption.Checked := LinkTargets(MenuLink, PreviousDirectory);
  end;
  if HasArgument('/NOICONS') then MenuOption.Checked := False;
  LaunchOption.Checked := False;
  Step := DesktopOption.Height + ScaleY(4);
  Top := WizardForm.FinishedLabel.Top + WizardForm.FinishedLabel.Height + ScaleY(12);
  if Top + 3 * Step > WizardForm.FinishedPage.ClientHeight then
    Top := WizardForm.FinishedPage.ClientHeight - 3 * Step;
  DesktopOption.Top := Top;
  MenuOption.Top := Top + Step;
  LaunchOption.Top := Top + 2 * Step;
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
  LoadFinishOptions;
  SetShortcut(DesktopLink, DesktopOption.Checked);
  SetShortcut(MenuLink, MenuOption.Checked);
  ShortcutsApplied := True;
end;

procedure CurPageChanged(CurPageID: Integer);
begin
  if CurPageID = wpSelectDir then
    WizardForm.NextButton.Caption := SetupMessage(msgButtonInstall);
  if CurPageID = wpFinished then LoadFinishOptions;
end;

function NextButtonClick(CurPageID: Integer): Boolean;
begin
  Result := True;
  if (CurPageID = wpFinished) and not WizardSilent then begin
    try
      ApplyShortcuts;
    except
      MsgBox(GetExceptionMessage, mbError, MB_OK);
      Result := False;
    end;
  end;
end;

procedure FinishInstallation;
var Code: Integer;
begin
  ApplyShortcuts;
  if not WizardSilent and LaunchOption.Checked then
    if not ExecAsOriginalUser(ExpandConstant('{app}\{#WizardExe}'), '',
      ExpandConstant('{app}'), SW_SHOWNORMAL, ewNoWait, Code) then
      MsgBox(SysErrorMessage(Code), mbError, MB_OK);
end;

procedure RemoveShortcuts;
begin
  if OwnDesktopLink then DeleteFile(DesktopLink);
  if OwnMenuLink then begin
    DeleteFile(MenuLink);
    RemoveDir(ExtractFileDir(MenuLink));
  end;
end;

procedure CloseInstallDirProcesses(const Dir, ServiceName: String);
var
  Normalized, EscDir, PsExe, Args: String;
  Code: Integer;
begin
  if Dir = '' then Exit;
  Normalized := AddBackslash(RemoveBackslashUnlessRoot(Dir));
  { Stop product service first if it points inside this install directory. }
  if ServiceName <> '' then begin
    PsExe := ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe');
    EscDir := Normalized;
    StringChangeEx(EscDir, '''', '''''', True);
    Args := '-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "' +
      '$svc = Get-CimInstance Win32_Service -Filter \"Name=''' + ServiceName + '''\" -ErrorAction SilentlyContinue; ' +
      'if ($svc -and $svc.PathName -and $svc.PathName.IndexOf(''' + EscDir + ''', [StringComparison]::OrdinalIgnoreCase) -ge 0 -and $svc.State -eq ''Running'') { ' +
      'Stop-Service -Name ''' + ServiceName + ''' -Force -ErrorAction SilentlyContinue }"';
    Exec(PsExe, Args, '', SW_HIDE, ewWaitUntilTerminated, Code);
  end;
  { Close gracefully where possible, then terminate any remaining processes running from this install dir (e.g. tray-hidden app or mihomo core). }
  PsExe := ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe');
  EscDir := Normalized;
  StringChangeEx(EscDir, '''', '''''', True);
  Args := '-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "' +
    '$prefix = ''' + EscDir + '''; ' +
    '$self = [Diagnostics.Process]::GetCurrentProcess().Id; ' +
    '$targets = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessId -ne $self -and $_.ExecutablePath -and $_.ExecutablePath.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) }); ' +
    'foreach ($t in $targets) { try { $p = Get-Process -Id $t.ProcessId -ErrorAction SilentlyContinue; if ($p -and $p.MainWindowHandle -ne 0) { [void]$p.CloseMainWindow() } } catch {} }; ' +
    'if ($targets.Count -gt 0) { Start-Sleep -Milliseconds 1500 }; ' +
    '$left = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessId -ne $self -and $_.ExecutablePath -and $_.ExecutablePath.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) }); ' +
    'foreach ($t in $left) { Stop-Process -Id $t.ProcessId -Force -ErrorAction SilentlyContinue }; ' +
    'if ($left.Count -gt 0) { Start-Sleep -Milliseconds 500 }"';
  Exec(PsExe, Args, '', SW_HIDE, ewWaitUntilTerminated, Code);
end;
