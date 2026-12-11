; Windows installer for Postix (built by .github/workflows/windows.yml)
#define AppVersion GetEnv("POSTIX_VERSION")

[Setup]
AppId={{13C8B95E-05D9-48C5-ACA5-F9B0309CC398}
AppName=Postix
AppVersion={#AppVersion}
AppPublisher=Bryal52
DefaultDirName={autopf}\Postix
DefaultGroupName=Postix
DisableProgramGroupPage=yes
OutputDir=..\..\dist
OutputBaseFilename=Postix-{#AppVersion}-Setup
SetupIconFile=..\Postix.Windows\Assets\postix.ico
UninstallDisplayIcon={app}\Postix.exe
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequiredOverridesAllowed=dialog

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; Flags: unchecked

[Files]
Source: "..\..\dist\win\Postix.exe"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{group}\Postix"; Filename: "{app}\Postix.exe"
Name: "{autodesktop}\Postix"; Filename: "{app}\Postix.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\Postix.exe"; Description: "Launch Postix"; Flags: nowait postinstall skipifsilent
