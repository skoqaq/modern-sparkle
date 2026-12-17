Unicode true
!addplugindir /x86-unicode "${RUNTIME}/../nsis-plugins"
!include "MUI2.nsh"
!include "x64.nsh"
Name "CFW Mihomo ${EDITION}"
OutFile "${OUTPUT}"
InstallDir "$PROGRAMFILES64\CFW Mihomo ${EDITION}"
RequestExecutionLevel admin
!uninstfinalize 'bash "${SIGN_UNINSTALLER}" "%1"' = 0
ManifestDPIAware true
SetCompressor /SOLID /FINAL lzma
SetCompressorDictSize 32
!define MUI_ICON "${ICON}"
!define MUI_UNICON "${ICON}"
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"
!insertmacro MUI_LANGUAGE "SimpChinese"
!ifndef RELEASE_VERSION
!define RELEASE_VERSION "0.20.6.1"
!endif
!ifndef WIN_VERSION
!define WIN_VERSION "0.20.6.1"
!endif
VIProductVersion "${WIN_VERSION}"
VIAddVersionKey /LANG=1033 "ProductVersion" "${RELEASE_VERSION}"
VIAddVersionKey /LANG=1033 "ProductName" "CFW Mihomo ${EDITION}"
VIAddVersionKey /LANG=1033 "FileVersion" "${RELEASE_VERSION}"
VIAddVersionKey /LANG=1033 "CompanyName" "Moecloud Information (Shanghai) Co Ltd"
VIAddVersionKey /LANG=1033 "FileDescription" "CFW Mihomo ${EDITION} installer"
VIAddVersionKey /LANG=1033 "LegalCopyright" "CFW by Fndroid. Local build."
Function .onInit
  ${IfNot} ${RunningX64}
    MessageBox MB_ICONSTOP "This build requires 64-bit Windows."
    Abort
  ${EndIf}
FunctionEnd
Section
  StrCpy $INSTDIR "$PROGRAMFILES64\CFW Mihomo ${EDITION}"
  SetRegView 64
  SetShellVarContext all
  SetOutPath "$INSTDIR"
  File /r /x data /x app.asar /x "Clash for Windows.exe" "${RUNTIME}/*"
  File "/oname=Clash for Windows.exe" "${BRANDED}"
  SetOutPath "$INSTDIR\resources"
  File /oname=app.asar "${ASAR}"
  SetOutPath "$INSTDIR"
  WriteUninstaller "$INSTDIR\Uninstall.exe"
  CreateShortCut "$SMPROGRAMS\CFW Mihomo ${EDITION}.lnk" "$INSTDIR\Clash for Windows.exe"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\CFWMihomo${EDITION}" "DisplayName" "CFW Mihomo ${EDITION}"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\CFWMihomo${EDITION}" "Publisher" "Moecloud Information (Shanghai) Co Ltd"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\CFWMihomo${EDITION}" "DisplayVersion" "${RELEASE_VERSION}"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\CFWMihomo${EDITION}" "DisplayIcon" "$INSTDIR\Clash for Windows.exe"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\CFWMihomo${EDITION}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
SectionEnd
Section "Uninstall"
  SetRegView 64
  SetShellVarContext all
  ReadRegStr $1 HKLM "SYSTEM\CurrentControlSet\Services\CFWMihomo${EDITION}" "ImagePath"
  StrCmp $1 "" doneService
  ${DisableX64FSRedirection}
  nsExec::ExecToLog '"$PROGRAMFILES64\PowerShell\7\pwsh.exe" -NoProfile -NonInteractive -File "$INSTDIR\resources\maintenance\maintenance.ps1" -Action Remove'
  Pop $0
  ${EnableX64FSRedirection}
  StrCmp $0 0 +3
  MessageBox MB_ICONSTOP "Could not remove the service. Close the application and retry." /SD IDOK
  Abort
  doneService:
  Delete "$SMPROGRAMS\CFW Mihomo ${EDITION}.lnk"
  DeleteRegKey HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\CFWMihomo${EDITION}"
  !include "${CLEANUP}"
  Delete "$INSTDIR\resources\maintenance\last-error.txt"
  RMDir "$INSTDIR\resources\maintenance"
  Delete "$INSTDIR\resources\static\files\win\x64\mihomo.exe.staged.exe"
  Delete "$INSTDIR\resources\static\files\win\x64\mihomo.exe.previous"
  Delete "$INSTDIR\resources\static\files\win\x64\mihomo.exe.displaced"
  RMDir "$INSTDIR\resources\static\files\win\x64"
  RMDir "$INSTDIR\resources\static\files\win"
  RMDir "$INSTDIR\resources\static\files"
  RMDir "$INSTDIR\resources\static"
  RMDir "$INSTDIR\resources"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir "$INSTDIR"
SectionEnd
