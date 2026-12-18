#!/bin/zsh
# Kaona Flow iPhone : archive App Store (Release), contrôles, puis export ou envoi.
#
# À lancer dans le Terminal du Mac, jamais par SSH : la signature échoue sans
# session graphique (errSecInternalComponent, trousseau verrouillé). Depuis le PC,
# apps/ios/scripts/mac-archive-from-pc.sh copie les sources, écrit la demande et
# ouvre ce fichier avec `open`, qui le lance dans le Terminal.
#
# La demande est le fichier .archive-request, à côté de ce script :
#   ligne 1 : archive | export | upload
#     archive : s'arrête à l'archive contrôlée (rien ne sort du Mac) ;
#     export  : en plus, un .ipa dans build/export (rien n'est envoyé) ;
#     upload  : en plus, envoi à App Store Connect pour TestFlight.
#   ligne 2 (facultative) : le numéro de build. Sinon, celui du projet
#     (CURRENT_PROJECT_VERSION). App Store Connect refuse un numéro déjà envoyé
#     pour la même version.
# Résultat : le code de sortie dans .archive-result, le résumé dans archive.log,
# la sortie complète de xcodebuild dans archive-xcodebuild.log.
#
# Repris de kaona-lens/ios/build-once.sh, sans l'agent launchd : Flow s'ouvre
# dans le Terminal, comme ~/kaona-speech-iphone.command.

set -u
PATH=/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin
export PATH LANG=en_US.UTF-8

HERE="$(cd "$(dirname "$0")" && pwd)"
IOS="$(cd "$HERE/.." && pwd)"
LOG="$HERE/archive.log"
FULL="$HERE/archive-xcodebuild.log"
REQ="$HERE/.archive-request"
RES="$HERE/.archive-result"
ARCHIVE="$IOS/build/KaonaFlow.xcarchive"
EXPORT="$IOS/build/export"

finish() {
  echo "$1" > "$RES"
  echo "== FIN $(date) (code $1)"
}

{
  echo "== $(date) Kaona Flow iPhone : archive App Store"
  rm -f "$RES"
  if [ ! -f "$REQ" ]; then
    echo "Pas de demande ($REQ) : rien à faire."
    finish 64; exit 0
  fi
  MODE=$(sed -n 1p "$REQ" | tr -d '[:space:]')
  BUILD=$(sed -n 2p "$REQ" | tr -d '[:space:]')
  rm -f "$REQ"
  case "$MODE" in
    archive|export|upload) ;;
    *) echo "Mode inconnu : '$MODE' (archive, export ou upload)."; finish 64; exit 0 ;;
  esac
  if [ -z "$BUILD" ]; then
    # tr : le .pbxproj peut arriver avec des fins de ligne CRLF depuis le PC.
    BUILD=$(awk -F' = ' '/CURRENT_PROJECT_VERSION/{print $2; exit}' \
      "$IOS/KaonaSpeech.xcodeproj/project.pbxproj" | tr -dc '0-9.')
  fi
  case "$BUILD" in
    ''|*[!0-9.]*) echo "Numéro de build invalide : '$BUILD'."; finish 64; exit 0 ;;
  esac
  echo "Mode : $MODE · build : $BUILD"

  cd "$IOS" || { finish 1; exit 0; }
  rm -rf "$ARCHIVE" "$EXPORT"
  xcodebuild -project KaonaSpeech.xcodeproj -scheme KaonaSpeechApp -configuration Release \
    -destination "generic/platform=iOS" -archivePath "$ARCHIVE" -allowProvisioningUpdates \
    CURRENT_PROJECT_VERSION="$BUILD" archive > "$FULL" 2>&1
  CODE=$?
  grep -E "error:|errSec|ARCHIVE (SUCCEEDED|FAILED)" "$FULL" | sort -u | head -40
  if [ $CODE -ne 0 ]; then
    echo "RESULT=ARCHIVE_FAILED"; finish $CODE; exit 0
  fi

  # Contrôles App Store sur ce qui a été archivé, pas sur les sources : si l'un
  # échoue, rien n'est exporté ni envoyé.
  APP="$ARCHIVE/Products/Applications/KaonaSpeechApp.app"
  PB=/usr/libexec/PlistBuddy
  BAD=0
  echo "Version : $($PB -c 'Print :CFBundleShortVersionString' "$APP/Info.plist") ($($PB -c 'Print :CFBundleVersion' "$APP/Info.plist"))"
  if [ "$($PB -c 'Print :ITSAppUsesNonExemptEncryption' "$APP/Info.plist" 2>/dev/null)" = "false" ]; then
    echo "OK  chiffrement : ITSAppUsesNonExemptEncryption = false"
  else
    echo "NON chiffrement : ITSAppUsesNonExemptEncryption absent ou vrai"; BAD=1
  fi
  FAMILY=$(plutil -extract UIDeviceFamily json -o - "$APP/Info.plist" 2>/dev/null)
  if [ "$FAMILY" = "[1]" ]; then echo "OK  iPhone seul"; else echo "NON famille d'appareils : $FAMILY"; BAD=1; fi
  for B in "$APP" "$APP"/PlugIns/*.appex; do
    if [ -f "$B/PrivacyInfo.xcprivacy" ] && plutil -lint -s "$B/PrivacyInfo.xcprivacy"; then
      echo "OK  manifeste : ${B:t}"
    else
      echo "NON manifeste absent ou invalide : ${B:t}"; BAD=1
    fi
  done
  NAPPEX=$(ls -d "$APP"/PlugIns/*.appex 2>/dev/null | wc -l | tr -d ' ')
  if [ "$NAPPEX" = "3" ]; then echo "OK  3 extensions"; else echo "NON $NAPPEX extensions au lieu de 3"; BAD=1; fi
  if grep -rqa "KaonaSetPokemonGoModeIntent" "$APP"; then
    echo "NON Pokémon GO présent dans l'archive"; BAD=1
  else
    echo "OK  Pokémon GO absent"
  fi
  if grep -rqa "translate.googleapis.com" "$APP"; then
    echo "NON translate.googleapis.com présent dans l'archive"; BAD=1
  else
    echo "OK  traduction Google non officielle absente"
  fi
  if [ $BAD -ne 0 ]; then
    echo "RESULT=CHECKS_FAILED (rien n'est exporté ni envoyé)"; finish 66; exit 0
  fi
  if [ "$MODE" = "archive" ]; then
    echo "Archive : $ARCHIVE"
    echo "RESULT=ARCHIVED"; finish 0; exit 0
  fi

  sed "s/__DESTINATION__/$MODE/" "$HERE/ExportOptions.plist" > "$IOS/build/ExportOptions.plist"
  # Clé d'API App Store Connect, seulement par l'environnement (aucun emplacement par défaut) :
  # ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH, ou KAONA_ASC_ENV_FILE (chemin d'un fichier qui les
  # définit). La clé .p8 reste hors du dépôt et ses valeurs ne sont jamais écrites dans le journal.
  set --
  if [ -n "${KAONA_ASC_ENV_FILE:-}" ]; then
    if [ -r "$KAONA_ASC_ENV_FILE" ]; then
      . "$KAONA_ASC_ENV_FILE"
    else
      echo "KAONA_ASC_ENV_FILE illisible."
      echo "RESULT=CHECKS_FAILED (rien n'est exporté ni envoyé)"; finish 66; exit 0
    fi
  fi
  if [ -n "${ASC_KEY_ID:-}" ] && [ -n "${ASC_ISSUER_ID:-}" ] && [ -f "${ASC_KEY_PATH:-}" ]; then
    set -- -authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" \
           -authenticationKeyIssuerID "$ASC_ISSUER_ID"
    echo "Clé d'API App Store Connect trouvée."
  fi
  if [ "$MODE" = "upload" ] && [ $# -eq 0 ]; then
    echo "Pas de clé d'API : l'envoi passe par le compte Apple connecté à Xcode."
  fi
  xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$IOS/build/ExportOptions.plist" \
    -exportPath "$EXPORT" -allowProvisioningUpdates "$@" >> "$FULL" 2>&1
  CODE=$?
  grep -E "error:|EXPORT (SUCCEEDED|FAILED)|Upload|uploaded" "$FULL" | sort -u | tail -20
  if [ $CODE -ne 0 ]; then
    echo "RESULT=${(U)MODE}_FAILED"; finish $CODE; exit 0
  fi
  [ "$MODE" = "export" ] && ls "$EXPORT"/*.ipa
  if [ "$MODE" = "upload" ]; then echo "RESULT=UPLOADED"; else echo "RESULT=EXPORTED"; fi
  finish 0
} 2>&1 | tee "$LOG"
echo "Terminé. Tu peux fermer cette fenêtre."
