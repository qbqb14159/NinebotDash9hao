#!/usr/bin/env bash
# Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
# SPDX-License-Identifier: GPL-3.0-only
#
# 0-Token 自动合并、验收、双端单测与全自动 GitHub Release 发版闭环脚本。
#
# 用法:
#   Tools/auto_release.sh <upstream_tag> [--dry-run] [--release-mode full|push-only]
#
# 退出码:
#   0  成功（--dry-run 演练成功并已还原现场 / 正式模式已完成 push + 发版）
#   1  前置检查失败（分支不对、工作区不干净、参数错误）
#   2  git merge 存在冲突（已自动 git merge --abort，输出冲突文件清单）
#   3  同步脚本 / 不变量校验 / 双端单测失败（已自动 git reset --hard 回滚）
#   4  push 或 GitHub Release 触发失败

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
FORK_REPO="qbqb14159/NinebotDash9hao"

UPSTREAM_TAG=""
DRY_RUN=0
# 默认模式：全自动 push 并发布 GitHub Release（可切换为 push-only）
RELEASE_MODE="${NINEBOTDASH_RELEASE_MODE:-full}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --release-mode)
      RELEASE_MODE="${2:-full}"
      shift 2
      ;;
    -h|--help)
      echo "Usage: $0 <upstream_tag> [--dry-run] [--release-mode full|push-only]"
      exit 0
      ;;
    *)
      if [[ -z "$UPSTREAM_TAG" ]]; then
        UPSTREAM_TAG="$1"
      else
        echo "[ERROR] 未知参数: $1" >&2
        exit 1
      fi
      shift
      ;;
  esac
done

if [[ -z "$UPSTREAM_TAG" ]]; then
  echo "[ERROR] 缺少必填参数 <upstream_tag>，例如: $0 v1.7.1 --dry-run" >&2
  exit 1
fi

cd "$REPO_ROOT"

LOG_FILE="$(mktemp "${TMPDIR:-/tmp}/ninebotdash-auto-release.XXXXXX.log")"
cleanup_log() {
  rm -f "$LOG_FILE"
}
trap cleanup_log EXIT

log() {
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" | tee -a "$LOG_FILE"
}

# 自动探测 Java 21（即使外部 JAVA_HOME 指向非 21 版本，也优先切到本机 JDK 21）
is_java21() {
  local jhome="$1"
  [[ -x "$jhome/bin/java" ]] && "$jhome/bin/java" -version 2>&1 | grep -q 'version "21\.'
}

if [[ -z "${JAVA_HOME:-}" ]] || ! is_java21 "$JAVA_HOME"; then
  for candidate in \
    "/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home" \
    "/opt/homebrew/opt/openjdk@21" \
    "/Applications/Android Studio.app/Contents/jbr/Contents/Home" \
    "/usr/local/opt/openjdk@21"; do
    if is_java21 "$candidate"; then
      export JAVA_HOME="$candidate"
      export PATH="$JAVA_HOME/bin:$PATH"
      break
    fi
  done
fi

if [[ -z "${ANDROID_HOME:-}" ]]; then
  if [[ -d "$HOME/Library/Android/sdk" ]]; then
    export ANDROID_HOME="$HOME/Library/Android/sdk"
  fi
fi

GH_BIN="${GH_BIN:-$(command -v gh || echo /opt/homebrew/bin/gh)}"

# 1. 前置检查：必须在 custom 分支且工作区干净
CURRENT_BRANCH="$(git rev-parse --abbrev-ref HEAD)"
if [[ "$CURRENT_BRANCH" != "custom" ]]; then
  echo "[ERROR] 当前分支为 '$CURRENT_BRANCH'，必须在 'custom' 分支执行 auto_release.sh" >&2
  exit 1
fi

if [[ -n "$(git status --porcelain)" ]]; then
  echo "[ERROR] 工作区存在未提交改动，请先提交或清理后再执行 auto_release.sh" >&2
  git status -sb >&2
  exit 1
fi

PRE_MERGE_HEAD="$(git rev-parse HEAD)"
log "开始 0-Token 自动同步流程: tag=$UPSTREAM_TAG mode=$RELEASE_MODE dry_run=$DRY_RUN base=$PRE_MERGE_HEAD"

rollback_to_pre_merge() {
  local reason="$1"
  log "[ROLLBACK] $reason -> 重置到 $PRE_MERGE_HEAD"
  git merge --abort >/dev/null 2>&1 || true
  git reset --hard "$PRE_MERGE_HEAD" >/dev/null 2>&1 || true
  git clean -fd >/dev/null 2>&1 || true
  echo "----- 最后 40 行错误日志 -----" >&2
  tail -n 40 "$LOG_FILE" >&2
}

run_step() {
  local desc="$1"
  shift
  log "[STEP] $desc"
  if ! "$@" >>"$LOG_FILE" 2>&1; then
    rollback_to_pre_merge "步骤失败: $desc"
    exit 3
  fi
  log "[OK] $desc"
}

# 2. 隔离 fetch 上游 tag（绝不污染本地 refs/tags/<tag>）
UPSTREAM_REF="refs/remotes/upstream/tags/${UPSTREAM_TAG}"
log "[STEP] 隔离 fetch 上游 tag: $UPSTREAM_TAG"
if ! git fetch upstream --no-tags "+refs/heads/main:refs/remotes/upstream/main" "+refs/tags/${UPSTREAM_TAG}:${UPSTREAM_REF}" >>"$LOG_FILE" 2>&1; then
  log "[WARN] 远端 fetch 失败，尝试检查本地已缓存的 ${UPSTREAM_REF}"
  if ! git rev-parse --verify "$UPSTREAM_REF" >/dev/null 2>&1; then
    echo "[ERROR] 无法获取上游 tag ${UPSTREAM_TAG}" >&2
    tail -n 40 "$LOG_FILE" >&2
    exit 1
  fi
fi

# 3. 执行合并（仅当存在非白名单文件冲突时 abort 并退出码 2；pbxproj 与 RELEASE_NOTES.md 自动处理）
log "[STEP] git merge --no-edit ${UPSTREAM_REF}"
if ! git merge --no-edit "$UPSTREAM_REF" >>"$LOG_FILE" 2>&1; then
  CONFLICTS="$(git diff --name-only --diff-filter=U || true)"
  BLOCKING_CONFLICTS=""
  while IFS= read -r f; do
    [[ -z "$f" ]] && continue
    case "$f" in
      NinebotDash.xcodeproj/project.pbxproj|RELEASE_NOTES.md)
        ;;
      *)
        BLOCKING_CONFLICTS+="${f}"$'\n'
        ;;
    esac
  done <<< "$CONFLICTS"

  if [[ -z "$CONFLICTS" || -n "$BLOCKING_CONFLICTS" ]]; then
    git merge --abort >/dev/null 2>&1 || true
    echo "[CONFLICT] 合并上游 ${UPSTREAM_TAG} 存在代码/配置冲突，已自动 abort：" >&2
    if [[ -n "$BLOCKING_CONFLICTS" ]]; then
      printf '%s' "$BLOCKING_CONFLICTS" >&2
    elif [[ -n "$CONFLICTS" ]]; then
      echo "$CONFLICTS" >&2
    fi
    exit 2
  fi

  log "[AUTO-RESOLVE] 仅检测到可自动处理的生成物/说明文件冲突，正在自动解决"
  while IFS= read -r f; do
    [[ -z "$f" ]] && continue
    git checkout --theirs -- "$f" >>"$LOG_FILE" 2>&1
    if [[ "$f" == "RELEASE_NOTES.md" ]]; then
      python3 -c '
from pathlib import Path
p = Path("RELEASE_NOTES.md")
text = p.read_text(encoding="utf-8")
text = text.replace("NinebotDash-", "NinebotDash9hao-")
p.write_text(text, encoding="utf-8")
' >>"$LOG_FILE" 2>&1
    fi
    git add -- "$f" >>"$LOG_FILE" 2>&1
  done <<< "$CONFLICTS"

  if ! git commit --no-edit >>"$LOG_FILE" 2>&1; then
    rollback_to_pre_merge "自动解决生成物冲突后提交失败"
    exit 3
  fi
  log "[OK] 已自动解决生成物/说明文件冲突并完成合并"
fi

# 4. 同步主题、重新生成 Xcode 工程、执行机器硬核不变量验收
run_step "python3 Tools/sync_themes.py" python3 Tools/sync_themes.py
run_step "python3 Tools/generate_xcodeproj.py" python3 Tools/generate_xcodeproj.py
run_step "python3 Tools/verify_fork_invariants.py" python3 Tools/verify_fork_invariants.py

# 5. 双端全量单测
run_step "swift test" swift test
run_step "Android :core:test :app:testDebugUnitTest" \
  "$REPO_ROOT/AndroidApp/gradlew" -p "$REPO_ROOT/AndroidApp" :core:test :app:testDebugUnitTest

# Dry-run 模式到此完成全链路验证并自动还原现场
if [[ "$DRY_RUN" -eq 1 ]]; then
  log "[DRY-RUN] 合并预演、不变量验收与双端单测全部通过，正在还原仓库到 $PRE_MERGE_HEAD"
  git reset --hard "$PRE_MERGE_HEAD" >/dev/null 2>&1 || true
  git clean -fd >/dev/null 2>&1 || true
  log "[DRY-RUN OK] 全链路闭环演练通过 (tag=${UPSTREAM_TAG})"
  exit 0
fi

# 6. 自动在 CHANGELOG.md 顶部插入标准同步记录并提交
TODAY_STR="$(date '+%Y-%m-%d')"
python3 - "$REPO_ROOT/CHANGELOG.md" "$UPSTREAM_TAG" "$TODAY_STR" <<'PY'
import sys
from pathlib import Path

changelog_path = Path(sys.argv[1])
tag = sys.argv[2]
today = sys.argv[3]

text = changelog_path.read_text(encoding="utf-8") if changelog_path.exists() else "# Changelog\n\n"
header = f"## [{tag}] - {today} (0-Token 自动同步)"
if f"## [{tag}]" not in text:
    entry = (
        f"{header}\n\n"
        f"- 0-Token 自动合并上游 `zyfzsi/NinebotDash` `{tag}` 到 `custom` 分支。\n"
        f"- 自动通过 `sync_themes.py`、`generate_xcodeproj.py`、`verify_fork_invariants.py` 与双端单测验收。\n\n"
    )
    lines = text.splitlines(keepends=True)
    if lines and lines[0].startswith("# "):
        insert_idx = 1
        while insert_idx < len(lines) and lines[insert_idx].strip() == "":
            insert_idx += 1
        new_text = "".join(lines[:insert_idx]) + "\n" + entry + "".join(lines[insert_idx:])
    else:
        new_text = "# Changelog\n\n" + entry + text
    changelog_path.write_text(new_text, encoding="utf-8")
PY

if [[ -n "$(git status --porcelain)" ]]; then
  git add -A
  git commit -m "chore(release): 0-token sync upstream ${UPSTREAM_TAG}" >>"$LOG_FILE" 2>&1 || {
    rollback_to_pre_merge "自动提交同步记录失败"
    exit 3
  }
fi

# 7. 推送到 origin/custom 并按模式执行全自动发布
log "[STEP] git push origin custom"
if ! git push origin custom >>"$LOG_FILE" 2>&1; then
  echo "[ERROR] git push origin custom 失败" >&2
  tail -n 40 "$LOG_FILE" >&2
  exit 4
fi

PUBLISH_RELEASE_FLAG="false"
if [[ "$RELEASE_MODE" == "full" ]]; then
  PUBLISH_RELEASE_FLAG="true"
fi

# 本地构建 Android Release APK（可选产物留存到 dist/）
log "[STEP] 本地构建 Android Release APK"
if "$REPO_ROOT/AndroidApp/gradlew" -p "$REPO_ROOT/AndroidApp" :app:assembleRelease >>"$LOG_FILE" 2>&1; then
  APK_PATH="$(find "$REPO_ROOT/AndroidApp/app/build/outputs/apk/release" -name '*.apk' | head -n 1 || true)"
  if [[ -n "$APK_PATH" ]]; then
    mkdir -p "$REPO_ROOT/dist"
    cp "$APK_PATH" "$REPO_ROOT/dist/NinebotDash9hao-${UPSTREAM_TAG}-release.apk"
    log "[OK] 本地 Android Release APK 已输出: dist/NinebotDash9hao-${UPSTREAM_TAG}-release.apk"
  fi
else
  log "[WARN] 本地 Android Release APK 构建失败（将依赖 GitHub Actions 云端构建上传）"
fi

# 触发 GitHub Actions 双端构建与自动发版 (iOS IPA + Android APK -> GitHub Release)
if [[ -x "$GH_BIN" ]]; then
  log "[STEP] 触发 GitHub Workflow build-ios-ipa.yml (release_tag=${UPSTREAM_TAG}, publish_release=${PUBLISH_RELEASE_FLAG})"
  if ! "$GH_BIN" workflow run build-ios-ipa.yml \
    --repo "$FORK_REPO" \
    --ref custom \
    -f "release_tag=${UPSTREAM_TAG}" \
    -f "publish_release=${PUBLISH_RELEASE_FLAG}" >>"$LOG_FILE" 2>&1; then
    echo "[ERROR] 触发 GitHub Workflow 失败" >&2
    tail -n 40 "$LOG_FILE" >&2
    exit 4
  fi
  log "[OK] 已触发全自动构建与发版工作流: https://github.com/${FORK_REPO}/releases/tag/${UPSTREAM_TAG}"
else
  echo "[ERROR] 未找到 gh CLI，无法触发 GitHub Release 发版" >&2
  exit 4
fi

log "[SUCCESS] NinebotDash9hao ${UPSTREAM_TAG} 0-Token 自动同步与发版流程已启动"
echo "RELEASE_URL=https://github.com/${FORK_REPO}/releases/tag/${UPSTREAM_TAG}"
exit 0
