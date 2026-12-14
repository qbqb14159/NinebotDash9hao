#!/usr/bin/env python3
# Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
# SPDX-License-Identifier: GPL-3.0-only
"""Verify GitHub Actions workflow checkout SHA matches dispatched expected_sha.

Phase 3 Rev 3 (P0-2):
- When `--expected-sha` is non-empty, requires both `--expected-sha` and `--actual-sha`
  to be valid 40-hex Git commit SHAs and strictly equal (case-insensitive).
- Exits 1 on any mismatch or malformed SHA so a workflow run dispatched for commit A
  can never silently build or publish commit B.
"""

from __future__ import annotations

import argparse
import re
import sys

SHA40_RE = re.compile(r"^[0-9a-fA-F]{40}$")


def verify_workflow_sha(expected_sha: str, actual_sha: str) -> tuple[bool, str]:
    exp = (expected_sha or "").strip()
    act = (actual_sha or "").strip()

    if not exp:
        return True, f"expected_sha 未指定，跳过严格 SHA 核验 (actual_sha={act or 'N/A'})"

    if not SHA40_RE.match(exp):
        return False, f"expected_sha 格式非法（需为 40 位十六进制 SHA）: {exp!r}"

    if not SHA40_RE.match(act):
        return False, f"actual_sha 格式非法（需为 40 位十六进制 SHA）: {act!r}"

    if exp.lower() != act.lower():
        return False, f"Workflow SHA 不一致: expected_sha={exp} != actual_sha={act}"

    return True, f"Workflow SHA 核验通过: {act.lower()}"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Verify workflow checkout SHA matches expected_sha")
    parser.add_argument("--expected-sha", default="", help="Expected 40-hex commit SHA from workflow_dispatch input")
    parser.add_argument("--actual-sha", required=True, help="Actual github.sha checked out by workflow")
    args = parser.parse_args(argv)

    ok, msg = verify_workflow_sha(args.expected_sha, args.actual_sha)
    if not ok:
        print(f"::error::[WORKFLOW-SHA-CHECK FAILED] {msg}", file=sys.stderr)
        return 1

    print(f"[PASS] {msg}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
