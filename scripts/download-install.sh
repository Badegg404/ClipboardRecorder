#!/bin/bash
# 从 GitHub 下载并安装 ClipboardRecorder（供其他 Mac 使用）
# 系统要求：macOS 13+，Apple Silicon（arm64）
# 用法：
#   curl -sSL https://raw.githubusercontent.com/Badegg404/ClipboardRecorder/main/scripts/download-install.sh | bash
set -euo pipefail

OWNER="Badegg404"; REPO="ClipboardRecorder"
APPCAST="https://raw.githubusercontent.com/$OWNER/$REPO/main/appcast.json"
TMP="$(mktemp -d)"
trap "rm -rf $TMP" EXIT

# 系统检查
ARCH="$(uname -m)"
if [ "$ARCH" != "arm64" ]; then
  echo "❌ 当前为 $ARCH，本应用仅支持 Apple Silicon（arm64）。"
  exit 1
fi
OSV=$(sw_vers -productVersion)
MAJOR=${OSV%%.*}
if [ "$MAJOR" -lt 13 ]; then
  echo "❌ 需要 macOS 13 或更高版本（当前 $OSV）。"
  exit 1
fi

echo "== 1/5 读取更新清单 =="
curl -sSL -m 30 -o "$TMP/appcast.json" "$APPCAST"
URL=$(grep -oE "\"url\": *\"[^\"]*\"" "$TMP/appcast.json" | head -1 | cut -d\" -f4)
SHA=$(grep -oE "\"sha256\": *\"[^\"]*\"" "$TMP/appcast.json" | head -1 | cut -d\" -f4)
if [ -z "$URL" ]; then echo "❌ 清单解析失败"; exit 1; fi

echo "== 2/5 下载 $URL =="
curl -sSL -m 300 -o "$TMP/app.zip" "$URL"

if [ -n "$SHA" ]; then
  echo "== 3/5 校验 SHA-256 =="
  echo "$SHA  $TMP/app.zip" | shasum -a 256 -c - || { echo "❌ 校验失败，已中止"; exit 1; }
fi

echo "== 4/5 解压并解除隔离 =="
mkdir -p "$TMP/extract"
ditto -x -k "$TMP/app.zip" "$TMP/extract"
APP_PATH=$(find "$TMP/extract" -maxdepth 1 -name "*.app" | head -1)
if [ -z "$APP_PATH" ]; then echo "❌ 未找到应用包"; exit 1; fi
xattr -dr com.apple.quarantine "$APP_PATH"

echo "== 5/5 安装到 /Applications 并启动 =="
NAME="$(basename "$APP_PATH")"
killall "${NAME%.app}" 2>/dev/null || true
# 通过 osascript 提权（弹管理员密码框），确保能写入 /Applications
if ! osascript -e "do shell script \"rm -rf '/Applications/$NAME' && ditto '$APP_PATH' '/Applications/$NAME'\" with administrator privileges" 2>/dev/null; then
  echo "❌ 安装失败，请手动将 App 拖入 Applications 文件夹。"
  exit 1
fi
echo "✅ 安装完成：/Applications/$NAME"
echo "   注意：此构建为 ad-hoc 签名，仅按需逐次打开；正式对外分发请使用 Developer ID 签名版。"
open "/Applications/$NAME"