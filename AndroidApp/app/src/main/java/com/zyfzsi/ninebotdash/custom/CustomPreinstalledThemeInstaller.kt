// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import android.content.Context
import android.content.SharedPreferences
import com.zyfzsi.ninebotdash.core.custom.CustomDiagLevel
import com.zyfzsi.ninebotdash.core.custom.CustomDiagModule
import com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore
import com.zyfzsi.ninebotdash.core.hottheme.HotThemeSourceKind
import com.zyfzsi.ninebotdash.renderer.hottheme.AndroidHotThemeStore

/**
 * 私有 FluxVM 热加载主题静默预装器（Android 侧，零冲突架构）：
 * - 从 `assets/custom_themes/` 读取 `.ndtheme` 并静默安装到 [AndroidHotThemeStore]
 * - 不修改上游内置主题与 `ThemeRegistryClient`
 * - 尊重用户手动卸载：同一 `seedVersion` 已播种过的版本被卸载后不再强行重装，仅版本升级时重新播种
 */
object CustomPreinstalledThemeInstaller {
    data class BundledThemeSpec(
        val assetPath: String,
        val installId: String,
        val themeId: String,
        val version: String
    )

    data class InstallReport(
        val installedIds: List<String>,
        val skippedIds: List<String>,
        val failedErrors: Map<String, String>
    ) {
        val didChange: Boolean get() = installedIds.isNotEmpty()
    }

    const val OWNER_SLUG = "ninebotdash9hao"
    const val SEED_VERSION_KEY = "custom.preinstalledThemes.seedVersion"
    const val CURRENT_SEED_VERSION = "2026.12.11-v1"

    val defaultSpecs: List<BundledThemeSpec> = listOf(
        BundledThemeSpec(
            assetPath = "custom_themes/classic_twin_dial-v1.0.0.ndtheme",
            installId = "hot.ninebotdash9hao.classic_twin_dial",
            themeId = "classic_twin_dial",
            version = "1.0.0"
        ),
        BundledThemeSpec(
            assetPath = "custom_themes/scuderia_yellow-v1.0.0.ndtheme",
            installId = "hot.ninebotdash9hao.scuderia_yellow",
            themeId = "scuderia_yellow",
            version = "1.0.0"
        )
    )

    fun installBundledIfNeeded(
        context: Context,
        store: AndroidHotThemeStore,
        prefs: SharedPreferences,
        specs: List<BundledThemeSpec> = defaultSpecs,
        seedVersion: String = CURRENT_SEED_VERSION
    ): InstallReport {
        val packages = ArrayList<Pair<BundledThemeSpec, ByteArray>>()
        val missingErrors = LinkedHashMap<String, String>()
        val assets = context.applicationContext.assets
        for (spec in specs) {
            try {
                val bytes = assets.open(spec.assetPath).use { it.readBytes() }
                packages.add(spec to bytes)
            } catch (t: Throwable) {
                val errMsg = t.message ?: "无法读取资产 ${spec.assetPath}"
                missingErrors[spec.installId] = errMsg
                CustomDiagnosticLogStore.shared.log(
                    CustomDiagLevel.WARN,
                    CustomDiagModule.THEME_EXT,
                    "preinstalled_theme_install_failed",
                    kv = mapOf("installId" to spec.installId, "stage" to "asset_read", "error" to errMsg)
                )
            }
        }
        val res = installPackagesIfNeeded(
            store = store,
            packages = packages,
            getLastSeedVersion = { prefs.getString(SEED_VERSION_KEY, null) },
            setLastSeedVersion = { ver -> prefs.edit().putString(SEED_VERSION_KEY, ver).apply() },
            seedVersion = seedVersion
        )
        return InstallReport(
            installedIds = res.installedIds,
            skippedIds = res.skippedIds,
            failedErrors = missingErrors + res.failedErrors
        )
    }

    fun installPackagesIfNeeded(
        store: AndroidHotThemeStore,
        packages: List<Pair<BundledThemeSpec, ByteArray>>,
        getLastSeedVersion: () -> String?,
        setLastSeedVersion: (String) -> Unit,
        seedVersion: String = CURRENT_SEED_VERSION
    ): InstallReport {
        val lastSeeded = getLastSeedVersion()
        val isSameSeedVersion = (lastSeeded == seedVersion)

        val installedIds = ArrayList<String>()
        val skippedIds = ArrayList<String>()
        val failedErrors = LinkedHashMap<String, String>()

        for ((spec, zipBytes) in packages) {
            val existing = store.installedTheme(spec.installId)
            if (existing != null && existing.manifest.version == spec.version) {
                skippedIds.add(spec.installId)
                continue
            }
            if (isSameSeedVersion && !store.isInstalled(spec.installId)) {
                skippedIds.add(spec.installId)
                continue
            }
            try {
                val installed = store.installFromZipData(
                    zipData = zipBytes,
                    sourceKind = HotThemeSourceKind.ZIP,
                    sourceUrl = "bundled://${spec.assetPath}",
                    ownerSlug = OWNER_SLUG,
                    overrideInstallId = spec.installId
                )
                installedIds.add(installed.installId)
                CustomDiagnosticLogStore.shared.log(
                    CustomDiagLevel.INFO,
                    CustomDiagModule.THEME_EXT,
                    "preinstalled_theme_installed",
                    kv = mapOf("installId" to installed.installId, "version" to spec.version)
                )
            } catch (t: Throwable) {
                val errMsg = t.message ?: t.javaClass.simpleName
                failedErrors[spec.installId] = errMsg
                CustomDiagnosticLogStore.shared.log(
                    CustomDiagLevel.WARN,
                    CustomDiagModule.THEME_EXT,
                    "preinstalled_theme_install_failed",
                    kv = mapOf("installId" to spec.installId, "stage" to "install", "error" to errMsg)
                )
            }
        }

        if (failedErrors.isEmpty() && packages.isNotEmpty()) {
            setLastSeedVersion(seedVersion)
        }

        return InstallReport(
            installedIds = installedIds,
            skippedIds = skippedIds,
            failedErrors = failedErrors
        )
    }
}
