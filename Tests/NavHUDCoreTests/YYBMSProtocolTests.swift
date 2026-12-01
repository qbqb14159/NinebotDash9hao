import Foundation
import XCTest
@testable import NavHUDCore

final class YYBMSProtocolTests: XCTestCase {
    // 真实 NiuHelper YYBMS B 抓包报文（来源 CarWithin / maibms MIT 测试集）
    private let yyProfileHex = "0103085342444d0000000091b0"
    private let yySummaryHex = "01039E65005911010167E273A3010059592D42435531332D4E49552D4D00000000000000000000000059592D42435531332D4E49552D4D000000000000000000000000000000000000000000006500E907031959592D4E69754D2D37334133313032340100050000000002010003000601090F46000300FF07FF0000006D8E5342444D1903010E27330000C37DAD02C12F9C02010000000D0062C10000390000006348"
    private let yyStatusHex = "0103A01900E00EE00EE00EE00EE00EE00EE00EE10EE00EE00EE00EE00EE00E000000000000000000000000000000000000000000000000F401881300002D0FEB0E07013F3D3E3D0000003E3D000100A802860248611700000088010B1400000000003F93005401F1FD000025FF000000000000000000000000000000003C0F140004100000000000000000000007000000E41953024008020000000000000000000000BC05"

    private func hexData(_ hex: String) -> Data {
        var bytes: [UInt8] = []
        let chars = Array(hex)
        for i in stride(from: 0, to: chars.count, by: 2) {
            bytes.append(UInt8(String(chars[i...(i + 1)]), radix: 16)!)
        }
        return Data(bytes)
    }

    private func modbusResponse(_ payload: [UInt8], address: UInt8 = 1) -> Data {
        Data(YYBMSProtocol.appendCRC([address, 0x03, UInt8(payload.count)] + payload))
    }

    func testStrictReadOnlyWhitelistRejectsWriteCommands() throws {
        let proto = YYBMSProtocol()
        let probe = try XCTUnwrap(proto.nextRequest(now: 0))
        XCTAssertEqual(probe, hexData("0103003F00047405"))
        XCTAssertTrue(YYBMSProtocol.permitsOutbound(probe))

        // 单请求在途：未收到应答前不发出第二条请求
        XCTAssertNil(proto.nextRequest(now: 0.2))

        // 拒绝 Modbus FC06（写单寄存器）和 FC10（写多寄存器）
        let writeFC06 = Data(YYBMSProtocol.appendCRC([1, 0x06, 0x00, 0x01, 0x00, 0x01]))
        let writeFC10 = Data(YYBMSProtocol.appendCRC([1, 0x10, 0x00, 0x01, 0x00, 0x01]))
        XCTAssertFalse(YYBMSProtocol.permitsOutbound(writeFC06))
        XCTAssertFalse(YYBMSProtocol.permitsOutbound(writeFC10))

        // 拒绝非白名单寄存器地址的 FC03
        let unknownFC03 = Data(YYBMSProtocol.appendCRC([1, 0x03, 0x00, 0x20, 0x00, 0x10]))
        XCTAssertFalse(YYBMSProtocol.permitsOutbound(unknownFC03))
    }

    func testRealCapturedYYBMSBFramesAndByteByByteFragmentation() throws {
        let proto = YYBMSProtocol()
        _ = proto.nextRequest(now: 0)
        XCTAssertTrue(proto.append(hexData(yyProfileHex), now: 0.1).isEmpty)
        XCTAssertEqual(proto.variant, .yybmsB)

        let summaryReq = try XCTUnwrap(proto.nextRequest(now: 1.0))
        XCTAssertEqual(summaryReq, hexData("01030001004F55FE"))

        // 逐字节分片喂入，验证 BLE 任意分片重组能力
        let summaryFrames = hexData(yySummaryHex).flatMap { proto.append(Data([$0]), now: 1.1) }
        let summary = try XCTUnwrap(summaryFrames.last)
        XCTAssertEqual(summary.voltage, 49.506, accuracy: 0.001)
        XCTAssertEqual(summary.current ?? 0, 0.57, accuracy: 0.001)
        XCTAssertNil(summary.soc)

        let statusReq = try XCTUnwrap(proto.nextRequest(now: 2.0))
        XCTAssertEqual(statusReq, hexData("01030050005045E7"))

        let statusFrames = hexData(yyStatusHex).flatMap { proto.append(Data([$0]), now: 2.1) }
        let status = try XCTUnwrap(statusFrames.last)
        XCTAssertEqual(status.soc, 72)
        XCTAssertEqual(status.capacityAh ?? 0, 68.0, accuracy: 0.01)
        XCTAssertEqual(status.cells.count, 13)
        XCTAssertEqual(status.cells[0] ?? 0, 3.808, accuracy: 0.001)
        XCTAssertEqual(status.mosTemperature, 23)
        XCTAssertEqual(status.temperatures.compactMap { $0 }, [22, 21])
        XCTAssertFalse(status.hasAlarm)
    }

    func testLegacyADoesNotInventSOCOrCurrentDirection() throws {
        let proto = YYBMSProtocol()
        _ = proto.nextRequest(now: 0)
        _ = proto.append(modbusResponse([UInt8](repeating: 0, count: 8)), now: 0.1)
        XCTAssertEqual(proto.variant, .legacyA)

        let req = try XCTUnwrap(proto.nextRequest(now: 1.0))
        XCTAssertEqual(Array(req)[4..<6], [0, 47])

        var main = [UInt8](repeating: 0, count: 94)
        main[12] = 4 // 4 串
        main[13] = 2 // 2 个温感
        // 16000 mV -> 16.0V (be16 at 22 = 16000 = 0x3E80)
        main[22] = 0x3E; main[23] = 0x80
        for i in 0..<4 {
            main[44 + i * 2] = 0x0F; main[44 + i * 2 + 1] = 0xA0 // 4000mV
        }
        main[80] = 60; main[81] = 61

        let reading = try XCTUnwrap(proto.append(modbusResponse(main), now: 1.1).last)
        XCTAssertEqual(reading.variant, .legacyA)
        XCTAssertEqual(reading.voltage, 16.0, accuracy: 0.001)
        XCTAssertEqual(reading.cells.compactMap { $0 }, [4.0, 4.0, 4.0, 4.0])
        XCTAssertNil(reading.soc)
        XCTAssertNil(reading.current)
        XCTAssertNil(reading.power)
    }

    func testAddressDiscoveryAndBoundedNoiseBuffer() throws {
        let proto = YYBMSProtocol()
        for t in [0.0, 4.0, 8.0] {
            XCTAssertTrue(YYBMSProtocol.permitsOutbound(try XCTUnwrap(proto.nextRequest(now: t))))
        }
        let addrProbe = try XCTUnwrap(proto.nextRequest(now: 12.0))
        XCTAssertEqual(Array(addrProbe.prefix(6)), [0, 3, 0, 0, 0, 1])
        _ = proto.append(modbusResponse([7, 0], address: 7), now: 12.1)
        let next = try XCTUnwrap(proto.nextRequest(now: 13.0))
        XCTAssertEqual(next.first, 7)

        // 灌入 20KB 噪声时缓冲必须有界（<= 4096）
        XCTAssertTrue(proto.append(Data(repeating: 0xFF, count: 20_000), now: 13.5).isEmpty)
        XCTAssertLessThanOrEqual(proto.buffer.count, YYBMSProtocol.maximumBufferBytes)
    }

    func testPeakTrackerAndRangeEstimate() {
        var tracker = YYBMSPeakTracker()
        let r1 = YYBMSReading(variant: .yybmsB, voltage: 78.0, current: 35.0, power: 2730, soc: 80, capacityAh: 30, remainingAh: 24)
        let r2 = YYBMSReading(variant: .yybmsB, voltage: 80.0, current: -8.0, power: -640, soc: 80, capacityAh: 30, remainingAh: 24)
        tracker.ingest(r1)
        tracker.ingest(r2)
        XCTAssertEqual(tracker.peakOutputWatts, 2730)
        XCTAssertEqual(tracker.peakRegenWatts, 640)

        let range = YYBMSPeakTracker.estimateRangeKm(reading: r1, nominalVoltage: 72, configuredCapacityAh: 30, whPerKm: 30)
        XCTAssertEqual(range ?? 0, 24.0 * 78.0 / 30.0, accuracy: 0.01)

        let defaults = AppSettings()
        XCTAssertEqual(defaults.batteryNominalVoltage, 54.0, accuracy: 0.001)
        XCTAssertEqual(defaults.batteryCapacityAh, 90.0, accuracy: 0.001)
        XCTAssertEqual(defaults.bmsCurrentPolarity, .auto)
    }

    /// 守卫测试：短暂动能回收时即便保护板状态位仍停留在放电态，原始负电流也必须保留为负功率，且支持用户极性反转
    func testYYBMSCurrentPolarityPreservesRegenAndSupportsInvert() throws {
        // 构造一帧 YYBMS B command=1（158B 载荷，voltage=54.000V，rawCurrent = -12.50A）
        var summaryPayload = [UInt8](repeating: 0, count: 158)
        // SBDM magic at offset 124 (le32 = 0x4D444253 -> "SBDM")
        summaryPayload[124] = 0x53; summaryPayload[125] = 0x42; summaryPayload[126] = 0x44; summaryPayload[127] = 0x4D
        summaryPayload[148] = 15 // 15 串
        // voltage = 54000 mV (0x0000D2F0) little-endian at 150
        summaryPayload[150] = 0xF0; summaryPayload[151] = 0xD2; summaryPayload[152] = 0x00; summaryPayload[153] = 0x00
        // current = -1250 (-12.50 A) little-endian Int32 at 154
        let rawNeg = UInt32(bitPattern: Int32(-1250))
        summaryPayload[154] = UInt8(rawNeg & 0xFF)
        summaryPayload[155] = UInt8((rawNeg >> 8) & 0xFF)
        summaryPayload[156] = UInt8((rawNeg >> 16) & 0xFF)
        summaryPayload[157] = UInt8((rawNeg >> 24) & 0xFF)

        // 1. 自动模式：即使紧接着 command=80 状态位仍是 discharging (bits=2)，也绝不把 -12.5A 洗成正数！
        let protoAuto = YYBMSProtocol()
        protoAuto.currentPolarity = .auto
        _ = protoAuto.nextRequest(now: 0)
        _ = protoAuto.append(hexData(yyProfileHex), now: 0.1)
        _ = protoAuto.nextRequest(now: 1.0)
        let r1 = try XCTUnwrap(protoAuto.append(modbusResponse(summaryPayload), now: 1.1).last)
        XCTAssertEqual(r1.current ?? 0, -12.5, accuracy: 0.01)
        XCTAssertEqual(r1.power ?? 0, -675)

        var statusPayload = [UInt8](repeating: 0, count: 160)
        // stateBits = 2 (discharging) at bit 26..27 of le32(144) -> byte 147 = 0x08
        statusPayload[147] = 0x08
        statusPayload[80] = 85 // SOC 85%
        _ = protoAuto.nextRequest(now: 2.0)
        let r2 = try XCTUnwrap(protoAuto.append(modbusResponse(statusPayload), now: 2.1).last)
        XCTAssertEqual(r2.current ?? 0, -12.5, accuracy: 0.01)
        XCTAssertEqual(r2.power ?? 0, -675)

        // 2. 反向取反模式：-12.5A 反转为 +12.5A (+675W)
        let protoInv = YYBMSProtocol()
        protoInv.currentPolarity = .inverted
        _ = protoInv.nextRequest(now: 0)
        _ = protoInv.append(hexData(yyProfileHex), now: 0.1)
        _ = protoInv.nextRequest(now: 1.0)
        let rInv = try XCTUnwrap(protoInv.append(modbusResponse(summaryPayload), now: 1.1).last)
        XCTAssertEqual(rInv.current ?? 0, 12.5, accuracy: 0.01)
        XCTAssertEqual(rInv.power ?? 0, 675)
    }
}
