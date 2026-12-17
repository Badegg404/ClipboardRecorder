#!/bin/bash
# 构建 剪贴簿.app（无需 Xcode，直接 swiftc）
# 用法：./scripts/build.sh
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

APP_NAME="剪贴簿"
APP="$ROOT/build/$APP_NAME.app"
BIN="$APP/Contents/MacOS/ClipboardRecorder"
MC="$ROOT/build/module-cache"
# 版本号由仓库根部 VERSION / BUILD_NUMBER 驱动（发布脚本自动递增）
APP_VERSION="${APP_VERSION:-$(tr -d '[:space:]' < "$ROOT/VERSION" 2>/dev/null || echo 1.0.2)}"
APP_BUILD="${APP_BUILD:-$(tr -d '[:space:]' < "$ROOT/BUILD_NUMBER" 2>/dev/null || echo 1)}"
# 清理旧名称应用包，避免 Finder 中出现多个应用
rm -rf "$ROOT/build/ClipboardRecorder.app" "$ROOT/build/剪贴板记录器.app"
mkdir -p "$(dirname "$BIN")" "$APP/Contents/Resources" "$MC"

echo "== 编译（swiftc + macOS SDK） =="
SOURCES=()
while IFS= read -r f; do SOURCES+=("$f"); done < <(find "$ROOT/Sources" -name '*.swift')
# 显式指定 deployment target（macOS 13+），避免 SDK 默认目标导致老系统运行崩溃
swiftc -module-cache-path "$MC" -target arm64-apple-macos13.0 "${SOURCES[@]}" -o "$BIN"

echo "== 写 Info.plist =="
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>剪贴簿</string>
    <key>CFBundleDisplayName</key><string>剪贴簿</string>
    <key>CFBundleIdentifier</key><string>com.clipboardrecorder.app</string>
    <key>CFBundleExecutable</key><string>ClipboardRecorder</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${APP_VERSION}</string>
    <key>CFBundleVersion</key><string>${APP_BUILD}</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>NSHumanReadableCopyright</key><string>剪贴簿</string>
</dict>
</plist>
PLIST

echo "== 应用图标 =="
mkdir -p "$APP/Contents/Resources"
# 图标 iconset 固化在 Resources/AppIcon.iconset（不依赖 /tmp 临时素材，任何机器都能复现构建）
ICONSET="$ROOT/Resources/AppIcon.iconset"
if [ ! -d "$ICONSET" ]; then
    echo "缺少图标资源：$ICONSET"
    exit 1
fi
# 清理历史图标（时间戳命名会累积，避免撑大发布包；glob 不可放在引号内）
rm -f "$APP"/Contents/Resources/AppIcon_*.icns
# 每次构建用不同的文件名（突破 macOS 缓存）
ICON_NAME="AppIcon_$(date +%s)"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/$ICON_NAME.icns"
# 更新 Info.plist 引用新图标
plutil -replace CFBundleIconFile -string "$ICON_NAME" "$APP/Contents/Info.plist"

# 优先使用持久自签名证书：designated requirement 绑定证书而非逐次变化的 cdhash，
# 让屏幕录制等 TCC 权限在后续更新替换应用后继续有效；证书缺失时才用 ad-hoc
SIGN_KC="$HOME/.dsh/ClipboardRecorder.keychain-db"
SIGN_PASS_FILE="$HOME/.dsh/clipboard-signing-password"
SIGN_ID_FILE="$HOME/.dsh/clipboard-signing-identity"
if [ -f "$SIGN_KC" ] && [ -f "$SIGN_PASS_FILE" ] && [ -f "$SIGN_ID_FILE" ]; then
    echo "== 持久证书签名（保留 TCC 权限） =="
    security unlock-keychain -p "$(tr -d '\r\n' < "$SIGN_PASS_FILE")" "$SIGN_KC" >/dev/null 2>&1 || true
    codesign --force --deep --timestamp=none --keychain "$SIGN_KC" \
        --sign "$(tr -d '\r\n' < "$SIGN_ID_FILE")" "$APP"
else
    echo "== ad-hoc 签名（Apple Silicon 必需） =="
    codesign --force -s - "$APP"
fi

echo ""
echo "✅ 构建完成：$APP"
echo "   运行：open $APP"
echo "   应用数据：~/Library/Application Support/ClipboardRecorder/"
