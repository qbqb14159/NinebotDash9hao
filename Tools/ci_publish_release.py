#!/usr/bin/env python3
# Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
# SPDX-License-Identifier: GPL-3.0-only
"""Strict, fail-closed GitHub Release publisher for NinebotDash9hao CI.

Phase 3 Rev 3 (P0-4 + P1-3 + P1-2):
- Pre-verifies repository accessibility via `gh api -i repos/<repo>` (HTTP 200 + valid JSON + full_name match).
- Queries tag ref via `gh api -i repos/<repo>/git/ref/tags/<tag>` with explicit timeout:
  * ONLY HTTP 404 (after confirmed repo 200) means tag does not exist.
  * HTTP 403/429/5xx, timeout, malformed JSON, missing object.sha, or annotated-tag deref failure -> exit 1.
  * HTTP 200: dereferences annotated tags to final commit SHA and fails closed if commit SHA != --target-sha.
- Enforces three-way version consistency (v<ios_version> == <tag> == v<android_version>) unless overridden.
- Queries release via `gh api -i repos/<repo>/releases/tags/<tag>` (strictly distinguishing 404 vs errors):
  * Published release (`draft == false`): FORBIDS `gh release upload --clobber`; delegates to
    `verify_release_assets.verify_release` (verifying Tag SHA == --target-sha, exact 4 paired filenames,
    real SHA-256 of downloaded IPA/APK vs .sha256 files, AND byte-exact SHA-256 equality vs local build
    to reject same-size-different-content) -> idempotent exit 0; else exit 1.
  * Confirmed 404: creates Draft Release (`--draft --target <sha>`), uploads 4 assets, verifies all 4 assets
    via `verify_release_assets.verify_release(..., expected_sha=target_sha, allow_draft=True, require_tag_ref=False)`,
    runs a final zero-delay pre-publish tag/Draft identity gate immediately before `gh release edit --draft=false`,
    and performs post-publish closed-loop verification (noting a minimal cross-API concurrency window remains
    between the final gate and `release edit`, which post-publish verification detects and circuit-breaks).
  * Existing Draft Release (`draft == true`): uploads/verifies 4 assets, runs final gate, publishes via `--draft=false`,
    and runs post-publish verification.
"""

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

# Import unified verifier from sibling module in Tools/
TOOLS_DIR = Path(__file__).resolve().parent
if str(TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLS_DIR))

from verify_release_assets import (  # noqa: E402
    fetch_release_record,
    resolve_remote_tag_commit_sha,
    verify_release,
    verify_repo_accessible,
)

SHA40_RE = re.compile(r"^[0-9a-fA-F]{40}$")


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

    if not SHA40_RE.match(target_sha.strip()):
        raise RuntimeError(f"Invalid --target-sha (must be 40-hex): {target_sha!r}")

    # 1. Verify all 4 local release assets exist and are non-empty
    expected_names = [
        ipa_name,
        f"{ipa_name}.sha256",
        apk_name,
        f"{apk_name}.sha256",
    ]
    asset_paths: list[Path] = []
    for name in expected_names:
        path = assets_dir / name
        if not path.is_file() or path.stat().st_size <= 0:
            raise RuntimeError(f"Required release asset missing or empty: {path}")
        asset_paths.append(path)

    # 2. Pre-verify repository accessibility (must be HTTP 200)
    verify_repo_accessible(gh_bin, repo, timeout=api_timeout)
    print(f"[PASS] Repository pre-check verified: {repo} (HTTP 200)")

    # 3. Strict tag ref query & SHA guard (P0-4)
    tag_commit_sha = resolve_remote_tag_commit_sha(gh_bin, repo, release_tag, timeout=api_timeout)
    if tag_commit_sha is not None and tag_commit_sha.lower() != target_sha.lower():
        raise RuntimeError(
            f"Remote tag {release_tag} already exists and points to {tag_commit_sha} "
            f"!= target_sha ({target_sha}). Refusing to overwrite or clobber!"
        )

    ensure_notes_file(notes_file, release_tag, build)
    release_title = f"九号仪表投屏 {release_tag} (Build {build})"

    # 4. Strict release query & P1-3 immutability guard (forbid --clobber on published Release)
    rel_record = fetch_release_record(
        gh_bin, repo, release_tag, allow_draft=True, timeout=api_timeout
    )
    tracked_release_id = None

    if rel_record is not None:
        is_draft = bool(rel_record.get("draft"))
        if not is_draft:
            # Published release: NEVER call `gh release upload --clobber`!
            # Delegate to unified verify_release_assets (Tag SHA + exact 4 paired names + real SHA-256 + local byte-exact match)
            try:
                verify_release(
                    gh_bin=gh_bin,
                    repo=repo,
                    tag=release_tag,
                    expected_sha=target_sha,
                    ipa_name=ipa_name,
                    apk_name=apk_name,
                    local_assets_dir=assets_dir,
                    allow_draft=False,
                    require_tag_ref=True,
                    api_timeout=api_timeout,
                )
            except Exception as exc:
                raise RuntimeError(
                    f"Published release {release_tag} failed integrity check and cannot be clobbered: {exc}"
                ) from exc
            print(
                f"[PASS] Published release {release_tag} already verified at {target_sha} with exact 4 "
                f"paired assets & SHA-256 content match (idempotent exit 0, no --clobber performed)."
            )
            return 0

        # Existing Draft release: record identity and verify target_commitish
        tracked_release_id = rel_record.get("id")
        draft_target = str(rel_record.get("target_commitish") or "").strip()
        if SHA40_RE.match(draft_target) and draft_target.lower() != target_sha.lower():
            raise RuntimeError(
                f"Existing draft release {release_tag} targets {draft_target} != {target_sha}; refusing to overwrite!"
            )
        print(
            f"[INFO] Draft release {release_tag} (id={tracked_release_id}) exists; "
            f"uploading/verifying 4 assets and publishing..."
        )
        run_gh_cmd(
            gh_bin,
            ["release", "upload", release_tag, *[str(p) for p in asset_paths], "--repo", repo, "--clobber"],
            timeout=180.0,
        )
    else:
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
        created_rel = fetch_release_record(
            gh_bin, repo, release_tag, allow_draft=True, timeout=api_timeout
        )
        if created_rel is None or not created_rel.get("draft"):
            raise RuntimeError(
                f"Draft release {release_tag} could not be confirmed immediately after creation: {created_rel}"
            )
        tracked_release_id = created_rel.get("id")
        run_gh_cmd(
            gh_bin,
            ["release", "upload", release_tag, *[str(p) for p in asset_paths], "--repo", repo],
            timeout=180.0,
        )

    # 5. Draft asset download & byte-exact SHA-256 verification BEFORE final identity/tag gate
    #    (passes expected_sha=target_sha with require_tag_ref=False so any existing tag drift is blocked immediately)
    verify_release(
        gh_bin=gh_bin,
        repo=repo,
        tag=release_tag,
        expected_sha=target_sha,
        ipa_name=ipa_name,
        apk_name=apk_name,
        local_assets_dir=assets_dir,
        allow_draft=True,
        require_tag_ref=False,
        api_timeout=api_timeout,
    )
    print(
        f"[PASS] Draft assets & byte-exact SHA-256 verified (id={tracked_release_id}): {sorted(expected_names)}"
    )

    # 6. Final pre-publish tag & Draft identity gate (immediately before `gh release edit --draft=false`, zero heavy work in between)
    pre_tag_sha = resolve_remote_tag_commit_sha(gh_bin, repo, release_tag, timeout=api_timeout)
    if pre_tag_sha is not None and pre_tag_sha.lower() != target_sha.lower():
        raise RuntimeError(
            f"Pre-publish gate blocked: remote tag {release_tag} drifted to {pre_tag_sha} "
            f"!= target_sha ({target_sha}). Refusing to publish Draft!"
        )

    pre_rel = fetch_release_record(
        gh_bin, repo, release_tag, allow_draft=True, timeout=api_timeout
    )
    if pre_rel is None:
        raise RuntimeError(
            f"Pre-publish gate blocked: Draft release {release_tag} disappeared before publish!"
        )
    if not pre_rel.get("draft"):
        raise RuntimeError(
            f"Pre-publish gate blocked: release {release_tag} is no longer a Draft (concurrent publish detected)!"
        )
    if str(pre_rel.get("tag_name") or "") != release_tag:
        raise RuntimeError(
            f"Pre-publish gate blocked: Draft tag_name {pre_rel.get('tag_name')!r} != {release_tag!r}"
        )
    if tracked_release_id is not None and pre_rel.get("id") != tracked_release_id:
        raise RuntimeError(
            f"Pre-publish gate blocked: Draft release id changed "
            f"(expected={tracked_release_id}, actual={pre_rel.get('id')})"
        )
    if pre_tag_sha is None:
        pre_target = str(pre_rel.get("target_commitish") or "").strip()
        if not SHA40_RE.match(pre_target) or pre_target.lower() != target_sha.lower():
            raise RuntimeError(
                f"Pre-publish gate blocked: Draft target_commitish ({pre_target!r}) "
                f"does not match exact 40-hex target_sha ({target_sha})"
            )
    print(
        f"[PASS] Final pre-publish gate verified (id={tracked_release_id}, "
        f"pre_tag_sha={pre_tag_sha or 'absent(target_commitish matched)'})"
    )

    # 7. Publish Draft Release immediately after final gate
    #    Note: GitHub API does not provide cross-request atomicity between step 6 and `release edit`;
    #    a minimal concurrency window remains, mitigated by step 8 post-publish verification & circuit-break.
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
    print(f"[INFO] Published Draft Release {release_tag} on {repo}; running post-publish verification...")

    # 7. Post-publish closed-loop verification (P0-2): NEVER delete/overwrite/rollback on failure
    try:
        post_rel = fetch_release_record(
            gh_bin, repo, release_tag, allow_draft=False, timeout=api_timeout
        )
        if post_rel is None:
            raise RuntimeError(f"Published release {release_tag} not found after --draft=false")
        if post_rel.get("draft"):
            raise RuntimeError(f"Release {release_tag} is still marked draft=true after --draft=false")
        if str(post_rel.get("tag_name") or "") != release_tag:
            raise RuntimeError(
                f"Published release tag_name mismatch: {post_rel.get('tag_name')!r} != {release_tag!r}"
            )
        if tracked_release_id is not None and post_rel.get("id") != tracked_release_id:
            raise RuntimeError(
                f"Published release id mismatch: expected={tracked_release_id}, actual={post_rel.get('id')}"
            )
        verify_release(
            gh_bin=gh_bin,
            repo=repo,
            tag=release_tag,
            expected_sha=target_sha,
            ipa_name=ipa_name,
            apk_name=apk_name,
            local_assets_dir=assets_dir,
            allow_draft=False,
            require_tag_ref=True,
            api_timeout=api_timeout,
        )
    except Exception as exc:
        print(
            f"[POST-PUBLISH-ALERT] [CIRCUIT-OPEN] Release {release_tag} (id={tracked_release_id}) "
            f"failed post-publish verification against target_sha={target_sha}: {exc}. "
            f"Refusing automatic overwrite/delete/rollback; manual inspection required.",
            file=sys.stderr,
        )
        raise RuntimeError(
            f"[POST-PUBLISH-ALERT] [CIRCUIT-OPEN] Post-publish verification failed for {release_tag}: {exc}"
        ) from exc

    print(f"[PASS] Published & post-publish verified Release {release_tag} (id={tracked_release_id}) at {target_sha} on {repo}")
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
