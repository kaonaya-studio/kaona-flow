#!/bin/bash
# Builds the standalone Ubuntu / Linux release of Kaona Speech (x86_64 or arm64):
#   - `dist-release/Kaona-Speech-<version>-linux-<arch>.deb` (Ubuntu 22.04 / 24.04+ native Debian package)
#   - `dist-release/Kaona-Speech-<version>-linux-<arch>.tar.gz` (portable archive)
#   - `dist-release/Kaona-Speech-<version>-linux-<arch>.deb.sha256`
#
# Mirrors `apps/macos/build_full_app.sh` and `installer/build_win_release.ps1`:
# bundles the Electron dashboard + Floating Pill (`apps/desktop`), the Python engine (`engine/`
# driven by `engine/linux/run.py`), and `uv` so the first launch creates `~/.local/share/kaona-speech/runtime`
# automatically with zero system Python pollution.
#
# Usage on Ubuntu:
#   bash installer/build_linux_release.sh
#   bash installer/build_linux_release.sh --install   (builds & installs .deb via sudo dpkg -i)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
UV="${UV:-$HOME/.local/bin/uv}"
export PATH="$HOME/.local/bin:$PATH"

# Version de uv épinglée (même valeur dans build_win_release.ps1 et build_full_app.sh),
# et plus d'installation automatique par « curl | sh ».
UV_VERSION="0.11.7"

# Contact and site of the private build: KAONA_CONTACT_EMAIL / VITE_KAONA_RELAY_URL, from the environment
# or apps/desktop/.env.local (ignored by git). A build without them carries no address.
local_env() { [ -f "$ROOT/apps/desktop/.env.local" ] || return 0; sed -n "s/^$1=//p" "$ROOT/apps/desktop/.env.local" | tail -1 | tr -d '\r'; }
DEB_CONTACT="${KAONA_CONTACT_EMAIL:-$(local_env KAONA_CONTACT_EMAIL)}"
DEB_SITE="${VITE_KAONA_RELAY_URL:-$(local_env VITE_KAONA_RELAY_URL)}"
DEB_MAINTAINER="Kaona Studio${DEB_CONTACT:+ <$DEB_CONTACT>}"
DEB_HOMEPAGE_LINE="${DEB_SITE:+Homepage: $DEB_SITE
}"
if [ ! -x "$UV" ] || ! "$UV" --version | grep -q "^uv $UV_VERSION\( \|$\)"; then
  echo "uv $UV_VERSION requis ($UV) : installe-le ou lance « uv self update $UV_VERSION »."
  exit 1
fi
[ -f "$ROOT/engine/linux/requirements.lock.txt" ] || {
  echo "engine/linux/requirements.lock.txt absent : lance « python installer/lock_requirements.py »."
  exit 1
}

VERSION="$(sed -n 's/^KAONA_VERSION = "\(.*\)"$/\1/p' "$ROOT/engine/main.py" | tr -d '\r')"
[ -n "$VERSION" ] || { echo "KAONA_VERSION introuvable dans engine/main.py"; exit 1; }
BUILD="$VERSION-$(date +%Y%m%d%H%M%S)"

UNAME_M="$(uname -m)"
if [ "$UNAME_M" = "aarch64" ] || [ "$UNAME_M" = "arm64" ]; then
  DEB_ARCH="arm64"
  PLAT_ARCH="arm64"
else
  DEB_ARCH="amd64"
  PLAT_ARCH="x86_64"
fi
# The engine's lock (installer/lock_requirements.py) is resolved for x86_64 Linux only: an arm64
# package would fail to install its engine on first launch.
[ "$PLAT_ARCH" = "x86_64" ] || { echo "engine/linux/requirements.lock.txt ne couvre que x86_64 : paquet $PLAT_ARCH refusé."; exit 1; }

echo "1/4 Compilation du Dashboard & Floating Pill Electron (${VERSION})…"
DESK="$ROOT/apps/desktop"
(cd "$DESK" && npm ci --no-audit --no-fund && npm run build)
# Electron 45 no longer fetches its binary on install (no postinstall): fetch it here, as
# apps/macos/build_full_app.sh does. Without it, node_modules/electron/dist does not exist.
[ -x "$DESK/node_modules/electron/dist/electron" ] || (cd "$DESK" && node node_modules/electron/install.js)

OUT_DIR="$ROOT/dist-release"
STAGE="$ROOT/dist-release/.linux-stage"
OPT_APP="$STAGE/pkg/opt/Kaona Speech"
rm -rf "$STAGE"
mkdir -p "$OUT_DIR" "$OPT_APP/resources/app" "$OPT_APP/resources/bin"

echo "2/4 Assemblage du runtime Electron Linux + moteur Python + uv…"
cp -R "$DESK/node_modules/electron/dist/"* "$OPT_APP/"
mv "$OPT_APP/electron" "$OPT_APP/kaona-speech"
chmod 755 "$OPT_APP/kaona-speech"
if [ -f "$OPT_APP/chrome-sandbox" ]; then
  chmod 4755 "$OPT_APP/chrome-sandbox" || true
fi

cp -R "$DESK/electron" "$DESK/dist" "$OPT_APP/resources/app/"
node -e 'const fs=require("fs");const p=JSON.parse(fs.readFileSync(process.argv[1],"utf8"));p.version=process.argv[2];fs.writeFileSync(process.argv[3],JSON.stringify(p,null,2))' \
  "$DESK/package.json" "$VERSION" "$OPT_APP/resources/app/package.json"
rm -f "$OPT_APP/resources/default_app.asar"
# resources/app -> resources/app.asar, then the Electron fuses (same as Windows,
# apps/desktop/scripts/pack-app.mjs). Not yet run on a Linux machine: test the .deb before
# publishing it.
(cd "$DESK" && node scripts/pack-app.mjs pack "$OPT_APP/resources" "$OPT_APP/kaona-speech" \
  && node scripts/pack-app.mjs verify "$OPT_APP/resources" "$OPT_APP/kaona-speech")

# Mêmes exclusions que apps/macos/build_full_app.sh, sauf /win32 (le moteur Linux
# importe engine.win32). Un .env, une base ou les tests oubliés dans engine/ ne partent pas dans le
# paquet public (le CI le vérifie, linux-deb.yml).
rsync -a \
  --exclude ".venv" \
  --exclude "__pycache__" \
  --exclude ".pytest_cache" \
  --exclude ".mypy_cache" \
  --exclude "tests" \
  --exclude "/data" \
  --exclude "*.pyc" \
  --exclude "*.pyo" \
  --exclude "*.db" \
  --exclude "*.db-*" \
  --exclude "*.sqlite*" \
  --exclude "secrets.dpapi" \
  --exclude ".env*" \
  "$ROOT/engine/" "$OPT_APP/resources/engine/"
cp "$UV" "$OPT_APP/resources/bin/uv"
chmod 755 "$OPT_APP/resources/bin/uv"
echo "$BUILD" > "$OPT_APP/resources/engine-build.txt"

echo "3/4 Création du paquet Debian Ubuntu (.deb) + entrée de bureau…"
PKG_ROOT="$STAGE/pkg"
mkdir -p \
  "$PKG_ROOT/DEBIAN" \
  "$PKG_ROOT/usr/bin" \
  "$PKG_ROOT/usr/share/applications" \
  "$PKG_ROOT/usr/share/icons/hicolor/512x512/apps"

ln -sf "/opt/Kaona Speech/kaona-speech" "$PKG_ROOT/usr/bin/kaona-speech"
# electron/icon.png is 512 × 512: in the 256x256 folder the desktop scaled it wrongly.
cp "$DESK/electron/icon.png" "$PKG_ROOT/usr/share/icons/hicolor/512x512/apps/kaona-speech.png"

# La mise à jour n'est jamais installée par « pkexec dpkg -i <fichier du compte> ».
# pkexec ne lance que cet assistant root, qui copie le .deb dans un dossier root, revérifie
# SHA-256 et signature Ed25519 sur la copie, puis appelle dpkg. Il charge update_signature.py
# depuis son propre dossier (root, 0755), jamais depuis le moteur qui tourne depuis le compte.
# La règle polkit donne à l'invite un message explicite au lieu de « exécuter dpkg ».
install -d -m 0755 "$PKG_ROOT/usr/lib/kaona-speech" "$PKG_ROOT/usr/share/polkit-1/actions"
install -m 0755 "$ROOT/installer/linux/install-update.py" "$PKG_ROOT/usr/lib/kaona-speech/install-update"
install -m 0644 "$ROOT/engine/update_signature.py" "$PKG_ROOT/usr/lib/kaona-speech/update_signature.py"
install -m 0644 "$ROOT/installer/linux/fr.lucasmoreau.kaonaspeech.policy"   "$PKG_ROOT/usr/share/polkit-1/actions/fr.lucasmoreau.kaonaspeech.policy"

# Le paquet n'installe plus de règle udev. L'ancienne règle
# (70-kaona-speech-input.rules, `TAG+="uaccess"` sur /dev/input/event* et /dev/uinput) donnait à
# tout programme de la session la lecture de toutes les frappes et la saisie de touches.
# dpkg supprime ce fichier à la mise à jour ; postinst et postrm rechargent udev.

# Le nom du fichier doit être l'identifiant d'application déclaré au portail GlobalShortcuts
# (engine/linux/portal_shortcuts.py, APP_ID) : sans lui, le bureau refuse les raccourcis globaux.
cat > "$PKG_ROOT/usr/share/applications/fr.lucasmoreau.kaonaspeech.desktop" <<'EOF'
[Desktop Entry]
Name=Kaona Flow
Comment=Hybrid AI Voice Dictation, Live Floating Pill & Conference Transcription
Exec="/opt/Kaona Speech/kaona-speech" -- %U
Icon=kaona-speech
Terminal=false
Type=Application
Categories=Utility;AudioVideo;Office;Development;
MimeType=x-scheme-handler/kaonaspeech;
StartupWMClass=Kaona Speech
StartupNotify=true
Keywords=dictation;whisper;voice;speech;transcription;kaona;
EOF

INSTALLED_KB="$(du -sk "$OPT_APP" | awk '{print $1}')"
# Depends, beyond Electron's own libraries:
#  - libportaudio2: the engine imports sounddevice at start (engine/audio/recorder.py), and on
#    Linux its wheel does not carry PortAudio;
#  - libgbm1: Chromium's GPU buffers (Electron);
#  - python3: runs /usr/lib/kaona-speech/install-update, the root helper of updates;
#    pkexec (Recommends) starts it; without pkexec the app shows the .deb to install by hand;
#  - gcc, libc6-dev, linux-libc-dev: evdev is locked as a source package (one hash in
#    engine/linux/requirements.lock.txt), compiled by uv at the engine's first install.
cat > "$PKG_ROOT/DEBIAN/control" <<EOF
Package: kaona-speech
Version: ${VERSION}
Section: utils
Priority: optional
Architecture: ${DEB_ARCH}
Installed-Size: ${INSTALLED_KB}
Depends: libgtk-3-0, libnotify4, libnss3, libxss1, libxtst6, libgbm1, xdg-utils, libatspi2.0-0, libasound2t64 | libasound2, libportaudio2, pulseaudio-utils, python3, gcc, libc6-dev, linux-libc-dev
Recommends: pkexec | policykit-1, wl-clipboard, wtype, ydotool, xclip, xdotool, wmctrl, grim, tesseract-ocr, tesseract-ocr-fra
Maintainer: ${DEB_MAINTAINER}
${DEB_HOMEPAGE_LINE}Description: Kaona Flow — Hybrid Local GPU/CPU & AI Voice Dictation for Ubuntu
 Instant push-to-talk and hands-free voice dictation in any Wayland or X11 app,
 live floating glass pill, per-app tone & language profiles, personal dictionary
 auto-learn, and PipeWire system-audio Conference Mode.
EOF

cat > "$PKG_ROOT/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
if [ -f "/opt/Kaona Speech/chrome-sandbox" ]; then
  chown root:root "/opt/Kaona Speech/chrome-sandbox" 2>/dev/null || true
  chmod 4755 "/opt/Kaona Speech/chrome-sandbox" 2>/dev/null || true
fi
# Une ancienne version installait 70-kaona-speech-input.rules. dpkg l'a retiré à la
# mise à jour ; on recharge udev pour que les périphériques soient réévalués sans cette règle.
if command -v udevadm >/dev/null 2>&1; then
  udevadm control --reload-rules 2>/dev/null || true
  udevadm trigger --subsystem-match=input --subsystem-match=misc --action=change 2>/dev/null || true
fi
if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database -q /usr/share/applications 2>/dev/null || true
fi
exit 0
EOF
chmod 755 "$PKG_ROOT/DEBIAN/postinst"

cat > "$PKG_ROOT/DEBIAN/postrm" <<'EOF'
#!/bin/sh
set -e
case "$1" in
  remove|purge)
    # Réévalue les périphériques d'entrée maintenant que plus aucune règle Kaona n'existe.
    if command -v udevadm >/dev/null 2>&1; then
      udevadm control --reload-rules 2>/dev/null || true
      udevadm trigger --subsystem-match=input --subsystem-match=misc --action=change 2>/dev/null || true
    fi
    if command -v update-desktop-database >/dev/null 2>&1; then
      update-desktop-database -q /usr/share/applications 2>/dev/null || true
    fi
    ;;
esac
exit 0
EOF
chmod 755 "$PKG_ROOT/DEBIAN/postrm"

DEB_NAME="Kaona-Speech-${VERSION}-linux-${PLAT_ARCH}.deb"
TAR_NAME="Kaona-Speech-${VERSION}-linux-${PLAT_ARCH}.tar.gz"
# cp -R et rsync -a gardent les droits de la machine de build ; --root-owner-group
# donne root mais ne retire pas l'écriture du groupe ou des autres. Rien du paquet n'est
# modifiable par un autre compte que root (chrome-sandbox garde son bit setuid).
chmod -R go-w "$PKG_ROOT"
dpkg-deb --build --root-owner-group "$PKG_ROOT" "$OUT_DIR/$DEB_NAME"

echo "4/4 Création de l'archive portable (.tar.gz) & empreintes SHA-256…"
tar -C "$STAGE/pkg/opt" -czf "$OUT_DIR/$TAR_NAME" "Kaona Speech"
(cd "$OUT_DIR" && sha256sum "$DEB_NAME" > "${DEB_NAME}.sha256" && sha256sum "$TAR_NAME" > "${TAR_NAME}.sha256")
rm -rf "$STAGE"

echo "✅ Paquets Ubuntu prêts :"
echo "   • $OUT_DIR/$DEB_NAME"
echo "   • $OUT_DIR/$TAR_NAME"

if [ "${1:-}" = "--install" ]; then
  sudo dpkg -i "$OUT_DIR/$DEB_NAME" || sudo apt-get install -f -y
fi
