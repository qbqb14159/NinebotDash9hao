#!/usr/bin/env bash
# Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
# SPDX-License-Identifier: GPL-3.0-only
#
# Phase 3 Rev 6 + 方案 A 版本解耦加固版：
# 0-Token 自动合并、独立定制版本规划（Custom/release_version.json）、验收、双端单测与全自动 GitHub Release 发版闭环脚本。
#
# 用法:
#   Tools/auto_release.sh <upstream_tag> [--dry-run] [--push-only] [--release-mode full|push-only] \
#     [--release-tag <tag>] [--effective-build <build>] \
#     [--dispatch-id <id>] [--resume-from-pushed <commit_sha>] [--resume-from-dispatching <commit_sha>]
#   Tools/auto_release.sh --local-bump [--dry-run] [--push-only] [--release-mode full|push-only] \
#     [--release-tag <tag>] [--effective-build <build>] [--dispatch-id <id>]
#
# 模式区分:
#   --local-bump               本地定制独立发版模式：不合并上游，基于 origin/custom 递增 custom_revision 与全局单调 Build。
#   --push-only                Watcher 交接模式：仅合并、验收、推送 origin/custom 并输出 STAGE=pushed，
#                              严禁在 Bash 内触发 workflow（由 Python Watcher 同步落盘 dispatching 后统一调度）。
#   --release-mode push-only   手动/显式仅推送不发版模式：仅合并、验收、推送 origin/custom，不触发远端 workflow。
#   上述两种 push-only 模式均与 --resume-from-pushed / --resume-from-dispatching 互斥。
#
# 退出码:
#   0  成功（--dry-run 演练通过且 0 远端写入 / 正式模式 CI 绿灯且三端统一 Release 资产+SHA256 校验通过 / 幂等短路）
#   1  前置检查失败（参数错误、并发锁冲突、custom 领先 origin/custom 或未知远端落后、无法获取上游 tag）
#   2  git merge 存在非白名单冲突（在临时 worktree 中发生，日常工作区零改动）
#   3  自动解冲突 / 版本规划 / 同步脚本 / 不变量校验 / 缺失 Release 签名配置 / 双端单测 / CHANGELOG 提交失败（日常工作区零改动）
#   4  push 失败、远端 SHA 漂移、CI 触发失败、同一 dispatch_id 重复 Run、CI 失败或 Release 资产不完整
#   5  已推送/已触发 CI，但轮询超时仍在运行（已实时输出 COMMIT_SHA / DISPATCH_ID / WORKFLOW_RUN_ID 供 watcher 续查）

set -euo pipefail

export GIT_TERMINAL_PROMPT=0
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${NINEBOTDASH_REPO_DIR:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FORK_REPO="${NINEBOTDASH_FORK_REPO:-qbqb14159/NinebotDash9hao}"
WORKFLOW_FILE="${NINEBOTDASH_WORKFLOW_FILE:-build-ios-ipa.yml}"
WATCHER_ARTIFACTS_DIR="${WATCHER_ARTIFACTS_DIR:-$HOME/Library/Application Support/NinebotDashWatcher/artifacts}"
LOCK_DIR="${NINEBOTDASH_AUTO_RELEASE_LOCK_DIR:-${TMPDIR:-/tmp}/ninebotdash-auto-release.lock.d}"
CI_POLL_TIMEOUT_SEC="${NINEBOTDASH_CI_POLL_TIMEOUT_SEC:-1200}"
CI_POLL_INTERVAL_SEC="${NINEBOTDASH_CI_POLL_INTERVAL_SEC:-30}"
CI_PER_PAGE="${NINEBOTDASH_CI_PER_PAGE:-100}"
CI_MAX_PAGES="${NINEBOTDASH_CI_MAX_PAGES:-5}"
REQUIRE_RELEASE_SIGNING="${NINEBOTDASH_REQUIRE_RELEASE_SIGNING:-1}"

UPSTREAM_TAG=""
LOCAL_BUMP=0
RELEASE_TAG="${NINEBOTDASH_RELEASE_TAG:-}"
CUSTOM_REVISION=""
EFFECTIVE_BUILD="${NINEBOTDASH_EFFECTIVE_BUILD:-}"
DRY_RUN=0
PUSH_ONLY=0
RELEASE_MODE="${NINEBOTDASH_RELEASE_MODE:-full}"
RELEASE_MODE_EXPLICIT=0
DISPATCH_ID="${NINEBOTDASH_DISPATCH_ID:-}"
RESUME_MODE=""
RESUME_COMMIT_SHA=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --local-bump)
      LOCAL_BUMP=1
      shift
      ;;
    --release-tag)
      RELEASE_TAG="${2:-}"
      shift 2
      ;;
    --effective-build)
      EFFECTIVE_BUILD="${2:-}"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --push-only)
      PUSH_ONLY=1
      shift
      ;;
    --release-mode)
      RELEASE_MODE="${2:-full}"
      RELEASE_MODE_EXPLICIT=1
      shift 2
      ;;
    --dispatch-id)
      DISPATCH_ID="${2:-}"
      shift 2
      ;;
    --resume-from-pushed)
      RESUME_MODE="pushed"
      RESUME_COMMIT_SHA="${2:-}"
      shift 2
      ;;
    --resume-from-dispatching)
      RESUME_MODE="dispatching"
      RESUME_COMMIT_SHA="${2:-}"
      shift 2
      ;;
    -h|--help)
      cat <<EOF
Usage:
  $0 <upstream_tag> [--dry-run] [--push-only] [--release-mode full|push-only] [--release-tag <tag>] [--effective-build <build>] [--dispatch-id <id>] [--resume-from-pushed <sha>] [--resume-from-dispatching <sha>]
  $0 --local-bump [--dry-run] [--push-only] [--release-mode full|push-only] [--release-tag <tag>] [--effective-build <build>] [--dispatch-id <id>]

Modes:
  --local-bump               Local custom release bump (no upstream merge; bumps Custom/release_version.json revision & monotonic build).
  --push-only                Watcher handoff mode: merge/verify/push and emit STAGE=pushed (never dispatches workflow in Bash).
  --release-mode push-only   Manual push-only mode: merge/verify/push without triggering remote workflow.
  Note: Both --push-only and --release-mode push-only are mutually exclusive with --resume-from-pushed / --resume-from-dispatching.
EOF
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

if [[ "$LOCAL_BUMP" -eq 0 && -z "$UPSTREAM_TAG" ]]; then
  echo "[ERROR] 缺少必填参数 <upstream_tag>（或使用 --local-bump），例如: $0 v1.7.1 --dry-run" >&2
  exit 1
fi

if [[ "$LOCAL_BUMP" -eq 1 && -n "$RESUME_MODE" ]]; then
  echo "[ERROR] 参数冲突: --local-bump 与 --resume-from-${RESUME_MODE} 互斥" >&2
  exit 1
fi

if [[ "$RELEASE_MODE" != "full" && "$RELEASE_MODE" != "push-only" ]]; then
  echo "[ERROR] 非法 --release-mode: $RELEASE_MODE (仅支持 full | push-only)" >&2
  exit 1
fi

if [[ -n "$RESUME_MODE" && -z "$RESUME_COMMIT_SHA" ]]; then
  echo "[ERROR] --resume-from-${RESUME_MODE} 需要提供 <commit_sha>" >&2
  exit 1
fi

if [[ "$PUSH_ONLY" -eq 1 && -n "$RESUME_MODE" ]]; then
  echo "[ERROR] 参数冲突: --push-only 与 --resume-from-${RESUME_MODE} 互斥（push-only 模式禁止触发或恢复远端 workflow）" >&2
  exit 1
fi

if [[ "$RELEASE_MODE" == "push-only" && -n "$RESUME_MODE" ]]; then
  echo "[ERROR] 参数冲突: --release-mode push-only 与 --resume-from-${RESUME_MODE} 互斥（push-only 模式禁止触发或恢复远端 workflow）" >&2
  exit 1
fi

if [[ "$PUSH_ONLY" -eq 1 && "$RELEASE_MODE_EXPLICIT" -eq 1 && "$RELEASE_MODE" != "push-only" ]]; then
  echo "[ERROR] 参数冲突: --push-only 与显式 --release-mode ${RELEASE_MODE} 冲突" >&2
  exit 1
fi

LOG_FILE="$(mktemp "${TMPDIR:-/tmp}/ninebotdash-auto-release.log.XXXXXX")"
TMP_WORKTREE=""
LOCK_ACQUIRED=0

cleanup_all() {
  local exit_code=$?
  if [[ -n "$TMP_WORKTREE" && -d "$TMP_WORKTREE" ]]; then
    git -C "$REPO_ROOT" worktree remove --force "$TMP_WORKTREE" >/dev/null 2>&1 || true
    rm -rf "$TMP_WORKTREE" >/dev/null 2>&1 || true
  fi
  if [[ "$LOCK_ACQUIRED" -eq 1 ]]; then
    rm -rf "$LOCK_DIR" >/dev/null 2>&1 || true
  fi
  if [[ "$exit_code" -eq 0 ]]; then
    rm -f "$LOG_FILE" >/dev/null 2>&1 || true
  else
    echo "[LOG] 失败完整日志已保留: ${LOG_FILE}" >&2
  fi
}
trap cleanup_all EXIT

# 使用 bash 内建 printf 直写 stdout（无 tee 管道块缓冲），保证 watcher Popen 逐行实时消费
log() {
  local line="[$(date '+%Y-%m-%d %H:%M:%S')] $*"
  printf '%s\n' "$line"
  printf '%s\n' "$line" >> "$LOG_FILE"
}

emit_marker() {
  printf '%s\n' "$1"
  printf '%s\n' "$1" >> "$LOG_FILE"
}

# P0-1: 集中式远端写操作守卫（dry-run 模式下拦截所有 git push / gh workflow run 等远端写入）
guard_remote_write() {
  local action="$1"
  if [[ "$DRY_RUN" -eq 1 ]]; then
    log "[DRY-RUN] 写操作守卫已拦截远端写入: ${action}"
    return 1
  fi
  return 0
}

# P1-2: 集中式 workflow 调度守卫（dry-run / --push-only / --release-mode push-only 一律拦截 gh workflow run）
guard_workflow_dispatch() {
  local action="$1"
  if ! guard_remote_write "$action"; then
    return 1
  fi
  if [[ "$PUSH_ONLY" -eq 1 || "$RELEASE_MODE" == "push-only" ]]; then
    echo "[ERROR] 调度守卫拦截: push-only 模式禁止在 Bash 内触发 ${action}" >&2
    return 2
  fi
  return 0
}

generate_dispatch_id() {
  local tag="$1"
  local ts
  ts="$(date -u '+%Y%m%dT%H%M%SZ')"
  local rand8
  rand8="$(python3 -c 'import uuid; print(uuid.uuid4().hex[:8])')"
  printf 'nbd-%s-%s-%s' "$tag" "$ts" "$rand8"
}

# 0. 原子并发锁（mkdir + stale PID 检测）
acquire_lock() {
  if mkdir "$LOCK_DIR" 2>/dev/null; then
    printf '%s\n' "$$" > "$LOCK_DIR/pid"
    LOCK_ACQUIRED=1
    return 0
  fi

  local old_pid=""
  if [[ -f "$LOCK_DIR/pid" ]]; then
    old_pid="$(cat "$LOCK_DIR/pid" 2>/dev/null || true)"
  fi
  if [[ -n "$old_pid" && "$old_pid" =~ ^[0-9]+$ ]] && kill -0 "$old_pid" 2>/dev/null; then
    echo "[LOCK] 另一个 auto_release.sh 实例正在运行 (pid=${old_pid}, lock=${LOCK_DIR})，拒绝重入" >&2
    return 1
  fi

  # Stale lock cleanup & re-acquire
  rm -rf "$LOCK_DIR" 2>/dev/null || true
  if mkdir "$LOCK_DIR" 2>/dev/null; then
    printf '%s\n' "$$" > "$LOCK_DIR/pid"
    LOCK_ACQUIRED=1
    return 0
  fi
  echo "[LOCK] 无法获取并发锁: ${LOCK_DIR}" >&2
  return 1
}

if ! acquire_lock; then
  exit 1
fi

# 自动探测 Java 21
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
  for sdk_dir in "${ANDROID_SDK_ROOT:-}" "$HOME/Library/Android/sdk" "$HOME/android-sdk"; do
    if [[ -n "$sdk_dir" && -d "$sdk_dir" ]]; then
      export ANDROID_HOME="$sdk_dir"
      break
    fi
  done
fi
if [[ -n "${ANDROID_HOME:-}" && -z "${ANDROID_SDK_ROOT:-}" ]]; then
  export ANDROID_SDK_ROOT="$ANDROID_HOME"
fi

GH_BIN="${GH_BIN:-${NINEBOTDASH_GH_BIN:-$(command -v gh || echo /opt/homebrew/bin/gh)}}"

# P1-2: 统一调用 Tools/verify_release_assets.py 核验 Release Tag SHA + 配对文件名 + 真实 SHA-256 摘要
verify_release_complete() {
  local tag="$1"
  local expected_sha="${2:-}"
  local eff_build="${3:-}"
  [[ -x "$GH_BIN" ]] || return 1
  local verifier="$SCRIPT_DIR/verify_release_assets.py"
  [[ -f "$verifier" ]] || return 1

  local cmd=(python3 "$verifier" --repo "$FORK_REPO" --tag "$tag" --gh-bin "$GH_BIN" --json)
  if [[ -n "$expected_sha" ]]; then
    cmd+=(--expected-sha "$expected_sha")
  fi
  if [[ -n "$eff_build" ]]; then
    cmd+=(--effective-build "$eff_build")
  fi

  local out=""
  if ! out="$("${cmd[@]}" 2>>"$LOG_FILE")"; then
    return 1
  fi
  python3 - "$out" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
if not data.get("ok"):
    sys.exit(1)
print(data.get("release_url") or "")
PY
}

# 方案 A：在临时 worktree 内调用 Tools/custom_version.py 规划并写入 Custom/release_version.json
resolve_custom_version_in_worktree() {
  local wt_dir="$1"
  local version_tool="$SCRIPT_DIR/custom_version.py"
  local cfg_path="$wt_dir/Custom/release_version.json"

  if [[ ! -f "$cfg_path" || ! -f "$version_tool" ]]; then
    if [[ "$LOCAL_BUMP" -eq 1 ]]; then
      echo "[ERROR] --local-bump 模式要求仓库包含 Custom/release_version.json 与 Tools/custom_version.py" >&2
      return 1
    fi
    if [[ -z "$RELEASE_TAG" ]]; then
      RELEASE_TAG="$UPSTREAM_TAG"
    fi
    emit_marker "UPSTREAM_TAG=${UPSTREAM_TAG}"
    emit_marker "RELEASE_TAG=${RELEASE_TAG}"
    if [[ -n "$EFFECTIVE_BUILD" ]]; then
      emit_marker "EFFECTIVE_BUILD=${EFFECTIVE_BUILD}"
    fi
    return 0
  fi

  local cmd=(python3 "$version_tool" --repo-root "$wt_dir")
  if [[ "$LOCAL_BUMP" -eq 1 ]]; then
    cmd+=(bump-local)
  else
    cmd+=(prepare-upstream --upstream-tag "$UPSTREAM_TAG")
  fi
  if [[ -n "$RELEASE_TAG" ]]; then
    cmd+=(--reuse-release-tag "$RELEASE_TAG")
  fi
  if [[ -n "$EFFECTIVE_BUILD" ]]; then
    cmd+=(--reuse-effective-build "$EFFECTIVE_BUILD")
  fi
  cmd+=(--write --json)

  local plan_json=""
  if ! plan_json="$("${cmd[@]}" 2>>"$LOG_FILE")"; then
    echo "[ERROR] Tools/custom_version.py 版本规划失败" >&2
    tail -n 30 "$LOG_FILE" >&2
    return 1
  fi

  local parsed=""
  if ! parsed="$(python3 - "$plan_json" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
print(data["upstream_tag"])
print(data["release_tag"])
print(data["custom_revision"])
print(data["effective_build"])
PY
)"; then
    echo "[ERROR] 解析 Tools/custom_version.py JSON 输出失败" >&2
    return 1
  fi

  local lines=()
  while IFS= read -r line; do
    lines+=("$line")
  done <<< "$parsed"

  UPSTREAM_TAG="${lines[0]}"
  RELEASE_TAG="${lines[1]}"
  CUSTOM_REVISION="${lines[2]}"
  EFFECTIVE_BUILD="${lines[3]}"

  emit_marker "UPSTREAM_TAG=${UPSTREAM_TAG}"
  emit_marker "RELEASE_TAG=${RELEASE_TAG}"
  emit_marker "CUSTOM_REVISION=${CUSTOM_REVISION}"
  emit_marker "EFFECTIVE_BUILD=${EFFECTIVE_BUILD}"
  log "[OK] 方案 A 版本规划完成: upstream=${UPSTREAM_TAG} release_tag=${RELEASE_TAG} rev=${CUSTOM_REVISION} build=${EFFECTIVE_BUILD}"
  return 0
}

# P0-2 + P0-3: 有界分页查询 Workflow Runs（per_page=100, max_pages=5），严格三项联合匹配，多匹配立即阻断
# 退出码:
#   0 = 恰好找到 1 条精确匹配 Run（stdout 打印 run_id）
#   1 = API 正常翻页完成，0 条匹配
#   2 = API 查询失败或 JSON 非法
#   3 = 同一 dispatch_id 匹配到多条 Run（重复调度冲突，必须阻断）
find_correlated_run_id() {
  local target_sha="$1"
  local dispatch_id="$2"
  python3 - "$GH_BIN" "$FORK_REPO" "$WORKFLOW_FILE" "$target_sha" "$dispatch_id" "$CI_PER_PAGE" "$CI_MAX_PAGES" <<'PY'
import json, subprocess, sys

gh_bin, repo, wf_file, target_sha, dispatch_id = sys.argv[1:6]
per_page = max(1, int(sys.argv[6]))
max_pages = max(1, int(sys.argv[7]))
marker = f"[dispatch:{dispatch_id}]"

matched = {}
for page in range(1, max_pages + 1):
    endpoint = f"repos/{repo}/actions/workflows/{wf_file}/runs?per_page={per_page}&page={page}"
    try:
        proc = subprocess.run(
            [gh_bin, "api", endpoint],
            capture_output=True,
            text=True,
            timeout=30,
            check=False,
        )
    except Exception as exc:
        print(f"[ERROR] gh api {endpoint} failed: {exc}", file=sys.stderr)
        sys.exit(2)

    if proc.returncode != 0:
        err = (proc.stderr or proc.stdout or "").strip() or f"exit={proc.returncode}"
        print(f"[ERROR] gh api {endpoint} failed: {err}", file=sys.stderr)
        sys.exit(2)

    try:
        payload = json.loads(proc.stdout)
    except Exception as exc:
        print(f"[ERROR] gh api {endpoint} invalid JSON: {exc}", file=sys.stderr)
        sys.exit(2)

    if isinstance(payload, dict):
        runs = payload.get("workflow_runs")
    elif isinstance(payload, list):
        runs = payload
    else:
        print(f"[ERROR] gh api {endpoint} unexpected JSON payload type", file=sys.stderr)
        sys.exit(2)

    if not isinstance(runs, list):
        print(f"[ERROR] gh api {endpoint} missing workflow_runs list", file=sys.stderr)
        sys.exit(2)

    for r in runs:
        if not isinstance(r, dict):
            continue
        path = str(r.get("path") or "")
        if path and not path.endswith(wf_file):
            continue
        head_sha = str(r.get("head_sha") or r.get("headSha") or "")
        if head_sha != target_sha:
            continue
        title = str(r.get("display_title") or r.get("displayTitle") or "")
        name = str(r.get("name") or "")
        if marker not in title and marker not in name:
            continue
        run_id = str(r.get("id") or r.get("databaseId") or "")
        if run_id:
            matched[run_id] = str(r.get("created_at") or r.get("createdAt") or "")

    if len(runs) < per_page:
        break

if len(matched) > 1:
    print(
        f"[ERROR] 同一 dispatch_id={dispatch_id} 匹配到多个 Workflow Run: {sorted(matched.keys())}，拒绝模糊关联！",
        file=sys.stderr,
    )
    sys.exit(3)

if len(matched) == 0:
    sys.exit(1)

print(next(iter(matched.keys())))
PY
}

# P0-1: 检查 origin/custom SHA 是否在已记录的自动推送 SHA 集合中
is_known_auto_pushed_sha() {
  local candidate="$1"
  python3 - "$candidate" "${NINEBOTDASH_LAST_AUTO_PUSHED_SHA:-}" "${NINEBOTDASH_AUTO_PUSHED_SHAS:-}" <<'PY'
import re, sys
cand = (sys.argv[1] or "").strip().lower()
known = set()
if sys.argv[2].strip():
    known.add(sys.argv[2].strip().lower())
for tok in re.split(r"[\s,;]+", sys.argv[3] or ""):
    if tok.strip():
        known.add(tok.strip().lower())
sys.exit(0 if (cand and cand in known) else 1)
PY
}

# P1-1: 为临时 worktree 准备签名配置（不 git add、退出随临时 worktree 自动销毁）
prepare_worktree_keystore() {
  local wt_dir="$1"
  local src_props=""
  for cand in \
    "${NINEBOTDASH_ANDROID_KEYSTORE_PROPERTIES:-}" \
    "$REPO_ROOT/AndroidApp/keystore.properties" \
    "$HOME/Library/Application Support/NinebotDashWatcher/keystore.properties"; do
    if [[ -n "$cand" && -f "$cand" ]]; then
      src_props="$cand"
      break
    fi
  done

  if [[ -z "$src_props" ]]; then
    if [[ "$REQUIRE_RELEASE_SIGNING" == "1" ]]; then
      echo "[ERROR] 临时 worktree 缺失 Android Release 签名配置 keystore.properties，且 NINEBOTDASH_REQUIRE_RELEASE_SIGNING=1，严禁降级为 assembleDebug！" >&2
      return 1
    fi
    return 2
  fi

  local dst_props="$wt_dir/AndroidApp/keystore.properties"
  if ! python3 - "$src_props" "$dst_props" <<'PY' >>"$LOG_FILE" 2>&1
import sys
from pathlib import Path

src = Path(sys.argv[1]).resolve()
dst = Path(sys.argv[2])
lines = src.read_text(encoding="utf-8").splitlines()
out_lines = []
store_file_resolved = None

for line in lines:
    stripped = line.strip()
    if not stripped or stripped.startswith("#") or "=" not in line:
        out_lines.append(line)
        continue
    k, v = line.split("=", 1)
    if k.strip() == "storeFile":
        raw_val = v.strip()
        p = Path(raw_val).expanduser()
        if not p.is_absolute():
            cand1 = (src.parent / p).resolve()
            cand2 = (src.parent.parent / p).resolve()
            if cand1.is_file():
                p = cand1
            elif cand2.is_file():
                p = cand2
            else:
                p = cand1
        store_file_resolved = p
        out_lines.append(f"storeFile={p}")
    else:
        out_lines.append(line)

if store_file_resolved is None:
    print(f"[ERROR] keystore.properties 缺少 storeFile 配置: {src}", file=sys.stderr)
    sys.exit(1)
if not store_file_resolved.is_file():
    print(f"[ERROR] keystore.properties 指向的 keystore 文件不存在: {store_file_resolved}", file=sys.stderr)
    sys.exit(1)

dst.parent.mkdir(parents=True, exist_ok=True)
dst.write_text("\n".join(out_lines) + "\n", encoding="utf-8")
print(f"[OK] 已复制临时 keystore.properties (storeFile={store_file_resolved})")
PY
  then
    echo "[ERROR] Android Release keystore.properties 校验或复制失败（src=${src_props}）" >&2
    tail -n 20 "$LOG_FILE" >&2
    return 1
  fi
  return 0
}

TARGET_SHA=""
BUILT_LOCAL_RELEASE_APK=0

if [[ -n "$RESUME_MODE" ]]; then
  # P0-2 恢复入口：跳过合并与推送，严格区分 pushed vs dispatching 与 --dry-run 只读模式
  TARGET_SHA="$RESUME_COMMIT_SHA"
  if [[ -z "$RELEASE_TAG" ]]; then
    RELEASE_TAG="$UPSTREAM_TAG"
  fi
  if [[ -z "$DISPATCH_ID" ]]; then
    DISPATCH_ID="$(generate_dispatch_id "$RELEASE_TAG")"
  fi
  log "[RESUME] 从阶段 ${RESUME_MODE} 恢复: upstream_tag=${UPSTREAM_TAG} release_tag=${RELEASE_TAG} effective_build=${EFFECTIVE_BUILD:-auto} target_sha=${TARGET_SHA} dispatch_id=${DISPATCH_ID} dry_run=${DRY_RUN}"

  if [[ "$RESUME_MODE" == "pushed" ]]; then
    # P0-2: pushed 恢复前必须核验远端 origin/custom SHA == TARGET_SHA
    log "[STEP] 核验远端 origin/custom 是否仍等于 ${TARGET_SHA}"
    if ! git -C "$REPO_ROOT" fetch origin "+refs/heads/custom:refs/remotes/origin/custom" >>"$LOG_FILE" 2>&1; then
      echo "[ERROR] pushed 恢复阶段 git fetch origin custom 失败，禁止盲目调度" >&2
      tail -n 20 "$LOG_FILE" >&2
      exit 4
    fi
    REMOTE_CUSTOM_SHA="$(git -C "$REPO_ROOT" rev-parse --verify refs/remotes/origin/custom 2>/dev/null || true)"
    if [[ "$REMOTE_CUSTOM_SHA" != "$TARGET_SHA" ]]; then
      echo "[ERROR] 远端 origin/custom (${REMOTE_CUSTOM_SHA}) != 预期 commit_sha (${TARGET_SHA})，拒绝触发 workflow！" >&2
      exit 4
    fi
  fi

  # P0-1: --resume-from-pushed / --resume-from-dispatching 与 --dry-run 组合：仅只读核验后退出 0，绝不写远端
  if [[ "$DRY_RUN" -eq 1 ]]; then
    FIND_RC=0
    EXISTING_RUN_ID=""
    if [[ -x "$GH_BIN" ]]; then
      EXISTING_RUN_ID="$(find_correlated_run_id "$TARGET_SHA" "$DISPATCH_ID")" || FIND_RC=$?
    else
      FIND_RC=1
    fi
    if [[ "$FIND_RC" -eq 3 ]]; then
      echo "[ERROR] dry-run 只读核验发现同一 dispatch_id 匹配多个 Run，阻断" >&2
      exit 4
    fi
    log "[DRY-RUN OK] 恢复模式 (${RESUME_MODE}) 只读核验完成: target_sha=${TARGET_SHA} dispatch_id=${DISPATCH_ID} existing_run_id=${EXISTING_RUN_ID:-none} (0 次远端写操作)"
    exit 0
  fi
else
  # 1. 严格 Git 同步前置护栏（P0-1：全程不修改主工作区）
  if ! git -C "$REPO_ROOT" rev-parse --verify refs/heads/custom >/dev/null 2>&1; then
    echo "[ERROR] 仓库缺少 refs/heads/custom 分支: $REPO_ROOT" >&2
    exit 1
  fi

  log "[STEP] 拉取 origin/custom 检查本地与远端同步状态"
  if ! git -C "$REPO_ROOT" fetch origin "+refs/heads/custom:refs/remotes/origin/custom" >>"$LOG_FILE" 2>&1; then
    echo "[ERROR] git fetch origin custom 失败，无法确认分支同步状态" >&2
    tail -n 30 "$LOG_FILE" >&2
    exit 1
  fi

  if ! git -C "$REPO_ROOT" rev-parse --verify refs/remotes/origin/custom >/dev/null 2>&1; then
    echo "[ERROR] 远端 refs/remotes/origin/custom 不存在" >&2
    exit 1
  fi

  AHEAD="$(git -C "$REPO_ROOT" rev-list --count refs/remotes/origin/custom..refs/heads/custom)"
  BEHIND="$(git -C "$REPO_ROOT" rev-list --count refs/heads/custom..refs/remotes/origin/custom)"
  ORIGIN_SHA="$(git -C "$REPO_ROOT" rev-parse refs/remotes/origin/custom)"

  if [[ "$AHEAD" -gt 0 ]]; then
    echo "[ERROR] refs/heads/custom 领先 origin/custom ${AHEAD} 个未推送提交，严禁夹带未公开提交自动发版！" >&2
    exit 1
  fi

  BASE_REF="refs/remotes/origin/custom"
  if [[ "$BEHIND" -gt 0 ]]; then
    if is_known_auto_pushed_sha "$ORIGIN_SHA" && git -C "$REPO_ROOT" merge-base --is-ancestor refs/heads/custom refs/remotes/origin/custom; then
      log "[INFO] 判定为正常自动发布落后 (behind=${BEHIND}, origin/custom=${ORIGIN_SHA} 匹配已记录的自动推送 SHA)，以 refs/remotes/origin/custom 为基线继续"
    else
      echo "[ERROR] refs/heads/custom 落后 origin/custom ${BEHIND} 个提交，且 origin/custom (${ORIGIN_SHA}) 属于未知远端提交，严禁自动发版！" >&2
      exit 1
    fi
  fi

  BASE_SHA="$ORIGIN_SHA"
  if [[ "$LOCAL_BUMP" -eq 1 ]]; then
    log "开始本地定制独立发版流程 (--local-bump): mode=$RELEASE_MODE dry_run=$DRY_RUN base=$BASE_SHA"
  else
    log "开始 0-Token 自动同步流程: upstream_tag=$UPSTREAM_TAG mode=$RELEASE_MODE dry_run=$DRY_RUN base=$BASE_SHA"

    # 2. 隔离 fetch 上游 tag（绝不污染本地 refs/tags/<tag>）
    UPSTREAM_REF="refs/remotes/upstream/tags/${UPSTREAM_TAG}"
    log "[STEP] 隔离 fetch 上游 tag: $UPSTREAM_TAG"
    if ! git -C "$REPO_ROOT" fetch upstream --no-tags \
      "+refs/heads/main:refs/remotes/upstream/main" \
      "+refs/tags/${UPSTREAM_TAG}:${UPSTREAM_REF}" >>"$LOG_FILE" 2>&1; then
      echo "[ERROR] 无法从 upstream 获取 tag ${UPSTREAM_TAG}" >&2
      tail -n 30 "$LOG_FILE" >&2
      exit 1
    fi

    if ! git -C "$REPO_ROOT" rev-parse --verify "$UPSTREAM_REF" >/dev/null 2>&1; then
      echo "[ERROR] 上游目标引用不存在: ${UPSTREAM_REF}" >&2
      exit 1
    fi

    # 2.5 幂等短路：若 UPSTREAM_REF 已是核验过的 origin/custom 祖先且目标 Release 资产与摘要已完整，直接退出 0
    # 注意：--push-only 模式下严禁查询/校验远端 Release
    if git -C "$REPO_ROOT" merge-base --is-ancestor "$UPSTREAM_REF" "$BASE_REF"; then
      if [[ "$DRY_RUN" -eq 0 && "$PUSH_ONLY" -eq 0 ]]; then
        IDEMP_RELEASE_TAG="${RELEASE_TAG:-}"
        IDEMP_EFF_BUILD="${EFFECTIVE_BUILD:-}"
        if [[ -z "$IDEMP_RELEASE_TAG" ]]; then
          if BASE_VER_JSON="$(git -C "$REPO_ROOT" show "${BASE_REF}:Custom/release_version.json" 2>/dev/null || true)" && [[ -n "$BASE_VER_JSON" ]]; then
            read -r IDEMP_RELEASE_TAG IDEMP_EFF_BUILD < <(python3 - "$BASE_VER_JSON" "$UPSTREAM_TAG" <<'PY'
import json, sys
try:
    d = json.loads(sys.argv[1])
    if d.get("upstream_tag") == sys.argv[2]:
        print(d.get("release_tag") or sys.argv[2], d.get("effective_build") or "")
    else:
        print(sys.argv[2], "")
except Exception:
    print(sys.argv[2], "")
PY
)
          else
            IDEMP_RELEASE_TAG="$UPSTREAM_TAG"
          fi
        fi
        if EXISTING_URL="$(verify_release_complete "$IDEMP_RELEASE_TAG" "$BASE_SHA" "$IDEMP_EFF_BUILD")"; then
          log "[IDEMPOTENT] ${IDEMP_RELEASE_TAG} (upstream=${UPSTREAM_TAG}) 已合并到 origin/custom 且 GitHub Release 资产与摘要完整，跳过重复发版"
          emit_marker "UPSTREAM_TAG=${UPSTREAM_TAG}"
          emit_marker "RELEASE_TAG=${IDEMP_RELEASE_TAG}"
          if [[ -n "$IDEMP_EFF_BUILD" ]]; then
            emit_marker "EFFECTIVE_BUILD=${IDEMP_EFF_BUILD}"
          fi
          emit_marker "COMMIT_SHA=${BASE_SHA}"
          emit_marker "STAGE=released"
          emit_marker "RELEASE_URL=${EXISTING_URL:-https://github.com/${FORK_REPO}/releases/tag/${IDEMP_RELEASE_TAG}}"
          exit 0
        fi
      fi
    fi
  fi

  # 3. 创建独立临时 Git worktree（以核验过的 refs/remotes/origin/custom 为基线，全程零触碰日常开发工作区）
  TMP_WORKTREE="$(mktemp -d "${TMPDIR:-/tmp}/ninebotdash-release-wt.XXXXXX")"
  log "[STEP] 创建独立临时 worktree: $TMP_WORKTREE (base=$BASE_SHA)"
  if ! git -C "$REPO_ROOT" worktree add --detach "$TMP_WORKTREE" "$BASE_REF" >>"$LOG_FILE" 2>&1; then
    echo "[ERROR] 创建临时 worktree 失败" >&2
    tail -n 30 "$LOG_FILE" >&2
    exit 1
  fi

  run_wt_step() {
    local desc="$1"
    shift
    log "[STEP] $desc"
    if ! (cd "$TMP_WORKTREE" && "$@") >>"$LOG_FILE" 2>&1; then
      echo "[ERROR] 步骤失败: ${desc}（已在临时 worktree 中终止，日常工作区未受影响）" >&2
      echo "----- 最后 40 行错误日志 -----" >&2
      tail -n 40 "$LOG_FILE" >&2
      exit 3
    fi
    log "[OK] $desc"
  }

  # 4. 在临时 worktree 内执行上游合并（或 --local-bump 跳过合并）与方案 A 版本规划
  emit_marker "BASE_SHA=${BASE_SHA}"
  emit_marker "STAGE=merging"

  if [[ "$LOCAL_BUMP" -eq 0 ]]; then
    log "[STEP] git merge --no-edit ${UPSTREAM_REF}"
    if ! git -C "$TMP_WORKTREE" merge --no-edit "$UPSTREAM_REF" >>"$LOG_FILE" 2>&1; then
      CONFLICTS="$(git -C "$TMP_WORKTREE" diff --name-only --diff-filter=U || true)"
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
        git -C "$TMP_WORKTREE" merge --abort >/dev/null 2>&1 || true
        echo "[CONFLICT] 合并上游 ${UPSTREAM_TAG} 存在代码/配置冲突（日常工作区保持干净）：" >&2
        if [[ -n "$BLOCKING_CONFLICTS" ]]; then
          printf '%s' "$BLOCKING_CONFLICTS" >&2
        elif [[ -n "$CONFLICTS" ]]; then
          echo "$CONFLICTS" >&2
        fi
        exit 2
      fi

      log "[AUTO-RESOLVE] 仅检测到白名单生成物/说明文件冲突，正在自动解决"
      while IFS= read -r f; do
        [[ -z "$f" ]] && continue
        if ! git -C "$TMP_WORKTREE" checkout --theirs -- "$f" >>"$LOG_FILE" 2>&1; then
          echo "[ERROR] 自动解冲突 checkout --theirs 失败: $f" >&2
          exit 3
        fi
        if [[ "$f" == "RELEASE_NOTES.md" ]]; then
          if ! python3 - "$TMP_WORKTREE/RELEASE_NOTES.md" <<'PY' >>"$LOG_FILE" 2>&1
import sys
from pathlib import Path
p = Path(sys.argv[1])
text = p.read_text(encoding="utf-8")
text = text.replace("NinebotDash-", "NinebotDash9hao-")
p.write_text(text, encoding="utf-8")
PY
          then
            echo "[ERROR] 替换 RELEASE_NOTES.md 包名前缀失败" >&2
            exit 3
          fi
        fi
        if ! git -C "$TMP_WORKTREE" add -- "$f" >>"$LOG_FILE" 2>&1; then
          echo "[ERROR] 自动解冲突 git add 失败: $f" >&2
          exit 3
        fi
      done <<< "$CONFLICTS"

      if ! git -C "$TMP_WORKTREE" commit --no-edit >>"$LOG_FILE" 2>&1; then
        echo "[ERROR] 自动解决白名单冲突后提交失败" >&2
        tail -n 40 "$LOG_FILE" >&2
        exit 3
      fi
      log "[OK] 已自动解决白名单冲突并完成合并"
    fi
  fi

  # 4.5 方案 A：规划定制版本号与全局单调递增 Build（重试复用原值，不漂移）
  if ! resolve_custom_version_in_worktree "$TMP_WORKTREE"; then
    exit 3
  fi

  # 5. 同步主题与更新日志、重新生成 Xcode 工程、执行机器硬核不变量验收与双端单测/构建预检
  if [[ "${NINEBOTDASH_SKIP_LOCAL_TESTS:-0}" != "1" ]]; then
    run_wt_step "python3 Tools/sync_themes.py" python3 Tools/sync_themes.py
    run_wt_step "python3 Tools/sync_whats_new.py" python3 Tools/sync_whats_new.py
    run_wt_step "python3 Tools/generate_xcodeproj.py" python3 Tools/generate_xcodeproj.py
    if [[ "$LOCAL_BUMP" -eq 1 ]]; then
      run_wt_step "python3 Tools/verify_fork_invariants.py" python3 Tools/verify_fork_invariants.py
    else
      run_wt_step "python3 Tools/verify_fork_invariants.py --require-upstream-ref" \
        python3 Tools/verify_fork_invariants.py --require-upstream-ref
    fi
    run_wt_step "swift run NinebotDashPreview --self-test" swift run NinebotDashPreview --self-test
    run_wt_step "swift test" swift test
    run_wt_step "Android :core:test :app:testDebugUnitTest" \
      "$TMP_WORKTREE/AndroidApp/gradlew" -p "$TMP_WORKTREE/AndroidApp" :core:test :app:testDebugUnitTest --no-daemon

    if [[ "${NINEBOTDASH_SKIP_HEAVY_BUILDS:-0}" != "1" ]]; then
      KS_RC=0
      prepare_worktree_keystore "$TMP_WORKTREE" || KS_RC=$?
      if [[ "$KS_RC" -eq 1 ]]; then
        exit 3
      fi

      if [[ "${NINEBOTDASH_SKIP_XCODEBUILD:-0}" != "1" ]]; then
        XCODE_EXTRA_ARGS=()
        if [[ -n "$EFFECTIVE_BUILD" ]]; then
          XCODE_EXTRA_ARGS+=("CURRENT_PROJECT_VERSION=${EFFECTIVE_BUILD}")
        fi
        run_wt_step "xcodebuild Release iphoneos (unsigned compile check)" \
          xcodebuild -project NinebotDash.xcodeproj -scheme NinebotDash -configuration Release \
          -sdk iphoneos -destination "generic/platform=iOS" -derivedDataPath "$TMP_WORKTREE/.derived-data" \
          CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" "${XCODE_EXTRA_ARGS[@]}" build
      fi

      GRADLE_VERSION_ARGS=()
      if [[ -n "$EFFECTIVE_BUILD" ]]; then
        GRADLE_VERSION_ARGS+=("-PcustomVersionCode=${EFFECTIVE_BUILD}")
      fi
      if [[ -n "$RELEASE_TAG" ]]; then
        GRADLE_VERSION_ARGS+=("-PcustomReleaseTag=${RELEASE_TAG}")
      fi

      if [[ "$KS_RC" -eq 0 ]]; then
        run_wt_step "Android :app:assembleRelease (pre-push gate)" \
          "$TMP_WORKTREE/AndroidApp/gradlew" -p "$TMP_WORKTREE/AndroidApp" :app:assembleRelease "${GRADLE_VERSION_ARGS[@]}" --no-daemon
        BUILT_LOCAL_RELEASE_APK=1
      else
        run_wt_step "Android :app:assembleDebug (non-release signing opt-out)" \
          "$TMP_WORKTREE/AndroidApp/gradlew" -p "$TMP_WORKTREE/AndroidApp" :app:assembleDebug "${GRADLE_VERSION_ARGS[@]}" --no-daemon
      fi
    else
      log "[INFO] NINEBOTDASH_SKIP_HEAVY_BUILDS=1（跳过本机 xcodebuild 与 Android APK 预构建）"
    fi
  else
    log "[INFO] NINEBOTDASH_SKIP_LOCAL_TESTS=1（测试模式跳过本地构建与单测）"
  fi

  # Dry-run 模式到此结束（trap 自动销毁临时 worktree，日常工作区与 refs/heads/custom 零改动，0 远端写操作）
  if [[ "$DRY_RUN" -eq 1 ]]; then
    DRY_SHA="$(git -C "$TMP_WORKTREE" rev-parse HEAD)"
    emit_marker "COMMIT_SHA=${DRY_SHA}"
    emit_marker "STAGE=merged"
    log "[DRY-RUN OK] 临时 worktree 全链路演练通过 (upstream=${UPSTREAM_TAG}, release=${RELEASE_TAG}, build=${EFFECTIVE_BUILD:-N/A}, 0 次远端写操作)"
    exit 0
  fi

  # 6. 在临时 worktree 内更新 CHANGELOG.md，并严格按文件白名单路径暂存提交（严禁 git add -A）
  TODAY_STR="$(date '+%Y-%m-%d')"
  python3 - "$TMP_WORKTREE/CHANGELOG.md" "$RELEASE_TAG" "$UPSTREAM_TAG" "$EFFECTIVE_BUILD" "$LOCAL_BUMP" "$TODAY_STR" <<'PY'
import sys
from pathlib import Path

changelog_path = Path(sys.argv[1])
release_tag = sys.argv[2]
upstream_tag = sys.argv[3]
eff_build = sys.argv[4]
local_bump = sys.argv[5] == "1"
today = sys.argv[6]

text = changelog_path.read_text(encoding="utf-8") if changelog_path.exists() else "# Changelog\n\n"
mode_label = "本地定制发版" if local_bump else "0-Token 自动同步"
build_suffix = f" (Build {eff_build})" if eff_build else ""
header = f"## [{release_tag}] - {today} ({mode_label})"
if f"## [{release_tag}]" not in text:
    if local_bump:
        detail_line = f"- 基于上游 `{upstream_tag}` 递增定制发版 `{release_tag}`{build_suffix}。\n"
    else:
        detail_line = f"- 0-Token 自动合并上游 `zyfzsi/NinebotDash` `{upstream_tag}` 到 `custom` 分支，规划定制版本 `{release_tag}`{build_suffix}。\n"
    entry = (
        f"{header}\n\n"
        f"{detail_line}"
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

  WHITELIST_PATHS=(
    "CHANGELOG.md"
    "RELEASE_NOTES.md"
    "Custom/release_version.json"
    "NinebotDash.xcodeproj/project.pbxproj"
    "AndroidApp/app/src/main/assets/themes"
    "AndroidApp/app/src/main/assets/whats_new.json"
    "Sources/NinebotDashCore/Resources/whats_new.json"
  )
  STAGED_ANY=0
  for rel_path in "${WHITELIST_PATHS[@]}"; do
    if [[ -e "$TMP_WORKTREE/$rel_path" ]] && [[ -n "$(git -C "$TMP_WORKTREE" status --porcelain -- "$rel_path")" ]]; then
      git -C "$TMP_WORKTREE" add -- "$rel_path" >>"$LOG_FILE" 2>&1
      STAGED_ANY=1
    fi
  done

  if [[ "$STAGED_ANY" -eq 1 ]] && ! git -C "$TMP_WORKTREE" diff --cached --quiet; then
    if [[ "$LOCAL_BUMP" -eq 1 ]]; then
      COMMIT_MSG="chore(release): local custom bump ${RELEASE_TAG} (build ${EFFECTIVE_BUILD})"
    elif [[ -n "$EFFECTIVE_BUILD" ]]; then
      COMMIT_MSG="chore(release): 0-token sync upstream ${UPSTREAM_TAG} (${RELEASE_TAG}, build ${EFFECTIVE_BUILD})"
    else
      COMMIT_MSG="chore(release): 0-token sync upstream ${UPSTREAM_TAG}"
    fi
    if ! git -C "$TMP_WORKTREE" commit -m "$COMMIT_MSG" >>"$LOG_FILE" 2>&1; then
      echo "[ERROR] 自动提交同步记录失败" >&2
      tail -n 40 "$LOG_FILE" >&2
      exit 3
    fi
  fi

  TARGET_SHA="$(git -C "$TMP_WORKTREE" rev-parse HEAD)"

  # 7. 推送临时 worktree 的 HEAD 到 origin/custom（经集中写操作守卫拦截）
  if ! guard_remote_write "git push origin HEAD:refs/heads/custom"; then
    exit 0
  fi
  emit_marker "COMMIT_SHA=${TARGET_SHA}"
  emit_marker "STAGE=pushing"
  log "[STEP] git -C $TMP_WORKTREE push origin HEAD:refs/heads/custom"
  if ! git -C "$TMP_WORKTREE" push origin "HEAD:refs/heads/custom" >>"$LOG_FILE" 2>&1; then
    echo "[ERROR] git push origin HEAD:refs/heads/custom 失败" >&2
    tail -n 40 "$LOG_FILE" >&2
    exit 4
  fi
  emit_marker "LAST_AUTO_PUSHED_SHA=${TARGET_SHA}"
  emit_marker "STAGE=pushed"

  if [[ "$BUILT_LOCAL_RELEASE_APK" -eq 1 && "${NINEBOTDASH_SKIP_LOCAL_APK:-0}" != "1" ]]; then
    APK_PATH="$(find "$TMP_WORKTREE/AndroidApp/app/build/outputs/apk/release" -name '*.apk' | head -n 1 || true)"
    if [[ -n "$APK_PATH" ]]; then
      mkdir -p "$WATCHER_ARTIFACTS_DIR"
      if [[ -n "$EFFECTIVE_BUILD" ]]; then
        LOCAL_APK_NAME="NinebotDash9hao-Android-${RELEASE_TAG#v}-build${EFFECTIVE_BUILD}-release.apk"
      else
        LOCAL_APK_NAME="NinebotDash9hao-${RELEASE_TAG}-release.apk"
      fi
      cp "$APK_PATH" "$WATCHER_ARTIFACTS_DIR/${LOCAL_APK_NAME}"
      log "[OK] 本地 Android Release APK 已归档至仓库外: $WATCHER_ARTIFACTS_DIR/${LOCAL_APK_NAME}"
    fi
  fi

  if [[ "$PUSH_ONLY" -eq 1 ]]; then
    log "[PUSH-ONLY OK] 已推送 ${TARGET_SHA} 到 origin/custom（由 Watcher 统一同步持久化并调度 CI）"
    exit 0
  fi
  if [[ "$RELEASE_MODE" == "push-only" ]]; then
    log "[RELEASE-MODE=push-only OK] 已推送 ${TARGET_SHA} 到 origin/custom（手动仅推送模式，未触发远端 workflow）"
    exit 0
  fi
fi

# 8. 触发 GitHub Actions 并按 (workflow, headSha == TARGET_SHA, [dispatch:<DISPATCH_ID>]) 三项联合分页精确轮询 CI
if [[ ! -x "$GH_BIN" ]]; then
  echo "[ERROR] 未找到可执行 gh CLI: $GH_BIN" >&2
  exit 4
fi

if [[ -z "$RELEASE_TAG" ]]; then
  RELEASE_TAG="$UPSTREAM_TAG"
fi

if [[ -z "$DISPATCH_ID" ]]; then
  DISPATCH_ID="$(generate_dispatch_id "$RELEASE_TAG")"
fi

PUBLISH_RELEASE_FLAG="false"
if [[ "$RELEASE_MODE" == "full" ]]; then
  PUBLISH_RELEASE_FLAG="true"
fi

WORKFLOW_RUN_ID=""
NEED_DISPATCH=1

if [[ "$RESUME_MODE" == "dispatching" ]]; then
  # P0-2: dispatching 状态严禁再次调用 gh workflow run，仅允许只读查询
  NEED_DISPATCH=0
  FIND_RC=0
  EXISTING_RUN_ID="$(find_correlated_run_id "$TARGET_SHA" "$DISPATCH_ID")" || FIND_RC=$?
  if [[ "$FIND_RC" -eq 0 && -n "$EXISTING_RUN_ID" ]]; then
    WORKFLOW_RUN_ID="$EXISTING_RUN_ID"
    emit_marker "DISPATCH_ID=${DISPATCH_ID}"
    emit_marker "WORKFLOW_RUN_ID=${WORKFLOW_RUN_ID}"
    emit_marker "STAGE=awaiting_ci"
    log "[RESUME] dispatching 只读查询匹配到唯一 Run: id=${WORKFLOW_RUN_ID}"
  elif [[ "$FIND_RC" -eq 3 ]]; then
    echo "[ERROR] dispatching 恢复发现同一 dispatch_id 匹配到多个 Run，阻断！" >&2
    exit 4
  elif [[ "$FIND_RC" -eq 2 ]]; then
    echo "[ERROR] dispatching 恢复查询 GitHub Actions Run 失败，禁止重调度！" >&2
    exit 4
  else
    log "[RESUME] dispatching 恢复暂未在分页结果中发现 Run，仅轮询等待，绝不重复触发 workflow"
  fi
elif [[ "$RESUME_MODE" == "pushed" ]]; then
  FIND_RC=0
  EXISTING_RUN_ID="$(find_correlated_run_id "$TARGET_SHA" "$DISPATCH_ID")" || FIND_RC=$?
  if [[ "$FIND_RC" -eq 0 && -n "$EXISTING_RUN_ID" ]]; then
    WORKFLOW_RUN_ID="$EXISTING_RUN_ID"
    NEED_DISPATCH=0
    emit_marker "DISPATCH_ID=${DISPATCH_ID}"
    emit_marker "WORKFLOW_RUN_ID=${WORKFLOW_RUN_ID}"
    emit_marker "STAGE=awaiting_ci"
    log "[RESUME] 远端已存在唯一精确匹配 Run: id=${WORKFLOW_RUN_ID}，跳过重复触发"
  elif [[ "$FIND_RC" -eq 3 ]]; then
    echo "[ERROR] pushed 恢复发现同一 dispatch_id 匹配到多个 Run，阻断！" >&2
    exit 4
  elif [[ "$FIND_RC" -eq 2 ]]; then
    echo "[ERROR] pushed 恢复阶段查询 GitHub Actions Run 失败，禁止盲目触发 workflow！" >&2
    exit 4
  fi
fi

if [[ "$NEED_DISPATCH" -eq 1 ]]; then
  GUARD_RC=0
  guard_workflow_dispatch "gh workflow run ${WORKFLOW_FILE} (release_tag=${RELEASE_TAG}, expected_sha=${TARGET_SHA})" || GUARD_RC=$?
  if [[ "$GUARD_RC" -eq 1 ]]; then
    exit 0
  elif [[ "$GUARD_RC" -ne 0 ]]; then
    exit 1
  fi
  emit_marker "DISPATCH_ID=${DISPATCH_ID}"
  emit_marker "STAGE=dispatching"
  log "[STEP] 触发 GitHub Workflow ${WORKFLOW_FILE} (release_tag=${RELEASE_TAG}, effective_build=${EFFECTIVE_BUILD:-auto}, publish_release=${PUBLISH_RELEASE_FLAG}, expected_sha=${TARGET_SHA}, dispatch_id=${DISPATCH_ID})"
  GH_DISPATCH_CMD=(
    "$GH_BIN" workflow run "$WORKFLOW_FILE"
    --repo "$FORK_REPO"
    --ref custom
    -f "release_tag=${RELEASE_TAG}"
    -f "publish_release=${PUBLISH_RELEASE_FLAG}"
    -f "dispatch_id=${DISPATCH_ID}"
    -f "expected_sha=${TARGET_SHA}"
  )
  if [[ -n "$EFFECTIVE_BUILD" ]]; then
    GH_DISPATCH_CMD+=(-f "effective_build=${EFFECTIVE_BUILD}")
  fi
  if ! "${GH_DISPATCH_CMD[@]}" >>"$LOG_FILE" 2>&1; then
    echo "[ERROR] 触发 GitHub Workflow 失败" >&2
    tail -n 40 "$LOG_FILE" >&2
    exit 4
  fi
fi

DEADLINE=$(( $(date -u +%s) + CI_POLL_TIMEOUT_SEC ))

log "[STEP] 按 (workflow=${WORKFLOW_FILE}, headSha=${TARGET_SHA}, dispatch_id=${DISPATCH_ID}) 有界分页精确轮询 CI（timeout=${CI_POLL_TIMEOUT_SEC}s, interval=${CI_POLL_INTERVAL_SEC}s）"
while [[ $(date -u +%s) -le "$DEADLINE" ]]; do
  if [[ -z "$WORKFLOW_RUN_ID" ]]; then
    FIND_RC=0
    FOUND_ID="$(find_correlated_run_id "$TARGET_SHA" "$DISPATCH_ID")" || FIND_RC=$?
    if [[ "$FIND_RC" -eq 0 && -n "$FOUND_ID" ]]; then
      WORKFLOW_RUN_ID="$FOUND_ID"
      emit_marker "WORKFLOW_RUN_ID=${WORKFLOW_RUN_ID}"
      emit_marker "STAGE=awaiting_ci"
      log "[OK] 精确匹配到唯一 CI run: id=${WORKFLOW_RUN_ID} (headSha=${TARGET_SHA}, dispatch_id=${DISPATCH_ID})"
    elif [[ "$FIND_RC" -eq 3 ]]; then
      echo "[ERROR] 轮询发现同一 dispatch_id=${DISPATCH_ID} 匹配到多个 Run，立即阻断！" >&2
      exit 4
    else
      sleep "$CI_POLL_INTERVAL_SEC"
      continue
    fi
  fi

  RUN_JSON="$("$GH_BIN" run view "$WORKFLOW_RUN_ID" \
    --repo "$FORK_REPO" \
    --json databaseId,status,conclusion,headSha,displayTitle,name,url,jobs 2>/dev/null || true)"

  if [[ -n "$RUN_JSON" ]]; then
    POLL_STATE="$(python3 - "$RUN_JSON" "$TARGET_SHA" "$DISPATCH_ID" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
expected_sha = sys.argv[2]
dispatch_id = sys.argv[3]
marker = f"[dispatch:{dispatch_id}]"
if data.get("headSha") and data.get("headSha") != expected_sha:
    print("SHA_MISMATCH")
    sys.exit(0)
title = str(data.get("displayTitle") or "")
name = str(data.get("name") or "")
if (title or name) and (marker not in title and marker not in name):
    print("DISPATCH_MISMATCH")
    sys.exit(0)
status = str(data.get("status") or "").lower()
conclusion = str(data.get("conclusion") or "").lower()
if status != "completed":
    print("RUNNING")
elif conclusion == "success":
    print("SUCCESS")
else:
    failed = [
        f"{j.get('name')}({j.get('conclusion')})"
        for j in (data.get("jobs") or [])
        if isinstance(j, dict) and str(j.get("conclusion") or "").lower() not in ("success", "skipped", "")
    ]
    print("FAILED:" + (",".join(failed) if failed else conclusion))
PY
)"
    case "$POLL_STATE" in
      SUCCESS)
        emit_marker "STAGE=ci_passed"
        log "[OK] CI run ${WORKFLOW_RUN_ID} 已绿灯通过"
        if [[ "$RELEASE_MODE" == "full" ]]; then
          if RELEASE_URL="$(verify_release_complete "$RELEASE_TAG" "$TARGET_SHA" "$EFFECTIVE_BUILD")"; then
            emit_marker "STAGE=released"
            emit_marker "RELEASE_URL=${RELEASE_URL:-https://github.com/${FORK_REPO}/releases/tag/${RELEASE_TAG}}"
            log "[SUCCESS] Release ${RELEASE_TAG} 三端统一资产与 SHA-256 摘要校验完整"
            exit 0
          else
            echo "[ERROR] CI 通过但 Release ${RELEASE_TAG} 资产、Tag SHA 或 SHA-256 摘要校验失败" >&2
            exit 4
          fi
        else
          emit_marker "RELEASE_URL=https://github.com/${FORK_REPO}/releases/tag/${RELEASE_TAG}"
          exit 0
        fi
        ;;
      FAILED:*)
        echo "[ERROR] CI run ${WORKFLOW_RUN_ID} 失败: ${POLL_STATE#FAILED:}" >&2
        exit 4
        ;;
      SHA_MISMATCH)
        echo "[ERROR] CI run ${WORKFLOW_RUN_ID} headSha 与 ${TARGET_SHA} 不匹配" >&2
        exit 4
        ;;
      DISPATCH_MISMATCH)
        echo "[ERROR] CI run ${WORKFLOW_RUN_ID} displayTitle/name 缺少 [dispatch:${DISPATCH_ID}]" >&2
        exit 4
        ;;
      RUNNING)
        log "[WAIT] CI run ${WORKFLOW_RUN_ID} 仍在执行中..."
        ;;
    esac
  fi

  sleep "$CI_POLL_INTERVAL_SEC"
done

log "[TIMEOUT] CI 轮询超过 ${CI_POLL_TIMEOUT_SEC}s 仍在运行，交由 watcher 下轮续查"
emit_marker "COMMIT_SHA=${TARGET_SHA}"
emit_marker "DISPATCH_ID=${DISPATCH_ID}"
if [[ -n "$WORKFLOW_RUN_ID" ]]; then
  emit_marker "WORKFLOW_RUN_ID=${WORKFLOW_RUN_ID}"
  emit_marker "STAGE=awaiting_ci"
else
  emit_marker "STAGE=dispatching"
fi
exit 5
