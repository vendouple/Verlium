; Inno Setup script for the Verlium Windows app. CI builds it with:
;   iscc /DAppVersion=1.0.0 /DAppBuild=42 /DSourceDir=..\build\windows\x64\runner\Release installer.iss
; Installs per user (no admin prompt), so the in-app updater can run it silently:
;   verlium-windows-setup.exe /SILENT /SUPPRESSMSGBOXES /CLOSEAPPLICATIONS
#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#ifndef AppBuild
  #define AppBuild "0"
#endif
#ifndef SourceDir
  #define SourceDir "..\build\windows\x64\runner\Release"
#endif

[Setup]
AppId={{6F1C2B7E-4D52-4C1A-9E0B-7A3D5C8B2F10}
AppName=Verlium
AppVersion={#AppVersion}+{#AppBuild}
AppVerName=Verlium {#AppVersion} (build {#AppBuild})
AppPublisher=Verlium
AppPublisherURL=https://github.com/vendouple/Verlium
DefaultDirName={localappdata}\Programs\Verlium
DefaultGroupName=Verlium
DisableProgramGroupPage=yes
DisableDirPage=yes
PrivilegesRequired=lowest
OutputDir=..\build\installer
OutputBaseFilename=verlium-windows-setup
Compression=lzma2/max
SolidCompression=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
UninstallDisplayIcon={app}\verlium.exe
CloseApplications=force
RestartApplications=no
WizardStyle=modern

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; GroupDescription: "Shortcuts:"

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\Verlium"; Filename: "{app}\verlium.exe"
Name: "{autodesktop}\Verlium"; Filename: "{app}\verlium.exe"; Tasks: desktopicon

[Run]
; Also runs after a silent in-app update, so the app reopens on the new version.
Filename: "{app}\verlium.exe"; Description: "Open Verlium"; Flags: nowait postinstall
