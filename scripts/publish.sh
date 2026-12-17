#!/bin/bash
# 一键发布剪贴簿新版本到 GitHub（更新包 Release + appcast.json）
# 用法：
#   ./scripts/publish.sh
#   ./scripts/publish.sh "更新说明"
#   ./scripts/publish.sh minor "新增功能说明"
#   ./scripts/publish.sh 1.2.0 "更新说明"
#   ./scripts/publish.sh --local 1.1.0 "说明"   # 仅本地构建，不上传
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
exec python3 "$ROOT/scripts/publish.py" "$@"
