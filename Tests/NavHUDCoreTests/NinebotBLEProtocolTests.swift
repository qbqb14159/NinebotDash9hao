import Foundation
import XCTest
@testable import NavHUDCore

final class NinebotBLEProtocolTests: XCTestCase {
    func testV2FullHandshakeSpeedReadAndWhitelistedTFTProjection() throws {
        let bleName = "3ZD1234567J0203"
        let sn = "3ZD1234567J0203"
        let keyHex = "00112233445566778899aabbccddeeff"
        let keyData = try XCTUnwrap(Data(ninebotHexString: keyHex))
        let authParam = Data((0..<16).map { UInt8($0 + 0x10) })

        let session = try NinebotV2ReadOnlySession(bleName: bleName, sn: sn, bleKey: keyData)
        let mockVehicle = NinebotV2SessionCipher()
        mockVehicle.configurePreComm(bleName: bleName)

        // 1. 0x5B PRE_COMM 挑战与应答
        let preCommWire = try session.makePreCommChallenge()
        let (prePlain, preCtr) = try mockVehicle.decryptFrame(preCommWire)
        XCTAssertEqual(preCtr, 0)
        XCTAssertEqual(prePlain[5], 0x5B)

        let preRespWire = try mockVehicle.encryptMockVehiclePreCommResponse(
            authParam: authParam,
            vehicleSN: Data(sn.utf8)
        )

        // 2. 0x5D AUTH 认证与应答
        let authWire = try session.handlePreCommResponse(preRespWire)
        try mockVehicle.activateAuthSession(bleKey: keyData, authParam: authParam)
        let (authPlain, authCtr) = try mockVehicle.decryptFrame(authWire)
        XCTAssertEqual(authCtr, 2)
        XCTAssertEqual(authPlain[5], 0x5D)

        let authRespWire = try mockVehicle.encryptMockVehicleAuthResponse(counter: 3)
        let info = try session.handleAuthResponse(authRespWire)
        XCTAssertTrue(session.isAuthenticated)
        XCTAssertEqual(info.sn, sn)

        // 3. 闭合白名单 0x23:0x71 开屏与探活应答
        let (wakeWire, wakeCtr) = try session.makeTFTProjectionFrame(command: .start(.simpleNavi))
        let (wakePlain, _) = try mockVehicle.decryptFrame(wakeWire)
        XCTAssertEqual(wakePlain[4], 0x23) // dst TFT
        XCTAssertEqual(wakePlain[5], 0x71) // cmd projection
        XCTAssertEqual(wakePlain[6], 0x00) // idx start/stop
        XCTAssertEqual(wakePlain[7], 0x01) // simpleNavi

        let tftKeepaliveWire = try mockVehicle.encryptMockVehicleTFTFrame(index: 0x30, payload: Data([0x01]), counter: wakeCtr + 1)
        let parsedKeepalive = try session.parseEncryptedResponse(tftKeepaliveWire)
        XCTAssertEqual(parsedKeepalive.sourceBoard, 0x23)
        XCTAssertEqual(parsedKeepalive.command, 0x71)
        XCTAssertEqual(parsedKeepalive.register, 0x30)

        // 4. 只读原车霍尔车速寄存器 DIS 0x01:0x26（428 -> 42.8 km/h）
        let (readWire, readCtr) = try session.makeReadRegisterFrame(board: 0x01, register: 0x26, readLength: 2)
        let (readPlain, _) = try mockVehicle.decryptFrame(readWire)
        XCTAssertEqual(readPlain[5], 0x01) // strictly read-only cmd=0x01
        let speedPayload = Data([0xAC, 0x01]) // 428 LE -> 42.8 km/h
        let speedRespWire = try mockVehicle.encryptMockVehicleReadResponse(sourceBoard: 0x01, register: 0x26, payload: speedPayload, counter: readCtr + 1)
        let parsedSpeed = try session.parseEncryptedResponse(speedRespWire)
        XCTAssertEqual(NinebotRegisterResponse.decodeSpeedKmh(from: parsedSpeed.payload) ?? -1, 42.8, accuracy: 0.01)
    }

    func testSecurityWhitelistRejectsNonTFTBoardsAndCredentialValidation() throws {
        let cipher = NinebotV2SessionCipher()
        XCTAssertThrowsError(try cipher.encryptTFTProjectionCommand(tftBoard: 0x01, command: .start(.simpleNavi))) { err in
            XCTAssertEqual(err as? NinebotV2CryptoError, .forbiddenTargetBoard(0x01))
        }
        XCTAssertThrowsError(try cipher.encryptTFTProjectionCommand(tftBoard: 0x09, command: .start(.simpleNavi))) { err in
            XCTAssertEqual(err as? NinebotV2CryptoError, .forbiddenTargetBoard(0x09))
        }

        let norm = try NinebotBLECredentialParser.normalizeHexKey("0x0011 2233:4455-6677 8899AABBCCDDEEFF")
        XCTAssertEqual(norm, "00112233445566778899aabbccddeeff")
        XCTAssertThrowsError(try NinebotBLECredentialParser.normalizeHexKey("1234"))
    }

    func testFrameAccumulatorReassemblesSplitAndCoalescedFrames() {
        let acc = NinebotFrameAccumulator()
        // 构造两帧合法长度的 5A A5 帧（LEN=0 -> 13 字节，LEN=2 -> 15 字节）
        let frame1 = Data([0x5A, 0xA5, 0x00] + Array(repeating: UInt8(0x11), count: 10))
        let frame2 = Data([0x5A, 0xA5, 0x02] + Array(repeating: UInt8(0x22), count: 12))
        var stream = Data([0xFF, 0x00]) // 噪声前缀
        stream.append(frame1)
        stream.append(frame2)

        // 分 3 段随机切分喂入
        let out1 = acc.feed(stream.subdata(in: 0..<7))
        let out2 = acc.feed(stream.subdata(in: 7..<20))
        let out3 = acc.feed(stream.subdata(in: 20..<stream.count))
        let all = out1 + out2 + out3
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(all[0], frame1)
        XCTAssertEqual(all[1], frame2)
    }

    func testTirePressureRegisterDecodingAndAlertThresholds() throws {
        // 后 2.6bar (130), 前 2.4bar (120), 后 30°C (70), 前 25°C (65)
        let normal = try XCTUnwrap(TirePressureReading.decode(Data([0, 0, 130, 120, 70, 65, 0, 0, 0, 0])))
        XCTAssertTrue(normal.hasSamples)
        XCTAssertEqual(normal.frontPressureBar ?? 0, 2.4, accuracy: 0.001)
        XCTAssertEqual(normal.rearPressureBar ?? 0, 2.6, accuracy: 0.001)
        XCTAssertEqual(normal.frontTemperatureC ?? 0, 25.0, accuracy: 0.001)
        XCTAssertEqual(normal.rearTemperatureC ?? 0, 30.0, accuracy: 0.001)
        XCTAssertFalse(normal.hasPressureOrTempAlert)

        // 无胎压传感器（全 0）自动折叠无样本
        let empty = try XCTUnwrap(TirePressureReading.decode(Data(repeating: 0, count: 10)))
        XCTAssertFalse(empty.hasSamples)

        // 低胎压 1.5bar (75) 触发告警
        let low = try XCTUnwrap(TirePressureReading.decode(Data([0, 0, 125, 75, 65, 65, 0, 0, 0, 0])))
        XCTAssertTrue(low.hasPressureOrTempAlert)
    }

    func testExplicitPButtonSetPasswordPairingFlowAndAuth() throws {
        let bleName = "NB-TEST-01"
        let sn = "3ZD9999999A0001"
        let newKeyHex = NinebotV2ReadOnlySession.generateRandom16ByteKeyHex()
        XCTAssertEqual(newKeyHex.count, 32)
        let newKeyData = try XCTUnwrap(Data(ninebotHexString: newKeyHex))
        let authParam = Data((0..<16).map { UInt8($0 + 0x20) })

        let session = try NinebotV2ReadOnlySession(bleName: bleName, sn: sn, bleKey: newKeyData)
        let mockVehicle = NinebotV2SessionCipher()
        mockVehicle.configurePreComm(bleName: bleName)

        // 1. 0x5B PRE_COMM
        _ = try mockVehicle.decryptFrame(try session.makePreCommChallenge())
        let preResp = try mockVehicle.encryptMockVehiclePreCommResponse(authParam: authParam, vehicleSN: Data(sn.utf8))

        // 2. 0x5C SET_PWD（用 bleName 补齐 16 字节 + authParam 派生加密）
        let (setWire, parsedSN) = try session.handlePreCommResponseForExplicitPairing(preResp, newPassword16: newKeyData)
        XCTAssertEqual(parsedSN, sn)
        var namePad16 = Array(NinebotV2SessionCipher.bleNameKeyMaterial(bleName))
        if namePad16.count < 16 { namePad16.append(contentsOf: repeatElement(0, count: 16 - namePad16.count)) }
        try mockVehicle.activateAuthSession(bleKey: Data(namePad16), authParam: authParam)
        let (setPlain, setCtr) = try mockVehicle.decryptFrame(setWire)
        XCTAssertEqual(setPlain[5], 0x5C)
        XCTAssertEqual(Data(setPlain[7..<23]), newKeyData)

        // 3. 车机回 0x5C idx=0（等待按 P 键）-> idx=1（确认配对）
        let readyResp = try mockVehicle.encryptMockVehicleSetPasswordResponse(setIndex: 0, counter: setCtr + 1)
        XCTAssertEqual(try session.handleSetPasswordResponse(readyResp, newPassword16: newKeyData), .waitingButtonPress)

        let confirmResp = try mockVehicle.encryptMockVehicleSetPasswordResponse(setIndex: 1, counter: setCtr + 2)
        guard case .confirmed(let authWire) = try session.handleSetPasswordResponse(confirmResp, newPassword16: newKeyData) else {
            return XCTFail("Expected confirmed state after 0x5C idx=1")
        }

        // 4. 车机切换新密钥保留 counter，验证 0x5D AUTH 通过
        try mockVehicle.updateDerivedKeyPreservingCounters(bleKey: newKeyData, authParam: authParam)
        let (authPlain, authCtr) = try mockVehicle.decryptFrame(authWire)
        XCTAssertEqual(authPlain[5], 0x5D)
        let authResp = try mockVehicle.encryptMockVehicleAuthResponse(authIndex: 1, counter: authCtr + 1)
        let info = try session.handleAuthResponse(authResp)
        XCTAssertTrue(session.isAuthenticated)
        XCTAssertEqual(info.sn, sn)
    }

    func testAppUpdateCheckerSemVerComparisonAndReleaseJSONParsing() throws {
        XCTAssertTrue(AppUpdateChecker.isNewerVersion("v0.10.0", than: "0.9.0"))
        XCTAssertTrue(AppUpdateChecker.isNewerVersion("1.0.0", than: "0.9.9"))
        XCTAssertFalse(AppUpdateChecker.isNewerVersion("v0.9.0", than: "0.9.0"))
        XCTAssertFalse(AppUpdateChecker.isNewerVersion("v0.8.9", than: "0.9.0"))

        let json = """
        {
          "tag_name": "v0.10.0",
          "name": "v0.10.0 (Build 15)",
          "body": "新版本说明",
          "html_url": "https://github.com/qbqb14159/NinebotFighterHUD/releases/tag/v0.10.0",
          "draft": false,
          "prerelease": false
        }
        """.data(using: .utf8)!
        let found = try XCTUnwrap(AppUpdateChecker.parseLatestReleaseJSON(json, currentVersion: "0.9.0"))
        XCTAssertEqual(found.latestVersion, "0.10.0")
        XCTAssertEqual(found.htmlURL.absoluteString, "https://github.com/qbqb14159/NinebotFighterHUD/releases/tag/v0.10.0")

        // 同版本应返回 nil
        XCTAssertNil(try AppUpdateChecker.parseLatestReleaseJSON(json, currentVersion: "0.10.0"))
    }

    func testFactoryNosRegisterDecoding() {
        let active = NinebotRegisterResponse.decodeFactoryNos(from: Data([96, 1]))
        XCTAssertEqual(active, FactoryNosReading(percent: 96, isOpen: true))

        let closed = NinebotRegisterResponse.decodeFactoryNos(from: Data([100, 0]))
        XCTAssertEqual(closed, FactoryNosReading(percent: 100, isOpen: false))

        XCTAssertNil(NinebotRegisterResponse.decodeFactoryNos(from: Data([0xFF, 0xFF])))
        XCTAssertNil(NinebotRegisterResponse.decodeFactoryNos(from: Data([101, 1])))
        XCTAssertNil(NinebotRegisterResponse.decodeFactoryNos(from: Data([80, 2])))
        XCTAssertNil(NinebotRegisterResponse.decodeFactoryNos(from: Data([80])))
    }

    func testNitroEngineFactoryNosSyncAndFlatTailCutoff() {
        let engine = NitroBoostEngine()
        let config = NitroBoostConfig(enabled: true, mode: .auto, sensitivity: .standard)

        // 首帧种子：100% 且开启，尚未消耗，不触发
        let s0 = engine.step(
            uptime: 1.0, config: config, speedKmh: 35, powerWatts: 1200, voltageVolts: 62,
            longitudinalG: 0.1, bleConnected: true, factoryNosPercent: 100, factoryNosOpen: true,
            factoryNosUpdatedUptime: 1.0
        )
        XCTAssertTrue(s0.isFactorySource)
        XCTAssertEqual(s0.stage, .inactive)

        // 实车氮气消耗 100 -> 96：立即激活原厂路径
        let s1 = engine.step(
            uptime: 1.42, config: config, speedKmh: 40, powerWatts: 1800, voltageVolts: 62,
            longitudinalG: 0.2, bleConnected: true, factoryNosPercent: 96, factoryNosOpen: true,
            factoryNosUpdatedUptime: 1.42
        )
        XCTAssertTrue(s1.isFactorySource)
        XCTAssertTrue(s1.isActive)
        XCTAssertEqual(s1.tankPercent, 96, accuracy: 0.01)

        // 连续 2 次新包停在 96%（不再消耗）：防 EMA 平尾粘连，退出激发
        _ = engine.step(
            uptime: 1.84, config: config, speedKmh: 40, powerWatts: 800, voltageVolts: 62,
            longitudinalG: 0.0, bleConnected: true, factoryNosPercent: 96, factoryNosOpen: true,
            factoryNosUpdatedUptime: 1.84
        )
        let s3 = engine.step(
            uptime: 2.26, config: config, speedKmh: 40, powerWatts: 800, voltageVolts: 62,
            longitudinalG: 0.0, bleConnected: true, factoryNosPercent: 96, factoryNosOpen: true,
            factoryNosUpdatedUptime: 2.26
        )
        XCTAssertTrue(s3.isFactorySource)
        // 视觉淡出前 elapsedSec 已归零
        XCTAssertEqual(s3.elapsedSec, 0, accuracy: 0.001)
    }

    func testNitroEngineAlgorithmicThresholdRejectsSteadyCruiseAndTriggersOnHardPull() {
        let engine = NitroBoostEngine()
        let config = NitroBoostConfig(enabled: true, mode: .algorithmOnly, sensitivity: .standard)

        // 1. 60V 车匀速 28 km/h + 1400W 巡航 2 秒（无加速爬升）：不应误触发
        var t = 1.0
        var last = NitroRenderState()
        for _ in 0..<40 {
            last = engine.step(
                uptime: t, config: config, speedKmh: 28.0, powerWatts: 1400, voltageVolts: 62.0,
                nominalVoltage: 60, longitudinalG: 0.02
            )
            t += 0.05
        }
        XCTAssertFalse(last.isActive, "匀速高功率巡航不应误触发氮气")

        // 2. 真实全油门持续拉速（每秒 +8 km/h，1800W）：0.35s 时仍在防抖期未触发，超过 0.70s 后触发
        var speed = 16.0
        var activatedAt: Double?
        let pullStart = t
        for _ in 0..<30 {
            speed += 0.45 // 9 km/h/s
            last = engine.step(
                uptime: t, config: config, speedKmh: speed, powerWatts: 1800, voltageVolts: 62.0,
                nominalVoltage: 60, longitudinalG: 0.24
            )
            if last.isActive && activatedAt == nil {
                activatedAt = t - pullStart
            }
            t += 0.05
        }
        let delay = try? XCTUnwrap(activatedAt)
        XCTAssertNotNil(delay, "持续全油门加速应触发氮气")
        if let d = delay {
            XCTAssertGreaterThanOrEqual(d, 0.65, "标准档应经过 ~0.70s 防抖才触发")
        }
    }

    func testNitroTriggerModeLegacyDecodingCompatibility() throws {
        let legacyPower = try JSONDecoder().decode(NitroTriggerMode.self, from: Data("\"powerOnly\"".utf8))
        let legacyG = try JSONDecoder().decode(NitroTriggerMode.self, from: Data("\"gForceOnly\"".utf8))
        let factory = try JSONDecoder().decode(NitroTriggerMode.self, from: Data("\"factoryOnly\"".utf8))
        XCTAssertEqual(legacyPower, .algorithmOnly)
        XCTAssertEqual(legacyG, .algorithmOnly)
        XCTAssertEqual(factory, .factoryOnly)
    }
}
