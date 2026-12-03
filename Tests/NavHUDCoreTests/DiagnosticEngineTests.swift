import Foundation
import XCTest
@testable import NavHUDCore

final class DiagnosticEngineTests: XCTestCase {
    func testSmartDoctorDetectsPortConflictSubnetMismatchAndAmap10009() {
        var snap = DiagnosticHealthSnapshot()
        snap.isCasting = true
        snap.portOccupiedWarning = true
        snap.localWiFiIP = "192.168.169.10"
        snap.targetIP = "192.168.1.1"
        snap.amapKeyConfigured = true
        snap.amapLastErrorCode = "10009"
        snap.amapLastErrorMessage = "USERKEY_PLAT_NOMATCH"
        snap.bmsCRCErrorCount = 8
        snap.locationAuthStatus = "已拒绝"
        snap.imuActive = false

        let findings = DiagnosticDoctor.evaluate(snapshot: snap)
        let ids = Set(findings.map(\.id))

        XCTAssertTrue(ids.contains("cast_port_busy"))
        XCTAssertTrue(ids.contains("cast_subnet_mismatch"))
        XCTAssertTrue(ids.contains("nav_amap_err_10009"))
        XCTAssertTrue(ids.contains("bms_crc_err"))
        XCTAssertTrue(ids.contains("gps_denied"))
        XCTAssertTrue(ids.contains("imu_inactive"))
        XCTAssertEqual(findings.first?.severity, .critical)

        let amapFinding = findings.first { $0.id == "nav_amap_err_10009" }
        XCTAssertTrue(amapFinding?.suggestedFix.contains("Web服务") == true)
    }

    func testSensitiveKeyMaskingPersistenceAndExportFiles() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("NinebotDiagTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let logFile = tmpDir.appendingPathComponent("session.jsonl")
        let secretKey = "0123456789abcdef0123456789abcdef"

        let store = DiagnosticStore(maxEntries: 50, persistenceURL: logFile)
        store.record(
            level: .error,
            category: .nav,
            code: "AMAP_10001",
            message: "请求失败 key=\(secretKey)",
            metadata: ["rawKey": secretKey]
        )
        store.record(
            level: .info,
            category: .bms,
            code: "BMS_OK",
            message: "彦阳保护板 YYBMS B 已连接"
        )

        // 1. 验证高德 32 位 Key 已被自动脱敏
        let entries = store.allEntries()
        XCTAssertEqual(entries.count, 2)
        XCTAssertFalse(entries[0].message.contains(secretKey))
        XCTAssertTrue(entries[0].message.contains("0123****cdef"))
        XCTAssertEqual(entries[0].metadata["rawKey"], "0123****cdef")

        // 2. 验证持久化落盘，新建实例重启后仍能找回历史现场
        let reopened = DiagnosticStore(maxEntries: 50, persistenceURL: logFile)
        XCTAssertEqual(reopened.allEntries().count, 2)
        XCTAssertEqual(reopened.filteredEntries(category: .bms).count, 1)
        XCTAssertEqual(reopened.filteredEntries(minLevel: .warn).count, 1)

        // 3. 验证 TXT 与 JSON 报告导出
        var snap = DiagnosticHealthSnapshot()
        snap.appVersion = "0.3.0"
        snap.buildNumber = "3"
        snap.bmsRecentHexFrames = ["FFE1 RX: 01 03 9E 00 4A (5B)"]

        let txtURL = try reopened.exportFullReportFile(snapshot: snap, directory: tmpDir)
        let txtContent = try String(contentsOf: txtURL, encoding: .utf8)
        XCTAssertTrue(txtContent.contains("自动体检结论"))
        XCTAssertTrue(txtContent.contains("YYBMS 最近原始报文 HEX"))
        XCTAssertFalse(txtContent.contains(secretKey))

        let jsonURL = try reopened.exportJSONBundleFile(snapshot: snap, directory: tmpDir)
        let jsonData = try Data(contentsOf: jsonURL)
        let jsonObj = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
        XCTAssertEqual(jsonObj?["appVersion"] as? String, "0.3.0")
        XCTAssertEqual((jsonObj?["entries"] as? [[String: Any]])?.count, 2)
    }

    func testV111FullSNMaskingAndYYBMSUnavailableFinding() {
        let line1 = DiagnosticDoctor.maskSensitiveText("正在连接九号蓝牙：2VDAF2535J0279")
        XCTAssertFalse(line1.contains("2VDAF2535J0279"))
        XCTAssertTrue(line1.contains("九号蓝牙：2VDA****0279"))

        let line2 = DiagnosticDoctor.maskSensitiveText("已发送 V2 0x5B 预通信握手帧（BLE名=2VDAF2535J0279）")
        XCTAssertFalse(line2.contains("2VDAF2535J0279"))
        XCTAssertTrue(line2.contains("BLE名=2VDA****0279"))

        let line3 = DiagnosticDoctor.maskSensitiveText("已绑定九号车辆蓝牙：2VDAF2535J0279 · SN=2VDAF2535J0279")
        XCTAssertFalse(line3.contains("2VDAF2535J0279"))
        XCTAssertTrue(line3.contains("车辆蓝牙：2VDA****0279"))
        XCTAssertTrue(line3.contains("SN=2VDA****0279"))

        var snap = DiagnosticHealthSnapshot()
        snap.bmsBoundName = "YY-NBCL-44A8"
        snap.bmsPhase = "协议异常"
        let findings = DiagnosticDoctor.evaluate(snapshot: snap)
        XCTAssertTrue(findings.contains(where: { $0.id == "bms_unavailable" }))
    }

    func testV112CompactJSONExportIncludesSnapshotRemasksLegacyLogsAndDetectsAnomalies() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("NinebotDiagV112-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        // 1. 模拟旧版本磁盘遗留的未脱敏明文 SN 日志，验证加载和导出时强制二次脱敏
        let logFile = tmpDir.appendingPathComponent("legacy.jsonl")
        let legacyEntry = DiagnosticEntry(
            timestamp: Date(timeIntervalSinceNow: -86400),
            level: .info,
            category: .cast,
            code: "NB_BLE",
            message: "正在连接九号蓝牙：2VDAF2535J0279",
            metadata: ["sn": "SN=2VDAF2535J0279"]
        )
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        var rawLine = try enc.encode(legacyEntry)
        rawLine.append(0x0A)
        try rawLine.write(to: logFile)

        let store = DiagnosticStore(maxEntries: 50, persistenceURL: logFile)
        XCTAssertFalse(store.allEntries().first?.message.contains("2VDAF2535J0279") ?? true)
        XCTAssertTrue(store.allEntries().first?.message.contains("2VDA****0279") ?? false)

        // 2. 记录一条本次会话日志并导出 JSON，验证默认聚焦当前会话且携带完整 snapshot
        store.record(level: .info, category: .bms, code: "BMS_TELEMETRY", message: "彦阳遥测采样：78.5V · +20.0A · +1570W")

        var snap = DiagnosticHealthSnapshot()
        snap.appVersion = "1.2.1"
        snap.buildNumber = "20"
        snap.currentThemeId = "cyberSport"
        snap.themeTitle = "运动霓虹 (CYBER SPORT)"
        snap.localWiFiIP = "192.168.1.3"
        snap.targetIP = "192.168.1.1"
        snap.targetFPS = 25
        snap.actualFPS = 24.8
        snap.framePipelineMs = 6.2
        snap.sentFrames = 420
        snap.encoderErrorCount = 1
        snap.bmsVoltageVolts = 78.5
        snap.bmsCurrentAmps = 20.0
        snap.bmsPowerWatts = 1570
        snap.bmsSocPercent = 82
        snap.renderAnomalyCount = 1
        snap.lastRenderAnomaly = "[cyberSport] nanW"

        let jsonURL = try store.exportJSONBundleFile(snapshot: snap, directory: tmpDir)
        let jsonStr = try String(contentsOf: jsonURL, encoding: .utf8)
        XCTAssertFalse(jsonStr.contains("2VDAF2535J0279"))

        let jsonObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(jsonStr.utf8)) as? [String: Any])
        XCTAssertEqual(jsonObj["exportedEntryCount"] as? Int, 1)
        XCTAssertEqual(jsonObj["totalStoredEntries"] as? Int, 2)
        let snapDict = try XCTUnwrap(jsonObj["snapshot"] as? [String: Any])
        XCTAssertEqual(snapDict["currentThemeId"] as? String, "cyberSport")
        XCTAssertEqual(snapDict["sentFrames"] as? Int, 420)
        XCTAssertEqual(snapDict["encoderErrorCount"] as? Int, 1)
        XCTAssertEqual(snapDict["localWiFiIP"] as? String, "192.168.1.3")
        XCTAssertGreaterThan(store.revision, 0)
        XCTAssertEqual(store.entryCount, 2)
        XCTAssertEqual(snapDict["bmsPowerWatts"] as? Int, 1570)
        XCTAssertEqual(snapDict["renderAnomalyCount"] as? Int, 1)
        XCTAssertEqual(snapDict["actualFPS"] as? Double ?? -1, 24.8, accuracy: 0.05)
        XCTAssertEqual(snapDict["framePipelineMs"] as? Double ?? -1, 6.2, accuracy: 0.05)

        // 3. 验证渲染异常与功率异常体检规则
        let findings1 = DiagnosticDoctor.evaluate(snapshot: snap)
        XCTAssertTrue(findings1.contains(where: { $0.id == "hud_render_anomaly" }))
        XCTAssertFalse(findings1.contains(where: { $0.id == "bms_power_mismatch" }))

        snap.bmsPowerWatts = 0 // 78.5V * 20A = 1570W 却报 0W -> 触发偏差告警
        let findings2 = DiagnosticDoctor.evaluate(snapshot: snap)
        XCTAssertTrue(findings2.contains(where: { $0.id == "bms_power_mismatch" }))
    }
}
