#!/bin/zsh -l
# Builds Kaona Speech for macOS, signs it with the Developer ID (Terminal: the keychain is
# open here, not over SSH) and zips it for an update. Opened with `open` from the PC, which
# then fetches the zip and publishes it (apps/macos/publish-update.mjs).
#   open apps/macos/release_mac.command
# Notarization needs ASC_KEY_ID, the ID of the App Store Connect key (AuthKey_<ID>.p8), with no
# default. The script runs as a login shell: put `export ASC_KEY_ID=ABCDE12345` (your own ID) in
# ~/.zprofile on the Mac. Without it the release stops before the build.
cd "${0:A:h}/../.." || exit 1
export PATH="$HOME/.local/bin:$PATH"
export LANG=en_US.UTF-8
LOG=~/kaona-speech-release.log
{
  echo "== $(date) Kaona Speech macOS"
  # One build at a time on this Mac (the iPhone's or another release).
  for i in $(seq 1 60); do pgrep -q xcodebuild || break; echo "un build iPhone tourne, j'attends…"; sleep 30; done
  VERSION="$(tr -d '\r' < engine/main.py | sed -n 's/^KAONA_VERSION = "\(.*\)"$/\1/p')"
  if [ -z "${ASC_KEY_ID:-}" ] && [ "${KAONA_ALLOW_UNNOTARIZED:-}" != "1" ]; then
    echo "RELEASE ECHEC : ASC_KEY_ID manquant (identifiant de la clé App Store Connect, AuthKey_<ID>.p8). Ajoute « export ASC_KEY_ID=<ID> » à ~/.zprofile sur ce Mac."
  elif bash apps/macos/build_full_app.sh --no-install; then
    APP="apps/macos/build/Kaona Speech.app"
    if codesign -dv "$APP" 2>&1 | grep -q "TeamIdentifier=P5XGV7D886"; then
      # Archive named Kaona Flow; the bundle inside stays "Kaona Speech.app" (mac-updater.cjs looks for it).
      ZIP="apps/macos/build/Kaona-Flow-$VERSION-darwin-aarch64.zip"
      rm -f apps/macos/build/*.zip
      # Notarized with the App Store Connect key of the Mac (the one Wheel and Capture use, see
      # apps/desktop/scripts/sign-notarize-macos.sh). Without that key the release fails:
      # an archive signed but not notarized is never "ZIP OK".
      # Tests only: KAONA_ALLOW_UNNOTARIZED=1 zsh apps/macos/release_mac.command (in Terminal)
      # still makes one, named ...-ARCHIVE-DE-TEST-NE-PAS-PUBLIER.zip, that publish-update.mjs refuses.
      if [ -f "$HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID:-}.p8" ] && [ -n "${ASC_KEY_ID:-}" ] && [ -s "$HOME/.appstoreconnect/issuer-id.txt" ]; then
        if bash apps/desktop/scripts/sign-notarize-macos.sh "$APP" "$ZIP"; then
          echo "ZIP OK $ZIP (notarisée)"
        else
          echo "RELEASE ECHEC : signature ou notarisation"
        fi
      elif [ "${KAONA_ALLOW_UNNOTARIZED:-}" = "1" ]; then
        TEST_ZIP="apps/macos/build/Kaona-Flow-$VERSION-darwin-aarch64-ARCHIVE-DE-TEST-NE-PAS-PUBLIER.zip"
        if ditto -c -k --keepParent "$APP" "$TEST_ZIP"; then
          echo "ARCHIVE DE TEST, NE PAS PUBLIER : $TEST_ZIP (signée Developer ID, NON notarisée)"
        else
          echo "RELEASE ECHEC : archive de test"
        fi
      else
        echo "RELEASE ECHEC : profil notarytool absent (clé App Store Connect introuvable dans ~/.appstoreconnect)"
      fi
    else
      echo "RELEASE ECHEC : pas signée avec le Developer ID (trousseau verrouillé ?)"
    fi
  else
    echo "RELEASE ECHEC : build"
  fi
} 2>&1 | tee $LOG
echo "Terminé. Tu peux fermer cette fenêtre."
