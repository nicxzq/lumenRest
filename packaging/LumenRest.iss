#ifndef PayloadDirectory
  #error PayloadDirectory must point to the staged Windows application.
#endif
#ifndef AppVersion
  #error AppVersion must match the application version.
#endif

[Setup]
AppId={{7B44C855-A160-4DE5-90E0-133392D72AFE}
AppName=LumenRest
AppVersion={#AppVersion}
DefaultDirName={localappdata}\Programs\LumenRest
DefaultGroupName=LumenRest
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
OutputBaseFilename=LumenRest-windows-x64-setup
UninstallDisplayIcon={app}\LumenRest.exe
CloseApplications=yes
Compression=lzma2
SolidCompression=yes

[Files]
Source: "{#PayloadDirectory}\*"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{autoprograms}\LumenRest"; Filename: "{app}\LumenRest.exe"

[Run]
Filename: "{app}\LumenRest.exe"; Description: "{cm:LaunchProgram,LumenRest}"; Flags: nowait postinstall skipifsilent

[Code]
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Command: String;
  RunKey: String;
begin
  if CurUninstallStep <> usPostUninstall then
    Exit;
  RunKey := 'Software\Microsoft\Windows\CurrentVersion\Run';
  if RegQueryStringValue(HKCU, RunKey, 'LumenRest', Command) then
    if CompareText(Command, '"' + ExpandConstant('{app}\LumenRest.exe') + '"') = 0 then
      RegDeleteValue(HKCU, RunKey, 'LumenRest');
end;
