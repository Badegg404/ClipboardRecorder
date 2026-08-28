#!/bin/bash
# 打包发布 zip 并输出 sha256（配合 appcast.json 使用）
# 用法：./scripts/make-upload-zip.sh   （先 ./scripts/build.sh）
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if [ ! -d "$ROOT/build/ClipboardRecorder.app" ]; then
  echo "请先运行 ./scripts/build.sh"; exit 1
fi
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$ROOT/build/ClipboardRecorder.app/Contents/Info.plist")
ZIP="$ROOT/build/ClipboardRecorder-${VERSION}.zip"
rm -f "$ZIP"
(cd "$ROOT/build" && zip -qry "$ZIP" ClipboardRecorder.app)
SHA=$(shasum -a 256 "$ZIP" | awk '{print $1}')
echo "✅ 发布包：$ZIP"
echo "   sha256：$SHA"
echo ""
echo "使用方法："
echo "  1. 把 zip 上传到 GitHub Release（或任意 HTTPS 静态托管）"
echo "  2. 把 appcast.json 里 url/sha256/version 填好，上传到可访问的 HTTPS 地址"
echo "  3. 在 App 设置 → 更新 中填写 appcast.json 地址"
