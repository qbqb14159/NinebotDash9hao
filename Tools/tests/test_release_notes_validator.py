#!/usr/bin/env python3
# Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
# SPDX-License-Identifier: GPL-3.0-only
"""Unit tests for Tools/verify_release_notes.py and its integration in ci_publish_release.py."""

from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

TOOLS_DIR = Path(__file__).resolve().parent.parent
if str(TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLS_DIR))

import ci_publish_release  # noqa: E402
import verify_release_notes  # noqa: E402


class ReleaseNotesValidatorTests(unittest.TestCase):
    def test_valid_release_notes_pass(self) -> None:
        text = (
            "## 九号仪表投屏 v1.7.2-custom.5 (Build 40)\n\n"
            "- 新增 `CastStartupDiagnostics` 投屏首屏聚合诊断。\n"
            "- 同步上游蓝石（BlueStone / BST）驱动（底层已合入，4-Tab 定制版默认隐藏外接控制器入口）。\n"
            "- 资产：`NinebotDash9hao-1.7.2-custom.5-build40-unsigned.ipa`、"
            "`NinebotDash9hao-Android-1.7.2-custom.5-build40-release.apk`。\n"
        )
        errors = verify_release_notes.validate_release_notes_text(
            text,
            release_tag="v1.7.2-custom.5",
            effective_build=40,
            ipa_name="NinebotDash9hao-1.7.2-custom.5-build40-unsigned.ipa",
            apk_name="NinebotDash9hao-Android-1.7.2-custom.5-build40-release.apk",
        )
        self.assertEqual(errors, [])

    def test_blocks_stale_tag_build_and_asset_filenames(self) -> None:
        # Reproduces historical v1.7.1-custom.1 (Build 35) copy-pasting v1.7.1 (Build 34)
        text = (
            "## 九号仪表投屏 v1.7.1 (Build 34) 更新说明\n\n"
            "1. 下载 `NinebotDash9hao-1.7.1-build34-unsigned.ipa`\n"
            "2. 下载 `NinebotDash9hao-Android-1.7.1-build34-release.apk`\n"
        )
        errors = verify_release_notes.validate_release_notes_text(
            text,
            release_tag="v1.7.1-custom.1",
            effective_build=35,
            ipa_name="NinebotDash9hao-1.7.1-custom.1-build35-unsigned.ipa",
            apk_name="NinebotDash9hao-Android-1.7.1-custom.1-build35-release.apk",
        )
        self.assertTrue(any("v1.7.1-custom.1" in e for e in errors), errors)
        self.assertTrue(any("Build 35" in e for e in errors), errors)
        self.assertTrue(any("mismatched/stale artifact filename" in e for e in errors), errors)

    def test_blocks_shell_eaten_backtick_double_space_and_placeholders(self) -> None:
        # Reproduces historical v1.7.2-custom.2 missing `CastStartupDiagnostics`
        text = (
            "## 九号仪表投屏 v1.7.2-custom.2 (Build 37)\n\n"
            "- 新增  投屏首屏聚合诊断。\n"
            "- 待补充：TBD\n"
        )
        errors = verify_release_notes.validate_release_notes_text(
            text,
            release_tag="v1.7.2-custom.2",
            effective_build=37,
        )
        self.assertTrue(any("double-space" in e for e in errors), errors)
        self.assertTrue(any("placeholder" in e for e in errors), errors)

    def test_blocks_external_controller_without_hidden_disclaimer(self) -> None:
        # Reproduces historical v1.7.1 / v1.7.2-custom.1 copying upstream controller claims
        text = (
            "## 九号仪表投屏 v1.7.2-custom.1 (Build 36)\n\n"
            "- 外置控制器新增支持「蓝石（BlueStone / BST）」只读蓝牙接入。\n"
        )
        errors = verify_release_notes.validate_release_notes_text(
            text,
            release_tag="v1.7.2-custom.1",
            effective_build=36,
        )
        self.assertTrue(any("external controller" in e for e in errors), errors)

    def test_blocks_identical_previous_notes(self) -> None:
        text = "## 九号仪表投屏 v1.7.2-custom.4 (Build 39)\n\n- 更新内容。\n"
        errors = verify_release_notes.validate_release_notes_text(
            text,
            release_tag="v1.7.2-custom.4",
            effective_build=39,
            previous_notes_text=text,
        )
        self.assertTrue(any("byte-identical" in e for e in errors), errors)

    def test_cli_with_version_config(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            cfg_path = tmp_path / "release_version.json"
            cfg_path.write_text(
                json.dumps(
                    {
                        "schema_version": 1,
                        "upstream_tag": "v1.7.2",
                        "upstream_version": "1.7.2",
                        "upstream_build": 35,
                        "release_tag": "v1.7.2-custom.4",
                        "custom_revision": 4,
                        "effective_build": 39,
                        "highest_effective_build": 39,
                        "history": [],
                    }
                ),
                encoding="utf-8",
            )
            notes_path = tmp_path / "RELEASE_NOTES.md"
            notes_path.write_text(
                "## 九号仪表投屏 v1.7.2-custom.4 (Build 39)\n\n"
                "- 资产：`NinebotDash9hao-1.7.2-custom.4-build39-unsigned.ipa`\n",
                encoding="utf-8",
            )
            rc = verify_release_notes.main(
                ["--notes-file", str(notes_path), "--version-config", str(cfg_path)]
            )
            self.assertEqual(rc, 0)

    def test_ci_publish_release_blocks_invalid_notes(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            assets_dir = tmp_path / "assets"
            assets_dir.mkdir()
            ipa_name = "NinebotDash9hao-1.7.2-custom.4-build39-unsigned.ipa"
            apk_name = "NinebotDash9hao-Android-1.7.2-custom.4-build39-release.apk"
            for fname in (ipa_name, f"{ipa_name}.sha256", apk_name, f"{apk_name}.sha256"):
                (assets_dir / fname).write_text("dummy", encoding="utf-8")

            bad_notes = tmp_path / "RELEASE_NOTES.md"
            bad_notes.write_text(
                "## 九号仪表投屏 v1.7.2-custom.1 (Build 36)\n\n- 旧文案未更新。\n",
                encoding="utf-8",
            )

            with (
                mock.patch.object(ci_publish_release, "verify_repo_accessible"),
                mock.patch.object(
                    ci_publish_release, "resolve_remote_tag_commit_sha", return_value=None
                ),
                mock.patch.object(ci_publish_release, "run_gh_cmd") as mock_gh,
            ):
                with self.assertRaises(RuntimeError) as ctx:
                    ci_publish_release.publish_release(
                        gh_bin="gh",
                        repo="qbqb14159/NinebotDash9hao",
                        release_tag="v1.7.2-custom.4",
                        target_sha="a" * 40,
                        ios_version="1.7.2",
                        android_version="1.7.2",
                        build="39",
                        ipa_name=ipa_name,
                        apk_name=apk_name,
                        assets_dir=assets_dir,
                        notes_file=bad_notes,
                    )
                self.assertIn("Release notes validation failed", str(ctx.exception))
                mock_gh.assert_not_called()


if __name__ == "__main__":
    unittest.main()
