#!/bin/bash
# 发布流水线骨架：签名（Developer ID + hardened runtime）→ 公证 → 打包 → 生成 appcast.json
# 用法：./scripts/make-release.sh   （需要 Developer ID 证书；替换下方占位符）
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

CERT="Developer ID Application: YOUR NAME (TEAMID)"   # TODO: 替换为你的证书名
NOTARY_PROFILE="CR-notary"                            # TODO: xcrun notarytool store-credentials 创建

echo "== 构建 =="
./scripts/build.sh > /dev/null
APP="$ROOT/build/ClipboardRecorder.app"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")

echo "== 签名（hardened runtime） =="
codesign --force --options runtime --deep --sign "$CERT" "$APP"

echo "== 公证 =="
ZIP="$ROOT/build/ClipboardRecorder-$VERSION.zip"
rm -f "$ZIP"
(cd "$ROOT/build" && zip -qry "$ZIP" ClipboardRecorder.app)
xcrun notarytool submit --wait --keychain-profile "$NOTARY_PROFILE" "$ZIP"
xcrun stapler staple "$APP"

echo "== 重新打包签名产物 + sha256 =="
rm -f "$ZIP"
(cd "$ROOT/build" && zip -qry "$ZIP" ClipboardRecorder.app)
SHA=$(shasum -a 256 "$ZIP" | awk '{print $1}')

echo "== 生成 appcast.json =="
cat > "$ROOT/build/appcast-$VERSION.json" <<JSON
{
  "version": "$VERSION",
  "url": "https://YOUR-HOST/ClipboardRecorder-$VERSION.zip",   # TODO: 替换为实际下载地址
  "sha256": "$SHA",
  "notes": "本次更新内容",
  "minOS": "13.0"
}
JSON

echo "✅ 发布产物：$ZIP"
echo "   appcast：$ROOT/build/appcast-$VERSION.json（上传到 https 后填入 App 设置）"
