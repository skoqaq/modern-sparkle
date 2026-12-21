Unicode true
!include "MUI2.nsh"
!include "x64.nsh"
!addplugindir /x86-unicode "${SIGNED_PLUGINS}"
!ifdef PWSH
!uninstfinalize '"${PWSH}" -NoProfile -File "${SIGN_SCRIPT}" -File "%1"' = 0
!else
!uninstfinalize 'bash "${SIGN_UNINSTALLER}" "%1"' = 0
!endif
Name "Clash for Windows Native"
OutFile "${OUTPUT}"
InstallDir "$PROGRAMFILES64\CFW Native"
RequestExecutionLevel admin
SetCompressor /SOLID /FINAL lzma
!define MUI_ICON "${ICON}"
!define MUI_UNICON "${ICON}"
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"
!insertmacro MUI_LANGUAGE "SimpChinese"
VIProductVersion "0.20.6.2"
VIAddVersionKey /LANG=1033 "ProductName" "Clash for Windows Native"
VIAddVersionKey /LANG=1033 "CompanyName" "Moecloud Information (Shanghai) Co Ltd"
VIAddVersionKey /LANG=1033 "FileDescription" "Clash for Windows Native installer"
VIAddVersionKey /LANG=1033 "FileVersion" "0.20.6.2"
VIAddVersionKey /LANG=1033 "LegalCopyright" "CFW Native local build"
Section
  SetRegView 64
  SetShellVarContext all
  SetOutPath "$INSTDIR"
  File /r "${BUNDLE}/*"
  WriteUninstaller "$INSTDIR\Uninstall.exe"
  CreateShortcut "$SMPROGRAMS\Clash for Windows Native.lnk" "$INSTDIR\cfw_native.exe"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\CFWNative" "DisplayName" "Clash for Windows Native"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\CFWNative" "Publisher" "Moecloud Information (Shanghai) Co Ltd"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\CFWNative" "DisplayIcon" "$INSTDIR\cfw_native.exe"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\CFWNative" "UninstallString" '"$INSTDIR\Uninstall.exe"'
SectionEnd
Section "Uninstall"
  SetRegView 64
  SetShellVarContext all
  nsExec::ExecToStack '"$SYSDIR\sc.exe" stop CFWNativeMihomo'
  Pop $0
  Pop $1
  nsExec::ExecToStack '"$SYSDIR\sc.exe" delete CFWNativeMihomo'
  Pop $0
  Pop $1
  Delete "$SMPROGRAMS\Clash for Windows Native.lnk"
  DeleteRegKey HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\CFWNative"
  !include "${CLEANUP}"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir "$INSTDIR"
SectionEnd
