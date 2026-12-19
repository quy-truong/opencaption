#ifndef AppSource
  #error AppSource must point to the published Windows files
#endif
#ifndef Architecture
  #define Architecture "x64compatible"
#endif

[Setup]
AppId=org.opencaption.desktop
AppName=OpenCaption
AppVersion=0.1.0
DefaultDirName={localappdata}\Programs\OpenCaption
DefaultGroupName=OpenCaption
PrivilegesRequired=lowest
ArchitecturesAllowed={#Architecture}
ArchitecturesInstallIn64BitMode={#Architecture}
Compression=lzma2
SolidCompression=yes
UninstallDisplayIcon={app}\OpenCaption.exe

[Files]
Source: "{#AppSource}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{userprograms}\OpenCaption"; Filename: "{app}\OpenCaption.exe"

[Run]
Filename: "{app}\OpenCaption.exe"; Description: "Launch OpenCaption"; Flags: nowait postinstall skipifsilent
