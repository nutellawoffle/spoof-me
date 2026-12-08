; Windows installer for SpoofMe (built by GitHub Actions with Inno Setup)
#ifndef MyAppVersion
  #define MyAppVersion "1.0.0"
#endif

[Setup]
AppId={{6B3D2C1E-8F4A-4E5B-9C7D-5A1B2C3D4E5F}
AppName=SpoofMe
AppVersion={#MyAppVersion}
AppPublisher=Adi
DefaultDirName={autopf}\SpoofMe
DefaultGroupName=SpoofMe
DisableProgramGroupPage=yes
OutputDir=dist
OutputBaseFilename=SpoofMe-Windows-Setup
SetupIconFile=assets\icon.ico
UninstallDisplayIcon={app}\SpoofMe.exe
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; GroupDescription: "Shortcuts:"

[Files]
Source: "dist\SpoofMe\*"; DestDir: "{app}"; Flags: recursesubdirs createallsubdirs ignoreversion

[Icons]
Name: "{group}\SpoofMe"; Filename: "{app}\SpoofMe.exe"
Name: "{autodesktop}\SpoofMe"; Filename: "{app}\SpoofMe.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\SpoofMe.exe"; Description: "Open SpoofMe"; Flags: nowait postinstall skipifsilent shellexec
