#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"
APP="$ROOT/dist/MouseBridge.app"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/MouseBridge" "$APP/Contents/MacOS/MouseBridge"
chmod +x "$APP/Contents/MacOS/MouseBridge"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>MouseBridge</string>
    <key>CFBundleIdentifier</key>
    <string>local.mousebridge</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>MouseBridge</string>
    <key>CFBundleDisplayName</key>
    <string>键鼠桥</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$VERSION</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>键鼠桥需要连接局域网内的另一台 Mac，用来传输键盘、触控板和鼠标事件。</string>
    <key>NSInputMonitoringUsageDescription</key>
    <string>键鼠桥需要读取 MacBook 的键盘和触控板事件，才能把它们发送给 Mac mini。</string>
</dict>
</plist>
PLIST

SIGN_IDENTITY="${MOUSEBRIDGE_SIGN_IDENTITY:-MouseBridge Local Signing}"
SIGN_KEYCHAIN="${MOUSEBRIDGE_SIGN_KEYCHAIN:-$HOME/Library/Keychains/mousebridge-signing.keychain-db}"
if [ -f "$SIGN_KEYCHAIN" ]; then
    if [ -n "${MOUSEBRIDGE_SIGN_PASSWORD:-}" ]; then
        security unlock-keychain -p "$MOUSEBRIDGE_SIGN_PASSWORD" "$SIGN_KEYCHAIN" >/dev/null
    fi
    /usr/bin/codesign --force --sign "$SIGN_IDENTITY" --keychain "$SIGN_KEYCHAIN" \
        --timestamp=none --identifier local.mousebridge "$APP"
else
    /usr/bin/codesign --force --sign - --identifier local.mousebridge "$APP"
    echo "WARNING: no signing keychain found; ad-hoc signed"
fi
echo "Built: $APP"
