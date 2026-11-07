#!/bin/bash
# CommandTab.app oluşturur. Kullanım: ./build.sh [--install]
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
APP=build/CommandTab.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
[[ -f Resources/AppIcon.icns ]] || scripts/make_icon.sh
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp .build/release/CommandTab "$APP/Contents/MacOS/CommandTab"
strip -x "$APP/Contents/MacOS/CommandTab"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>local.commandtab</string>
    <key>CFBundleName</key><string>CommandTab</string>
    <key>CFBundleExecutable</key><string>CommandTab</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

# Sabit bir imza kimliği varsa onu kullan (izinler her derlemede sıfırlanmasın), yoksa ad-hoc
IDENTITY="${CODESIGN_IDENTITY:--}"
codesign --force --sign "$IDENTITY" "$APP"
echo "Oluşturuldu: $APP ($(du -sh "$APP" | cut -f1))"

if [[ "${1:-}" == "--install" ]]; then
    pkill -x CommandTab || true
    rm -rf /Applications/CommandTab.app
    cp -R "$APP" /Applications/
    open /Applications/CommandTab.app
    echo "Kuruldu: /Applications/CommandTab.app"
fi
