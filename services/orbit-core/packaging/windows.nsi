Unicode true
RequestExecutionLevel user
Name "Orbit Core"
OutFile "Orbit-Core-windows-amd64.exe"
InstallDir "$LOCALAPPDATA\Programs\Orbit Core"
Icon "icon.ico"
UninstallIcon "icon.ico"
!define UninstallKey "Software\Microsoft\Windows\CurrentVersion\Uninstall\OrbitCore"
!include "MUI2.nsh"
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "SimpChinese"

!macro RequireClosed
  FindWindow $0 "OrbitCoreTrayWindow" "Orbit Core"
  StrCmp $0 0 closed
  MessageBox MB_OK|MB_ICONEXCLAMATION "请右键单击托盘图标，退出 Orbit Core 后再试。"
  Abort
  closed:
!macroend

Section "Orbit Core"
  !insertmacro RequireClosed
  SetOutPath "$INSTDIR"
  File "payload\*.*"
  WriteUninstaller "$INSTDIR\Uninstall.exe"
  CreateShortcut "$SMPROGRAMS\Orbit Core.lnk" "$INSTDIR\Orbit Core.exe"
  WriteRegStr HKCU "${UninstallKey}" "DisplayName" "Orbit Core"
  WriteRegStr HKCU "${UninstallKey}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "${UninstallKey}" "DisplayIcon" "$INSTDIR\Orbit Core.exe"
  WriteRegStr HKCU "${UninstallKey}" "UninstallString" '$\"$INSTDIR\Uninstall.exe$\"'
  Exec '"$INSTDIR\Orbit Core.exe"'
SectionEnd

Section "Uninstall"
  !insertmacro RequireClosed
  DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "Orbit Core"
  DeleteRegKey HKCU "${UninstallKey}"
  Delete "$SMPROGRAMS\Orbit Core.lnk"
  Delete "$INSTDIR\Orbit Core.exe"
  Delete "$INSTDIR\orbit-core.exe"
  Delete "$INSTDIR\node.exe"
  Delete "$INSTDIR\codex-acp.mjs"
  Delete "$INSTDIR\node-LICENSE"
  Delete "$INSTDIR\codex-acp-LICENSE"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir "$INSTDIR"
SectionEnd
