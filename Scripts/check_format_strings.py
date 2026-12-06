#!/usr/bin/env python3
"""机械守卫脚本：
1. 静态扫描 Swift `String(format:)` 与 Kotlin `String.format(`，阻断把 Int 传给 %f 浮点占位符导致的 0/nan 隐蔽事故；
2. 校验 iOS (Info.plist / project.pbxproj) 与 Android (build.gradle.kts) 及可选 source.json 的版本号与构建号完全一致。
"""

from __future__ import annotations

import argparse
import json
import plistlib
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

# 明确为整型（Int）的属性/变量名，绝不允许传给 %f / %.0f / %.1f 等浮点格式符
INT_IDENTIFIERS = (
    "powerWatts",
    "peakPowerWatts",
    "socPercent",
    "sentFrames",
    "targetFPS",
    "congestionLevel",
    "rttMilliseconds",
    "encoderErrorCount",
    "bmsPacketsReceived",
    "bmsCRCErrorCount",
    "renderAnomalyCount",
    "bmsPowerWatts",
    "bmsSocPercent",
)

FLOAT_SPEC_RE = re.compile(r"%[+\-0-9.#]*[fFeEgGaA]")
SWIFT_FORMAT_CALL_RE = re.compile(r'String\s*\(\s*format:\s*"([^"]*)"\s*,([^\n)]*)\)')
INT_CLOSURE_MAP_RE = re.compile(
    r'\b(' + "|".join(INT_IDENTIFIERS) + r')\s*\.\s*map\s*\{\s*String\s*\(\s*format:\s*"([^"]*)"\s*,\s*\$0\s*\)'
)
KOTLIN_FORMAT_CALL_RE = re.compile(r'String\.format\s*\(\s*(?:Locale\.US\s*,\s*)?"([^"]*)"\s*,([^\n)]*)\)')


def check_format_strings() -> list[str]:
    errors: list[str] = []
    swift_files = list((ROOT / "Sources").rglob("*.swift")) + list((ROOT / "App").rglob("*.swift"))
    kotlin_files = list((ROOT / "android/app/src/main/java").rglob("*.kt"))

    for path in swift_files:
        text = path.read_text(encoding="utf-8")
        for lineno, line in enumerate(text.splitlines(), start=1):
            # Pattern A: optionalInt.map { String(format: "%.0fW", $0) }
            for m in INT_CLOSURE_MAP_RE.finditer(line):
                ident, fmt = m.group(1), m.group(2)
                if FLOAT_SPEC_RE.search(fmt):
                    errors.append(
                        f"[FORMAT-BUG] {path.relative_to(ROOT)}:{lineno}: "
                        f"整型 `{ident}` 传入浮点格式串 `{fmt}`（会导致正数显示 0、负数显示 nan！请改用 `\"\\($0)\"` 或 `Double($0)`）"
                    )
            # Pattern B: String(format: "...", arg1, arg2)
            for m in SWIFT_FORMAT_CALL_RE.finditer(line):
                fmt, args_str = m.group(1), m.group(2)
                specs = re.findall(r"%(?:%|[-+0-9.#lh]*(?:[dDuUxXoOfFeEgGaAsScCp@]))", fmt)
                real_specs = [s for s in specs if s != "%%"]
                args = [a.strip() for a in args_str.split(",") if a.strip()]
                for spec, arg in zip(real_specs, args):
                    if FLOAT_SPEC_RE.fullmatch(spec):
                        if any(re.search(rf"\b{ident}\b", arg) and "Double(" not in arg and "CGFloat(" not in arg for ident in INT_IDENTIFIERS):
                            errors.append(
                                f"[FORMAT-BUG] {path.relative_to(ROOT)}:{lineno}: "
                                f"整型参数 `{arg}` 匹配浮点格式符 `{spec}`（请改用 `%d` 或显式 `Double(...)`）"
                            )
                        if re.match(r"^Int\s*\(", arg):
                            errors.append(
                                f"[FORMAT-BUG] {path.relative_to(ROOT)}:{lineno}: "
                                f"`Int(...)` 表达式 `{arg}` 传入浮点格式符 `{spec}`"
                            )

    for path in kotlin_files:
        text = path.read_text(encoding="utf-8")
        for lineno, line in enumerate(text.splitlines(), start=1):
            for m in KOTLIN_FORMAT_CALL_RE.finditer(line):
                fmt, args_str = m.group(1), m.group(2)
                specs = re.findall(r"%(?:%|[-+0-9.#]*[dDuUxXoOfFeEgGaAsScCbBhH])", fmt)
                real_specs = [s for s in specs if s != "%%"]
                args = [a.strip() for a in args_str.split(",") if a.strip()]
                for spec, arg in zip(real_specs, args):
                    if FLOAT_SPEC_RE.fullmatch(spec):
                        if any(re.search(rf"\b{ident}\b", arg) and ".toDouble()" not in arg and ".toFloat()" not in arg for ident in INT_IDENTIFIERS):
                            errors.append(
                                f"[FORMAT-BUG] {path.relative_to(ROOT)}:{lineno}: "
                                f"Kotlin 整型 `{arg}` 传入浮点格式符 `{spec}`（会抛出 IllegalFormatConversionException，请改用 `%d` 或 `.toDouble()`）"
                            )
    return errors


def check_versions(include_source_json: bool) -> list[str]:
    errors: list[str] = []

    plist_path = ROOT / "App/Info.plist"
    with plist_path.open("rb") as f:
        plist = plistlib.load(f)
    ios_ver = str(plist["CFBundleShortVersionString"])
    ios_build = str(plist["CFBundleVersion"])

    pbx_text = (ROOT / "NinebotFighterHUD.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
    pbx_vers = set(re.findall(r"MARKETING_VERSION\s*=\s*([^;]+);", pbx_text))
    pbx_builds = set(re.findall(r"CURRENT_PROJECT_VERSION\s*=\s*([^;]+);", pbx_text))
    if pbx_vers != {ios_ver}:
        errors.append(f"[VERSION-MISMATCH] project.pbxproj MARKETING_VERSION={pbx_vers} != App/Info.plist ({ios_ver})")
    if pbx_builds != {ios_build}:
        errors.append(f"[VERSION-MISMATCH] project.pbxproj CURRENT_PROJECT_VERSION={pbx_builds} != App/Info.plist ({ios_build})")

    gradle_text = (ROOT / "android/app/build.gradle.kts").read_text(encoding="utf-8")
    m_ver = re.search(r'versionName\s*=\s*"([^"]+)"', gradle_text)
    m_code = re.search(r"versionCode\s*=\s*(\d+)", gradle_text)
    and_ver = m_ver.group(1) if m_ver else ""
    and_code = m_code.group(1) if m_code else ""
    if and_ver != ios_ver:
        errors.append(f"[VERSION-MISMATCH] Android versionName={and_ver} != iOS ({ios_ver})")
    if and_code != ios_build:
        errors.append(f"[VERSION-MISMATCH] Android versionCode={and_code} != iOS ({ios_build})")

    # 校验双端「新版特性」弹窗与设置页入口必须同步为当前版本号，防止升版后仍显示旧版特性
    whats_new_checks = [
        ("App/Views/ContentView.swift", f"九号骑行仪表g v{ios_ver}"),
        ("App/Views/SettingsView.swift", f"查看 v{ios_ver} 新版特性"),
        ("Android/app/src/main/java/com/ninebotfighterhud/app/ui/MainActivity.kt", f"九号骑行仪表g v{ios_ver} 新版特性"),
        ("Android/app/src/main/java/com/ninebotfighterhud/app/ui/SettingsScreen.kt", f"查看 v{ios_ver} 新版特性"),
    ]
    for rel_path, expected_text in whats_new_checks:
        file_text = (ROOT / rel_path).read_text(encoding="utf-8")
        if expected_text not in file_text:
            errors.append(
                f"[WHATS-NEW-MISMATCH] {rel_path} 未包含当前版本「{expected_text}」，请同步更新该版本的新版特性弹窗与设置入口文案"
            )

    if include_source_json:
        src_json = json.loads((ROOT / "source.json").read_text(encoding="utf-8"))
        app0 = src_json["apps"][0]
        if app0.get("version") != ios_ver:
            errors.append(f"[VERSION-MISMATCH] source.json version={app0.get('version')} != iOS ({ios_ver})")
        top_v = app0["versions"][0]
        if top_v.get("version") != ios_ver or str(top_v.get("buildVersion")) != ios_build:
            errors.append(
                f"[VERSION-MISMATCH] source.json versions[0]=({top_v.get('version')}, {top_v.get('buildVersion')}) != ({ios_ver}, {ios_build})"
            )

    return errors


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--check-source-json", action="store_true", help="同时校验 source.json 版本一致")
    args = parser.parse_args()

    errs = check_format_strings() + check_versions(include_source_json=args.check_source_json)
    if errs:
        print("❌ 静态守卫检查未通过：", file=sys.stderr)
        for e in errs:
            print("  -", e, file=sys.stderr)
        return 1

    print("✅ 静态格式串守卫 + 双端版本号一致性检查全部通过")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
