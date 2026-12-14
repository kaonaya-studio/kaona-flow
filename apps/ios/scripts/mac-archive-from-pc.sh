#!/usr/bin/env bash
# Depuis le PC (Git Bash) : archive App Store de Kaona Flow iPhone sur le Mac.
#
#   apps/ios/scripts/mac-archive-from-pc.sh archive [build] [ref]
#   apps/ios/scripts/mac-archive-from-pc.sh export  [build] [ref]
#   apps/ios/scripts/mac-archive-from-pc.sh upload  <build> [ref] --envoyer
#
# - archive : archive Release et contrôles App Store ; rien ne sort du Mac.
# - export  : en plus, un .ipa sur le Mac ; rien n'est envoyé.
# - upload  : envoi à App Store Connect (TestFlight). Seulement sur le feu vert du
#   mainteneur, avec un numéro de build explicite et --envoyer.
# build : par défaut celui du projet (CURRENT_PROJECT_VERSION).
# ref   : le commit à archiver, HEAD par défaut. Le script refuse un arbre modifié
#         quand ref est HEAD : ce qui part doit être un commit.
#
# KAONA_MAC_HOST (obligatoire) : nom SSH du Mac, hôte ou alias de ~/.ssh/config.
# KAONA_IOS_ARCHIVE_DIR (obligatoire) : dossier de copie sur le Mac, absolu ou relatif
#   au dossier personnel du Mac. Il est vidé à chaque lancement : un dossier réservé.
#
# Étapes : verrou du Mac (/tmp/kaona-mac.lock), copie de `git archive <ref> apps/ios`
# dans KAONA_IOS_ARCHIVE_DIR, demande écrite, ouverture du .command dans le
# Terminal du Mac (seul endroit où la signature marche), attente du résultat,
# journal affiché, verrou rendu.

set -euo pipefail
export PATH="/c/Windows/System32/OpenSSH:$PATH"

MODE="${1:-}"
BUILD="${2:-}"
REF="${3:-HEAD}"
CONFIRM="${4:-}"
case "$MODE" in
  archive|export) ;;
  upload)
    if [ -z "$BUILD" ] || [ "$CONFIRM" != "--envoyer" ]; then
      echo "upload demande un numéro de build explicite, une ref et --envoyer :" >&2
      echo "  $0 upload 44 HEAD --envoyer" >&2
      exit 64
    fi ;;
  *) sed -n '2,22p' "$0"; exit 64 ;;
esac

MAC_HOST="${KAONA_MAC_HOST:-}"
if [ -z "$MAC_HOST" ]; then
  echo "KAONA_MAC_HOST manque : le nom SSH du Mac (hôte ou alias de ~/.ssh/config)." >&2
  exit 64
fi
# Le nom part dans ssh et dans une commande trap : lettres, chiffres, . _ - @ seulement, sans « - » en tête.
case "$MAC_HOST" in
  -*|*[!A-Za-z0-9._@-]*)
    echo "KAONA_MAC_HOST refusé : lettres, chiffres, . _ - @ seulement, sans « - » en tête." >&2
    exit 64 ;;
esac
DEST="${KAONA_IOS_ARCHIVE_DIR:-}"
if [ -z "$DEST" ]; then
  echo "KAONA_IOS_ARCHIVE_DIR manque : le dossier de copie sur le Mac (vidé à chaque lancement)." >&2
  echo "  KAONA_IOS_ARCHIVE_DIR=builds/kaona-flow-ios $0 $MODE" >&2
  exit 64
fi
# Le dossier est vidé sur le Mac (rm -rf) : lettres, chiffres, . _ - / et ~ en tête seulement,
# ni « .. », ni le dossier personnel ou la racine eux-mêmes.
case "$DEST" in
  /|'~'|'~/'|.|./|*..*|*[!A-Za-z0-9._/~-]*|?*'~'*)
    echo "KAONA_IOS_ARCHIVE_DIR refusé ($DEST) : il faut un dossier réservé (lettres, chiffres, . _ - /)." >&2
    exit 64 ;;
esac
SCRIPTS="$DEST/apps/ios/scripts"

cd "$(git rev-parse --show-toplevel)"
if [ "$REF" = "HEAD" ] && [ -n "$(git status --porcelain -- apps/ios)" ]; then
  echo "apps/ios a des modifications non commitées : commite d'abord." >&2
  exit 65
fi
SHA=$(git rev-parse --short "$REF")

ssh "$MAC_HOST" 'mkdir /tmp/kaona-mac.lock' 2>/dev/null || {
  echo "Le Mac est occupé (/tmp/kaona-mac.lock existe). Réessaie plus tard." >&2
  exit 75
}
trap "ssh \"$MAC_HOST\" 'rmdir /tmp/kaona-mac.lock' >/dev/null 2>&1 || true" EXIT

echo "Copie de apps/ios ($SHA) vers le Mac…"
ssh "$MAC_HOST" "rm -rf $DEST && mkdir -p $DEST"
git archive "$REF" apps/ios | ssh "$MAC_HOST" "tar xf - -C $DEST"
printf '%s\n%s\n' "$MODE" "$BUILD" | ssh "$MAC_HOST" "cat > $SCRIPTS/.archive-request"
ssh "$MAC_HOST" "chmod +x $SCRIPTS/archive-appstore.command && rm -f $SCRIPTS/.archive-result $SCRIPTS/archive.log && open $SCRIPTS/archive-appstore.command"

echo "Archive $MODE lancée dans le Terminal du Mac. Attente du résultat…"
for _ in $(seq 1 180); do
  if ssh "$MAC_HOST" "test -f $SCRIPTS/.archive-result"; then break; fi
  sleep 10
done
ssh "$MAC_HOST" "cat $SCRIPTS/archive.log 2>/dev/null || echo 'Pas de journal.'"
CODE=$(ssh "$MAC_HOST" "cat $SCRIPTS/.archive-result 2>/dev/null" || true)
if [ -z "$CODE" ]; then
  echo "Pas de résultat après 30 minutes. Sortie complète sur le Mac : $SCRIPTS/archive-xcodebuild.log" >&2
  exit 1
fi
exit "$CODE"
