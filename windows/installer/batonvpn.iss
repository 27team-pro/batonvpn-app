; Установщик БатонVPN для Windows (Inno Setup 6).
; Собирается в GitHub Actions: ISCC /DAppVersion=1.0.0 /DSrcDir=<папка Release> batonvpn.iss

#ifndef AppVersion
  #define AppVersion "1.0.0"
#endif
#ifndef SrcDir
  #define SrcDir "..\..\build\windows\x64\runner\Release"
#endif

[Setup]
AppId={{6A1F3C2E-8B4D-4E7A-9C51-BA70BA70BA70}
AppName=БатонVPN
AppVersion={#AppVersion}
AppVerName=БатонVPN {#AppVersion}
AppPublisher=БатонVPN
AppPublisherURL=https://batonvpn.com
AppSupportURL=https://batonvpn.com
; Ставим только для текущего пользователя: без окна «Разрешить изменения?»
PrivilegesRequired=lowest
DefaultDirName={localappdata}\Programs\BatonVPN
DefaultGroupName=БатонVPN
DisableProgramGroupPage=yes
DisableDirPage=yes
DisableReadyPage=yes
DisableWelcomePage=no
OutputDir=..\..\dist
OutputBaseFilename=BatonVPN-Setup
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\BatonVPN.exe
UninstallDisplayName=БатонVPN
WizardStyle=modern
WizardImageFile=wizard.bmp,wizard@2x.bmp
WizardSmallImageFile=small.bmp,small@2x.bmp
Compression=lzma2/max
SolidCompression=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
CloseApplications=force
RestartApplications=no

[Languages]
Name: "ru"; MessagesFile: "compiler:Languages\Russian.isl"

[Messages]
ru.WelcomeLabel1=Добро пожаловать в БатонVPN
ru.WelcomeLabel2=Установка займёт несколько секунд. Первые 3 дня бесплатно, без регистрации и ключей.
ru.FinishedHeadingLabel=БатонVPN установлен
ru.FinishedLabel=Ярлык появился на рабочем столе и в меню «Пуск».

[Tasks]
Name: "desktopicon"; Description: "Ярлык на рабочем столе"; Flags: checkedonce

[Files]
Source: "{#SrcDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\БатонVPN"; Filename: "{app}\BatonVPN.exe"
Name: "{autodesktop}\БатонVPN"; Filename: "{app}\BatonVPN.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\BatonVPN.exe"; Description: "Запустить БатонVPN"; Flags: nowait postinstall skipifsilent
; Обновление из приложения идёт без окон: после него сразу запускаем новую версию
Filename: "{app}\BatonVPN.exe"; Flags: nowait skipifnotsilent

[UninstallRun]
; Выключить системный прокси, если приложение было включено в момент удаления
Filename: "reg.exe"; Parameters: "add ""HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings"" /v ProxyEnable /t REG_DWORD /d 0 /f"; Flags: runhidden; RunOnceId: "ProxyOff"
