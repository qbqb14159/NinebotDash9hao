#!/usr/bin/env bash
# 一键同步上游 zyfzsi/NinebotDash（0 Token 常规跟版脚本）
# 用法：
#   ./Tools/sync_upstream.sh                # 默认 merge upstream/main
#   ./Tools/sync_upstream.sh v1.6.9         # 隔离拉取并 merge 上游指定 Release tag（避免本地 tag 冲突）
#   ./Tools/sync_upstream.sh --rebase       # 使用 rebase 模式同步 upstream/main
#   ./Tools/sync_upstream.sh v1.6.9 --merge # 指定 tag + merge 模式
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

MODE="--merge"
TARGET_TAG=""

for arg in "$@"; do
  case "$arg" in
    --merge|--rebase)
      MODE="$arg"
      ;;
    -h|--help)
      sed -n '2,7p' "$0"
      exit 0
      ;;
    *)
      TARGET_TAG="$arg"
      ;;
  esac
done

BRANCH="$(git rev-parse --abbrev-ref HEAD)"
if [[ "$BRANCH" != "custom" ]]; then
  echo "⚠️  当前不在 custom 分支（当前：$BRANCH），请先 git checkout custom"
  exit 1
fi

if [[ -n "$(git status --porcelain)" ]]; then
  echo "⚠️  工作区有未提交改动，请先 commit 或 stash 后再同步"
  exit 1
fi

if [[ -n "$TARGET_TAG" ]]; then
  TARGET_REF="refs/remotes/upstream/tags/${TARGET_TAG}"
  echo "==> 1/6 隔离拉取上游 tag ${TARGET_TAG}（不覆盖本地 tags）..."
  git fetch --no-tags upstream "refs/tags/${TARGET_TAG}:${TARGET_REF}"
else
  TARGET_REF="upstream/main"
  echo "==> 1/6 拉取 upstream/main..."
  git fetch --no-tags upstream main
fi

BEHIND="$(git rev-list --count "HEAD..${TARGET_REF}")"
if [[ "$BEHIND" == "0" ]]; then
  echo "✅ 已经包含 ${TARGET_REF} 的全部提交，无需同步。"
  exit 0
fi

echo "==> 上游新增 $BEHIND 个提交："
git log --oneline -n 20 "HEAD..${TARGET_REF}"

echo "==> 2/6 同步 ${TARGET_REF} ($MODE)..."
set +e
if [[ "$MODE" == "--merge" ]]; then
  git merge --no-edit "$TARGET_REF"
else
  git rebase "$TARGET_REF"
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

echo "==> 3/6 同步单一真源主题、What's New 与 Xcode 工程..."
python3 Tools/sync_themes.py
python3 Tools/sync_themes.py --check
if [[ -f "Tools/sync_whats_new.py" ]]; then
  python3 Tools/sync_whats_new.py --check
fi
python3 Tools/generate_xcodeproj.py

echo "==> 4/6 跑 iOS Core 自检与单测..."
swift run NinebotDashPreview --self-test | tail -n 10
swift test | tail -n 20

echo "==> 5/6 跑 Android 单测..."
if [[ -z "${JAVA_HOME:-}" && -d "/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home" ]]; then
  export JAVA_HOME="/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home"
fi
if [[ -z "${ANDROID_HOME:-}" && -d "${HOME}/Library/Android/sdk" ]]; then
  export ANDROID_HOME="${HOME}/Library/Android/sdk"
fi

if [[ -x "AndroidApp/gradlew" && -n "${ANDROID_HOME:-}" ]]; then
  (cd AndroidApp && ./gradlew :core:test :app:testDebugUnitTest --console=plain) | tail -n 20
else
  echo "⚠️  跳过 Android 单测（未检测到 ANDROID_HOME 或 AndroidApp/gradlew）。"
fi

echo "==> 6/6 同步完成！"
if [[ "$MODE" == "--rebase" ]]; then
  echo "确认无误后执行：git push origin custom --force-with-lease"
else
  echo "确认无误后执行：git push origin custom"
fi
echo "提示：GitHub Actions 已设为手动触发（workflow_dispatch），不会在 push 时自动构建。"
