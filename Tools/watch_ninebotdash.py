#!/usr/bin/env python3
"""Zero-token upstream release watcher & auto-release dispatcher for NinebotDash9hao.

Polls GitHub Releases API using ETag conditional requests (304 Not Modified costs
0 API rate limit and 0 LLM tokens). When a new release is detected:
  - Branch A (`git merge-tree` == clean / 0 conflicts):
      Automatically invokes `NinebotDash9hao/Tools/auto_release.sh <tag>`
      (merge -> sync_themes -> generate_xcodeproj -> verify_fork_invariants ->
       swift test + Android gradlew tests -> push custom -> full GitHub Release).
      * Success -> Telegram + macOS notification:
        `✅ [0-Token] NinebotDash9hao 已自动同步并发布 <tag>`
      * Failure -> auto_release.sh rolls back cleanly; Telegram + macOS notification:
        `⚠️ NinebotDash9hao 自动同步 <tag> 校验/测试失败，已自动回滚，请 AI 介入`
  - Branch B (`git merge-tree` detects conflicts):
      Keeps working tree untouched; Telegram + macOS notification:
      `⚠️ 上游 <tag> 存在合并冲突，需 AI 介入` (with conflict file list).
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import re
import subprocess
import sys
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

UPSTREAM_REPO = "zyfzsi/NinebotDash"
FORK_REPO = "qbqb14159/NinebotDash9hao"
FORK_REPO_DIR = Path("/Users/apple/.gemini/antigravity/scratch/九号仪表投屏计划/NinebotDash9hao")
AUTO_RELEASE_SCRIPT = FORK_REPO_DIR / "Tools/auto_release.sh"
WATCHER_DIR = Path.home() / "Library/Application Support/NinebotDashWatcher"
STATE_FILE = WATCHER_DIR / "state.json"
REPORTS_DIR = WATCHER_DIR / "reports"
ENQUEUE_SCRIPT = (
    Path.home()
    / "Library/Application Support/Antigravity Telegram/enqueue.py"
)
GH_BIN = "/opt/homebrew/bin/gh"
GIT_BIN = "/usr/bin/git"

SHANGHAI_TZ = dt.timezone(dt.timedelta(hours=8))


def now_shanghai() -> dt.datetime:
    return dt.datetime.now(SHANGHAI_TZ)


def ts_prefix() -> str:
    return now_shanghai().strftime("%Y-%m-%d %H:%M:%S")


def load_state() -> dict[str, Any]:
    if STATE_FILE.exists():
        try:
            return json.loads(STATE_FILE.read_text(encoding="utf-8"))
        except Exception:
            pass
    return {
        "repo": UPSTREAM_REPO,
        "last_seen_tag": "v1.7.0",
        "etag": None,
        "last_checked_at": None,
        "last_notified_tag": "v1.7.0",
    }


def save_state(state: dict[str, Any]) -> None:
    WATCHER_DIR.mkdir(parents=True, exist_ok=True)
    tmp = STATE_FILE.with_suffix(".tmp")
    tmp.write_text(json.dumps(state, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    tmp.replace(STATE_FILE)


def get_gh_token() -> str | None:
    if not Path(GH_BIN).exists():
        return None
    try:
        res = subprocess.run(
            [GH_BIN, "auth", "token"],
            capture_output=True,
            text=True,
            timeout=10,
            check=False,
        )
        token = res.stdout.strip()
        return token or None
    except Exception:
        return None


def fetch_latest_release(etag: str | None) -> tuple[int, dict[str, Any] | None, str | None]:
    url = f"https://api.github.com/repos/{UPSTREAM_REPO}/releases/latest"
    headers = {
        "Accept": "application/vnd.github+json",
        "User-Agent": "NinebotDash9hao-Watcher/2.0",
        "X-GitHub-Api-Version": "2022-11-28",
    }
    token = get_gh_token()
    if token:
        headers["Authorization"] = f"Bearer {token}"
    if etag:
        headers["If-None-Match"] = etag

    req = urllib.request.Request(url, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=20) as resp:
            new_etag = resp.headers.get("ETag")
            data = json.loads(resp.read().decode("utf-8"))
            return resp.status, data, new_etag
    except urllib.error.HTTPError as exc:
        if exc.code == 304:
            return 304, None, etag
        raise


def run_git(args: list[str], timeout: int = 60) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [GIT_BIN, "-C", str(FORK_REPO_DIR), *args],
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )


def preflight_merge(new_tag: str, prev_tag: str | None) -> dict[str, Any]:
    result: dict[str, Any] = {
        "fetched": False,
        "merge_status": "unknown",
        "conflict_files": [],
        "commit_lines": [],
        "diff_summary": "",
        "error": None,
    }
    if not (FORK_REPO_DIR / ".git").exists():
        result["error"] = f"本地仓库不存在: {FORK_REPO_DIR}"
        return result

    # Fetch upstream main + target tag into isolated remote refspace so fork-local
    # release tags with the same name never cause `would clobber existing tag`.
    new_ref = f"refs/remotes/upstream/tags/{new_tag}"
    refspecs = [
        "+refs/heads/main:refs/remotes/upstream/main",
        f"+refs/tags/{new_tag}:{new_ref}",
    ]
    fetch_proc = run_git(["fetch", "upstream", "--no-tags", *refspecs], timeout=90)
    if fetch_proc.returncode != 0:
        err_msg = (fetch_proc.stderr or fetch_proc.stdout or "").strip() or f"exit={fetch_proc.returncode}"
        result["error"] = f"git fetch upstream 失败: {err_msg}"
        return result
    result["fetched"] = True

    verify = run_git(["rev-parse", "--verify", new_ref])
    ref = new_ref if verify.returncode == 0 else "refs/remotes/upstream/main"

    # Pure read-only 3-way merge simulation (never touches working tree or index)
    mt = run_git(["merge-tree", "--write-tree", "HEAD", ref], timeout=60)
    if mt.returncode == 0:
        result["merge_status"] = "clean"
    elif mt.returncode == 1:
        result["merge_status"] = "conflicts"
        conflicts: list[str] = []
        for line in mt.stdout.splitlines():
            m = re.search(r"CONFLICT \([^)]+\): .*? in (.+)$", line)
            if m:
                path = m.group(1).strip()
                if path not in conflicts:
                    conflicts.append(path)
        result["conflict_files"] = conflicts
    else:
        result["merge_status"] = "error"
        result["error"] = (mt.stderr or mt.stdout or "").strip() or f"exit={mt.returncode}"

    if prev_tag:
        prev_ref = f"refs/remotes/upstream/tags/{prev_tag}"
        if run_git(["rev-parse", "--verify", prev_ref]).returncode != 0:
            run_git(["fetch", "upstream", "--no-tags", f"+refs/tags/{prev_tag}:{prev_ref}"], timeout=60)
        if run_git(["rev-parse", "--verify", prev_ref]).returncode != 0:
            prev_ref = f"refs/tags/{prev_tag}"
        if run_git(["rev-parse", "--verify", prev_ref]).returncode == 0:
            log_proc = run_git(["log", "--oneline", "-n", "15", f"{prev_ref}..{ref}"])
            if log_proc.returncode == 0:
                result["commit_lines"] = [
                    ln.strip() for ln in log_proc.stdout.splitlines() if ln.strip()
                ]
            stat_proc = run_git(["diff", "--shortstat", f"{prev_ref}..{ref}"])
            if stat_proc.returncode == 0:
                result["diff_summary"] = stat_proc.stdout.strip()

    return result


def run_auto_release(new_tag: str, dry_run: bool = False) -> dict[str, Any]:
    res: dict[str, Any] = {
        "attempted": False,
        "succeeded": False,
        "exit_code": None,
        "release_url": f"https://github.com/{FORK_REPO}/releases/tag/{new_tag}",
        "output_tail": "",
    }
    if not AUTO_RELEASE_SCRIPT.is_file():
        res["output_tail"] = f"auto_release.sh 不存在: {AUTO_RELEASE_SCRIPT}"
        return res

    cmd = ["/bin/bash", str(AUTO_RELEASE_SCRIPT), new_tag]
    if dry_run:
        cmd.append("--dry-run")

    res["attempted"] = True
    print(f"[{ts_prefix()}] [auto-release] Running: {' '.join(cmd)}")
    try:
        proc = subprocess.run(
            cmd,
            cwd=str(FORK_REPO_DIR),
            capture_output=True,
            text=True,
            timeout=1800,
            check=False,
        )
    except subprocess.TimeoutExpired as exc:
        res["exit_code"] = 124
        res["output_tail"] = f"auto_release.sh 执行超时（>1800s）: {exc}"
        return res

    combined = "\n".join(part for part in (proc.stdout, proc.stderr) if part).strip()
    lines = combined.splitlines()
    res["exit_code"] = proc.returncode
    res["succeeded"] = proc.returncode == 0
    res["output_tail"] = "\n".join(lines[-25:])

    for ln in reversed(lines):
        if ln.startswith("RELEASE_URL="):
            res["release_url"] = ln.split("=", 1)[1].strip()
            break

    print(f"[{ts_prefix()}] [auto-release] exit={proc.returncode} succeeded={res['succeeded']}")
    return res


def build_report(
    release: dict[str, Any],
    prev_tag: str | None,
    preflight: dict[str, Any],
    auto_res: dict[str, Any] | None = None,
    dry_run: bool = False,
) -> str:
    tag = release.get("tag_name", "unknown")
    name = release.get("name") or tag
    upstream_url = release.get("html_url") or f"https://github.com/{UPSTREAM_REPO}/releases/tag/{tag}"
    published = release.get("published_at") or ""
    body = (release.get("body") or "").strip()
    if len(body) > 900:
        body = body[:900].rstrip() + "\n...(内容较长已截断，完整说明见 Release 链接)"

    ts_str = now_shanghai().strftime("%Y-%m-%d %H:%M")

    # Determine headline and auto-release section
    if auto_res and auto_res.get("attempted"):
        if auto_res["succeeded"]:
            mode_tag = "（Dry-Run 演练）" if dry_run else ""
            headline = f"# ✅ [0-Token] NinebotDash9hao 已自动同步并发布 `{tag}`{mode_tag}"
            status_block = (
                f"- **执行结果**：✅ `auto_release.sh` 全链路通过（0 冲突、不变量验收 + 双端单测全绿）\n"
                f"- **Release 链接**：{auto_res['release_url']}"
            )
            action_block = ""
        else:
            headline = f"# ⚠️ NinebotDash9hao 自动同步 `{tag}` 校验/测试失败，已自动回滚，请 AI 介入"
            tail = auto_res.get("output_tail") or "（无输出）"
            status_block = (
                f"- **执行结果**：❌ `auto_release.sh` 失败（exit={auto_res.get('exit_code')}），已自动 `git reset --hard` 回滚保持现场干净\n\n"
                f"### 报错摘要\n```\n{tail}\n```"
            )
            action_block = (
                f"\n## 4. 请 AI 介入排查\n"
                f"```\nNinebotDash9hao 自动同步 {tag} 失败（已回滚），请按 FORK_CUSTOMIZATIONS.md 排查并完成同步。\n```\n"
            )
    elif preflight["merge_status"] == "conflicts":
        headline = f"# ⚠️ 上游 `{tag}` 存在合并冲突，需 AI 介入"
        files = preflight["conflict_files"]
        if files:
            conflict_list = "\n".join(f"  - `{f}`" for f in files[:15])
            if len(files) > 15:
                conflict_list += f"\n  - ...共 {len(files)} 个冲突文件"
        else:
            conflict_list = "  - （检测到冲突，执行同步时查看详情）"
        status_block = f"⚠️ **预计 {len(files)} 个文件冲突**（工作区保持干净）：\n{conflict_list}"
        action_block = (
            f"\n## 4. 复制下面一句发给 Antigravity 解决冲突\n"
            f"```\n同意同步 NinebotDash {tag} 到 NinebotDash9hao（按 FORK_CUSTOMIZATIONS.md 核对定制项并解决冲突）\n```\n"
        )
    elif preflight["merge_status"] == "clean":
        headline = f"# 🚀 NinebotDash 新版本 `{tag}` 发布（0 冲突）"
        status_block = "✅ **0 冲突**（`git merge-tree` 实测可直接无缝合并到 `custom`，已跳过自动发版）"
        action_block = (
            f"\n## 4. 手动触发自动发版\n"
            f"```\nNinebotDash9hao/Tools/auto_release.sh {tag}\n```\n"
        )
    else:
        headline = f"# ℹ️ NinebotDash 新版本 `{tag}` 发布"
        err = preflight.get("error") or "未知错误"
        status_block = f"ℹ️ 冲突预检未完成：{err}"
        action_block = (
            f"\n## 4. 请检查本地仓库后手动同步\n"
            f"```\n同意同步 NinebotDash {tag} 到 NinebotDash9hao\n```\n"
        )

    if preflight["commit_lines"]:
        commits_block = "\n".join(f"- `{ln}`" for ln in preflight["commit_lines"][:12])
        if preflight["diff_summary"]:
            commits_block += f"\n\n改动规模：`{preflight['diff_summary']}`"
    else:
        commits_block = f"- 对比基线：`{prev_tag or '无'}` → `{tag}`"

    return (
        f"{headline}\n\n"
        f"- **检测时间**：{ts_str} (Asia/Shanghai)\n"
        f"- **版本名称**：{name}\n"
        f"- **基线变化**：`{prev_tag or 'N/A'}` → `{tag}`\n"
        f"- **发布时间**：{published}\n"
        f"- **上游链接**：{upstream_url}\n\n"
        f"## 1. 0-Token 自动同步与预检结果\n"
        f"{status_block}\n\n"
        f"## 2. 上游更新说明\n"
        f"{body or '（上游未填写 Release Notes）'}\n\n"
        f"## 3. 新增提交\n"
        f"{commits_block}\n"
        f"{action_block}"
    )


def notify_macos(title: str, subtitle: str, message: str) -> None:
    subprocess.run(
        [
            "/usr/bin/osascript",
            "-e",
            "on run argv",
            "-e",
            'display notification (item 1 of argv) with title (item 2 of argv) subtitle (item 3 of argv) sound name "Glass"',
            "-e",
            "end run",
            "--",
            message,
            title,
            subtitle,
        ],
        check=False,
        timeout=10,
    )


def notify_telegram(report_path: Path) -> bool:
    if not ENQUEUE_SCRIPT.exists():
        print(f"[{ts_prefix()}] [warn] Telegram enqueue script not found: {ENQUEUE_SCRIPT}", file=sys.stderr)
        return False
    proc = subprocess.run(
        ["/opt/homebrew/bin/python3", str(ENQUEUE_SCRIPT), str(report_path), "--timeout", "30"],
        capture_output=True,
        text=True,
        timeout=45,
        check=False,
    )
    out = (proc.stdout + "\n" + proc.stderr).strip()
    print(f"[{ts_prefix()}] [telegram] exit={proc.returncode} output={out}")
    if proc.returncode == 0 and ('"delivered"' in out or "delivered" in out.lower()):
        return True
    return proc.returncode == 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Zero-token NinebotDash release watcher & auto-releaser")
    parser.add_argument("--force", action="store_true", help="Force check & workflow even if tag unchanged")
    parser.add_argument("--no-notify", action="store_true", help="Skip Telegram and macOS notification")
    parser.add_argument("--no-auto-release", action="store_true", help="Only preflight & notify; do not run auto_release.sh")
    parser.add_argument("--dry-run", action="store_true", help="Pass --dry-run to auto_release.sh and do not mutate watcher state")
    args = parser.parse_args()

    state = load_state()
    prev_tag = state.get("last_seen_tag")
    etag = None if (args.force or args.dry_run) else state.get("etag")

    try:
        status, release, new_etag = fetch_latest_release(etag)
    except Exception as exc:
        print(f"[{ts_prefix()}] [error] GitHub API check failed: {exc}", file=sys.stderr)
        return 1

    state["last_checked_at"] = now_shanghai().isoformat(timespec="seconds")

    if status == 304:
        if not args.dry_run:
            save_state(state)
        print(f"[{ts_prefix()}] [ok] 304 Not Modified (last_seen_tag={prev_tag})")
        return 0

    assert release is not None
    latest_tag = release.get("tag_name")

    if not args.force and latest_tag == prev_tag:
        if new_etag:
            state["etag"] = new_etag
        if not args.dry_run:
            save_state(state)
        print(f"[{ts_prefix()}] [ok] No new release (latest={latest_tag})")
        return 0

    print(f"[{ts_prefix()}] [new] Detected release: {prev_tag} -> {latest_tag}")
    preflight = preflight_merge(latest_tag, prev_tag)

    auto_res: dict[str, Any] | None = None
    if preflight["merge_status"] == "clean" and not args.no_auto_release:
        auto_res = run_auto_release(latest_tag, dry_run=args.dry_run)

    report_md = build_report(release, prev_tag, preflight, auto_res=auto_res, dry_run=args.dry_run)

    REPORTS_DIR.mkdir(parents=True, exist_ok=True)
    ts_slug = now_shanghai().strftime("%Y-%m-%d-%H%M%S")
    # Must match telegram-delivery.py whitelist: ninebotdash-YYYY-MM-DD-HHMMSS.md
    report_path = REPORTS_DIR / f"ninebotdash-{ts_slug}.md"
    report_path.write_text(report_md, encoding="utf-8")
    print(f"[{ts_prefix()}] [report] Written: {report_path}")

    old_reports = sorted(REPORTS_DIR.glob("ninebotdash-*.md"), key=lambda f: f.stat().st_mtime, reverse=True)[20:]
    for old_f in old_reports:
        try:
            old_f.unlink()
        except OSError:
            pass

    delivered = True
    if not args.no_notify:
        if auto_res and auto_res.get("attempted"):
            if auto_res["succeeded"]:
                title = "NinebotDash9hao 0-Token 自动发版成功"
                summary_msg = f"✅ 已自动同步并发布 {latest_tag}"
            else:
                title = "NinebotDash9hao 自动同步失败"
                summary_msg = f"⚠️ {latest_tag} 校验/测试失败并已回滚，请 AI 介入"
        elif preflight["merge_status"] == "conflicts":
            title = "NinebotDash 上游更新存在冲突"
            summary_msg = f"⚠️ {latest_tag} 预计 {len(preflight['conflict_files'])} 个文件冲突，需 AI 介入"
        elif preflight["merge_status"] == "clean":
            title = "NinebotDash 新版本发布"
            summary_msg = "0 冲突，可一键同步"
        else:
            title = "NinebotDash 新版本发布"
            summary_msg = "已生成更新简报，详情见 Telegram"

        notify_macos(title, f"{prev_tag} → {latest_tag}", summary_msg)
        delivered = notify_telegram(report_path)

    if delivered and not args.force and not args.dry_run:
        if new_etag:
            state["etag"] = new_etag
        state["last_seen_tag"] = latest_tag
        state["last_notified_tag"] = latest_tag
        save_state(state)
        print(f"[{ts_prefix()}] [state] Updated last_seen_tag -> {latest_tag}")
    elif not args.force and not args.dry_run:
        save_state(state)
        print(f"[{ts_prefix()}] [warn] Delivery not confirmed; keeping previous last_seen_tag for retry")
        return 2

    if auto_res and auto_res.get("attempted") and not auto_res["succeeded"]:
        return 3

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
