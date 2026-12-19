#ifndef AppSource
  #error AppSource must point to the published Windows files
#endif
#ifndef Architecture
  #define Architecture "x64compatible"
#endif
#ifndef RedistArchitecture
  #error RedistArchitecture must identify the Visual C++ runtime architecture
#endif
#ifndef RedistSource
  #error RedistSource must point to the Microsoft Visual C++ Redistributable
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
Source: "{#RedistSource}"; DestName: "vc_redist.exe"; Flags: dontcopy
Source: "{#AppSource}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{userprograms}\OpenCaption"; Filename: "{app}\OpenCaption.exe"
Name: "{userdesktop}\OpenCaption"; Filename: "{app}\OpenCaption.exe"

[Run]
Filename: "{app}\OpenCaption.exe"; Description: "Launch OpenCaption"; Flags: nowait postinstall skipifsilent

[Code]
function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  RuntimeKey, Installer: String;
  Installed, Major, Minor, Build, Revision: Cardinal;
  RequiredVersion: Int64;
  ExitCode: Integer;
begin
  Result := '';
  RuntimeKey := 'SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\{#RedistArchitecture}';
  ExtractTemporaryFile('vc_redist.exe');
  Installer := ExpandConstant('{tmp}\vc_redist.exe');

  if GetPackedVersion(Installer, RequiredVersion) and
     RegQueryDWordValue(HKLM64, RuntimeKey, 'Installed', Installed) and (Installed = 1) and
     RegQueryDWordValue(HKLM64, RuntimeKey, 'Major', Major) and
     RegQueryDWordValue(HKLM64, RuntimeKey, 'Minor', Minor) and
     RegQueryDWordValue(HKLM64, RuntimeKey, 'Bld', Build) and
     RegQueryDWordValue(HKLM64, RuntimeKey, 'Rbld', Revision) and
     (ComparePackedVersion(PackVersionComponents(Major, Minor, Build, Revision), RequiredVersion) >= 0) then
    Exit;

  if not ShellExec('runas', Installer, '/install /quiet /norestart', '', SW_SHOWNORMAL,
      ewWaitUntilTerminated, ExitCode) then
    Result := 'Microsoft Visual C++ Redistributable could not start. ' + SysErrorMessage(ExitCode)
  else if (ExitCode = 3010) or (ExitCode = 1641) then
  begin
    NeedsRestart := True;
    Result := 'Restart Windows to finish installing Microsoft Visual C++ Redistributable, then rerun OpenCaption Setup.';
  end
  else if ExitCode <> 0 then
    Result := Format('Microsoft Visual C++ Redistributable setup failed with exit code %d.', [ExitCode]);
end;
