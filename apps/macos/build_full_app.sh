#!/bin/bash
# Builds the full Kaona Speech for macOS (Apple Silicon), on a Mac, from a copy of kaona-flow.
# The app carries everything: the dashboard + pill (apps/desktop, Electron), the engine
# (engine/, run through engine/macos/) and uv. At launch the app installs a new engine build
# into ~/Library/Application Support/KaonaSpeech/runtime, with its own Python 3.12 and
# Whisper on the Apple GPU (MLX) — so an app update (mac-updater.cjs) updates the engine too.
#
#   bash apps/macos/build_full_app.sh             build, install in /Applications, open
#   bash apps/macos/build_full_app.sh --no-install   build only (apps/macos/build/), for a release
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
UV="${UV:-$HOME/.local/bin/uv}"
export PATH="$HOME/.local/bin:$PATH"
# Version de uv épinglée (même valeur dans les scripts Windows et Linux) et
# dépendances du moteur installées depuis un fichier verrouillé.
UV_VERSION="0.11.7"
if [ ! -x "$UV" ] || ! "$UV" --version | grep -q "^uv $UV_VERSION\( \|$\)"; then
  echo "uv $UV_VERSION requis ($UV) : installe-le ou lance « uv self update $UV_VERSION »."
  exit 1
fi
[ -f "$ROOT/engine/macos/requirements.lock.txt" ] || {
  echo "engine/macos/requirements.lock.txt absent : lance « python installer/lock_requirements.py »."
  exit 1
}
VERSION="$(tr -d '\r' < "$ROOT/engine/main.py" | sed -n 's/^KAONA_VERSION = "\(.*\)"$/\1/p')"
[ -n "$VERSION" ] || { echo "KAONA_VERSION introuvable dans engine/main.py"; exit 1; }
BUILD="$VERSION-$(date +%Y%m%d%H%M%S)"

echo "1. Tableau de bord (Electron) ${VERSION}…"
DESK="$ROOT/apps/desktop"
(cd "$DESK" && npm ci --no-audit --no-fund >/dev/null && npm run build >/dev/null)
# Electron 45 no longer fetches its binary on install (no postinstall): fetch it here.
[ -d "$DESK/node_modules/electron/dist/Electron.app" ] || (cd "$DESK" && node node_modules/electron/install.js)

OUT="$ROOT/apps/macos/build"
APP="$OUT/Kaona Speech.app"
rm -rf "$APP"
mkdir -p "$OUT"
cp -R "$DESK/node_modules/electron/dist/Electron.app" "$APP"
RES="$APP/Contents/Resources"
mkdir -p "$RES/app" "$RES/bin"
cp -R "$DESK/electron" "$DESK/dist" "$RES/app/"
# app.getVersion() reads this package.json: the engine's version is the app's.
node -e 'const fs=require("fs");const p=JSON.parse(fs.readFileSync(process.argv[1],"utf8"));p.version=process.argv[2];fs.writeFileSync(process.argv[3],JSON.stringify(p,null,2))' \
  "$DESK/package.json" "$VERSION" "$RES/app/package.json"
rm -f "$RES/default_app.asar"

echo "2. Moteur, KaonaAudioTap (ScreenCaptureKit) et uv dans l'app…"
# No engine/win32 in the Mac app: engine/osbind.py takes the OS layer
# from engine/macos, the shared code is in engine/shared.
rsync -a \
  --exclude ".venv" \
  --exclude "__pycache__" \
  --exclude ".pytest_cache" \
  --exclude ".mypy_cache" \
  --exclude "tests" \
  --exclude "/data" \
  --exclude "/win32" \
  --exclude "*.pyc" \
  --exclude "*.pyo" \
  --exclude "*.db" \
  --exclude "*.db-*" \
  --exclude "*.sqlite*" \
  --exclude "secrets.dpapi" \
  --exclude ".env*" \
  "$ROOT/engine/" "$RES/engine/"
if [ -f "$ROOT/engine/data/studio_voice/gtcrn_simple.onnx" ]; then
  mkdir -p "$RES/engine/data/studio_voice"
  cp "$ROOT/engine/data/studio_voice/gtcrn_simple.onnx" "$RES/engine/data/studio_voice/gtcrn_simple.onnx"
fi
cp "$UV" "$RES/bin/uv"
if command -v swiftc >/dev/null 2>&1 && [ -f "$ROOT/apps/macos/KaonaAudioTap.swift" ]; then
  if swiftc -O "$ROOT/apps/macos/KaonaAudioTap.swift" -o "$RES/bin/KaonaAudioTap" 2>/dev/null; then
    chmod +x "$RES/bin/KaonaAudioTap"
    echo "   ✓ KaonaAudioTap compilé (capture son système macOS 13+ sans BlackHole)"
  else
    echo "   ⚠ Compilation KaonaAudioTap ignorée (SDK ScreenCaptureKit absent — repli BlackHole actif)"
  fi
fi
echo "$BUILD" > "$RES/engine-build.txt"

# Official unified Kaona Orb icon (.icns / icon-mac.png)
if [ -f "$ROOT/apps/macos/icon.icns" ]; then
  cp "$ROOT/apps/macos/icon.icns" "$RES/electron.icns"
else
  ICONSET="$OUT/icon.iconset"
  rm -rf "$ICONSET" && mkdir -p "$ICONSET"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$ROOT/apps/macos/icon-mac.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) "$ROOT/apps/macos/icon-mac.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$RES/electron.icns"
  rm -rf "$ICONSET"
fi

PL="$APP/Contents/Info.plist"
plutil -replace CFBundleName -string "Kaona Speech" "$PL"
plutil -replace CFBundleDisplayName -string "Kaona Flow" "$PL"
plutil -replace NSHumanReadableCopyright -string "Copyright © 2026 Lucas Moreau (Kaonaya)" "$PL"
plutil -replace CFBundleIdentifier -string "fr.lucasmoreau.kaonaspeech.mac" "$PL"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$PL"
plutil -replace CFBundleVersion -string "$VERSION" "$PL"
plutil -replace NSMicrophoneUsageDescription -string "Kaona Flow utilise le micro pour la dictée vocale, transcrite sur ce Mac." "$PL"
plutil -replace NSAudioCaptureUsageDescription -string "Kaona Flow peut capter le son système du Mac lors du Mode Conférence afin de transcrire vos interlocuteurs." "$PL"
plutil -replace NSScreenCaptureUsageDescription -string "Kaona Flow utilise la capture d'écran uniquement pour le mode Vision-Aware (Alt+!) et l'audio système du Mode Conférence." "$PL"
plutil -replace NSAppleEventsUsageDescription -string "Kaona Flow demande à Événements Système de retirer l'ancien élément d'ouverture « Kaona Speech »." "$PL"

# Resources/app -> Resources/app.asar, then the Electron fuses (same as Windows and Linux,
# apps/desktop/scripts/pack-app.mjs) and, on the Mac only, the asar integrity hash in
# Info.plist: after the last Info.plist edit, before codesign (both change what is signed).
echo "   app.asar, fuses Electron et intégrité (ElectronAsarIntegrity)…"
(cd "$DESK" && node scripts/pack-app.mjs pack "$RES" "$APP" && node scripts/pack-app.mjs verify "$RES" "$APP")
[ -f "$RES/app.asar" ] && [ ! -d "$RES/app" ] || { echo "app.asar absent ou Resources/app encore là : build arrêté"; exit 1; }

# Developer ID when the keychain allows it (Terminal on the Mac): permissions then survive
# rebuilds. Over SSH the keychain refuses: ad hoc instead.
SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk '/Developer ID Application/ {print $2; exit}')"
if [ -z "$SIGN_ID" ] || ! codesign --force --deep -s "$SIGN_ID" "$APP" 2>/dev/null; then
  echo "Signature ad hoc (Developer ID indisponible ici)"
  codesign --force --deep -s - "$APP"
fi
echo "✅ $APP ($BUILD)"

[ "${1:-}" = "--no-install" ] && exit 0

echo "3. Installation…"
# Stop the running copies (SIGTERM, then SIGKILL for one that ignores it).
stop() {
  for p in $(pgrep -f "$1"); do kill "$p" 2>/dev/null || true; done
  sleep 2
  for p in $(pgrep -f "$1"); do kill -9 "$p" 2>/dev/null || true; done
}
stop "KaonaSpeechMac"
stop "Kaona Speech.app/Contents/MacOS/Electron"
stop "engine.macos.run"
rm -rf "/Applications/Kaona Speech.app"
cp -R "$APP" "/Applications/Kaona Speech.app"
open "/Applications/Kaona Speech.app"
echo "✅ /Applications/Kaona Speech.app"
