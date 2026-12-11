import Foundation
import XCTest
@testable import NinebotDashCore

final class CustomStage3PreinstalledThemesTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ninebotdash-stage3-themes-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testBundledNdthemeInstallCompileAndRenderMultiScenario() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "custom.stage3.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HotThemeStore(baseDirectory: tempDir)
        let report = CustomPreinstalledThemeInstaller.installBundledIfNeeded(
            into: store,
            userDefaults: defaults
        )

        XCTAssertTrue(report.failedErrors.isEmpty, "预装不应失败: \(report.failedErrors)")
        XCTAssertEqual(report.installedIds.count, 2)
        XCTAssertTrue(store.isInstalled("hot.ninebotdash9hao.classic_twin_dial"))
        XCTAssertTrue(store.isInstalled("hot.ninebotdash9hao.scuderia_yellow"))

        // 多工况 FluxVM 实测渲染：扫表 / 巡航 / 红线 / 动能回收 / 导航开启
        let scenarios: [TelemetrySnapshot] = [
            TelemetrySnapshot(speedKmh: 0.0, tripDistanceKm: 0.0, vehiclePowerWatts: 0.0, vehicleBatteryPercent: 92, bleConnected: true),
            TelemetrySnapshot(speedKmh: 48.0, tripDistanceKm: 12.4, vehiclePowerWatts: 1800.0, vehicleBatteryPercent: 78, bleConnected: true),
            TelemetrySnapshot(speedKmh: 96.0, tripDistanceKm: 28.9, vehiclePowerWatts: 4800.0, vehicleBatteryPercent: 52, bleConnected: true),
            TelemetrySnapshot(speedKmh: 36.0, tripDistanceKm: 19.2, vehiclePowerWatts: -950.0, vehicleBatteryPercent: 65, bleConnected: true)
        ]

        for installId in report.installedIds {
            guard let instance = store.executable(for: installId) else {
                XCTFail("无法实例化热加载主题 \(installId): \(store.lastRuntimeError(for: installId) ?? "nil")")
                continue
            }
            let powerFX = PowerFXState()
            let reactiveFX = ReactiveThemeState()
            for (idx, snap) in scenarios.enumerated() {
                let err = FluxRuntime.renderTheme(
                    instance: instance,
                    installId: installId,
                    canvas: RecordingDashCanvas(),
                    powerFX: powerFX,
                    reactiveFX: reactiveFX,
                    snapshot: snap
                )
                XCTAssertNil(err, "主题 \(installId) 场景 #\(idx) 渲染报错: \(String(describing: err))")
            }
        }

        // 幂等性验证：二次调用全部跳过
        let second = CustomPreinstalledThemeInstaller.installBundledIfNeeded(
            into: store,
            userDefaults: defaults
        )
        XCTAssertTrue(second.installedIds.isEmpty)
        XCTAssertEqual(second.skippedIds.count, 2)
        XCTAssertTrue(second.failedErrors.isEmpty)

        // 用户手动卸载后，同 seedVersion 不应强制重装
        store.uninstall(installId: "hot.ninebotdash9hao.scuderia_yellow")
        XCTAssertFalse(store.isInstalled("hot.ninebotdash9hao.scuderia_yellow"))
        let afterUninstall = CustomPreinstalledThemeInstaller.installBundledIfNeeded(
            into: store,
            userDefaults: defaults
        )
        XCTAssertTrue(afterUninstall.installedIds.isEmpty)
        XCTAssertFalse(store.isInstalled("hot.ninebotdash9hao.scuderia_yellow"))

        // 当 seedVersion 升级时重新播种
        let afterUpgrade = CustomPreinstalledThemeInstaller.installBundledIfNeeded(
            into: store,
            userDefaults: defaults,
            seedVersion: "2026.12.12-v2"
        )
        XCTAssertEqual(afterUpgrade.installedIds, ["hot.ninebotdash9hao.scuderia_yellow"])
        XCTAssertTrue(store.isInstalled("hot.ninebotdash9hao.scuderia_yellow"))
    }
}
