#!/usr/bin/env python3
# Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
# SPDX-License-Identifier: GPL-3.0-only
"""Verify Android APK signing certificate identity and SHA-256 fingerprint.

Phase 3 Rev 2 (P1-4):
- Extracts actual signing certificate DN/Subject and SHA-256 fingerprint from the built APK
  using `apksigner verify --print-certs` (falling back to `keytool -printcert -jarfile`).
- Rejects Android Debug signing certificates (`CN=Android Debug`) unless `--allow-debug` is passed.
- Supports `--require-expected-sha256` to fail closed if `--expected-sha256` / `ANDROID_RELEASE_CERT_SHA256`
  is missing, empty, or not a valid 64-hex SHA-256 fingerprint.
- Dual-verifies: (1) APK cert != Android Debug, (2) APK cert SHA-256 == expected SHA-256,
  (3) Keystore cert SHA-256 == expected SHA-256 and == APK cert SHA-256.
"""

from __future__ import annotations

import argparse
import glob
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path


def normalize_sha256(raw: str) -> str:
    cleaned = re.sub(r"[^0-9a-fA-F]", "", raw).lower()
    if len(cleaned) != 64:
        raise ValueError(f"Invalid SHA-256 fingerprint (expected 64 hex chars): {raw!r}")
    return cleaned


def find_apksigner(explicit: str | None = None) -> str | None:
    if explicit:
        return explicit if Path(explicit).is_file() else shutil.which(explicit)
    found = shutil.which("apksigner")
    if found:
        return found
    for env_key in ("ANDROID_HOME", "ANDROID_SDK_ROOT"):
        sdk = os.environ.get(env_key)
        if not sdk:
            continue
        candidates = sorted(glob.glob(str(Path(sdk) / "build-tools" / "*" / "apksigner")), reverse=True)
        for cand in candidates:
            if os.access(cand, os.X_OK):
                return cand
    return None


def find_keytool(explicit: str | None = None) -> str | None:
    if explicit:
        return explicit if Path(explicit).is_file() else shutil.which(explicit)
    java_home = os.environ.get("JAVA_HOME")
    if java_home:
        kt = Path(java_home) / "bin" / "keytool"
        if kt.is_file() and os.access(kt, os.X_OK):
            return str(kt)
    return shutil.which("keytool")


def parse_apksigner_output(output: str) -> tuple[str, str]:
    """Return (subject_dn, normalized_sha256) from `apksigner verify --print-certs` output."""
    dn_match = re.search(
        r"^\s*(?:Signer #1|V\d+(?:\.\d+)? Signer(?:\s*\([^)]*\))?:)\s+certificate DN:\s*(.+)$",
        output,
        re.MULTILINE,
    )
    sha_match = re.search(
        r"^\s*(?:Signer #1|V\d+(?:\.\d+)? Signer(?:\s*\([^)]*\))?:)\s+certificate SHA-256 digest:\s*([0-9a-fA-F: ]+)\s*$",
        output,
        re.MULTILINE,
    )
    if not sha_match:
        raise RuntimeError(f"Unable to parse SHA-256 digest from apksigner output:\n{output}")
    dn = dn_match.group(1).strip() if dn_match else ""
    return dn, normalize_sha256(sha_match.group(1))


def parse_keytool_cert_output(output: str) -> tuple[str, str]:
    """Return (owner_or_subject, normalized_sha256) from `keytool -printcert` or `keytool -list -v`."""
    if "not a signed jar file" in output.lower():
        raise RuntimeError("APK is not signed (keytool reports Not a signed jar file)")
    owner_match = re.search(r"^\s*Owner:\s*(.+)$", output, re.MULTILINE)
    issuer_match = re.search(r"^\s*Issuer:\s*(.+)$", output, re.MULTILINE)
    sha_match = re.search(r"SHA-?256:\s*([0-9a-fA-F: ]+)", output)
    if not sha_match:
        raise RuntimeError(f"Unable to parse SHA-256 fingerprint from keytool output:\n{output}")
    subject_parts = []
    if owner_match:
        subject_parts.append(owner_match.group(1).strip())
    if issuer_match and (not owner_match or issuer_match.group(1).strip() != owner_match.group(1).strip()):
        subject_parts.append(f"Issuer={issuer_match.group(1).strip()}")
    return " | ".join(subject_parts), normalize_sha256(sha_match.group(1))


def extract_apk_cert(
    apk_path: Path,
    *,
    apksigner_bin: str | None = None,
    keytool_bin: str | None = None,
) -> tuple[str, str, str]:
    """Extract (tool_used, subject_dn, normalized_sha256) from an APK file."""
    apksigner = find_apksigner(apksigner_bin)
    if apksigner:
        proc = subprocess.run(
            [apksigner, "verify", "--print-certs", str(apk_path)],
            capture_output=True,
            text=True,
            timeout=60,
            check=False,
        )
        combined = (proc.stdout + "\n" + proc.stderr).strip()
        if proc.returncode != 0:
            raise RuntimeError(f"apksigner verify failed (exit={proc.returncode}):\n{combined}")
        dn, sha256 = parse_apksigner_output(combined)
        return "apksigner", dn, sha256

    keytool = find_keytool(keytool_bin)
    if keytool:
        proc = subprocess.run(
            [keytool, "-printcert", "-jarfile", str(apk_path)],
            capture_output=True,
            text=True,
            timeout=60,
            check=False,
        )
        combined = (proc.stdout + "\n" + proc.stderr).strip()
        if proc.returncode != 0:
            raise RuntimeError(f"keytool -printcert failed (exit={proc.returncode}):\n{combined}")
        dn, sha256 = parse_keytool_cert_output(combined)
        return "keytool", dn, sha256

    raise RuntimeError("Neither apksigner nor keytool is available on PATH / ANDROID_HOME / JAVA_HOME")


def extract_keystore_cert_sha256(
    keystore_path: Path,
    *,
    alias: str,
    storepass: str,
    keytool_bin: str | None = None,
) -> str:
    keytool = find_keytool(keytool_bin)
    if not keytool:
        raise RuntimeError("keytool is required to extract expected fingerprint from keystore")
    proc = subprocess.run(
        [
            keytool,
            "-list",
            "-v",
            "-keystore",
            str(keystore_path),
            "-alias",
            alias,
            "-storepass",
            storepass,
        ],
        capture_output=True,
        text=True,
        timeout=30,
        check=False,
    )
    combined = (proc.stdout + "\n" + proc.stderr).strip()
    if proc.returncode != 0:
        raise RuntimeError(f"keytool -list failed for keystore {keystore_path} (exit={proc.returncode}):\n{combined}")
    _, sha256 = parse_keytool_cert_output(combined)
    return sha256


def is_debug_certificate(subject_dn: str) -> bool:
    return "cn=android debug" in subject_dn.lower()


def verify_apk_signature(
    apk_path: Path,
    *,
    expected_sha256: str | None = None,
    require_expected_sha256: bool = False,
    keystore_path: Path | None = None,
    alias: str | None = None,
    storepass: str | None = None,
    allow_debug: bool = False,
    apksigner_bin: str | None = None,
    keytool_bin: str | None = None,
) -> dict[str, str]:
    if not apk_path.is_file():
        raise FileNotFoundError(f"APK file not found: {apk_path}")

    if require_expected_sha256 and allow_debug:
        raise ValueError("--require-expected-sha256 cannot be combined with --allow-debug")

    normalized_expected: str | None = None
    if require_expected_sha256:
        if not expected_sha256 or not str(expected_sha256).strip():
            raise ValueError(
                "ANDROID_RELEASE_CERT_SHA256 / --expected-sha256 is required when --require-expected-sha256 is set"
            )
        normalized_expected = normalize_sha256(str(expected_sha256))
    elif expected_sha256 and str(expected_sha256).strip():
        normalized_expected = normalize_sha256(str(expected_sha256))

    tool_used, subject_dn, actual_sha256 = extract_apk_cert(
        apk_path,
        apksigner_bin=apksigner_bin,
        keytool_bin=keytool_bin,
    )

    if not allow_debug and is_debug_certificate(subject_dn):
        raise ValueError(
            f"Refusing Android Debug signed APK! subject={subject_dn!r}, sha256={actual_sha256}"
        )

    if normalized_expected is not None and actual_sha256 != normalized_expected:
        raise ValueError(
            f"APK signing certificate SHA-256 mismatch against expected-sha256: "
            f"actual={actual_sha256} != expected={normalized_expected}"
        )

    ks_sha256: str | None = None
    if keystore_path is not None:
        if not keystore_path.is_file():
            raise FileNotFoundError(f"Keystore file not found: {keystore_path}")
        if not alias or not storepass:
            raise ValueError("--alias and --storepass are required when --keystore is provided")
        ks_sha256 = extract_keystore_cert_sha256(
            keystore_path,
            alias=alias,
            storepass=storepass,
            keytool_bin=keytool_bin,
        )
        if normalized_expected is not None and ks_sha256 != normalized_expected:
            raise ValueError(
                f"Keystore certificate SHA-256 mismatch against expected-sha256: "
                f"keystore={ks_sha256} != expected={normalized_expected}"
            )
        if actual_sha256 != ks_sha256:
            raise ValueError(
                f"APK signing certificate SHA-256 mismatch against keystore: "
                f"actual={actual_sha256} != keystore={ks_sha256}"
            )

    return {
        "tool": tool_used,
        "subject": subject_dn,
        "sha256": actual_sha256,
        "keystore_sha256": ks_sha256 or "",
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Verify Android Release APK signature & certificate SHA-256")
    parser.add_argument("apk", help="Path to built APK file")
    parser.add_argument(
        "--expected-sha256",
        default=os.environ.get("ANDROID_RELEASE_CERT_SHA256") or None,
        help="Expected certificate SHA-256 fingerprint (or env ANDROID_RELEASE_CERT_SHA256)",
    )
    parser.add_argument(
        "--require-expected-sha256",
        action="store_true",
        help="Fail closed if --expected-sha256 / ANDROID_RELEASE_CERT_SHA256 is missing, empty, or invalid",
    )
    parser.add_argument("--keystore", default=None, help="Path to release keystore for cross-checking SHA-256")
    parser.add_argument(
        "--alias",
        default=os.environ.get("ANDROID_KEY_ALIAS") or None,
        help="Keystore alias (or env ANDROID_KEY_ALIAS)",
    )
    parser.add_argument(
        "--storepass",
        default=os.environ.get("ANDROID_KEYSTORE_PASSWORD") or None,
        help="Keystore password (or env ANDROID_KEYSTORE_PASSWORD)",
    )
    parser.add_argument("--apksigner", default=None, help="Explicit path to apksigner binary")
    parser.add_argument("--keytool", default=None, help="Explicit path to keytool binary")
    parser.add_argument("--allow-debug", action="store_true", help="Allow CN=Android Debug certificate (non-release only)")
    args = parser.parse_args(argv)

    try:
        info = verify_apk_signature(
            Path(args.apk),
            expected_sha256=args.expected_sha256,
            require_expected_sha256=args.require_expected_sha256,
            keystore_path=Path(args.keystore) if args.keystore else None,
            alias=args.alias,
            storepass=args.storepass,
            allow_debug=args.allow_debug,
            apksigner_bin=args.apksigner,
            keytool_bin=args.keytool,
        )
    except Exception as exc:
        print(f"::error::[APK-SIGN-CHECK FAILED] {exc}", file=sys.stderr)
        return 1

    print(
        f"[PASS] APK signature verified via {info['tool']}: "
        f"subject={info['subject']} sha256={info['sha256']}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
