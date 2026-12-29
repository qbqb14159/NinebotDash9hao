#!/usr/bin/env python3
"""Regression tests for Static Audit items 27, 28, and 29."""

from __future__ import annotations

import argparse
import importlib.util
import json
import struct
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "Tools"))

import theme_pkg  # noqa: E402
import verify_release_assets  # noqa: E402


def _load_build_registry():
    mod_path = REPO_ROOT / "Tools/registry-template/scripts/build_registry.py"
    spec = importlib.util.spec_from_file_location("build_registry_mod", mod_path)
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _minimal_png(width: int, height: int) -> bytes:
    header = b"\x89PNG\r\n\x1a\n"
    ihdr_data = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    return header + struct.pack(">I", len(ihdr_data)) + b"IHDR" + ihdr_data + b"\x00\x00\x00\x00"


class StaticAudit27To29Tests(unittest.TestCase):
    def test_27_theme_pkg_over_limit_preserves_existing_output(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            src = root / "demo_theme"
            src.mkdir()
            (src / "theme.json").write_text(
                json.dumps(
                    {
                        "schemaVersion": 1,
                        "id": "demo_pkg",
                        "version": "1.0.0",
                        "name": "Demo",
                        "entryFile": "DemoTheme.swift",
                        "entry": "drawDemo",
                    }
                ),
                encoding="utf-8",
            )
            (src / "DemoTheme.swift").write_text(
                "func drawDemo(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {}\n",
                encoding="utf-8",
            )
            out_file = root / "existing.ndtheme"
            original_bytes = b"ORIGINAL-VALID-PACKAGE"
            out_file.write_bytes(original_bytes)

            with mock.patch.object(theme_pkg, "MAX_ZIP_BYTES", 10):
                rc = theme_pkg.cmd_pack(argparse.Namespace(directory=str(src), output=str(out_file)))
            self.assertEqual(rc, 1)
            self.assertTrue(out_file.is_file())
            self.assertEqual(out_file.read_bytes(), original_bytes)

    def test_28_preview_budget_consistent_between_theme_pkg_and_build_registry(self) -> None:
        build_registry = _load_build_registry()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            theme_dir = root / "theme_repo"
            assets_dir = theme_dir / "assets"
            assets_dir.mkdir(parents=True)
            dist_dir = root / "dist"
            dist_dir.mkdir()

            # Sprite = 2048x2048 (16 MiB RGBA) + Preview = 2048x2048 (16 MiB RGBA).
            # Combined = 32 MiB > 24 MiB, but sprite-only = 16 MiB <= 24 MiB.
            # Both theme_pkg.validate_package and build_registry.collect_theme_entry must accept!
            (assets_dir / "gauge.png").write_bytes(_minimal_png(2048, 2048))
            (theme_dir / "cover.png").write_bytes(_minimal_png(2048, 2048))
            (theme_dir / "DemoTheme.swift").write_text(
                "func drawDemo(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {}\n",
                encoding="utf-8",
            )
            (theme_dir / "theme.json").write_text(
                json.dumps(
                    {
                        "schemaVersion": 1,
                        "id": "budget_demo",
                        "version": "1.0.0",
                        "name": "BudgetDemo",
                        "entryFile": "DemoTheme.swift",
                        "entry": "drawDemo",
                        "assets": ["assets/gauge.png"],
                        "preview": "cover.png",
                    }
                ),
                encoding="utf-8",
            )

            summary = theme_pkg.validate_package(theme_dir)
            self.assertEqual(summary["imageCount"], 1)
            self.assertAlmostEqual(float(summary["totalRgbaMB"]), 16.0, places=2)

            entry = build_registry.collect_theme_entry(
                repo_url="https://github.com/tester/budget_demo",
                ref="main",
                subpath="",
                mirrors=[],
                repo_dir=theme_dir,
                commit_sha="a" * 40,
                dist_dir=dist_dir,
            )
            self.assertEqual(entry["id"], "budget_demo")
            self.assertEqual(entry["previewPath"], "dist/previews/hot.tester.budget_demo.png")

    def test_29_workflow_and_sha256_validator_reject_dist_prefix(self) -> None:
        yml = (REPO_ROOT / ".github/workflows/build-ios-ipa.yml").read_text(encoding="utf-8")
        self.assertIn('(cd dist && shasum -a 256 "${IPA_NAME}" > "${IPA_NAME}.sha256")', yml)
        self.assertNotIn('shasum -a 256 "dist/${IPA_NAME}"', yml)

        with tempfile.TemporaryDirectory() as tmp:
            sha_file = Path(tmp) / "NinebotDash9hao-1.7.3-custom.4-build59-unsigned.ipa.sha256"
            digest = "a" * 64
            art = "NinebotDash9hao-1.7.3-custom.4-build59-unsigned.ipa"

            sha_file.write_text(f"{digest}  {art}\n", encoding="utf-8")
            self.assertEqual(verify_release_assets.parse_sha256_file(sha_file, art), digest)

            sha_file.write_text(f"{digest}  dist/{art}\n", encoding="utf-8")
            with self.assertRaises(RuntimeError):
                verify_release_assets.parse_sha256_file(sha_file, art)


if __name__ == "__main__":
    unittest.main()
