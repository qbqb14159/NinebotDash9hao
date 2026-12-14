#!/usr/bin/env python3
"""Comprehensive Scheme A unit tests for custom_version, verify_artifact_version,
verify_release_assets, ci_publish_release, and auto_release.sh --local-bump.
"""

from __future__ import annotations

import base64
import hashlib
import json
import os
import plistlib
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import zipfile
from pathlib import Path
from typing import Any

TOOLS_DIR = Path(__file__).resolve().parent.parent
FORK_REPO = TOOLS_DIR.parent
if str(TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLS_DIR))

import custom_version  # noqa: E402
import verify_artifact_version  # noqa: E402
import verify_fork_invariants  # noqa: E402

CUSTOM_VERSION_SCRIPT = TOOLS_DIR / "custom_version.py"
VERIFY_ARTIFACT_SCRIPT = TOOLS_DIR / "verify_artifact_version.py"
VERIFY_ASSETS_SCRIPT = TOOLS_DIR / "verify_release_assets.py"
CI_PUBLISH_SCRIPT = TOOLS_DIR / "ci_publish_release.py"
AUTO_RELEASE_SCRIPT = TOOLS_DIR / "auto_release.sh"


def _seed_config(
    *,
    upstream_tag: str = "v1.7.1",
    upstream_version: str = "1.7.1",
    upstream_build: int = 34,
    release_tag: str = "v1.7.1-custom.1",
    custom_revision: int = 1,
    effective_build: int = 35,
    highest_effective_build: int = 35,
) -> dict[str, Any]:
    return {
        "schema_version": 1,
        "upstream_tag": upstream_tag,
        "upstream_version": upstream_version,
        "upstream_build": upstream_build,
        "release_tag": release_tag,
        "custom_revision": custom_revision,
        "effective_build": effective_build,
        "highest_effective_build": highest_effective_build,
        "history": [
            {
                "upstream_tag": upstream_tag,
                "release_tag": release_tag,
                "custom_revision": custom_revision,
                "upstream_build": upstream_build,
                "effective_build": effective_build,
                "kind": "upstream",
            }
        ],
    }


def _build_synthetic_ipa(
    dest: Path,
    *,
    short_version: str,
    build: str,
    custom_release_tag: str,
) -> Path:
    plist_bytes = plistlib.dumps(
        {
            "CFBundleIdentifier": "com.zyfzsi.NinebotDash",
            "CFBundleShortVersionString": short_version,
            "CFBundleVersion": build,
            "CustomReleaseTag": custom_release_tag,
        },
        fmt=plistlib.FMT_XML,
    )
    with zipfile.ZipFile(dest, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("Payload/NinebotDash.app/Info.plist", plist_bytes)
    return dest


def _build_synthetic_axml(version_name: str, version_code: int) -> bytes:
    """Construct a minimal valid Android Binary XML (AXML) manifest with versionName & versionCode."""
    strings = ["versionCode", "versionName", "manifest", version_name]

    # Encode string pool in UTF-16LE
    encoded_strings = bytearray()
    offsets: list[int] = []
    for s in strings:
        offsets.append(len(encoded_strings))
        u16 = s.encode("utf-16-le")
        encoded_strings.extend(struct.pack("<H", len(s)))
        encoded_strings.extend(u16)
        encoded_strings.extend(b"\x00\x00")
    while len(encoded_strings) % 4 != 0:
        encoded_strings.append(0)

    sp_header_size = 28
    offsets_bytes = struct.pack(f"<{len(offsets)}I", *offsets)
    strings_start = sp_header_size + len(offsets_bytes)
    sp_size = strings_start + len(encoded_strings)
    string_pool_chunk = (
        struct.pack(
            "<HHIIIIII",
            verify_artifact_version.RES_STRING_POOL_TYPE,
            sp_header_size,
            sp_size,
            len(strings),
            0,  # styleCount
            0,  # flags (UTF-16)
            strings_start,
            0,  # stylesStart
        )
        + offsets_bytes
        + bytes(encoded_strings)
    )

    # Resource ID map chunk (maps string indices 0 and 1 to Android framework attr IDs)
    res_map_ids = [
        verify_artifact_version.ATTR_RES_ID_VERSION_CODE,
        verify_artifact_version.ATTR_RES_ID_VERSION_NAME,
    ]
    res_map_chunk = struct.pack(
        "<HHI",
        verify_artifact_version.RES_XML_RESOURCE_MAP_TYPE,
        8,
        8 + 4 * len(res_map_ids),
    ) + struct.pack(f"<{len(res_map_ids)}I", *res_map_ids)

    # Start element chunk for <manifest android:versionCode=... android:versionName=...>
    attr_version_code = struct.pack(
        "<iiiHBBI",
        -1,  # ns
        0,   # name -> "versionCode"
        -1,  # rawValue
        8,   # TypedValue.size
        0,   # res0
        verify_artifact_version.TYPE_INT_DEC,
        int(version_code),
    )
    attr_version_name = struct.pack(
        "<iiiHBBI",
        -1,  # ns
        1,   # name -> "versionName"
        3,   # rawValue -> version_name
        8,   # TypedValue.size
        0,   # res0
        verify_artifact_version.TYPE_STRING,
        3,   # data -> string index 3
    )
    attr_ext = struct.pack(
        "<iiHHHHHH",
        -1,  # ns
        2,   # name -> "manifest"
        20,  # attrStart (relative to attrExt)
        20,  # attrSize
        2,   # attrCount
        0,   # idIndex
        0,   # classIndex
        0,   # styleIndex
    )
    start_elem_body = attr_ext + attr_version_code + attr_version_name
    start_elem_chunk = (
        struct.pack(
            "<HHIII",
            verify_artifact_version.RES_XML_START_ELEMENT_TYPE,
            16,
            16 + len(start_elem_body),
            1,   # lineNumber
            0xFFFFFFFF,  # comment
        )
        + start_elem_body
    )

    body = string_pool_chunk + res_map_chunk + start_elem_chunk
    return struct.pack("<HHI", verify_artifact_version.RES_XML_TYPE, 8, 8 + len(body)) + body


def _build_synthetic_apk(
    dest: Path,
    *,
    version_name: str,
    version_code: int,
    custom_release_tag: str = "",
    include_meta: bool = True,
    raw_meta_bytes: bytes | None = None,
) -> Path:
    axml = _build_synthetic_axml(version_name, version_code)
    with zipfile.ZipFile(dest, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("AndroidManifest.xml", axml)
        if raw_meta_bytes is not None:
            zf.writestr("assets/custom_release_meta.json", raw_meta_bytes)
        elif include_meta:
            zf.writestr(
                "assets/custom_release_meta.json",
                json.dumps({"custom_release_tag": custom_release_tag}) + "\n",
            )
    return dest


def _git(cwd: Path, *args: str, check: bool = True) -> subprocess.CompletedProcess[str]:
    env = os.environ.copy()
    env["GIT_TERMINAL_PROMPT"] = "0"
    env.setdefault("GIT_AUTHOR_NAME", "SchemeA Test")
    env.setdefault("GIT_AUTHOR_EMAIL", "schemea@example.local")
    env.setdefault("GIT_COMMITTER_NAME", "SchemeA Test")
    env.setdefault("GIT_COMMITTER_EMAIL", "schemea@example.local")
    return subprocess.run(
        ["git", "-C", str(cwd), *args],
        capture_output=True,
        text=True,
        check=check,
        env=env,
    )


class CustomVersionSchemeATests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="nbd-scheme-a-")
        self.tmp_dir = Path(self._tmp.name)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    # 1. Consecutive upstream upgrades + upstream build jump higher than custom build
    def test_01_consecutive_upstream_upgrades_and_upstream_build_jump(self) -> None:
        cfg = _seed_config(
            upstream_tag="v1.7.1",
            upstream_version="1.7.1",
            upstream_build=34,
            release_tag="v1.7.1-custom.1",
            custom_revision=1,
            effective_build=35,
            highest_effective_build=35,
        )
        # Local bump first so custom_revision becomes 3 and effective_build becomes 37
        cfg, changed = custom_version.plan_local_bump(cfg, "1.7.1", 34)
        self.assertTrue(changed)
        self.assertEqual((cfg["release_tag"], cfg["effective_build"]), ("v1.7.1-custom.2", 36))
        cfg, changed = custom_version.plan_local_bump(cfg, "1.7.1", 34)
        self.assertTrue(changed)
        self.assertEqual((cfg["release_tag"], cfg["effective_build"]), ("v1.7.1-custom.3", 37))

        # Upstream upgrade v1.7.2 with smaller upstream_build=35 -> build continues monotonically to 38, rev resets to 1
        cfg, changed = custom_version.plan_upstream_release(cfg, "v1.7.2", 35)
        self.assertTrue(changed)
        self.assertEqual(cfg["upstream_tag"], "v1.7.2")
        self.assertEqual(cfg["release_tag"], "v1.7.2-custom.1")
        self.assertEqual(cfg["custom_revision"], 1)
        self.assertEqual(cfg["effective_build"], 38)
        self.assertEqual(cfg["highest_effective_build"], 38)

        # Upstream upgrade v1.8.0 with upstream_build=50 (> highest_effective_build=38) -> jumps to 51, rev resets to 1
        cfg, changed = custom_version.plan_upstream_release(cfg, "v1.8.0", 50)
        self.assertTrue(changed)
        self.assertEqual(cfg["upstream_tag"], "v1.8.0")
        self.assertEqual(cfg["release_tag"], "v1.8.0-custom.1")
        self.assertEqual(cfg["custom_revision"], 1)
        self.assertEqual(cfg["effective_build"], 51)
        self.assertEqual(cfg["highest_effective_build"], 51)

    # 2. Local custom bumps + auto_release.sh --local-bump --dry-run
    def test_02_local_custom_bumps_and_auto_release_local_bump_dry_run(self) -> None:
        cfg_path = self.tmp_dir / "release_version.json"
        custom_version.save_release_version(cfg_path, _seed_config())

        # CLI bump-local #1 -> custom.2, build 36
        p1 = subprocess.run(
            [
                sys.executable, str(CUSTOM_VERSION_SCRIPT),
                "--config", str(cfg_path),
                "bump-local",
                "--upstream-version", "1.7.1",
                "--upstream-build", "34",
                "--write", "--json",
            ],
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(p1.returncode, 0, p1.stdout + p1.stderr)
        d1 = json.loads(p1.stdout)
        self.assertEqual(d1["release_tag"], "v1.7.1-custom.2")
        self.assertEqual(d1["effective_build"], 36)
        self.assertEqual(d1["ipa_name"], "NinebotDash9hao-1.7.1-custom.2-build36-unsigned.ipa")
        self.assertEqual(d1["apk_name"], "NinebotDash9hao-Android-1.7.1-custom.2-build36-release.apk")

        # CLI bump-local #2 -> custom.3, build 37
        p2 = subprocess.run(
            [
                sys.executable, str(CUSTOM_VERSION_SCRIPT),
                "--config", str(cfg_path),
                "bump-local",
                "--upstream-version", "1.7.1",
                "--upstream-build", "34",
                "--write", "--json",
            ],
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(p2.returncode, 0, p2.stdout + p2.stderr)
        d2 = json.loads(p2.stdout)
        self.assertEqual(d2["release_tag"], "v1.7.1-custom.3")
        self.assertEqual(d2["effective_build"], 37)

        # Test auto_release.sh --local-bump --dry-run in an isolated git fixture
        fx_root = self.tmp_dir / "local-bump-fx"
        fx_root.mkdir()
        origin_bare = fx_root / "origin.git"
        upstream_bare = fx_root / "upstream.git"
        dev_repo = fx_root / "dev-repo"
        _git(fx_root, "init", "--bare", "--initial-branch=custom", str(origin_bare))
        _git(fx_root, "init", "--bare", "--initial-branch=main", str(upstream_bare))
        _git(fx_root, "clone", str(origin_bare), str(dev_repo))
        _git(dev_repo, "config", "user.name", "SchemeA Test")
        _git(dev_repo, "config", "user.email", "schemea@example.local")
        _git(dev_repo, "remote", "add", "upstream", str(upstream_bare))
        _git(dev_repo, "checkout", "-B", "custom")

        (dev_repo / "iOSApp").mkdir(parents=True)
        (dev_repo / "iOSApp" / "Info.plist").write_bytes(
            plistlib.dumps(
                {"CFBundleShortVersionString": "1.7.1", "CFBundleVersion": "34"},
                fmt=plistlib.FMT_XML,
            )
        )
        (dev_repo / "AndroidApp" / "app").mkdir(parents=True)
        (dev_repo / "AndroidApp" / "app" / "build.gradle.kts").write_text(
            'defaultConfig {\n  versionCode = resolvedCustomVersionCode ?: 34\n  versionName = "1.7.1"\n}\n',
            encoding="utf-8",
        )
        (dev_repo / "Custom").mkdir(parents=True)
        custom_version.save_release_version(dev_repo / "Custom" / "release_version.json", _seed_config())
        (dev_repo / "Tools").mkdir(parents=True)
        (dev_repo / "Tools" / "custom_version.py").write_text(
            CUSTOM_VERSION_SCRIPT.read_text(encoding="utf-8"), encoding="utf-8"
        )
        _git(dev_repo, "add", ".")
        _git(dev_repo, "commit", "-m", "chore: seed custom repo at v1.7.1-custom.1")
        _git(dev_repo, "push", "-u", "origin", "custom")

        env = os.environ.copy()
        env["NINEBOTDASH_REPO_DIR"] = str(dev_repo)
        env["NINEBOTDASH_SKIP_LOCAL_TESTS"] = "1"
        env["NINEBOTDASH_SKIP_HEAVY_BUILDS"] = "1"
        env["NINEBOTDASH_AUTO_RELEASE_LOCK_DIR"] = str(fx_root / "ar.lock.d")
        p_ar = subprocess.run(
            ["bash", str(AUTO_RELEASE_SCRIPT), "--local-bump", "--dry-run"],
            cwd=str(dev_repo),
            capture_output=True, text=True, check=False, env=env,
        )
        self.assertEqual(p_ar.returncode, 0, p_ar.stdout + p_ar.stderr)
        self.assertIn("UPSTREAM_TAG=v1.7.1", p_ar.stdout)
        self.assertIn("RELEASE_TAG=v1.7.1-custom.2", p_ar.stdout)
        self.assertIn("CUSTOM_REVISION=2", p_ar.stdout)
        self.assertIn("EFFECTIVE_BUILD=36", p_ar.stdout)
        # Main repo must remain untouched after --dry-run
        disk_cfg = custom_version.load_release_version(dev_repo / "Custom" / "release_version.json")
        self.assertEqual(disk_cfg["release_tag"], "v1.7.1-custom.1")
        self.assertEqual(disk_cfg["effective_build"], 35)

    # 3. Monotonic build enforcement (rejects regression & invalid tags)
    def test_03_monotonic_build_and_strict_tag_validation(self) -> None:
        # Reject plain upstream tag, custom.0, bad suffix
        for bad_tag in ("v1.7.1", "1.7.1-custom.1", "v1.7.1-custom.0", "v1.7.1-custom.-1", "v1.7-custom.1"):
            with self.subTest(bad_tag=bad_tag):
                with self.assertRaises(ValueError):
                    custom_version.parse_custom_release_tag(bad_tag)

        # Reject effective_build <= upstream_build
        bad_cfg = _seed_config(upstream_build=34, effective_build=34, highest_effective_build=34)
        with self.assertRaises(ValueError):
            custom_version.validate_config_schema(bad_cfg)

        # Reject non-monotonic history
        non_mono = _seed_config()
        non_mono["history"].append(
            {
                "upstream_tag": "v1.7.1",
                "release_tag": "v1.7.1-custom.2",
                "custom_revision": 2,
                "upstream_build": 34,
                "effective_build": 35,  # same as previous -> must reject!
                "kind": "local",
            }
        )
        with self.assertRaises(ValueError):
            custom_version.validate_config_schema(non_mono)

    # 4. Retry reuse without drift
    def test_04_retry_reuse_zero_drift(self) -> None:
        cfg = _seed_config()
        # Upstream upgrade v1.7.2 -> v1.7.2-custom.1, build 36
        cfg2, changed = custom_version.plan_upstream_release(cfg, "v1.7.2", 35)
        self.assertTrue(changed)
        self.assertEqual((cfg2["release_tag"], cfg2["effective_build"]), ("v1.7.2-custom.1", 36))

        # Retry same upstream tag -> reuses exact release_tag & effective_build, changed=False
        cfg_retry, changed_retry = custom_version.plan_upstream_release(
            cfg2, "v1.7.2", 35, reuse_release_tag="v1.7.2-custom.1", reuse_effective_build=36
        )
        self.assertFalse(changed_retry)
        self.assertEqual(cfg_retry["release_tag"], "v1.7.2-custom.1")
        self.assertEqual(cfg_retry["effective_build"], 36)

        # Retry with drifted build -> fails closed
        with self.assertRaises(ValueError):
            custom_version.plan_upstream_release(
                cfg2, "v1.7.2", 35, reuse_release_tag="v1.7.2-custom.1", reuse_effective_build=37
            )

        # Local bump retry reuse -> idempotent without incrementing custom_revision or build
        cfg_loc, changed_loc = custom_version.plan_local_bump(cfg2, "1.7.2", 35)
        self.assertTrue(changed_loc)
        self.assertEqual((cfg_loc["release_tag"], cfg_loc["effective_build"]), ("v1.7.2-custom.2", 37))

        cfg_loc_retry, changed_loc_retry = custom_version.plan_local_bump(
            cfg_loc, "1.7.2", 35, reuse_release_tag="v1.7.2-custom.2", reuse_effective_build=37
        )
        self.assertFalse(changed_loc_retry)
        self.assertEqual((cfg_loc_retry["release_tag"], cfg_loc_retry["effective_build"]), ("v1.7.2-custom.2", 37))

    # 5. Concurrent lock protection on release_version.json
    def test_05_concurrent_config_write_lock_serializes_bumps(self) -> None:
        cfg_path = self.tmp_dir / "concurrent_release_version.json"
        custom_version.save_release_version(cfg_path, _seed_config())

        results: list[tuple[str, int]] = []
        errors: list[Exception] = []
        lock_for_list = threading.Lock()

        def _worker() -> None:
            try:
                p = subprocess.run(
                    [
                        sys.executable, str(CUSTOM_VERSION_SCRIPT),
                        "--config", str(cfg_path),
                        "bump-local",
                        "--upstream-version", "1.7.1",
                        "--upstream-build", "34",
                        "--write", "--json",
                    ],
                    capture_output=True, text=True, check=False,
                )
                if p.returncode != 0:
                    raise RuntimeError(p.stderr)
                data = json.loads(p.stdout)
                with lock_for_list:
                    results.append((data["release_tag"], int(data["effective_build"])))
            except Exception as exc:
                with lock_for_list:
                    errors.append(exc)

        threads = [threading.Thread(target=_worker) for _ in range(4)]
        for t in threads:
            t.start()
        for t in threads:
            t.join(timeout=30)

        self.assertEqual(errors, [])
        self.assertEqual(len(results), 4)
        # All 4 concurrent bumps must produce 4 distinct strictly monotonic builds (36, 37, 38, 39)
        self.assertEqual(
            sorted(results, key=lambda x: x[1]),
            [
                ("v1.7.1-custom.2", 36),
                ("v1.7.1-custom.3", 37),
                ("v1.7.1-custom.4", 38),
                ("v1.7.1-custom.5", 39),
            ],
        )

    # 6. verify_artifact_version.py on real synthetic IPA zip & binary AXML APK
    def test_06_verify_artifact_version_ipa_and_apk(self) -> None:
        ipa_ok = _build_synthetic_ipa(
            self.tmp_dir / "NinebotDash9hao-1.7.1-custom.1-build35-unsigned.ipa",
            short_version="1.7.1",
            build="35",
            custom_release_tag="v1.7.1-custom.1",
        )
        p_ipa_ok = subprocess.run(
            [
                sys.executable, str(VERIFY_ARTIFACT_SCRIPT), "ipa", str(ipa_ok),
                "--expected-short-version", "1.7.1",
                "--expected-build", "35",
                "--expected-release-tag", "v1.7.1-custom.1",
                "--json",
            ],
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(p_ipa_ok.returncode, 0, p_ipa_ok.stdout + p_ipa_ok.stderr)
        self.assertTrue(json.loads(p_ipa_ok.stdout)["ok"])

        # Mismatched IPA build or CustomReleaseTag -> exit 1
        p_ipa_bad_build = subprocess.run(
            [
                sys.executable, str(VERIFY_ARTIFACT_SCRIPT), "ipa", str(ipa_ok),
                "--expected-short-version", "1.7.1",
                "--expected-build", "36",
                "--expected-release-tag", "v1.7.1-custom.1",
            ],
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(p_ipa_bad_build.returncode, 1)
        self.assertIn("CFBundleVersion", p_ipa_bad_build.stderr)

        p_ipa_bad_tag = subprocess.run(
            [
                sys.executable, str(VERIFY_ARTIFACT_SCRIPT), "ipa", str(ipa_ok),
                "--expected-short-version", "1.7.1",
                "--expected-build", "35",
                "--expected-release-tag", "v1.7.1-custom.2",
            ],
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(p_ipa_bad_tag.returncode, 1)
        self.assertIn("CustomReleaseTag", p_ipa_bad_tag.stderr)

        # Synthetic binary AXML APK (tested via built-in AXML parser by passing empty PATH for aapt2)
        apk_ok = _build_synthetic_apk(
            self.tmp_dir / "NinebotDash9hao-Android-1.7.1-custom.1-build35-release.apk",
            version_name="1.7.1",
            version_code=35,
            custom_release_tag="v1.7.1-custom.1",
        )
        env_no_aapt2 = os.environ.copy()
        env_no_aapt2["PATH"] = str(self.tmp_dir / "empty-path")
        p_apk_ok = subprocess.run(
            [
                sys.executable, str(VERIFY_ARTIFACT_SCRIPT), "apk", str(apk_ok),
                "--expected-short-version", "1.7.1",
                "--expected-build", "35",
                "--expected-release-tag", "v1.7.1-custom.1",
                "--json",
            ],
            capture_output=True, text=True, check=False, env=env_no_aapt2,
        )
        self.assertEqual(p_apk_ok.returncode, 0, p_apk_ok.stdout + p_apk_ok.stderr)
        apk_res = json.loads(p_apk_ok.stdout)
        self.assertEqual(apk_res["method"], "axml")
        self.assertEqual(apk_res["version_name"], "1.7.1")
        self.assertEqual(apk_res["version_code"], 35)
        self.assertEqual(apk_res["custom_release_tag"], "v1.7.1-custom.1")

        # Mismatched APK versionCode -> exit 1
        p_apk_bad = subprocess.run(
            [
                sys.executable, str(VERIFY_ARTIFACT_SCRIPT), "apk", str(apk_ok),
                "--expected-short-version", "1.7.1",
                "--expected-build", "34",
                "--expected-release-tag", "v1.7.1-custom.1",
            ],
            capture_output=True, text=True, check=False, env=env_no_aapt2,
        )
        self.assertEqual(p_apk_bad.returncode, 1)
        self.assertIn("versionCode", p_apk_bad.stderr)

    # 7. ci_publish_release.py fail-closed checks & verify_release_assets.py canonical custom naming
    def test_07_ci_publish_and_verify_assets_fail_closed_checks(self) -> None:
        assets_dir = self.tmp_dir / "assets"
        assets_dir.mkdir()
        ipa_name = "NinebotDash9hao-1.7.1-custom.1-build35-unsigned.ipa"
        apk_name = "NinebotDash9hao-Android-1.7.1-custom.1-build35-release.apk"
        ipa_bytes = b"IPA-DATA-35"
        apk_bytes = b"APK-DATA-35"
        (assets_dir / ipa_name).write_bytes(ipa_bytes)
        (assets_dir / f"{ipa_name}.sha256").write_text(
            f"{hashlib.sha256(ipa_bytes).hexdigest()}  {ipa_name}\n", encoding="utf-8"
        )
        (assets_dir / apk_name).write_bytes(apk_bytes)
        (assets_dir / f"{apk_name}.sha256").write_text(
            f"{hashlib.sha256(apk_bytes).hexdigest()}  {apk_name}\n", encoding="utf-8"
        )
        notes = self.tmp_dir / "notes.md"
        notes.write_text("notes\n", encoding="utf-8")

        # 7a. Reject non-custom tag v1.7.1
        p_non_custom = subprocess.run(
            [
                sys.executable, str(CI_PUBLISH_SCRIPT),
                "--repo", "qbqb14159/NinebotDash9hao",
                "--release-tag", "v1.7.1",
                "--target-sha", "a" * 40,
                "--ios-version", "1.7.1",
                "--android-version", "1.7.1",
                "--build", "35",
                "--ipa-name", ipa_name,
                "--apk-name", apk_name,
                "--assets-dir", str(assets_dir),
                "--notes-file", str(notes),
            ],
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(p_non_custom.returncode, 1)
        self.assertIn("Invalid custom release_tag", p_non_custom.stderr)

        # 7b. Reject ALLOW_VERSION_MISMATCH=1 environment variable
        env_bypass = os.environ.copy()
        env_bypass["ALLOW_VERSION_MISMATCH"] = "1"
        p_env_bypass = subprocess.run(
            [
                sys.executable, str(CI_PUBLISH_SCRIPT),
                "--repo", "qbqb14159/NinebotDash9hao",
                "--release-tag", "v1.7.1-custom.1",
                "--target-sha", "a" * 40,
                "--ios-version", "1.7.1",
                "--android-version", "1.7.1",
                "--build", "35",
                "--ipa-name", ipa_name,
                "--apk-name", apk_name,
                "--assets-dir", str(assets_dir),
                "--notes-file", str(notes),
            ],
            capture_output=True, text=True, check=False, env=env_bypass,
        )
        self.assertEqual(p_env_bypass.returncode, 1)
        self.assertIn("permanently disabled", p_env_bypass.stderr)

        # 7c. Reject ios_build != effective_build
        p_build_mismatch = subprocess.run(
            [
                sys.executable, str(CI_PUBLISH_SCRIPT),
                "--repo", "qbqb14159/NinebotDash9hao",
                "--release-tag", "v1.7.1-custom.1",
                "--target-sha", "a" * 40,
                "--ios-version", "1.7.1",
                "--android-version", "1.7.1",
                "--ios-build", "34",
                "--android-build", "35",
                "--build", "35",
                "--ipa-name", ipa_name,
                "--apk-name", apk_name,
                "--assets-dir", str(assets_dir),
                "--notes-file", str(notes),
            ],
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(p_build_mismatch.returncode, 1)
        self.assertIn("iOS build mismatch", p_build_mismatch.stderr)

        # 7d. verify_release_assets.py canonical custom naming & --effective-build mismatch
        mock_gh = self.tmp_dir / "mock-gh"
        sha = "b" * 40
        ipa_sha_bytes = (assets_dir / f"{ipa_name}.sha256").read_bytes()
        apk_sha_bytes = (assets_dir / f"{apk_name}.sha256").read_bytes()
        release_obj = {
            "tag_name": "v1.7.1-custom.1",
            "draft": False,
            "target_commitish": sha,
            "html_url": "https://example.invalid/releases/tag/v1.7.1-custom.1",
            "assets": [
                {"name": ipa_name, "size": len(ipa_bytes)},
                {"name": f"{ipa_name}.sha256", "size": len(ipa_sha_bytes)},
                {"name": apk_name, "size": len(apk_bytes)},
                {"name": f"{apk_name}.sha256", "size": len(apk_sha_bytes)},
            ],
        }
        mock_gh.write_text(
            f"#!{sys.executable}\n"
            "import json, shutil, sys\n"
            "from pathlib import Path\n"
            f"REL = {repr(release_obj)}\n"
            f"SHA = {sha!r}\n"
            f"SRC = Path({str(assets_dir)!r})\n"
            "argv = sys.argv[1:]\n"
            "if argv[:1] == ['api']:\n"
            "    ep = argv[-1]\n"
            "    if ep == 'repos/qbqb14159/NinebotDash9hao':\n"
            "        body = {'full_name': 'qbqb14159/NinebotDash9hao'}\n"
            "    elif '/git/ref/tags/' in ep:\n"
            "        body = {'ref': 'refs/tags/v1.7.1-custom.1', 'object': {'type': 'commit', 'sha': SHA}}\n"
            "    else:\n"
            "        body = REL\n"
            "    sys.stdout.write('HTTP/2.0 200 OK\\r\\n\\r\\n' + json.dumps(body))\n"
            "    sys.exit(0)\n"
            "if argv[:2] == ['release', 'download']:\n"
            "    dest = Path(argv[argv.index('--dir') + 1])\n"
            "    dest.mkdir(parents=True, exist_ok=True)\n"
            "    for f in SRC.iterdir():\n"
            "        shutil.copy2(f, dest / f.name)\n"
            "    sys.exit(0)\n"
            "sys.exit(1)\n",
            encoding="utf-8",
        )
        mock_gh.chmod(0o755)

        p_va_ok = subprocess.run(
            [
                sys.executable, str(VERIFY_ASSETS_SCRIPT),
                "--repo", "qbqb14159/NinebotDash9hao",
                "--tag", "v1.7.1-custom.1",
                "--effective-build", "35",
                "--expected-sha", sha,
                "--gh-bin", str(mock_gh),
                "--json",
            ],
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(p_va_ok.returncode, 0, p_va_ok.stdout + p_va_ok.stderr)

        p_va_bad_build = subprocess.run(
            [
                sys.executable, str(VERIFY_ASSETS_SCRIPT),
                "--repo", "qbqb14159/NinebotDash9hao",
                "--tag", "v1.7.1-custom.1",
                "--effective-build", "36",
                "--expected-sha", sha,
                "--gh-bin", str(mock_gh),
                "--json",
            ],
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(p_va_bad_build.returncode, 1)

    # 8. APK assets/custom_release_meta.json positive & fail-closed negative verification
    def test_08_verify_apk_custom_release_meta_positive_and_negative(self) -> None:
        env_no_aapt2 = os.environ.copy()
        env_no_aapt2["PATH"] = str(self.tmp_dir / "empty-path")

        # 8a. Positive: custom release tag matches
        apk_custom = _build_synthetic_apk(
            self.tmp_dir / "apk-custom.apk",
            version_name="1.7.1",
            version_code=35,
            custom_release_tag="v1.7.1-custom.1",
        )
        p_custom_ok = subprocess.run(
            [
                sys.executable, str(VERIFY_ARTIFACT_SCRIPT), "apk", str(apk_custom),
                "--expected-short-version", "1.7.1",
                "--expected-build", "35",
                "--expected-release-tag", "v1.7.1-custom.1",
                "--json",
            ],
            capture_output=True, text=True, check=False, env=env_no_aapt2,
        )
        self.assertEqual(p_custom_ok.returncode, 0, p_custom_ok.stdout + p_custom_ok.stderr)
        self.assertEqual(json.loads(p_custom_ok.stdout)["custom_release_tag"], "v1.7.1-custom.1")

        # 8b. Positive: default upstream empty tag matches --expected-release-tag ""
        apk_default = _build_synthetic_apk(
            self.tmp_dir / "apk-default.apk",
            version_name="1.7.1",
            version_code=34,
            custom_release_tag="",
        )
        p_default_ok = subprocess.run(
            [
                sys.executable, str(VERIFY_ARTIFACT_SCRIPT), "apk", str(apk_default),
                "--expected-short-version", "1.7.1",
                "--expected-build", "34",
                "--expected-release-tag", "",
                "--json",
            ],
            capture_output=True, text=True, check=False, env=env_no_aapt2,
        )
        self.assertEqual(p_default_ok.returncode, 0, p_default_ok.stdout + p_default_ok.stderr)
        self.assertEqual(json.loads(p_default_ok.stdout)["custom_release_tag"], "")

        # 8c. Negative: missing assets/custom_release_meta.json -> fail closed
        apk_missing = _build_synthetic_apk(
            self.tmp_dir / "apk-missing-meta.apk",
            version_name="1.7.1",
            version_code=35,
            include_meta=False,
        )
        p_missing = subprocess.run(
            [
                sys.executable, str(VERIFY_ARTIFACT_SCRIPT), "apk", str(apk_missing),
                "--expected-short-version", "1.7.1",
                "--expected-build", "35",
                "--expected-release-tag", "v1.7.1-custom.1",
            ],
            capture_output=True, text=True, check=False, env=env_no_aapt2,
        )
        self.assertEqual(p_missing.returncode, 1)
        self.assertIn("assets/custom_release_meta.json missing", p_missing.stderr)

        # 8d. Negative: malformed JSON in assets/custom_release_meta.json -> fail closed
        apk_bad_json = _build_synthetic_apk(
            self.tmp_dir / "apk-bad-json.apk",
            version_name="1.7.1",
            version_code=35,
            raw_meta_bytes=b"{not-valid-json",
        )
        p_bad_json = subprocess.run(
            [
                sys.executable, str(VERIFY_ARTIFACT_SCRIPT), "apk", str(apk_bad_json),
                "--expected-short-version", "1.7.1",
                "--expected-build", "35",
                "--expected-release-tag", "v1.7.1-custom.1",
            ],
            capture_output=True, text=True, check=False, env=env_no_aapt2,
        )
        self.assertEqual(p_bad_json.returncode, 1)
        self.assertIn("Invalid JSON", p_bad_json.stderr)

        # 8e. Negative: mismatched custom_release_tag (custom vs wrong custom, and empty vs custom) -> fail closed
        p_mismatch = subprocess.run(
            [
                sys.executable, str(VERIFY_ARTIFACT_SCRIPT), "apk", str(apk_custom),
                "--expected-short-version", "1.7.1",
                "--expected-build", "35",
                "--expected-release-tag", "v1.7.1-custom.2",
            ],
            capture_output=True, text=True, check=False, env=env_no_aapt2,
        )
        self.assertEqual(p_mismatch.returncode, 1)
        self.assertIn("custom_release_tag", p_mismatch.stderr)

        p_empty_vs_custom = subprocess.run(
            [
                sys.executable, str(VERIFY_ARTIFACT_SCRIPT), "apk", str(apk_default),
                "--expected-short-version", "1.7.1",
                "--expected-build", "34",
                "--expected-release-tag", "v1.7.1-custom.1",
            ],
            capture_output=True, text=True, check=False, env=env_no_aapt2,
        )
        self.assertEqual(p_empty_vs_custom.returncode, 1)
        self.assertIn("custom_release_tag", p_empty_vs_custom.stderr)

    @staticmethod
    def _write_invariant_repo(
        repo: Path,
        *,
        upstream_version: str,
        upstream_build: int,
        version_code_line: str | None = None,
        ios_build: int | None = None,
    ) -> None:
        (repo / "iOSApp" / "CustomUI").mkdir(parents=True, exist_ok=True)
        (repo / "iOSApp" / "Info.plist").write_bytes(
            plistlib.dumps(
                {
                    "CFBundleShortVersionString": upstream_version,
                    "CFBundleVersion": str(upstream_build if ios_build is None else ios_build),
                },
                fmt=plistlib.FMT_XML,
            )
        )
        (repo / "iOSApp" / "CustomUI" / "CustomRootView.swift").write_text(
            'let tagKey = "CustomReleaseTag"\nfunc customAboutVersionLabel() -> String { "" }\n',
            encoding="utf-8",
        )
        kt_dir = repo / "AndroidApp" / "app" / "src" / "main" / "java" / "com" / "zyfzsi" / "ninebotdash" / "ui" / "custom"
        kt_dir.mkdir(parents=True, exist_ok=True)
        (kt_dir / "CustomRootScreen.kt").write_text(
            'const val META = "custom_release_meta.json"\n'
            'const val TAG = "CUSTOM_RELEASE_TAG"\n'
            'fun aboutVersionLabel(): String = ""\n',
            encoding="utf-8",
        )
        vc_line = version_code_line if version_code_line is not None else f"versionCode = {upstream_build}"
        gradle_text = (
            "android {\n"
            "    defaultConfig {\n"
            '        applicationId = "com.zyfzsi.ninebotdash"\n'
            "        minSdk = 26\n"
            "        targetSdk = 35\n"
            "        vectorDrawables {\n"
            "            useSupportLibrary = true\n"
            "        }\n"
            f"        {vc_line}\n"
            f'        versionName = "{upstream_version}"\n'
            "    }\n"
            "}\n"
            "androidComponents {\n"
            "    onVariants { variant ->\n"
            '        val customVersionCode = providers.gradleProperty("customVersionCode").orNull\n'
            '        val customReleaseTag = providers.gradleProperty("customReleaseTag").orNull\n'
            "        // output.versionCode + CUSTOM_RELEASE_TAG + custom_release_meta.json\n"
            "    }\n"
            "}\n"
        )
        (repo / "AndroidApp" / "app" / "build.gradle.kts").write_text(gradle_text, encoding="utf-8")

    # 9. Upstream Build 34 -> 35 -> 40 dynamic invariant regression (no hardcoded 34)
    def test_09_verify_fork_invariants_upstream_build_34_35_40_positive(self) -> None:
        repo = self.tmp_dir / "inv-pos-repo"
        (repo / "Custom").mkdir(parents=True, exist_ok=True)

        # Step 1: v1.7.1 / Build 34
        self._write_invariant_repo(repo, upstream_version="1.7.1", upstream_build=34)
        custom_version.save_release_version(repo / "Custom" / "release_version.json", _seed_config())
        checker_34 = verify_fork_invariants.InvariantChecker(skip_sync_checks=True, root=repo)
        checker_34.check_custom_version_invariants()
        self.assertEqual(checker_34.failures, [], f"Build 34 invariant failures: {checker_34.failures}")
        effective_builds = [35]

        # Step 2: v1.7.2 / Build 35 -> Step 3: v1.8.0 / Build 40
        for upstream_tag, upstream_ver, upstream_build in (
            ("v1.7.2", "1.7.2", 35),
            ("v1.8.0", "1.8.0", 40),
        ):
            self._write_invariant_repo(repo, upstream_version=upstream_ver, upstream_build=upstream_build)
            proc = subprocess.run(
                [
                    sys.executable,
                    str(CUSTOM_VERSION_SCRIPT),
                    "--repo-root",
                    str(repo),
                    "prepare-upstream",
                    "--upstream-tag",
                    upstream_tag,
                    "--write",
                    "--json",
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
            payload = json.loads(proc.stdout)
            self.assertEqual(payload["upstream_build"], upstream_build)
            self.assertGreater(payload["effective_build"], effective_builds[-1])
            self.assertGreater(payload["effective_build"], upstream_build)
            effective_builds.append(payload["effective_build"])

            checker = verify_fork_invariants.InvariantChecker(skip_sync_checks=True, root=repo)
            checker.check_custom_version_invariants()
            self.assertEqual(
                checker.failures,
                [],
                f"{upstream_tag} (Build {upstream_build}) invariant failures: {checker.failures}",
            )

        self.assertEqual(effective_builds, [35, 36, 41])

    # 10. Negative invariants: polluted defaultConfig expression & baseline build mismatch
    def test_10_verify_fork_invariants_default_config_negative_cases(self) -> None:
        # Negative A1: defaultConfig uses custom variable expression
        repo_a1 = self.tmp_dir / "inv-neg-a1"
        (repo_a1 / "Custom").mkdir(parents=True, exist_ok=True)
        self._write_invariant_repo(
            repo_a1,
            upstream_version="1.7.2",
            upstream_build=35,
            version_code_line="versionCode = resolvedCustomVersionCode",
        )
        custom_version.save_release_version(
            repo_a1 / "Custom" / "release_version.json",
            _seed_config(
                upstream_tag="v1.7.2",
                upstream_version="1.7.2",
                upstream_build=35,
                release_tag="v1.7.2-custom.1",
                effective_build=36,
                highest_effective_build=36,
            ),
        )
        c_a1 = verify_fork_invariants.InvariantChecker(skip_sync_checks=True, root=repo_a1)
        c_a1.check_custom_version_invariants()
        self.assertTrue(c_a1.failures, "Expected failure when defaultConfig uses resolvedCustomVersionCode")

        # Negative A2: defaultConfig uses findProperty expression
        repo_a2 = self.tmp_dir / "inv-neg-a2"
        (repo_a2 / "Custom").mkdir(parents=True, exist_ok=True)
        self._write_invariant_repo(
            repo_a2,
            upstream_version="1.7.2",
            upstream_build=35,
            version_code_line='versionCode = (findProperty("customVersionCode") as String?)?.toInt() ?: 35',
        )
        custom_version.save_release_version(
            repo_a2 / "Custom" / "release_version.json",
            _seed_config(
                upstream_tag="v1.7.2",
                upstream_version="1.7.2",
                upstream_build=35,
                release_tag="v1.7.2-custom.1",
                effective_build=36,
                highest_effective_build=36,
            ),
        )
        c_a2 = verify_fork_invariants.InvariantChecker(skip_sync_checks=True, root=repo_a2)
        c_a2.check_custom_version_invariants()
        self.assertTrue(c_a2.failures, "Expected failure when defaultConfig uses findProperty")

        # Negative A3: defaultConfig uses non-positive integer literal (0)
        repo_a3 = self.tmp_dir / "inv-neg-a3"
        (repo_a3 / "Custom").mkdir(parents=True, exist_ok=True)
        self._write_invariant_repo(
            repo_a3,
            upstream_version="1.7.2",
            upstream_build=35,
            version_code_line="versionCode = 0",
        )
        custom_version.save_release_version(
            repo_a3 / "Custom" / "release_version.json",
            _seed_config(
                upstream_tag="v1.7.2",
                upstream_version="1.7.2",
                upstream_build=35,
                release_tag="v1.7.2-custom.1",
                effective_build=36,
                highest_effective_build=36,
            ),
        )
        c_a3 = verify_fork_invariants.InvariantChecker(skip_sync_checks=True, root=repo_a3)
        c_a3.check_custom_version_invariants()
        self.assertTrue(c_a3.failures, "Expected failure when defaultConfig.versionCode is 0")

        # Negative B1: defaultConfig has pure int 34 while upstream baseline is 35
        repo_b1 = self.tmp_dir / "inv-neg-b1"
        (repo_b1 / "Custom").mkdir(parents=True, exist_ok=True)
        self._write_invariant_repo(
            repo_b1,
            upstream_version="1.7.2",
            upstream_build=35,
            version_code_line="versionCode = 34",
        )
        custom_version.save_release_version(
            repo_b1 / "Custom" / "release_version.json",
            _seed_config(
                upstream_tag="v1.7.2",
                upstream_version="1.7.2",
                upstream_build=35,
                release_tag="v1.7.2-custom.1",
                effective_build=36,
                highest_effective_build=36,
            ),
        )
        c_b1 = verify_fork_invariants.InvariantChecker(skip_sync_checks=True, root=repo_b1)
        c_b1.check_custom_version_invariants()
        self.assertTrue(c_b1.failures, "Expected failure when defaultConfig.versionCode (34) != upstream_build (35)")

        # Negative B2: iOS Info.plist CFBundleVersion (36) conflicts with defaultConfig (35) & release_version.json (35)
        repo_b2 = self.tmp_dir / "inv-neg-b2"
        (repo_b2 / "Custom").mkdir(parents=True, exist_ok=True)
        self._write_invariant_repo(
            repo_b2,
            upstream_version="1.7.2",
            upstream_build=35,
            ios_build=36,
        )
        custom_version.save_release_version(
            repo_b2 / "Custom" / "release_version.json",
            _seed_config(
                upstream_tag="v1.7.2",
                upstream_version="1.7.2",
                upstream_build=35,
                release_tag="v1.7.2-custom.1",
                effective_build=36,
                highest_effective_build=36,
            ),
        )
        c_b2 = verify_fork_invariants.InvariantChecker(skip_sync_checks=True, root=repo_b2)
        c_b2.check_custom_version_invariants()
        self.assertTrue(c_b2.failures, "Expected failure when iOS Info.plist CFBundleVersion conflicts with baseline")


if __name__ == "__main__":
    unittest.main()
