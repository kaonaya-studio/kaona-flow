#!/bin/bash
# Signs Kaona Flow for macOS ("Kaona Speech.app") with the Developer ID, hardened runtime and a
# secure timestamp, has Apple notarize it, staples the ticket and writes the update archive.
# Moves the Mac build from "developer-id" to "developer-id-notarized". Same walk and same
# notarization key as kaona-wheel/scripts/sign-notarize-macos.sh (Wheel 2.5.9, 26/11).
#
# Run on the Mac, in Terminal (the keychain refuses codesign over SSH), after
# apps/macos/build_full_app.sh --no-install; apps/macos/release_mac.command calls it:
#   bash apps/desktop/scripts/sign-notarize-macos.sh "apps/macos/build/Kaona Speech.app" \
#        "apps/macos/build/Kaona-Flow-2.4.2-darwin-aarch64.zip"
# Notarization alone (no keychain needed), on an app already signed here:
#   bash apps/desktop/scripts/sign-notarize-macos.sh "<app>" "<zip>" --notarize-only
#
# Notarization uses an App Store Connect API key, with no default location. Required environment:
#   ASC_KEY_ID (key ID), ASC_KEY_FILE (path of AuthKey_<ID>.p8), and ASC_ISSUER_ID or
#   ASC_ISSUER_ID_FILE. Nothing is printed from them.
set -euo pipefail

APP="${1:-}"
ZIP="${2:-}"
MODE="${3:-}"
if [ -z "$APP" ] || [ ! -d "$APP/Contents/MacOS" ] || [ -z "$ZIP" ]; then
  echo "Usage: bash apps/desktop/scripts/sign-notarize-macos.sh \"<chemin>/Kaona Speech.app\" <archive.zip> [--notarize-only]"
  exit 2
fi
APP="$(cd "$(dirname "$APP")" && pwd)/$(basename "$APP")"
ENT="$(cd "$(dirname "$0")/.." && pwd)/build/entitlements.mac.plist"
TEAM="P5XGV7D886"

fail() { echo "sign-notarize: $*" >&2; exit 1; }
[ "$(uname -s)" = "Darwin" ] || fail "macOS uniquement"
plutil -lint "$ENT" >/dev/null || fail "$ENT absent ou invalide"

# Deepest paths first: a bundle is only signed once everything inside it is.
deepest_first() { awk -F/ '{ print NF "\t" $0 }' | sort -rn | cut -f2-; }

if [ "$MODE" != "--notarize-only" ]; then
  ID="$(security find-identity -v -p codesigning | awk -v t="($TEAM)" '/Developer ID Application/ && index($0, t) {print $2; exit}')"
  [ -n "$ID" ] || fail "certificat Developer ID de l'équipe $TEAM introuvable (trousseau verrouillé ? lance depuis le Terminal, pas en SSH)"
  echo "1/4 Signature de l'intérieur vers l'extérieur (runtime renforcé, horodatage) avec ${ID}…"
  sign() { codesign --force --options runtime --timestamp --entitlements "$ENT" -s "$ID" "$1"; }
  # Every Mach-O file wherever it is (--deep misses Versions/A/Libraries, crashpad, ShipIt,
  # Resources/bin/uv and KaonaAudioTap, app.asar.unpacked), then the nested bundles (frameworks,
  # Electron helper apps), then the app itself.
  find "$APP/Contents" -type f ! -path "$APP/Contents/MacOS/*" ! -path "*/_CodeSignature/*" | deepest_first | while IFS= read -r f; do
    # Output captured first: under pipefail, `cmd | grep -q` fails when grep exits early (SIGPIPE).
    case "$(file -b "$f")" in Mach-O*) sign "$f" ;; esac
  done
  find "$APP/Contents" -type d \( -name "*.app" -o -name "*.framework" \) | deepest_first | while IFS= read -r b; do
    sign "$b"
  done
  sign "$APP"
  codesign --verify --deep --strict --verbose=2 "$APP"
fi

SIGNINFO="$(codesign -dv "$APP" 2>&1 || true)"
case "$SIGNINFO" in
  *"TeamIdentifier=$TEAM"*) ;;
  *) fail "l'app n'est pas signée par l'équipe $TEAM" ;;
esac
FLAGS="$(printf '%s
' "$SIGNINFO" | grep -o 'flags=0x[0-9a-f]*([^)]*)' || true)"
case "$FLAGS" in
  *runtime*) ;;
  *) fail "l'app n'est pas signée avec le runtime renforcé ($FLAGS) : Apple refusera la notarisation" ;;
esac
ENTS="$(codesign -d --entitlements - --xml "$APP" 2>/dev/null || true)"
case "$ENTS" in
  *com.apple.security.device.audio-input*) ;;
  *) fail "droits (entitlements) absents de l'app : le micro serait refusé sous le runtime renforcé" ;;
esac

echo "2/4 Notarisation Apple (quelques minutes)…"
[ -n "${ASC_KEY_ID:-}" ] || fail "ASC_KEY_ID manquant : identifiant de la clé App Store Connect (AuthKey_<ID>.p8), sans valeur par défaut"
KEY_ID="$ASC_KEY_ID"
KEY="${ASC_KEY_FILE:?ASC_KEY_FILE manquant : chemin du fichier AuthKey_<ID>.p8 de la clé App Store Connect}"
[ -f "$KEY" ] || fail "ASC_KEY_FILE ne désigne pas un fichier lisible"
if [ -n "${ASC_ISSUER_ID_FILE:-}" ]; then
  [ -f "$ASC_ISSUER_ID_FILE" ] || fail "ASC_ISSUER_ID_FILE ne désigne pas un fichier lisible"
  ISSUER="$(tr -d ' \n\r' < "$ASC_ISSUER_ID_FILE")"
else
  ISSUER="$(printf '%s' "${ASC_ISSUER_ID:-}" | tr -d ' \n\r')"
fi
[ -n "$ISSUER" ] || fail "ASC_ISSUER_ID (ou ASC_ISSUER_ID_FILE) manquant : issuer id App Store Connect"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
ditto -c -k --sequesterRsrc --keepParent "$APP" "$WORK/notarize.zip"
xcrun notarytool submit "$WORK/notarize.zip" --key "$KEY" --key-id "$KEY_ID" --issuer "$ISSUER" --wait | tee "$WORK/notary.txt"
grep -q "status: Accepted" "$WORK/notary.txt" || fail "notarisation refusée (voir xcrun notarytool log <id> ci-dessus)"

echo "3/4 Agrafage du ticket…"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
spctl -a -vv -t exec "$APP" 2>&1 | tee "$WORK/spctl.txt"
grep -q "source=Notarized Developer ID" "$WORK/spctl.txt" || fail "Gatekeeper ne voit pas une app Developer ID notarisée"

echo "4/4 Archive de mise à jour (faite après l'agrafage : son empreinte est celle publiée)…"
mkdir -p "$(dirname "$ZIP")"
rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
echo "✅ $ZIP (developer-id-notarized)"
shasum -a 256 "$ZIP"
