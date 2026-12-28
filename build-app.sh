#!/bin/bash
# Compila o Nevasca e monta o Nevasca.app (assinatura ad-hoc) em ./build
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/Nevasca"

APP="build/Nevasca.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Nevasca"
cp Resources/Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" >/dev/null

echo "✅ Pronto: $APP"
echo "   Abrir:     open $APP"
echo "   Instalar:  cp -R $APP /Applications/"
