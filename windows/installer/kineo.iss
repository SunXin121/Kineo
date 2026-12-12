; Kineo Windows x64 Inno Setup Installer Script
;
; Build locally after `flutter build windows --release`:
;   iscc windows\installer\kineo.iss
;
; Build in CI with explicit overrides:
;   iscc /DAppVersion=1.0.21 /DNumericVersion=1.0.21.0 /DOutputBaseFilename=Kineo-v1.0.21-windows-x64-setup windows\installer\kineo.iss

#ifndef AppName
  #define AppName "Kineo"
#endif

#ifndef AppVersion
  #define AppVersion "1.0.21"
#endif

#ifndef NumericVersion
  #define NumericVersion "1.0.21.0"
#endif

#ifndef AppPublisher
  #define AppPublisher "Kineo Contributors"
#endif

#ifndef AppURL
  #define AppURL "https://github.com/SunXin121/Kineo"
#endif

#ifndef AppExeName
  #define AppExeName "Kineo.exe"
#endif

#ifndef SourceDir
  #define SourceDir "..\..\build\windows\x64\runner\Release"
#endif

#ifndef OutputDir
  #define OutputDir "..\..\dist"
#endif

#ifndef OutputBaseFilename
  #define OutputBaseFilename "Kineo-v" + AppVersion + "-windows-x64-setup"
#endif

[Setup]
; Fixed GUID so upgrades cleanly replace previous installations without duplicate entries.
AppId={{B70149C3-FD60-49CD-A6B6-1A7568A84873}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher={#AppPublisher}
AppPublisherURL={#AppURL}
AppSupportURL={#AppURL}/issues
AppUpdatesURL={#AppURL}/releases
VersionInfoVersion={#NumericVersion}
VersionInfoProductVersion={#NumericVersion}
VersionInfoProductName={#AppName}
VersionInfoProductTextVersion={#AppVersion}
VersionInfoDescription={#AppName} Setup
DefaultDirName={autopf}\{#AppName}
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
DisableWelcomePage=no
; Default to non-admin per-user install, with dialog/CLI override for all-users install.
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir={#OutputDir}
OutputBaseFilename={#OutputBaseFilename}
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#AppExeName}
UninstallDisplayName={#AppName}
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes
RestartApplications=no
ChangesAssociations=no

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "{#SourceDir}\{#AppExeName}"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#SourceDir}\*"; DestDir: "{app}"; Excludes: "{#AppExeName}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExeName}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#AppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(AppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent
