#!/usr/bin/env python3
# Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
# SPDX-License-Identifier: GPL-3.0-only
"""Unified custom release version manager for NinebotDash9hao (Scheme A).

Decouples upstream source version (iOS Info.plist & Android build.gradle.kts)
from NinebotDash9hao custom release tags (`v<upstream_version>-custom.<rev>`)
and globally monotonic `effective_build = max(upstream_build, highest_effective_build) + 1`.

Shared across:
- `Tools/auto_release.sh`
- `.github/workflows/build-ios-ipa.yml`
- `Tools/ci_publish_release.py`
- `Tools/verify_release_assets.py`
- `ninebotdash-update-watcher/watch_ninebotdash.py`
"""

from __future__ import annotations

import argparse
import copy
import fcntl
import json
import os
import plistlib
import re
import sys
from contextlib import contextmanager
from pathlib import Path
from typing import Any, Iterator

SCHEMA_VERSION = 1
DEFAULT_CONFIG_RELPATH = Path("Custom/release_version.json")

CUSTOM_RELEASE_TAG_RE = re.compile(r"^v(\d+\.\d+\.\d+)-custom\.([1-9]\d*)$")
UPSTREAM_TAG_RE = re.compile(r"^v?(\d+\.\d+\.\d+)$")
SEMVER_RE = re.compile(r"^(\d+\.\d+\.\d+)$")
ANDROID_VERSION_NAME_RE = re.compile(r'\bversionName\s*=\s*"([^"]+)"')
ANDROID_VERSION_CODE_RE = re.compile(
    r"\bversionCode\s*=\s*(?:[A-Za-z0-9_?.]+\s*\?:\s*)?(\d+)\b"
)


def parse_custom_release_tag(tag: str) -> tuple[str, int]:
    """Parse `vX.Y.Z-custom.N` into `(base_version, custom_revision)`.

    Rejects plain upstream tags (`v1.7.1`), zero/negative revisions (`custom.0`),
    or malformed suffixes.
    """
    raw = str(tag or "").strip()
    m = CUSTOM_RELEASE_TAG_RE.match(raw)
    if not m:
        raise ValueError(
            f"Invalid custom release_tag {tag!r}: must strictly match ^v(\\d+\\.\\d+\\.\\d+)-custom\\.([1-9]\\d*)$"
        )
    return m.group(1), int(m.group(2))


def normalize_upstream_tag(tag: str) -> tuple[str, str]:
    """Normalize `1.7.1` or `v1.7.1` into `(upstream_tag='v1.7.1', upstream_version='1.7.1')`."""
    raw = str(tag or "").strip()
    m = UPSTREAM_TAG_RE.match(raw)
    if not m:
        raise ValueError(f"Invalid upstream tag {tag!r}: expected vX.Y.Z")
    ver = m.group(1)
    return f"v{ver}", ver


def format_custom_release_tag(upstream_tag_or_version: str, custom_revision: int) -> str:
    _, ver = normalize_upstream_tag(upstream_tag_or_version)
    rev = int(custom_revision)
    if rev < 1:
        raise ValueError(f"custom_revision must be >= 1, got {custom_revision!r}")
    return f"v{ver}-custom.{rev}"


def canonical_ipa_name(release_tag: str, effective_build: int) -> str:
    """Return canonical IPA filename: `NinebotDash9hao-1.7.1-custom.1-build35-unsigned.ipa`."""
    parse_custom_release_tag(release_tag)
    build_int = int(effective_build)
    if build_int <= 0:
        raise ValueError(f"effective_build must be > 0, got {effective_build!r}")
    tag_no_v = release_tag[1:]
    return f"NinebotDash9hao-{tag_no_v}-build{build_int}-unsigned.ipa"


def canonical_apk_name(release_tag: str, effective_build: int) -> str:
    """Return canonical APK filename: `NinebotDash9hao-Android-1.7.1-custom.1-build35-release.apk`."""
    parse_custom_release_tag(release_tag)
    build_int = int(effective_build)
    if build_int <= 0:
        raise ValueError(f"effective_build must be > 0, got {effective_build!r}")
    tag_no_v = release_tag[1:]
    return f"NinebotDash9hao-Android-{tag_no_v}-build{build_int}-release.apk"


def read_ios_source_version(repo_root: Path) -> tuple[str, int]:
    plist_path = repo_root / "iOSApp/Info.plist"
    if not plist_path.is_file():
        raise FileNotFoundError(f"iOS Info.plist not found: {plist_path}")
    data = plistlib.loads(plist_path.read_bytes())
    short_ver = str(data.get("CFBundleShortVersionString") or "").strip()
    build_raw = str(data.get("CFBundleVersion") or "").strip()
    if not SEMVER_RE.match(short_ver):
        raise ValueError(f"Invalid iOS CFBundleShortVersionString: {short_ver!r}")
    if not build_raw.isdigit() or int(build_raw) <= 0:
        raise ValueError(f"Invalid iOS CFBundleVersion: {build_raw!r}")
    return short_ver, int(build_raw)


def read_android_source_version(repo_root: Path) -> tuple[str, int]:
    gradle_path = repo_root / "AndroidApp/app/build.gradle.kts"
    if not gradle_path.is_file():
        raise FileNotFoundError(f"Android build.gradle.kts not found: {gradle_path}")
    text = gradle_path.read_text(encoding="utf-8")
    vm = ANDROID_VERSION_NAME_RE.search(text)
    cm = ANDROID_VERSION_CODE_RE.search(text)
    if not vm:
        raise ValueError(f"Could not locate default versionName in {gradle_path}")
    if not cm:
        raise ValueError(f"Could not locate default versionCode in {gradle_path}")
    ver = vm.group(1).strip()
    code = int(cm.group(1))
    if not SEMVER_RE.match(ver):
        raise ValueError(f"Invalid Android default versionName: {ver!r}")
    if code <= 0:
        raise ValueError(f"Invalid Android default versionCode: {code}")
    return ver, code


def read_upstream_source_baseline(repo_root: Path) -> tuple[str, int]:
    """Read upstream short version and build from iOS & Android sources, requiring short version parity."""
    ios_ver, ios_build = read_ios_source_version(repo_root)
    android_ver, android_build = read_android_source_version(repo_root)
    if ios_ver != android_ver:
        raise ValueError(
            f"Upstream source version mismatch: iOS={ios_ver} != Android={android_ver}"
        )
    return ios_ver, max(ios_build, android_build)


def _extract_highest_build(config: dict[str, Any]) -> int:
    candidates = [
        int(config.get("highest_effective_build") or 0),
        int(config.get("effective_build") or 0),
    ]
    for entry in config.get("history") or []:
        if isinstance(entry, dict) and entry.get("effective_build") is not None:
            candidates.append(int(entry["effective_build"]))
    return max(candidates) if candidates else 0


def validate_config_schema(data: Any) -> dict[str, Any]:
    if not isinstance(data, dict):
        raise ValueError("release_version.json root must be a JSON object")

    upstream_tag, upstream_ver = normalize_upstream_tag(str(data.get("upstream_tag") or ""))
    declared_ver = str(data.get("upstream_version") or upstream_ver).strip()
    if declared_ver != upstream_ver:
        raise ValueError(
            f"upstream_version ({declared_ver!r}) != upstream_tag version ({upstream_ver!r})"
        )

    release_tag = str(data.get("release_tag") or "").strip()
    rel_base_ver, rel_rev = parse_custom_release_tag(release_tag)
    if rel_base_ver != upstream_ver:
        raise ValueError(
            f"release_tag base version ({rel_base_ver!r}) != upstream_version ({upstream_ver!r})"
        )

    custom_rev = int(data.get("custom_revision") or 0)
    if custom_rev != rel_rev:
        raise ValueError(
            f"custom_revision ({custom_rev}) != release_tag revision ({rel_rev})"
        )

    upstream_build = int(data.get("upstream_build") or 0)
    effective_build = int(data.get("effective_build") or 0)
    highest_build = int(data.get("highest_effective_build") or effective_build)
    if upstream_build <= 0:
        raise ValueError(f"upstream_build must be > 0, got {upstream_build}")
    if effective_build <= upstream_build:
        raise ValueError(
            f"effective_build ({effective_build}) must be strictly greater than upstream_build ({upstream_build})"
        )
    if highest_build < effective_build:
        raise ValueError(
            f"highest_effective_build ({highest_build}) < effective_build ({effective_build})"
        )

    history = data.get("history")
    if history is None:
        history = []
    if not isinstance(history, list):
        raise ValueError("history must be a list")

    # Verify history builds are strictly monotonic increasing
    prev_hist_build = 0
    for idx, item in enumerate(history):
        if not isinstance(item, dict):
            raise ValueError(f"history[{idx}] must be an object")
        hb = int(item.get("effective_build") or 0)
        if hb <= prev_hist_build:
            raise ValueError(
                f"history[{idx}].effective_build ({hb}) is not strictly monotonic (> {prev_hist_build})"
            )
        prev_hist_build = hb
    if prev_hist_build > highest_build:
        raise ValueError(
            f"highest_effective_build ({highest_build}) < max history build ({prev_hist_build})"
        )

    normalized = copy.deepcopy(data)
    normalized["schema_version"] = int(data.get("schema_version") or SCHEMA_VERSION)
    normalized["upstream_tag"] = upstream_tag
    normalized["upstream_version"] = upstream_ver
    normalized["upstream_build"] = upstream_build
    normalized["release_tag"] = release_tag
    normalized["custom_revision"] = custom_rev
    normalized["effective_build"] = effective_build
    normalized["highest_effective_build"] = highest_build
    normalized["history"] = history
    return normalized


def load_release_version(config_path: Path) -> dict[str, Any]:
    if not config_path.is_file():
        raise FileNotFoundError(f"Custom release version config not found: {config_path}")
    raw = json.loads(config_path.read_text(encoding="utf-8"))
    return validate_config_schema(raw)


def save_release_version(config_path: Path, data: dict[str, Any]) -> None:
    validated = validate_config_schema(data)
    config_path.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = config_path.with_name(f".{config_path.name}.tmp.{os.getpid()}")
    payload = json.dumps(validated, ensure_ascii=False, indent=2) + "\n"
    with tmp_path.open("w", encoding="utf-8") as fh:
        fh.write(payload)
        fh.flush()
        os.fsync(fh.fileno())
    os.replace(tmp_path, config_path)
    try:
        dir_fd = os.open(str(config_path.parent), os.O_RDONLY)
        try:
            os.fsync(dir_fd)
        finally:
            os.close(dir_fd)
    except OSError:
        pass


@contextmanager
def config_write_lock(config_path: Path) -> Iterator[None]:
    config_path.parent.mkdir(parents=True, exist_ok=True)
    lock_path = config_path.with_name(f".{config_path.name}.lock")
    with lock_path.open("a+", encoding="utf-8") as fh:
        fcntl.flock(fh.fileno(), fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(fh.fileno(), fcntl.LOCK_UN)


def _find_history_entry(config: dict[str, Any], release_tag: str) -> dict[str, Any] | None:
    for item in config.get("history") or []:
        if isinstance(item, dict) and str(item.get("release_tag") or "") == release_tag:
            return item
    return None


def plan_upstream_release(
    config: dict[str, Any],
    upstream_tag: str,
    upstream_build: int,
    *,
    reuse_release_tag: str | None = None,
    reuse_effective_build: int | None = None,
) -> tuple[dict[str, Any], bool]:
    """Compute or idempotently reuse the custom release version for an upstream sync.

    Rules:
    - If `upstream_tag` already matches `config["upstream_tag"]`, reuse the current
      `release_tag`, `custom_revision`, and `effective_build` (zero drift on retry).
    - If `upstream_tag` is a new upstream version:
      * `custom_revision = 1`
      * `release_tag = v<upstream_version>-custom.1`
      * `effective_build = max(upstream_build, highest_effective_build) + 1`
    """
    cur = validate_config_schema(config)
    norm_tag, norm_ver = normalize_upstream_tag(upstream_tag)
    up_build = int(upstream_build)
    if up_build <= 0:
        raise ValueError(f"upstream_build must be > 0, got {upstream_build!r}")

    # Idempotent retry for the active upstream_tag
    if cur["upstream_tag"] == norm_tag:
        if reuse_release_tag and reuse_release_tag != cur["release_tag"]:
            raise ValueError(
                f"Retry release_tag mismatch for {norm_tag}: requested={reuse_release_tag!r} != current={cur['release_tag']!r}"
            )
        if reuse_effective_build is not None and int(reuse_effective_build) != cur["effective_build"]:
            raise ValueError(
                f"Retry effective_build mismatch for {norm_tag}: requested={reuse_effective_build} != current={cur['effective_build']}"
            )
        return cur, False

    # Check if this upstream_tag's custom.1 was already recorded in history (guard against regression/drift)
    expected_new_tag = format_custom_release_tag(norm_ver, 1)
    hist_existing = _find_history_entry(cur, expected_new_tag)
    if hist_existing is not None:
        if reuse_release_tag and reuse_release_tag != expected_new_tag:
            raise ValueError(
                f"Requested reuse_release_tag={reuse_release_tag!r} != historical {expected_new_tag!r}"
            )
        if (
            reuse_effective_build is not None
            and int(reuse_effective_build) != int(hist_existing["effective_build"])
        ):
            raise ValueError(
                f"Requested reuse_effective_build={reuse_effective_build} != historical {hist_existing['effective_build']}"
            )
        reused = copy.deepcopy(cur)
        reused["upstream_tag"] = norm_tag
        reused["upstream_version"] = norm_ver
        reused["upstream_build"] = int(hist_existing.get("upstream_build") or up_build)
        reused["release_tag"] = expected_new_tag
        reused["custom_revision"] = 1
        reused["effective_build"] = int(hist_existing["effective_build"])
        return validate_config_schema(reused), False

    prev_highest = _extract_highest_build(cur)
    new_build = max(up_build, prev_highest) + 1

    if reuse_release_tag and reuse_release_tag != expected_new_tag:
        raise ValueError(
            f"Requested reuse_release_tag={reuse_release_tag!r} != planned {expected_new_tag!r}"
        )
    if reuse_effective_build is not None and int(reuse_effective_build) != new_build:
        raise ValueError(
            f"Requested reuse_effective_build={reuse_effective_build} != planned {new_build}"
        )

    nxt = copy.deepcopy(cur)
    nxt["upstream_tag"] = norm_tag
    nxt["upstream_version"] = norm_ver
    nxt["upstream_build"] = up_build
    nxt["release_tag"] = expected_new_tag
    nxt["custom_revision"] = 1
    nxt["effective_build"] = new_build
    nxt["highest_effective_build"] = new_build
    nxt["history"].append(
        {
            "upstream_tag": norm_tag,
            "release_tag": expected_new_tag,
            "custom_revision": 1,
            "upstream_build": up_build,
            "effective_build": new_build,
            "kind": "upstream",
        }
    )
    return validate_config_schema(nxt), True


def plan_local_bump(
    config: dict[str, Any],
    upstream_version: str,
    upstream_build: int,
    *,
    reuse_release_tag: str | None = None,
    reuse_effective_build: int | None = None,
) -> tuple[dict[str, Any], bool]:
    """Advance local custom revision (`custom.N -> custom.(N+1)`) with monotonic build.

    If `reuse_release_tag` matches the current `config["release_tag"]`, reuses it idempotently
    without bumping (zero drift on retry).
    """
    cur = validate_config_schema(config)
    _, norm_ver = normalize_upstream_tag(upstream_version)
    up_build = int(upstream_build)
    if up_build <= 0:
        raise ValueError(f"upstream_build must be > 0, got {upstream_build!r}")

    if cur["upstream_version"] != norm_ver:
        raise ValueError(
            f"Cannot bump local custom revision: source upstream version ({norm_ver}) "
            f"!= config upstream_version ({cur['upstream_version']}). Run prepare-upstream first."
        )

    # Idempotent retry for the same local release_tag
    if reuse_release_tag and reuse_release_tag == cur["release_tag"]:
        if reuse_effective_build is not None and int(reuse_effective_build) != cur["effective_build"]:
            raise ValueError(
                f"Retry effective_build mismatch for {reuse_release_tag}: "
                f"requested={reuse_effective_build} != current={cur['effective_build']}"
            )
        return cur, False

    new_rev = cur["custom_revision"] + 1
    new_tag = format_custom_release_tag(norm_ver, new_rev)
    prev_highest = _extract_highest_build(cur)
    new_build = max(up_build, prev_highest) + 1

    if reuse_release_tag and reuse_release_tag != new_tag:
        raise ValueError(
            f"Requested reuse_release_tag={reuse_release_tag!r} != next local release tag {new_tag!r}"
        )
    if reuse_effective_build is not None and int(reuse_effective_build) != new_build:
        raise ValueError(
            f"Requested reuse_effective_build={reuse_effective_build} != next effective_build {new_build}"
        )

    nxt = copy.deepcopy(cur)
    nxt["upstream_build"] = max(cur["upstream_build"], up_build)
    nxt["release_tag"] = new_tag
    nxt["custom_revision"] = new_rev
    nxt["effective_build"] = new_build
    nxt["highest_effective_build"] = new_build
    nxt["history"].append(
        {
            "upstream_tag": cur["upstream_tag"],
            "release_tag": new_tag,
            "custom_revision": new_rev,
            "upstream_build": nxt["upstream_build"],
            "effective_build": new_build,
            "kind": "local",
        }
    )
    return validate_config_schema(nxt), True


def validate_release_consistency(
    *,
    release_tag: str,
    effective_build: int,
    ios_version: str,
    android_version: str,
    ios_build: int | None = None,
    android_build: int | None = None,
    ipa_name: str | None = None,
    apk_name: str | None = None,
    config: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Fail-closed validation of custom release tag, baseline short versions, effective build, and asset names."""
    base_ver, custom_rev = parse_custom_release_tag(release_tag)
    build_int = int(effective_build)
    if build_int <= 0:
        raise ValueError(f"effective_build must be > 0, got {effective_build!r}")

    if ios_version != base_ver or android_version != base_ver:
        raise ValueError(
            f"Baseline version mismatch! release_tag={release_tag} (base={base_ver}), "
            f"iOS={ios_version}, Android={android_version}"
        )

    if ios_build is not None and int(ios_build) != build_int:
        raise ValueError(
            f"iOS build mismatch! expected effective_build={build_int}, actual ios_build={ios_build}"
        )
    if android_build is not None and int(android_build) != build_int:
        raise ValueError(
            f"Android build mismatch! expected effective_build={build_int}, actual android_build={android_build}"
        )

    if config is not None:
        cfg = validate_config_schema(config)
        if cfg["release_tag"] != release_tag:
            raise ValueError(
                f"Config release_tag mismatch! config={cfg['release_tag']!r} != release_tag={release_tag!r}"
            )
        if cfg["effective_build"] != build_int:
            raise ValueError(
                f"Config effective_build mismatch! config={cfg['effective_build']} != effective_build={build_int}"
            )
        if cfg["upstream_version"] != base_ver:
            raise ValueError(
                f"Config upstream_version mismatch! config={cfg['upstream_version']!r} != base={base_ver!r}"
            )
        if cfg["custom_revision"] != custom_rev:
            raise ValueError(
                f"Config custom_revision mismatch! config={cfg['custom_revision']} != rev={custom_rev}"
            )

    expected_ipa = canonical_ipa_name(release_tag, build_int)
    expected_apk = canonical_apk_name(release_tag, build_int)
    if ipa_name is not None and ipa_name != expected_ipa:
        raise ValueError(f"IPA filename mismatch! expected={expected_ipa!r}, actual={ipa_name!r}")
    if apk_name is not None and apk_name != expected_apk:
        raise ValueError(f"APK filename mismatch! expected={expected_apk!r}, actual={apk_name!r}")

    return {
        "ok": True,
        "upstream_tag": f"v{base_ver}",
        "upstream_version": base_ver,
        "release_tag": release_tag,
        "custom_revision": custom_rev,
        "effective_build": build_int,
        "ipa_name": expected_ipa,
        "apk_name": expected_apk,
    }


def _enrich_output(cfg: dict[str, Any], *, changed: bool | None = None) -> dict[str, Any]:
    out = dict(cfg)
    out["ipa_name"] = canonical_ipa_name(cfg["release_tag"], cfg["effective_build"])
    out["apk_name"] = canonical_apk_name(cfg["release_tag"], cfg["effective_build"])
    if changed is not None:
        out["changed"] = changed
    return out


def _print_result(data: dict[str, Any], as_json: bool) -> None:
    if as_json:
        print(json.dumps(data, ensure_ascii=False))
    else:
        print(
            f"upstream_tag={data.get('upstream_tag')} "
            f"release_tag={data.get('release_tag')} "
            f"custom_revision={data.get('custom_revision')} "
            f"effective_build={data.get('effective_build')} "
            f"ipa_name={data.get('ipa_name')} "
            f"apk_name={data.get('apk_name')}"
        )


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="NinebotDash9hao custom release version manager (Scheme A)")
    parser.add_argument(
        "--repo-root",
        default=str(Path(__file__).resolve().parent.parent),
        help="Path to NinebotDash9hao repository root",
    )
    parser.add_argument(
        "--config",
        default=None,
        help="Path to release_version.json (defaults to <repo-root>/Custom/release_version.json)",
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p_show = sub.add_parser("show", help="Show current custom release version & canonical asset names")
    p_show.add_argument("--verify-source", action="store_true", help="Also verify parity with iOS/Android sources")
    p_show.add_argument("--json", action="store_true", dest="as_json")

    p_up = sub.add_parser("prepare-upstream", help="Plan or idempotently reuse custom.1 for an upstream tag")
    p_up.add_argument("--upstream-tag", required=True, help="Upstream tag (e.g. v1.7.2)")
    p_up.add_argument("--upstream-build", type=int, default=None, help="Override upstream build (defaults to reading sources)")
    p_up.add_argument("--reuse-release-tag", default=None, help="Expected release_tag when retrying")
    p_up.add_argument("--reuse-effective-build", type=int, default=None, help="Expected effective_build when retrying")
    p_up.add_argument("--write", action="store_true", help="Atomically write updated config to disk")
    p_up.add_argument("--json", action="store_true", dest="as_json")

    p_loc = sub.add_parser("bump-local", help="Advance local custom revision (custom.N -> custom.(N+1))")
    p_loc.add_argument("--upstream-version", default=None, help="Override upstream short version (defaults to reading sources)")
    p_loc.add_argument("--upstream-build", type=int, default=None, help="Override upstream build (defaults to reading sources)")
    p_loc.add_argument("--reuse-release-tag", default=None, help="Reuse existing release_tag on retry (idempotent)")
    p_loc.add_argument("--reuse-effective-build", type=int, default=None, help="Expected effective_build on retry")
    p_loc.add_argument("--write", action="store_true", help="Atomically write updated config to disk")
    p_loc.add_argument("--json", action="store_true", dest="as_json")

    p_val = sub.add_parser("validate", help="Fail-closed validation of release_tag, build, sources, and config")
    p_val.add_argument("--release-tag", required=True)
    p_val.add_argument("--effective-build", type=int, required=True)
    p_val.add_argument("--ios-version", default=None)
    p_val.add_argument("--android-version", default=None)
    p_val.add_argument("--ios-build", type=int, default=None)
    p_val.add_argument("--android-build", type=int, default=None)
    p_val.add_argument("--ipa-name", default=None)
    p_val.add_argument("--apk-name", default=None)
    p_val.add_argument("--json", action="store_true", dest="as_json")

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_arg_parser()
    args = parser.parse_args(argv)
    repo_root = Path(args.repo_root).resolve()
    config_path = Path(args.config).resolve() if args.config else (repo_root / DEFAULT_CONFIG_RELPATH)

    try:
        if args.command == "show":
            cfg = load_release_version(config_path)
            if args.verify_source:
                ios_ver, _ = read_ios_source_version(repo_root)
                android_ver, _ = read_android_source_version(repo_root)
                validate_release_consistency(
                    release_tag=cfg["release_tag"],
                    effective_build=cfg["effective_build"],
                    ios_version=ios_ver,
                    android_version=android_ver,
                    config=cfg,
                )
            _print_result(_enrich_output(cfg), args.as_json)
            return 0

        if args.command == "prepare-upstream":
            with config_write_lock(config_path):
                cfg = load_release_version(config_path)
                up_build = args.upstream_build
                if up_build is None:
                    src_ver, up_build = read_upstream_source_baseline(repo_root)
                    _, norm_ver = normalize_upstream_tag(args.upstream_tag)
                    if src_ver != norm_ver:
                        raise ValueError(
                            f"Source version ({src_ver}) != --upstream-tag ({args.upstream_tag}); "
                            f"merge upstream first or pass --upstream-build explicitly."
                        )
                updated, changed = plan_upstream_release(
                    cfg,
                    args.upstream_tag,
                    up_build,
                    reuse_release_tag=args.reuse_release_tag,
                    reuse_effective_build=args.reuse_effective_build,
                )
                if args.write and changed:
                    save_release_version(config_path, updated)
            _print_result(_enrich_output(updated, changed=changed), args.as_json)
            return 0

        if args.command == "bump-local":
            with config_write_lock(config_path):
                cfg = load_release_version(config_path)
                if args.upstream_version is not None and args.upstream_build is not None:
                    up_ver = args.upstream_version
                    up_build = args.upstream_build
                else:
                    src_ver, src_build = read_upstream_source_baseline(repo_root)
                    up_ver = args.upstream_version or src_ver
                    up_build = args.upstream_build if args.upstream_build is not None else src_build
                updated, changed = plan_local_bump(
                    cfg,
                    up_ver,
                    up_build,
                    reuse_release_tag=args.reuse_release_tag,
                    reuse_effective_build=args.reuse_effective_build,
                )
                if args.write and changed:
                    save_release_version(config_path, updated)
            _print_result(_enrich_output(updated, changed=changed), args.as_json)
            return 0

        if args.command == "validate":
            cfg = load_release_version(config_path) if config_path.is_file() else None
            ios_ver = args.ios_version
            android_ver = args.android_version
            if ios_ver is None:
                ios_ver, _ = read_ios_source_version(repo_root)
            if android_ver is None:
                android_ver, _ = read_android_source_version(repo_root)
            res = validate_release_consistency(
                release_tag=args.release_tag,
                effective_build=args.effective_build,
                ios_version=ios_ver,
                android_version=android_ver,
                ios_build=args.ios_build,
                android_build=args.android_build,
                ipa_name=args.ipa_name,
                apk_name=args.apk_name,
                config=cfg,
            )
            _print_result(res, args.as_json)
            return 0

        raise ValueError(f"Unknown command: {args.command}")
    except Exception as exc:
        print(f"[ERROR] custom_version: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
