#!/usr/bin/env bash
# 一键同步上游 zyfzsi/NinebotDash（0 Token 常规跟版脚本）
# 用法：./Tools/sync_upstream.sh [--merge]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

MODE="${1:---rebase}"
BRANCH="$(git rev-parse --abbrev-ref HEAD)"
if [[ "$BRANCH" != "custom" ]]; then
  echo "⚠️  当前不在 custom 分支（当前：$BRANCH），请先 git checkout custom"
  exit 1
fi

if [[ -n "$(git status --porcelain)" ]]; then
  echo "⚠️  工作区有未提交改动，请先 commit 或 stash 后再同步"
  exit 1
fi

echo "==> 1/5 拉取 upstream/main..."
git fetch upstream main

BEHIND="$(git rev-list --count HEAD..upstream/main)"
if [[ "$BEHIND" == "0" ]]; then
  echo "✅ 已经是最新上游，无需同步。"
  exit 0
fi

echo "==> 上游新增 $BEHIND 个提交："
git log --oneline -n 20 HEAD..upstream/main

echo "==> 2/5 同步 upstream/main ($MODE)..."
set +e
if [[ "$MODE" == "--merge" ]]; then
  git merge --no-edit upstream/main
else
  git rebase upstream/main
fi
SYNC_STATUS=$?
set -e

if [[ $SYNC_STATUS -ne 0 ]]; then
  echo ""
  echo "❌ 发生冲突，请仅将以下冲突文件列表交给 AI 处理："
  git diff --name-only --diff-filter=U
  echo ""
  echo "查看冲突上下文命令：git diff --diff-filter=U"
  exit 2
fi

echo "==> 3/5 同步单一真源主题与 Xcode 工程..."
python3 Tools/sync_themes.py
python3 Tools/generate_xcodeproj.py

echo "==> 4/5 跑 iOS Core 单测..."
CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache \
SWIFTPM_MODULECACHE_OVERRIDE=/tmp/swift-module-cache \
swift test --disable-sandbox 2>&1 | tail -n 20

echo "==> 5/5 同步完成！"
echo "如一切正常，执行 git push origin custom --force-with-lease 触发发包。"
