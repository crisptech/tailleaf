; Makes the Windows installer. Run tool/release.ps1, which builds everything first.
;
; It installs for the current user, so Windows asks for no administrator. The
; notes folder is never touched, also not when Tailleaf is removed.

#ifndef Version
  #error Give the version: ISCC /DVersion=0.1.0 windows\installer.iss
#endif

[Setup]
#ifndef FilesOnly
AppId={{6D1B2F0E-7C1C-4E0B-9C53-7F0D7A1E4A21}
#else
AppId=Tailleaf-files-only
UsePreviousAppDir=no
#endif
AppName=Tailleaf
AppVersion={#Version}
AppVerName=Tailleaf {#Version}
AppPublisher=Crisp Tech
VersionInfoVersion={#Version}
DefaultDirName={localappdata}\Programs\Tailleaf
DefaultGroupName=Tailleaf
DisableProgramGroupPage=yes
DisableDirPage=auto
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
LicenseFile=..\LICENSE
SetupIconFile=runner\resources\app_icon.ico
UninstallDisplayIcon={app}\tailleaf.exe
WizardStyle=modern
Compression=lzma2/max
SolidCompression=yes
CloseApplications=yes
OutputDir=..\dist
#ifndef FilesOnly
OutputBaseFilename=Tailleaf-{#Version}-setup
#else
; To check the contents: puts the files in a folder and leaves no other trace.
Uninstallable=no
CreateUninstallRegKey=no
OutputBaseFilename=Tailleaf-files-only
#endif

[Tasks]
Name: desktopicon; Description: "Put a shortcut on the desktop"; Flags: unchecked

[Files]
; First what a running app holds on to. If that cannot be replaced, the installer
; stops before it has changed anything.
Source: "..\build\windows\x64\runner\Release\flutter_windows.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\build\windows\x64\runner\Release\tailleaf.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\build\windows\x64\runner\Release\*"; Excludes: "\flutter_windows.dll,\tailleaf.exe"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion
Source: "..\build\runtime\*.dll"; DestDir: "{app}"; Flags: ignoreversion

#ifndef FilesOnly
[Icons]
Name: "{autoprograms}\Tailleaf"; Filename: "{app}\tailleaf.exe"
Name: "{autodesktop}\Tailleaf"; Filename: "{app}\tailleaf.exe"; Tasks: desktopicon

[Registry]
Root: HKCU; Subkey: "Software\Crisp Tech\Tailleaf"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Crisp Tech"; Flags: uninsdeletekeyifempty

[Run]
Filename: "{app}\tailleaf.exe"; Description: "Open Tailleaf"; Flags: nowait postinstall skipifsilent
#endif

[Code]
{ The app updates itself with /SILENT /UPDATE=1 /PID=its process. Then this waits
  until the app has closed, and opens the app again at the end, whatever happened.
  /OPEN=hide opens it without its window, /OPEN=stayClosed not at all. }
function OpenProcess(Access: DWORD; Inherit: BOOL; Id: DWORD): THandle;
  external 'OpenProcess@kernel32.dll stdcall';
function WaitForSingleObject(Handle: THandle; Milliseconds: DWORD): DWORD;
  external 'WaitForSingleObject@kernel32.dll stdcall';
function CloseHandle(Handle: THandle): BOOL;
  external 'CloseHandle@kernel32.dll stdcall';

function IsUpdate: Boolean;
begin
  Result := ExpandConstant('{param:UPDATE|0}') = '1';
end;

function InitializeSetup: Boolean;
var
  Id: Integer;
  App: THandle;
begin
  Result := True;
  Id := StrToIntDef(ExpandConstant('{param:PID|0}'), 0);
  if not IsUpdate or (Id = 0) then
    Exit;
  App := OpenProcess($00100000, False, Id);
  if App <> 0 then begin
    WaitForSingleObject(App, 20000);
    CloseHandle(App);
  end;
end;

procedure DeinitializeSetup;
var
  Code: Integer;
  App, Open, How: String;
begin
  Open := ExpandConstant('{param:OPEN|show}');
  if not IsUpdate or (Open = 'stayClosed') then
    Exit;
  if Open = 'hide' then
    How := '--hidden';
  App := AddBackslash(ExpandConstant('{param:DIR|}')) + 'tailleaf.exe';
  if FileExists(App) then
    Exec(App, How, ExtractFileDir(App), SW_SHOWNORMAL, ewNoWait, Code);
end;
