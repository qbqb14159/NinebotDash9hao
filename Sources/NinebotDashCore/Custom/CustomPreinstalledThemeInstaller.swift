// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// 私有 FluxVM 热加载主题静默预装器（零冲突架构）：
/// - 将随包携带的 `.ndtheme` 主题静默安装进 `HotThemeStore`
/// - 不修改上游 `Themes/*` 与 `ThemeRegistryClient.swift`
/// - 若用户手动卸载同版本主题则不再强行重装，仅在预装包版本升级时重新播种
public enum CustomPreinstalledThemeInstaller {
    public struct BundledThemeSpec: Sendable, Equatable {
        public let resourceName: String
        public let installId: String
        public let themeId: String
        public let version: String

        public init(resourceName: String, installId: String, themeId: String, version: String) {
            self.resourceName = resourceName
            self.installId = installId
            self.themeId = themeId
            self.version = version
        }
    }

    public static let ownerSlug = "ninebotdash9hao"
    public static let seedVersionKey = "custom.preinstalledThemes.seedVersion"
    public static let currentSeedVersion = "2026.12.11-v1"

    public static let defaultSpecs: [BundledThemeSpec] = [
        BundledThemeSpec(
            resourceName: "classic_twin_dial-v1.0.0",
            installId: "hot.ninebotdash9hao.classic_twin_dial",
            themeId: "classic_twin_dial",
            version: "1.0.0"
        ),
        BundledThemeSpec(
            resourceName: "scuderia_yellow-v1.0.0",
            installId: "hot.ninebotdash9hao.scuderia_yellow",
            themeId: "scuderia_yellow",
            version: "1.0.0"
        )
    ]

    public struct InstallReport: Sendable, Equatable {
        public let installedIds: [String]
        public let skippedIds: [String]
        public let failedErrors: [String: String]

        public var didChange: Bool { !installedIds.isEmpty }
    }

    /// 从应用 Bundle / SwiftPM Bundle 自动查找 `.ndtheme` 并按版本静默预装。
    @discardableResult
    public static func installBundledIfNeeded(
        into store: HotThemeStore,
        userDefaults: UserDefaults = .standard,
        specs: [BundledThemeSpec] = defaultSpecs,
        seedVersion: String = currentSeedVersion,
        bundles: [Bundle]? = nil
    ) -> InstallReport {
        installBundledIfNeeded(
            into: store,
            userDefaults: userDefaults as CustomPreferenceStore,
            specs: specs,
            seedVersion: seedVersion,
            bundles: bundles
        )
    }

    @discardableResult
    static func installBundledIfNeeded(
        into store: HotThemeStore,
        userDefaults: CustomPreferenceStore,
        specs: [BundledThemeSpec] = defaultSpecs,
        seedVersion: String = currentSeedVersion,
        bundles: [Bundle]? = nil
    ) -> InstallReport {
        let searchBundles = bundles ?? defaultSearchBundles()
        var packages: [(BundledThemeSpec, Data)] = []
        var missingErrors: [String: String] = [:]

        for spec in specs {
            if let data = loadResourceData(resourceName: spec.resourceName, bundles: searchBundles) {
                packages.append((spec, data))
            } else {
                missingErrors[spec.installId] = "未在 Bundle 中找到 \(spec.resourceName).ndtheme"
            }
        }

        let result = installPackagesIfNeeded(
            into: store,
            packages: packages,
            userDefaults: userDefaults,
            seedVersion: seedVersion
        )
        var mergedErrors = missingErrors
        for (k, v) in result.failedErrors {
            mergedErrors[k] = v
        }
        return InstallReport(
            installedIds: result.installedIds,
            skippedIds: result.skippedIds,
            failedErrors: mergedErrors
        )
    }

    /// 直接对内存中的 `.ndtheme` 字节包执行版本化静默安装（便于单测与跨环境复用）。
    @discardableResult
    public static func installPackagesIfNeeded(
        into store: HotThemeStore,
        packages: [(BundledThemeSpec, Data)],
        userDefaults: UserDefaults = .standard,
        seedVersion: String = currentSeedVersion
    ) -> InstallReport {
        installPackagesIfNeeded(
            into: store,
            packages: packages,
            userDefaults: userDefaults as CustomPreferenceStore,
            seedVersion: seedVersion
        )
    }

    @discardableResult
    static func installPackagesIfNeeded(
        into store: HotThemeStore,
        packages: [(BundledThemeSpec, Data)],
        userDefaults: CustomPreferenceStore,
        seedVersion: String = currentSeedVersion
    ) -> InstallReport {
        let lastSeeded = userDefaults.string(forKey: seedVersionKey)
        let isSameSeedVersion = (lastSeeded == seedVersion)

        var installedIds: [String] = []
        var skippedIds: [String] = []
        var failedErrors: [String: String] = [:]

        for (spec, zipData) in packages {
            if let existing = store.installedTheme(for: spec.installId),
               existing.manifest.version == spec.version {
                skippedIds.append(spec.installId)
                continue
            }
            // 同版本已经播种过但当前不存在 → 说明用户主动卸载了，尊重用户选择不强行重装
            if isSameSeedVersion && !store.isInstalled(spec.installId) {
                skippedIds.append(spec.installId)
                continue
            }
            do {
                let installed = try store.installFromZipData(
                    zipData,
                    sourceKind: .zip,
                    sourceURL: "bundled://\(spec.resourceName).ndtheme",
                    ownerSlug: ownerSlug,
                    overrideInstallId: spec.installId
                )
                installedIds.append(installed.installId)
                CustomDiagnosticLogStore.shared.log(
                    level: .info,
                    module: .themeExt,
                    event: "preinstalled_theme_installed",
                    message: "Installed bundled theme \(spec.installId)",
                    kv: ["install_id": spec.installId, "resource": spec.resourceName]
                )
            } catch {
                failedErrors[spec.installId] = error.localizedDescription
                CustomDiagnosticLogStore.shared.log(
                    level: .error,
                    module: .themeExt,
                    event: "preinstalled_theme_install_failed",
                    message: "Failed to install bundled theme \(spec.installId): \(error.localizedDescription)",
                    kv: ["install_id": spec.installId, "error": error.localizedDescription]
                )
            }
        }

        if failedErrors.isEmpty && !packages.isEmpty {
            userDefaults.set(seedVersion, forKey: seedVersionKey)
        }

        return InstallReport(
            installedIds: installedIds,
            skippedIds: skippedIds,
            failedErrors: failedErrors
        )
    }

    public static func defaultSearchBundles() -> [Bundle] {
        var list: [Bundle] = [Bundle.main]
        #if SWIFT_PACKAGE
        list.append(Bundle.module)
        #endif
        return list
    }

    public static func loadResourceData(resourceName: String, bundles: [Bundle]) -> Data? {
        for bundle in bundles {
            if let url = bundle.url(forResource: resourceName, withExtension: "ndtheme", subdirectory: "Resources/CustomThemes"),
               let data = try? Data(contentsOf: url) {
                return data
            }
            if let url = bundle.url(forResource: resourceName, withExtension: "ndtheme", subdirectory: "CustomThemes"),
               let data = try? Data(contentsOf: url) {
                return data
            }
            if let url = bundle.url(forResource: resourceName, withExtension: "ndtheme"),
               let data = try? Data(contentsOf: url) {
                return data
            }
        }
        return nil
    }
}
