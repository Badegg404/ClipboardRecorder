#!/bin/bash
# 运行全部测试：逻辑测试 + 冒烟测试（真实剪贴板）+ App 启动冒烟
# 用法：./scripts/test.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
MC="$ROOT/build/module-cache"
mkdir -p "$ROOT/build" "$MC"
FAIL=0

run_binary() {
  local name="$1"; shift
  local out="$ROOT/build/$name"
  echo ""
  echo "== 编译 $name =="
  if ! swiftc -module-cache-path "$MC" -o "$out" "$@"; then
    echo "❌ 编译失败：$name"; FAIL=1; return 1
  fi
  codesign --force -s - "$out" 2>/dev/null || true
  echo "== 运行 $name =="
  if ! "$out"; then FAIL=1; fi
}

CORE=()
while IFS= read -r f; do CORE+=("$f"); done < <(find "$ROOT/Sources/Core" -name '*.swift')
SHARED=()
while IFS= read -r f; do SHARED+=("$f"); done < <(find "$ROOT/Sources/Shared" -name '*.swift')
SUITES=()
while IFS= read -r f; do SUITES+=("$f"); done < <(find "$ROOT/Tests/Suites" -name '*.swift')

run_binary LogicTests \
  "${CORE[@]}" \
  "$ROOT/Sources/Shared/Util.swift" \
  "$ROOT/Sources/App/Updater.swift" \
  "$ROOT/Tests/Support.swift" \
  "${SUITES[@]}" \
  "$ROOT/Tests/Logic/main.swift"

run_binary SmokeTests \
  "${CORE[@]}" "${SHARED[@]}" \
  "$ROOT/Sources/App/ClipboardMonitor.swift" \
  "$ROOT/Tests/Support.swift" \
  "$ROOT/Tests/Smoke/SmokeSuite.swift" \
  "$ROOT/Tests/Smoke/main.swift"

echo ""
echo "== App 启动冒烟（open + pgrep 存活 4 秒） =="
if "$ROOT/scripts/build.sh" > /dev/null 2>&1; then
  # 先停掉可能已运行的实例（单实例保护），再以 open 方式启动（必须走 launchd，直跑二进制无窗口服务会退出）
  killall ClipboardRecorder 2>/dev/null || true
  sleep 1
  CLIP_NO_AUTOUPDATE=1 CLIP_SKIP_SINGLE_INSTANCE=1 open "$ROOT/build/ClipboardRecorder.app"
  sleep 4
  if pgrep -x ClipboardRecorder > /dev/null 2>&1; then
    echo "  ✓ App 正常启动并保持运行（open + pgrep）"
    killall ClipboardRecorder 2>/dev/null || true
  else
    echo "  ✗ App 启动后未存活"
    FAIL=1
  fi
else
  echo "  ✗ App 构建失败"
  FAIL=1
fi

echo ""
if [ "$FAIL" -eq 0 ]; then
  echo "✅ 全部测试通过"
else
  echo "❌ 存在失败项"
  exit 1
fi
