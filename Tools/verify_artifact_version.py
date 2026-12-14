#!/usr/bin/env python3
# Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
# SPDX-License-Identifier: GPL-3.0-only
"""Verify actual embedded version & build metadata inside packaged IPA and APK files.

Fail-closed artifact inspector used in CI (`build-ios-ipa.yml`) and offline unit tests:
- IPA: extracts `Payload/NinebotDash.app/Info.plist` (or `Payload/*.app/Info.plist`) and verifies
  `CFBundleShortVersionString`, `CFBundleVersion`, and `CustomReleaseTag`.
- APK: extracts `AndroidManifest.xml` and verifies `versionName` and `versionCode` using
  `aapt2 dump badging` (when available) AND/OR a built-in zero-dependency binary AXML parser.
"""

from __future__ import annotations

import argparse
import json
import plistlib
import re
import shutil
import struct
import subprocess
import sys
import zipfile
from pathlib import Path
from typing import Any

# Android Binary XML (AXML) chunk types
RES_XML_TYPE = 0x0003
RES_STRING_POOL_TYPE = 0x0001
RES_XML_RESOURCE_MAP_TYPE = 0x0180
RES_XML_START_ELEMENT_TYPE = 0x0102

# Standard Android framework attribute resource IDs
ATTR_RES_ID_VERSION_CODE = 0x0101021B
ATTR_RES_ID_VERSION_NAME = 0x0101021C

# TypedValue types in AXML
TYPE_STRING = 0x03
TYPE_INT_DEC = 0x10
TYPE_INT_HEX = 0x11

AAPT2_PACKAGE_RE = re.compile(
    r"package:[^\n]*versionCode='(\d+)'[^\n]*versionName='([^']*)'"
)

APK_CUSTOM_RELEASE_META_ENTRY = "assets/custom_release_meta.json"


def inspect_ipa_plist(ipa_path: Path) -> dict[str, Any]:
    if not ipa_path.is_file():
        raise FileNotFoundError(f"IPA file not found: {ipa_path}")
    with zipfile.ZipFile(ipa_path, "r") as zf:
        candidates = [
            n
            for n in zf.namelist()
            if n.startswith("Payload/") and n.endswith(".app/Info.plist") and n.count("/") == 2
        ]
        if not candidates:
            raise RuntimeError(f"No Payload/*.app/Info.plist found inside {ipa_path.name}")
        preferred = "Payload/NinebotDash.app/Info.plist"
        plist_entry = preferred if preferred in candidates else sorted(candidates)[0]
        plist_data = plistlib.loads(zf.read(plist_entry))

    return {
        "plist_entry": plist_entry,
        "short_version": str(plist_data.get("CFBundleShortVersionString") or "").strip(),
        "build": str(plist_data.get("CFBundleVersion") or "").strip(),
        "custom_release_tag": str(plist_data.get("CustomReleaseTag") or "").strip(),
    }


def verify_ipa_version(
    ipa_path: Path,
    *,
    expected_short_version: str,
    expected_build: int,
    expected_release_tag: str,
) -> dict[str, Any]:
    info = inspect_ipa_plist(ipa_path)
    errors: list[str] = []
    if info["short_version"] != expected_short_version:
        errors.append(
            f"CFBundleShortVersionString={info['short_version']!r} != expected {expected_short_version!r}"
        )
    if info["build"] != str(expected_build):
        errors.append(
            f"CFBundleVersion={info['build']!r} != expected {str(expected_build)!r}"
        )
    if info["custom_release_tag"] != expected_release_tag:
        errors.append(
            f"CustomReleaseTag={info['custom_release_tag']!r} != expected {expected_release_tag!r}"
        )
    if errors:
        raise RuntimeError(f"IPA version verification failed for {ipa_path.name}: " + "; ".join(errors))
    return {"ok": True, "artifact": ipa_path.name, **info}


def _decode_utf8_len(buf: bytes, offset: int) -> tuple[int, int]:
    first = buf[offset]
    if first & 0x80:
        return ((first & 0x7F) << 8) | buf[offset + 1], offset + 2
    return first, offset + 1


def _decode_utf16_len(buf: bytes, offset: int) -> tuple[int, int]:
    first = struct.unpack_from("<H", buf, offset)[0]
    if first & 0x8000:
        second = struct.unpack_from("<H", buf, offset + 2)[0]
        return ((first & 0x7FFF) << 16) | second, offset + 4
    return first, offset + 2


def _parse_string_pool(chunk: bytes) -> list[str]:
    # ResStringPool_header: type(2), headerSize(2), size(4), stringCount(4), styleCount(4),
    # flags(4), stringsStart(4), stylesStart(4)
    if len(chunk) < 28:
        raise RuntimeError("Truncated AXML string pool chunk")
    string_count, _style_count, flags, strings_start, _styles_start = struct.unpack_from("<IIIII", chunk, 8)
    is_utf8 = bool(flags & (1 << 8))
    offsets_base = 28
    strings: list[str] = []
    for i in range(string_count):
        str_off = struct.unpack_from("<I", chunk, offsets_base + i * 4)[0]
        pos = strings_start + str_off
        if is_utf8:
            _char_len, pos = _decode_utf8_len(chunk, pos)
            byte_len, pos = _decode_utf8_len(chunk, pos)
            raw = chunk[pos : pos + byte_len]
            strings.append(raw.decode("utf-8", errors="replace"))
        else:
            char_len, pos = _decode_utf16_len(chunk, pos)
            raw = chunk[pos : pos + char_len * 2]
            strings.append(raw.decode("utf-16-le", errors="replace"))
    return strings


def parse_axml_manifest_version(axml_bytes: bytes) -> tuple[str | None, int | None]:
    """Parse `android:versionName` and `android:versionCode` from binary AndroidManifest.xml."""
    if len(axml_bytes) < 8:
        raise RuntimeError("Truncated AndroidManifest.xml")
    root_type, root_hdr_size, root_size = struct.unpack_from("<HHI", axml_bytes, 0)
    if root_type != RES_XML_TYPE:
        raise RuntimeError(f"Unexpected AndroidManifest.xml root chunk type: 0x{root_type:04x}")

    pos = root_hdr_size
    limit = min(len(axml_bytes), root_size)
    strings: list[str] = []
    res_ids: list[int] = []

    while pos + 8 <= limit:
        chunk_type, hdr_size, chunk_size = struct.unpack_from("<HHI", axml_bytes, pos)
        if chunk_size < 8 or pos + chunk_size > limit:
            break
        chunk = axml_bytes[pos : pos + chunk_size]

        if chunk_type == RES_STRING_POOL_TYPE:
            strings = _parse_string_pool(chunk)
        elif chunk_type == RES_XML_RESOURCE_MAP_TYPE:
            count = (chunk_size - hdr_size) // 4
            res_ids = list(struct.unpack_from(f"<{count}I", chunk, hdr_size))
        elif chunk_type == RES_XML_START_ELEMENT_TYPE:
            # ResXMLTree_node header (16 bytes: type, hdrSize, size, lineNumber, comment)
            # ResXMLTree_attrExt: ns(4), name(4), attrStart(2), attrSize(2), attrCount(2), ...
            if len(chunk) >= 36:
                _ns_idx, name_idx = struct.unpack_from("<ii", chunk, 16)
                attr_start, attr_size, attr_count = struct.unpack_from("<HHH", chunk, 24)
                elem_name = strings[name_idx] if 0 <= name_idx < len(strings) else ""
                if elem_name == "manifest":
                    version_name: str | None = None
                    version_code: int | None = None
                    attr_base = 16 + attr_start
                    for a_idx in range(attr_count):
                        a_off = attr_base + a_idx * attr_size
                        if a_off + 20 > len(chunk):
                            break
                        _a_ns, a_name_idx, a_raw_str_idx = struct.unpack_from("<iii", chunk, a_off)
                        _val_size, _val_res0, val_type, val_data = struct.unpack_from("<HBBI", chunk, a_off + 12)
                        attr_name = strings[a_name_idx] if 0 <= a_name_idx < len(strings) else ""
                        attr_res_id = res_ids[a_name_idx] if 0 <= a_name_idx < len(res_ids) else 0

                        if attr_res_id == ATTR_RES_ID_VERSION_CODE or attr_name == "versionCode":
                            if val_type in (TYPE_INT_DEC, TYPE_INT_HEX):
                                version_code = int(val_data)
                            elif 0 <= a_raw_str_idx < len(strings) and strings[a_raw_str_idx].isdigit():
                                version_code = int(strings[a_raw_str_idx])
                        elif attr_res_id == ATTR_RES_ID_VERSION_NAME or attr_name == "versionName":
                            if val_type == TYPE_STRING and 0 <= val_data < len(strings):
                                version_name = strings[val_data]
                            elif 0 <= a_raw_str_idx < len(strings):
                                version_name = strings[a_raw_str_idx]
                    return version_name, version_code
        pos += chunk_size

    return None, None


def inspect_apk_with_aapt2(apk_path: Path, aapt2_bin: str) -> tuple[str, int]:
    proc = subprocess.run(
        [aapt2_bin, "dump", "badging", str(apk_path)],
        capture_output=True,
        text=True,
        timeout=30,
        check=False,
    )
    if proc.returncode != 0:
        detail = (proc.stderr or proc.stdout or "").strip() or f"exit={proc.returncode}"
        raise RuntimeError(f"aapt2 dump badging failed: {detail}")
    m = AAPT2_PACKAGE_RE.search(proc.stdout)
    if not m:
        raise RuntimeError("Could not parse versionCode/versionName from aapt2 dump badging output")
    return m.group(2).strip(), int(m.group(1))


def inspect_apk_manifest(apk_path: Path, *, aapt2_bin: str | None = None) -> dict[str, Any]:
    if not apk_path.is_file():
        raise FileNotFoundError(f"APK file not found: {apk_path}")

    resolved_aapt2 = aapt2_bin or shutil.which("aapt2")
    aapt2_result: tuple[str, int] | None = None
    if resolved_aapt2:
        aapt2_result = inspect_apk_with_aapt2(apk_path, resolved_aapt2)

    axml_name: str | None = None
    axml_code: int | None = None
    custom_release_tag: str
    with zipfile.ZipFile(apk_path, "r") as zf:
        names = set(zf.namelist())
        if "AndroidManifest.xml" not in names:
            raise RuntimeError(f"AndroidManifest.xml missing inside {apk_path.name}")
        manifest_bytes = zf.read("AndroidManifest.xml")
        if manifest_bytes[:2] == struct.pack("<H", RES_XML_TYPE):
            axml_name, axml_code = parse_axml_manifest_version(manifest_bytes)

        if APK_CUSTOM_RELEASE_META_ENTRY not in names:
            raise RuntimeError(f"{APK_CUSTOM_RELEASE_META_ENTRY} missing inside {apk_path.name}")
        try:
            meta_obj = json.loads(zf.read(APK_CUSTOM_RELEASE_META_ENTRY).decode("utf-8"))
        except Exception as exc:
            raise RuntimeError(
                f"Invalid JSON in {APK_CUSTOM_RELEASE_META_ENTRY} inside {apk_path.name}: {exc}"
            ) from exc
        if not isinstance(meta_obj, dict) or "custom_release_tag" not in meta_obj or not isinstance(
            meta_obj["custom_release_tag"], str
        ):
            raise RuntimeError(
                f"Invalid schema in {APK_CUSTOM_RELEASE_META_ENTRY} inside {apk_path.name}: "
                "expected JSON object with string field 'custom_release_tag'"
            )
        custom_release_tag = meta_obj["custom_release_tag"].strip()

    if aapt2_result is not None and axml_name is not None and axml_code is not None:
        if aapt2_result != (axml_name, axml_code):
            raise RuntimeError(
                f"aapt2 ({aapt2_result}) and AXML parser ({(axml_name, axml_code)}) disagreed on {apk_path.name}"
            )

    if aapt2_result is not None:
        ver_name, ver_code = aapt2_result
        method = "aapt2+axml" if axml_code is not None else "aapt2"
    elif axml_name is not None and axml_code is not None:
        ver_name, ver_code = axml_name, axml_code
        method = "axml"
    else:
        raise RuntimeError(
            f"Unable to extract versionName/versionCode from {apk_path.name} (neither aapt2 nor AXML succeeded)"
        )

    return {
        "method": method,
        "version_name": ver_name,
        "version_code": ver_code,
        "custom_release_tag": custom_release_tag,
    }


def verify_apk_version(
    apk_path: Path,
    *,
    expected_short_version: str,
    expected_build: int,
    expected_release_tag: str | None = None,
    aapt2_bin: str | None = None,
) -> dict[str, Any]:
    info = inspect_apk_manifest(apk_path, aapt2_bin=aapt2_bin)
    errors: list[str] = []
    if info["version_name"] != expected_short_version:
        errors.append(
            f"versionName={info['version_name']!r} != expected {expected_short_version!r}"
        )
    if int(info["version_code"]) != int(expected_build):
        errors.append(
            f"versionCode={info['version_code']} != expected {int(expected_build)}"
        )
    if expected_release_tag is not None:
        expected_tag_clean = expected_release_tag.strip()
        if info["custom_release_tag"] != expected_tag_clean:
            errors.append(
                f"custom_release_tag={info['custom_release_tag']!r} != expected {expected_tag_clean!r}"
            )
    if errors:
        raise RuntimeError(f"APK version verification failed for {apk_path.name}: " + "; ".join(errors))
    return {"ok": True, "artifact": apk_path.name, **info}


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Verify embedded version & build inside IPA/APK artifacts")
    sub = parser.add_subparsers(dest="kind", required=True)

    p_ipa = sub.add_parser("ipa", help="Inspect and verify an IPA archive")
    p_ipa.add_argument("path", help="Path to .ipa file")
    p_ipa.add_argument("--expected-short-version", required=True)
    p_ipa.add_argument("--expected-build", type=int, required=True)
    p_ipa.add_argument("--expected-release-tag", required=True)
    p_ipa.add_argument("--json", action="store_true", dest="as_json")

    p_apk = sub.add_parser("apk", help="Inspect and verify an APK archive")
    p_apk.add_argument("path", help="Path to .apk file")
    p_apk.add_argument("--expected-short-version", required=True)
    p_apk.add_argument("--expected-build", type=int, required=True)
    p_apk.add_argument("--expected-release-tag", default=None)
    p_apk.add_argument("--aapt2-bin", default=None)
    p_apk.add_argument("--json", action="store_true", dest="as_json")

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_arg_parser()
    args = parser.parse_args(argv)
    try:
        if args.kind == "ipa":
            res = verify_ipa_version(
                Path(args.path),
                expected_short_version=args.expected_short_version,
                expected_build=args.expected_build,
                expected_release_tag=args.expected_release_tag,
            )
        else:
            res = verify_apk_version(
                Path(args.path),
                expected_short_version=args.expected_short_version,
                expected_build=args.expected_build,
                expected_release_tag=args.expected_release_tag,
                aapt2_bin=args.aapt2_bin,
            )
    except Exception as exc:
        print(f"::error::[VERIFY-ARTIFACT-VERSION FAILED] {exc}", file=sys.stderr)
        return 1

    if args.as_json:
        print(json.dumps(res, ensure_ascii=False))
    else:
        print(f"[PASS] Artifact version verified: {res}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
