; =============================================================================
; Kaona Speech — Windows Standalone NSIS Installer (kaona-speech.nsi)
; =============================================================================
; Per-user Modern UI 2 installer (zero UAC required to install) into:
;   %LOCALAPPDATA%\Programs\Kaona Speech
; Supports all 15 official Kaona languages via kaona-i18n.nsh and persists the
; chosen installer language so Kaona Speech opens in that language on 1st run.
;
; Compile example:
;   makensis /DVERSION=2.4.0 /DSOURCE_DIR="..\dist-release\win-unpacked" /DOUT_FILE="..\dist-release\Kaona-Speech-Setup-2.4.0.exe" kaona-speech.nsi
; =============================================================================

Unicode True
SetCompressor /SOLID lzma
SetCompressorDictSize 64

!ifndef VERSION
  !define VERSION "2.6.1"
!endif
!ifndef SOURCE_DIR
  !define SOURCE_DIR "..\dist-release\win-unpacked"
!endif
!ifndef OUT_FILE
  !define OUT_FILE "..\dist-release\Kaona-Flow-Setup-${VERSION}.exe"
!endif

!define APP_NAME "Kaona Flow"
!define APP_EXE "Kaona Speech.exe"
!define APP_PUBLISHER "Kaonaya"
; Site address of the build (makensis /DAPP_URL=…); without one the uninstall entry has no link.
!ifndef APP_URL
  !define APP_URL ""
!endif
!define UNINSTALL_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\KaonaFlow"
!define LEGACY_UNINSTALL_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\KaonaSpeech"

Name "${APP_NAME} ${VERSION}"
OutFile "${OUT_FILE}"
InstallDir "$LOCALAPPDATA\Programs\Kaona Speech"
InstallDirRegKey HKCU "Software\KaonaSpeech" "InstallDir"
RequestExecutionLevel user

; Métadonnées de l'installeur, éditeur Kaonaya
VIProductVersion "${VERSION}.0"
VIAddVersionKey /LANG=0 "ProductName" "${APP_NAME}"
VIAddVersionKey /LANG=0 "CompanyName" "${APP_PUBLISHER}"
VIAddVersionKey /LANG=0 "LegalCopyright" "© Lucas Moreau (Kaonaya)"
VIAddVersionKey /LANG=0 "FileDescription" "${APP_NAME} Setup"
VIAddVersionKey /LANG=0 "FileVersion" "${VERSION}"
VIAddVersionKey /LANG=0 "ProductVersion" "${VERSION}"
BrandingText "${APP_NAME} v${VERSION} — Kaona Suite"

!include "MUI2.nsh"
!include "FileFunc.nsh"

!define MUI_ABORTWARNING
!if /FileExists "..\apps\desktop\electron\icon.ico"
  !define MUI_ICON "..\apps\desktop\electron\icon.ico"
  !define MUI_UNICON "..\apps\desktop\electron\icon.ico"
!endif

; --- Installer Pages (must precede MUI_LANGUAGE in kaona-i18n.nsh) ---
!insertmacro MUI_PAGE_WELCOME
; Le dossier choisi finit toujours par « \Kaona Speech », pour que la
; désinstallation ne vide jamais un dossier existant de l'utilisateur.
!define MUI_PAGE_CUSTOMFUNCTION_LEAVE ForceAppSubdir
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
; À une première installation, « Lancer Kaona Flow » est décoché (l'appli
; démarre des hooks clavier et plusieurs processus) ; il reste coché pour une mise à jour, que
; l'installeur fait en fermant Kaona Flow. En silencieux (/S), cette page n'existe pas : rien n'est lancé.
Var IsUpdate
!define MUI_FINISHPAGE_RUN "$INSTDIR\${APP_EXE}"
!define MUI_FINISHPAGE_RUN_TEXT "${APP_NAME}"
!define MUI_PAGE_CUSTOMFUNCTION_SHOW FinishShow
!insertmacro MUI_PAGE_FINISH

; --- Uninstaller Pages ---
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES

; --- 15 Official Kaona Languages + customInit / customInstall ---
!include "kaona-i18n.nsh"

Function .onInit
  ; An existing install (its folder is recorded before any file is copied) means an update.
  ReadRegStr $IsUpdate HKCU "Software\KaonaSpeech" "InstallDir"
  !insertmacro customInit
FunctionEnd

; One-step update from the app (engine/updater.py: installer /S /RELAUNCH): once the files are
; replaced, the new version starts by itself. A normal install keeps the "run" box of its last page.
Function .onInstSuccess
  ${GetParameters} $R0
  ${GetOptions} $R0 "/RELAUNCH" $R1
  IfErrors kaona_no_relaunch
  Exec '"$INSTDIR\${APP_EXE}"'
  kaona_no_relaunch:
FunctionEnd

Function FinishShow
  StrCmp $IsUpdate "" 0 +2
    SendMessage $mui.FinishPage.Run 0x00F1 0 0 ; BM_SETCHECK, BST_UNCHECKED
FunctionEnd

; No taskkill. The running app is asked to quit through a file it
; watches (%LOCALAPPDATA%\KaonaSpeech\quit-request, electron/main.cjs); it then stops its
; engine itself. "Still running" = its exe cannot be opened for writing. After 15 s the user
; is asked to close it (silent mode: the setup stops, nothing is overwritten).
!macro KAONA_CLOSE_APP_FUNC UN
Function ${UN}CloseRunningApp
  IfFileExists "$INSTDIR\${APP_EXE}" 0 kca_done
  kca_try:
  ClearErrors
  FileOpen $R0 "$INSTDIR\${APP_EXE}" a
  IfErrors 0 kca_closed
  CreateDirectory "$LOCALAPPDATA\KaonaSpeech"
  FileOpen $R1 "$LOCALAPPDATA\KaonaSpeech\quit-request" w
  FileClose $R1
  StrCpy $R2 0
  kca_wait:
    Sleep 500
    ClearErrors
    FileOpen $R0 "$INSTDIR\${APP_EXE}" a
    IfErrors 0 kca_closed
    IntOp $R2 $R2 + 1
    IntCmp $R2 30 0 kca_wait 0
  Delete "$LOCALAPPDATA\KaonaSpeech\quit-request"
  MessageBox MB_RETRYCANCEL|MB_ICONEXCLAMATION "$(KAONA_CLOSE_APP)" /SD IDCANCEL IDRETRY kca_try
  Abort
  kca_closed:
  FileClose $R0
  Delete "$LOCALAPPDATA\KaonaSpeech\quit-request"
  ; Let the last helper processes of the app release their files.
  Sleep 800
  kca_done:
FunctionEnd
!macroend
!insertmacro KAONA_CLOSE_APP_FUNC ""
!insertmacro KAONA_CLOSE_APP_FUNC "un."

Function ForceAppSubdir
  StrCpy $0 "$INSTDIR" "" -13
  StrCmp $0 "\Kaona Speech" done
    StrCpy $INSTDIR "$INSTDIR\Kaona Speech"
  done:
FunctionEnd

Section "Kaona Speech" SecMain
  SectionIn RO

  ; Close a running Kaona Flow cleanly (it stops its engine itself), without taskkill.
  Call CloseRunningApp

  ; Since 2.4.2 the app ships as resources\app.asar: remove the loose resources\app of an older
  ; install (the OnlyLoadAppFromAsar fuse already ignores it) and a stale unpacked folder.
  RMDir /r "$INSTDIR\resources\app"
  RMDir /r "$INSTDIR\resources\app.asar.unpacked"

  SetOutPath "$INSTDIR"
  File /r "${SOURCE_DIR}\*.*"

  ; Persist install directory & chosen installer language (15-language sync)
  WriteRegStr HKCU "Software\KaonaSpeech" "InstallDir" "$INSTDIR"
  WriteRegStr HKCU "Software\KaonaSpeech" "Version" "${VERSION}"
  !insertmacro customInstall

  ; Register kaonaspeech:// URI protocol for QR & ContinuityMic deep links
  WriteRegStr HKCU "Software\Classes\kaonaspeech" "" "URL:Kaona Speech Protocol"
  WriteRegStr HKCU "Software\Classes\kaonaspeech" "URL Protocol" ""
  WriteRegStr HKCU "Software\Classes\kaonaspeech\DefaultIcon" "" '"$INSTDIR\${APP_EXE}",0'
  ; « -- » avant le lien, pour qu'il ne puisse jamais être lu comme une option.
  WriteRegStr HKCU "Software\Classes\kaonaspeech\shell\open\command" "" '"$INSTDIR\${APP_EXE}" -- "%1"'

  ; Create Start Menu & Desktop shortcuts
  CreateDirectory "$SMPROGRAMS\${APP_NAME}"
  CreateShortcut "$SMPROGRAMS\${APP_NAME}\${APP_NAME}.lnk" "$INSTDIR\${APP_EXE}" "" "$INSTDIR\${APP_EXE}" 0
  CreateShortcut "$SMPROGRAMS\${APP_NAME}\Uninstall ${APP_NAME}.lnk" "$INSTDIR\Uninstall Kaona Speech.exe"
  CreateShortcut "$DESKTOP\${APP_NAME}.lnk" "$INSTDIR\${APP_EXE}" "" "$INSTDIR\${APP_EXE}" 0

  ; Write Uninstaller & Add/Remove Programs metadata
  WriteUninstaller "$INSTDIR\Uninstall Kaona Speech.exe"

  ${GetSize} "$INSTDIR" "/S=0K" $0 $1 $2
  IntFmt $0 "0x%08X" $0

  ; Ancienne entrée « KaonaSpeech » remplacée par « KaonaFlow »
  DeleteRegKey HKCU "${LEGACY_UNINSTALL_KEY}"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayName" "${APP_NAME}"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "Publisher" "${APP_PUBLISHER}"
  !if "${APP_URL}" != ""
    WriteRegStr HKCU "${UNINSTALL_KEY}" "URLInfoAbout" "${APP_URL}"
  !endif
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayIcon" '"$INSTDIR\${APP_EXE}",0'
  WriteRegStr HKCU "${UNINSTALL_KEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "UninstallString" '"$INSTDIR\Uninstall Kaona Speech.exe"'
  WriteRegStr HKCU "${UNINSTALL_KEY}" "QuietUninstallString" '"$INSTDIR\Uninstall Kaona Speech.exe" /S'
  WriteRegDWORD HKCU "${UNINSTALL_KEY}" "NoModify" 1
  WriteRegDWORD HKCU "${UNINSTALL_KEY}" "NoRepair" 1
  WriteRegDWORD HKCU "${UNINSTALL_KEY}" "EstimatedSize" "$0"
SectionEnd

Section "Uninstall"
  Call un.CloseRunningApp

  ; Retirer le pont UIPI élevé s'il est installé (une demande UAC) : la tâche
  ; planifiée (schtasks /End arrête aussi son processus, sans taskkill), et l'exécutable copié dans Program Files\Kaona Speech\UipiBridge.
  ; La tâche se détecte en ouvrant son fichier en lecture, sans plugin (celui qui
  ; lançait schtasks /Query était déposé dans %TEMP% à chaque désinstallation).
  ; « Sysnative » : l'installeur est en 32 bits. IfFileExists ne convient pas : sans droits
  ; administrateur, le dossier Tasks ne se liste pas.
  StrCpy $2 "0"
  ClearErrors
  FileOpen $0 "$WINDIR\Sysnative\Tasks\KaonaSpeechUIPIBridge" r
  IfErrors no_bridge_task
    FileClose $0
    StrCpy $2 "1"
  no_bridge_task:
  IfFileExists "$PROGRAMFILES64\Kaona Speech\UipiBridge\*.*" 0 +2
    StrCpy $2 "1"
  StrCmp $2 "1" 0 +2
    ExecShellWait "runas" "$SYSDIR\cmd.exe" '/C ""$SYSDIR\schtasks.exe" /End /TN KaonaSpeechUIPIBridge & "$SYSDIR\schtasks.exe" /Delete /TN KaonaSpeechUIPIBridge /F & rmdir /S /Q "$PROGRAMFILES64\Kaona Speech\UipiBridge" & rmdir "$PROGRAMFILES64\Kaona Speech""' SW_HIDE
  ; (cmd retire la première et la dernière guillemet de la ligne : d'où la paire en plus.)

  Delete "$DESKTOP\${APP_NAME}.lnk"
  Delete "$DESKTOP\Kaona Speech.lnk"
  RMDir /r "$SMPROGRAMS\${APP_NAME}"
  RMDir /r "$SMPROGRAMS\Kaona Speech"
  ; On ne vide le dossier que s'il s'agit bien d'une installation de Kaona Speech
  ; (nom « \Kaona Speech » et exécutable présent). Sinon, on retire seulement nos fichiers.
  StrCpy $0 "$INSTDIR" "" -13
  StrCmp $0 "\Kaona Speech" 0 partial_remove
  IfFileExists "$INSTDIR\${APP_EXE}" 0 partial_remove
    RMDir /r "$INSTDIR"
    Goto removed
  partial_remove:
    Delete "$INSTDIR\${APP_EXE}"
    Delete "$INSTDIR\Uninstall Kaona Speech.exe"
    RMDir /r "$INSTDIR\resources"
    RMDir /r "$INSTDIR\locales"
    RMDir "$INSTDIR"
  removed:

  DeleteRegKey HKCU "${UNINSTALL_KEY}"
  DeleteRegKey HKCU "${LEGACY_UNINSTALL_KEY}"
  DeleteRegKey HKCU "Software\Classes\kaonaspeech"
  DeleteRegKey HKCU "Software\KaonaSpeech"
SectionEnd
