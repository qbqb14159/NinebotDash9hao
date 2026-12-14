#!/usr/bin/env python3
# Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
# SPDX-License-Identifier: GPL-3.0-only
"""Strict, fail-closed GitHub Release publisher for NinebotDash9hao CI.

Phase 3 Rev 2 (P0-4 + P1-3):
- Pre-verifies repository accessibility via `gh api -i repos/<repo>` (HTTP 200 + valid JSON + full_name match).
- Queries tag ref via `gh api -i repos/<repo>/git/ref/tags/<tag>` with explicit timeout:
  * ONLY HTTP 404 (after confirmed repo 200) means tag does not exist.
  * HTTP 403/429/5xx, timeout, malformed JSON, missing object.sha, or annotated-tag deref failure -> exit 1.
  * HTTP 200: dereferences annotated tags to final commit SHA and fails closed if commit SHA != --target-sha.
- Enforces three-way version consistency (v<ios_version> == <tag> == v<android_version>) unless overridden.
- Queries release via `gh api -i repos/<repo>/releases/tags/<tag>` (strictly distinguishing 404 vs errors):
  * Published release (`draft == false`): FORBIDS `gh release upload --clobber`; verifies tag SHA == --target-sha
    and all 4 expected assets exist, are non-empty, and match local build sizes -> idempotent exit 0; else exit 1.
  * Confirmed 404: creates Draft Release (`--draft --target <sha>`), uploads 4 assets, verifies all 4 assets
    are present and non-empty, then atomically publishes via `gh release edit --draft=false`.
  * Existing Draft Release (`draft == true`): uploads/verifies 4 assets and publishes via `--draft=false`.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from pathlib import Path
from typing import Any


HTTP_STATUS_RE = re.compile(r"^HTTP/\S+\s+(\d{3})\b")


def parse_http_response(raw_stdout: str) -> tuple[int | None, str]:
    """Parse HTTP status code and response body from `gh api -i` output.

    Handles possible proxy/redirect multi-header blocks by selecting the final HTTP response block.
    """
    if not raw_stdout:
        return None, ""

    # Normalize CRLF to LF for uniform splitting
    text = raw_stdout.replace("\r\n", "\n")
    status_code: int | None = None
    body = text

    # Peel off one or more leading HTTP header blocks (e.g., 100 Continue or redirects)
    while text.startswith("HTTP/"):
        sep_idx = text.find("\n\n")
        if sep_idx == -1:
            header_block = text
            rest = ""
        else:
            header_block = text[:sep_idx]
            rest = text[sep_idx + 2 :]
        first_line = header_block.splitlines()[0].strip() if header_block else ""
        m = HTTP_STATUS_RE.match(first_line)
        if not m:
            return None, ""
        status_code = int(m.group(1))
        body = rest
        if rest.startswith("HTTP/"):
            text = rest
        else:
            break

    return status_code, body


def gh_api_get(
    gh_bin: str,
    endpoint: str,
    *,
    timeout: float = 30.0,
) -> tuple[int | None, Any, str]:
    """Execute `gh api -i <endpoint>` and return (http_status, parsed_json_or_none, error_msg).

    Never treats non-404 errors, timeouts, missing HTTP headers, or malformed JSON as 404.
    """
    try:
        proc = subprocess.run(
            [gh_bin, "api", "-i", endpoint],
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
    except subprocess.TimeoutExpired:
        return None, None, f"gh api -i {endpoint} timed out after {timeout}s"
    except OSError as exc:
        return None, None, f"gh api -i {endpoint} execution failed: {exc}"

    status_code, body = parse_http_response(proc.stdout)
    if status_code is None:
        err_detail = (proc.stderr or proc.stdout or "").strip() or f"exit={proc.returncode}"
        return None, None, f"gh api -i {endpoint} returned no valid HTTP status ({err_detail})"

    body_stripped = body.strip()
    if not body_stripped:
        if status_code == 404:
            return 404, None, ""
        return status_code, None, f"gh api -i {endpoint} returned HTTP {status_code} with empty body"

    try:
        parsed = json.loads(body_stripped)
    except json.JSONDecodeError as exc:
        return status_code, None, f"gh api -i {endpoint} returned invalid JSON (HTTP {status_code}): {exc}"

    return status_code, parsed, ""


def run_gh_cmd(gh_bin: str, args: list[str], *, timeout: float = 120.0) -> subprocess.CompletedProcess[str]:
    try:
        proc = subprocess.run(
            [gh_bin, *args],
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
    except subprocess.TimeoutExpired as exc:
        raise RuntimeError(f"gh {' '.join(args[:3])} timed out after {timeout}s") from exc
    if proc.returncode != 0:
        detail = (proc.stderr or proc.stdout or "").strip() or f"exit={proc.returncode}"
        raise RuntimeError(f"gh {' '.join(args[:3])} failed (exit={proc.returncode}): {detail}")
    return proc


def verify_repo_accessible(gh_bin: str, repo: str, *, timeout: float) -> None:
    status, data, err = gh_api_get(gh_bin, f"repos/{repo}", timeout=timeout)
    if status != 200 or not isinstance(data, dict):
        raise RuntimeError(
            f"Repository pre-check failed for {repo}: status={status}, err={err or data}"
        )
    full_name = str(data.get("full_name") or "")
    if full_name.lower() != repo.lower():
        raise RuntimeError(
            f"Repository pre-check full_name mismatch: expected={repo!r}, actual={full_name!r}"
        )
    print(f"[PASS] Repository pre-check verified: {full_name} (HTTP 200)")


def resolve_remote_tag_commit_sha(
    gh_bin: str,
    repo: str,
    tag: str,
    *,
    timeout: float,
) -> str | None:
    """Return remote tag's dereferenced commit SHA if HTTP 200, or None ONLY on confirmed HTTP 404.

    All other statuses (403, 429, 5xx), timeouts, malformed JSON, missing fields, or deref failures raise.
    """
    status, data, err = gh_api_get(gh_bin, f"repos/{repo}/git/ref/tags/{tag}", timeout=timeout)
    if status == 404:
        print(f"[INFO] Remote tag {tag} confirmed absent (HTTP 404)")
        return None
    if status != 200 or not isinstance(data, dict):
        raise RuntimeError(
            f"Remote tag query failed closed for {tag}: HTTP {status} ({err or data})"
        )

    obj = data.get("object")
    if not isinstance(obj, dict):
        raise RuntimeError(f"Remote tag {tag} response missing 'object' dict: {data}")

    sha = str(obj.get("sha") or "").strip()
    obj_type = str(obj.get("type") or "").strip()
    if not sha or not obj_type:
        raise RuntimeError(f"Remote tag {tag} response missing object.sha or object.type: {obj}")

    # Dereference annotated tag objects (bounded to avoid infinite cycles)
    depth = 0
    while obj_type == "tag":
        depth += 1
        if depth > 5:
            raise RuntimeError(f"Annotated tag dereference exceeded max depth for {tag}")
        t_status, t_data, t_err = gh_api_get(gh_bin, f"repos/{repo}/git/tags/{sha}", timeout=timeout)
        if t_status != 200 or not isinstance(t_data, dict):
            raise RuntimeError(
                f"Annotated tag dereference failed for {tag} ({sha}): HTTP {t_status} ({t_err or t_data})"
            )
        t_obj = t_data.get("object")
        if not isinstance(t_obj, dict):
            raise RuntimeError(f"Annotated tag object {sha} missing 'object' dict: {t_data}")
        sha = str(t_obj.get("sha") or "").strip()
        obj_type = str(t_obj.get("type") or "").strip()
        if not sha or not obj_type:
            raise RuntimeError(f"Annotated tag object {tag} missing dereferenced sha/type: {t_obj}")

    if obj_type != "commit":
        raise RuntimeError(f"Remote tag {tag} resolved to unexpected object type {obj_type!r} (sha={sha})")

    print(f"[INFO] Remote tag {tag} exists and resolves to commit {sha}")
    return sha


def verify_assets_dict(
    assets_list: Any,
    expected_sizes: dict[str, int],
    *,
    strict_size_match: bool = True,
) -> list[str]:
    """Return list of discrepancy messages (empty list means all 4 assets verified)."""
    if not isinstance(assets_list, list):
        return ["release assets field is not a list"]

    actual: dict[str, int] = {}
    for item in assets_list:
        if isinstance(item, dict) and item.get("name"):
            actual[str(item["name"])] = int(item.get("size") or 0)

    problems: list[str] = []
    for name, exp_size in sorted(expected_sizes.items()):
        act_size = actual.get(name)
        if act_size is None:
            problems.append(f"missing asset: {name}")
        elif act_size <= 0:
            problems.append(f"empty asset: {name} (size={act_size})")
        elif strict_size_match and act_size != exp_size:
            problems.append(f"size mismatch for {name}: remote={act_size} != local={exp_size}")
    return problems


def ensure_notes_file(notes_path: Path, release_tag: str, build: str) -> Path:
    if not notes_path.is_file():
        notes_path.write_text(
            f"## 九号仪表投屏 {release_tag} (Build {build})\n\n"
            f"适用于九号全彩 TFT 仪表的自定义运动仪表投屏工具（iOS 16.0+ 未签名 IPA & Android 8.0+ APK）。\n",
            encoding="utf-8",
        )
    return notes_path


def publish_release(
    *,
    gh_bin: str,
    repo: str,
    release_tag: str,
    target_sha: str,
    ios_version: str,
    android_version: str,
    allow_version_mismatch: bool,
    build: str,
    ipa_name: str,
    apk_name: str,
    assets_dir: Path,
    notes_file: Path,
    api_timeout: float = 30.0,
) -> int:
    # 0. Three-way version consistency check
    if not allow_version_mismatch:
        if f"v{ios_version}" != release_tag or f"v{android_version}" != release_tag:
            raise RuntimeError(
                f"Version mismatch! release_tag={release_tag}, iOS=v{ios_version}, "
                f"Android=v{android_version} (set allow_version_mismatch=true to override)."
            )
        print(
            f"[PASS] Three-way version consistency verified: "
            f"{release_tag} == iOS v{ios_version} == Android v{android_version}"
        )
    else:
        print(
            "::warning::Skipping three-way version consistency check because allow_version_mismatch=true"
        )

    # 1. Verify all 4 local release assets exist and are non-empty
    expected_names = [
        ipa_name,
        f"{ipa_name}.sha256",
        apk_name,
        f"{apk_name}.sha256",
    ]
    asset_paths: list[Path] = []
    expected_sizes: dict[str, int] = {}
    for name in expected_names:
        path = assets_dir / name
        if not path.is_file() or path.stat().st_size <= 0:
            raise RuntimeError(f"Required release asset missing or empty: {path}")
        asset_paths.append(path)
        expected_sizes[name] = path.stat().st_size

    # 2. Pre-verify repository accessibility (must be HTTP 200)
    verify_repo_accessible(gh_bin, repo, timeout=api_timeout)

    # 3. Strict tag ref query & SHA guard (P0-4)
    tag_commit_sha = resolve_remote_tag_commit_sha(gh_bin, repo, release_tag, timeout=api_timeout)
    if tag_commit_sha is not None and tag_commit_sha != target_sha:
        raise RuntimeError(
            f"Remote tag {release_tag} already exists and points to {tag_commit_sha} "
            f"!= target_sha ({target_sha}). Refusing to overwrite or clobber!"
        )

    ensure_notes_file(notes_file, release_tag, build)
    release_title = f"九号仪表投屏 {release_tag} (Build {build})"

    # 4. Strict release query & P1-3 immutability guard (forbid --clobber on published Release)
    rel_status, rel_data, rel_err = gh_api_get(
        gh_bin, f"repos/{repo}/releases/tags/{release_tag}", timeout=api_timeout
    )

    if rel_status == 200 and isinstance(rel_data, dict):
        is_draft = bool(rel_data.get("draft"))
        if not is_draft:
            # Published release: NEVER call `gh release upload --clobber`!
            if tag_commit_sha is None:
                raise RuntimeError(
                    f"Published release {release_tag} exists but remote git tag ref is missing; "
                    f"refusing to clobber, manual intervention required."
                )
            if tag_commit_sha != target_sha:
                raise RuntimeError(
                    f"Published release {release_tag} tag SHA ({tag_commit_sha}) != target_sha ({target_sha}); "
                    f"refusing to clobber!"
                )
            problems = verify_assets_dict(
                rel_data.get("assets"), expected_sizes, strict_size_match=True
            )
            if problems:
                raise RuntimeError(
                    f"Published release {release_tag} cannot be clobbered and has asset discrepancies: "
                    f"{'; '.join(problems)}"
                )
            print(
                f"[PASS] Published release {release_tag} already verified at {target_sha} with all 4 "
                f"matching non-empty assets (idempotent exit 0, no --clobber performed)."
            )
            return 0

        # Existing Draft release: verify target_commitish if it is a full commit SHA
        draft_target = str(rel_data.get("target_commitish") or "").strip()
        if re.fullmatch(r"[0-9a-fA-F]{40}", draft_target) and draft_target.lower() != target_sha.lower():
            raise RuntimeError(
                f"Existing draft release {release_tag} targets {draft_target} != {target_sha}; refusing to overwrite!"
            )
        print(f"[INFO] Draft release {release_tag} exists; uploading/verifying 4 assets and publishing...")
        run_gh_cmd(
            gh_bin,
            ["release", "upload", release_tag, *[str(p) for p in asset_paths], "--repo", repo, "--clobber"],
            timeout=180.0,
        )
    elif rel_status == 404:
        print(f"[INFO] Creating Draft Release {release_tag} targeting {target_sha} on {repo}...")
        run_gh_cmd(
            gh_bin,
            [
                "release",
                "create",
                release_tag,
                "--draft",
                "--target",
                target_sha,
                "--repo",
                repo,
                "--title",
                release_title,
                "--notes-file",
                str(notes_file),
            ],
            timeout=60.0,
        )
        run_gh_cmd(
            gh_bin,
            ["release", "upload", release_tag, *[str(p) for p in asset_paths], "--repo", repo],
            timeout=180.0,
        )
    else:
        raise RuntimeError(
            f"Release query failed closed for {release_tag}: HTTP {rel_status} ({rel_err or rel_data})"
        )

    # 5. Re-query release assets before atomically publishing Draft -> Published
    view_proc = run_gh_cmd(
        gh_bin,
        ["release", "view", release_tag, "--repo", repo, "--json", "assets"],
        timeout=api_timeout,
    )
    try:
        view_data = json.loads(view_proc.stdout)
    except json.JSONDecodeError as exc:
        raise RuntimeError(f"gh release view returned invalid JSON: {exc}") from exc

    problems = verify_assets_dict(
        view_data.get("assets"), expected_sizes, strict_size_match=True
    )
    if problems:
        raise RuntimeError(f"Release asset verification failed before publish: {'; '.join(problems)}")
    print(f"[PASS] Verified all {len(expected_sizes)} non-empty release assets: {sorted(expected_sizes)}")

    # 6. Atomically publish Draft Release
    run_gh_cmd(
        gh_bin,
        [
            "release",
            "edit",
            release_tag,
            "--draft=false",
            "--repo",
            repo,
            "--title",
            release_title,
            "--notes-file",
            str(notes_file),
        ],
        timeout=60.0,
    )
    print(f"[PASS] Published Release {release_tag} atomically on {repo}")
    return 0


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Fail-closed GitHub Release publisher for NinebotDash9hao CI")
    parser.add_argument("--repo", default=os.environ.get("GITHUB_REPOSITORY") or "")
    parser.add_argument("--release-tag", default=os.environ.get("RELEASE_TAG") or "")
    parser.add_argument("--target-sha", default=os.environ.get("GITHUB_SHA") or "")
    parser.add_argument("--ios-version", default=os.environ.get("IOS_VERSION") or "")
    parser.add_argument("--android-version", default=os.environ.get("ANDROID_VERSION") or "")
    parser.add_argument(
        "--allow-version-mismatch",
        action="store_true",
        default=(os.environ.get("ALLOW_VERSION_MISMATCH", "").lower() == "true"),
    )
    parser.add_argument("--build", default=os.environ.get("BUILD") or "")
    parser.add_argument("--ipa-name", default=os.environ.get("IPA_NAME") or "")
    parser.add_argument("--apk-name", default=os.environ.get("APK_NAME") or "")
    parser.add_argument("--assets-dir", default="release-assets")
    parser.add_argument("--notes-file", default="RELEASE_NOTES.md")
    parser.add_argument(
        "--gh-bin",
        default=os.environ.get("GH_BIN") or os.environ.get("NINEBOTDASH_GH_BIN") or "gh",
    )
    parser.add_argument(
        "--api-timeout",
        type=float,
        default=float(os.environ.get("NINEBOTDASH_CI_API_TIMEOUT_SEC") or "30"),
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_arg_parser()
    args = parser.parse_args(argv)

    missing = [
        name
        for name, val in (
            ("--repo", args.repo),
            ("--release-tag", args.release_tag),
            ("--target-sha", args.target_sha),
            ("--ios-version", args.ios_version),
            ("--android-version", args.android_version),
            ("--build", args.build),
            ("--ipa-name", args.ipa_name),
            ("--apk-name", args.apk_name),
        )
        if not str(val).strip()
    ]
    if missing:
        print(f"::error::[CI-PUBLISH FAILED] Missing required arguments: {', '.join(missing)}", file=sys.stderr)
        return 1

    try:
        return publish_release(
            gh_bin=args.gh_bin,
            repo=args.repo,
            release_tag=args.release_tag,
            target_sha=args.target_sha,
            ios_version=args.ios_version,
            android_version=args.android_version,
            allow_version_mismatch=args.allow_version_mismatch,
            build=args.build,
            ipa_name=args.ipa_name,
            apk_name=args.apk_name,
            assets_dir=Path(args.assets_dir),
            notes_file=Path(args.notes_file),
            api_timeout=args.api_timeout,
        )
    except Exception as exc:
        print(f"::error::[CI-PUBLISH FAILED] {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
