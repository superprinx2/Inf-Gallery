; Instalador de Galería Infinite para Windows (Inno Setup 6)
; Compilar:  ISCC.exe galeria_infinite.iss   (después de `flutter build windows --release`)

#define AppName "Galería Infinite"
#define AppVersion "1.0.0"
#define AppExe "galeria_infinite_pc.exe"
#define BuildDir "..\build\windows\x64\runner\Release"

[Setup]
AppId={{6E3B2D7A-9C4F-4E0B-A1D2-5F7C8B9E0A11}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher=Galería Infinite
AppPublisherURL=https://github.com/superprinx2/Galeria-Infinite
AppSupportURL=https://github.com/superprinx2/Galeria-Infinite/issues
DefaultDirName={autopf}\Galeria Infinite
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
; Instala sin pedir permisos de administrador (para el usuario actual) o para todos si se elige.
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
OutputDir=..\..\dist
OutputBaseFilename=GaleriaInfinite-Setup-{#AppVersion}
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#AppExe}
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763

[Languages]
Name: "spanish"; MessagesFile: "compiler:Languages\Spanish.isl"

[Tasks]
Name: "desktopicon"; Description: "Crear un acceso directo en el escritorio"; GroupDescription: "Accesos directos:"
Name: "firewall"; Description: "Permitir que el celular se conecte por Wi-Fi (regla de Firewall de Windows, requiere administrador)"; GroupDescription: "Red:"; Check: IsAdminInstallMode

[Files]
Source: "{#BuildDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\{#AppName}"; Filename: "{app}\{#AppExe}"
Name: "{group}\Desinstalar {#AppName}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExe}"; Tasks: desktopicon

[Run]
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall add rule name=""Galeria Infinite"" dir=in action=allow program=""{app}\{#AppExe}"" enable=yes profile=private"; Flags: runhidden; Tasks: firewall
Filename: "{app}\{#AppExe}"; Description: "Abrir {#AppName} ahora"; Flags: nowait postinstall skipifsilent

[UninstallRun]
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""Galeria Infinite"""; Flags: runhidden; RunOnceId: "DelFirewallRule"
