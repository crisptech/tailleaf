; Makes the Windows installer. Run tool/release.ps1, which builds everything first.
;
; It installs for the current user, so Windows asks for no administrator. The
; notes folder is never touched, also not when Tailleaf is removed.

#ifndef Version
  #error Give the version: ISCC /DVersion=0.1.0 windows\installer.iss
#endif

[Setup]
AppId={{6D1B2F0E-7C1C-4E0B-9C53-7F0D7A1E4A21}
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
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion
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
