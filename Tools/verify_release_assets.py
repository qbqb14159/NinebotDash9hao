#!/usr/bin/env python3
# Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
# SPDX-License-Identifier: GPL-3.0-only
"""Unified strict GitHub Release asset & integrity verifier for NinebotDash9hao.

Phase 3 Rev 3 (P1-2):
Shared across CI (`ci_publish_release.py`), Bash (`auto_release.sh`), and Watcher (`watch_ninebotdash.py`):
1. Pre-verifies repository accessibility via `gh api -i repos/<repo>` (HTTP 200 + full_name match).
2. Verifies remote tag ref via `gh api -i repos/<repo>/git/ref/tags/<tag>` (strictly distinguishing 404 vs
   403/429/5xx/timeout/malformed JSON; dereferences annotated tags; enforces `--expected-sha` when given).
3. Verifies Release metadata (`draft == false` unless `--allow-draft`) and exact 4 paired asset filenames
   matching the expected `<tag>` version (never suffix-only matching!).
4. Downloads the 4 paired assets to an auto-cleaned temporary directory, parses `.ipa.sha256` and
   `.apk.sha256` (`<64-hex>  <paired-filename>`), computes real SHA-256 of the downloaded `.ipa` and
   `.apk`, and verifies strict equality.
5. When `--local-assets-dir` is supplied, additionally computes real SHA-256 of all 4 local files and
   rejects same-size-different-content discrepancies.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any

HTTP_STATUS_RE = re.compile(r"^HTTP/\S+\s+(\d{3})\b")
SHA256_LINE_RE = re.compile(r"^([0-9a-fA-F]{64})\s+\*?(.+?)\s*$")
SHA40_RE = re.compile(r"^[0-9a-fA-F]{40}$")


def parse_http_response(raw_stdout: str) -> tuple[int | None, str]:
    """Parse HTTP status code and response body from `gh api -i` output."""
    if not raw_stdout:
        return None, ""
    text = raw_stdout.replace("\r\n", "\n")
    status_code: int | None = None
    body = text
    while text.startswith("HTTP/"):
        sep_idx = text.find("\n\n")
        if sep_idx == -1:
            header_block = text
            rest = ""
        else:
            header_block = text[:sep_idx]
            rest = text[sep_idx + 2 :]
        first_line = header_block.splitlines()[0].strip() if header_block else ""
        m = HTTP_STATUS_RE.match(first_line)
        if not m:
            return None, ""
        status_code = int(m.group(1))
        body = rest
        if rest.startswith("HTTP/"):
            text = rest
        else:
            break
    return status_code, body


def gh_api_get(gh_bin: str, endpoint: str, *, timeout: float = 30.0) -> tuple[int | None, Any, str]:
    try:
        proc = subprocess.run(
            [gh_bin, "api", "-i", endpoint],
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
    except subprocess.TimeoutExpired:
        return None, None, f"gh api -i {endpoint} timed out after {timeout}s"
    except OSError as exc:
        return None, None, f"gh api -i {endpoint} execution failed: {exc}"

    status_code, body = parse_http_response(proc.stdout)
    if status_code is None:
        detail = (proc.stderr or proc.stdout or "").strip() or f"exit={proc.returncode}"
        return None, None, f"gh api -i {endpoint} returned no valid HTTP status ({detail})"

    body_stripped = body.strip()
    if not body_stripped:
        if status_code == 404:
            return 404, None, ""
        return status_code, None, f"gh api -i {endpoint} returned HTTP {status_code} with empty body"

    try:
        parsed = json.loads(body_stripped)
    except json.JSONDecodeError as exc:
        return status_code, None, f"gh api -i {endpoint} returned invalid JSON (HTTP {status_code}): {exc}"

    return status_code, parsed, ""


def file_sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(65536), b""):
            h.update(chunk)
    return h.hexdigest().lower()


def verify_repo_accessible(gh_bin: str, repo: str, *, timeout: float) -> None:
    status, data, err = gh_api_get(gh_bin, f"repos/{repo}", timeout=timeout)
    if status != 200 or not isinstance(data, dict):
        raise RuntimeError(f"Repository pre-check failed for {repo}: status={status}, err={err or data}")
    full_name = str(data.get("full_name") or "")
    if full_name.lower() != repo.lower():
        raise RuntimeError(f"Repository full_name mismatch: expected={repo!r}, actual={full_name!r}")


def resolve_remote_tag_commit_sha(
    gh_bin: str,
    repo: str,
    tag: str,
    *,
    timeout: float,
) -> str | None:
    """Return dereferenced commit SHA on HTTP 200, None ONLY on confirmed HTTP 404; raise on all errors."""
    status, data, err = gh_api_get(gh_bin, f"repos/{repo}/git/ref/tags/{tag}", timeout=timeout)
    if status == 404:
        return None
    if status != 200 or not isinstance(data, dict):
        raise RuntimeError(f"Remote tag query failed closed for {tag}: HTTP {status} ({err or data})")

    obj = data.get("object")
    if not isinstance(obj, dict):
        raise RuntimeError(f"Remote tag {tag} response missing 'object' dict")
    sha = str(obj.get("sha") or "").strip()
    obj_type = str(obj.get("type") or "").strip()
    if not sha or not obj_type:
        raise RuntimeError(f"Remote tag {tag} response missing object.sha or object.type")

    depth = 0
    while obj_type == "tag":
        depth += 1
        if depth > 5:
            raise RuntimeError(f"Annotated tag dereference exceeded max depth for {tag}")
        t_status, t_data, t_err = gh_api_get(gh_bin, f"repos/{repo}/git/tags/{sha}", timeout=timeout)
        if t_status != 200 or not isinstance(t_data, dict):
            raise RuntimeError(
                f"Annotated tag dereference failed for {tag} ({sha}): HTTP {t_status} ({t_err or t_data})"
            )
        t_obj = t_data.get("object")
        if not isinstance(t_obj, dict):
            raise RuntimeError(f"Annotated tag object {sha} missing 'object' dict")
        sha = str(t_obj.get("sha") or "").strip()
        obj_type = str(t_obj.get("type") or "").strip()
        if not sha or not obj_type:
            raise RuntimeError(f"Annotated tag object {tag} missing dereferenced sha/type")

    if obj_type != "commit":
        raise RuntimeError(f"Remote tag {tag} resolved to unexpected object type {obj_type!r} (sha={sha})")
    return sha


def _normalize_release_record(raw: dict[str, Any], repo: str, fallback_tag: str) -> dict[str, Any]:
    rel_id = raw.get("id") if raw.get("id") is not None else raw.get("databaseId")
    tag_name = str(raw.get("tag_name") or raw.get("tagName") or "").strip()
    if "draft" in raw:
        is_draft = bool(raw.get("draft"))
    else:
        is_draft = bool(raw.get("isDraft", False))
    target_commitish = str(raw.get("target_commitish") or "").strip()
    html_url = str(
        raw.get("html_url")
        or raw.get("url")
        or f"https://github.com/{repo}/releases/tag/{tag_name or fallback_tag}"
    )
    assets = raw.get("assets") if isinstance(raw.get("assets"), list) else []
    return {
        "id": rel_id,
        "tag_name": tag_name,
        "draft": is_draft,
        "target_commitish": target_commitish,
        "html_url": html_url,
        "assets": assets,
    }


def fetch_release_record(
    gh_bin: str,
    repo: str,
    tag: str,
    *,
    allow_draft: bool = False,
    timeout: float = 30.0,
    max_pages: int = 5,
) -> dict[str, Any] | None:
    """Fetch release metadata fail-closed, supporting both published releases and Drafts.

    1) Queries `repos/{repo}/releases/tags/{tag}` via `gh api -i`.
       - HTTP 200 + valid dict -> returns normalized record.
       - Any non-404 status / timeout / invalid JSON -> raises RuntimeError (fail-closed).
    2) On confirmed HTTP 404:
       - If `allow_draft` is False -> returns None.
       - If `allow_draft` is True -> paginates `repos/{repo}/releases?per_page=100&page=N`
         to locate Drafts matching `tag_name == tag`; fails closed on API errors or duplicate matches.
    """
    status, data, err = gh_api_get(gh_bin, f"repos/{repo}/releases/tags/{tag}", timeout=timeout)
    if status == 200 and isinstance(data, dict):
        return _normalize_release_record(data, repo, tag)
    if status != 404:
        raise RuntimeError(f"Release query failed closed for {tag}: HTTP {status} ({err or data})")
    if not allow_draft:
        return None

    matches: list[dict[str, Any]] = []
    for page in range(1, max(1, int(max_pages)) + 1):
        endpoint = f"repos/{repo}/releases?per_page=100&page={page}"
        l_status, l_data, l_err = gh_api_get(gh_bin, endpoint, timeout=timeout)
        if l_status != 200 or not isinstance(l_data, list):
            raise RuntimeError(
                f"Draft release list query failed closed for {tag} ({endpoint}): "
                f"HTTP {l_status} ({l_err or l_data})"
            )
        for item in l_data:
            if not isinstance(item, dict):
                continue
            item_tag = str(item.get("tag_name") or item.get("tagName") or "").strip()
            if item_tag == tag:
                matches.append(_normalize_release_record(item, repo, tag))
        if len(l_data) < 100:
            break

    if len(matches) > 1:
        ids = [m.get("id") for m in matches]
        raise RuntimeError(
            f"Multiple releases/drafts found for tag {tag} (ids={ids}); refusing ambiguous operation!"
        )
    if len(matches) == 1:
        return matches[0]
    return None


def match_paired_release_assets(
    assets_list: Any,
    tag: str,
    *,
    ipa_name: str | None = None,
    apk_name: str | None = None,
    effective_build: int | None = None,
) -> tuple[str, str, dict[str, int]]:
    """Validate and return (ipa_name, apk_name, {name: size}) for the 4 paired release assets.

    Rejects suffix-only spoofed names (e.g., a.ipa, b.ipa.sha256, c.apk, d.apk.sha256),
    wrong-version names, unpaired .sha256 names, or empty assets.
    """
    if not isinstance(assets_list, list):
        raise RuntimeError("Release assets field is not a list")

    asset_sizes: dict[str, int] = {}
    for item in assets_list:
        if isinstance(item, dict) and item.get("name"):
            asset_sizes[str(item["name"])] = int(item.get("size") or 0)

    version = tag[1:] if tag.startswith("v") else tag
    ver_pat = re.escape(version)
    build_pat = re.escape(str(int(effective_build))) if effective_build is not None else r"\d+"

    if ipa_name:
        matched_ipa = ipa_name
        if matched_ipa not in asset_sizes:
            raise RuntimeError(f"Missing expected IPA asset: {matched_ipa}")
    elif effective_build is not None:
        matched_ipa = f"NinebotDash9hao-{version}-build{int(effective_build)}-unsigned.ipa"
        if matched_ipa not in asset_sizes:
            raise RuntimeError(
                f"Missing expected canonical IPA asset for {tag} (build {effective_build}): {matched_ipa} "
                f"(all assets: {sorted(asset_sizes)})"
            )
    else:
        ipa_re = re.compile(rf"^NinebotDash9hao-(?:v?{ver_pat})(?:-build{build_pat})?-unsigned\.ipa$")
        ipa_cands = sorted(n for n in asset_sizes if ipa_re.match(n))
        if len(ipa_cands) != 1:
            raise RuntimeError(
                f"Expected exactly 1 canonical IPA asset for {tag}, found {ipa_cands} "
                f"(all assets: {sorted(asset_sizes)})"
            )
        matched_ipa = ipa_cands[0]

    if apk_name:
        matched_apk = apk_name
        if matched_apk not in asset_sizes:
            raise RuntimeError(f"Missing expected APK asset: {matched_apk}")
    elif effective_build is not None:
        matched_apk = f"NinebotDash9hao-Android-{version}-build{int(effective_build)}-release.apk"
        if matched_apk not in asset_sizes:
            raise RuntimeError(
                f"Missing expected canonical APK asset for {tag} (build {effective_build}): {matched_apk} "
                f"(all assets: {sorted(asset_sizes)})"
            )
    else:
        apk_re = re.compile(rf"^NinebotDash9hao-(?:Android-)?(?:v?{ver_pat})(?:-build{build_pat})?-release\.apk$")
        apk_cands = sorted(n for n in asset_sizes if apk_re.match(n))
        if len(apk_cands) != 1:
            raise RuntimeError(
                f"Expected exactly 1 canonical APK asset for {tag}, found {apk_cands} "
                f"(all assets: {sorted(asset_sizes)})"
            )
        matched_apk = apk_cands[0]

    expected_four = [
        matched_ipa,
        f"{matched_ipa}.sha256",
        matched_apk,
        f"{matched_apk}.sha256",
    ]
    missing_or_empty = [n for n in expected_four if asset_sizes.get(n, 0) <= 0]
    if missing_or_empty:
        raise RuntimeError(
            f"Paired release assets missing or empty for {tag}: {missing_or_empty} "
            f"(all assets: {sorted(asset_sizes)})"
        )

    return matched_ipa, matched_apk, {n: asset_sizes[n] for n in expected_four}


def parse_sha256_file(sha_path: Path, expected_artifact_name: str) -> str:
    """Parse `<64-hex>  <exact_paired_filename>` (also tolerating `dist/<exact_paired_filename>` from shasum)."""
    raw = sha_path.read_text(encoding="utf-8", errors="strict").strip()
    lines = [ln.strip() for ln in raw.splitlines() if ln.strip()]
    if len(lines) != 1:
        raise RuntimeError(f"Invalid SHA-256 file {sha_path.name}: expected 1 non-empty line, got {len(lines)}")
    m = SHA256_LINE_RE.match(lines[0])
    if not m:
        raise RuntimeError(f"Invalid SHA-256 line format in {sha_path.name}: {lines[0]!r}")
    digest = m.group(1).lower()
    listed_name = m.group(2).strip()
    allowed_names = {
        expected_artifact_name,
        f"dist/{expected_artifact_name}",
        f"./{expected_artifact_name}",
    }
    if listed_name not in allowed_names:
        raise RuntimeError(
            f"SHA-256 file {sha_path.name} references wrong filename {listed_name!r} "
            f"(expected {expected_artifact_name!r})"
        )
    return digest


def download_release_assets(
    gh_bin: str,
    repo: str,
    tag: str,
    asset_names: list[str],
    dest_dir: Path,
    *,
    timeout: float = 180.0,
) -> None:
    cmd = [gh_bin, "release", "download", tag, "--repo", repo, "--dir", str(dest_dir)]
    for name in asset_names:
        cmd.extend(["--pattern", name])
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, check=False)
    except subprocess.TimeoutExpired as exc:
        raise RuntimeError(f"gh release download {tag} timed out after {timeout}s") from exc
    if proc.returncode != 0:
        detail = (proc.stderr or proc.stdout or "").strip() or f"exit={proc.returncode}"
        raise RuntimeError(f"gh release download {tag} failed (exit={proc.returncode}): {detail}")


def verify_release(
    *,
    gh_bin: str,
    repo: str,
    tag: str,
    expected_sha: str | None = None,
    ipa_name: str | None = None,
    apk_name: str | None = None,
    effective_build: int | None = None,
    local_assets_dir: Path | None = None,
    allow_draft: bool = False,
    require_tag_ref: bool = True,
    api_timeout: float = 30.0,
    download_timeout: float = 180.0,
) -> dict[str, Any]:
    if expected_sha and not SHA40_RE.match(expected_sha.strip()):
        raise RuntimeError(f"Invalid --expected-sha (must be 40-hex): {expected_sha!r}")
    exp_sha_norm = expected_sha.strip().lower() if expected_sha else None

    # 1. Pre-check repository accessibility
    verify_repo_accessible(gh_bin, repo, timeout=api_timeout)

    # 2. Verify tag ref & dereferenced commit SHA
    tag_commit_sha = resolve_remote_tag_commit_sha(gh_bin, repo, tag, timeout=api_timeout)
    if require_tag_ref and tag_commit_sha is None:
        raise RuntimeError(f"Remote git tag ref refs/tags/{tag} does not exist (HTTP 404)")
    if exp_sha_norm is not None:
        if tag_commit_sha is None:
            if require_tag_ref:
                raise RuntimeError(f"Expected tag {tag} at {exp_sha_norm}, but remote tag ref is absent")
        elif tag_commit_sha.lower() != exp_sha_norm:
            raise RuntimeError(
                f"Remote tag {tag} commit SHA ({tag_commit_sha}) != expected SHA ({exp_sha_norm})"
            )

    # 3. Query release metadata
    release_url = f"https://github.com/{repo}/releases/tag/{tag}"
    if allow_draft:
        proc = subprocess.run(
            [gh_bin, "release", "view", tag, "--repo", repo, "--json", "isDraft,url,assets"],
            capture_output=True,
            text=True,
            timeout=api_timeout,
            check=False,
        )
        if proc.returncode != 0:
            detail = (proc.stderr or proc.stdout or "").strip() or f"exit={proc.returncode}"
            raise RuntimeError(f"gh release view {tag} failed: {detail}")
        try:
            rel_data = json.loads(proc.stdout)
        except json.JSONDecodeError as exc:
            raise RuntimeError(f"gh release view {tag} returned invalid JSON: {exc}") from exc
        is_draft = bool(rel_data.get("isDraft"))
        release_url = str(rel_data.get("url") or release_url)
        assets_list = rel_data.get("assets")
    else:
        rel_status, rel_data, rel_err = gh_api_get(
            gh_bin, f"repos/{repo}/releases/tags/{tag}", timeout=api_timeout
        )
        if rel_status != 200 or not isinstance(rel_data, dict):
            raise RuntimeError(
                f"Release query failed for {tag}: HTTP {rel_status} ({rel_err or rel_data})"
            )
        is_draft = bool(rel_data.get("draft"))
        if is_draft:
            raise RuntimeError(f"Release {tag} is still a Draft")
        release_url = str(rel_data.get("html_url") or rel_data.get("url") or release_url)
        assets_list = rel_data.get("assets")

    # 4. Validate exact 4 paired filenames and non-empty sizes
    matched_ipa, matched_apk, paired_sizes = match_paired_release_assets(
        assets_list,
        tag,
        ipa_name=ipa_name,
        apk_name=apk_name,
        effective_build=effective_build,
    )
    expected_four = [
        matched_ipa,
        f"{matched_ipa}.sha256",
        matched_apk,
        f"{matched_apk}.sha256",
    ]

    # 5. Download all 4 paired assets to temporary directory and verify real SHA-256 digests
    computed_digests: dict[str, str] = {}
    with tempfile.TemporaryDirectory(prefix="nbd-verify-release-") as tmpdir:
        tmp_path = Path(tmpdir)
        download_release_assets(
            gh_bin, repo, tag, expected_four, tmp_path, timeout=download_timeout
        )
        for name in expected_four:
            dl_file = tmp_path / name
            if not dl_file.is_file() or dl_file.stat().st_size <= 0:
                raise RuntimeError(f"Downloaded release asset missing or empty: {name}")
            if dl_file.stat().st_size != paired_sizes[name]:
                raise RuntimeError(
                    f"Downloaded asset size mismatch for {name}: "
                    f"disk={dl_file.stat().st_size} != api={paired_sizes[name]}"
                )
            computed_digests[name] = file_sha256(dl_file)

        # Verify .sha256 files match actual downloaded binary SHA-256
        for bin_name in (matched_ipa, matched_apk):
            sha_file = tmp_path / f"{bin_name}.sha256"
            declared_digest = parse_sha256_file(sha_file, bin_name)
            actual_digest = computed_digests[bin_name]
            if actual_digest != declared_digest:
                raise RuntimeError(
                    f"SHA-256 mismatch for {bin_name}: "
                    f"actual={actual_digest} != {sha_file.name}({declared_digest})"
                )

        # 6. If local_assets_dir provided, verify byte-exact SHA-256 equality (rejects same-size-different-content)
        if local_assets_dir is not None:
            for name in expected_four:
                local_file = local_assets_dir / name
                if not local_file.is_file() or local_file.stat().st_size <= 0:
                    raise RuntimeError(f"Local reference asset missing or empty: {local_file}")
                local_size = local_file.stat().st_size
                if local_size != paired_sizes[name]:
                    raise RuntimeError(
                        f"Asset size mismatch vs local build for {name}: "
                        f"remote={paired_sizes[name]} != local={local_size}"
                    )
                local_digest = file_sha256(local_file)
                if computed_digests[name] != local_digest:
                    raise RuntimeError(
                        f"Asset SHA-256 content mismatch vs local build for {name} "
                        f"(same-size-different-content rejected): "
                        f"remote={computed_digests[name]} != local={local_digest}"
                    )

    return {
        "ok": True,
        "repo": repo,
        "tag": tag,
        "tag_commit_sha": tag_commit_sha,
        "is_draft": is_draft,
        "release_url": release_url,
        "ipa_name": matched_ipa,
        "apk_name": matched_apk,
        "assets": paired_sizes,
        "sha256": computed_digests,
    }


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Unified strict GitHub Release asset & SHA-256 verifier")
    parser.add_argument("--repo", required=True, help="GitHub repo (owner/name)")
    parser.add_argument("--tag", required=True, help="Release tag (e.g. v1.7.1-custom.1)")
    parser.add_argument("--expected-sha", default=None, help="Expected 40-hex commit SHA for refs/tags/<tag>")
    parser.add_argument("--ipa-name", default=None, help="Exact expected IPA asset filename")
    parser.add_argument("--apk-name", default=None, help="Exact expected APK asset filename")
    parser.add_argument("--effective-build", type=int, default=None, help="Expected effective build number")
    parser.add_argument("--local-assets-dir", default=None, help="Local assets dir to compare exact SHA-256 against")
    parser.add_argument("--allow-draft", action="store_true", help="Allow verifying a Draft release before publish")
    parser.add_argument("--skip-tag-ref-check", action="store_true", help="Allow missing tag ref (only for pre-publish Draft)")
    parser.add_argument(
        "--gh-bin",
        default=os.environ.get("GH_BIN") or os.environ.get("NINEBOTDASH_GH_BIN") or "gh",
    )
    parser.add_argument(
        "--api-timeout",
        type=float,
        default=float(os.environ.get("NINEBOTDASH_CI_API_TIMEOUT_SEC") or "30"),
    )
    parser.add_argument(
        "--download-timeout",
        type=float,
        default=float(os.environ.get("NINEBOTDASH_RELEASE_DOWNLOAD_TIMEOUT_SEC") or "180"),
    )
    parser.add_argument("--json", action="store_true", dest="as_json", help="Emit JSON result on stdout")
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_arg_parser()
    args = parser.parse_args(argv)
    try:
        info = verify_release(
            gh_bin=args.gh_bin,
            repo=args.repo,
            tag=args.tag,
            expected_sha=args.expected_sha,
            ipa_name=args.ipa_name,
            apk_name=args.apk_name,
            effective_build=args.effective_build,
            local_assets_dir=Path(args.local_assets_dir) if args.local_assets_dir else None,
            allow_draft=args.allow_draft,
            require_tag_ref=(not args.skip_tag_ref_check),
            api_timeout=args.api_timeout,
            download_timeout=args.download_timeout,
        )
    except Exception as exc:
        print(f"::error::[VERIFY-RELEASE-ASSETS FAILED] {exc}", file=sys.stderr)
        return 1

    if args.as_json:
        print(json.dumps(info, ensure_ascii=False))
    else:
        print(
            f"[PASS] Release {args.tag} verified: tag_sha={info['tag_commit_sha']} "
            f"ipa={info['ipa_name']} apk={info['apk_name']} url={info['release_url']}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
