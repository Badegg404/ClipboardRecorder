#!/bin/bash
# 一键下载并安装剪贴簿到 /Applications（供其他 Mac 首次安装使用）
# 系统要求：macOS 13+，Apple Silicon（arm64）
# 用法：
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/Badegg404/ClipboardRecorder/main/scripts/download-install.sh)"
set -euo pipefail

OWNER="Badegg404"; REPO="ClipboardRecorder"
APPCAST="https://raw.githubusercontent.com/$OWNER/$REPO/main/appcast.json"
TMP="$(mktemp -d)"
trap "rm -rf $TMP" EXIT

# 自动读取 macOS 系统代理（Clash/Surge 等开启系统代理时，终端里的 curl 不会自动使用）
detect_proxy() {
  local enable host port
  enable=$(scutil --proxy | awk '/HTTPEnable/{print $3; exit}')
  host=$(scutil --proxy | awk '/HTTPProxy/{print $3; exit}')
  port=$(scutil --proxy | awk '/HTTPPort/{print $3; exit}')
  if [ "$enable" = "1" ] && [ -n "$host" ] && [ -n "$port" ]; then
    echo "http://$host:$port"
    return
  fi
  enable=$(scutil --proxy | awk '/SOCKSEnable/{print $3; exit}')
  host=$(scutil --proxy | awk '/SOCKSProxy/{print $3; exit}')
  port=$(scutil --proxy | awk '/SOCKSPort/{print $3; exit}')
  if [ "$enable" = "1" ] && [ -n "$host" ] && [ -n "$port" ]; then
    echo "socks5h://$host:$port"
    return
  fi
}
PROXY="$(detect_proxy || true)"
CURL=(curl -fsSL)
if [ -n "$PROXY" ]; then
  echo "== 检测到系统代理：$PROXY =="
  CURL+=(--proxy "$PROXY")
fi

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
"${CURL[@]}" -m 30 -o "$TMP/appcast.json" "$APPCAST"
URL=$(grep -oE "\"url\": *\"[^\"]*\"" "$TMP/appcast.json" | head -1 | cut -d\" -f4)
SHA=$(grep -oE "\"sha256\": *\"[^\"]*\"" "$TMP/appcast.json" | head -1 | cut -d\" -f4)
if [ -z "$URL" ]; then echo "❌ 清单解析失败"; exit 1; fi

echo "== 2/5 下载 $URL =="
"${CURL[@]}" -m 300 -L -o "$TMP/app.zip" "$URL"

echo "== 3/5 校验 SHA-256 =="
echo "$SHA  $TMP/app.zip" | shasum -a 256 -c - || { echo "❌ 校验失败，已中止"; exit 1; }

echo "== 4/5 解压并解除隔离 =="
mkdir -p "$TMP/extract"
ditto -x -k "$TMP/app.zip" "$TMP/extract"
APP_PATH=$(find "$TMP/extract" -maxdepth 1 -name "*.app" | head -1)
if [ -z "$APP_PATH" ]; then echo "❌ 未找到应用包"; exit 1; fi
xattr -dr com.apple.quarantine "$APP_PATH"

echo "== 5/5 安装到 /Applications 并启动 =="
NAME="$(basename "$APP_PATH")"
killall ClipboardRecorder 2>/dev/null || true
if [ -w /Applications ]; then
  rm -rf "/Applications/$NAME"
  ditto "$APP_PATH" "/Applications/$NAME"
else
  osascript -e "do shell script \"rm -rf '/Applications/$NAME' && ditto '$APP_PATH' '/Applications/$NAME'\" with administrator privileges"
fi
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "/Applications/$NAME" 2>/dev/null || true
echo "✅ 安装完成：/Applications/$NAME"
echo "   以后你这边发布新版本，应用会自动检测并一键升级。"
open "/Applications/$NAME"
