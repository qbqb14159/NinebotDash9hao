#!/usr/bin/env python3
# Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
# SPDX-License-Identifier: GPL-3.0-only
"""Automated Release Notes validator for NinebotDash9hao (fail-closed).

Prevents recurring release-note regressions observed in historical releases:
  1. Empty or stale notes that do not match the current `release_tag` and `Build <N>`
     (e.g. shipping Build 35 with Build 34 copy-pasted notes).
  2. Stale artifact filenames (`NinebotDash9hao-*.ipa` / `*.apk`) that do not match
     the current release's expected `ipa_name` / `apk_name`.
  3. Shell double-quote backtick-eating artifacts (e.g. `新增  投屏首屏聚合诊断`)
     or leftover template placeholders (`{{...}}`, `TBD`, `__TODO__`).
  4. Upstream external-controller features (Yanxin / VIT MCU / BlueStone / BST)
     copied verbatim without clarifying that the 4-Tab CustomUI hides their entry.
  5. Identical copy-paste of the previous release's notes (when provided).
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

TOOLS_DIR = Path(__file__).resolve().parent
if str(TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLS_DIR))

from custom_version import (  # noqa: E402
    canonical_apk_name,
    canonical_ipa_name,
    load_release_version,
)

# Artifact filenames mentioned in release notes (with optional .sha256 suffix)
ARTIFACT_FILENAME_RE = re.compile(
    r"\bNinebotDash9hao-[A-Za-z0-9._-]+\.(?:ipa|apk)(?:\.sha256)?\b"
)

# Double-space artifacts right after Chinese release-note verbs (typical of bash eating `...`)
BACKTICK_EATEN_RE = re.compile(
    r"(?:新增|修复|优化|支持|重构|引入|接入|移除|升级|补充)  +(?=[\u4e00-\u9fffA-Za-z])"
)

# Unresolved template placeholders
PLACEHOLDER_RE = re.compile(r"\{\{[^{}]+\}\}|__TODO__|\bTBD\b")

# Upstream external controller terms that are hidden by default in the 4-Tab CustomUI
EXTERNAL_CONTROLLER_TERMS = (
    "外置控制器",
    "外接控制器",
    "雁鑫",
    "VIT MCU",
    "蓝石",
    "BlueStone",
)

# Phrases that explicitly clarify CustomUI hides external controller UI entries
HIDDEN_ENTRY_DISCLAIMER_RE = re.compile(
    r"(?:隐藏[^。\n]{0,20}(?:控制器|入口)|默认隐藏|不可达|不暴露[^。\n]{0,20}控制器|仅保留底层)"
)


def validate_release_notes_text(
    text: str,
    *,
    release_tag: str,
    effective_build: int,
    ipa_name: str | None = None,
    apk_name: str | None = None,
    previous_notes_text: str | None = None,
) -> list[str]:
    """Return a list of validation error messages (empty list means PASS)."""
    errors: list[str] = []
    normalized = text.replace("\r\n", "\n").strip()

    if not normalized:
        return ["Release notes file is empty."]

    # 1. Must mention current release_tag and Build <effective_build>
    if release_tag not in normalized:
        errors.append(
            f"Release notes do not mention current release_tag '{release_tag}' "
            f"(possible stale RELEASE_NOTES.md)."
        )

    build_re = re.compile(rf"\bBuild\s+{effective_build}\b", re.IGNORECASE)
    if not build_re.search(normalized):
        errors.append(
            f"Release notes do not mention current effective build 'Build {effective_build}'."
        )

    # 2. Any mentioned NinebotDash9hao-*.ipa/.apk filenames must match current release
    allowed_assets: set[str] = set()
    if ipa_name:
        allowed_assets.add(ipa_name)
        allowed_assets.add(f"{ipa_name}.sha256")
    if apk_name:
        allowed_assets.add(apk_name)
        allowed_assets.add(f"{apk_name}.sha256")

    if allowed_assets:
        mentioned = sorted(set(ARTIFACT_FILENAME_RE.findall(normalized)))
        mismatched = [name for name in mentioned if name not in allowed_assets]
        if mismatched:
            errors.append(
                f"Release notes reference mismatched/stale artifact filename(s): {mismatched}. "
                f"Expected subset of: {sorted(allowed_assets)}"
            )

    # 3. Check for shell-eaten backtick double spaces & unresolved placeholders
    eaten_hits = BACKTICK_EATEN_RE.findall(normalized)
    if eaten_hits:
        errors.append(
            f"Release notes contain suspicious double-space gap(s) after verb {eaten_hits!r} "
            f"(likely shell-eaten `backticks`; always pass notes via --notes-file)."
        )

    placeholder_hits = PLACEHOLDER_RE.findall(normalized)
    if placeholder_hits:
        errors.append(
            f"Release notes contain unresolved placeholder(s): {sorted(set(placeholder_hits))}"
        )

    # 4. External controller mention must carry CustomUI hidden-entry disclaimer
    matched_ctrl_terms = [
        term for term in EXTERNAL_CONTROLLER_TERMS if term.lower() in normalized.lower()
    ]
    if matched_ctrl_terms and not HIDDEN_ENTRY_DISCLAIMER_RE.search(normalized):
        errors.append(
            f"Release notes mention external controller term(s) {matched_ctrl_terms} without "
            f"clarifying that the 4-Tab CustomUI hides external controller entries by default."
        )

    # 5. Optional duplicate check against previous release notes
    if previous_notes_text is not None:
        prev_norm = previous_notes_text.replace("\r\n", "\n").strip()
        if prev_norm and normalized == prev_norm:
            errors.append(
                "Release notes are byte-identical to the previous release notes."
            )

    return errors


def validate_release_notes_file(
    notes_path: Path,
    *,
    release_tag: str,
    effective_build: int,
    ipa_name: str | None = None,
    apk_name: str | None = None,
    previous_notes_path: Path | None = None,
) -> list[str]:
    if not notes_path.is_file():
        return [f"Release notes file does not exist: {notes_path}"]
    text = notes_path.read_text(encoding="utf-8")
    prev_text = None
    if previous_notes_path is not None and previous_notes_path.is_file():
        prev_text = previous_notes_path.read_text(encoding="utf-8")
    return validate_release_notes_text(
        text,
        release_tag=release_tag,
        effective_build=effective_build,
        ipa_name=ipa_name,
        apk_name=apk_name,
        previous_notes_text=prev_text,
    )


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Validate NinebotDash9hao GitHub Release Notes before publishing"
    )
    parser.add_argument("--notes-file", default="RELEASE_NOTES.md")
    parser.add_argument("--version-config", default=None)
    parser.add_argument("--release-tag", default=None)
    parser.add_argument("--build", "--effective-build", dest="build", type=int, default=None)
    parser.add_argument("--ipa-name", default=None)
    parser.add_argument("--apk-name", default=None)
    parser.add_argument("--previous-notes-file", default=None)
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_arg_parser().parse_args(argv)
    release_tag = args.release_tag
    effective_build = args.build
    ipa_name = args.ipa_name
    apk_name = args.apk_name

    if args.version_config:
        cfg = load_release_version(Path(args.version_config))
        release_tag = release_tag or cfg["release_tag"]
        effective_build = effective_build or int(cfg["effective_build"])
        if not ipa_name:
            ipa_name = canonical_ipa_name(release_tag, effective_build)
        if not apk_name:
            apk_name = canonical_apk_name(release_tag, effective_build)

    if not release_tag or not effective_build:
        print(
            "[FAIL] Must provide --release-tag and --build (or --version-config).",
            file=sys.stderr,
        )
        return 1

    errors = validate_release_notes_file(
        Path(args.notes_file),
        release_tag=release_tag,
        effective_build=effective_build,
        ipa_name=ipa_name,
        apk_name=apk_name,
        previous_notes_path=Path(args.previous_notes_file) if args.previous_notes_file else None,
    )
    if errors:
        print(f"[FAIL] Release notes validation failed ({args.notes_file}):", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1

    print(
        f"[PASS] Release notes verified: {args.notes_file} "
        f"(tag={release_tag}, build={effective_build})"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
