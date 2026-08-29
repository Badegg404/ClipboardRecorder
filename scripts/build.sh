#!/bin/bash
# 构建 ClipboardRecorder.app（无需 Xcode，直接 swiftc）
# 用法：./scripts/build.sh
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

APP="$ROOT/build/ClipboardRecorder.app"
BIN="$APP/Contents/MacOS/ClipboardRecorder"
MC="$ROOT/build/module-cache"
mkdir -p "$(dirname "$BIN")" "$APP/Contents/Resources" "$MC"

echo "== 编译（swiftc + macOS SDK） =="
SOURCES=()
while IFS= read -r f; do SOURCES+=("$f"); done < <(find "$ROOT/Sources" -name '*.swift')
# 显式指定 deployment target（macOS 13+），避免 SDK 默认目标导致老系统运行崩溃
swiftc -module-cache-path "$MC" -target arm64-apple-macos13.0 "${SOURCES[@]}" -o "$BIN"

echo "== 写 Info.plist =="
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>ClipboardRecorder</string>
    <key>CFBundleDisplayName</key><string>剪贴板记录器</string>
    <key>CFBundleIdentifier</key><string>com.clipboardrecorder.app</string>
    <key>CFBundleExecutable</key><string>ClipboardRecorder</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>NSHumanReadableCopyright</key><string>剪贴板记录器</string>
</dict>
</plist>
PLIST

echo "== 应用图标 =="
mkdir -p "$ROOT/build/AppIcon.iconset" "$APP/Contents/Resources"
# 清理历史图标（时间戳命名会累积，避免撑大发布包；glob 不可放在引号内）
rm -f "$APP"/Contents/Resources/AppIcon_*.icns
swiftc -module-cache-path "$MC" -o "$ROOT/build/make-icon" "$ROOT/scripts/make-icon.swift"
"$ROOT/build/make-icon" "$ROOT/build/AppIcon.iconset"
# 每次构建用不同的文件名（突破 macOS 缓存）
ICON_NAME="AppIcon_$(date +%s)"
iconutil -c icns "$ROOT/build/AppIcon.iconset" -o "$APP/Contents/Resources/$ICON_NAME.icns"
# 更新 Info.plist 引用新图标
plutil -replace CFBundleIconFile -string "$ICON_NAME" "$APP/Contents/Info.plist"

echo "== ad-hoc 签名（Apple Silicon 必需） =="
codesign --force -s - "$APP"

echo ""
echo "✅ 构建完成：$APP"
echo "   运行：open $APP"
echo "   应用数据：~/Library/Application Support/ClipboardRecorder/"
