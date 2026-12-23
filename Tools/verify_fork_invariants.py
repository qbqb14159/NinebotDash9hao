#!/usr/bin/env python3
# Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
# SPDX-License-Identifier: GPL-3.0-only

"""Machine-verifiable Fork invariants checker for NinebotDash9hao.

Blocks release (non-zero exit code) if any critical customization or zero-conflict
redline documented in FORK_CUSTOMIZATIONS.md is violated:
  1. App display name on iOS & Android is `九号仪表投屏`
  2. BLE offline key handshake hooks (3 symbols across iOS & Android) are intact
  3. DashboardRenderer LightAppearanceDashCanvasProxy & CustomOverlayHub hooks are intact
  4. Upstream Themes/ untouched (when upstream ref is available) + sync_themes.py --check
     + sync_whats_new.py --check pass
  5. Preinstalled private FluxVM .ndtheme packages exist on both platforms & pass theme_pkg.py validate
"""

from __future__ import annotations

import argparse
import json
import os
import plistlib
import re
import subprocess
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
EXPECTED_APP_NAME = "九号仪表投屏"
PREINSTALLED_THEMES = (
    "classic_twin_dial-v1.0.0.ndtheme",
    "scuderia_yellow-v1.0.0.ndtheme",
)
FORBIDDEN_DEFAULT_CONFIG_TOKENS = (
    "CUSTOM_RELEASE_TAG",
    "resolvedCustomVersionCode",
    "customVersionCode",
    "customReleaseTag",
    "findProperty",
    "gradleProperty",
    "System.getenv",
    "buildConfigField",
)


def extract_brace_block(text: str, block_name: str) -> str | None:
    """Extract the inner content of `<block_name> { ... }` using brace-depth matching."""
    m = re.search(rf"\b{re.escape(block_name)}\s*\{{", text)
    if not m:
        return None
    start_idx = m.end()
    depth = 1
    i = start_idx
    n = len(text)
    in_str = False
    in_line_comment = False
    in_block_comment = False

    while i < n:
        ch = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        if in_line_comment:
            if ch == "\n":
                in_line_comment = False
            i += 1
            continue
        if in_block_comment:
            if ch == "*" and nxt == "/":
                in_block_comment = False
                i += 2
                continue
            i += 1
            continue
        if in_str:
            if ch == "\\":
                i += 2
                continue
            if ch == '"':
                in_str = False
            i += 1
            continue

        if ch == "/" and nxt == "/":
            in_line_comment = True
            i += 2
            continue
        if ch == "/" and nxt == "*":
            in_block_comment = True
            i += 2
            continue
        if ch == '"':
            in_str = True
            i += 1
            continue
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return text[start_idx:i]
        i += 1
    return None


class InvariantChecker:
    def __init__(
        self,
        skip_sync_checks: bool = False,
        require_upstream_ref: bool = False,
        root: Path = ROOT,
    ) -> None:
        self.root = Path(root).resolve()
        self.skip_sync_checks = skip_sync_checks
        self.require_upstream_ref = require_upstream_ref
        self.failures: list[str] = []
        self.passes: list[str] = []

    def ok(self, msg: str) -> None:
        self.passes.append(msg)
        print(f"  [PASS] {msg}")

    def fail(self, msg: str) -> None:
        self.failures.append(msg)
        print(f"  [FAIL] {msg}", file=sys.stderr)

    def require_contains(self, rel_path: str, needles: list[str], label: str) -> None:
        p = self.root / rel_path
        if not p.is_file():
            self.fail(f"{label}: 文件不存在 -> {rel_path}")
            return
        text = p.read_text(encoding="utf-8", errors="replace")
        missing = [n for n in needles if n not in text]
        if missing:
            self.fail(f"{label}: {rel_path} 缺少关键符号 {missing}")
        else:
            self.ok(f"{label} ({rel_path})")

    def check_app_names(self) -> None:
        # iOS Info.plist
        plist_path = self.root / "iOSApp/Info.plist"
        if not plist_path.is_file():
            self.fail("iOS Info.plist 不存在")
        else:
            try:
                data = plistlib.loads(plist_path.read_bytes())
                name = data.get("CFBundleDisplayName")
                if name == EXPECTED_APP_NAME:
                    self.ok(f"iOS CFBundleDisplayName == '{EXPECTED_APP_NAME}'")
                else:
                    self.fail(f"iOS CFBundleDisplayName 期望 '{EXPECTED_APP_NAME}'，实际为 '{name}'")
            except Exception as exc:
                self.fail(f"解析 iOS Info.plist 失败: {exc}")

        # Android strings.xml
        strings_path = self.root / "AndroidApp/app/src/main/res/values/strings.xml"
        if not strings_path.is_file():
            self.fail("Android strings.xml 不存在")
        else:
            try:
                tree = ET.parse(strings_path)
                found = None
                for elem in tree.getroot().findall("string"):
                    if elem.attrib.get("name") == "app_name":
                        found = elem.text
                        break
                if found == EXPECTED_APP_NAME:
                    self.ok(f"Android app_name == '{EXPECTED_APP_NAME}'")
                else:
                    self.fail(f"Android app_name 期望 '{EXPECTED_APP_NAME}'，实际为 '{found}'")
            except Exception as exc:
                self.fail(f"解析 Android strings.xml 失败: {exc}")

    def check_ble_offline_key_hooks(self) -> None:
        # 1. connectedPeripheralName in BLETransport + NinebotBLETelemetryClient
        self.require_contains(
            "Sources/NinebotDashCore/BLE/NinebotBLETransport.swift",
            ["connectedPeripheralName"],
            "iOS BLETransport connectedPeripheralName",
        )
        self.require_contains(
            "Sources/NinebotDashCore/BLE/NinebotBLETelemetryClient.swift",
            ["transport.connectedPeripheralName"],
            "iOS NinebotBLETelemetryClient 优先真实蓝牙名",
        )
        self.require_contains(
            "AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/ble/AndroidBleTransport.kt",
            ["connectedPeripheralName"],
            "Android BLETransport connectedPeripheralName",
        )
        self.require_contains(
            "AndroidApp/core/src/main/kotlin/com/zyfzsi/ninebotdash/core/ble/NinebotBLETelemetryClient.kt",
            ["transport.connectedPeripheralName"],
            "Android NinebotBLETelemetryClient 优先真实蓝牙名",
        )

        # 2 & 3. wasStructuredPayload & preferShortFrame (V2 direct auth for raw 32/64 hex)
        self.require_contains(
            "Sources/NinebotDashCore/BLE/NinebotBLEConfig.swift",
            ["wasStructuredPayload", "preferShortFrame"],
            "iOS NinebotBLEConfig 离线密钥短帧策略",
        )
        self.require_contains(
            "AndroidApp/core/src/main/kotlin/com/zyfzsi/ninebotdash/core/ble/NinebotBLEConfig.kt",
            ["wasStructuredPayload", "preferShortFrame"],
            "Android NinebotBLEConfig 离线密钥短帧策略",
        )
        self.require_contains(
            "AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/ui/BleSettingsSheet.kt",
            ["preferShortFrame = parsed.wasStructuredPayload"],
            "Android BleSettingsSheet 离线密钥保存挂钩",
        )

    def check_renderer_hooks(self) -> None:
        self.require_contains(
            "Sources/NinebotDashCore/DashboardRenderer.swift",
            ["LightAppearanceDashCanvasProxy", "customOverlayHub", "drawPostFrame"],
            "iOS DashboardRenderer 白底代理与 CustomOverlayHub 挂钩",
        )
        self.require_contains(
            "AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/renderer/AndroidDashboardRenderer.kt",
            ["LightAppearanceDashCanvasProxy", "customOverlayHub", "drawPostFrame"],
            "Android AndroidDashboardRenderer 白底代理与 CustomOverlayHub 挂钩",
        )

    def check_upstream_themes_untouched_and_synced(self) -> None:
        # Check upstream/main diff on Sources/NinebotDashCore/Themes if upstream/main exists
        verify_ref = subprocess.run(
            ["git", "-C", str(self.root), "rev-parse", "--verify", "refs/remotes/upstream/main"],
            capture_output=True,
            text=True,
            check=False,
        )
        if verify_ref.returncode == 0:
            merge_base = subprocess.run(
                ["git", "-C", str(self.root), "merge-base", "HEAD", "refs/remotes/upstream/main"],
                capture_output=True,
                text=True,
                check=False,
            )
            if merge_base.returncode != 0 or not merge_base.stdout.strip():
                err_detail = (merge_base.stderr or merge_base.stdout or "").strip() or f"exit={merge_base.returncode}"
                self.fail(
                    f"无法计算 HEAD 与 refs/remotes/upstream/main 的共同祖先（可能是浅克隆 fetch-depth=1），"
                    f"拒绝跳过上游 Themes/ 保护检查: {err_detail}"
                )
            else:
                base_sha = merge_base.stdout.strip()
                diff = subprocess.run(
                    [
                        "git",
                        "-C",
                        str(self.root),
                        "diff",
                        "--name-only",
                        base_sha,
                        "HEAD",
                        "--",
                        "Sources/NinebotDashCore/Themes/",
                    ],
                    capture_output=True,
                    text=True,
                    check=False,
                )
                if diff.returncode != 0:
                    err_detail = (diff.stderr or diff.stdout or "").strip() or f"exit={diff.returncode}"
                    self.fail(
                        f"git diff 检查上游 Themes/ 异常失败（禁止把异常空输出当成 0 改动）: {err_detail}"
                    )
                else:
                    changed = [ln.strip() for ln in diff.stdout.splitlines() if ln.strip()]
                    if changed:
                        self.fail(f"上游 Themes/ 被修改（违反零冲突红线）: {changed[:10]}")
                    else:
                        self.ok("上游 Sources/NinebotDashCore/Themes/ 相对共同祖先 0 改动")
        else:
            if self.require_upstream_ref:
                self.fail("缺少 refs/remotes/upstream/main，且已启用 --require-upstream-ref，拒绝跳过上游 Themes/ 对比")
            else:
                self.ok("未检测到 refs/remotes/upstream/main，跳过上游 Themes/ diff 对比")

        if self.skip_sync_checks:
            self.ok("已按参数跳过 sync_themes.py / sync_whats_new.py 检查")
            return

        for script in ("Tools/sync_themes.py", "Tools/sync_whats_new.py"):
            proc = subprocess.run(
                [sys.executable, str(self.root / script), "--check"],
                cwd=str(self.root),
                capture_output=True,
                text=True,
                check=False,
            )
            if proc.returncode == 0:
                self.ok(f"{script} --check 通过")
            else:
                detail = (proc.stderr or proc.stdout or "").strip().splitlines()[-3:]
                self.fail(f"{script} --check 失败: {' | '.join(detail)}")

    def check_preinstalled_ndthemes(self) -> None:
        ios_dir = self.root / "Sources/NinebotDashCore/Resources/CustomThemes"
        android_dir = self.root / "AndroidApp/app/src/main/assets/custom_themes"
        for fname in PREINSTALLED_THEMES:
            ios_file = ios_dir / fname
            android_file = android_dir / fname
            if not ios_file.is_file():
                self.fail(f"iOS 预装主题缺失: {ios_file.relative_to(self.root)}")
                continue
            if not android_file.is_file():
                self.fail(f"Android 预装主题缺失: {android_file.relative_to(self.root)}")
                continue
            if ios_file.read_bytes() != android_file.read_bytes():
                self.fail(f"双端预装主题包字节不一致: {fname}")
                continue
            proc = subprocess.run(
                [sys.executable, str(self.root / "Tools/theme_pkg.py"), "validate", str(ios_file)],
                cwd=str(self.root),
                capture_output=True,
                text=True,
                check=False,
            )
            if proc.returncode == 0:
                self.ok(f"预装 .ndtheme 校验通过且双端一致: {fname}")
            else:
                self.fail(f"预装 .ndtheme 校验失败 ({fname}): {(proc.stderr or proc.stdout).strip()}")

    def check_stage1_stage2_custom_invariants(self) -> None:
        # Stage 1: Independent telemetry scheduler & CustomRideSessionHub hooks
        self.require_contains(
            "Sources/NinebotDashCore/Custom/LiveTelemetryScheduler.swift",
            ["class LiveTelemetryScheduler"],
            "iOS LiveTelemetryScheduler 核心调度器",
        )
        self.require_contains(
            "iOSApp/DashboardController.swift",
            ["LiveTelemetryScheduler"],
            "iOS DashboardController 遥测调度挂钩",
        )
        self.require_contains(
            "AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/custom/LiveTelemetryScheduler.kt",
            ["class LiveTelemetryScheduler"],
            "Android LiveTelemetryScheduler 核心调度器",
        )
        self.require_contains(
            "AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/service/DashboardRuntime.kt",
            ["LiveTelemetryScheduler"],
            "Android DashboardRuntime 遥测调度挂钩",
        )
        self.require_contains(
            "Sources/NinebotDashCore/Custom/CustomRideSessionHub.swift",
            ["class CustomRideSessionHub"],
            "iOS CustomRideSessionHub 会话中枢",
        )
        self.require_contains(
            "AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/custom/CustomRideSessionHub.kt",
            ["class CustomRideSessionHub"],
            "Android CustomRideSessionHub 会话中枢",
        )

        # Stage 2: Trip persistence transaction, Tombstone deletion, reset gateway & FGS flush
        self.require_contains(
            "Sources/NinebotDashCore/Custom/TripDraftCoordinator.swift",
            ["class TripDraftCoordinator", "deleteFormalTripSync", "deleteFormalTripAsync"],
            "iOS TripDraftCoordinator 原子草稿与删除事务",
        )
        self.require_contains(
            "AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/custom/TripDraftCoordinator.kt",
            [
                "class TripDraftCoordinator",
                "class UnifiedTripResetGateway",
                "deleteFormalTripSync",
                "deleteFormalTripAsync",
            ],
            "Android TripDraftCoordinator 与 UnifiedTripResetGateway",
        )
        self.require_contains(
            "Sources/NinebotDashCore/Custom/TripRecorderStore.swift",
            ["class TripRecorderStore", "findValidFormalTrip", "quarantineItem"],
            "iOS TripRecorderStore 持久化与隔离校验",
        )
        self.require_contains(
            "AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/custom/TripRecorderStore.kt",
            ["class TripRecorderStore", "findValidFormalTrip", "probeFileExistence", "quarantineItem"],
            "Android TripRecorderStore 持久化、三态探测与隔离校验",
        )
        self.require_contains(
            "AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/service/DashboardForegroundService.kt",
            ["onTaskRemoved", "flushActiveTripDraftForLifecycleExit"],
            "Android DashboardForegroundService 生命周期刷盘挂钩",
        )

    def check_custom_version_invariants(self) -> None:
        cfg_path = self.root / "Custom/release_version.json"
        if not cfg_path.is_file():
            self.fail("独立定制版本配置缺失: Custom/release_version.json")
            return
        custom_ver_script = self.root / "Tools/custom_version.py"
        if not custom_ver_script.is_file():
            custom_ver_script = ROOT / "Tools/custom_version.py"
        proc = subprocess.run(
            [
                sys.executable,
                str(custom_ver_script),
                "--repo-root",
                str(self.root),
                "show",
                "--verify-source",
                "--json",
            ],
            cwd=str(self.root),
            capture_output=True,
            text=True,
            check=False,
        )
        upstream_build: int | None = None
        if proc.returncode == 0:
            try:
                ver_payload = json.loads(proc.stdout)
                raw_build = ver_payload.get("upstream_build")
                if isinstance(raw_build, int) and not isinstance(raw_build, bool) and raw_build > 0:
                    upstream_build = raw_build
                    self.ok("Custom/release_version.json 方案 A 版本配置与双端上游基线一致")
                else:
                    self.fail(f"custom_version.py 输出缺少有效正整数 upstream_build: {raw_build!r}")
            except Exception as exc:
                self.fail(f"解析 custom_version.py JSON 输出失败: {exc}")
        else:
            detail = (proc.stderr or proc.stdout or "").strip()
            self.fail(f"Custom/release_version.json 校验失败: {detail}")

        self.require_contains(
            "iOSApp/CustomUI/CustomRootView.swift",
            ["CustomReleaseTag", "customAboutVersionLabel"],
            "iOS 关于页定制版本展示挂钩",
        )
        self.require_contains(
            "AndroidApp/app/src/main/java/com/zyfzsi/ninebotdash/ui/custom/CustomRootScreen.kt",
            ["custom_release_meta.json", "CUSTOM_RELEASE_TAG", "aboutVersionLabel"],
            "Android 关于页定制版本展示挂钩",
        )
        self.require_contains(
            "AndroidApp/app/build.gradle.kts",
            [
                "androidComponents",
                "onVariants",
                "output.versionCode",
                "customVersionCode",
                "customReleaseTag",
                "CUSTOM_RELEASE_TAG",
                "custom_release_meta.json",
            ],
            "Android build.gradle.kts 底部 androidComponents 定制版本构建注入钩子",
        )

        gradle_path = self.root / "AndroidApp/app/build.gradle.kts"
        if not gradle_path.is_file():
            self.fail("Android build.gradle.kts 不存在，无法校验 defaultConfig 零冲突隔离")
            return
        gradle_text = gradle_path.read_text(encoding="utf-8")
        default_cfg_body = extract_brace_block(gradle_text, "defaultConfig")
        if default_cfg_body is None:
            self.fail("Android build.gradle.kts 缺少可解析的 defaultConfig { ... } 块")
            return

        polluted_tokens = [tok for tok in FORBIDDEN_DEFAULT_CONFIG_TOKENS if tok in default_cfg_body]
        if polluted_tokens:
            self.fail(
                f"Android build.gradle.kts defaultConfig 存在禁止的定制注入符号（违反零冲突隔离）: {polluted_tokens}"
            )
            return

        vc_lines = [
            ln
            for ln in default_cfg_body.splitlines()
            if re.search(r"\bversionCode\b", ln) and not ln.lstrip().startswith("//")
        ]
        if len(vc_lines) != 1:
            self.fail(
                f"Android build.gradle.kts defaultConfig 应有且仅有 1 行 versionCode 定义，实际匹配 {len(vc_lines)} 行"
            )
            return

        vc_match = re.match(r"^\s*versionCode\s*=\s*([1-9]\d*)\s*$", vc_lines[0])
        if not vc_match:
            self.fail(
                f"Android build.gradle.kts defaultConfig.versionCode 必须是纯正整数字面量，实际为: {vc_lines[0].strip()!r}"
            )
            return

        default_version_code = int(vc_match.group(1))
        plist_path = self.root / "iOSApp/Info.plist"
        ios_build: int | None = None
        if plist_path.is_file():
            try:
                plist_data = plistlib.loads(plist_path.read_bytes())
                raw_ios_build = str(plist_data.get("CFBundleVersion") or "").strip()
                if raw_ios_build.isdigit() and int(raw_ios_build) > 0:
                    ios_build = int(raw_ios_build)
            except Exception as exc:
                self.fail(f"解析 iOS Info.plist CFBundleVersion 失败: {exc}")
                return

        if upstream_build is None:
            self.fail(
                f"Android build.gradle.kts defaultConfig.versionCode={default_version_code} 无法与动态上游基线核验（upstream_build 缺失）"
            )
        elif default_version_code != upstream_build:
            self.fail(
                f"Android build.gradle.kts defaultConfig.versionCode ({default_version_code}) != 当前上游基线 upstream_build ({upstream_build})"
            )
        elif ios_build is not None and ios_build != upstream_build:
            self.fail(
                f"iOS Info.plist CFBundleVersion ({ios_build}) != 当前上游基线 upstream_build ({upstream_build})"
            )
        else:
            self.ok(
                f"Android build.gradle.kts defaultConfig 保持纯上游整数字面量 versionCode = {default_version_code} 且与上游基线一致（零冲突隔离）"
            )

    def _extract_numeric_const(self, text: str, pattern: str) -> float | None:
        m = re.search(pattern, text)
        if not m:
            return None
        raw = m.group(1).replace("_", "").rstrip("LlFf")
        try:
            return float(raw)
        except ValueError:
            return None

    def check_batch1_to_4_cross_platform_invariants(self) -> None:
        # 1. FirstConnectRecoveryPolicy parity (Batch 1)
        fc_ios = self.root / "Sources/NinebotDashCore/Custom/FirstConnectRecoveryPolicy.swift"
        fc_and = self.root / "AndroidApp/core/src/main/kotlin/com/zyfzsi/ninebotdash/core/custom/FirstConnectRecoveryPolicy.kt"
        if not fc_ios.is_file() or not fc_and.is_file():
            self.fail("Batch 1 FirstConnectRecoveryPolicy 双端文件缺失")
        else:
            ios_txt = fc_ios.read_text(encoding="utf-8")
            and_txt = fc_and.read_text(encoding="utf-8")
            pairs = [
                ("ninebotGattSetupTimeoutSec", r"ninebotGattSetupTimeoutSec\s*:\s*\w+\s*=\s*([0-9_.]+)", r"NINEBOT_GATT_SETUP_TIMEOUT_MS\s*:\s*Long\s*=\s*([0-9_]+L?)", 1000.0),
                ("wifiFirstHeartbeatInitialWaitSec", r"wifiFirstHeartbeatInitialWaitSec\s*:\s*\w+\s*=\s*([0-9_.]+)", r"WIFI_FIRST_HEARTBEAT_INITIAL_WAIT_SEC\s*:\s*Double\s*=\s*([0-9_.]+)", 1.0),
            ]
            fc_ok = True
            for name, p_ios, p_and, scale in pairs:
                v_ios = self._extract_numeric_const(ios_txt, p_ios)
                v_and = self._extract_numeric_const(and_txt, p_and)
                if v_ios is None or v_and is None or abs(v_ios * scale - v_and) > 1e-6:
                    self.fail(f"FirstConnectRecoveryPolicy 常量 {name} 双端不一致 (iOS={v_ios}, Android={v_and})")
                    fc_ok = False
            if "2.0, 6.0, 15.0, 30.0" not in ios_txt or "2.0, 6.0, 15.0, 30.0" not in and_txt:
                self.fail("FirstConnectRecoveryPolicy 冷却阶梯 [2.0, 6.0, 15.0, 30.0] 双端不一致")
                fc_ok = False
            if fc_ok:
                self.ok("Batch 1 双端 FirstConnectRecoveryPolicy 存在且核心常量一致")

        # 2. ReconnectBackoffPolicy parity (Batch 2)
        rb_ios = self.root / "Sources/NinebotDashCore/Custom/ReconnectBackoffPolicy.swift"
        rb_and = self.root / "AndroidApp/core/src/main/kotlin/com/zyfzsi/ninebotdash/core/custom/ReconnectBackoffPolicy.kt"
        if not rb_ios.is_file() or not rb_and.is_file():
            self.fail("Batch 2 ReconnectBackoffPolicy 双端文件缺失")
        else:
            ios_txt = rb_ios.read_text(encoding="utf-8")
            and_txt = rb_and.read_text(encoding="utf-8")
            pairs = [
                ("shortWindow", r"shortWindowSec\s*:\s*\w+\s*=\s*([0-9_.]+)", r"SHORT_WINDOW_MS\s*:\s*Long\s*=\s*([0-9_]+L?)", 1000.0),
                ("mediumWindow", r"mediumWindowSec\s*:\s*\w+\s*=\s*([0-9_.]+)", r"MEDIUM_WINDOW_MS\s*:\s*Long\s*=\s*([0-9_]+L?)", 1000.0),
                ("longForegroundDelay", r"longForegroundDelaySec\s*:\s*\w+\s*=\s*([0-9_.]+)", r"LONG_FOREGROUND_DELAY_MS\s*:\s*Long\s*=\s*([0-9_]+L?)", 1000.0),
                ("longBackgroundDelay", r"longBackgroundDelaySec\s*:\s*\w+\s*=\s*([0-9_.]+)", r"LONG_BACKGROUND_DELAY_MS\s*:\s*Long\s*=\s*([0-9_]+L?)", 1000.0),
                ("fallbackScanWindow", r"fallbackScanWindowSec\s*:\s*\w+\s*=\s*([0-9_.]+)", r"FALLBACK_SCAN_WINDOW_MS\s*:\s*Long\s*=\s*([0-9_]+L?)", 1000.0),
                ("connectedReprobeFast", r"connectedReprobeFastIntervalSec\s*:\s*\w+\s*=\s*([0-9_.]+)", r"CONNECTED_REPROBE_FAST_INTERVAL_MS\s*:\s*Long\s*=\s*([0-9_]+L?)", 1000.0),
                ("connectedReprobeSlow", r"connectedReprobeSlowIntervalSec\s*:\s*\w+\s*=\s*([0-9_.]+)", r"CONNECTED_REPROBE_SLOW_INTERVAL_MS\s*:\s*Long\s*=\s*([0-9_]+L?)", 1000.0),
                ("connectedReprobeSlowdownAfter", r"connectedReprobeSlowdownAfterSec\s*:\s*\w+\s*=\s*([0-9_.]+)", r"CONNECTED_REPROBE_SLOWDOWN_AFTER_MS\s*:\s*Long\s*=\s*([0-9_]+L?)", 1000.0),
                ("wakeLockReleaseNoHeartbeat", r"wakeLockReleaseNoHeartbeatSec\s*:\s*\w+\s*=\s*([0-9_.]+)", r"WAKE_LOCK_RELEASE_NO_HEARTBEAT_MS\s*:\s*Long\s*=\s*([0-9_]+L?)", 1000.0),
            ]
            rb_ok = True
            for name, p_ios, p_and, scale in pairs:
                v_ios = self._extract_numeric_const(ios_txt, p_ios)
                v_and = self._extract_numeric_const(and_txt, p_and)
                if v_ios is None or v_and is None or abs(v_ios * scale - v_and) > 1e-6:
                    self.fail(f"ReconnectBackoffPolicy 常量 {name} 双端不一致 (iOS={v_ios}, Android={v_and})")
                    rb_ok = False
            if rb_ok:
                self.ok("Batch 2 双端 ReconnectBackoffPolicy 存在且核心常量一致")

        # 3. EnergyCredibilityPolicy parity (Batch 3)
        ec_ios = self.root / "Sources/NinebotDashCore/Custom/EnergyCredibilityPolicy.swift"
        ec_and = self.root / "AndroidApp/core/src/main/kotlin/com/zyfzsi/ninebotdash/core/custom/EnergyCredibilityPolicy.kt"
        if not ec_ios.is_file() or not ec_and.is_file():
            self.fail("Batch 3 EnergyCredibilityPolicy 双端文件缺失")
        else:
            ios_txt = ec_ios.read_text(encoding="utf-8")
            and_txt = ec_and.read_text(encoding="utf-8")
            pairs = [
                ("yanyangFastPackIntervalSec", r"yanyangFastPackIntervalSec\s*:\s*\w+\s*=\s*([0-9_.]+)", r"YANYANG_FAST_PACK_INTERVAL_SEC\s*:\s*Double\s*=\s*([0-9_.]+)"),
                ("yanyangIdlePackIntervalSec", r"yanyangIdlePackIntervalSec\s*:\s*\w+\s*=\s*([0-9_.]+)", r"YANYANG_IDLE_PACK_INTERVAL_SEC\s*:\s*Double\s*=\s*([0-9_.]+)"),
                ("yanyangFallbackPackIntervalSec", r"yanyangFallbackPackIntervalSec\s*:\s*\w+\s*=\s*([0-9_.]+)", r"YANYANG_FALLBACK_PACK_INTERVAL_SEC\s*:\s*Double\s*=\s*([0-9_.]+)"),
                ("yanyangConsecutiveTimeoutFallbackThreshold", r"yanyangConsecutiveTimeoutFallbackThreshold\s*:\s*Int\s*=\s*([0-9_]+)", r"YANYANG_CONSECUTIVE_TIMEOUT_FALLBACK_THRESHOLD\s*:\s*Int\s*=\s*([0-9_]+)"),
                ("yanyangRecoverySuccessThreshold", r"yanyangRecoverySuccessThreshold\s*:\s*Int\s*=\s*([0-9_]+)", r"YANYANG_RECOVERY_SUCCESS_THRESHOLD\s*:\s*Int\s*=\s*([0-9_]+)"),
                ("yanyangSocTempCapIntervalSec", r"yanyangSocTempCapIntervalSec\s*:\s*\w+\s*=\s*([0-9_.]+)", r"YANYANG_SOC_TEMP_CAP_INTERVAL_SEC\s*:\s*Double\s*=\s*([0-9_.]+)"),
                ("yanyangSlowMetaIntervalSec", r"yanyangSlowMetaIntervalSec\s*:\s*\w+\s*=\s*([0-9_.]+)", r"YANYANG_SLOW_META_INTERVAL_SEC\s*:\s*Double\s*=\s*([0-9_.]+)"),
                ("maxPowerSampleAgeSec", r"maxPowerSampleAgeSec\s*:\s*\w+\s*=\s*([0-9_.]+)", r"MAX_POWER_SAMPLE_AGE_SEC\s*:\s*Double\s*=\s*([0-9_.]+)"),
                ("maxIntegrationDtSec", r"maxIntegrationDtSec\s*:\s*\w+\s*=\s*([0-9_.]+)", r"MAX_INTEGRATION_DT_SEC\s*:\s*Double\s*=\s*([0-9_.]+)"),
            ]
            ec_ok = True
            for name, p_ios, p_and in pairs:
                v_ios = self._extract_numeric_const(ios_txt, p_ios)
                v_and = self._extract_numeric_const(and_txt, p_and)
                if v_ios is None or v_and is None or abs(v_ios - v_and) > 1e-6:
                    self.fail(f"EnergyCredibilityPolicy 常量 {name} 双端不一致 (iOS={v_ios}, Android={v_and})")
                    ec_ok = False
            if ec_ok:
                self.ok("Batch 3 双端 EnergyCredibilityPolicy 存在且核心常量一致")

        # 4. Golden test vectors & baseline docs (Batch 4)
        vector_files = (
            "Custom/test_vectors/first_connect_recovery_vectors.json",
            "Custom/test_vectors/reconnect_backoff_vectors.json",
            "Custom/test_vectors/energy_credibility_vectors.json",
        )
        for rel in vector_files:
            vf = self.root / rel
            if not vf.is_file():
                self.fail(f"Batch 4 黄金测试向量缺失: {rel}")
                continue
            try:
                payload = json.loads(vf.read_text(encoding="utf-8"))
                if not isinstance(payload, dict) or not payload.get("constants"):
                    self.fail(f"Batch 4 黄金测试向量结构无效或为空: {rel}")
                else:
                    self.ok(f"Batch 4 黄金测试向量校验通过: {rel}")
            except Exception as exc:
                self.fail(f"Batch 4 黄金测试向量 JSON 解析失败 ({rel}): {exc}")

        for doc_rel in (
            "Custom/FEATURE_PARITY_MATRIX.md",
            "Custom/REAL_DEVICE_REGRESSION_CHECKLIST.md",
            "Tests/NinebotDashCoreTests/CrossPlatformGoldenVectorsTests.swift",
            "AndroidApp/core/src/test/kotlin/com/zyfzsi/ninebotdash/core/custom/CrossPlatformGoldenVectorsTest.kt",
        ):
            dp = self.root / doc_rel
            if not dp.is_file() or dp.stat().st_size == 0:
                self.fail(f"Batch 4 基线文档或黄金向量测试缺失/为空: {doc_rel}")
            else:
                self.ok(f"Batch 4 基线交付物就绪: {doc_rel}")

    def check_release_hygiene_invariants(self) -> None:
        # 1. .gitignore must block internal handoff / lock files from being accidentally committed
        gitignore_path = self.root / ".gitignore"
        if not gitignore_path.is_file():
            self.fail(".gitignore 不存在，无法校验临时文件隔离规则")
        else:
            gi_lines = {ln.strip() for ln in gitignore_path.read_text(encoding="utf-8").splitlines()}
            required_ignores = (".handoff.md", "Custom/.release_version.json.lock")
            missing_ignores = [item for item in required_ignores if item not in gi_lines]
            if missing_ignores:
                self.fail(f".gitignore 缺少发版卫生隔离规则: {missing_ignores}")
            else:
                self.ok(".gitignore 已屏蔽内部交接文档与版本锁文件")

        # 2. Release notes validator must exist and be wired into ci_publish_release.py
        self.require_contains(
            "Tools/verify_release_notes.py",
            ["def validate_release_notes_text", "def validate_release_notes_file"],
            "Release Notes 自动化门禁脚本",
        )
        self.require_contains(
            "Tools/ci_publish_release.py",
            ["validate_release_notes_file", "--notes-file"],
            "ci_publish_release.py Release Notes 强校验与 --notes-file 挂钩",
        )

        # 3. Forbid inline `gh release ... --notes "..."` in release scripts (prevents shell backtick eating)
        inline_notes_re = re.compile(r"gh\s+release\s+(?:create|edit)\b[^\n]*\s--notes\s")
        for script_rel in ("Tools/ci_publish_release.py", "Tools/auto_release.sh"):
            sp = self.root / script_rel
            if not sp.is_file():
                continue
            txt = sp.read_text(encoding="utf-8", errors="replace")
            if inline_notes_re.search(txt):
                self.fail(f"{script_rel} 存在危险的内联 `--notes` 传参（必须改用 `--notes-file` 防止反引号吞字）")
            else:
                self.ok(f"{script_rel} 未使用内联 `--notes` 传参")

    def run_all(self) -> int:
        print(f"=== NinebotDash9hao Fork 不变量验收 ({self.root}) ===")
        self.check_app_names()
        self.check_ble_offline_key_hooks()
        self.check_renderer_hooks()
        self.check_upstream_themes_untouched_and_synced()
        self.check_preinstalled_ndthemes()
        self.check_stage1_stage2_custom_invariants()
        self.check_custom_version_invariants()
        self.check_batch1_to_4_cross_platform_invariants()
        self.check_release_hygiene_invariants()
        print(f"=== 结果: {len(self.passes)} 项通过, {len(self.failures)} 项失败 ===")
        return 0 if not self.failures else 1


def main() -> int:
    parser = argparse.ArgumentParser(description="Verify NinebotDash9hao fork invariants")
    parser.add_argument(
        "--skip-sync-checks",
        action="store_true",
        help="Skip sync_themes.py --check and sync_whats_new.py --check",
    )
    parser.add_argument(
        "--require-upstream-ref",
        action="store_true",
        help="Fail instead of skipping when refs/remotes/upstream/main is missing",
    )
    args = parser.parse_args()
    return InvariantChecker(
        skip_sync_checks=args.skip_sync_checks,
        require_upstream_ref=args.require_upstream_ref,
    ).run_all()


if __name__ == "__main__":
    raise SystemExit(main())
