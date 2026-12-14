#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="Kaona Speech"
APP_BUNDLE="$SCRIPT_DIR/build/$APP_NAME.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RESOURCES_DIR="$CONTENTS/Resources"

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

# Create Info.plist
cat > "$CONTENTS/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDisplayName</key>
    <string>Kaona Speech</string>
    <key>CFBundleExecutable</key>
    <string>KaonaSpeechMac</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>fr.lucasmoreau.kaonaspeech.mac</string>
    <key>CFBundleName</key>
    <string>Kaona Speech</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>2.1.0</string>
    <key>CFBundleVersion</key>
    <string>3</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>Kaona Speech utilise le microphone pour la dictée vocale instantanée et le nettoyage IA.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>Kaona Speech transcrit votre voix directement sur ce Mac, sans l'envoyer sur Internet.</string>
</dict>
</plist>
EOF

# Copy menu-bar orb sprite & generate AppIcon.icns from official unified icon
ORB_PNG="$SCRIPT_DIR/orb-soft.png"
if [ -f "$ORB_PNG" ]; then
    cp "$ORB_PNG" "$RESOURCES_DIR/orb-soft.png"
fi
if [ -f "$SCRIPT_DIR/icon.icns" ]; then
    cp "$SCRIPT_DIR/icon.icns" "$RESOURCES_DIR/AppIcon.icns"
elif [ -f "$SCRIPT_DIR/icon-mac.png" ]; then
    ICONSET="$SCRIPT_DIR/build/AppIcon.iconset"
    rm -rf "$ICONSET"
    mkdir -p "$ICONSET"
    sips -z 16 16     "$SCRIPT_DIR/icon-mac.png" --out "$ICONSET/icon_16x16.png" >/dev/null
    sips -z 32 32     "$SCRIPT_DIR/icon-mac.png" --out "$ICONSET/icon_16x16@2x.png" >/dev/null
    sips -z 32 32     "$SCRIPT_DIR/icon-mac.png" --out "$ICONSET/icon_32x32.png" >/dev/null
    sips -z 64 64     "$SCRIPT_DIR/icon-mac.png" --out "$ICONSET/icon_32x32@2x.png" >/dev/null
    sips -z 128 128   "$SCRIPT_DIR/icon-mac.png" --out "$ICONSET/icon_128x128.png" >/dev/null
    sips -z 256 256   "$SCRIPT_DIR/icon-mac.png" --out "$ICONSET/icon_128x128@2x.png" >/dev/null
    sips -z 256 256   "$SCRIPT_DIR/icon-mac.png" --out "$ICONSET/icon_256x256.png" >/dev/null
    sips -z 512 512   "$SCRIPT_DIR/icon-mac.png" --out "$ICONSET/icon_256x256@2x.png" >/dev/null
    sips -z 512 512   "$SCRIPT_DIR/icon-mac.png" --out "$ICONSET/icon_512x512.png" >/dev/null
    sips -z 1024 1024 "$SCRIPT_DIR/icon-mac.png" --out "$ICONSET/icon_512x512@2x.png" >/dev/null
    iconutil -c icns "$ICONSET" -o "$RESOURCES_DIR/AppIcon.icns"
    rm -rf "$ICONSET"
fi

echo "Compiling Kaona Speech for macOS (arm64)..."
# With several files, top-level code (app.run()) is only allowed in main.swift.
cp "$SCRIPT_DIR/KaonaSpeechMac.swift" "$SCRIPT_DIR/build/main.swift"
swiftc "$SCRIPT_DIR/build/main.swift" "$SCRIPT_DIR/LocalTranscriber.swift" \
    -O \
    -framework Cocoa \
    -framework AVFoundation \
    -framework Speech \
    -framework ApplicationServices \
    -o "$MACOS_DIR/KaonaSpeechMac"

# Developer ID when the keychain allows it (a Terminal session on the Mac): macOS then
# keeps the Accessibility / Microphone permissions from one build to the next. Over SSH
# the keychain refuses, and an ad hoc signature (permissions asked again) is used.
SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk '/Developer ID Application/ {print $2; exit}')"
if [ -z "$SIGN_ID" ] || ! codesign --force --deep --sign "$SIGN_ID" "$APP_BUNDLE" 2>/dev/null; then
    echo "Signature ad hoc (Developer ID indisponible ici)"
    codesign --force --deep --sign - "$APP_BUNDLE"
fi
# Replace (cp -R onto an existing bundle would nest the new one inside it), and
# restart the running copy so the new version is the one listening.
WAS_RUNNING=0
pgrep -xq KaonaSpeechMac && WAS_RUNNING=1 && pkill -x KaonaSpeechMac && sleep 1
rm -rf "/Applications/$APP_NAME.app"
cp -R "$APP_BUNDLE" "/Applications/$APP_NAME.app"
[ "$WAS_RUNNING" = 1 ] && open "/Applications/$APP_NAME.app"
echo "✅ Built $APP_BUNDLE and installed to /Applications/$APP_NAME.app"
