#!/bin/bash
# 制作 macOS DMG 拖拽安装包（无需开发者证书，体面分享）
# 用法：./scripts/make-dmg.sh
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

APP="$ROOT/build/ClipboardRecorder.app"
if [ ! -d "$APP" ]; then
  echo "❌ 未找到 $APP，请先运行 ./scripts/build.sh"
  exit 1
fi

VER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist" 2>/dev/null || echo "1.0")
DMG_NAME="ClipboardRecorder-$VER.dmg"
DMG_PATH="$ROOT/build/$DMG_NAME"
TMP="$(mktemp -d)"
trap "rm -rf $TMP" EXIT

echo "== 制作 DMG：$DMG_NAME =="
ditto "$APP" "$TMP/ClipboardRecorder.app"
ln -s /Applications "$TMP/Applications"

if [ -f "$DMG_PATH" ]; then rm "$DMG_PATH"; fi
hdiutil create -fs HFS+ -format UDZO -srcfolder "$TMP" -volname "ClipboardRecorder $VER" "$DMG_PATH" > /dev/null
echo "✅ DMG 已生成：$DMG_PATH"
echo "   大小：$(du -h "$DMG_PATH" | cut -f1)"
echo "   用法：打开 DMG，将 ClipboardRecorder 拖入 Applications 文件夹。"