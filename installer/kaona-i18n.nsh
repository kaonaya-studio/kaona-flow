; =============================================================================
; Kaona Speech — Multi-Language NSIS Installer Configuration (kaona-i18n.nsh)
; =============================================================================
; Default language: English (1033), or the system language when translated (no chooser window).
; Automatically detects the user's Windows UI language when launching the
; installer and persists the selected language to both HKCU\Software\KaonaSpeech
; and %LOCALAPPDATA%\KaonaSpeech\install-language.txt so Kaona Speech opens in
; that exact language on first launch (with English as default fallback).
; =============================================================================

!ifndef MUI_INCLUDED
  !include "MUI2.nsh"
!endif

; No language chooser: MUI_LANGDLL_DISPLAY drops LangDLL.dll in %TEMP%
; and queries the install UI language. NSIS itself picks the language file that matches the system
; language (English when none does); the 15 translations stay, only the window is gone.

!insertmacro MUI_LANGUAGE "English"
!insertmacro MUI_LANGUAGE "French"
!insertmacro MUI_LANGUAGE "Spanish"
!insertmacro MUI_LANGUAGE "German"
!insertmacro MUI_LANGUAGE "Italian"
!insertmacro MUI_LANGUAGE "Portuguese"
!insertmacro MUI_LANGUAGE "Dutch"
!insertmacro MUI_LANGUAGE "Polish"
!insertmacro MUI_LANGUAGE "Turkish"
!insertmacro MUI_LANGUAGE "Russian"
!insertmacro MUI_LANGUAGE "Swedish"
!insertmacro MUI_LANGUAGE "Japanese"
!insertmacro MUI_LANGUAGE "SimpChinese"
!insertmacro MUI_LANGUAGE "Korean"
!insertmacro MUI_LANGUAGE "Arabic"

; Shown when the running app did not close by itself (kaona-speech.nsi, CloseRunningApp)
LangString KAONA_CLOSE_APP ${LANG_ENGLISH} "Kaona Flow is still running. Close it (tray icon, then Quit), then click Retry."
LangString KAONA_CLOSE_APP ${LANG_FRENCH} "Kaona Flow est encore ouvert. Ferme-le (icône de la barre système, puis Quitter), puis clique sur Réessayer."
LangString KAONA_CLOSE_APP ${LANG_SPANISH} "Kaona Flow sigue abierto. Ciérralo (icono de la bandeja del sistema y luego Salir) y haz clic en Reintentar."
LangString KAONA_CLOSE_APP ${LANG_GERMAN} "Kaona Flow läuft noch. Beende es (Symbol im Infobereich, dann Beenden) und klicke auf Wiederholen."
LangString KAONA_CLOSE_APP ${LANG_ITALIAN} "Kaona Flow è ancora in esecuzione. Chiudilo (icona nell'area di notifica, poi Esci), quindi fai clic su Riprova."
LangString KAONA_CLOSE_APP ${LANG_PORTUGUESE} "O Kaona Flow ainda está aberto. Feche-o (ícone da bandeja do sistema e depois Sair) e clique em Repetir."
LangString KAONA_CLOSE_APP ${LANG_DUTCH} "Kaona Flow is nog actief. Sluit het af (pictogram in het systeemvak, dan Afsluiten) en klik op Opnieuw."
LangString KAONA_CLOSE_APP ${LANG_POLISH} "Kaona Flow nadal działa. Zamknij go (ikona w zasobniku systemowym, potem Zakończ), a następnie kliknij Ponów."
LangString KAONA_CLOSE_APP ${LANG_TURKISH} "Kaona Flow hâlâ çalışıyor. Kapat (sistem tepsisindeki simge, ardından Çık), sonra Yeniden Dene'ye tıkla."
LangString KAONA_CLOSE_APP ${LANG_RUSSIAN} "Kaona Flow всё ещё запущен. Закройте его (значок в области уведомлений, затем «Выход») и нажмите «Повтор»."
LangString KAONA_CLOSE_APP ${LANG_SWEDISH} "Kaona Flow körs fortfarande. Stäng det (ikonen i meddelandefältet, sedan Avsluta) och klicka på Försök igen."
LangString KAONA_CLOSE_APP ${LANG_JAPANESE} "Kaona Flow がまだ実行中です。タスクトレイのアイコンから終了してから、[再試行] をクリックしてください。"
LangString KAONA_CLOSE_APP ${LANG_SIMPCHINESE} "Kaona Flow 仍在运行。请从系统托盘图标退出它，然后点击“重试”。"
LangString KAONA_CLOSE_APP ${LANG_KOREAN} "Kaona Flow가 아직 실행 중입니다. 시스템 트레이 아이콘에서 종료한 다음 [다시 시도]를 클릭하세요."
LangString KAONA_CLOSE_APP ${LANG_ARABIC} "لا يزال Kaona Flow قيد التشغيل. أغلقه من أيقونة شريط النظام ثم «إنهاء»، ثم انقر على «إعادة المحاولة»."

!macro customInit
!macroend

!macro customInstall
  WriteRegStr HKCU "Software\KaonaSpeech" "InstallLanguage" "$LANGUAGE"
  CreateDirectory "$LOCALAPPDATA\KaonaSpeech"
  FileOpen $0 "$LOCALAPPDATA\KaonaSpeech\install-language.txt" w
  FileWrite $0 "$LANGUAGE"
  FileClose $0
!macroend
