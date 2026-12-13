; Inno Setup script for archive's Windows installer.
;
;   iscc /DAppVersion=0.1.0 /DNumericVersion=0.1.0.0 /DSourceDir=STAGED
;        /DOutputDir=OUT /DOutputName=archive-0.1.0-windows-x86_64-setup
;        packaging\windows\archive.iss
;
; tests/bin/package_installers runs it so. STAGED is the folder the zip
; package is made from (bin\archive.exe with its DLLs, share\, README.md,
; INSTALL.md). It is installed as it is, so the program keeps finding share\
; beside bin\. A user without administrator rights can install for
; themselves alone; the setup asks.
;
; The installer is not signed: Windows SmartScreen warns about it until
; "More info" and "Run anyway" are chosen.

#ifndef AppVersion
  #error AppVersion must be defined
#endif
#ifndef NumericVersion
  #error NumericVersion must be defined
#endif
#ifndef SourceDir
  #error SourceDir must be defined
#endif
#ifndef OutputDir
  #error OutputDir must be defined
#endif
#ifndef OutputName
  #error OutputName must be defined
#endif

[Setup]
; Identifies the application to Windows across versions: never change it.
AppId={{BCB14421-1193-44A8-8895-89656EC9D766}
AppName=Archive
AppVersion={#AppVersion}
AppVerName=Archive {#AppVersion}
AppPublisher=Bent Bracke
AppPublisherURL=https://github.com/bracke/archive
AppSupportURL=https://github.com/bracke/archive/issues
VersionInfoVersion={#NumericVersion}
DefaultDirName={autopf}\Archive
DefaultGroupName=Archive
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
UninstallDisplayIcon={app}\bin\archive.exe
; The setup program's own icon, the one archive.exe carries (relative to this
; script).
SetupIconFile=archive.ico
OutputDir={#OutputDir}
OutputBaseFilename={#OutputName}
Compression=lzma2
SolidCompression=yes
WizardStyle=modern

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\Archive"; Filename: "{app}\bin\archive.exe"; WorkingDir: "{userdocs}"
Name: "{autodesktop}\Archive"; Filename: "{app}\bin\archive.exe"; WorkingDir: "{userdocs}"; Tasks: desktopicon

[Run]
Filename: "{app}\bin\archive.exe"; WorkingDir: "{userdocs}"; Description: "{cm:LaunchProgram,Archive}"; Flags: nowait postinstall skipifsilent
