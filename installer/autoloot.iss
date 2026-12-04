; Build with tools/build_installer.py. End users need only the resulting EXE.
#ifndef PayloadDir
  #error PayloadDir must point to a qualified standalone payload
#endif
#ifndef OutputDir
  #define OutputDir "..\dist"
#endif
#ifndef AppVersion
  #error AppVersion must be provided by tools/build_installer.py
#endif
#ifdef Audit
  #define AppIdentity "BetterAutoLoot-Isolated-Audit"
  #define AppTitle "Better AutoLoot Audit"
  #define OutputName "BetterAutoLoot-Audit-Setup"
#else
  #define AppIdentity "BetterAutoLoot-DLTB"
  #define AppTitle "Better AutoLoot"
  #define OutputName "BetterAutoLoot-Setup-" + AppVersion
#endif

[Setup]
AppId={#AppIdentity}
AppName={#AppTitle}
AppVersion={#AppVersion}
AppPublisher=Rhadamanthe1
AppPublisherURL=https://github.com/Rhadamanthe0/dying-light-the-beast-autoloot
DefaultDirName={localappdata}\Programs\{#AppTitle}
DefaultGroupName={#AppTitle}
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
DisableProgramGroupPage=yes
DisableDirPage=no
WizardStyle=modern
Compression=lzma2
SolidCompression=yes
OutputDir={#OutputDir}
OutputBaseFilename={#OutputName}
UninstallDisplayName={#AppTitle}
UninstallDisplayIcon={app}\tools\tray-idle.ico
SetupIconFile={#PayloadDir}\tools\tray-idle.ico
CloseApplications=no
RestartApplications=no
SetupLogging=yes

[Files]
Source: "{#PayloadDir}\tools\manage.ps1"; Flags: dontcopy
Source: "{#PayloadDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\Better AutoLoot"; Filename: "{app}\runtime\pythonw.exe"; Parameters: """{app}\tools\control.py"" Start"; WorkingDir: "{app}"; IconFilename: "{app}\tools\tray-idle.ico"; Check: ActivationEnabled

[InstallDelete]
; Clean replacement: no file from an earlier version survives an update.
; The watcher is stopped in PrepareToInstall before this runs; user pause markers in evidence\autoloot5m are kept.
Type: filesandordirs; Name: "{app}\tools"
Type: filesandordirs; Name: "{app}\runtime"
; --- Obsolete files from earlier versions (same block in [UninstallDelete]; tests/test_package.py keeps them equal).
; Built from releases v1.1.0 to v1.4.1. Add a line here whenever a release stops shipping or creating a file.
; Start menu shortcuts of 1.1.0-1.4.0, replaced by the single "Better AutoLoot" launcher and the tray icon.
Type: files; Name: "{group}\Pause AutoLoot.lnk"
Type: files; Name: "{group}\Resume AutoLoot.lnk"
Type: files; Name: "{group}\AutoLoot Status.lnk"
Type: files; Name: "{group}\Uninstall Better AutoLoot.lnk"
; VBS launchers of the source-folder install (removed from the project in 1.4.2).
Type: files; Name: "{app}\Install-AutoLoot.vbs"
Type: files; Name: "{app}\Pause-AutoLoot.vbs"
Type: files; Name: "{app}\Resume-AutoLoot.vbs"
Type: files; Name: "{app}\Uninstall-AutoLoot.vbs"
; Local qualification proofs and fixture logs written by 1.4.0 and earlier setups.
Type: files; Name: "{app}\evidence\autoloot-runtime-dummy*.json"
Type: files; Name: "{app}\evidence\Fixture-*.log"
; --- End of obsolete files.

[UninstallDelete]
; --- Obsolete files from earlier versions (same block in [InstallDelete]; tests/test_package.py keeps them equal).
; Built from releases v1.1.0 to v1.4.1. Add a line here whenever a release stops shipping or creating a file.
; Start menu shortcuts of 1.1.0-1.4.0, replaced by the single "Better AutoLoot" launcher and the tray icon.
Type: files; Name: "{group}\Pause AutoLoot.lnk"
Type: files; Name: "{group}\Resume AutoLoot.lnk"
Type: files; Name: "{group}\AutoLoot Status.lnk"
Type: files; Name: "{group}\Uninstall Better AutoLoot.lnk"
; VBS launchers of the source-folder install (removed from the project in 1.4.2).
Type: files; Name: "{app}\Install-AutoLoot.vbs"
Type: files; Name: "{app}\Pause-AutoLoot.vbs"
Type: files; Name: "{app}\Resume-AutoLoot.vbs"
Type: files; Name: "{app}\Uninstall-AutoLoot.vbs"
; Local qualification proofs and fixture logs written by 1.4.0 and earlier setups.
Type: files; Name: "{app}\evidence\autoloot-runtime-dummy*.json"
Type: files; Name: "{app}\evidence\Fixture-*.log"
; --- End of obsolete files.
; Everything the mod writes at run time: logs, downloaded updates, markers, settings.
Type: filesandordirs; Name: "{app}\evidence"
Type: filesandordirs; Name: "{app}\runtime"
Type: filesandordirs; Name: "{app}\tools"
Type: files; Name: "{app}\autoloot.local.json"
Type: files; Name: "{app}\.autoloot-owned"
Type: files; Name: "{app}\.autoloot-disabled"
Type: dirifempty; Name: "{group}"
Type: dirifempty; Name: "{app}"

[Code]
var
  NoAutoStart: Boolean;
  StatePath: String;

function ActivationEnabled: Boolean;
begin
  Result := not NoAutoStart;
end;

function PowerShellPath: String;
begin
  Result := ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe');
end;

function RunLifecycle(ScriptPath, Action, Extra: String): Boolean;
var
  ExitCode: Integer;
  Arguments: String;
begin
  Arguments := '-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' +
    ScriptPath + '" -Action ' + Action + ' -Root "' + ExpandConstant('{app}') + '"' + Extra;
  if NoAutoStart then Arguments := Arguments + ' -NoAutoStart';
  Result := Exec(PowerShellPath, Arguments, ExpandConstant('{tmp}'), SW_HIDE,
    ewWaitUntilTerminated, ExitCode);
  if Result then Result := ExitCode = 0;
end;

function InitializeSetup: Boolean;
var
  I: Integer;
begin
  NoAutoStart := False;
  for I := 1 to ParamCount do
    if CompareText(ParamStr(I), '/NOAUTOSTART') = 0 then NoAutoStart := True;
#ifdef Audit
  NoAutoStart := True;
#endif
  Result := True;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Entry: TFindRec;
  Owned: AnsiString;
begin
  Result := '';
  if DirExists(ExpandConstant('{app}')) then begin
    if FileExists(ExpandConstant('{app}\.autoloot-owned')) then begin
      if not LoadStringFromFile(ExpandConstant('{app}\.autoloot-owned'), Owned) or
        (Owned <> 'BetterAutoLoot-DLTB-v1') then begin
        Result := 'This folder is not a recognized Better AutoLoot installation.';
        exit;
      end;
      if FileExists(ExpandConstant('{app}\.autoloot-disabled')) then NoAutoStart := True;
    end else if FindFirst(ExpandConstant('{app}\*'), Entry) then begin
      try
        repeat
          if (Entry.Name <> '.') and (Entry.Name <> '..') then begin
            Result := 'Choose an empty, dedicated folder for Better AutoLoot.';
            exit;
          end;
        until not FindNext(Entry);
      finally
        FindClose(Entry);
      end;
    end;
  end;
  if not ForceDirectories(ExpandConstant('{app}')) or
    not SaveStringToFile(ExpandConstant('{app}\.autoloot-owned'), 'BetterAutoLoot-DLTB-v1', False) then begin
    Result := 'The installation folder could not be created.';
    exit;
  end;
  if NoAutoStart then
    if not SaveStringToFile(ExpandConstant('{app}\.autoloot-disabled'), 'manual activation', False) then begin
      Result := 'The installation mode could not be saved.';
      exit;
    end;
  ExtractTemporaryFile('manage.ps1');
  StatePath := ExpandConstant('{tmp}\autoloot-update.json');
  if not RunLifecycle(ExpandConstant('{tmp}\manage.ps1'), 'Prepare',
    ' -StatePath "' + StatePath + '"') then
    Result := 'AutoLoot could not stop safely. See the Prepare-AutoLoot.log in the installation folder.';
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssPostInstall then begin
    WizardForm.StatusLabel.Caption := 'Checking installed files...';
    if not RunLifecycle(ExpandConstant('{app}\tools\manage.ps1'), 'Configure',
      ' -StatePath "' + StatePath + '"') then
      RaiseException('AutoLoot setup failed. See evidence\Configure-AutoLoot.log in the installation folder.');
  end;
end;

function InitializeUninstall: Boolean;
var
  Owned: AnsiString;
begin
  NoAutoStart := FileExists(ExpandConstant('{app}\.autoloot-disabled'));
  Result := LoadStringFromFile(ExpandConstant('{app}\.autoloot-owned'), Owned);
  if Result then Result := Owned = 'BetterAutoLoot-DLTB-v1';
  if not Result then
    SuppressibleMsgBox('This folder is not a recognized Better AutoLoot installation.', mbError, MB_OK, IDOK);
end;

// Windows remembers each notification-area icon under NotifyIconSettings, keyed by an
// opaque number, with the path of the program that showed it. Remove ours.
procedure DeleteTrayIconSettings;
var
  Names: TArrayOfString;
  I: Integer;
  Prefix, Executable: String;
begin
  Prefix := AddBackslash(ExpandConstant('{app}'));
  if not RegGetSubkeyNames(HKEY_CURRENT_USER, 'Control Panel\NotifyIconSettings', Names) then exit;
  for I := 0 to GetArrayLength(Names) - 1 do
    if RegQueryStringValue(HKEY_CURRENT_USER, 'Control Panel\NotifyIconSettings\' + Names[I],
      'ExecutablePath', Executable) then
      if CompareText(Copy(Executable, 1, Length(Prefix)), Prefix) = 0 then
        RegDeleteKeyIncludingSubkeys(HKEY_CURRENT_USER, 'Control Panel\NotifyIconSettings\' + Names[I]);
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usUninstall then begin
    if not RunLifecycle(ExpandConstant('{app}\tools\manage.ps1'), 'Uninstall', '') then
      RaiseException('AutoLoot could not stop safely. Wait and retry uninstalling. No running process was forced to close.');
  end;
  if CurUninstallStep = usPostUninstall then begin
    // Windows records our startup shortcut on its own: the "new startup app" notification
    // and the user's on/off choice in Task Manager. Remove both traces with the shortcut.
    RegDeleteValue(HKEY_CURRENT_USER, 'Software\Microsoft\Windows\CurrentVersion\RunNotification',
      'StartupTNotiBetter AutoLoot.lnk');
    RegDeleteValue(HKEY_CURRENT_USER, 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder',
      'Better AutoLoot.lnk');
    DeleteTrayIconSettings;
  end;
end;
