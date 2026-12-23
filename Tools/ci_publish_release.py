#!/usr/bin/env python3
# Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
# SPDX-License-Identifier: GPL-3.0-only
"""Strict, fail-closed GitHub Release publisher for NinebotDash9hao CI (Scheme A).

- Strictly validates custom release_tag (`^v(\\d+\\.\\d+\\.\\d+)-custom\\.([1-9]\\d*)$`),
  baseline short version parity (`base_version == ios_version == android_version`),
  `effective_build` parity across config/iOS/Android, and canonical artifact filenames.
- `allow_version_mismatch` bypass is permanently removed (fail-closed).
- Pre-verifies repository accessibility via `gh api -i repos/<repo>` (HTTP 200 + full_name match).
- Queries tag ref via `gh api -i repos/<repo>/git/ref/tags/<tag>` with explicit timeout:
  * ONLY HTTP 404 (after confirmed repo 200) means tag does not exist.
  * HTTP 200: dereferences annotated tags to final commit SHA and fails closed if commit SHA != --target-sha.
- Published release (`draft == false`): FORBIDS `gh release upload --clobber`; verifies full integrity
  (idempotent exit 0; else exit 1).
- Draft release creation/upload: verifies 4 assets + SHA-256 + final pre-publish tag/Draft identity gate
  before `gh release edit --draft=false`, followed by post-publish closed-loop verification.
"""

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

TOOLS_DIR = Path(__file__).resolve().parent
if str(TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLS_DIR))

from custom_version import (  # noqa: E402
    load_release_version,
    validate_release_consistency,
)
from verify_release_assets import (  # noqa: E402
    fetch_release_record,
    resolve_remote_tag_commit_sha,
    verify_release,
    verify_repo_accessible,
)
from verify_release_notes import validate_release_notes_file  # noqa: E402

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
    build: str,
    ipa_name: str,
    apk_name: str,
    assets_dir: Path,
    notes_file: Path,
    ios_build: str | None = None,
    android_build: str | None = None,
    version_config: Path | None = None,
    api_timeout: float = 30.0,
) -> int:
    # Fail closed if legacy ALLOW_VERSION_MISMATCH env var attempts a bypass
    if os.environ.get("ALLOW_VERSION_MISMATCH", "").strip().lower() in ("1", "true", "yes"):
        raise RuntimeError(
            "ALLOW_VERSION_MISMATCH bypass is permanently disabled (fail-closed security policy)."
        )

    build_str = str(build).strip()
    if not build_str.isdigit() or int(build_str) <= 0:
        raise RuntimeError(f"Invalid --build (must be positive integer): {build!r}")
    effective_build = int(build_str)

    ios_build_int = int(ios_build) if ios_build is not None and str(ios_build).strip() else None
    android_build_int = int(android_build) if android_build is not None and str(android_build).strip() else None

    cfg = None
    if version_config is not None:
        cfg = load_release_version(version_config)

    # 0. Strict Scheme A version consistency check (no bypass allowed)
    validated = validate_release_consistency(
        release_tag=release_tag,
        effective_build=effective_build,
        ios_version=ios_version,
        android_version=android_version,
        ios_build=ios_build_int,
        android_build=android_build_int,
        ipa_name=ipa_name,
        apk_name=apk_name,
        config=cfg,
    )
    print(
        f"[PASS] Custom release version consistency verified: "
        f"{validated['release_tag']} (base={validated['upstream_version']}, "
        f"rev={validated['custom_revision']}, build={effective_build})"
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

    ensure_notes_file(notes_file, release_tag, str(effective_build))
    notes_errors = validate_release_notes_file(
        notes_file,
        release_tag=release_tag,
        effective_build=effective_build,
        ipa_name=ipa_name,
        apk_name=apk_name,
    )
    if notes_errors:
        joined = "; ".join(notes_errors)
        raise RuntimeError(f"Release notes validation failed for {notes_file}: {joined}")
    print(f"[PASS] Release notes content gate verified: {notes_file}")
    release_title = f"九号仪表投屏 {release_tag} (Build {effective_build})"

    # 4. Strict release query & immutability guard (forbid --clobber on published Release)
    rel_record = fetch_release_record(
        gh_bin, repo, release_tag, allow_draft=True, timeout=api_timeout
    )
    tracked_release_id = None

    if rel_record is not None:
        is_draft = bool(rel_record.get("draft"))
        if not is_draft:
            try:
                verify_release(
                    gh_bin=gh_bin,
                    repo=repo,
                    tag=release_tag,
                    expected_sha=target_sha,
                    ipa_name=ipa_name,
                    apk_name=apk_name,
                    effective_build=effective_build,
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
    verify_release(
        gh_bin=gh_bin,
        repo=repo,
        tag=release_tag,
        expected_sha=target_sha,
        ipa_name=ipa_name,
        apk_name=apk_name,
        effective_build=effective_build,
        local_assets_dir=assets_dir,
        allow_draft=True,
        require_tag_ref=False,
        api_timeout=api_timeout,
    )
    print(
        f"[PASS] Draft assets & byte-exact SHA-256 verified (id={tracked_release_id}): {sorted(expected_names)}"
    )

    # 6. Final pre-publish tag & Draft identity gate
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

    # 8. Post-publish closed-loop verification: NEVER delete/overwrite/rollback on failure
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
            effective_build=effective_build,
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

    print(
        f"[PASS] Published & post-publish verified Release {release_tag} "
        f"(id={tracked_release_id}, build={effective_build}) at {target_sha} on {repo}"
    )
    return 0


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Fail-closed GitHub Release publisher for NinebotDash9hao CI")
    parser.add_argument("--repo", default=os.environ.get("GITHUB_REPOSITORY") or "")
    parser.add_argument("--release-tag", default=os.environ.get("RELEASE_TAG") or "")
    parser.add_argument("--target-sha", default=os.environ.get("GITHUB_SHA") or "")
    parser.add_argument("--ios-version", default=os.environ.get("IOS_VERSION") or "")
    parser.add_argument("--android-version", default=os.environ.get("ANDROID_VERSION") or "")
    parser.add_argument("--build", "--effective-build", dest="build", default=os.environ.get("BUILD") or "")
    parser.add_argument("--ios-build", default=os.environ.get("IOS_BUILD") or None)
    parser.add_argument("--android-build", default=os.environ.get("ANDROID_BUILD") or None)
    parser.add_argument("--version-config", default=os.environ.get("VERSION_CONFIG") or None)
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
            build=args.build,
            ios_build=args.ios_build,
            android_build=args.android_build,
            version_config=Path(args.version_config) if args.version_config else None,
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
