#!/bin/bash
set -e
NAME="剪贴板助手"
SRC="$HOME/clipboard-helper/main.swift"
APP="/Applications/$NAME.app"
BUNDLE_ID="com.openmedia.clipboardhelper"

echo "==> 清理旧版本"
rm -rf "$APP"

echo "==> 创建 .app 结构"
mkdir -p "$APP/Contents/MacOS"
mkdir -p "$APP/Contents/Resources"

echo "==> 编译"
swiftc -O "$SRC" -o "$APP/Contents/MacOS/$NAME" \
  -framework AppKit -framework SwiftUI -framework Carbon

echo "==> 写 Info.plist"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$NAME</string>
    <key>CFBundleDisplayName</key><string>$NAME</string>
    <key>CFBundleExecutable</key><string>$NAME</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleVersion</key><string>1.0</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSAppleEventsUsageDescription</key><string>用于自动粘贴所选内容</string>
</dict>
</plist>
PLIST

echo "==> 用固定身份签名(辅助功能权限可永久保留)"
KC="$HOME/Library/Keychains/clipboard-signing.keychain-db"
FP="65ED6B9551B6901970F120C2051A3B0E0EA1D450"
KC_PASS="${CLIPSIGN_PASS:-$(cat "$HOME/clipboard-helper/signing/keychain-pass" 2>/dev/null)}"
security unlock-keychain -p "$KC_PASS" "$KC" 2>/dev/null || true
if codesign --force --deep --identifier "$BUNDLE_ID" --keychain "$KC" -s "$FP" "$APP" 2>/dev/null; then
  echo "    已用固定证书签名"
else
  echo "    ⚠️ 固定证书不可用,回退临时签名(权限将无法跨重编译保留)"
  codesign --force --deep --identifier "$BUNDLE_ID" --sign - "$APP" 2>/dev/null || true
fi
xattr -dr com.apple.quarantine "$APP" 2>/dev/null || true
echo "==> 签名校验"
codesign -d --requirements - "$APP" 2>&1 | grep designated || true

echo "==> 完成: $APP"
