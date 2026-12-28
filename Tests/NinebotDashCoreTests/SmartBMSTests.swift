// Copyright (c) 2026 Fancy (zyfzsi) <https://github.com/zyfzsi/NinebotDash>
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License v3.0 with additional terms under Section 7 (see NOTICE).
// Modified 2026-12-04 by chang797 for upstream review.

#if canImport(XCTest)
import XCTest
@testable import NinebotDashCore

final class SmartBMSTests: XCTestCase {

    // MARK: - Helpers to construct authentic protocol frames

    private static func makeJKDeviceInfoFrame(model: String, swVersion: String) -> Data {
        var f = [UInt8](repeating: 0, count: 300)
        f[0] = 0x55; f[1] = 0xAA; f[2] = 0xEB; f[3] = 0x90; f[4] = 0x03
        for (i, b) in model.utf8.enumerated() where i < 16 { f[6 + i] = b }
        for (i, b) in swVersion.utf8.enumerated() where i < 8 { f[30 + i] = b }
        f[299] = BMSChecksum.sum8(f[0..<299])
        return Data(f)
    }

    private static func putUInt16LE(_ buf: inout [UInt8], at i: Int, _ v: UInt16) {
        buf[i] = UInt8(v & 0xFF)
        buf[i + 1] = UInt8((v >> 8) & 0xFF)
    }

    private static func putInt16LE(_ buf: inout [UInt8], at i: Int, _ v: Int16) {
        putUInt16LE(&buf, at: i, UInt16(bitPattern: v))
    }

    private static func putUInt32LE(_ buf: inout [UInt8], at i: Int, _ v: UInt32) {
        buf[i] = UInt8(v & 0xFF)
        buf[i + 1] = UInt8((v >> 8) & 0xFF)
        buf[i + 2] = UInt8((v >> 16) & 0xFF)
        buf[i + 3] = UInt8((v >> 24) & 0xFF)
    }

    private static func putInt32LE(_ buf: inout [UInt8], at i: Int, _ v: Int32) {
        putUInt32LE(&buf, at: i, UInt32(bitPattern: v))
    }

    private static func putUInt16BE(_ buf: inout [UInt8], at i: Int, _ v: UInt16) {
        buf[i] = UInt8((v >> 8) & 0xFF)
        buf[i + 1] = UInt8(v & 0xFF)
    }

    private static func putInt16BE(_ buf: inout [UInt8], at i: Int, _ v: Int16) {
        putUInt16BE(&buf, at: i, UInt16(bitPattern: v))
    }

    private static func putUInt32BE(_ buf: inout [UInt8], at i: Int, _ v: UInt32) {
        buf[i] = UInt8((v >> 24) & 0xFF)
        buf[i + 1] = UInt8((v >> 16) & 0xFF)
        buf[i + 2] = UInt8((v >> 8) & 0xFF)
        buf[i + 3] = UInt8(v & 0xFF)
    }

    private static func putInt32BE(_ buf: inout [UInt8], at i: Int, _ v: Int32) {
        putUInt32BE(&buf, at: i, UInt32(bitPattern: v))
    }

    private static func makeJKCellFrame(
        is32S: Bool,
        cellsMv: [UInt16],
        voltageMv: UInt32,
        currentMa: Int32,
        soc: UInt8,
        remainingMah: UInt32,
        designMah: UInt32,
        cycles: UInt32,
        mosTempDeciC: Int16,
        cellTempDeciC: Int16,
        problemCode: UInt32 = 0
    ) -> Data {
        var f = [UInt8](repeating: 0, count: 300)
        f[0] = 0x55; f[1] = 0xAA; f[2] = 0xEB; f[3] = 0x90; f[4] = 0x02
        let off = is32S ? 0 : -32
        let halfOff = off / 2

        var cellMask: UInt32 = 0
        for (idx, mv) in cellsMv.enumerated() where idx < 32 {
            putUInt16LE(&f, at: 6 + idx * 2, mv)
            cellMask |= (1 << UInt32(idx))
        }
        putUInt32LE(&f, at: 70 + halfOff, cellMask)
        let delta: UInt16 = (cellsMv.max() ?? 0) &- (cellsMv.min() ?? 0)
        putUInt16LE(&f, at: 76 + halfOff, delta)

        putUInt32LE(&f, at: 150 + off, voltageMv)
        putInt32LE(&f, at: 158 + off, currentMa)
        putUInt32LE(&f, at: 166 + off, is32S ? problemCode : (problemCode << 16))
        f[172 + off] = 1
        f[173 + off] = soc
        putUInt32LE(&f, at: 174 + off, remainingMah)
        putUInt32LE(&f, at: 178 + off, designMah)
        putUInt32LE(&f, at: 182 + off, cycles)
        f[198 + off] = 1
        f[199 + off] = 1

        if is32S {
            f[214] = 0b0011 // bit 0 = MOS (144), bit 1 = T1 (162)
            putInt16LE(&f, at: 144, mosTempDeciC)
            putInt16LE(&f, at: 162, cellTempDeciC)
        } else {
            f[214 - 32] = 0b0101 // bit 0 = T1 (130), bit 2 = MOS (134)
            putInt16LE(&f, at: 130, cellTempDeciC)
            putInt16LE(&f, at: 134, mosTempDeciC)
        }

        f[299] = BMSChecksum.sum8(f[0..<299])
        return Data(f)
    }

    private static func makeJBDBasicFrame(
        voltageCentiV: UInt16,
        currentRaw: Int16,
        remainingRaw: UInt16,
        designRaw: UInt16,
        cycles: UInt16,
        soc: UInt8,
        cellCount: UInt8,
        tempsC: [Double],
        deciScale: Bool = false,
        problemCode: UInt16 = 0
    ) -> Data {
        var payload = [UInt8](repeating: 0, count: 23 + tempsC.count * 2 + (deciScale ? 1 : 0))
        putUInt16BE(&payload, at: 0, voltageCentiV)
        putInt16BE(&payload, at: 2, currentRaw)
        putUInt16BE(&payload, at: 4, remainingRaw)
        putUInt16BE(&payload, at: 6, designRaw)
        putUInt16BE(&payload, at: 8, cycles)
        putUInt16BE(&payload, at: 16, problemCode)
        payload[18] = 0x24 // SW v2.4
        payload[19] = soc
        payload[20] = 0x03 // chg + dis MOSFET on
        payload[21] = cellCount
        payload[22] = UInt8(tempsC.count)
        for (i, t) in tempsC.enumerated() {
            let raw = UInt16((t * 10.0 + 2731.0).rounded())
            putUInt16BE(&payload, at: 23 + i * 2, raw)
        }
        if deciScale {
            payload[23 + tempsC.count * 2] = 0x80
        }
        var frame: [UInt8] = [0xDD, 0x03, 0x00, UInt8(payload.count)] + payload
        let crc = BMSChecksum.jbdChecksum(frame[2...])
        frame.append(UInt8((crc >> 8) & 0xFF))
        frame.append(UInt8(crc & 0xFF))
        frame.append(0x77)
        return Data(frame)
    }

    private static func makeJBDCellsFrame(cellsMv: [UInt16]) -> Data {
        var payload = [UInt8](repeating: 0, count: cellsMv.count * 2)
        for (i, mv) in cellsMv.enumerated() {
            putUInt16BE(&payload, at: i * 2, mv)
        }
        var frame: [UInt8] = [0xDD, 0x04, 0x00, UInt8(payload.count)] + payload
        let crc = BMSChecksum.jbdChecksum(frame[2...])
        frame.append(UInt8((crc >> 8) & 0xFF))
        frame.append(UInt8(crc & 0xFF))
        frame.append(0x77)
        return Data(frame)
    }

    // MARK: - Protocol Driver Unit Tests

    func testJikongJK02_24S_And_32S_FragmentedDecoding() {
        let driver24 = JikongBMSDriver()
        var tel24 = BMSTelemetry()

        // Prepend AT\r\n + ready ACK noise, then split 300B device-info and cell frames into 20B BLE chunks
        let dev24 = Self.makeJKDeviceInfoFrame(model: "JK-B2A20S20P", swVersion: "10.08")
        let cell24 = Self.makeJKCellFrame(
            is32S: false,
            cellsMv: [3810, 3815, 3812, 3820, 3814, 3816, 3813, 3818, 3811, 3815, 3817, 3814, 3816, 3815, 3819, 3812, 3815, 3814, 3816, 3815],
            voltageMv: 76297,
            currentMa: -24500, // discharging 24.5A
            soc: 74,
            remainingMah: 37000,
            designMah: 50000,
            cycles: 48,
            mosTempDeciC: 345,
            cellTempDeciC: 268
        )

        var stream = Data([0x41, 0x54, 0x0D, 0x0A]) // AT\r\n
        stream.append(dev24)
        stream.append(Data([0xAA, 0x55, 0x90, 0xEB, 0xC8, 0x01, 0x01] + [UInt8](repeating: 0, count: 12) + [0x44]))
        stream.append(cell24)

        var totalValid = 0
        var offset = 0
        while offset < stream.count {
            let end = min(offset + 20, stream.count)
            let res = driver24.ingestNotification(stream.subdata(in: offset..<end), into: &tel24, now: Date(), uptime: 10.0)
            totalValid += res.validFrames
            offset = end
        }

        XCTAssertEqual(totalValid, 2)
        XCTAssertEqual(tel24.socPercent, 74)
        XCTAssertEqual(tel24.packVoltageVolts ?? 0, 76.297, accuracy: 0.002)
        XCTAssertEqual(tel24.currentAmps ?? 0, -24.5, accuracy: 0.01)
        XCTAssertEqual(tel24.dischargePowerWatts ?? 0, 76.297 * 24.5, accuracy: 1.0)
        XCTAssertEqual(tel24.remainingCapacityAh ?? 0, 37.0, accuracy: 0.01)
        XCTAssertEqual(tel24.designCapacityAh ?? 0, 50.0, accuracy: 0.01)
        XCTAssertEqual(tel24.cycleCount, 48)
        XCTAssertEqual(tel24.cellCount, 20)
        XCTAssertEqual(tel24.deltaCellMillivolts, 10)
        XCTAssertEqual(tel24.mosfetTempC ?? 0, 34.5, accuracy: 0.1)
        XCTAssertEqual(tel24.temperaturesC.first ?? 0, 26.8, accuracy: 0.1)
        XCTAssertTrue(tel24.detectedProtocolLabel?.contains("24S") == true)

        // JK02_32S (SW 15.10 -> offset 0) with discharge overcurrent flag
        let driver32 = JikongBMSDriver()
        var tel32 = BMSTelemetry()
        _ = driver32.ingestNotification(Self.makeJKDeviceInfoFrame(model: "JK-PB2A16S20P", swVersion: "15.10"), into: &tel32, now: Date(), uptime: 20.0)
        let cell32 = Self.makeJKCellFrame(
            is32S: true,
            cellsMv: [3320, 3325, 3318, 3322],
            voltageMv: 53120,
            currentMa: 5200, // charging +5.2A
            soc: 88,
            remainingMah: 88000,
            designMah: 100000,
            cycles: 12,
            mosTempDeciC: 310,
            cellTempDeciC: 245,
            problemCode: 1 << 13 // discharge OC
        )
        let res32 = driver32.ingestNotification(cell32, into: &tel32, now: Date(), uptime: 21.0)
        XCTAssertEqual(res32.validFrames, 1)
        XCTAssertEqual(tel32.socPercent, 88)
        XCTAssertEqual(tel32.packVoltageVolts ?? 0, 53.12, accuracy: 0.01)
        XCTAssertEqual(tel32.currentAmps ?? 0, 5.2, accuracy: 0.01)
        XCTAssertEqual(tel32.dischargePowerWatts ?? 0, -(53.12 * 5.2), accuracy: 1.0)
        XCTAssertTrue(tel32.detectedProtocolLabel?.contains("32S") == true)
        XCTAssertEqual(tel32.faultSummary, "放电过流")

        // Corrupt checksum must be rejected
        var bad = [UInt8](cell32)
        bad[299] ^= 0xFF
        let badRes = driver32.ingestNotification(Data(bad), into: &tel32, now: Date(), uptime: 22.0)
        XCTAssertEqual(badRes.validFrames, 0)
    }

    func testJBDBasicHighCurrentAndCellsDecoding() {
        let driver = JBDBMSDriver()
        var tel = BMSTelemetry()

        // 1. Standard 0.01A frame split across 20B chunks
        let basic = Self.makeJBDBasicFrame(
            voltageCentiV: 7560, // 75.60V
            currentRaw: -1850,   // -18.50A discharging
            remainingRaw: 2560,  // 25.60Ah
            designRaw: 3200,     // 32.00Ah
            cycles: 42,
            soc: 80,
            cellCount: 20,
            tempsC: [24.5, 25.1]
        )
        let r1 = driver.ingestNotification(basic.subdata(in: 0..<20), into: &tel, now: Date(), uptime: 5.0)
        XCTAssertEqual(r1.validFrames, 0)
        let r2 = driver.ingestNotification(basic.subdata(in: 20..<basic.count), into: &tel, now: Date(), uptime: 5.1)
        XCTAssertEqual(r2.validFrames, 1)
        XCTAssertEqual(tel.socPercent, 80)
        XCTAssertEqual(tel.packVoltageVolts ?? 0, 75.60, accuracy: 0.01)
        XCTAssertEqual(tel.currentAmps ?? 0, -18.50, accuracy: 0.01)
        XCTAssertEqual(tel.dischargePowerWatts ?? 0, 75.60 * 18.50, accuracy: 1.0)
        XCTAssertEqual(tel.remainingCapacityAh ?? 0, 25.60, accuracy: 0.01)
        XCTAssertEqual(tel.cycleCount, 42)
        XCTAssertEqual(tel.temperaturesC.count, 2)
        XCTAssertEqual(tel.temperaturesC[0], 24.5, accuracy: 0.2)

        // 2. Cell voltages frame
        let cells = Self.makeJBDCellsFrame(cellsMv: [3780, 3785, 3772, 3790])
        let rc = driver.ingestNotification(cells, into: &tel, now: Date(), uptime: 5.2)
        XCTAssertEqual(rc.validFrames, 1)
        XCTAssertEqual(tel.deltaCellMillivolts, 18)

        // 3. High-current /10 scaling flag
        let deci = Self.makeJBDBasicFrame(
            voltageCentiV: 7200,
            currentRaw: -650, // -65.0A under /10 scaling
            remainingRaw: 450, // 45.0Ah
            designRaw: 600,    // 60.0Ah
            cycles: 10,
            soc: 75,
            cellCount: 20,
            tempsC: [28.0],
            deciScale: true
        )
        let rd = driver.ingestNotification(deci, into: &tel, now: Date(), uptime: 6.0)
        XCTAssertEqual(rd.validFrames, 1)
        XCTAssertEqual(tel.currentAmps ?? 0, -65.0, accuracy: 0.1)
        XCTAssertEqual(tel.remainingCapacityAh ?? 0, 45.0, accuracy: 0.1)
    }

    private static func makeLegacyANTFrame() -> Data {
        var lf = [UInt8](repeating: 0, count: 140)
        lf[0] = 0xAA; lf[1] = 0x55; lf[2] = 0xAA; lf[3] = 0xFF
        Self.putUInt16BE(&lf, at: 4, 542) // 54.2V
        for i in 0..<4 { Self.putUInt16BE(&lf, at: 6 + i * 2, UInt16(3380 + i * 10)) }
        Self.putInt32BE(&lf, at: 70, 80) // +80 raw -> / -10.0 = -8.0A discharging
        lf[74] = 41 // 41% SOC
        Self.putUInt32BE(&lf, at: 75, 50_000_000)
        Self.putUInt32BE(&lf, at: 79, 20_500_000)
        Self.putInt16BE(&lf, at: 91, 25)
        Self.putInt16BE(&lf, at: 101, -4)
        lf[103] = 0x01; lf[104] = 0x01
        lf[123] = 4
        let lcrc = BMSChecksum.sum16(lf[4..<138])
        Self.putUInt16BE(&lf, at: 138, lcrc)
        return Data(lf)
    }

    func testANTModernAndLegacyDecoding() {
        // 1. Modern ANT 7E A1
        let modernDriver = ANTBMSDriver()
        var modernTel = BMSTelemetry()
        let cells = 4
        let temps = 2
        let dyn = (cells + temps) * 2 // 12
        let payloadLen = 84 + dyn - 6 // ensure dyn+84 fits before CRC
        let totalLen = payloadLen + 10
        var f = [UInt8](repeating: 0, count: totalLen)
        f[0] = 0x7E; f[1] = 0xA1; f[2] = 0x11; f[5] = UInt8(payloadLen)
        f[8] = UInt8(temps)
        f[9] = UInt8(cells)
        for i in 0..<cells { Self.putUInt16LE(&f, at: 34 + i * 2, UInt16(3800 + i * 5)) }
        let tBase = 34 + cells * 2
        Self.putInt16LE(&f, at: tBase, 26)
        Self.putInt16LE(&f, at: tBase + 2, 27)
        Self.putInt16LE(&f, at: tBase + 4, 33) // MOSFET
        Self.putInt16LE(&f, at: tBase + 6, 31) // Balancer
        Self.putUInt16LE(&f, at: dyn + 38, 7640) // 76.40V
        Self.putInt16LE(&f, at: dyn + 40, 152)   // +15.2A raw (ANT discharge-positive -> -15.2A normalized)
        Self.putUInt16LE(&f, at: dyn + 42, 68)   // 68% SOC
        f[dyn + 46] = 0x01 // dis MOS on
        f[dyn + 47] = 0x01 // chg MOS on
        Self.putUInt32LE(&f, at: dyn + 50, 60_000_000) // 60 Ah
        Self.putUInt32LE(&f, at: dyn + 54, 40_800_000) // 40.8 Ah
        Self.putUInt16LE(&f, at: dyn + 82, 15)         // 15 mV delta
        let crc = BMSChecksum.crc16Modbus(f[1..<(totalLen - 4)])
        Self.putUInt16LE(&f, at: totalLen - 4, crc)
        f[totalLen - 2] = 0xAA; f[totalLen - 1] = 0x55

        let rm = modernDriver.ingestNotification(Data(f), into: &modernTel, now: Date(), uptime: 10.0)
        XCTAssertEqual(rm.validFrames, 1)
        XCTAssertEqual(modernTel.socPercent, 68)
        XCTAssertEqual(modernTel.packVoltageVolts ?? 0, 76.40, accuracy: 0.01)
        XCTAssertEqual(modernTel.currentAmps ?? 0, -15.2, accuracy: 0.05)
        XCTAssertEqual(modernTel.dischargePowerWatts ?? 0, 76.40 * 15.2, accuracy: 1.0)
        XCTAssertEqual(modernTel.mosfetTempC ?? 0, 33.0, accuracy: 0.1)
        XCTAssertEqual(modernTel.deltaCellMillivolts, 15)

        // Modern ANT regen / charging frame: raw negative current (-45 -> +4.5A charging, negative discharge power)
        Self.putInt16LE(&f, at: dyn + 40, -45)
        let regenCrc = BMSChecksum.crc16Modbus(f[1..<(totalLen - 4)])
        Self.putUInt16LE(&f, at: totalLen - 4, regenCrc)
        let rmRegen = modernDriver.ingestNotification(Data(f), into: &modernTel, now: Date(), uptime: 11.0)
        XCTAssertEqual(rmRegen.validFrames, 1)
        XCTAssertEqual(modernTel.currentAmps ?? 0, 4.5, accuracy: 0.05)
        XCTAssertEqual(modernTel.dischargePowerWatts ?? 0, -(76.40 * 4.5), accuracy: 1.0)

        // 2. Legacy ANT 140B AA 55 AA FF
        let legacyDriver = ANTBMSDriver()
        var legacyTel = BMSTelemetry()
        let lf = Self.makeLegacyANTFrame()

        let rl = legacyDriver.ingestNotification(lf, into: &legacyTel, now: Date(), uptime: 12.0)
        XCTAssertEqual(rl.validFrames, 1)
        XCTAssertEqual(legacyTel.socPercent, 41)
        XCTAssertEqual(legacyTel.packVoltageVolts ?? 0, 54.2, accuracy: 0.05)
        XCTAssertEqual(legacyTel.currentAmps ?? 0, -8.0, accuracy: 0.05)
        XCTAssertEqual(legacyTel.dischargePowerWatts ?? 0, 54.2 * 8.0, accuracy: 1.0)
        XCTAssertEqual(legacyTel.deltaCellMillivolts, 30)
        XCTAssertEqual(legacyTel.temperaturesC.last, -4)
    }

    func testANTEndpointsUseTheAdvertisedRolesAndKeepTheLegacyChannelFirst() {
        typealias Characteristic = BMSBLECharacteristic
        typealias Endpoints = BMSBLEEndpoints
        for profile in [ANTBMSDriver.bleProfileStatic, AutoDetectBMSDriver.bleProfileStatic] {
            for (first, second) in [("FFE2", "FFE3"), ("FFE4", "FFE5")] {
                let writer = Characteristic(uuid: first, canWrite: true, canNotify: false)
                let reader = Characteristic(uuid: second, canWrite: false, canNotify: true)
                XCTAssertEqual(profile.endpoints(forService: "FFE0", characteristics: [reader, writer]),
                               [Endpoints(write: 1, notify: 0)])
                let reverse = [Characteristic(uuid: first, canWrite: false, canNotify: true),
                               Characteristic(uuid: second, canWrite: true, canNotify: false)]
                XCTAssertEqual(profile.endpoints(forService: "FFE0", characteristics: reverse),
                               [Endpoints(write: 1, notify: 0)])
                let duplex = Characteristic(uuid: BMSChecksum.normalizeUUID(second).lowercased(),
                                            canWrite: true, canNotify: true)
                XCTAssertEqual(profile.endpoints(forService: BMSChecksum.normalizeUUID(first), characteristics: [duplex]),
                               [Endpoints(write: 0, notify: 0)])
                XCTAssertTrue(profile.endpoints(forService: first, characteristics: [reader]).isEmpty)
                XCTAssertTrue(profile.endpoints(forService: "180F", characteristics: [reader, writer]).isEmpty)
                let legacy = [Characteristic(uuid: "FFE1", canWrite: true, canNotify: false),
                              Characteristic(uuid: "FFE1", canWrite: false, canNotify: true)]
                XCTAssertEqual(profile.endpoints(forService: "FFE0", characteristics: legacy + [reader, writer]),
                               [Endpoints(write: 0, notify: 1), Endpoints(write: 3, notify: 2)])
            }
            let incomplete = [Characteristic(uuid: "FFE2", canWrite: true, canNotify: false),
                              Characteristic(uuid: "FFE5", canWrite: false, canNotify: true)]
            XCTAssertTrue(profile.endpoints(forService: "FFE0", characteristics: incomplete).isEmpty)
        }
        XCTAssertEqual(ANTBMSDriver.bleProfileStatic.allCandidateServiceUUIDs, ["FFE0", "FFE2", "FFE4", "FFF0", "FFF3"])
        let ffe2Preferred = AutoDetectBMSDriver().bleProfile(forDeviceNameHint: "BLUE-ANT")
        XCTAssertEqual(ffe2Preferred.allCandidateServiceUUIDs, ["FFE0", "FF00", "FFF0", "FFE2", "FFE4", "FFF3"])
        XCTAssertEqual(
            ffe2Preferred.endpoints(
                forService: "FFE0",
                characteristics: [
                    Characteristic(uuid: "FFE1", canWrite: true, canNotify: true),
                    Characteristic(uuid: "FFE2", canWrite: true, canNotify: false)
                ]
            ),
            [Endpoints(write: 1, notify: 0)]
        )
        XCTAssertTrue(
            ANTBMSDriver.bleProfileStatic.endpoints(
                forService: "FFE0",
                characteristics: [
                    Characteristic(uuid: "2A05", canWrite: false, canNotify: true),
                    Characteristic(uuid: "2B29", canWrite: true, canNotify: false)
                ]
            ).isEmpty
        )
        let anonymous = BLEDiscoveredDevice(id: "fixture", name: "", rssi: -58, advertisesNUS: false,
                                            advertisedServiceUUIDs: ["FFE4"])
        XCTAssertNil(BMSDriverRegistry.inferKind(for: anonymous))
        XCTAssertFalse(JikongBMSDriver.bleProfileStatic.allCandidateServiceUUIDs.contains("FFE4"))
    }

    func testANTFFF0AndFFF3AlternateChannelsAndExpandedNameMatching() {
        typealias Characteristic = BMSBLECharacteristic
        typealias Endpoints = BMSBLEEndpoints

        for profile in [ANTBMSDriver.bleProfileStatic, AutoDetectBMSDriver.bleProfileStatic] {
            // FFF0 service with FFF3/FFF4 in either direction or duplex
            let fff3Write = Characteristic(uuid: "FFF3", canWrite: true, canNotify: false)
            let fff4Notify = Characteristic(uuid: "FFF4", canWrite: false, canNotify: true)
            XCTAssertEqual(
                profile.endpoints(forService: "FFF0", characteristics: [fff4Notify, fff3Write]),
                [Endpoints(write: 1, notify: 0)]
            )
            let fff3Notify = Characteristic(uuid: "FFF3", canWrite: false, canNotify: true)
            let fff4Write = Characteristic(uuid: "FFF4", canWrite: true, canNotify: false)
            XCTAssertEqual(
                profile.endpoints(forService: "FFF0", characteristics: [fff3Notify, fff4Write]),
                [Endpoints(write: 1, notify: 0)]
            )
            let fff4Duplex = Characteristic(uuid: "FFF4", canWrite: true, canNotify: true)
            XCTAssertEqual(
                profile.endpoints(forService: "FFF3", characteristics: [fff4Duplex]),
                [Endpoints(write: 0, notify: 0)]
            )
            XCTAssertEqual(
                profile.endpoints(forService: "FFF3", characteristics: [fff3Write, fff4Notify]),
                [Endpoints(write: 0, notify: 1)]
            )
        }

        // AutoDetect keeps primary FFF1/FFF2 first on FFF0 and queues FFF3/FFF4 as fallback
        let fff0Combined = [
            Characteristic(uuid: "FFF1", canWrite: false, canNotify: true),
            Characteristic(uuid: "FFF2", canWrite: true, canNotify: false),
            Characteristic(uuid: "FFF3", canWrite: true, canNotify: false),
            Characteristic(uuid: "FFF4", canWrite: false, canNotify: true)
        ]
        XCTAssertEqual(
            AutoDetectBMSDriver.bleProfileStatic.endpoints(forService: "FFF0", characteristics: fff0Combined),
            [Endpoints(write: 1, notify: 0), Endpoints(write: 2, notify: 3)]
        )

        // Expanded ANT name matching (screen/new-protocol variants) while rejecting unrelated words
        XCTAssertTrue(ANTBMSDriver.looksLikeANTDeviceName("ANT-BLE24PHUB"))
        XCTAssertTrue(ANTBMSDriver.looksLikeANTDeviceName("ANT-24S100A"))
        XCTAssertTrue(ANTBMSDriver.looksLikeANTDeviceName("ANT24P"))
        XCTAssertTrue(ANTBMSDriver.looksLikeANTDeviceName("蚂蚁保护板"))
        XCTAssertFalse(ANTBMSDriver.looksLikeANTDeviceName("ANTENNA"))
        XCTAssertFalse(ANTBMSDriver.looksLikeANTDeviceName("PLANT-01"))
        XCTAssertFalse(ANTBMSDriver.looksLikeANTDeviceName(""))

        let antFFF0Device = BLEDiscoveredDevice(
            id: "ant-fff0",
            name: "ANT24S-BT",
            rssi: -62,
            advertisesNUS: false,
            advertisedServiceUUIDs: ["FFF0"]
        )
        XCTAssertEqual(BMSDriverRegistry.inferKind(for: antFFF0Device)?.kind, .ant)

        // AutoDetect on FFF0 with ANT name probes ANT first; unknown name on FFF0 still reaches ANT
        let autoNamed = AutoDetectBMSDriver()
        autoNamed.onConnected(deviceName: "ANT24S-BT", activeServiceUUID: "FFF0")
        XCTAssertEqual(autoNamed.initialHandshakeFrames(), [ANTBMSDriver.modernStatusCommand])

        let autoStandaloneFFF3 = AutoDetectBMSDriver()
        autoStandaloneFFF3.onConnected(deviceName: "", activeServiceUUID: "FFF3")
        XCTAssertEqual(autoStandaloneFFF3.initialHandshakeFrames(), [ANTBMSDriver.modernStatusCommand])

        let autoUnnamedFFF0 = AutoDetectBMSDriver()
        autoUnnamedFFF0.onConnected(deviceName: "CustomScreen", activeServiceUUID: "FFF0")
        var probedAnt = false
        for t in stride(from: 2.5, through: 14.0, by: 2.1) {
            let frames = autoUnnamedFFF0.nextPollFrames(
                uptime: t,
                connectedAtUptime: 0.0,
                lastValidFrameUptime: nil,
                lastPollUptime: t - 2.1,
                pollIntervalSec: 1.5
            )
            if frames.contains(ANTBMSDriver.modernStatusCommand) {
                probedAnt = true
                break
            }
        }
        XCTAssertTrue(probedAnt, "AutoDetect on FFF0 must probe ANT even when device name was renamed")
        var tel = BMSTelemetry()
        let res = autoUnnamedFFF0.ingestNotification(Self.makeLegacyANTFrame(), into: &tel, now: Date(), uptime: 15.0)
        XCTAssertEqual(res.validFrames, 1)
        XCTAssertEqual(tel.detectedKind, .ant)
        XCTAssertEqual(tel.socPercent, 41)
    }

    func testANTFragmentStartingWithHeaderBytesPreservesThePendingStatusFrame() {
        var frame = Self.makeLegacyANTFrame()
        frame.replaceSubrange(20..<24, with: [0xaa, 0x55, 0xaa, 0xff])
        let sum = frame[4..<138].reduce(UInt16(0)) { $0 &+ UInt16($1) }
        frame[138] = UInt8(sum >> 8)
        frame[139] = UInt8(truncatingIfNeeded: sum)
        let driver = ANTBMSDriver()
        var telemetry = BMSTelemetry()
        XCTAssertEqual(driver.ingestNotification(frame.prefix(20), into: &telemetry, now: Date(), uptime: 1).validFrames, 0)
        XCTAssertEqual(driver.ingestNotification(frame.dropFirst(20), into: &telemetry, now: Date(), uptime: 2).validFrames, 1)
        XCTAssertEqual(telemetry.socPercent, 41)
    }

    func testDedicatedANTServicesRequireAnActualStatusFrameInAutoMode() {
        for service in ["FFE2", "FFE4"] {
            let driver = AutoDetectBMSDriver()
            driver.onConnected(deviceName: "", activeServiceUUID: service)
            XCTAssertEqual(driver.initialHandshakeFrames(), [ANTBMSDriver.modernStatusCommand])
            let poll = driver.nextPollFrames(uptime: 103, connectedAtUptime: 100, lastValidFrameUptime: nil,
                                             lastPollUptime: 100, pollIntervalSec: 1)
            XCTAssertEqual(poll, [ANTBMSDriver.legacyStatusCommand])
            var telemetry = BMSTelemetry()
            var bad = Self.makeLegacyANTFrame()
            bad[50] ^= 1
            let ignored = driver.ingestNotification(ANTBMSDriver.modernStatusCommand + bad, into: &telemetry, now: Date(), uptime: 104)
            XCTAssertEqual(ignored.validFrames, 0)
            XCTAssertNil(telemetry.socPercent)

            let frame = Self.makeLegacyANTFrame()
            for byte in frame { _ = driver.ingestNotification(Data([byte]), into: &telemetry, now: Date(), uptime: 105) }
            XCTAssertEqual(telemetry.detectedKind, .ant)
            XCTAssertEqual(telemetry.cellVoltagesVolts, [3.38, 3.39, 3.4, 3.41])
            XCTAssertEqual(telemetry.temperaturesC.last, -4)
        }
    }

    func testSilentANTChannelAdvancesOnceAndAWorkingChannelReconnectsOnDataLoss() {
        let transport = MockBMSBLETransport()
        let lock = NSLock()
        var now = 100.0
        let client = SmartBMSBLEClient(transport: transport,
            timing: .init(watchdogTickSec: 0.05, staleFrameMinTimeoutSec: 5, writeModeFlipTimeoutSec: 2,
                          reconnectBaseDelaySec: 5, reconnectMaxDelaySec: 5),
            uptimeProvider: { lock.withLock { now } })
        let flipped = expectation(description: "write mode flipped on silent channel")
        let advanced = expectation(description: "silent channel advanced")
        let reconnect = expectation(description: "lost confirmed data triggers normal reconnect")
        var didObserveFlip = false
        transport.onWriteHook = { _, preferWithResp in
            if preferWithResp && !didObserveFlip {
                didObserveFlip = true
                flipped.fulfill()
            }
        }
        transport.onTryNextReadChannel = { [weak transport] in
            guard let transport else { return false }
            transport.clearRecordedWrites()
            transport.onConnected?("ANT-BLE", transport.simulatedDeviceID, "FFE4")
            advanced.fulfill()
            return true
        }
        client.onStateChanged = { state in
            if case .reconnecting = state { reconnect.fulfill() }
        }
        client.connect(config: BMSConfig(enabled: true, kind: .ant, deviceNameHint: "ANT-BLE", pollIntervalSec: 1))
        client.syncBarrier()
        client.syncBarrier()
        transport.simulateNotification(ANTBMSDriver.modernStatusCommand)
        client.syncBarrier()
        XCTAssertEqual(client.frameStats.valid, 0)
        lock.withLock { now = 103 }
        wait(for: [flipped], timeout: 2)
        lock.withLock { now = 110 }
        wait(for: [advanced], timeout: 2)
        client.syncBarrier()
        XCTAssertEqual(transport.writtenModes.first, false, "Next read channel must reset to default writeWithoutResponse first")
        transport.simulateNotification(Self.makeLegacyANTFrame())
        client.syncBarrier()
        XCTAssertEqual(transport.connectCount, 1)
        XCTAssertEqual(client.telemetry.socPercent, 41)
        XCTAssertEqual(client.frameStats.valid, 1)
        lock.withLock { now = 120 }
        wait(for: [reconnect], timeout: 2)
        client.syncBarrier()
        XCTAssertNil(client.telemetry.socPercent)
        client.disconnect()
        client.syncBarrier()
    }

    func testDalyD2_81_AndClassicA5Decoding() {
        // 1. Daly Modbus 0xD2
        let d2Driver = DalyBMSDriver()
        var d2Tel = BMSTelemetry()
        var f = [UInt8](repeating: 0, count: 129)
        f[0] = 0xD2; f[1] = 0x03; f[2] = 124
        Self.putUInt16BE(&f, at: 3, 4127)
        Self.putUInt16BE(&f, at: 5, 4137)
        Self.putUInt16BE(&f, at: 3 + 64, 62) // 22°C
        Self.putUInt16BE(&f, at: 3 + 80, 745) // 74.5V
        Self.putUInt16BE(&f, at: 3 + 82, 29850) // -15.0A discharging
        Self.putUInt16BE(&f, at: 3 + 84, 865) // 86.5% -> 87%
        Self.putUInt16BE(&f, at: 3 + 96, 432) // 43.2Ah
        Self.putUInt16BE(&f, at: 3 + 98, 2)
        Self.putUInt16BE(&f, at: 3 + 100, 1)
        Self.putUInt16BE(&f, at: 3 + 102, 57)
        Self.putUInt16BE(&f, at: 3 + 106, 1)
        Self.putUInt16BE(&f, at: 3 + 108, 1)
        Self.putUInt16BE(&f, at: 3 + 112, 10)
        let crc = BMSChecksum.crc16Modbus(f[0..<127])
        Self.putUInt16LE(&f, at: 127, crc)

        let rd2 = d2Driver.ingestNotification(Data(f), into: &d2Tel, now: Date(), uptime: 10.0)
        XCTAssertEqual(rd2.validFrames, 1)
        XCTAssertEqual(d2Tel.socPercent, 87)
        XCTAssertEqual(d2Tel.packVoltageVolts ?? 0, 74.5, accuracy: 0.05)
        XCTAssertEqual(d2Tel.currentAmps ?? 0, -15.0, accuracy: 0.05)
        XCTAssertEqual(d2Tel.cycleCount, 57)

        // 2. Daly Modbus 0x81 (reply 0x51)
        let d81Driver = DalyBMSDriver()
        var d81Tel = BMSTelemetry()
        var f81 = [UInt8](repeating: 0, count: 133)
        f81[0] = 0x51; f81[1] = 0x03; f81[2] = 128
        Self.putUInt16BE(&f81, at: 3 + 112, 650)   // 65.0V
        Self.putUInt16BE(&f81, at: 3 + 114, 29920) // -8.0A
        Self.putUInt16BE(&f81, at: 3 + 116, 512)   // 51.2% -> 51%
        Self.putUInt16BE(&f81, at: 3 + 120, 16)
        let crc81 = BMSChecksum.crc16Modbus(f81[0..<131])
        Self.putUInt16LE(&f81, at: 131, crc81)
        let r81 = d81Driver.ingestNotification(Data(f81), into: &d81Tel, now: Date(), uptime: 11.0)
        XCTAssertEqual(r81.validFrames, 1)
        XCTAssertEqual(d81Tel.socPercent, 51)
        XCTAssertEqual(d81Tel.packVoltageVolts ?? 0, 65.0, accuracy: 0.05)
        XCTAssertEqual(d81Tel.currentAmps ?? 0, -8.0, accuracy: 0.05)

        // 3. Daly Classic 0xA5
        let a5Driver = DalyBMSDriver()
        var a5Tel = BMSTelemetry()
        var fa5 = [UInt8](repeating: 0, count: 13)
        fa5[0] = 0xA5; fa5[1] = 0x01; fa5[2] = 0x90; fa5[3] = 0x08
        Self.putUInt16BE(&fa5, at: 4, 524)   // 52.4V
        Self.putUInt16BE(&fa5, at: 8, 29900) // -10.0A
        Self.putUInt16BE(&fa5, at: 10, 640)  // 64.0%
        fa5[12] = BMSChecksum.sum8(fa5[0..<12])
        let ra5 = a5Driver.ingestNotification(Data(fa5), into: &a5Tel, now: Date(), uptime: 12.0)
        XCTAssertEqual(ra5.validFrames, 1)
        XCTAssertEqual(a5Tel.socPercent, 64)
        XCTAssertEqual(a5Tel.packVoltageVolts ?? 0, 52.4, accuracy: 0.05)
        XCTAssertEqual(a5Tel.currentAmps ?? 0, -10.0, accuracy: 0.05)
    }

    func testTianPowerDecoding() {
        let driver = TianPowerBMSDriver()
        var tel = BMSTelemetry()
        var f83 = [UInt8](repeating: 0, count: 20)
        f83[0] = 0x55; f83[2] = 0x83; f83[19] = 0xAA
        Self.putUInt16BE(&f83, at: 3, 92)    // 92%
        Self.putUInt16BE(&f83, at: 5, 5340)  // 53.40V
        Self.putInt16BE(&f83, at: 9, 240)    // 24.0C
        Self.putInt16BE(&f83, at: 11, 315)   // 31.5C MOS
        Self.putInt16BE(&f83, at: 13, -1200) // -12.0A
        let r83 = driver.ingestNotification(Data(f83), into: &tel, now: Date(), uptime: 1.0)
        XCTAssertEqual(r83.validFrames, 1)
        XCTAssertEqual(tel.socPercent, 92)
        XCTAssertEqual(tel.packVoltageVolts ?? 0, 53.40, accuracy: 0.01)
        XCTAssertEqual(tel.currentAmps ?? 0, -12.0, accuracy: 0.01)
        XCTAssertEqual(tel.mosfetTempC ?? 0, 31.5, accuracy: 0.1)
    }

    func testAutoDetectRenamedBMSAndClientWriteModeFallbackReadOnlyAudit() {
        // 1. Advertisement inference via manufacturer ID (JK 0x0B65) even with custom name
        let renamedJK = BLEDiscoveredDevice(
            id: "UUID-1",
            name: "我的72V电池",
            rssi: -58,
            advertisesNUS: false,
            advertisedServiceUUIDs: ["FFE0"],
            manufacturerIDs: [0x0B65]
        )
        XCTAssertEqual(BMSDriverRegistry.inferKind(for: renamedJK)?.kind, .jikong)

        // 2. Client write-mode auto-fallback + AutoDetect locking onto JBD on FF00 + Read-Only audit
        let transport = MockBMSBLETransport()
        transport.simulatedDeviceName = "MyRenamedPack"
        transport.simulatedServiceUUID = "FF00"

        var nowSec: TimeInterval = 100.0
        let client = SmartBMSBLEClient(
            transport: transport,
            timing: SmartBMSBLEClient.TimingConfig(
                watchdogTickSec: 0.05,
                staleFrameMinTimeoutSec: 5.0,
                writeModeFlipTimeoutSec: 0.2,
                reconnectBaseDelaySec: 0.1,
                reconnectMaxDelaySec: 0.3
            ),
            uptimeProvider: { nowSec }
        )

        var replyCount = 0
        transport.onWriteHook = { frame, preferWithResp in
            // Only respond once write mode flipped to writeWithResponse (simulating picky BLE bridge)
            if preferWithResp && frame == JBDBMSDriver.basicInfoCommand {
                replyCount += 1
                let rsp = Self.makeJBDBasicFrame(
                    voltageCentiV: 7620,
                    currentRaw: -1000,
                    remainingRaw: 3000,
                    designRaw: 3600,
                    cycles: 15,
                    soc: 83,
                    cellCount: 20,
                    tempsC: [25.0]
                )
                transport.simulateNotification(rsp)
            }
        }

        let cfg = BMSConfig(enabled: true, kind: .auto, deviceNameHint: "MyRenamedPack", pollIntervalSec: 1.5)
        client.connect(config: cfg)
        client.syncBarrier()
        client.syncBarrier()
        XCTAssertTrue(client.state.isConnected)
        XCTAssertEqual(transport.writtenModes.first, false)

        // Advance clock past writeModeFlipTimeoutSec so watchdog flips write mode
        nowSec += 0.35
        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline && client.telemetry.socPercent == nil {
            Thread.sleep(forTimeInterval: 0.02)
        }
        client.syncBarrier()

        XCTAssertGreaterThanOrEqual(replyCount, 1)
        XCTAssertTrue(transport.writtenModes.contains(true), "Client must auto-flip write mode on silent initial handshake")
        XCTAssertEqual(client.telemetry.socPercent, 83)
        XCTAssertEqual(client.telemetry.detectedKind, .jbd)

        // Strict Read-Only Audit: every frame written to BLE must be in known read-only whitelist
        let readOnlyWhitelist: Set<Data> = [
            JikongBMSDriver.deviceInfoCommand,
            JikongBMSDriver.cellInfoCommand,
            JBDBMSDriver.basicInfoCommand,
            JBDBMSDriver.cellVoltagesCommand,
            ANTBMSDriver.modernStatusCommand,
            ANTBMSDriver.legacyStatusCommand,
            DalyBMSDriver.modbusD2Command,
            DalyBMSDriver.modbus81Command,
            DalyBMSDriver.classicA5Command,
            TianPowerBMSDriver.statusCommand,
            TianPowerBMSDriver.capacityCommand,
            YanyangBMSDriver.packCommand,
            YanyangBMSDriver.socTempCapCommand,
            YanyangBMSDriver.tempsOnlyCommand,
            YanyangBMSDriver.capSocOnlyCommand,
            YanyangBMSDriver.statusFaultCommand,
            YanyangBMSDriver.runStateOnlyCommand,
            YanyangBMSDriver.warningsOnlyCommand,
            YanyangBMSDriver.balancingCommand,
            YanyangBMSDriver.hwTypeCommand
        ]
        XCTAssertFalse(transport.writtenFrames.isEmpty)
        for frame in transport.writtenFrames {
            XCTAssertTrue(readOnlyWhitelist.contains(frame), "Forbidden non-read-only frame emitted to BMS!")
        }

        client.disconnect()
        client.syncBarrier()
    }

    func testBatteryResolverArbiterAndThemePresentationWithSmartBMS() {
        let resolver = BatteryTelemetryResolver(bmsStaleTimeoutSec: 15.0)
        var bms = BMSTelemetry()
        bms.socPercent = 82
        bms.packVoltageVolts = 76.4
        bms.currentAmps = -18.5
        bms.detectedKind = .jikong
        bms.detectedProtocolLabel = "极空 JK02 (32S)"
        bms.lastUpdatedUptime = 100.0
        bms.refreshDerivedMetrics()

        let xh = XiaohaBatteryReading(percent: 75, devicePrefix: "HBB01", rawName: "HBB01SOC075", deviceID: "X1", rssi: -60, observedUptime: 100.0)
        let batCfg = BatterySettingsConfig(xiaohaEnabled: true)

        // 1. Fresh Smart BMS takes top priority over Xiaoha & Vehicle BLE
        let resFresh = resolver.resolve(
            isDemoMode: false,
            demoPercent: nil,
            demoVoltage: nil,
            bleConnected: true,
            bleBatteryPercent: 60,
            bleVoltageVolts: 75.0,
            blePowerWatts: 900,
            xiaohaReading: xh,
            config: batCfg,
            uptime: 105.0,
            bmsEnabled: true,
            bmsConnected: true,
            bmsTelemetry: bms,
            bmsDeviceName: "JK-72V"
        )
        XCTAssertEqual(resFresh.sourceKind, .smartBMS)
        XCTAssertEqual(resFresh.percent, 82)
        XCTAssertEqual(resFresh.voltageVolts ?? 0, 76.4, accuracy: 0.01)
        XCTAssertFalse(resFresh.isEstimated)

        // 2. Theme presentation displays BMS tag cleanly
        let snap = TelemetrySnapshot(
            vehicleBatteryPercent: resFresh.percent,
            vehicleBatteryVoltage: resFresh.voltageVolts,
            batterySourceKind: resFresh.sourceKind,
            batteryIsEstimated: resFresh.isEstimated
        )
        let pres = resolveBatteryPresentation(s: snap)
        XCTAssertEqual(pres.tag, "BMS")
        XCTAssertEqual(pres.compactLabel, "BMS 82%")
        XCTAssertEqual(pres.voltageText, "76.4V")

        // 3. Stale Smart BMS (> 15s) gracefully falls back to Xiaoha
        let resStale = resolver.resolve(
            isDemoMode: false,
            demoPercent: nil,
            demoVoltage: nil,
            bleConnected: false,
            bleBatteryPercent: nil,
            bleVoltageVolts: nil,
            blePowerWatts: nil,
            xiaohaReading: xh,
            config: batCfg,
            uptime: 125.0,
            bmsEnabled: true,
            bmsConnected: true,
            bmsTelemetry: bms,
            bmsDeviceName: "JK-72V"
        )
        XCTAssertEqual(resStale.sourceKind, .xiaohaBLE)
        XCTAssertEqual(resStale.percent, 75)

        // 4. Power fallback in TelemetrySourceArbiter
        var hist: [Double] = []
        var lastHist: TimeInterval = 0
        let arbNoVeh = TelemetrySourceArbiter.merge(
            baseGpsSnapshot: TelemetrySnapshot(),
            nowUptime: 105.0,
            preferNinebotBLE: true,
            ninebotConnected: false,
            ninebotTelemetry: VehicleBLETelemetry(),
            ninebotSpeedHz: 0,
            controllerEnabled: false,
            useControllerSpeed: true,
            controllerConnected: false,
            controllerTelemetry: ExternalControllerTelemetry(),
            controllerSpeedHz: 0,
            bmsPowerFallbackWatts: bms.dischargePowerWatts,
            speedHistory: &hist,
            lastHistoryUptime: &lastHist
        )
        XCTAssertEqual(arbNoVeh.snapshot.vehiclePowerWatts ?? 0, 76.4 * 18.5, accuracy: 1.0)

        var ctrlTel = ExternalControllerTelemetry()
        ctrlTel.powerWatts = 2400.0
        let arbWithCtrl = TelemetrySourceArbiter.merge(
            baseGpsSnapshot: TelemetrySnapshot(),
            nowUptime: 105.0,
            preferNinebotBLE: true,
            ninebotConnected: false,
            ninebotTelemetry: VehicleBLETelemetry(),
            ninebotSpeedHz: 0,
            controllerEnabled: true,
            useControllerSpeed: true,
            controllerConnected: true,
            controllerTelemetry: ctrlTel,
            controllerSpeedHz: 5.0,
            bmsPowerFallbackWatts: bms.dischargePowerWatts,
            speedHistory: &hist,
            lastHistoryUptime: &lastHist
        )
        XCTAssertEqual(arbWithCtrl.snapshot.vehiclePowerWatts ?? 0, 2400.0, accuracy: 0.1)
    }

    func testCurrentPolarityInversionLiveToggleWithoutDoubleFlip() {
        let transport = MockBMSBLETransport()
        transport.simulatedDeviceName = "JBD-Pack"
        transport.simulatedServiceUUID = "FF00"
        let client = SmartBMSBLEClient(
            transport: transport,
            timing: .init(watchdogTickSec: 0.1, staleFrameMinTimeoutSec: 5.0, writeModeFlipTimeoutSec: 1.0, reconnectBaseDelaySec: 0.2, reconnectMaxDelaySec: 1.0),
            uptimeProvider: { 100.0 }
        )

        var cfg = BMSConfig(
            enabled: true,
            kind: .jbd,
            deviceNameHint: "JBD-Pack",
            preferredDeviceID: "JBD-1",
            invertCurrentDirection: true
        )
        client.connect(config: cfg)
        client.syncBarrier()
        client.syncBarrier()

        // JBD basic frame with -10.0A raw -> inverted to +10.0A (negative discharge power)
        let basic = Self.makeJBDBasicFrame(
            voltageCentiV: 7200,
            currentRaw: -1000,
            remainingRaw: 2500,
            designRaw: 3000,
            cycles: 10,
            soc: 83,
            cellCount: 4,
            tempsC: [25.0]
        )
        transport.simulateNotification(basic)
        client.syncBarrier()
        XCTAssertEqual(client.telemetry.currentAmps ?? 0, 10.0, accuracy: 0.05)
        XCTAssertEqual(client.telemetry.dischargePowerWatts ?? 0, -720.0, accuracy: 1.0)

        // Follow-up JBD 0x04 cell frame (no current field) must NOT double-invert current!
        let cells = Self.makeJBDCellsFrame(cellsMv: [3600, 3605, 3598, 3602])
        transport.simulateNotification(cells)
        client.syncBarrier()
        XCTAssertEqual(client.telemetry.currentAmps ?? 0, 10.0, accuracy: 0.05)
        XCTAssertEqual(client.telemetry.dischargePowerWatts ?? 0, -720.0, accuracy: 1.0)

        // Live toggle off via updateConfig immediately flips back without reconnecting
        cfg.invertCurrentDirection = false
        client.updateConfig(cfg)
        client.syncBarrier()
        XCTAssertEqual(client.telemetry.currentAmps ?? 0, -10.0, accuracy: 0.05)
        XCTAssertEqual(client.telemetry.dischargePowerWatts ?? 0, 720.0, accuracy: 1.0)
        XCTAssertEqual(client.telemetry.peakPowerWatts, 720.0, accuracy: 1.0)

        // Session peak power & regen persist across lower follow-up frames, propagate via arbiter, and reset on resetTripPeaks()
        let lowDraw = Self.makeJBDBasicFrame(
            voltageCentiV: 7200,
            currentRaw: -200, // -2.0A -> 144W
            remainingRaw: 2490,
            designRaw: 3000,
            cycles: 10,
            soc: 82,
            cellCount: 4,
            tempsC: [25.0]
        )
        transport.simulateNotification(lowDraw)
        client.syncBarrier()
        XCTAssertEqual(client.telemetry.dischargePowerWatts ?? 0, 144.0, accuracy: 1.0)
        XCTAssertEqual(client.telemetry.peakPowerWatts, 720.0, accuracy: 1.0)

        let regenFrame = Self.makeJBDBasicFrame(
            voltageCentiV: 7200,
            currentRaw: 400, // +4.0A charging/regen -> -288W
            remainingRaw: 2490,
            designRaw: 3000,
            cycles: 10,
            soc: 82,
            cellCount: 4,
            tempsC: [25.0]
        )
        transport.simulateNotification(regenFrame)
        client.syncBarrier()
        XCTAssertEqual(client.telemetry.peakPowerWatts, 720.0, accuracy: 1.0)
        XCTAssertEqual(client.telemetry.peakRegenWatts, -288.0, accuracy: 1.0)

        var hist: [Double] = []
        var lastHist: TimeInterval = 0
        let arb = TelemetrySourceArbiter.merge(
            baseGpsSnapshot: TelemetrySnapshot(),
            nowUptime: 105.0,
            preferNinebotBLE: true,
            ninebotConnected: false,
            ninebotTelemetry: VehicleBLETelemetry(),
            ninebotSpeedHz: 0,
            controllerEnabled: false,
            useControllerSpeed: true,
            controllerConnected: false,
            controllerTelemetry: ExternalControllerTelemetry(),
            controllerSpeedHz: 0,
            bmsPowerFallbackWatts: client.telemetry.dischargePowerWatts,
            bmsPeakPowerWatts: client.telemetry.peakPowerWatts,
            bmsPeakRegenWatts: client.telemetry.peakRegenWatts,
            speedHistory: &hist,
            lastHistoryUptime: &lastHist
        )
        XCTAssertEqual(arb.snapshot.peakPowerWatts, 720.0, accuracy: 1.0)
        XCTAssertEqual(arb.snapshot.peakRegenWatts, -288.0, accuracy: 1.0)

        let pfx = PowerFXState()
        let rPeak = computePowerReading(state: pfx, s: arb.snapshot)
        XCTAssertEqual(rPeak.outputScale, 800.0, accuracy: 0.1)
        XCTAssertEqual(rPeak.regenScale, 300.0, accuracy: 0.1)

        client.resetTripPeaks()
        client.syncBarrier()
        XCTAssertEqual(client.telemetry.peakPowerWatts, 0.0, accuracy: 0.01)
        XCTAssertEqual(client.telemetry.peakRegenWatts, 0.0, accuracy: 0.01)

        client.disconnect()
        client.syncBarrier()
    }

    private static func makeYanyangModbusReply(payload: [UInt8], slaveID: UInt8 = 0x01) -> Data {
        var frame: [UInt8] = [slaveID, 0x03, UInt8(payload.count)]
        frame.append(contentsOf: payload)
        let crc = BMSChecksum.crc16Modbus(frame[...])
        frame.append(UInt8(crc & 0xFF))
        frame.append(UInt8((crc >> 8) & 0xFF))
        return Data(frame)
    }

    private static func makeYanyangModbusException(code: UInt8, slaveID: UInt8 = 0x01) -> Data {
        var frame: [UInt8] = [slaveID, 0x83, code]
        let crc = BMSChecksum.crc16Modbus(frame[...])
        frame.append(UInt8(crc & 0xFF))
        frame.append(UInt8((crc >> 8) & 0xFF))
        return Data(frame)
    }

    private static func makeYanyangPackReply(
        cellCount: UInt8,
        batteryType: UInt8 = 0,
        voltageMv: UInt32,
        rawCurrentCentiADischargePos: Int32,
        powerW: UInt16 = 0
    ) -> Data {
        var p = [UInt8](repeating: 0, count: 12)
        p[0] = cellCount
        p[1] = batteryType
        putUInt32LE(&p, at: 2, voltageMv)
        putInt32LE(&p, at: 6, rawCurrentCentiADischargePos)
        putUInt16LE(&p, at: 10, powerW)
        return makeYanyangModbusReply(payload: p)
    }

    private static func makeYanyangSocTempCapReply(
        balTempC: Int,
        mosTempC: Int,
        temp1C: Int,
        temp2C: Int,
        designDeciAh: UInt16,
        actualDeciAh: UInt16,
        soc: UInt8,
        soh: UInt8 = 99
    ) -> Data {
        var p = [UInt8](repeating: 0, count: 18)
        p[0] = UInt8(clamping: balTempC + 40)
        p[1] = UInt8(clamping: mosTempC + 40)
        p[2] = UInt8(clamping: temp2C + 40)
        p[3] = UInt8(clamping: temp1C + 40)
        putUInt16LE(&p, at: 12, designDeciAh)
        putUInt16LE(&p, at: 14, actualDeciAh)
        p[16] = soc
        p[17] = soh
        return makeYanyangModbusReply(payload: p)
    }

    private static func makeYanyangCellsReply(cellsMv: [UInt16]) -> Data {
        var p = [UInt8](repeating: 0, count: cellsMv.count * 2)
        for (idx, mv) in cellsMv.enumerated() {
            putUInt16LE(&p, at: idx * 2, mv)
        }
        return makeYanyangModbusReply(payload: p)
    }

    private static func makeYanyangStatusFaultReply(runState1: UInt32, warnings: UInt32) -> Data {
        var p = [UInt8](repeating: 0, count: 12)
        putUInt32LE(&p, at: 0, runState1)
        putUInt32LE(&p, at: 8, warnings)
        return makeYanyangModbusReply(payload: p)
    }

    func testYanyangReadOnlyIdleCellDispatchAndExceptionBackoff() {
        let driver = YanyangBMSDriver()
        let pack = Self.makeYanyangPackReply(cellCount: 20, voltageMv: 76_000, rawCurrentCentiADischargePos: 400)
        let cells = YanyangBMSDriver.makeCellsCommand(cellCount: 20)
        let soc = Self.makeYanyangSocTempCapReply(balTempC: 30, mosTempC: 30, temp1C: 26, temp2C: 28,
                                                designDeciAh: 400, actualDeciAh: 336, soc: 84)
        var telemetry = BMSTelemetry()
        var lastSent = 0.0
        func poll(_ time: TimeInterval) -> [Data] {
            let frames = driver.nextPollFrames(uptime: time, connectedAtUptime: 0,
                                               lastValidFrameUptime: telemetry.lastUpdatedUptime,
                                               lastPollUptime: lastSent, pollIntervalSec: 1)
            if !frames.isEmpty { lastSent = time }
            return frames
        }
        func reply(_ frame: Data, delay: TimeInterval = 0.1) {
            let time = lastSent + delay
            _ = driver.ingestNotification(frame, into: &telemetry, now: Date(timeIntervalSince1970: time), uptime: time)
        }
        XCTAssertEqual(driver.initialHandshakeFrames(), [YanyangBMSDriver.packCommand])
        reply(pack)
        XCTAssertEqual(poll(0.5), [YanyangBMSDriver.socTempCapCommand])
        reply(soc)
        XCTAssertEqual(poll(1), [cells])
        reply(Self.makeYanyangCellsReply(cellsMv: [UInt16](repeating: 3800, count: 20)))
        XCTAssertEqual(poll(1.5), [YanyangBMSDriver.statusFaultCommand])
        reply(Self.makeYanyangStatusFaultReply(runState1: 0, warnings: 0))
        XCTAssertEqual(poll(2), [YanyangBMSDriver.balancingCommand])
        reply(Self.makeYanyangModbusReply(payload: [0, 0, 0, 0]))
        XCTAssertEqual(poll(2.5), [YanyangBMSDriver.hwTypeCommand])
        var model = [UInt8](repeating: 0, count: 26)
        model.replaceSubrange(0..<13, with: "YY-BCU20S100A".utf8)
        reply(Self.makeYanyangModbusReply(payload: model))
        XCTAssertEqual(poll(3), [YanyangBMSDriver.packCommand])
        XCTAssertTrue(poll(3.2).isEmpty)
        reply(pack, delay: 0.25)
        XCTAssertEqual(poll(3.5), [cells])
        reply(Self.makeYanyangModbusException(code: 0x02))
        XCTAssertEqual(poll(4), [YanyangBMSDriver.packCommand])
        reply(pack)
        XCTAssertEqual(poll(4.65), [YanyangBMSDriver.socTempCapCommand])
        reply(soc)
        XCTAssertEqual(poll(5.5), [YanyangBMSDriver.packCommand])
        reply(pack)
        XCTAssertTrue(poll(5.9).isEmpty)
        XCTAssertEqual(poll(8.3), [YanyangBMSDriver.packCommand])
        reply(pack)
        XCTAssertEqual(poll(8.6), [cells])
    }

    func testYanyangCellTimestampRequiresCompleteFreshFrame() {
        let driver = YanyangBMSDriver()
        var telemetry = BMSTelemetry()
        let base = 1_800_000_000.25
        func feed(_ data: Data, at time: TimeInterval) {
            _ = driver.ingestNotification(data, into: &telemetry,
                                          now: Date(timeIntervalSince1970: base + time), uptime: time)
        }
        let pack = Self.makeYanyangPackReply(cellCount: 20, voltageMv: 76_000, rawCurrentCentiADischargePos: 400)
        var values = [UInt16](repeating: 3800, count: 20)
        values[0] = 3860
        let cells = Self.makeYanyangCellsReply(cellsMv: values)
        feed(pack, at: 1)
        XCTAssertNil(telemetry.cellDeltaSampleTimestamp)
        feed(cells.prefix(20), at: 2)
        XCTAssertNil(telemetry.cellDeltaSampleTimestamp)
        feed(cells.dropFirst(20), at: 3)
        XCTAssertEqual(telemetry.cellDeltaSampleTimestamp, base + 3)
        XCTAssertEqual(telemetry.powerUpdatedUptime, 1)
        feed(pack, at: 4)
        values[0] = 0
        feed(Self.makeYanyangCellsReply(cellsMv: values), at: 5)
        var corrupt = cells
        corrupt[3] ^= 1
        feed(corrupt, at: 6)
        XCTAssertEqual(telemetry.cellDeltaSampleTimestamp, base + 3)
        XCTAssertEqual(telemetry.deltaCellMillivolts, 60)
        feed(cells, at: 7)
        XCTAssertEqual(telemetry.cellDeltaSampleTimestamp, base + 7)
        XCTAssertEqual(telemetry.powerUpdatedUptime, 4)
        telemetry.clearLiveReadings()
        XCTAssertNil(telemetry.cellDeltaSampleTimestamp)
    }

    func testYanyangDecodingPollingAndExceptionFallback() {
        // 1. Profile & advertisement inference (FFE2 write priority, zero interference with JK/ANT)
        XCTAssertEqual(YanyangBMSDriver.bleProfileStatic.preferredWriteUUIDs.first, "FFE2")
        let yyNamed = BLEDiscoveredDevice(
            id: "UUID-YY-1",
            name: "YY-BCU20S100A",
            rssi: -55,
            advertisesNUS: false,
            advertisedServiceUUIDs: ["FFE0"]
        )
        XCTAssertEqual(BMSDriverRegistry.inferKind(for: yyNamed)?.kind, .yanyang)
        XCTAssertGreaterThanOrEqual(BMSDriverRegistry.inferKind(for: yyNamed)?.score ?? 0, 100)

        let yyChinese = BLEDiscoveredDevice(
            id: "UUID-YY-2",
            name: "彦阳BMS-72V",
            rssi: -60,
            advertisesNUS: false,
            advertisedServiceUUIDs: ["FFE0"]
        )
        XCTAssertEqual(BMSDriverRegistry.inferKind(for: yyChinese)?.kind, .yanyang)

        let yyDxBt24Mac = BLEDiscoveredDevice(
            id: "48:87:2D:11:22:33",
            name: "MyScooterPack",
            rssi: -62,
            advertisesNUS: false,
            advertisedServiceUUIDs: ["FFE0"]
        )
        XCTAssertEqual(BMSDriverRegistry.inferKind(for: yyDxBt24Mac)?.kind, .yanyang)

        // 2. Full sequential polling flow: pack -> socTempCap -> 20S fragmented cells -> statusFault -> balancing -> hwType
        let driver = YanyangBMSDriver()
        var tel = BMSTelemetry()

        let hs = driver.initialHandshakeFrames()
        XCTAssertEqual(hs, [YanyangBMSDriver.packCommand])

        // Feed leading noise + corrupt CRC frame + authentic pack frame (20S, 76.420V, +18.50A discharge raw)
        var noisy = Data([0xAA, 0xBB, 0x01, 0x03, 0x04, 0x00, 0x00, 0x00, 0x00, 0xFF, 0xFF])
        noisy.append(Self.makeYanyangPackReply(cellCount: 20, voltageMv: 76_420, rawCurrentCentiADischargePos: 1850, powerW: 1414))
        let rPack = driver.ingestNotification(noisy, into: &tel, now: Date(), uptime: 1.0)
        XCTAssertEqual(rPack.validFrames, 1)
        XCTAssertTrue(rPack.telemetryUpdated)
        XCTAssertEqual(rPack.detectedKind, .yanyang)
        XCTAssertEqual(tel.cellCount, 20)
        XCTAssertEqual(tel.packVoltageVolts ?? 0, 76.42, accuracy: 0.005)
        XCTAssertEqual(tel.currentAmps ?? 0, -18.5, accuracy: 0.01)
        XCTAssertEqual(tel.dischargePowerWatts ?? 0, 76.42 * 18.5, accuracy: 1.0)

        // Step 2: socTempCap (112..120)
        let f2 = driver.nextPollFrames(uptime: 1.5, connectedAtUptime: 0.0, lastValidFrameUptime: 1.0, lastPollUptime: 0.0, pollIntervalSec: 3.0)
        XCTAssertEqual(f2, [YanyangBMSDriver.socTempCapCommand])
        let rSoc = driver.ingestNotification(
            Self.makeYanyangSocTempCapReply(balTempC: 32, mosTempC: 39, temp1C: 26, temp2C: 28, designDeciAh: 400, actualDeciAh: 336, soc: 84, soh: 98),
            into: &tel,
            now: Date(),
            uptime: 1.6
        )
        XCTAssertEqual(rSoc.validFrames, 1)
        XCTAssertEqual(tel.socPercent, 84)
        XCTAssertEqual(tel.mosfetTempC ?? 0, 39.0, accuracy: 0.1)
        XCTAssertEqual(tel.temperaturesC, [26.0, 28.0])
        XCTAssertEqual(tel.designCapacityAh ?? 0, 40.0, accuracy: 0.05)
        XCTAssertEqual(tel.remainingCapacityAh ?? 0, 33.6, accuracy: 0.05)

        // Step 3: 20S cell voltages split across 20B BLE MTU notifications
        let f3 = driver.nextPollFrames(uptime: 2.0, connectedAtUptime: 0.0, lastValidFrameUptime: 1.6, lastPollUptime: 1.5, pollIntervalSec: 3.0)
        XCTAssertEqual(f3, [YanyangBMSDriver.makeCellsCommand(cellCount: 20)])
        let cellMvs: [UInt16] = (0..<20).map { UInt16(3810 + ($0 % 5) * 4) } // 3.810V..3.826V -> delta 16mV
        let cellsFrame = Self.makeYanyangCellsReply(cellsMv: cellMvs)
        var totalCellValid = 0
        var offset = 0
        while offset < cellsFrame.count {
            let end = min(offset + 20, cellsFrame.count)
            let r = driver.ingestNotification(cellsFrame.subdata(in: offset..<end), into: &tel, now: Date(), uptime: 2.1)
            totalCellValid += r.validFrames
            offset = end
        }
        XCTAssertEqual(totalCellValid, 1)
        XCTAssertEqual(tel.cellVoltagesVolts.count, 20)
        XCTAssertEqual(tel.minCellVolts ?? 0, 3.810, accuracy: 0.001)
        XCTAssertEqual(tel.maxCellVolts ?? 0, 3.826, accuracy: 0.001)
        XCTAssertEqual(tel.deltaCellMillivolts, 16)

        // Step 4: statusFault (bit 28 charge prot off -> chg ON; bit 29 dis prot ON -> dis OFF; warnings: bit 7 dis OC + bit 13 MOS OT + bit 15 full-chg ignored)
        let f4 = driver.nextPollFrames(uptime: 2.5, connectedAtUptime: 0.0, lastValidFrameUptime: 2.1, lastPollUptime: 2.0, pollIntervalSec: 3.0)
        XCTAssertEqual(f4, [YanyangBMSDriver.statusFaultCommand])
        let rStatus = driver.ingestNotification(
            Self.makeYanyangStatusFaultReply(runState1: 0x2000_0000, warnings: (1 << 7) | (1 << 13) | (1 << 15)),
            into: &tel,
            now: Date(),
            uptime: 2.6
        )
        XCTAssertEqual(rStatus.validFrames, 1)
        XCTAssertEqual(tel.chargeMosfetOn, true)
        XCTAssertEqual(tel.dischargeMosfetOn, false)
        XCTAssertEqual(tel.faultSummary, "放电过流 / MOS 过温")
        // Pure bit 15 (full charge informational) must report healthy nil faultSummary
        XCTAssertNil(YanyangBMSDriver.formatFaultSummary(1 << 15))

        // Step 5: balancing (139..140)
        let f5 = driver.nextPollFrames(uptime: 3.0, connectedAtUptime: 0.0, lastValidFrameUptime: 2.6, lastPollUptime: 2.5, pollIntervalSec: 3.0)
        XCTAssertEqual(f5, [YanyangBMSDriver.balancingCommand])
        var balPayload = [UInt8](repeating: 0, count: 4)
        Self.putUInt32LE(&balPayload, at: 0, 0x0000_0004)
        let rBal = driver.ingestNotification(Self.makeYanyangModbusReply(payload: balPayload), into: &tel, now: Date(), uptime: 3.1)
        XCTAssertEqual(rBal.validFrames, 1)
        XCTAssertEqual(tel.balancingActive, true)

        // Step 6: hwType (7..19)
        let f6 = driver.nextPollFrames(uptime: 3.5, connectedAtUptime: 0.0, lastValidFrameUptime: 3.1, lastPollUptime: 3.0, pollIntervalSec: 3.0)
        XCTAssertEqual(f6, [YanyangBMSDriver.hwTypeCommand])
        var hwPayload = [UInt8](repeating: 0, count: 26)
        for (i, b) in "YY-BCU20S100A".utf8.enumerated() { hwPayload[i] = b }
        let rHw = driver.ingestNotification(Self.makeYanyangModbusReply(payload: hwPayload), into: &tel, now: Date(), uptime: 3.6)
        XCTAssertEqual(rHw.validFrames, 1)
        XCTAssertEqual(tel.deviceModel, "YY-BCU20S100A")
        XCTAssertEqual(tel.detectedProtocolLabel, "彦阳 YYBMS (YY-BCU20S100A)")

        // 3. Modbus 0x83 Exception Auto-Fallback: contiguous 112..120 & 152..157 split seamlessly into 2-reg / 3-reg reads
        let exDriver = YanyangBMSDriver()
        var exTel = BMSTelemetry()
        _ = exDriver.initialHandshakeFrames()
        _ = exDriver.ingestNotification(
            Self.makeYanyangPackReply(cellCount: 16, voltageMv: 53_200, rawCurrentCentiADischargePos: -650), // -6.5A raw -> +6.5A regen/charging
            into: &exTel,
            now: Date(),
            uptime: 1.0
        )
        XCTAssertEqual(exTel.currentAmps ?? 0, 6.5, accuracy: 0.01)
        XCTAssertEqual(exTel.dischargePowerWatts ?? 0, -(53.2 * 6.5), accuracy: 1.0)

        let nextSoc = exDriver.nextPollFrames(uptime: 1.5, connectedAtUptime: 0.0, lastValidFrameUptime: 1.0, lastPollUptime: 0.0, pollIntervalSec: 3.0)
        XCTAssertEqual(nextSoc, [YanyangBMSDriver.socTempCapCommand])
        let rEx = exDriver.ingestNotification(Self.makeYanyangModbusException(code: 0x02), into: &exTel, now: Date(), uptime: 1.6)
        XCTAssertNotNil(rEx.diagnosticMessage)

        let splitTemps = exDriver.nextPollFrames(uptime: 2.0, connectedAtUptime: 0.0, lastValidFrameUptime: 1.6, lastPollUptime: 1.5, pollIntervalSec: 3.0)
        XCTAssertEqual(splitTemps, [YanyangBMSDriver.tempsOnlyCommand])
        _ = exDriver.ingestNotification(Self.makeYanyangModbusReply(payload: [70, 74, 65, 63]), into: &exTel, now: Date(), uptime: 2.1)
        XCTAssertEqual(exTel.mosfetTempC ?? 0, 34.0, accuracy: 0.1)
        XCTAssertEqual(exTel.temperaturesC, [23.0, 25.0])

        let splitCapSoc = exDriver.nextPollFrames(uptime: 2.5, connectedAtUptime: 0.0, lastValidFrameUptime: 2.1, lastPollUptime: 2.0, pollIntervalSec: 3.0)
        XCTAssertEqual(splitCapSoc, [YanyangBMSDriver.capSocOnlyCommand])
        var capSocPayload = [UInt8](repeating: 0, count: 6)
        Self.putUInt16LE(&capSocPayload, at: 0, 500) // 50.0Ah design
        Self.putUInt16LE(&capSocPayload, at: 2, 0)   // 0 -> derive remaining from design * SOC
        capSocPayload[4] = 72                        // 72% SOC
        capSocPayload[5] = 100                       // 100% SOH
        _ = exDriver.ingestNotification(Self.makeYanyangModbusReply(payload: capSocPayload), into: &exTel, now: Date(), uptime: 2.6)
        XCTAssertEqual(exTel.socPercent, 72)
        XCTAssertEqual(exTel.designCapacityAh ?? 0, 50.0, accuracy: 0.05)
        XCTAssertEqual(exTel.remainingCapacityAh ?? 0, 36.0, accuracy: 0.05)

        // 4. End-to-end AutoDetect + SmartBMSBLEClient on FFE0 with renamed Yanyang pack + strict read-only audit
        let transport = MockBMSBLETransport()
        transport.simulatedDeviceName = "MyCustom72V"
        transport.simulatedServiceUUID = "FFE0"

        let clockLock = NSLock()
        var nowSec: TimeInterval = 50.0
        let seenLock = NSLock()
        var seenFrames: Set<Data> = []
        let client = SmartBMSBLEClient(
            transport: transport,
            timing: .init(watchdogTickSec: 0.05, staleFrameMinTimeoutSec: 20.0, writeModeFlipTimeoutSec: 5.0, reconnectBaseDelaySec: 0.2, reconnectMaxDelaySec: 1.0),
            uptimeProvider: { clockLock.withLock { nowSec } }
        )
        transport.onWriteHook = { frame, _ in
            seenLock.withLock { _ = seenFrames.insert(frame) }
            if frame == YanyangBMSDriver.packCommand {
                transport.simulateNotification(Self.makeYanyangPackReply(cellCount: 20, voltageMv: 75_600, rawCurrentCentiADischargePos: 1200))
            } else if frame == YanyangBMSDriver.socTempCapCommand {
                transport.simulateNotification(Self.makeYanyangSocTempCapReply(balTempC: 30, mosTempC: 33, temp1C: 25, temp2C: 26, designDeciAh: 450, actualDeciAh: 360, soc: 80))
            }
        }
        client.connect(config: BMSConfig(enabled: true, kind: .auto, deviceNameHint: "MyCustom72V", pollIntervalSec: 3.0))
        client.syncBarrier()
        client.syncBarrier()

        func advanceAndWait(_ delta: TimeInterval, until ready: () -> Bool) {
            clockLock.withLock { nowSec += delta }
            let deadline = Date().addingTimeInterval(2.5)
            while Date() < deadline {
                client.syncBarrier()
                if ready() { break }
                Thread.sleep(forTimeInterval: 0.02)
            }
            client.syncBarrier()
        }

        // Step virtual clock deterministically through JK (0s) -> ANT (2.1s) -> Daly (4.2s) ->
        // write-mode flip + Yanyang pack (6.3s) -> Yanyang socTempCap (6.9s), tolerating CI timer coalescing.
        advanceAndWait(2.1) { seenLock.withLock { seenFrames.contains(ANTBMSDriver.modernStatusCommand) } }
        advanceAndWait(2.1) { seenLock.withLock { seenFrames.contains(DalyBMSDriver.modbusD2Command) } }
        advanceAndWait(2.1) { client.telemetry.detectedKind == .yanyang && client.telemetry.packVoltageVolts != nil }
        advanceAndWait(0.6) { client.telemetry.socPercent == 80 }
        XCTAssertEqual(client.telemetry.detectedKind, .yanyang)
        XCTAssertEqual(client.telemetry.socPercent, 80)
        XCTAssertEqual(client.telemetry.packVoltageVolts ?? 0, 75.6, accuracy: 0.01)
        XCTAssertEqual(client.telemetry.currentAmps ?? 0, -12.0, accuracy: 0.05)

        // Strict Read-Only Audit for every frame sent during Yanyang auto-detect & polling
        let allowedStatic: Set<Data> = [
            JikongBMSDriver.deviceInfoCommand,
            JikongBMSDriver.cellInfoCommand,
            ANTBMSDriver.modernStatusCommand,
            ANTBMSDriver.legacyStatusCommand,
            DalyBMSDriver.modbusD2Command,
            DalyBMSDriver.modbus81Command,
            DalyBMSDriver.classicA5Command,
            YanyangBMSDriver.packCommand,
            YanyangBMSDriver.socTempCapCommand,
            YanyangBMSDriver.tempsOnlyCommand,
            YanyangBMSDriver.capSocOnlyCommand,
            YanyangBMSDriver.statusFaultCommand,
            YanyangBMSDriver.runStateOnlyCommand,
            YanyangBMSDriver.warningsOnlyCommand,
            YanyangBMSDriver.balancingCommand,
            YanyangBMSDriver.hwTypeCommand
        ]
        XCTAssertFalse(transport.writtenFrames.isEmpty)
        for frame in transport.writtenFrames {
            let bytes = [UInt8](frame)
            let isDynamicYanyangCells = bytes.count == 8
                && bytes[0] == YanyangBMSDriver.defaultSlaveID
                && bytes[1] == 0x03
                && BMSChecksum.readUInt16BE(bytes, at: 2) == 81
                && (3...32).contains(Int(BMSChecksum.readUInt16BE(bytes, at: 4)))
                && BMSChecksum.crc16Modbus(bytes[0..<6]) == BMSChecksum.readUInt16LE(bytes, at: 6)
            XCTAssertTrue(allowedStatic.contains(frame) || isDynamicYanyangCells, "Forbidden non-read-only frame emitted!")
        }

        client.disconnect()
        client.syncBarrier()
    }

    private static func makeLanbaoFrame(payload: [UInt8], command: UInt8) -> Data {
        var frame = [UInt8](repeating: 0, count: 16 + payload.count + 3)
        frame[0] = 0xFA
        frame[1] = 0x50
        frame[2] = 0x28
        frame[3] = 0xA0
        frame[4] = 0x15
        frame[13] = command
        frame[15] = UInt8(payload.count)
        for (idx, b) in payload.enumerated() {
            frame[16 + idx] = b
        }
        let crc = BMSChecksum.crc16Reflected(frame[0..<(16 + payload.count)], polynomial: LanbaoBMSDriver.crcPolynomial)
        frame[16 + payload.count] = UInt8((crc >> 8) & 0xFF)
        frame[16 + payload.count + 1] = UInt8(crc & 0xFF)
        frame[16 + payload.count + 2] = 0xE5
        return Data(frame)
    }

    private static func makeLanbaoMainFrame(
        voltageCentiV: UInt16,
        currentCentiA: Int32,
        socDeciPct: UInt16,
        tempC: Int8,
        remainingMicro10Ah: UInt32,
        powerW: Int32,
        relayBrand: UInt8,
        relayName: String,
        maxCellMv: UInt16,
        minCellMv: UInt16,
        deltaMv: UInt16
    ) -> Data {
        var d = [UInt8](repeating: 0, count: Int(LanbaoBMSDriver.mainDataLength))
        putUInt16BE(&d, at: 0, voltageCentiV)
        putInt32BE(&d, at: 2, currentCentiA)
        putUInt16BE(&d, at: 6, socDeciPct)
        d[14] = UInt8(bitPattern: tempC)
        putUInt32BE(&d, at: 15, remainingMicro10Ah)
        putInt32BE(&d, at: 19, powerW)
        d[50] = relayBrand
        for (i, b) in relayName.utf8.enumerated() where i < 25 { d[57 + i] = b }
        putUInt16BE(&d, at: 82, maxCellMv)
        putUInt16BE(&d, at: 84, minCellMv)
        putUInt16BE(&d, at: 86, deltaMv)
        return makeLanbaoFrame(payload: d, command: LanbaoBMSDriver.mainCommandCode)
    }

    private static func makeLanbaoAuxFrame(
        serial: String,
        hwVersion: String,
        swVersion: String,
        cellCount: UInt8,
        designMilliAh: UInt32,
        cycles: UInt16
    ) -> Data {
        var d = [UInt8](repeating: 0, count: Int(LanbaoBMSDriver.auxDataLength))
        for (i, b) in serial.utf8.enumerated() where i < 16 { d[i] = b }
        for (i, b) in hwVersion.utf8.enumerated() where i < 8 { d[16 + i] = b }
        for (i, b) in swVersion.utf8.enumerated() where i < 8 { d[24 + i] = b }
        d[47] = cellCount
        putUInt32BE(&d, at: 48, designMilliAh)
        putUInt16BE(&d, at: 57, cycles)
        return makeLanbaoFrame(payload: d, command: LanbaoBMSDriver.auxCommandCode)
    }

    func testLanbaoDecodingPollingMatchCodeAndAutoDetect() throws {
        // 1. Profile, advertisement inference & non-collision checks
        XCTAssertEqual(LanbaoBMSDriver.bleProfileStatic.preferredServiceUUIDs, ["FFE0"])
        XCTAssertEqual(LanbaoBMSDriver.bleProfileStatic.preferredNotifyUUIDs, ["FFE1"])
        XCTAssertEqual(LanbaoBMSDriver.bleProfileStatic.preferredWriteUUIDs.first, "FFE2")

        let lbBrand = BLEDiscoveredDevice(id: "UUID-LB-1", name: "BLUEBABE-72V", rssi: -52, advertisesNUS: false, advertisedServiceUUIDs: ["FFE0"])
        XCTAssertEqual(BMSDriverRegistry.inferKind(for: lbBrand)?.kind, .lanbao)
        XCTAssertGreaterThanOrEqual(BMSDriverRegistry.inferKind(for: lbBrand)?.score ?? 0, 95)

        let lbShort = BLEDiscoveredDevice(id: "UUID-LB-2", name: "LB-A1B2C3", rssi: -60, advertisesNUS: false, advertisedServiceUUIDs: ["FFE0"])
        XCTAssertEqual(BMSDriverRegistry.inferKind(for: lbShort)?.kind, .lanbao)

        let lbBlue = BLEDiscoveredDevice(id: "UUID-LB-3", name: "BLUE8899", rssi: -58, advertisesNUS: false, advertisedServiceUUIDs: ["FFE0"])
        XCTAssertEqual(BMSDriverRegistry.inferKind(for: lbBlue)?.kind, .lanbao)

        let btSpeaker = BLEDiscoveredDevice(id: "UUID-SPK", name: "Bluetooth Speaker", rssi: -50, advertisesNUS: false, advertisedServiceUUIDs: [])
        XCTAssertNil(BMSDriverRegistry.inferKind(for: btSpeaker))

        // 2. Match code parsing, validation, and backward-compatible BMSConfig Codable decoding
        XCTAssertEqual(LanbaoBMSDriver.parseMatchCode(""), [6, 6, 6, 6, 6, 6])
        XCTAssertEqual(LanbaoBMSDriver.parseMatchCode("666666"), [6, 6, 6, 6, 6, 6])
        XCTAssertEqual(LanbaoBMSDriver.parseMatchCode("123456"), [1, 2, 3, 4, 5, 6])
        XCTAssertEqual(LanbaoBMSDriver.parseMatchCode("0A 1B 2C 3D 4E 5F"), [0x0A, 0x1B, 0x2C, 0x3D, 0x4E, 0x5F])
        XCTAssertEqual(LanbaoBMSDriver.parseMatchCode("bad"), [6, 6, 6, 6, 6, 6])
        XCTAssertTrue(LanbaoBMSDriver.isValidMatchCodeInput(""))
        XCTAssertTrue(LanbaoBMSDriver.isValidMatchCodeInput("123456"))
        XCTAssertTrue(LanbaoBMSDriver.isValidMatchCodeInput("060606060606"))
        XCTAssertFalse(LanbaoBMSDriver.isValidMatchCodeInput("12345"))

        let legacyJson = #"{"enabled":true,"kind":"lanbao","deviceNameHint":"BLUEBABE-01"}"#.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(BMSConfig.self, from: legacyJson)
        XCTAssertEqual(decodedLegacy.kind, .lanbao)
        XCTAssertEqual(decodedLegacy.lanbaoMatchCode, "")

        // 3. Strictly read-only request builder + boundary validator
        let reqMain = LanbaoBMSDriver.defaultMainCommand
        let reqAux = LanbaoBMSDriver.defaultAuxCommand
        XCTAssertEqual(reqMain.count, 19)
        XCTAssertEqual(reqAux.count, 19)
        XCTAssertTrue(LanbaoBMSDriver.isPermittedReadOnlyCommand(reqMain))
        XCTAssertTrue(LanbaoBMSDriver.isPermittedReadOnlyCommand(reqAux))
        var tampered = [UInt8](reqMain)
        tampered[13] = 0x03 // illegal write/control command
        XCTAssertFalse(LanbaoBMSDriver.isPermittedReadOnlyCommand(Data(tampered)))
        var badCrc = [UInt8](reqMain)
        badCrc[16] ^= 0xFF
        XCTAssertFalse(LanbaoBMSDriver.isPermittedReadOnlyCommand(Data(badCrc)))

        // 4. Direct decoding: leading noise + corrupt CRC + fragmented 20B main (130B) + fragmented 20B aux (153B)
        let driver = LanbaoBMSDriver()
        var tel = BMSTelemetry()
        XCTAssertEqual(driver.initialHandshakeFrames(), [LanbaoBMSDriver.defaultMainCommand])

        var stream = Data([0x00, 0x11, 0xFA, 0x50, 0x00, 0x00, 0x15]) // garbage + fake FA50 prefix
        let mainFrame = Self.makeLanbaoMainFrame(
            voltageCentiV: 7685,        // 76.85V
            currentCentiA: -1425,       // -14.25A (discharging)
            socDeciPct: 864,            // 86.4% -> 86%
            tempC: 27,                  // 27°C
            remainingMicro10Ah: 3_456_000, // 34.56Ah
            powerW: -1095,
            relayBrand: 1,              // ANT
            relayName: "ANT-BLE20S",
            maxCellMv: 3852,
            minCellMv: 3838,
            deltaMv: 14
        )
        XCTAssertEqual(mainFrame.count, 130)
        stream.append(mainFrame)

        var mainValid = 0
        var offset = 0
        while offset < stream.count {
            let end = min(offset + 20, stream.count)
            let r = driver.ingestNotification(stream.subdata(in: offset..<end), into: &tel, now: Date(), uptime: 1.0)
            mainValid += r.validFrames
            offset = end
        }
        XCTAssertEqual(mainValid, 1)
        XCTAssertEqual(tel.detectedKind, .lanbao)
        XCTAssertEqual(tel.detectedProtocolLabel, "蓝宝 FA50（中继：ANT）")
        XCTAssertEqual(tel.deviceModel, "ANT-BLE20S")
        XCTAssertEqual(tel.packVoltageVolts ?? 0, 76.85, accuracy: 0.005)
        XCTAssertEqual(tel.currentAmps ?? 0, -14.25, accuracy: 0.01)
        XCTAssertEqual(tel.dischargePowerWatts ?? 0, 76.85 * 14.25, accuracy: 1.0)
        XCTAssertEqual(tel.socPercent, 86)
        XCTAssertEqual(tel.temperaturesC, [27.0])
        XCTAssertEqual(tel.remainingCapacityAh ?? 0, 34.56, accuracy: 0.01)
        XCTAssertEqual(tel.maxCellVolts ?? 0, 3.852, accuracy: 0.001)
        XCTAssertEqual(tel.minCellVolts ?? 0, 3.838, accuracy: 0.001)
        XCTAssertEqual(tel.deltaCellMillivolts, 14)
        XCTAssertTrue(tel.cellVoltagesVolts.isEmpty)

        // Follow-up poll emits aux request (cmd=2) shortly after first main frame
        let auxPoll = driver.nextPollFrames(uptime: 1.5, connectedAtUptime: 0.0, lastValidFrameUptime: 1.0, lastPollUptime: 0.0, pollIntervalSec: 3.0)
        XCTAssertEqual(auxPoll, [LanbaoBMSDriver.defaultAuxCommand])

        let auxFrame = Self.makeLanbaoAuxFrame(
            serial: "LB20261202",
            hwVersion: "HW2.1",
            swVersion: "SW3.4",
            cellCount: 20,
            designMilliAh: 40_000, // 40.0Ah
            cycles: 128
        )
        XCTAssertEqual(auxFrame.count, 153)
        var auxValid = 0
        offset = 0
        while offset < auxFrame.count {
            let end = min(offset + 20, auxFrame.count)
            let r = driver.ingestNotification(auxFrame.subdata(in: offset..<end), into: &tel, now: Date(), uptime: 1.7)
            auxValid += r.validFrames
            offset = end
        }
        XCTAssertEqual(auxValid, 1)
        XCTAssertEqual(tel.cellCount, 20)
        XCTAssertEqual(tel.designCapacityAh ?? 0, 40.0, accuracy: 0.05)
        XCTAssertEqual(tel.cycleCount, 128)
        XCTAssertEqual(tel.firmwareVersion, "SW3.4 / HW HW2.1")

        // Standalone shunt mode (no relayed BMS -> min/max/delta nil, label "蓝宝 FA50")
        let standaloneMain = Self.makeLanbaoMainFrame(
            voltageCentiV: 7200,
            currentCentiA: 500, // +5.0A charging
            socDeciPct: 910,
            tempC: 24,
            remainingMicro10Ah: 3_640_000,
            powerW: 360,
            relayBrand: 0,
            relayName: "",
            maxCellMv: 0,
            minCellMv: 0,
            deltaMv: 0
        )
        let rStand = driver.ingestNotification(standaloneMain, into: &tel, now: Date(), uptime: 4.5)
        XCTAssertEqual(rStand.validFrames, 1)
        XCTAssertEqual(tel.detectedProtocolLabel, "蓝宝 FA50")
        XCTAssertEqual(tel.currentAmps ?? 0, 5.0, accuracy: 0.01)
        XCTAssertEqual(tel.dischargePowerWatts ?? 0, -360.0, accuracy: 1.0)
        XCTAssertNil(tel.minCellVolts)
        XCTAssertNil(tel.maxCellVolts)
        XCTAssertNil(tel.deltaCellMillivolts)

        // 5. AutoDetect with named BLUEBABE prefers FFE2 write and locks on first request
        let namedTransport = MockBMSBLETransport()
        namedTransport.simulatedDeviceName = "BLUEBABE-888"
        namedTransport.simulatedServiceUUID = "FFE0"
        let namedClient = SmartBMSBLEClient(
            transport: namedTransport,
            timing: .init(watchdogTickSec: 0.05, staleFrameMinTimeoutSec: 20.0, writeModeFlipTimeoutSec: 5.0, reconnectBaseDelaySec: 0.2, reconnectMaxDelaySec: 1.0),
            uptimeProvider: { 10.0 }
        )
        namedTransport.onWriteHook = { frame, _ in
            if frame == LanbaoBMSDriver.defaultMainCommand {
                namedTransport.simulateNotification(mainFrame)
            }
        }
        namedClient.connect(config: BMSConfig(enabled: true, kind: .auto, deviceNameHint: "BLUEBABE-888", pollIntervalSec: 3.0))
        namedClient.syncBarrier()
        namedClient.syncBarrier()
        namedClient.syncBarrier()
        XCTAssertEqual(namedTransport.lastConnectedProfile?.preferredWriteUUIDs.first, "FFE2")
        XCTAssertEqual(namedClient.telemetry.detectedKind, .lanbao)
        XCTAssertEqual(namedClient.telemetry.socPercent, 86)
        namedClient.disconnect()
        namedClient.syncBarrier()

        // 6. End-to-end AutoDetect on FFE0 with renamed Lanbao + custom match code "123456" + strict read-only audit
        let customCode = "123456"
        let customMainCmd = LanbaoBMSDriver.makeReadCommand(command: LanbaoBMSDriver.mainCommandCode, matchCodeBytes: [1, 2, 3, 4, 5, 6])
        let customAuxCmd = LanbaoBMSDriver.makeReadCommand(command: LanbaoBMSDriver.auxCommandCode, matchCodeBytes: [1, 2, 3, 4, 5, 6])
        XCTAssertNotEqual(customMainCmd, LanbaoBMSDriver.defaultMainCommand)

        let transport = MockBMSBLETransport()
        transport.simulatedDeviceName = "MyCustomMeter72V"
        transport.simulatedServiceUUID = "FFE0"

        let clockLock = NSLock()
        var nowSec: TimeInterval = 80.0
        let seenLock = NSLock()
        var seenFrames: Set<Data> = []
        let client = SmartBMSBLEClient(
            transport: transport,
            timing: .init(watchdogTickSec: 0.05, staleFrameMinTimeoutSec: 25.0, writeModeFlipTimeoutSec: 5.0, reconnectBaseDelaySec: 0.2, reconnectMaxDelaySec: 1.0),
            uptimeProvider: { clockLock.withLock { nowSec } }
        )
        transport.onWriteHook = { frame, _ in
            seenLock.withLock { _ = seenFrames.insert(frame) }
            if frame == customMainCmd {
                transport.simulateNotification(mainFrame)
            } else if frame == customAuxCmd {
                transport.simulateNotification(auxFrame)
            }
        }
        client.connect(config: BMSConfig(enabled: true, kind: .auto, deviceNameHint: "MyCustomMeter72V", pollIntervalSec: 3.0, lanbaoMatchCode: customCode))
        client.syncBarrier()
        client.syncBarrier()

        func advanceAndWait(_ delta: TimeInterval, until ready: () -> Bool) {
            clockLock.withLock { nowSec += delta }
            let deadline = Date().addingTimeInterval(2.5)
            while Date() < deadline {
                client.syncBarrier()
                if ready() { break }
                Thread.sleep(forTimeInterval: 0.02)
            }
            client.syncBarrier()
        }

        // Probe order on generic FFE0: JK (0s) -> ANT (2.1s) -> Daly (4.2s) -> Yanyang (6.3s) -> Lanbao (8.4s) -> aux (8.9s)
        advanceAndWait(2.1) { seenLock.withLock { seenFrames.contains(ANTBMSDriver.modernStatusCommand) } }
        advanceAndWait(2.1) { seenLock.withLock { seenFrames.contains(DalyBMSDriver.modbusD2Command) } }
        advanceAndWait(2.1) { seenLock.withLock { seenFrames.contains(YanyangBMSDriver.packCommand) } }
        advanceAndWait(2.1) { client.telemetry.detectedKind == .lanbao && client.telemetry.socPercent == 86 }
        advanceAndWait(0.6) { client.telemetry.designCapacityAh != nil }

        XCTAssertEqual(client.telemetry.detectedKind, .lanbao)
        XCTAssertEqual(client.telemetry.socPercent, 86)
        XCTAssertEqual(client.telemetry.packVoltageVolts ?? 0, 76.85, accuracy: 0.01)
        XCTAssertEqual(client.telemetry.designCapacityAh ?? 0, 40.0, accuracy: 0.05)

        // Polarity inversion toggle works cleanly for Lanbao
        client.updateConfig(BMSConfig(enabled: true, kind: .auto, deviceNameHint: "MyCustomMeter72V", pollIntervalSec: 3.0, invertCurrentDirection: true, lanbaoMatchCode: customCode))
        client.syncBarrier()
        XCTAssertEqual(client.telemetry.currentAmps ?? 0, 14.25, accuracy: 0.01)
        XCTAssertEqual(client.telemetry.dischargePowerWatts ?? 0, -(76.85 * 14.25), accuracy: 1.0)

        let allowedStatic: Set<Data> = [
            JikongBMSDriver.deviceInfoCommand,
            JikongBMSDriver.cellInfoCommand,
            ANTBMSDriver.modernStatusCommand,
            ANTBMSDriver.legacyStatusCommand,
            DalyBMSDriver.modbusD2Command,
            DalyBMSDriver.modbus81Command,
            DalyBMSDriver.classicA5Command,
            YanyangBMSDriver.packCommand
        ]
        XCTAssertFalse(transport.writtenFrames.isEmpty)
        for frame in transport.writtenFrames {
            XCTAssertTrue(
                allowedStatic.contains(frame) || LanbaoBMSDriver.isPermittedReadOnlyCommand(frame),
                "Forbidden non-read-only frame emitted during Lanbao auto-detect!"
            )
        }

        client.disconnect()
        client.syncBarrier()
    }

    private static func hexBytes(_ hex: String) -> Data {
        let tokens = hex.split { $0.isWhitespace }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(tokens.count)
        for t in tokens {
            if let v = UInt8(t, radix: 16) {
                bytes.append(v)
            }
        }
        return Data(bytes)
    }

    private static func makeLuxingModbusReply(payload: [UInt8]) -> Data {
        var frame: [UInt8] = [LuxingBMSDriver.defaultSlaveID, 0x03, UInt8(payload.count)]
        frame.append(contentsOf: payload)
        let crc = BMSChecksum.crc16Modbus(frame[...])
        frame.append(UInt8(crc & 0xFF))
        frame.append(UInt8((crc >> 8) & 0xFF))
        return Data(frame)
    }

    private static func makeLuxingRelayFrame(
        relayVoltageMv: UInt32,
        brandCode: UInt8,
        relayName: String
    ) -> Data {
        var d = [UInt8](repeating: 0, count: LuxingBMSDriver.relayByteCount)
        d[0] = 1
        d[1] = 1
        putUInt32LE(&d, at: 18, relayVoltageMv)
        d[50] = brandCode
        for (idx, b) in relayName.utf8.enumerated() where idx < 33 {
            d[51 + idx] = b
        }
        return makeLuxingModbusReply(payload: d)
    }

    private static func makeLuxingCyclesFrame(cycles: UInt16) -> Data {
        var d = [UInt8](repeating: 0, count: LuxingBMSDriver.cyclesByteCount)
        putUInt16LE(&d, at: 0, cycles)
        return makeLuxingModbusReply(payload: d)
    }

    func testLuxingDecodingPollingSafetyAndAutoDetect() {
        // 1. BLE profile & advertisement inference (EM2APP match, CJ01 explicit exclusion, no bare-FFE0 match)
        XCTAssertEqual(LuxingBMSDriver.bleProfileStatic.preferredServiceUUIDs, ["FFE0"])
        XCTAssertEqual(LuxingBMSDriver.bleProfileStatic.preferredNotifyUUIDs, ["FFE1"])
        XCTAssertEqual(LuxingBMSDriver.bleProfileStatic.preferredWriteUUIDs.first, "FFE2")

        let emDev = BLEDiscoveredDevice(id: "UUID-LX-1", name: "EM2APP-E005", rssi: -55, advertisesNUS: false, advertisedServiceUUIDs: ["FFE0"])
        XCTAssertEqual(BMSDriverRegistry.inferKind(for: emDev)?.kind, .luxing)
        XCTAssertEqual(BMSDriverRegistry.inferKind(for: emDev)?.score, 100)

        let emLower = BLEDiscoveredDevice(id: "UUID-LX-2", name: "em2app-a581", rssi: -60, advertisesNUS: false, advertisedServiceUUIDs: [])
        XCTAssertEqual(BMSDriverRegistry.inferKind(for: emLower)?.kind, .luxing)
        XCTAssertEqual(BMSDriverRegistry.inferKind(for: emLower)?.score, 95)

        let em02Dev = BLEDiscoveredDevice(id: "UUID-LX-3", name: "EM02-1234", rssi: -58, advertisesNUS: false, advertisedServiceUUIDs: ["FFE0"])
        XCTAssertEqual(BMSDriverRegistry.inferKind(for: em02Dev)?.kind, .luxing)
        XCTAssertEqual(BMSDriverRegistry.inferKind(for: em02Dev)?.score, 100)
        XCTAssertTrue(LuxingBMSDriver.looksLikeLuxingDeviceName("EM02-1234"))

        let cj01 = BLEDiscoveredDevice(id: "UUID-CJ01", name: "CJ01-8899", rssi: -58, advertisesNUS: false, advertisedServiceUUIDs: ["FFE0"])
        XCTAssertEqual(LuxingBMSDriver().matchConfidence(for: cj01), 0)
        XCTAssertNotEqual(BMSDriverRegistry.inferKind(for: cj01)?.kind, .luxing)

        let bareFFE0 = BLEDiscoveredDevice(id: "UUID-BARE", name: "GenericUART", rssi: -65, advertisesNUS: false, advertisedServiceUUIDs: ["FFE0"])
        XCTAssertEqual(LuxingBMSDriver().matchConfidence(for: bareFFE0), 0)

        // 2. Exact 4 Modbus FC03 read commands & strict read-only whitelist
        XCTAssertEqual(LuxingBMSDriver.infoCommand, Self.hexBytes("01 03 0F A0 00 59 86 C6"))
        XCTAssertEqual(LuxingBMSDriver.realtimeCommand, Self.hexBytes("01 03 0F FC 00 36 06 F8"))
        XCTAssertEqual(LuxingBMSDriver.relayCommand, Self.hexBytes("01 03 10 68 00 2D 00 CB"))
        XCTAssertEqual(LuxingBMSDriver.cyclesCommand, Self.hexBytes("01 03 10 38 00 30 C0 D3"))

        for cmd in LuxingBMSDriver.allCommands {
            XCTAssertTrue(LuxingBMSDriver.isPermittedReadOnlyCommand(cmd))
        }
        // Reject FC06 write register command (even with valid Modbus CRC)
        var fc06: [UInt8] = [0x01, 0x06, 0x0F, 0xFC, 0x00, 0x01]
        let fc06Crc = BMSChecksum.crc16Modbus(fc06[...])
        fc06.append(UInt8(fc06Crc & 0xFF))
        fc06.append(UInt8((fc06Crc >> 8) & 0xFF))
        XCTAssertFalse(LuxingBMSDriver.isPermittedReadOnlyCommand(Data(fc06)))

        var badCrc = [UInt8](LuxingBMSDriver.realtimeCommand)
        badCrc[7] ^= 0xFF
        XCTAssertFalse(LuxingBMSDriver.isPermittedReadOnlyCommand(Data(badCrc)))

        // 3. Authentic EM2APP-A581 hardware capture frame (20S, 79.67V, raw +0.10A discharge -> -0.10A, 83%, 113.0Ah -> 93.79Ah, 24°C)
        let realFrame = Self.hexBytes(
            "01 03 6C 14 00 00 00 00 00 00 04 40 40 40 40 00 00 00 00 00 00 40 40 07 00 36 37 01 00 0A 00 00 00 8D 0F 93 0F " +
            "8E 0F 8E 0F 8E 0F 8F 0F 93 0F 94 0F 8F 0F 8E 0F 8E 0F 90 0F 92 0F 8F 0F 90 0F 8E 0F 8F 0F 8E 0F 8E 0F 93 0F 00 " +
            "00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 07 94 0F 8D 0F 00 00 00 00 00 00 6A 04 6A 04 53 64 96 0F"
        )
        XCTAssertEqual(realFrame.count, 113)

        let driver = LuxingBMSDriver()
        var tel = BMSTelemetry()
        XCTAssertEqual(driver.initialHandshakeFrames(), [LuxingBMSDriver.realtimeCommand])

        // Leading garbage + false header overlap + 20B BLE MTU chunking
        var noisyStream = Data([0xAA, 0x55, 0x01, 0x03, 0x6C, 0xFF, 0xFF])
        noisyStream.append(realFrame)
        var validCount = 0
        var offset = 0
        while offset < noisyStream.count {
            let end = min(offset + 20, noisyStream.count)
            let r = driver.ingestNotification(noisyStream.subdata(in: offset..<end), into: &tel, now: Date(), uptime: 1.0)
            validCount += r.validFrames
            offset = end
        }
        XCTAssertEqual(validCount, 1)
        XCTAssertEqual(tel.detectedKind, .luxing)
        XCTAssertEqual(tel.detectedProtocolLabel, "陆行电量计")
        XCTAssertEqual(tel.packVoltageVolts ?? 0, 79.67, accuracy: 0.005)
        XCTAssertEqual(tel.currentAmps ?? 0, -0.10, accuracy: 0.005)
        XCTAssertEqual(tel.dischargePowerWatts ?? 0, 7.967, accuracy: 0.1)
        XCTAssertEqual(tel.socPercent, 83)
        XCTAssertEqual(tel.designCapacityAh ?? 0, 113.0, accuracy: 0.05)
        XCTAssertEqual(tel.remainingCapacityAh ?? 0, 93.79, accuracy: 0.05)
        XCTAssertEqual(tel.cellCount, 20)
        XCTAssertEqual(tel.cellVoltagesVolts.count, 20)
        XCTAssertEqual(tel.minCellVolts ?? 0, 3.981, accuracy: 0.001)
        XCTAssertEqual(tel.maxCellVolts ?? 0, 3.988, accuracy: 0.001)
        XCTAssertEqual(tel.deltaCellMillivolts, 7)
        XCTAssertEqual(tel.temperaturesC, [24.0, 24.0, 24.0, 24.0])

        // 4. Adaptive rotation: Relay (90B) follows realtime #1; relay voltage MUST NOT overwrite pack voltage
        //    and metadata-only frames must NOT refresh live timestamps or watchdog validFrames.
        let relayReq = driver.nextPollFrames(uptime: 1.5, connectedAtUptime: 0.0, lastValidFrameUptime: 1.0, lastPollUptime: 0.0, pollIntervalSec: 3.0)
        XCTAssertEqual(relayReq, [LuxingBMSDriver.relayCommand])

        let relayFrame = Self.makeLuxingRelayFrame(relayVoltageMv: 79_177, brandCode: 4, relayName: "JK-BD6A24S10P")
        XCTAssertEqual(relayFrame.count, 95)
        let rRelay = driver.ingestNotification(relayFrame, into: &tel, now: Date(), uptime: 1.7)
        XCTAssertEqual(rRelay.validFrames, 0)
        XCTAssertTrue(rRelay.telemetryUpdated)
        XCTAssertEqual(tel.lastUpdatedUptime, 1.0)
        XCTAssertEqual(tel.packVoltageVolts ?? 0, 79.67, accuracy: 0.005, "Relay board voltage must never merge into pack voltage")
        XCTAssertEqual(tel.detectedProtocolLabel, "陆行电量计（中继：极空）")
        XCTAssertEqual(tel.deviceModel, "JK-BD6A24S10P")
        XCTAssertEqual(LuxingBMSDriver.relayBrandName(for: 6), "达锂")
        XCTAssertEqual(LuxingBMSDriver.relayBrandName(for: 34), "美顺")

        // Next realtime poll waits pollIntervalSec (3.0s since lastRealtimeCompleteUptime = 1.0)
        XCTAssertTrue(driver.nextPollFrames(uptime: 3.5, connectedAtUptime: 0.0, lastValidFrameUptime: 1.0, lastPollUptime: 1.5, pollIntervalSec: 3.0).isEmpty)
        let rtReq2 = driver.nextPollFrames(uptime: 4.1, connectedAtUptime: 0.0, lastValidFrameUptime: 1.0, lastPollUptime: 1.5, pollIntervalSec: 3.0)
        XCTAssertEqual(rtReq2, [LuxingBMSDriver.realtimeCommand])

        // Cycle #2 realtime reply -> followed by Cycles (96B)
        _ = driver.ingestNotification(realFrame, into: &tel, now: Date(), uptime: 4.3)
        let cycReq = driver.nextPollFrames(uptime: 4.7, connectedAtUptime: 0.0, lastValidFrameUptime: 4.3, lastPollUptime: 4.1, pollIntervalSec: 3.0)
        XCTAssertEqual(cycReq, [LuxingBMSDriver.cyclesCommand])

        let cyclesFrame = Self.makeLuxingCyclesFrame(cycles: 128)
        XCTAssertEqual(cyclesFrame.count, 101)
        let rCyc = driver.ingestNotification(cyclesFrame, into: &tel, now: Date(), uptime: 4.9)
        XCTAssertEqual(rCyc.validFrames, 0)
        XCTAssertTrue(rCyc.telemetryUpdated)
        XCTAssertEqual(tel.lastUpdatedUptime, 4.3)
        XCTAssertEqual(tel.cycleCount, 128)

        // Cycle count 128 -> 0 must update cleanly instead of staying stale; 0xFFFF clears cycleCount
        _ = driver.ingestNotification(Self.makeLuxingCyclesFrame(cycles: 0), into: &tel, now: Date(), uptime: 4.95)
        XCTAssertEqual(tel.cycleCount, 0)
        _ = driver.ingestNotification(Self.makeLuxingCyclesFrame(cycles: 0xFFFF), into: &tel, now: Date(), uptime: 4.96)
        XCTAssertNil(tel.cycleCount)
        _ = driver.ingestNotification(cyclesFrame, into: &tel, now: Date(), uptime: 4.97)
        XCTAssertEqual(tel.cycleCount, 128)

        // Info frame (178B) is consumed cleanly without altering telemetry or watchdog liveness
        let infoFrame = Self.makeLuxingModbusReply(payload: [UInt8](repeating: 0x22, count: LuxingBMSDriver.infoByteCount))
        XCTAssertEqual(infoFrame.count, 183)
        let prevTel = tel
        let rInfo = driver.ingestNotification(infoFrame, into: &tel, now: Date(), uptime: 5.0)
        XCTAssertEqual(rInfo.validFrames, 0)
        XCTAssertFalse(rInfo.telemetryUpdated)
        XCTAssertEqual(tel, prevTel)

        // 5. Charging/discharging sign, signed Int8-40 temp (0x80 rejected), partial cells + explicit extremes,
        //    500/5500 mV boundary alignment, stale-field clearing & out-of-range capacity parity
        var synth = [UInt8](repeating: 0, count: LuxingBMSDriver.realtimeByteCount)
        synth[0] = 4 // 4S pack with only 1 connected cell + explicit min/max summary
        synth[2] = 2 // 2 MOS sensors
        synth[3] = 82 // 82 - 40 = 42°C
        synth[4] = 1 // 1 balancer sensor
        synth[5] = 0x80 // signed Int8(-128) - 40 -> invalid (must NOT decode as +88°C)
        synth[7] = 3
        synth[8] = 66 // 26°C
        synth[9] = 0x80 // invalid signed Int8 -> ignored
        synth[10] = 0xFF // invalid sentinel -> ignored
        Self.putUInt32LE(&synth, at: 22, 78_890) // 78.89V
        Self.putInt32LE(&synth, at: 26, -1250) // raw -12.50A (charging on wire) -> +12.50A in BMSTelemetry
        Self.putUInt16LE(&synth, at: 30, 4200) // cell 1 valid
        Self.putUInt16LE(&synth, at: 32, 500)  // boundary 500mV excluded (strictly 501..5499)
        Self.putUInt16LE(&synth, at: 34, 5500) // boundary 5500mV excluded
        Self.putUInt16LE(&synth, at: 36, 0xFFFF) // unconnected
        Self.putUInt16LE(&synth, at: 92, 4200) // explicit max 4.200V
        Self.putUInt16LE(&synth, at: 94, 3050) // explicit min 3.050V -> delta 1150mV
        Self.putUInt16LE(&synth, at: 102, 780) // 78.0Ah
        synth[106] = 63
        let rCharge = driver.ingestNotification(Self.makeLuxingModbusReply(payload: synth), into: &tel, now: Date(), uptime: 8.0)
        XCTAssertEqual(rCharge.validFrames, 1)
        XCTAssertEqual(tel.currentAmps ?? 0, 12.50, accuracy: 0.01)
        XCTAssertEqual(tel.dischargePowerWatts ?? 0, -(78.89 * 12.50), accuracy: 1.0)
        XCTAssertEqual(tel.mosfetTempC ?? 0, 42.0, accuracy: 0.1)
        XCTAssertEqual(tel.temperaturesC, [26.0])
        XCTAssertEqual(tel.cellVoltagesVolts, [4.2])
        XCTAssertEqual(tel.minCellVolts ?? 0, 3.050, accuracy: 0.001, "Explicit min cell must win when cell list is partial")
        XCTAssertEqual(tel.maxCellVolts ?? 0, 4.200, accuracy: 0.001)
        XCTAssertEqual(tel.deltaCellMillivolts, 1150)

        // Polarity inversion must ONLY flip current & power and preserve partial-cell explicit extremes
        let invertedTel = tel.applyingCurrentPolarity(invert: true)
        XCTAssertEqual(invertedTel.currentAmps ?? 0, -12.50, accuracy: 0.01)
        XCTAssertEqual(invertedTel.dischargePowerWatts ?? 0, 78.89 * 12.50, accuracy: 1.0)
        XCTAssertEqual(invertedTel.minCellVolts ?? 0, 3.050, accuracy: 0.001)
        XCTAssertEqual(invertedTel.maxCellVolts ?? 0, 4.200, accuracy: 0.001)
        XCTAssertEqual(invertedTel.deltaCellMillivolts, 1150)

        // Single-sided valid explicit cell extreme (max valid, min 0xFFFF) preserves maxCellVolts
        var oneSide = [UInt8](repeating: 0, count: LuxingBMSDriver.realtimeByteCount)
        Self.putUInt32LE(&oneSide, at: 22, 74_000)
        Self.putInt32LE(&oneSide, at: 26, 0)
        Self.putUInt16LE(&oneSide, at: 92, 4180)
        Self.putUInt16LE(&oneSide, at: 94, 0xFFFF)
        oneSide[106] = 70
        let rOneSide = driver.ingestNotification(Self.makeLuxingModbusReply(payload: oneSide), into: &tel, now: Date(), uptime: 8.1)
        XCTAssertEqual(rOneSide.validFrames, 1)
        XCTAssertEqual(tel.maxCellVolts ?? 0, 4.180, accuracy: 0.001)
        XCTAssertNil(tel.minCellVolts)
        XCTAssertNil(tel.deltaCellMillivolts)

        // Invalid/sentinel transitions MUST clear stale cellCount, temps, MOS temp, current, power, capacity & remainingAh
        var degraded = [UInt8](repeating: 0, count: LuxingBMSDriver.realtimeByteCount)
        degraded[0] = 0 // standalone (no cells)
        Self.putUInt32LE(&degraded, at: 22, 76_000) // valid 76.0V
        Self.putInt32LE(&degraded, at: 26, Int32.max) // 0x7FFFFFFF current sentinel
        Self.putUInt16LE(&degraded, at: 92, 0xFFFF)
        Self.putUInt16LE(&degraded, at: 94, 0xFFFF)
        Self.putUInt16LE(&degraded, at: 102, 20_001) // 2000.1Ah out of range -> nil
        degraded[106] = 60
        let rDeg = driver.ingestNotification(Self.makeLuxingModbusReply(payload: degraded), into: &tel, now: Date(), uptime: 8.2)
        XCTAssertEqual(rDeg.validFrames, 1)
        XCTAssertNil(tel.cellCount)
        XCTAssertTrue(tel.cellVoltagesVolts.isEmpty)
        XCTAssertNil(tel.minCellVolts)
        XCTAssertNil(tel.maxCellVolts)
        XCTAssertNil(tel.deltaCellMillivolts)
        XCTAssertTrue(tel.temperaturesC.isEmpty)
        XCTAssertNil(tel.mosfetTempC)
        XCTAssertNil(tel.currentAmps)
        XCTAssertNil(tel.dischargePowerWatts)
        XCTAssertNil(tel.designCapacityAh)
        XCTAssertNil(tel.remainingCapacityAh)
        XCTAssertEqual(tel.socPercent, 60)

        // Coalesced notification: realtime frame with no voltage/SOC (only current after lock) + relay frame must keep telemetryUpdated == true
        var curOnly = [UInt8](repeating: 0, count: LuxingBMSDriver.realtimeByteCount)
        Self.putUInt32LE(&curOnly, at: 22, 0xFFFF_FFFF)
        Self.putInt32LE(&curOnly, at: 26, 500) // -5.0A discharging
        Self.putUInt16LE(&curOnly, at: 102, 0xFFFF)
        curOnly[106] = 0xFF
        var coalesced = Self.makeLuxingModbusReply(payload: curOnly)
        coalesced.append(Self.makeLuxingRelayFrame(relayVoltageMv: 0, brandCode: 0, relayName: ""))
        let rCoal = driver.ingestNotification(coalesced, into: &tel, now: Date(), uptime: 8.4)
        XCTAssertEqual(rCoal.validFrames, 1)
        XCTAssertTrue(rCoal.telemetryUpdated)
        XCTAssertEqual(tel.detectedProtocolLabel, "陆行电量计")
        XCTAssertNil(tel.deviceModel)

        // False long-frame header `01 03 B2` (183B) ahead of authentic 113B realtime frame must resync immediately
        var blockedStream = Self.hexBytes("01 03 B2")
        blockedStream.append(realFrame)
        let resyncDriver = LuxingBMSDriver()
        var resyncTel = BMSTelemetry()
        let rResync = resyncDriver.ingestNotification(blockedStream, into: &resyncTel, now: Date(), uptime: 1.0)
        XCTAssertEqual(rResync.validFrames, 1)
        XCTAssertEqual(resyncTel.packVoltageVolts ?? 0, 79.67, accuracy: 0.005)

        // Legitimate fragmented 108B frame matching pending realtime request must NOT be truncated even if its
        // payload happens to embed a CRC-valid 95B relay frame sequence.
        let fragDriver = LuxingBMSDriver()
        _ = fragDriver.initialHandshakeFrames()
        var craftedRelayPayload = [UInt8](repeating: 0, count: LuxingBMSDriver.relayByteCount)
        Self.putUInt32LE(&craftedRelayPayload, at: 11, 72_000) // aligns to outer payload[8 + 3 + 11 = 22] -> 72.0V
        Self.putInt32LE(&craftedRelayPayload, at: 15, 0)       // aligns to outer payload[8 + 3 + 15 = 26] -> 0.0A
        let craftedRelayFrame = [UInt8](Self.makeLuxingModbusReply(payload: craftedRelayPayload))
        var decoyPayload = [UInt8](repeating: 0, count: LuxingBMSDriver.realtimeByteCount)
        for i in 0..<craftedRelayFrame.count {
            decoyPayload[8 + i] = craftedRelayFrame[i]
        }
        decoyPayload[106] = 75
        let fullDecoyFrame = Self.makeLuxingModbusReply(payload: decoyPayload)
        XCTAssertEqual(fullDecoyFrame.count, 113)
        var fragTel = BMSTelemetry()
        let rFrag1 = fragDriver.ingestNotification(fullDecoyFrame.subdata(in: 0..<106), into: &fragTel, now: Date(), uptime: 1.0)
        XCTAssertEqual(rFrag1.validFrames, 0)
        let rFrag2 = fragDriver.ingestNotification(fullDecoyFrame.subdata(in: 106..<113), into: &fragTel, now: Date(), uptime: 1.1)
        XCTAssertEqual(rFrag2.validFrames, 1)
        XCTAssertEqual(fragTel.packVoltageVolts ?? 0, 72.0, accuracy: 0.005)
        XCTAssertEqual(fragTel.socPercent, 75)

        // Rated-capacity-only 108B frame after lock clears live fields without refreshing watchdog (`validFrames == 0`)
        var capOnlyPayload = [UInt8](repeating: 0, count: LuxingBMSDriver.realtimeByteCount)
        Self.putUInt32LE(&capOnlyPayload, at: 22, 0xFFFF_FFFF)
        Self.putInt32LE(&capOnlyPayload, at: 26, Int32.max)
        Self.putUInt16LE(&capOnlyPayload, at: 102, 1130) // 113.0Ah static only
        capOnlyPayload[106] = 0xFF
        let capOnlyFrame = Self.makeLuxingModbusReply(payload: capOnlyPayload)
        let prevUptime = fragTel.lastUpdatedUptime
        let rCapOnly = fragDriver.ingestNotification(capOnlyFrame, into: &fragTel, now: Date(), uptime: 9.0)
        XCTAssertEqual(rCapOnly.validFrames, 0)
        XCTAssertTrue(rCapOnly.telemetryUpdated)
        XCTAssertNil(fragTel.packVoltageVolts)
        XCTAssertNil(fragTel.currentAmps)
        XCTAssertNil(fragTel.socPercent)
        XCTAssertEqual(fragTel.designCapacityAh ?? 0, 113.0, accuracy: 0.05)
        XCTAssertEqual(fragTel.lastUpdatedUptime, prevUptime)

        // AutoDetect on generic FFE0 must NOT lock LuXing during another candidate's probe window (e.g. JK at t=0s)
        let autoProbeOrder = AutoDetectBMSDriver()
        autoProbeOrder.onConnected(deviceName: "GenericFFE0", activeServiceUUID: "FFE0")
        _ = autoProbeOrder.initialHandshakeFrames() // sends JK handshake, NOT LuXing
        var earlyTel = BMSTelemetry()
        let rEarly = autoProbeOrder.ingestNotification(realFrame, into: &earlyTel, now: Date(), uptime: 0.5)
        XCTAssertEqual(rEarly.validFrames, 0)
        XCTAssertNil(rEarly.detectedKind)

        // All-sentinel & all-zero 108B frames and pre-realtime 90B/96B frames must be rejected (no false AutoDetect lock)
        var sentinelPayload = [UInt8](repeating: 0, count: LuxingBMSDriver.realtimeByteCount)
        Self.putUInt32LE(&sentinelPayload, at: 22, 0xFFFF_FFFF)
        Self.putInt32LE(&sentinelPayload, at: 26, Int32.max)
        Self.putUInt16LE(&sentinelPayload, at: 102, 0xFFFF)
        sentinelPayload[106] = 0xFF
        let allZero108 = Self.makeLuxingModbusReply(payload: [UInt8](repeating: 0, count: LuxingBMSDriver.realtimeByteCount))
        let allZero90 = Self.makeLuxingModbusReply(payload: [UInt8](repeating: 0, count: LuxingBMSDriver.relayByteCount))
        let allZero96 = Self.makeLuxingModbusReply(payload: [UInt8](repeating: 0, count: LuxingBMSDriver.cyclesByteCount))
        for bogus in [Self.makeLuxingModbusReply(payload: sentinelPayload), allZero108, allZero90, allZero96] {
            var freshTel = BMSTelemetry()
            let freshDriver = LuxingBMSDriver()
            let rBogus = freshDriver.ingestNotification(bogus, into: &freshTel, now: Date(), uptime: 1.0)
            XCTAssertEqual(rBogus.validFrames, 0)
            XCTAssertFalse(rBogus.telemetryUpdated)
        }

        // 6. Modbus 0x83 exception BEFORE valid live data must NOT count as valid frame or hijack AutoDetect;
        //    CJ01 devices must exclude LuXing from AutoDetect candidates entirely.
        let exFrame = Self.hexBytes("01 83 02 C0 F1")
        let exDriver = LuxingBMSDriver()
        _ = exDriver.initialHandshakeFrames()
        var exTel = BMSTelemetry()
        let rExBefore = exDriver.ingestNotification(exFrame, into: &exTel, now: Date(), uptime: 1.0)
        XCTAssertEqual(rExBefore.validFrames, 0)
        XCTAssertNotNil(rExBefore.diagnosticMessage)

        let autoGuard = AutoDetectBMSDriver()
        autoGuard.onConnected(deviceName: "CJ01-Test", activeServiceUUID: "FFE0")
        var guardTel = BMSTelemetry()
        for probeFrame in [exFrame, allZero90, allZero96, allZero108, realFrame] {
            let rAutoCJ = autoGuard.ingestNotification(probeFrame, into: &guardTel, now: Date(), uptime: 1.0)
            XCTAssertNotEqual(rAutoCJ.detectedKind, .luxing, "CJ01 must never lock onto LuXing")
        }

        // Exception AFTER valid data advances pending step without refreshing watchdog liveness (`validFrames == 0`)
        let rExAfter = driver.ingestNotification(exFrame, into: &tel, now: Date(), uptime: 8.5)
        XCTAssertEqual(rExAfter.validFrames, 0)

        // End-to-end watchdog test: after 1 valid realtime frame, persistent 0x83 + metadata must still trigger reconnect
        let staleTransport = MockBMSBLETransport()
        staleTransport.simulatedDeviceName = "EM2APP-STALE"
        staleTransport.simulatedServiceUUID = "FFE0"
        let staleClockLock = NSLock()
        var staleNow: TimeInterval = 50.0
        var sentRealtimeOnce = false
        let staleClient = SmartBMSBLEClient(
            transport: staleTransport,
            timing: .init(watchdogTickSec: 0.05, staleFrameMinTimeoutSec: 3.0, writeModeFlipTimeoutSec: 5.0, reconnectBaseDelaySec: 10.0, reconnectMaxDelaySec: 20.0),
            uptimeProvider: { staleClockLock.withLock { staleNow } }
        )
        staleTransport.onWriteHook = { frame, _ in
            if frame == LuxingBMSDriver.realtimeCommand {
                if !sentRealtimeOnce {
                    sentRealtimeOnce = true
                    staleTransport.simulateNotification(realFrame)
                } else {
                    // Alternate rated-capacity-only realtime frame and 0x83 exception: neither may renew watchdog
                    staleTransport.simulateNotification(capOnlyFrame)
                    staleTransport.simulateNotification(exFrame)
                }
            } else if frame == LuxingBMSDriver.relayCommand {
                staleTransport.simulateNotification(relayFrame)
            } else if frame == LuxingBMSDriver.cyclesCommand {
                staleTransport.simulateNotification(cyclesFrame)
            }
        }
        staleClient.connect(config: BMSConfig(enabled: true, kind: .luxing, deviceNameHint: "EM2APP-STALE", pollIntervalSec: 1.5))
        staleClient.syncBarrier()
        staleClient.syncBarrier()
        staleClient.syncBarrier()
        XCTAssertEqual(staleClient.telemetry.socPercent, 83)

        // Advance past staleTimeout (= max(3.0, 1.5*4) = 6.0s) while answering with relay/cycles/0x83 only
        for _ in 0..<8 {
            staleClockLock.withLock { staleNow += 1.0 }
            Thread.sleep(forTimeInterval: 0.06)
            staleClient.syncBarrier()
        }
        if case .reconnecting = staleClient.state {
            // Expected: stale watchdog fired despite relay/cycles/exception replies
        } else {
            XCTFail("Expected stale watchdog reconnect when realtime stops, got state=\(staleClient.state)")
        }
        XCTAssertNil(staleClient.telemetry.socPercent, "Stale SOC must clear on watchdog reconnect")
        staleClient.disconnect()
        staleClient.syncBarrier()

        // 7. AutoDetect with named EM2APP-E005 prefers FFE2 write and locks on first request
        let namedTransport = MockBMSBLETransport()
        namedTransport.simulatedDeviceName = "EM2APP-E005"
        namedTransport.simulatedServiceUUID = "FFE0"
        let namedClient = SmartBMSBLEClient(
            transport: namedTransport,
            timing: .init(watchdogTickSec: 0.05, staleFrameMinTimeoutSec: 20.0, writeModeFlipTimeoutSec: 5.0, reconnectBaseDelaySec: 0.2, reconnectMaxDelaySec: 1.0),
            uptimeProvider: { 10.0 }
        )
        namedTransport.onWriteHook = { frame, _ in
            if frame == LuxingBMSDriver.realtimeCommand {
                namedTransport.simulateNotification(realFrame)
            }
        }
        namedClient.connect(config: BMSConfig(enabled: true, kind: .auto, deviceNameHint: "EM2APP-E005", pollIntervalSec: 3.0))
        namedClient.syncBarrier()
        namedClient.syncBarrier()
        namedClient.syncBarrier()
        XCTAssertEqual(namedTransport.lastConnectedProfile?.preferredWriteUUIDs.first, "FFE2")
        XCTAssertEqual(namedClient.telemetry.detectedKind, .luxing)
        XCTAssertEqual(namedClient.telemetry.socPercent, 83)
        namedClient.disconnect()
        namedClient.syncBarrier()

        // 8. End-to-end AutoDetect on generic FFE0 with renamed LuXing + polarity inversion + strict read-only audit
        let transport = MockBMSBLETransport()
        transport.simulatedDeviceName = "MyCustomMeterEM"
        transport.simulatedServiceUUID = "FFE0"

        let clockLock = NSLock()
        var nowSec: TimeInterval = 120.0
        let seenLock = NSLock()
        var seenFrames: Set<Data> = []
        let client = SmartBMSBLEClient(
            transport: transport,
            timing: .init(watchdogTickSec: 0.05, staleFrameMinTimeoutSec: 25.0, writeModeFlipTimeoutSec: 5.0, reconnectBaseDelaySec: 0.2, reconnectMaxDelaySec: 1.0),
            uptimeProvider: { clockLock.withLock { nowSec } }
        )
        transport.onWriteHook = { frame, _ in
            seenLock.withLock { _ = seenFrames.insert(frame) }
            if frame == LuxingBMSDriver.realtimeCommand {
                transport.simulateNotification(realFrame)
            } else if frame == LuxingBMSDriver.relayCommand {
                transport.simulateNotification(relayFrame)
            } else if frame == LuxingBMSDriver.cyclesCommand {
                transport.simulateNotification(cyclesFrame)
            }
        }
        client.connect(config: BMSConfig(enabled: true, kind: .auto, deviceNameHint: "MyCustomMeterEM", pollIntervalSec: 3.0))
        client.syncBarrier()
        client.syncBarrier()

        func advanceAndWait(_ delta: TimeInterval, until ready: () -> Bool) {
            clockLock.withLock { nowSec += delta }
            let deadline = Date().addingTimeInterval(2.5)
            while Date() < deadline {
                client.syncBarrier()
                if ready() { break }
                Thread.sleep(forTimeInterval: 0.02)
            }
            client.syncBarrier()
        }

        // Probe order on generic FFE0: JK (0s) -> ANT (2.1s) -> Daly (4.2s) -> Yanyang (6.3s) -> Lanbao (8.4s) -> Luxing (10.5s) -> relay (11.0s)
        advanceAndWait(2.1) { seenLock.withLock { seenFrames.contains(ANTBMSDriver.modernStatusCommand) } }
        advanceAndWait(2.1) { seenLock.withLock { seenFrames.contains(DalyBMSDriver.modbusD2Command) } }
        advanceAndWait(2.1) { seenLock.withLock { seenFrames.contains(YanyangBMSDriver.packCommand) } }
        advanceAndWait(2.1) { seenLock.withLock { seenFrames.contains(LanbaoBMSDriver.defaultMainCommand) } }
        advanceAndWait(2.1) { client.telemetry.detectedKind == .luxing && client.telemetry.socPercent == 83 }
        advanceAndWait(0.5) { client.telemetry.detectedProtocolLabel == "陆行电量计（中继：极空）" }

        XCTAssertEqual(client.telemetry.detectedKind, .luxing)
        XCTAssertEqual(client.telemetry.socPercent, 83)
        XCTAssertEqual(client.telemetry.packVoltageVolts ?? 0, 79.67, accuracy: 0.01)
        XCTAssertEqual(client.telemetry.currentAmps ?? 0, -0.10, accuracy: 0.01)
        XCTAssertEqual(client.telemetry.detectedProtocolLabel, "陆行电量计（中继：极空）")

        // Polarity inversion toggle works cleanly for LuXing
        client.updateConfig(BMSConfig(enabled: true, kind: .auto, deviceNameHint: "MyCustomMeterEM", pollIntervalSec: 3.0, invertCurrentDirection: true))
        client.syncBarrier()
        XCTAssertEqual(client.telemetry.currentAmps ?? 0, 0.10, accuracy: 0.01)
        XCTAssertEqual(client.telemetry.dischargePowerWatts ?? 0, -7.967, accuracy: 0.1)

        let allowedStatic: Set<Data> = [
            JikongBMSDriver.deviceInfoCommand,
            JikongBMSDriver.cellInfoCommand,
            ANTBMSDriver.modernStatusCommand,
            ANTBMSDriver.legacyStatusCommand,
            DalyBMSDriver.modbusD2Command,
            DalyBMSDriver.modbus81Command,
            DalyBMSDriver.classicA5Command,
            YanyangBMSDriver.packCommand,
            LanbaoBMSDriver.defaultMainCommand
        ]
        XCTAssertFalse(transport.writtenFrames.isEmpty)
        for frame in transport.writtenFrames {
            XCTAssertTrue(
                allowedStatic.contains(frame) || LuxingBMSDriver.isPermittedReadOnlyCommand(frame),
                "Forbidden non-read-only frame emitted during LuXing auto-detect!"
            )
        }

        client.disconnect()
        client.syncBarrier()
    }

    func testAdaptivePowerCeilingFloatsMonotonicallyAcrossPowerClasses() {
        XCTAssertEqual(adaptivePowerOutputScale(0.0), 500.0, accuracy: 0.01)
        XCTAssertEqual(adaptivePowerOutputScale(420.0), 500.0, accuracy: 0.01)
        XCTAssertEqual(adaptivePowerOutputScale(780.0), 800.0, accuracy: 0.01)
        XCTAssertEqual(adaptivePowerOutputScale(1150.0), 1250.0, accuracy: 0.01)
        XCTAssertEqual(adaptivePowerOutputScale(2400.0), 2500.0, accuracy: 0.01)
        XCTAssertEqual(adaptivePowerOutputScale(2800.0), 3000.0, accuracy: 0.01)
        XCTAssertEqual(adaptivePowerOutputScale(3420.0), 3500.0, accuracy: 0.01)
        XCTAssertEqual(adaptivePowerOutputScale(12400.0), 13000.0, accuracy: 0.01)

        XCTAssertEqual(adaptivePowerRegenScale(0.0), 200.0, accuracy: 0.01)
        XCTAssertEqual(adaptivePowerRegenScale(160.0), 200.0, accuracy: 0.01)
        XCTAssertEqual(adaptivePowerRegenScale(350.0), 400.0, accuracy: 0.01)
        XCTAssertEqual(adaptivePowerRegenScale(1400.0), 1500.0, accuracy: 0.01)
        XCTAssertEqual(adaptivePowerRegenScale(3200.0), 3500.0, accuracy: 0.01)
    }

    func testSmartBMSBackgroundStandbyPausesPollingAndDefersReconnect() {
        let transport = MockBMSBLETransport()
        transport.simulatedDeviceName = "JK-BMS-Standby"
        transport.simulatedServiceUUID = "FFE0"
        let clockLock = NSLock()
        var nowSec = 10.0
        let client = SmartBMSBLEClient(
            transport: transport,
            timing: SmartBMSBLEClient.TimingConfig(
                watchdogTickSec: 0.04,
                staleFrameMinTimeoutSec: 20.0,
                writeModeFlipTimeoutSec: 5.0,
                reconnectBaseDelaySec: 0.04,
                reconnectMaxDelaySec: 0.08
            ),
            uptimeProvider: { clockLock.withLock { nowSec } }
        )
        client.connect(config: BMSConfig(enabled: true, kind: .jikong, deviceNameHint: "JK-BMS-Standby", pollIntervalSec: 0.2))
        client.syncBarrier()
        Thread.sleep(forTimeInterval: 0.1)
        client.syncBarrier()
        XCTAssertGreaterThan(transport.writtenFrames.count, 0)

        client.setBackgroundStandbyMode(true)
        client.syncBarrier()
        let writesAtStandby = transport.writtenFrames.count
        clockLock.withLock { nowSec += 10.0 }
        Thread.sleep(forTimeInterval: 0.18)
        client.syncBarrier()
        XCTAssertEqual(transport.writtenFrames.count, writesAtStandby, "BMS must not emit poll writes in standby")

        let connectsBeforeDrop = transport.connectCount
        transport.simulateUnexpectedDisconnect(reason: "后台断链")
        Thread.sleep(forTimeInterval: 0.18)
        client.syncBarrier()
        XCTAssertEqual(transport.connectCount, connectsBeforeDrop, "BMS must defer reconnect during standby")

        client.setBackgroundStandbyMode(false)
        let waitReconn = Date().addingTimeInterval(1.0)
        while Date() < waitReconn && transport.connectCount <= connectsBeforeDrop {
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertGreaterThan(transport.connectCount, connectsBeforeDrop, "Exiting BMS standby must resume deferred reconnect")
        client.disconnect()
        client.syncBarrier()

        // Connecting while already in standby must defer initial 0x97 handshake until wake
        let bgTransport = MockBMSBLETransport()
        bgTransport.simulatedDeviceName = "JK-BMS-BgConnect"
        bgTransport.simulatedServiceUUID = "FFE0"
        let bgClient = SmartBMSBLEClient(
            transport: bgTransport,
            timing: SmartBMSBLEClient.TimingConfig(
                watchdogTickSec: 0.04,
                staleFrameMinTimeoutSec: 20.0,
                writeModeFlipTimeoutSec: 5.0,
                reconnectBaseDelaySec: 0.04,
                reconnectMaxDelaySec: 0.08
            ),
            uptimeProvider: { clockLock.withLock { nowSec } }
        )
        bgClient.setBackgroundStandbyMode(true)
        bgClient.connect(config: BMSConfig(enabled: true, kind: .jikong, deviceNameHint: "JK-BMS-BgConnect", pollIntervalSec: 0.5))
        bgClient.syncBarrier()
        Thread.sleep(forTimeInterval: 0.1)
        bgClient.syncBarrier()
        XCTAssertTrue(bgClient.state.isConnected)
        XCTAssertEqual(bgTransport.writtenFrames.count, 0, "Connected-in-standby BMS must not write handshake while suspended")

        bgClient.setBackgroundStandbyMode(false)
        bgClient.syncBarrier()
        XCTAssertTrue(
            bgTransport.writtenFrames.contains(JikongBMSDriver.deviceInfoCommand),
            "Exiting standby after background connect must immediately emit JK 0x97 initialHandshakeFrames"
        )
        bgClient.disconnect()
        bgClient.syncBarrier()
    }

    func testBatteryResolverPreferIntegratedSOCWithSmartBMSAndFallbackChain() throws {
        // 1. Legacy BatterySettingsConfig JSON without `preferIntegratedSOC` decodes cleanly with default false
        let legacyJSON = """
        {"xiaohaEnabled":true,"xiaohaScanIntervalSec":30,"voltagePlatform":"72v","batteryChemistry":"lfp","batteryCapacityAh":78,"forceVoltageSimulation":false}
        """.data(using: .utf8)!
        let decodedCfg = try JSONDecoder().decode(BatterySettingsConfig.self, from: legacyJSON)
        XCTAssertTrue(decodedCfg.xiaohaEnabled)
        XCTAssertEqual(decodedCfg.voltagePlatform, .v72)
        XCTAssertEqual(decodedCfg.batteryChemistry, .lfp)
        XCTAssertEqual(decodedCfg.batteryCapacityAh, 78.0, accuracy: 0.01)
        XCTAssertFalse(decodedCfg.forceVoltageSimulation)
        XCTAssertFalse(decodedCfg.preferIntegratedSOC)

        // 2. Default preferIntegratedSOC == false: even with forceVoltageSimulation == true, BMS returns native SOC
        let resolver = BatteryTelemetryResolver(bmsStaleTimeoutSec: 15.0)
        var bms = BMSTelemetry()
        bms.socPercent = 55
        bms.packVoltageVolts = 79.44 // 24S LFP 70% OCV (3.31V * 24)
        bms.currentAmps = 0.0
        bms.deltaCellMillivolts = 12
        bms.detectedKind = .daly
        bms.detectedProtocolLabel = "达锂 / 百衡"
        bms.lastUpdatedUptime = 100.0
        bms.refreshDerivedMetrics()

        let forceOnlyCfg = BatterySettingsConfig(
            voltagePlatform: .v72,
            batteryChemistry: .lfp,
            batteryCapacityAh: 78.0,
            forceVoltageSimulation: true,
            preferIntegratedSOC: false
        )
        let nativeBmsRes = resolver.resolve(
            isDemoMode: false,
            demoPercent: nil,
            demoVoltage: nil,
            bleConnected: false,
            bleBatteryPercent: nil,
            bleVoltageVolts: nil,
            blePowerWatts: nil,
            xiaohaReading: nil,
            config: forceOnlyCfg,
            uptime: 101.0,
            bmsEnabled: true,
            bmsConnected: true,
            bmsTelemetry: bms,
            bmsDeviceName: "LFP-78Ah"
        )
        XCTAssertEqual(nativeBmsRes.sourceKind, .smartBMS)
        XCTAssertEqual(nativeBmsRes.percent, 55)
        XCTAssertFalse(nativeBmsRes.isEstimated)
        XCTAssertEqual(nativeBmsRes.summaryText, "BMS 55% | 电压 79.4V")

        // 3. Orthogonal semantics: preferIntegratedSOC == true must NOT override vehicle BLE native SOC when BMS is offline
        let integratedCfg = BatterySettingsConfig(
            voltagePlatform: .v72,
            batteryChemistry: .lfp,
            batteryCapacityAh: 78.0,
            forceVoltageSimulation: false,
            preferIntegratedSOC: true
        )
        let bleNativeRes = resolver.resolve(
            isDemoMode: false,
            demoPercent: nil,
            demoVoltage: nil,
            bleConnected: true,
            bleBatteryPercent: 80,
            bleVoltageVolts: 78.5,
            blePowerWatts: 500.0,
            xiaohaReading: nil,
            config: integratedCfg,
            uptime: 102.0,
            bmsEnabled: false,
            bmsConnected: false,
            bmsTelemetry: nil,
            bmsDeviceName: nil
        )
        XCTAssertEqual(bleNativeRes.sourceKind, .vehicleBLE)
        XCTAssertEqual(bleNativeRes.percent, 80)
        XCTAssertFalse(bleNativeRes.isEstimated)

        // 4. BMS-only 72V 24S LFP 78Ah with preferIntegratedSOC == true:
        //    uses BMS pack voltage + discharge power (-(V * I)) for smooth integration while keeping all BMS fields
        let bmsResolver = BatteryTelemetryResolver(bmsStaleTimeoutSec: 15.0)
        var freshInitialBms = bms
        freshInitialBms.lastUpdatedUptime = 200.0
        let initialRes = bmsResolver.resolve(
            isDemoMode: false,
            demoPercent: nil,
            demoVoltage: nil,
            bleConnected: false,
            bleBatteryPercent: nil,
            bleVoltageVolts: nil,
            blePowerWatts: nil,
            xiaohaReading: nil,
            config: integratedCfg,
            uptime: 200.0,
            bmsEnabled: true,
            bmsConnected: true,
            bmsTelemetry: freshInitialBms,
            bmsDeviceName: "LFP-78Ah"
        )
        XCTAssertEqual(initialRes.sourceKind, .smartBMS)
        XCTAssertTrue(initialRes.isEstimated)
        XCTAssertEqual(initialRes.percent, 70)
        XCTAssertEqual(initialRes.nominalVoltage, 72)
        XCTAssertEqual(initialRes.voltageVolts ?? 0, 79.44, accuracy: 0.01)
        XCTAssertEqual(initialRes.bmsDeviceName, "LFP-78Ah")
        XCTAssertEqual(initialRes.bmsProtocolLabel, "达锂 / 百衡")
        XCTAssertEqual(initialRes.bmsCurrentAmps ?? 99, 0.0, accuracy: 0.01)
        XCTAssertEqual(initialRes.bmsDeltaCellMv, 12)
        XCTAssertEqual(initialRes.summaryText, "BMS 估算 ~70% | 电压 79.4V")

        // Verify theme presentation clearly tags estimated BMS SOC as "估算" (not native "BMS")
        let estSnap = TelemetrySnapshot(
            vehicleBatteryPercent: initialRes.percent,
            vehicleBatteryVoltage: initialRes.voltageVolts,
            batterySourceKind: initialRes.sourceKind,
            batteryIsEstimated: initialRes.isEstimated
        )
        let estPres = resolveBatteryPresentation(s: estSnap)
        XCTAssertTrue(estPres.isEstimated)
        XCTAssertEqual(estPres.tag, "估算")
        XCTAssertEqual(estPres.percentText, "~70%")
        XCTAssertEqual(estPres.compactLabel, "估 70%")

        // Under heavy discharge (currentAmps = -45A -> +3465W), voltage-lookup BMS SOC plummets to 22%,
        // while App energy integration stays smooth and trends gently downward (correct discharge sign!)
        var loadBms = bms
        loadBms.socPercent = 22
        loadBms.packVoltageVolts = 77.0
        loadBms.currentAmps = -45.0
        loadBms.dischargePowerWatts = nil // deliberately leave nil to verify -(V * I) fallback derivation
        var lastLoadRes = initialRes
        for sec in 1...30 {
            loadBms.lastUpdatedUptime = 200.0 + Double(sec)
            lastLoadRes = bmsResolver.resolve(
                isDemoMode: false,
                demoPercent: nil,
                demoVoltage: nil,
                bleConnected: false,
                bleBatteryPercent: nil,
                bleVoltageVolts: nil,
                blePowerWatts: nil,
                xiaohaReading: nil,
                config: integratedCfg,
                uptime: 200.0 + Double(sec),
                bmsEnabled: true,
                bmsConnected: true,
                bmsTelemetry: loadBms,
                bmsDeviceName: "LFP-78Ah"
            )
        }
        XCTAssertTrue(lastLoadRes.isEstimated)
        XCTAssertEqual(lastLoadRes.sourceKind, .smartBMS)
        XCTAssertEqual(lastLoadRes.bmsDeltaCellMv, 12)
        XCTAssertEqual(lastLoadRes.bmsCurrentAmps ?? 0, -45.0, accuracy: 0.01)
        XCTAssertTrue((60...69).contains(lastLoadRes.percent ?? -1), "Heavy discharge should stay smooth and drop gently below 70%, got \(String(describing: lastLoadRes.percent))")

        // Under regen / charging (currentAmps = +25A -> -2000W), integrated SOC must not drop further
        var regenBms = bms
        regenBms.socPercent = 95
        regenBms.packVoltageVolts = 80.0
        regenBms.currentAmps = 25.0
        regenBms.refreshDerivedMetrics()
        var lastRegenRes = lastLoadRes
        for sec in 31...60 {
            regenBms.lastUpdatedUptime = 200.0 + Double(sec)
            lastRegenRes = bmsResolver.resolve(
                isDemoMode: false,
                demoPercent: nil,
                demoVoltage: nil,
                bleConnected: false,
                bleBatteryPercent: nil,
                bleVoltageVolts: nil,
                blePowerWatts: nil,
                xiaohaReading: nil,
                config: integratedCfg,
                uptime: 200.0 + Double(sec),
                bmsEnabled: true,
                bmsConnected: true,
                bmsTelemetry: regenBms,
                bmsDeviceName: "LFP-78Ah"
            )
        }
        XCTAssertGreaterThanOrEqual(lastRegenRes.percent ?? 0, lastLoadRes.percent ?? 100)

        // 5. Full BMS disconnect resets estimator so a reconnected freshly-charged pack snaps cleanly to 100%
        _ = bmsResolver.resolve(
            isDemoMode: false,
            demoPercent: nil,
            demoVoltage: nil,
            bleConnected: false,
            bleBatteryPercent: nil,
            bleVoltageVolts: nil,
            blePowerWatts: nil,
            xiaohaReading: nil,
            config: integratedCfg,
            uptime: 270.0,
            bmsEnabled: true,
            bmsConnected: false,
            bmsTelemetry: nil,
            bmsDeviceName: nil
        )
        var chargedBms = bms
        chargedBms.socPercent = 98
        chargedBms.packVoltageVolts = 84.0
        chargedBms.currentAmps = 0.0
        chargedBms.lastUpdatedUptime = 300.0
        chargedBms.refreshDerivedMetrics()
        let reconnectedRes = bmsResolver.resolve(
            isDemoMode: false,
            demoPercent: nil,
            demoVoltage: nil,
            bleConnected: false,
            bleBatteryPercent: nil,
            bleVoltageVolts: nil,
            blePowerWatts: nil,
            xiaohaReading: nil,
            config: integratedCfg,
            uptime: 301.0,
            bmsEnabled: true,
            bmsConnected: true,
            bmsTelemetry: chargedBms,
            bmsDeviceName: "LFP-78Ah"
        )
        XCTAssertTrue(reconnectedRes.isEstimated)
        XCTAssertEqual(reconnectedRes.percent, 100)

        // 6. BLE -> BMS input fallback chain: BLE takes priority when connected, and dropping BLE keeps BMS estimate warm
        let comboResolver = BatteryTelemetryResolver(bmsStaleTimeoutSec: 15.0)
        var comboBms = bms
        comboBms.socPercent = 40
        comboBms.packVoltageVolts = 78.48 // 50% OCV
        comboBms.currentAmps = -15.0
        comboBms.lastUpdatedUptime = 400.0
        comboBms.refreshDerivedMetrics()
        let bleFirstRes = comboResolver.resolve(
            isDemoMode: false,
            demoPercent: nil,
            demoVoltage: nil,
            bleConnected: true,
            bleBatteryPercent: 50,
            bleVoltageVolts: 80.64, // 24S LFP 90% OCV -> estimator starts from BLE
            blePowerWatts: 0.0,
            xiaohaReading: nil,
            config: integratedCfg,
            uptime: 400.0,
            bmsEnabled: true,
            bmsConnected: true,
            bmsTelemetry: comboBms,
            bmsDeviceName: "LFP-78Ah"
        )
        XCTAssertTrue(bleFirstRes.isEstimated)
        XCTAssertEqual(bleFirstRes.percent, 90)
        XCTAssertEqual(bleFirstRes.voltageVolts ?? 0, 78.48, accuracy: 0.01)

        // BLE drops while BMS stays online -> estimator must NOT reset mid-ride (stays near 90%, does not snap to 50%)
        comboBms.lastUpdatedUptime = 401.0
        let bleDroppedRes = comboResolver.resolve(
            isDemoMode: false,
            demoPercent: nil,
            demoVoltage: nil,
            bleConnected: false,
            bleBatteryPercent: nil,
            bleVoltageVolts: nil,
            blePowerWatts: nil,
            xiaohaReading: nil,
            config: integratedCfg,
            uptime: 401.0,
            bmsEnabled: true,
            bmsConnected: true,
            bmsTelemetry: comboBms,
            bmsDeviceName: "LFP-78Ah"
        )
        XCTAssertTrue(bleDroppedRes.isEstimated)
        XCTAssertGreaterThanOrEqual(bleDroppedRes.percent ?? 0, 85)

        // 7. Out-of-traction-range BMS voltage (e.g. 12V aux pack) gracefully falls back to BMS native SOC
        var lowVoltBms = BMSTelemetry()
        lowVoltBms.socPercent = 88
        lowVoltBms.packVoltageVolts = 13.2
        lowVoltBms.lastUpdatedUptime = 500.0
        let fallbackNativeRes = BatteryTelemetryResolver().resolve(
            isDemoMode: false,
            demoPercent: nil,
            demoVoltage: nil,
            bleConnected: false,
            bleBatteryPercent: nil,
            bleVoltageVolts: nil,
            blePowerWatts: nil,
            xiaohaReading: nil,
            config: integratedCfg,
            uptime: 501.0,
            bmsEnabled: true,
            bmsConnected: true,
            bmsTelemetry: lowVoltBms,
            bmsDeviceName: "Aux-12V"
        )
        XCTAssertEqual(fallbackNativeRes.sourceKind, .smartBMS)
        XCTAssertEqual(fallbackNativeRes.percent, 88)
        XCTAssertFalse(fallbackNativeRes.isEstimated)
    }

    // MARK: - Round 6 Mandatory Regression Scenarios 3–4 (NAV-14)

    /// Controllable asynchronous transport for testing out-of-order / late transport events through
    /// the REAL `SmartBMSBLEClient` callback entry points (`onConnectedAttempt`, `onDisconnectedAttempt`, `onNotificationAttempt`).
    private final class ControllableAttemptBMSTransport: BMSBLETransport {
        var adapterState: BLEAdapterState = .poweredOn
        var onDiscoveredDevice: ((BLEDiscoveredDevice) -> Void)?
        var onConnected: ((String, String, String?) -> Void)?
        var onDisconnected: ((String?) -> Void)?
        var onNotification: ((Data) -> Void)?
        var onLog: ((String) -> Void)?
        var onConnectedAttempt: ((UInt64, String, String, String?) -> Void)?
        var onDisconnectedAttempt: ((UInt64, String?) -> Void)?
        var onNotificationAttempt: ((UInt64, Data) -> Void)?

        struct ConnectCall {
            let deviceID: String?
            let nameHint: String
            let attemptToken: UInt64
        }

        private let lock = NSLock()
        private(set) var connectCalls: [ConnectCall] = []
        private(set) var disconnectCount: Int = 0

        func startScan() {}
        func stopScan() {}

        func connect(deviceID: String?, nameHint: String, profile: BMSBLEProfile) {
            connect(deviceID: deviceID, nameHint: nameHint, profile: profile, attemptToken: 0)
        }

        func connect(deviceID: String?, nameHint: String, profile: BMSBLEProfile, attemptToken: UInt64) {
            lock.withLock {
                connectCalls.append(ConnectCall(deviceID: deviceID, nameHint: nameHint, attemptToken: attemptToken))
            }
        }

        func disconnect() {
            lock.withLock { disconnectCount += 1 }
        }

        func write(_ data: Data, preferWithResponse: Bool) {}

        func emitConnected(token: UInt64, name: String, id: String, serviceUUID: String? = "FFE0") {
            onConnectedAttempt?(token, name, id, serviceUUID)
        }

        func emitDisconnected(token: UInt64, reason: String?) {
            onDisconnectedAttempt?(token, reason)
        }

        func emitNotification(token: UInt64, data: Data) {
            onNotificationAttempt?(token, data)
        }
    }

    private static func makeYanyangSocFrame(soc: Int, designAh: Double, remAh: Double) -> Data {
        makeYanyangSocTempCapReply(
            balTempC: 25,
            mosTempC: 30,
            temp1C: 24,
            temp2C: 25,
            designDeciAh: UInt16(max(0, Int((designAh * 10.0).rounded()))),
            actualDeciAh: UInt16(max(0, Int((remAh * 10.0).rounded()))),
            soc: UInt8(max(0, min(100, soc)))
        )
    }

    /// Round 6 Scenario 3 (NAV-14):
    /// Request A -> switch to Request B -> A's late `onConnected` arrives ->
    /// (a) B succeeds: A MUST be dropped, generation & preferred device stay B;
    /// (b) B fails: A MUST STILL be dropped, client must NOT adopt A or overwrite preferred device with A.
    func testRound6_Scenario03_LateConnectedFromDeviceAIsRejectedWhenSwitchingToDeviceB() {
        let transport = ControllableAttemptBMSTransport()
        let nowUptime: TimeInterval = 100.0
        let client = SmartBMSBLEClient(transport: transport, uptimeProvider: { nowUptime })

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"

        var envelopes: [BMSLiveUpdateEnvelope] = []
        var preferredDeviceUpdates: [(String, String, UInt64)] = []
        client.onLiveUpdate = { envelopes.append($0) }
        client.onConnectedDeviceUpdatedWithGeneration = { name, id, gen in
            preferredDeviceUpdates.append((name, id, gen))
        }

        let cfgA = BMSConfig(enabled: true, kind: .yanyang, deviceNameHint: "YY-A", preferredDeviceID: uuidA)
        let cfgB = BMSConfig(enabled: true, kind: .yanyang, deviceNameHint: "YY-B", preferredDeviceID: uuidB)

        // 1. Request A, then switch to Request B before A connects
        client.connect(config: cfgA)
        client.syncBarrier()
        client.connect(config: cfgB)
        client.syncBarrier()

        XCTAssertEqual(transport.connectCalls.count, 2)
        let tokenA = transport.connectCalls[0].attemptToken
        let tokenB = transport.connectCalls[1].attemptToken
        XCTAssertGreaterThan(tokenB, tokenA)
        let genBeforeLateA = client.connectionGeneration

        // 2. Late `onConnected` from A arrives while B is still connecting -> MUST BE REJECTED!
        transport.emitConnected(token: tokenA, name: "YY-A", id: uuidA)
        client.syncBarrier()
        XCTAssertEqual(client.connectionGeneration, genBeforeLateA, "Late A connect must NOT allocate a new generation")
        XCTAssertNil(client.connectedDeviceID, "Late A connect must NOT become connectedDeviceID")
        XCTAssertEqual(client.state, .connecting)
        XCTAssertTrue(preferredDeviceUpdates.isEmpty, "Late A connect must NOT fire preferred-device persistence callback")

        // 3a. B now connects normally -> succeeds cleanly with UUID B
        transport.emitConnected(token: tokenB, name: "YY-B", id: uuidB)
        client.syncBarrier()
        XCTAssertEqual(client.connectedDeviceID, uuidB)
        XCTAssertEqual(client.state, .connected(deviceName: "YY-B"))
        XCTAssertEqual(preferredDeviceUpdates.last?.1, uuidB)

        // 3b. Sub-case: A request -> B request -> A late connect -> B fails to connect
        preferredDeviceUpdates.removeAll()
        client.connect(config: cfgA)
        client.syncBarrier()
        client.connect(config: cfgB)
        client.syncBarrier()
        let tokenA2 = transport.connectCalls[2].attemptToken
        let tokenB2 = transport.connectCalls[3].attemptToken

        transport.emitConnected(token: tokenA2, name: "YY-A", id: uuidA)
        client.syncBarrier()
        XCTAssertNil(client.connectedDeviceID)
        XCTAssertTrue(preferredDeviceUpdates.isEmpty)

        transport.emitDisconnected(token: tokenB2, reason: "建链失败")
        client.syncBarrier()
        XCTAssertNil(client.connectedDeviceID)
        XCTAssertFalse(client.state.isConnected)
        XCTAssertTrue(preferredDeviceUpdates.isEmpty, "Failed B must never adopt late A")

        client.disconnect()
        client.syncBarrier()
    }

    /// Round 6 Scenario 4 (NAV-14):
    /// (a) A connected -> switch to B connected -> A's late notification & late disconnect are ignored;
    /// (b) Same UUID reconnect -> old attempt's late notification & disconnect are ignored;
    /// (c) User cancels/disconnects -> late `onConnected` is ignored.
    func testRound6_Scenario04_LateNotificationsDisconnectsSameUuidReconnectAndCancelAreIsolated() {
        let transport = ControllableAttemptBMSTransport()
        var nowUptime: TimeInterval = 200.0
        let client = SmartBMSBLEClient(transport: transport, uptimeProvider: { nowUptime })

        let uuidA = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
        let uuidB = "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"
        let frameA85 = Self.makeYanyangSocFrame(soc: 85, designAh: 50, remAh: 42.5)
        let frameB20 = Self.makeYanyangSocFrame(soc: 20, designAh: 30, remAh: 6.0)
        let frameB18 = Self.makeYanyangSocFrame(soc: 18, designAh: 30, remAh: 5.4)

        // 1. Connect A (85%), then switch to B (20%)
        client.connect(config: BMSConfig(enabled: true, kind: .yanyang, deviceNameHint: "YY-A", preferredDeviceID: uuidA))
        client.syncBarrier()
        let tokenA = transport.connectCalls.last!.attemptToken
        transport.emitConnected(token: tokenA, name: "YY-A", id: uuidA)
        transport.emitNotification(token: tokenA, data: frameA85)
        client.syncBarrier()
        XCTAssertEqual(client.telemetry.socPercent, 85)

        client.connect(config: BMSConfig(enabled: true, kind: .yanyang, deviceNameHint: "YY-B", preferredDeviceID: uuidB))
        client.syncBarrier()
        let tokenB1 = transport.connectCalls.last!.attemptToken
        transport.emitConnected(token: tokenB1, name: "YY-B", id: uuidB)
        nowUptime = 201.0
        transport.emitNotification(token: tokenB1, data: frameB20)
        client.syncBarrier()
        XCTAssertEqual(client.connectedDeviceID, uuidB)
        XCTAssertEqual(client.telemetry.socPercent, 20)

        // Late notification AND late disconnect from A -> MUST NOT pollute B or drop B's connection!
        let genB1 = client.connectionGeneration
        transport.emitNotification(token: tokenA, data: frameA85)
        transport.emitDisconnected(token: tokenA, reason: "A 迟到断连")
        client.syncBarrier()
        XCTAssertEqual(client.connectedDeviceID, uuidB)
        XCTAssertTrue(client.state.isConnected, "Late disconnect from A must NOT drop B")
        XCTAssertEqual(client.connectionGeneration, genB1)
        XCTAssertEqual(client.telemetry.socPercent, 20, "Late notification from A must NOT pollute B")

        // 2. Same UUID B reconnect (tokenB2) -> late notification & disconnect from tokenB1 are ignored
        client.connect(config: BMSConfig(enabled: true, kind: .yanyang, deviceNameHint: "YY-B", preferredDeviceID: uuidB))
        client.syncBarrier()
        let tokenB2 = transport.connectCalls.last!.attemptToken
        XCTAssertGreaterThan(tokenB2, tokenB1)
        transport.emitConnected(token: tokenB2, name: "YY-B", id: uuidB)
        nowUptime = 202.0
        transport.emitNotification(token: tokenB2, data: frameB18)
        client.syncBarrier()
        XCTAssertEqual(client.telemetry.socPercent, 18)

        let genB2 = client.connectionGeneration
        transport.emitNotification(token: tokenB1, data: frameB20)
        transport.emitDisconnected(token: tokenB1, reason: "同UUID旧代次断连")
        client.syncBarrier()
        XCTAssertTrue(client.state.isConnected, "Old attempt disconnect on same UUID must NOT drop new session")
        XCTAssertEqual(client.connectionGeneration, genB2)
        XCTAssertEqual(client.telemetry.socPercent, 18, "Old attempt notification on same UUID must NOT overwrite 18%")

        // 3. User actively disconnects -> late connect from previous token is ignored
        client.connect(config: BMSConfig(enabled: true, kind: .yanyang, deviceNameHint: "YY-A", preferredDeviceID: uuidA))
        client.syncBarrier()
        let tokenCancelled = transport.connectCalls.last!.attemptToken
        client.disconnect()
        client.syncBarrier()
        let genAfterCancel = client.connectionGeneration
        transport.emitConnected(token: tokenCancelled, name: "YY-A", id: uuidA)
        client.syncBarrier()
        XCTAssertEqual(client.state, .disconnected)
        XCTAssertNil(client.connectedDeviceID)
        XCTAssertEqual(client.connectionGeneration, genAfterCancel)
    }

    // MARK: - Round 7 Mandatory Regressions (NAV-16, NAV-17)

    /// Round 7 Scenario 1 (NAV-16):
    /// Same CBPeripheral instance P reconnected before prior cancel finishes:
    /// lifecycle coordinator MUST serialize reconnect and drain late didDisconnect(P) without ever
    /// emitting a disconnect under the new attemptToken or tearing down the new link.
    func testRound7_Scenario01_SamePeripheralReconnectDrainsLateDisconnectWithoutStealingNewToken() {
        let uuidP = "11111111-2222-3333-4444-555555555555"
        var lifecycle = BMSConnectionLifecycleCoordinator()

        // 1. Connect P under attemptToken = 1 -> ready
        XCTAssertEqual(lifecycle.beginRequest(attemptToken: 1, targetDeviceID: uuidP, nameHint: "YY-P"), .none)
        XCTAssertEqual(
            lifecycle.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY-P"], isSavedUUIDAttempt: true),
            .connectNow(peripheralKey: uuidP, attemptToken: 1)
        )
        XCTAssertEqual(lifecycle.handleDidConnect(peripheralKey: uuidP), .proceedDiscoverServices(attemptToken: 1, channelToken: 1))
        XCTAssertEqual(lifecycle.handleChannelReady(peripheralKey: uuidP), .emitConnected(attemptToken: 1, channelToken: 1))
        XCTAssertEqual(lifecycle.handleNotification(peripheralKey: uuidP), .emitNotification(attemptToken: 1))

        // 2. Reconnect SAME peripheral P under attemptToken = 2 -> old link moves to cancelling queue
        XCTAssertEqual(
            lifecycle.beginRequest(attemptToken: 2, targetDeviceID: uuidP, nameHint: "YY-P"),
            .cancelPeripheral(peripheralKey: uuidP, cancelledToken: 1)
        )
        // CoreBluetooth retrievePeripherals returns the SAME peripheral P -> MUST defer until old cancel drains
        XCTAssertEqual(
            lifecycle.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY-P"], isSavedUUIDAttempt: true),
            .deferUntilCancelDrains(peripheralKey: uuidP, attemptToken: 2)
        )
        XCTAssertNil(lifecycle.activeLink, "New link must not share physical lifecycle before old cancel finishes")

        // 3. Late didDisconnectPeripheral(P) from attempt 1 arrives -> drains cancel & starts deferred connect(token=2)
        //    MUST NOT emitDisconnected(attemptToken: 2)!
        XCTAssertEqual(
            lifecycle.handleTermination(peripheralKey: uuidP),
            .startDeferredConnect(peripheralKey: uuidP, attemptToken: 2, isSavedUUIDAttempt: true)
        )
        XCTAssertEqual(lifecycle.activeLink?.attemptToken, 2)
        XCTAssertEqual(lifecycle.activeLink?.phase, .connecting)

        // 4. New attempt 2 connects & becomes ready cleanly with token 2
        XCTAssertEqual(lifecycle.handleDidConnect(peripheralKey: uuidP), .proceedDiscoverServices(attemptToken: 2, channelToken: 1))
        XCTAssertEqual(lifecycle.handleChannelReady(peripheralKey: uuidP), .emitConnected(attemptToken: 2, channelToken: 1))
        XCTAssertEqual(lifecycle.handleNotification(peripheralKey: uuidP), .emitNotification(attemptToken: 2))
    }

    /// Round 7 Scenario 2 (NAV-16):
    /// Late didFailToConnect, late channelReady/notification, 3x consecutive same-UUID reconnects,
    /// A->B->C interleaved switching, explicit cancel, and Bluetooth poweredOff -> poweredOn recovery.
    func testRound7_Scenario02_LateFailReadyNotificationTripleReconnectSwitchCancelAndBtOffRecovery() {
        let uuidA = "AAAAAAAA-1111-1111-1111-111111111111"
        let uuidB = "BBBBBBBB-2222-2222-2222-222222222222"
        let uuidC = "CCCCCCCC-3333-3333-3333-333333333333"
        var lifecycle = BMSConnectionLifecycleCoordinator()

        // 1. Triple consecutive reconnects on same UUID A (tokens 1 -> 2 -> 3)
        _ = lifecycle.beginRequest(attemptToken: 1, targetDeviceID: uuidA, nameHint: "YY-A")
        _ = lifecycle.initiatePeripheral(peripheralKey: uuidA, candidateNames: ["YY-A"], isSavedUUIDAttempt: true)
        XCTAssertEqual(lifecycle.beginRequest(attemptToken: 2, targetDeviceID: uuidA, nameHint: "YY-A"), .cancelPeripheral(peripheralKey: uuidA, cancelledToken: 1))
        XCTAssertEqual(lifecycle.initiatePeripheral(peripheralKey: uuidA, candidateNames: ["YY-A"], isSavedUUIDAttempt: true), .deferUntilCancelDrains(peripheralKey: uuidA, attemptToken: 2))
        // Before cancel(1) drains, user triggers attempt 3 -> replaces deferred(2) cleanly
        XCTAssertEqual(lifecycle.beginRequest(attemptToken: 3, targetDeviceID: uuidA, nameHint: "YY-A"), .none)
        XCTAssertEqual(lifecycle.initiatePeripheral(peripheralKey: uuidA, candidateNames: ["YY-A"], isSavedUUIDAttempt: true), .deferUntilCancelDrains(peripheralKey: uuidA, attemptToken: 3))
        // Late channelReady / notification while deferred must be ignored
        XCTAssertEqual(lifecycle.handleChannelReady(peripheralKey: uuidA), .ignoreStale)
        XCTAssertEqual(lifecycle.handleNotification(peripheralKey: uuidA), .ignoreStale)
        // Late didFailToConnect from attempt 1 drains cancel queue & launches ONLY attempt 3 (never attempt 2)
        XCTAssertEqual(
            lifecycle.handleTermination(peripheralKey: uuidA),
            .startDeferredConnect(peripheralKey: uuidA, attemptToken: 3, isSavedUUIDAttempt: true)
        )
        XCTAssertEqual(lifecycle.handleDidConnect(peripheralKey: uuidA), .proceedDiscoverServices(attemptToken: 3, channelToken: 1))
        XCTAssertEqual(lifecycle.handleChannelReady(peripheralKey: uuidA), .emitConnected(attemptToken: 3, channelToken: 1))

        // 2. Rapid A -> B -> C switch with interleaved late callbacks from A and B
        XCTAssertEqual(lifecycle.beginRequest(attemptToken: 4, targetDeviceID: uuidB, nameHint: "YY-B"), .cancelPeripheral(peripheralKey: uuidA, cancelledToken: 3))
        XCTAssertEqual(lifecycle.initiatePeripheral(peripheralKey: uuidB, candidateNames: ["YY-B"], isSavedUUIDAttempt: true), .connectNow(peripheralKey: uuidB, attemptToken: 4))
        XCTAssertEqual(lifecycle.beginRequest(attemptToken: 5, targetDeviceID: uuidC, nameHint: "YY-C"), .cancelPeripheral(peripheralKey: uuidB, cancelledToken: 4))
        XCTAssertEqual(lifecycle.initiatePeripheral(peripheralKey: uuidC, candidateNames: ["YY-C"], isSavedUUIDAttempt: true), .connectNow(peripheralKey: uuidC, attemptToken: 5))
        // Interleaved late events from A and B MUST NOT disturb C
        XCTAssertEqual(lifecycle.handleDidConnect(peripheralKey: uuidB), .cancelUnexpectedPeripheral(peripheralKey: uuidB))
        XCTAssertEqual(lifecycle.handleTermination(peripheralKey: uuidA), .ignoredStaleCancel(cancelledToken: 3))
        XCTAssertEqual(lifecycle.handleTermination(peripheralKey: uuidB), .ignoredStaleCancel(cancelledToken: 4))
        XCTAssertEqual(lifecycle.handleNotification(peripheralKey: uuidA), .ignoreStale)
        XCTAssertEqual(lifecycle.handleNotification(peripheralKey: uuidB), .ignoreStale)
        // C connects & runs cleanly
        XCTAssertEqual(lifecycle.handleDidConnect(peripheralKey: uuidC), .proceedDiscoverServices(attemptToken: 5, channelToken: 1))
        XCTAssertEqual(lifecycle.handleChannelReady(peripheralKey: uuidC), .emitConnected(attemptToken: 5, channelToken: 1))

        // 3. Bluetooth poweredOff clears active link & pending cancels without losing activeRequest,
        //    so poweredOn cleanly resumes token 5 without deadlock
        XCTAssertEqual(lifecycle.handleBluetoothUnavailable(), 5)
        XCTAssertNil(lifecycle.activeLink)
        XCTAssertTrue(lifecycle.cancellingLinksByPeripheral.isEmpty)
        XCTAssertEqual(
            lifecycle.initiatePeripheral(peripheralKey: uuidC, candidateNames: ["YY-C"], isSavedUUIDAttempt: true),
            .connectNow(peripheralKey: uuidC, attemptToken: 5)
        )

        // 4. Explicit cancelAll + cancel drain timeout prevents permanent stall if CoreBluetooth drops callback
        XCTAssertEqual(lifecycle.cancelAll(), .cancelPeripheral(peripheralKey: uuidC, cancelledToken: 5))
        XCTAssertEqual(lifecycle.handleDidConnect(peripheralKey: uuidC), .cancelUnexpectedPeripheral(peripheralKey: uuidC))
        XCTAssertEqual(lifecycle.beginRequest(attemptToken: 6, targetDeviceID: uuidC, nameHint: "YY-C"), .none)
        XCTAssertEqual(lifecycle.initiatePeripheral(peripheralKey: uuidC, candidateNames: ["YY-C"], isSavedUUIDAttempt: true), .deferUntilCancelDrains(peripheralKey: uuidC, attemptToken: 6))
        XCTAssertEqual(
            lifecycle.handleCancelDrainTimeout(peripheralKey: uuidC),
            .startDeferredConnect(peripheralKey: uuidC, attemptToken: 6, isSavedUUIDAttempt: true)
        )
    }

    /// Round 7 Scenario 3 (NAV-17):
    /// Explicit target UUID=A with same-name device B nearby:
    /// Transport matcher & lifecycle MUST reject B, never hijack or contaminate UUID=A,
    /// and connect cleanly once A comes back online.
    func testRound7_Scenario03_ExplicitTargetUuidRejectsSameNameDifferentUuidAndRecoversWhenTargetReturns() {
        let uuidA = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
        let uuidB = "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"

        // Unified target matcher rejects same-name device B when UUID=A is explicitly configured
        XCTAssertFalse(
            BMSDeviceTargetMatcher.matches(
                configuredDeviceID: uuidA,
                nameHint: "YY-BMS",
                candidateDeviceID: uuidB,
                candidateNames: ["YY-BMS"]
            )
        )
        XCTAssertTrue(
            BMSDeviceTargetMatcher.matches(
                configuredDeviceID: uuidA,
                nameHint: "YY-BMS",
                candidateDeviceID: uuidA.lowercased(),
                candidateNames: ["OTHER-NAME"]
            )
        )

        var lifecycle = BMSConnectionLifecycleCoordinator()
        _ = lifecycle.beginRequest(attemptToken: 1, targetDeviceID: uuidA, nameHint: "YY-BMS")
        // Same-name B discovered while A is offline -> rejected
        XCTAssertEqual(
            lifecycle.initiatePeripheral(peripheralKey: uuidB, candidateNames: ["YY-BMS"], isSavedUUIDAttempt: false),
            .rejectTargetMismatch
        )
        XCTAssertNil(lifecycle.activeLink)

        // A later comes online -> connects cleanly
        XCTAssertEqual(
            lifecycle.initiatePeripheral(peripheralKey: uuidA, candidateNames: ["YY-BMS"], isSavedUUIDAttempt: false),
            .connectNow(peripheralKey: uuidA, attemptToken: 1)
        )
        XCTAssertEqual(lifecycle.handleDidConnect(peripheralKey: uuidA), .proceedDiscoverServices(attemptToken: 1, channelToken: 1))
        XCTAssertEqual(lifecycle.handleChannelReady(peripheralKey: uuidA), .emitConnected(attemptToken: 1, channelToken: 1))
    }

    /// Round 7 Scenario 4 (NAV-17):
    /// 1) First-time discovery with no UUID configured still matches by name & binds legitimately.
    /// 2) Even if a buggy transport reports wrong-UUID B connected for target A, SmartBMSBLEClient
    ///    MUST disconnect B and schedule recovery instead of getting stuck in `.connecting`.
    func testRound7_Scenario04_FirstTimeNameBindingPreservedAndWrongTargetCallbackRecoversInsteadOfStalling() {
        let uuidA = "AAAAAAAA-1234-5678-90AB-CDEF12345678"
        let uuidB = "BBBBBBBB-1234-5678-90AB-CDEF12345678"

        // 1. First-time no-UUID discovery allows legitimate name match
        XCTAssertTrue(
            BMSDeviceTargetMatcher.matches(
                configuredDeviceID: nil,
                nameHint: "YY-BMS",
                candidateDeviceID: uuidA,
                candidateNames: ["YY-BMS-01"]
            )
        )

        // 2. Production SmartBMSBLEClient recovery when wrong-UUID B is reported connected while targeting A
        let transport = ControllableAttemptBMSTransport()
        var nowUptime: TimeInterval = 100.0
        let timing = SmartBMSBLEClient.TimingConfig(
            watchdogTickSec: 1.0,
            staleFrameMinTimeoutSec: 10.0,
            writeModeFlipTimeoutSec: 5.0,
            reconnectBaseDelaySec: 0.05,
            reconnectMaxDelaySec: 0.1
        )
        let client = SmartBMSBLEClient(transport: transport, timing: timing, uptimeProvider: { nowUptime })
        var updatedDevices: [(String, String, UInt64)] = []
        client.onConnectedDeviceUpdatedWithGeneration = { name, id, gen in
            updatedDevices.append((name, id, gen))
        }

        client.connect(config: BMSConfig(enabled: true, kind: .yanyang, deviceNameHint: "YY-BMS", preferredDeviceID: uuidA))
        client.syncBarrier()
        let tok1 = transport.connectCalls.last!.attemptToken

        // Wrong device B erroneously reports connected under tok1
        transport.emitConnected(token: tok1, name: "YY-BMS", id: uuidB)
        client.syncBarrier()

        // Client MUST NOT remain stuck in `.connecting`, MUST actively disconnect B, and MUST NOT update preferred device to B
        XCTAssertTrue(updatedDevices.isEmpty, "Wrong device B must NEVER overwrite preferred device UUID")
        XCTAssertGreaterThanOrEqual(transport.disconnectCount, 1, "Client must actively disconnect wrong device B")
        if case .reconnecting = client.state {
            // Expected recovery state
        } else {
            XCTFail("Expected client to transition to .reconnecting for recovery instead of stalling in \(client.state)")
        }

        // Wait briefly for scheduled reconnect retry (0.05s) and verify A connects cleanly
        let exp = expectation(description: "reconnect retry issued")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) {
            exp.fulfill()
        }
        wait(for: [exp], timeout: 1.0)
        client.syncBarrier()
        XCTAssertGreaterThanOrEqual(transport.connectCalls.count, 2, "Client must retry connecting target A")
        let tok2 = transport.connectCalls.last!.attemptToken
        XCTAssertEqual(transport.connectCalls.last?.deviceID, uuidA)
        transport.emitConnected(token: tok2, name: "YY-BMS", id: uuidA)
        client.syncBarrier()
        XCTAssertTrue(client.state.isConnected)
        XCTAssertEqual(client.connectedDeviceID, uuidA)
        XCTAssertEqual(updatedDevices.last?.1, uuidA)
    }

    // MARK: - Round 8 Mandatory Regression Scenarios 1–6 (NAV-19 / NAV-20 / NAV-21)

    /// Round 8 Scenario 1 (NAV-19):
    /// Same peripheral P cancel serialization + timeout physical-state check + late didDisconnect /
    /// didFailToConnect arriving in connecting / connected / ready phases MUST NOT tear down new token.
    func testRound8_Scenario01_SamePeripheralCancelTimeoutAndLateCallbacksInAllPhases() {
        let uuidP = "88888888-1111-1111-1111-111111111111"

        // 1. Normal cancel within 1.5s drains cleanly and starts deferred token=2
        do {
            var lc = BMSConnectionLifecycleCoordinator()
            XCTAssertEqual(lc.beginRequest(attemptToken: 1, targetDeviceID: uuidP, nameHint: "YY"), .none)
            XCTAssertEqual(
                lc.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY"], isSavedUUIDAttempt: true),
                .connectNow(peripheralKey: uuidP, attemptToken: 1)
            )
            XCTAssertEqual(lc.handleDidConnect(peripheralKey: uuidP), .proceedDiscoverServices(attemptToken: 1, channelToken: 1))
            XCTAssertEqual(lc.handleChannelReady(peripheralKey: uuidP, channelToken: 1), .emitConnected(attemptToken: 1, channelToken: 1))

            XCTAssertEqual(lc.beginRequest(attemptToken: 2, targetDeviceID: uuidP, nameHint: "YY"), .cancelPeripheral(peripheralKey: uuidP, cancelledToken: 1))
            XCTAssertEqual(
                lc.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY"], isSavedUUIDAttempt: true),
                .deferUntilCancelDrains(peripheralKey: uuidP, attemptToken: 2)
            )
            XCTAssertEqual(
                lc.handleTermination(peripheralKey: uuidP, kind: .didDisconnect, observedPhysicalState: .disconnected),
                .startDeferredConnect(peripheralKey: uuidP, attemptToken: 2, isSavedUUIDAttempt: true)
            )
            XCTAssertEqual(lc.activeLink?.attemptToken, 2)
            XCTAssertEqual(lc.activeLink?.hasUnconfirmedPriorCancel, false)
        }

        // 2. Timeout while peripheral is STILL physically disconnecting/connected MUST NOT start token=2;
        //    bounded retries fire `.retryCancel`, then abort deferred attempt cleanly without overlapping.
        do {
            var lc = BMSConnectionLifecycleCoordinator()
            _ = lc.beginRequest(attemptToken: 1, targetDeviceID: uuidP, nameHint: "YY")
            _ = lc.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY"], isSavedUUIDAttempt: true)
            _ = lc.handleDidConnect(peripheralKey: uuidP)
            _ = lc.handleChannelReady(peripheralKey: uuidP, channelToken: 1)

            _ = lc.beginRequest(attemptToken: 2, targetDeviceID: uuidP, nameHint: "YY")
            _ = lc.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY"], isSavedUUIDAttempt: true)

            XCTAssertEqual(lc.handleCancelDrainTimeout(peripheralKey: uuidP, observedPhysicalState: .disconnecting), .retryCancel(peripheralKey: uuidP))
            XCTAssertNil(lc.activeLink, "Must NOT launch overlapping link while peripheral is still disconnecting")
            XCTAssertEqual(lc.handleCancelDrainTimeout(peripheralKey: uuidP, observedPhysicalState: .connected), .retryCancel(peripheralKey: uuidP))
            XCTAssertNil(lc.activeLink)
            XCTAssertEqual(
                lc.handleCancelDrainTimeout(peripheralKey: uuidP, observedPhysicalState: .disconnecting),
                .abortDeferredDueToStuckCancel(peripheralKey: uuidP, attemptToken: 2)
            )
            XCTAssertNil(lc.activeLink)
            XCTAssertTrue(lc.hasPendingCancel(for: uuidP), "Original cancelling entry must remain tracked")
        }

        // 3. Timeout with physical state == .disconnected starts token=2 with `hasUnconfirmedPriorCancel = true`:
        //    (a) Late didDisconnect & didFailToConnect in `.connecting` phase
        do {
            var lc = BMSConnectionLifecycleCoordinator()
            _ = lc.beginRequest(attemptToken: 1, targetDeviceID: uuidP, nameHint: "YY")
            _ = lc.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY"], isSavedUUIDAttempt: true)
            _ = lc.handleDidConnect(peripheralKey: uuidP)
            _ = lc.handleChannelReady(peripheralKey: uuidP, channelToken: 1)

            _ = lc.beginRequest(attemptToken: 2, targetDeviceID: uuidP, nameHint: "YY")
            _ = lc.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY"], isSavedUUIDAttempt: true)
            XCTAssertEqual(
                lc.handleCancelDrainTimeout(peripheralKey: uuidP, observedPhysicalState: .disconnected),
                .startDeferredConnect(peripheralKey: uuidP, attemptToken: 2, isSavedUUIDAttempt: true)
            )
            XCTAssertEqual(lc.activeLink?.hasUnconfirmedPriorCancel, true)

            // Late didDisconnect while peripheral is physically .connecting for token=2 -> ignored, NOT emitDisconnected(2)
            XCTAssertEqual(
                lc.handleTermination(peripheralKey: uuidP, kind: .didDisconnect, observedPhysicalState: .connecting),
                .ignoredStaleCancel(cancelledToken: 0)
            )
            XCTAssertEqual(lc.activeLink?.attemptToken, 2)
            XCTAssertEqual(lc.activeLink?.phase, .connecting)
        }

        //    (b) Late didFailToConnect in `.connecting` when physical state momentarily reports .disconnected ->
        //        reissues connect once without emitting false disconnect; subsequent real fail emits disconnected(2).
        do {
            var lc = BMSConnectionLifecycleCoordinator()
            _ = lc.beginRequest(attemptToken: 1, targetDeviceID: uuidP, nameHint: "YY")
            _ = lc.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY"], isSavedUUIDAttempt: true)
            _ = lc.beginRequest(attemptToken: 2, targetDeviceID: uuidP, nameHint: "YY")
            _ = lc.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY"], isSavedUUIDAttempt: true)
            _ = lc.handleCancelDrainTimeout(peripheralKey: uuidP, observedPhysicalState: .disconnected)

            XCTAssertEqual(
                lc.handleTermination(peripheralKey: uuidP, kind: .didFailToConnect, observedPhysicalState: .disconnected),
                .reissueConnectAfterLateCancel(peripheralKey: uuidP, attemptToken: 2)
            )
            XCTAssertEqual(lc.activeLink?.attemptToken, 2)
            XCTAssertEqual(lc.activeLink?.hasUnconfirmedPriorCancel, false)
            // If the reissued connect genuinely fails afterwards, it MUST emitDisconnected(2) (no infinite retry)
            XCTAssertEqual(
                lc.handleTermination(peripheralKey: uuidP, kind: .didFailToConnect, observedPhysicalState: .disconnected),
                .emitDisconnected(attemptToken: 2)
            )
            XCTAssertNil(lc.activeLink)
        }

        //    (c) Late didDisconnect (physical .connected) & late didFailToConnect in `.connected` and `.ready` phases
        for enterReady in [false, true] {
            var lc = BMSConnectionLifecycleCoordinator()
            _ = lc.beginRequest(attemptToken: 1, targetDeviceID: uuidP, nameHint: "YY")
            _ = lc.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY"], isSavedUUIDAttempt: true)
            _ = lc.handleDidConnect(peripheralKey: uuidP)
            _ = lc.handleChannelReady(peripheralKey: uuidP, channelToken: 1)

            _ = lc.beginRequest(attemptToken: 2, targetDeviceID: uuidP, nameHint: "YY")
            _ = lc.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY"], isSavedUUIDAttempt: true)
            _ = lc.handleCancelDrainTimeout(peripheralKey: uuidP, observedPhysicalState: .disconnected)
            XCTAssertEqual(lc.handleDidConnect(peripheralKey: uuidP), .proceedDiscoverServices(attemptToken: 2, channelToken: 1))
            if enterReady {
                XCTAssertEqual(lc.handleChannelReady(peripheralKey: uuidP, channelToken: 1), .emitConnected(attemptToken: 2, channelToken: 1))
            }

            // Duplicate/late didConnect must NOT cancel active connected/ready peripheral
            XCTAssertEqual(lc.handleDidConnect(peripheralKey: uuidP), .ignoreDuplicateOrStale)
            // Late didFailToConnect while already connected/ready is strictly impossible for token=2 -> ignored
            XCTAssertEqual(
                lc.handleTermination(peripheralKey: uuidP, kind: .didFailToConnect, observedPhysicalState: .connected),
                .ignoredStaleCancel(cancelledToken: 0)
            )
            XCTAssertEqual(lc.activeLink?.attemptToken, 2)
            // Re-arm unconfirmed flag check for late didDisconnect while physical state is still .connected
            if !enterReady {
                // Already consumed by didFailToConnect above; verify fresh late didDisconnect in connected/ready directly
                var lc2 = BMSConnectionLifecycleCoordinator()
                _ = lc2.beginRequest(attemptToken: 1, targetDeviceID: uuidP, nameHint: "YY")
                _ = lc2.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY"], isSavedUUIDAttempt: true)
                _ = lc2.beginRequest(attemptToken: 2, targetDeviceID: uuidP, nameHint: "YY")
                _ = lc2.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY"], isSavedUUIDAttempt: true)
                _ = lc2.handleCancelDrainTimeout(peripheralKey: uuidP, observedPhysicalState: .disconnected)
                _ = lc2.handleDidConnect(peripheralKey: uuidP)
                XCTAssertEqual(
                    lc2.handleTermination(peripheralKey: uuidP, kind: .didDisconnect, observedPhysicalState: .connected),
                    .ignoredStaleCancel(cancelledToken: 0)
                )
                XCTAssertEqual(lc2.activeLink?.attemptToken, 2)
            }
        }
    }

    /// Round 8 Scenario 2 (NAV-19):
    /// Old cancel callback NEVER arrives -> new link genuinely disconnects (must NOT be swallowed!),
    /// triple same-peripheral reconnect P1->P2->P3, A->B->A rapid switch, explicit cancel, and BT poweredOff/On recovery.
    func testRound8_Scenario02_NeverDeliveredOldCancelGenuineDisconnectAndRecovery() {
        let uuidA = "88888888-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
        let uuidB = "88888888-BBBB-BBBB-BBBB-BBBBBBBBBBBB"

        // 1. Old callback NEVER arrives, new token=2 reaches .ready, then genuinely disconnects (.disconnected) ->
        //    MUST immediately emitDisconnected(2), never swallowed!
        do {
            var lc = BMSConnectionLifecycleCoordinator()
            _ = lc.beginRequest(attemptToken: 1, targetDeviceID: uuidA, nameHint: "YY-A")
            _ = lc.initiatePeripheral(peripheralKey: uuidA, candidateNames: ["YY-A"], isSavedUUIDAttempt: true)
            _ = lc.handleDidConnect(peripheralKey: uuidA)
            _ = lc.handleChannelReady(peripheralKey: uuidA, channelToken: 1)

            _ = lc.beginRequest(attemptToken: 2, targetDeviceID: uuidA, nameHint: "YY-A")
            _ = lc.initiatePeripheral(peripheralKey: uuidA, candidateNames: ["YY-A"], isSavedUUIDAttempt: true)
            XCTAssertEqual(
                lc.handleCancelDrainTimeout(peripheralKey: uuidA, observedPhysicalState: .disconnected),
                .startDeferredConnect(peripheralKey: uuidA, attemptToken: 2, isSavedUUIDAttempt: true)
            )
            _ = lc.handleDidConnect(peripheralKey: uuidA)
            _ = lc.handleChannelReady(peripheralKey: uuidA, channelToken: 1)
            XCTAssertEqual(lc.activeLink?.hasUnconfirmedPriorCancel, true)

            // Genuine disconnect of token=2 (physical state == .disconnected)
            XCTAssertEqual(
                lc.handleTermination(peripheralKey: uuidA, kind: .didDisconnect, observedPhysicalState: .disconnected),
                .emitDisconnected(attemptToken: 2),
                "Genuine disconnect of active link must NEVER be swallowed when old cancel callback never arrived"
            )
            XCTAssertNil(lc.activeLink)
        }

        // 2. Triple same-peripheral reconnect P1 -> P2 -> P3
        do {
            var lc = BMSConnectionLifecycleCoordinator()
            _ = lc.beginRequest(attemptToken: 1, targetDeviceID: uuidA, nameHint: "YY-A")
            _ = lc.initiatePeripheral(peripheralKey: uuidA, candidateNames: ["YY-A"], isSavedUUIDAttempt: true)
            _ = lc.beginRequest(attemptToken: 2, targetDeviceID: uuidA, nameHint: "YY-A")
            XCTAssertEqual(lc.initiatePeripheral(peripheralKey: uuidA, candidateNames: ["YY-A"], isSavedUUIDAttempt: true), .deferUntilCancelDrains(peripheralKey: uuidA, attemptToken: 2))
            _ = lc.beginRequest(attemptToken: 3, targetDeviceID: uuidA, nameHint: "YY-A")
            XCTAssertEqual(lc.initiatePeripheral(peripheralKey: uuidA, candidateNames: ["YY-A"], isSavedUUIDAttempt: true), .deferUntilCancelDrains(peripheralKey: uuidA, attemptToken: 3))
            // Drain P1 cancel -> starts P3 (never P2!)
            XCTAssertEqual(
                lc.handleTermination(peripheralKey: uuidA, kind: .didDisconnect, observedPhysicalState: .disconnected),
                .startDeferredConnect(peripheralKey: uuidA, attemptToken: 3, isSavedUUIDAttempt: true)
            )
            XCTAssertEqual(lc.activeLink?.attemptToken, 3)
        }

        // 3. A -> B -> A rapid switch + explicit cancel + Bluetooth poweredOff/On recovery
        do {
            var lc = BMSConnectionLifecycleCoordinator()
            _ = lc.beginRequest(attemptToken: 10, targetDeviceID: uuidA, nameHint: "A")
            _ = lc.initiatePeripheral(peripheralKey: uuidA, candidateNames: ["A"], isSavedUUIDAttempt: true)
            _ = lc.handleDidConnect(peripheralKey: uuidA)
            _ = lc.handleChannelReady(peripheralKey: uuidA, channelToken: 1)

            // Switch to B (A enters cancel queue)
            XCTAssertEqual(lc.beginRequest(attemptToken: 11, targetDeviceID: uuidB, nameHint: "B"), .cancelPeripheral(peripheralKey: uuidA, cancelledToken: 10))
            XCTAssertEqual(lc.initiatePeripheral(peripheralKey: uuidB, candidateNames: ["B"], isSavedUUIDAttempt: true), .connectNow(peripheralKey: uuidB, attemptToken: 11))
            // Immediately switch back to A (B enters cancel queue, A deferred until A's cancel drains)
            XCTAssertEqual(lc.beginRequest(attemptToken: 12, targetDeviceID: uuidA, nameHint: "A"), .cancelPeripheral(peripheralKey: uuidB, cancelledToken: 11))
            XCTAssertEqual(lc.initiatePeripheral(peripheralKey: uuidA, candidateNames: ["A"], isSavedUUIDAttempt: true), .deferUntilCancelDrains(peripheralKey: uuidA, attemptToken: 12))
            // B's disconnect arrives -> ignoredStaleCancel(11)
            XCTAssertEqual(lc.handleTermination(peripheralKey: uuidB, kind: .didDisconnect, observedPhysicalState: .disconnected), .ignoredStaleCancel(cancelledToken: 11))
            // A's old disconnect arrives -> starts A under token 12
            XCTAssertEqual(lc.handleTermination(peripheralKey: uuidA, kind: .didDisconnect, observedPhysicalState: .disconnected), .startDeferredConnect(peripheralKey: uuidA, attemptToken: 12, isSavedUUIDAttempt: true))

            // Bluetooth poweredOff clears links & pending cancels while preserving activeRequest 12
            XCTAssertEqual(lc.handleBluetoothUnavailable(), 12)
            XCTAssertNil(lc.activeLink)
            XCTAssertFalse(lc.hasPendingCancel(for: uuidA))
            XCTAssertEqual(lc.activeRequest?.attemptToken, 12)

            // Bluetooth poweredOn resumes token 12 cleanly
            XCTAssertEqual(lc.initiatePeripheral(peripheralKey: uuidA, candidateNames: ["A"], isSavedUUIDAttempt: true), .connectNow(peripheralKey: uuidA, attemptToken: 12))

            // Explicit user disconnect cancels all intent
            XCTAssertEqual(lc.cancelAll(), .cancelPeripheral(peripheralKey: uuidA, cancelledToken: 12))
            XCTAssertNil(lc.activeRequest)
            XCTAssertEqual(lc.handleTermination(peripheralKey: uuidA, kind: .didDisconnect, observedPhysicalState: .disconnected), .ignoredStaleCancel(cancelledToken: 12))
        }
    }

    /// Production-lifecycle-driven multi-channel mock transport backed directly by `BMSConnectionLifecycleCoordinator`
    /// for end-to-end NAV-20 testing with real `SmartBMSBLEClient` + `ANTBMSDriver` / `YanyangBMSDriver`.
    private final class LifecycleDrivenMultiChannelBMSTransport: BMSBLETransport {
        var adapterState: BLEAdapterState = .poweredOn
        var onDiscoveredDevice: ((BLEDiscoveredDevice) -> Void)?
        var onConnected: ((String, String, String?) -> Void)?
        var onDisconnected: ((String?) -> Void)?
        var onNotification: ((Data) -> Void)?
        var onLog: ((String) -> Void)?
        var onConnectedAttempt: ((UInt64, String, String, String?) -> Void)?
        var onDisconnectedAttempt: ((UInt64, String?) -> Void)?
        var onNotificationAttempt: ((UInt64, Data) -> Void)?

        private let lock = NSLock()
        private(set) var lifecycle = BMSConnectionLifecycleCoordinator()
        private(set) var activePeripheralKey: String = ""
        private(set) var activeChannelIndex: Int = 0
        private(set) var activeChannelToken: UInt64 = 0
        private(set) var channelReadyEmits: [(channelIndex: Int, channelToken: UInt64, attemptToken: UInt64)] = []
        private(set) var writeCountPerChannel: [Int: Int] = [:]
        private(set) var disconnectCalls: Int = 0
        private(set) var connectCalls: Int = 0
        let totalChannels: Int
        let serviceUUIDs: [String]

        init(totalChannels: Int, serviceUUIDs: [String] = ["FFE0", "FF00", "FFF0"]) {
            self.totalChannels = totalChannels
            self.serviceUUIDs = serviceUUIDs
        }

        func startScan() {}
        func stopScan() {}

        func connect(deviceID: String?, nameHint: String, profile: BMSBLEProfile) {
            connect(deviceID: deviceID, nameHint: nameHint, profile: profile, attemptToken: 0)
        }

        func connect(deviceID: String?, nameHint: String, profile: BMSBLEProfile, attemptToken: UInt64) {
            let key = deviceID ?? "88888888-CCCC-CCCC-CCCC-CCCCCCCCCCCC"
            let readyEvent: (UInt64, UInt64, String)? = lock.withLock {
                connectCalls += 1
                _ = lifecycle.beginRequest(attemptToken: attemptToken, targetDeviceID: deviceID, nameHint: nameHint)
                if lifecycle.hasPendingCancel(for: key) {
                    _ = lifecycle.handleTermination(peripheralKey: key, kind: .didDisconnect, observedPhysicalState: .disconnected)
                }
                guard case .connectNow = lifecycle.initiatePeripheral(
                    peripheralKey: key,
                    candidateNames: [nameHint],
                    isSavedUUIDAttempt: deviceID != nil
                ) else { return nil }
                guard case .proceedDiscoverServices(_, let chTok) = lifecycle.handleDidConnect(peripheralKey: key) else {
                    return nil
                }
                activePeripheralKey = key
                activeChannelIndex = 0
                activeChannelToken = chTok
                guard case .emitConnected(let tok, let readyChTok) = lifecycle.handleChannelReady(
                    peripheralKey: key,
                    channelToken: chTok
                ) else { return nil }
                channelReadyEmits.append((0, readyChTok, tok))
                return (tok, readyChTok, key)
            }
            if let (tok, _, key) = readyEvent {
                onConnectedAttempt?(tok, nameHint, key, serviceUUIDs.first)
            }
        }

        func disconnect() {
            lock.withLock {
                disconnectCalls += 1
                _ = lifecycle.cancelAll()
            }
        }

        func tryNextReadChannel() -> Bool {
            let switched: (UInt64, UInt64, Int, String)? = lock.withLock {
                let nextIdx = activeChannelIndex + 1
                guard nextIdx < totalChannels else { return nil }
                guard case .switched(_, let nextChTok) = lifecycle.beginChannelSwitch(peripheralKey: activePeripheralKey) else {
                    return nil
                }
                activeChannelIndex = nextIdx
                activeChannelToken = nextChTok
                guard case .emitConnected(let tok, let readyChTok) = lifecycle.handleChannelReady(
                    peripheralKey: activePeripheralKey,
                    channelToken: nextChTok
                ) else { return nil }
                channelReadyEmits.append((nextIdx, readyChTok, tok))
                return (tok, readyChTok, nextIdx, activePeripheralKey)
            }
            guard let (tok, _, idx, key) = switched else { return false }
            let svc = idx < serviceUUIDs.count ? serviceUUIDs[idx] : serviceUUIDs.last
            DispatchQueue.global().async { [weak self] in
                self?.onConnectedAttempt?(tok, "ANT-BMS", key, svc)
            }
            return true
        }

        func write(_ data: Data, preferWithResponse: Bool) {
            lock.withLock {
                writeCountPerChannel[activeChannelIndex, default: 0] += 1
            }
        }

        func emitFrame(_ data: Data, channelToken: UInt64? = nil) -> Bool {
            let tokenToEmit: UInt64? = lock.withLock {
                let chTok = channelToken ?? activeChannelToken
                if case .emitNotification(let tok) = lifecycle.handleNotification(
                    peripheralKey: activePeripheralKey,
                    channelToken: chTok
                ) {
                    return tok
                }
                return nil
            }
            guard let tok = tokenToEmit else { return false }
            onNotificationAttempt?(tok, data)
            return true
        }
    }

    /// Round 8 Scenario 3 (NAV-20):
    /// Multi-GATT channel fallback through real `SmartBMSBLEClient` + `BMSConnectionLifecycleCoordinator`:
    /// (a) Channel 1 silent -> watchdog switches to Channel 2 -> receives valid ANT frame & updates telemetry;
    /// (b) Channel 1 silent -> Channel 2 silent -> Channel 3 succeeds and updates telemetry.
    func testRound8_Scenario03_MultiGATTChannelFallbackThroughProductionLifecycle() {
        let uuidANT = "88888888-AAAA-1111-2222-333333333333"
        let antFrame = Self.makeLegacyANTFrame()

        // (a) 2-channel fallback: Ch1 silent -> Ch2 succeeds
        do {
            var nowUptime: TimeInterval = 100.0
            let transport = LifecycleDrivenMultiChannelBMSTransport(totalChannels: 2)
            let timing = SmartBMSBLEClient.TimingConfig(
                watchdogTickSec: 0.05,
                staleFrameMinTimeoutSec: 0.2,
                writeModeFlipTimeoutSec: 0.08,
                reconnectBaseDelaySec: 0.5,
                reconnectMaxDelaySec: 1.0
            )
            let client = SmartBMSBLEClient(transport: transport, timing: timing, uptimeProvider: { nowUptime })
            client.connect(config: BMSConfig(enabled: true, kind: .ant, deviceNameHint: "ANT-BMS", preferredDeviceID: uuidANT, pollIntervalSec: 1.0))
            client.syncBarrier()
            client.syncBarrier()
            XCTAssertTrue(client.state.isConnected)
            XCTAssertEqual(transport.activeChannelIndex, 0)

            // Advance past write-mode flip & stale timeout (pollInterval*4 >= 4s) on Ch1 -> watchdog triggers tryNextReadChannel()
            nowUptime += 15.0
            let switchedExp = expectation(description: "switched to channel 2 and re-entered connected")
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.25) {
                switchedExp.fulfill()
            }
            wait(for: [switchedExp], timeout: 2.0)
            client.syncBarrier()
            client.syncBarrier()

            XCTAssertEqual(transport.activeChannelIndex, 1, "Must switch to 2nd GATT channel via beginChannelSwitch")
            XCTAssertEqual(transport.channelReadyEmits.count, 2, "2nd channel handleChannelReady MUST succeed, not ignoreStale")
            XCTAssertTrue(client.state.isConnected, "Client must re-enter .connected on 2nd channel")

            // Deliver valid ANT frame on Channel 2 -> telemetry MUST update
            XCTAssertTrue(transport.emitFrame(antFrame))
            client.syncBarrier()
            XCTAssertNotNil(client.telemetry.packVoltageVolts, "Valid ANT frame on 2nd channel must update telemetry")
            XCTAssertGreaterThan(client.telemetry.packVoltageVolts ?? 0, 50.0)
            client.disconnect()
        }

        // (b) 3-channel fallback: Ch1 silent -> Ch2 silent -> Ch3 succeeds
        do {
            var nowUptime: TimeInterval = 200.0
            let transport = LifecycleDrivenMultiChannelBMSTransport(totalChannels: 3)
            let timing = SmartBMSBLEClient.TimingConfig(
                watchdogTickSec: 0.05,
                staleFrameMinTimeoutSec: 0.15,
                writeModeFlipTimeoutSec: 0.06,
                reconnectBaseDelaySec: 0.5,
                reconnectMaxDelaySec: 1.0
            )
            let client = SmartBMSBLEClient(transport: transport, timing: timing, uptimeProvider: { nowUptime })
            client.connect(config: BMSConfig(enabled: true, kind: .ant, deviceNameHint: "ANT-BMS", preferredDeviceID: uuidANT, pollIntervalSec: 1.0))
            client.syncBarrier()
            client.syncBarrier()

            nowUptime += 15.0
            let expCh2 = expectation(description: "advance to ch2")
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.25) { expCh2.fulfill() }
            wait(for: [expCh2], timeout: 2.0)
            client.syncBarrier()
            client.syncBarrier()
            XCTAssertEqual(transport.activeChannelIndex, 1)

            nowUptime += 15.0
            let expCh3 = expectation(description: "advance to ch3")
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.25) { expCh3.fulfill() }
            wait(for: [expCh3], timeout: 2.0)
            client.syncBarrier()
            client.syncBarrier()
            XCTAssertEqual(transport.activeChannelIndex, 2, "Must advance to 3rd GATT channel")
            XCTAssertTrue(client.state.isConnected)

            XCTAssertTrue(transport.emitFrame(antFrame))
            client.syncBarrier()
            XCTAssertNotNil(client.telemetry.packVoltageVolts, "Valid ANT frame on 3rd channel must update telemetry")
            client.disconnect()
        }
    }

    /// Round 8 Scenario 4 (NAV-20):
    /// Late old-channel ready/notification ignored during/after switch; all-channels-failed triggers safe reconnect;
    /// normal single-channel Yanyang BMS does not regress.
    func testRound8_Scenario04_StaleChannelEventsAllChannelsExhaustedAndSingleChannelNoRegression() {
        let uuidP = "88888888-DDDD-DDDD-DDDD-DDDDDDDDDDDD"

        // 1. Stale old-channel ready & notification rejected by channelToken; duplicate ready in .ready rejected
        do {
            var lc = BMSConnectionLifecycleCoordinator()
            _ = lc.beginRequest(attemptToken: 1, targetDeviceID: uuidP, nameHint: "ANT")
            _ = lc.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["ANT"], isSavedUUIDAttempt: true)
            XCTAssertEqual(lc.handleDidConnect(peripheralKey: uuidP), .proceedDiscoverServices(attemptToken: 1, channelToken: 1))
            XCTAssertEqual(lc.handleChannelReady(peripheralKey: uuidP, channelToken: 1), .emitConnected(attemptToken: 1, channelToken: 1))
            // Duplicate ready in .ready MUST still be rejected
            XCTAssertEqual(lc.handleChannelReady(peripheralKey: uuidP, channelToken: 1), .ignoreStale)

            // Switch to channelToken 2
            XCTAssertEqual(lc.beginChannelSwitch(peripheralKey: uuidP), .switched(attemptToken: 1, channelToken: 2))
            // Late ready from old channelToken 1 MUST be rejected
            XCTAssertEqual(lc.handleChannelReady(peripheralKey: uuidP, channelToken: 1), .ignoreStale)
            // Late notification while switching (phase == .connected) MUST be rejected
            XCTAssertEqual(lc.handleNotification(peripheralKey: uuidP, channelToken: 1), .ignoreStale)
            // New channelToken 2 becomes ready
            XCTAssertEqual(lc.handleChannelReady(peripheralKey: uuidP, channelToken: 2), .emitConnected(attemptToken: 1, channelToken: 2))
            // Late notification from old channelToken 1 still rejected even after new channel is .ready
            XCTAssertEqual(lc.handleNotification(peripheralKey: uuidP, channelToken: 1), .ignoreStale)
            // Current channelToken 2 notification accepted
            XCTAssertEqual(lc.handleNotification(peripheralKey: uuidP, channelToken: 2), .emitNotification(attemptToken: 1))
        }

        // 2. All candidate channels exhausted -> client safely triggers disconnect & reconnect
        do {
            var nowUptime: TimeInterval = 300.0
            let transport = LifecycleDrivenMultiChannelBMSTransport(totalChannels: 1)
            let timing = SmartBMSBLEClient.TimingConfig(
                watchdogTickSec: 0.05,
                staleFrameMinTimeoutSec: 0.15,
                writeModeFlipTimeoutSec: 0.06,
                reconnectBaseDelaySec: 0.1,
                reconnectMaxDelaySec: 0.2
            )
            let client = SmartBMSBLEClient(transport: transport, timing: timing, uptimeProvider: { nowUptime })
            client.connect(config: BMSConfig(enabled: true, kind: .ant, deviceNameHint: "ANT-BMS", preferredDeviceID: uuidP, pollIntervalSec: 1.0))
            client.syncBarrier()
            client.syncBarrier()
            nowUptime += 15.0
            let exp = expectation(description: "exhausted channel triggers reconnect")
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.25) { exp.fulfill() }
            wait(for: [exp], timeout: 2.0)
            client.syncBarrier()
            XCTAssertGreaterThanOrEqual(transport.disconnectCalls, 1, "All channels failed must safely disconnect & reconnect")
            client.disconnect()
        }

        // 3. Normal single-channel Yanyang BMS works cleanly without regression
        do {
            var nowUptime: TimeInterval = 400.0
            let transport = LifecycleDrivenMultiChannelBMSTransport(totalChannels: 1)
            let timing = SmartBMSBLEClient.TimingConfig(
                watchdogTickSec: 0.5,
                staleFrameMinTimeoutSec: 10.0,
                writeModeFlipTimeoutSec: 5.0,
                reconnectBaseDelaySec: 1.0,
                reconnectMaxDelaySec: 2.0
            )
            let client = SmartBMSBLEClient(transport: transport, timing: timing, uptimeProvider: { nowUptime })
            client.connect(config: BMSConfig(enabled: true, kind: .yanyang, deviceNameHint: "YY-BMS", preferredDeviceID: uuidP))
            client.syncBarrier()
            client.syncBarrier()
            XCTAssertTrue(client.state.isConnected)
            XCTAssertTrue(transport.emitFrame(Self.makeYanyangSocFrame(soc: 76, designAh: 50.0, remAh: 38.0)))
            client.syncBarrier()
            XCTAssertEqual(client.telemetry.socPercent, 76)
            client.disconnect()
        }
    }

    /// Round 8 Scenario 5 (NAV-21):
    /// First-time no-UUID discovery with ONLY advertisement local name (`peripheral.name == nil`)
    /// flows end-to-end through `BMSDiscoveredCandidate` -> `BMSConnectionLifecycleCoordinator.initiateCandidate`
    /// and is allowed to connect (not rejected by target mismatch).
    func testRound8_Scenario05_FirstTimeAdvertisedNameOnlyDiscoveryAllowsConnect() {
        let uuidNew = "88888888-EEEE-1111-1111-111111111111"

        // 1. Advertised local name present, peripheral.name == nil -> MUST allow connectNow
        do {
            var lc = BMSConnectionLifecycleCoordinator()
            _ = lc.beginRequest(attemptToken: 1, targetDeviceID: nil, nameHint: "YY-BMS")
            let candidate = BMSDiscoveredCandidate(
                peripheralKey: uuidNew,
                advertisedName: "YY-BMS-01",
                peripheralName: nil
            )
            XCTAssertTrue(
                BMSDeviceTargetMatcher.matches(
                    configuredDeviceID: nil,
                    nameHint: "YY-BMS",
                    candidateDeviceID: candidate.peripheralKey,
                    candidateNames: candidate.candidateNames
                )
            )
            XCTAssertEqual(
                lc.initiateCandidate(candidate, isSavedUUIDAttempt: false),
                .connectNow(peripheralKey: uuidNew, attemptToken: 1),
                "Advertised name must be preserved into lifecycle initiation when peripheral.name is nil"
            )
        }

        // 2. Only peripheral.name present, advertisedName == nil -> MUST allow connectNow
        do {
            var lc = BMSConnectionLifecycleCoordinator()
            _ = lc.beginRequest(attemptToken: 2, targetDeviceID: nil, nameHint: "YY-BMS")
            let candidate = BMSDiscoveredCandidate(
                peripheralKey: uuidNew,
                advertisedName: nil,
                peripheralName: "YY-BMS-GAP"
            )
            XCTAssertEqual(
                lc.initiateCandidate(candidate, isSavedUUIDAttempt: false),
                .connectNow(peripheralKey: uuidNew, attemptToken: 2)
            )
        }

        // 3. Advertised name and GAP name differ, one matches -> MUST allow connectNow
        do {
            var lc = BMSConnectionLifecycleCoordinator()
            _ = lc.beginRequest(attemptToken: 3, targetDeviceID: nil, nameHint: "YY-BMS")
            let candidate = BMSDiscoveredCandidate(
                peripheralKey: uuidNew,
                advertisedName: "YY-BMS-ADV",
                peripheralName: "Generic-BLE"
            )
            XCTAssertEqual(
                lc.initiateCandidate(candidate, isSavedUUIDAttempt: false),
                .connectNow(peripheralKey: uuidNew, attemptToken: 3)
            )
        }

        // 4. Both names empty & no configured UUID -> MUST rejectTargetMismatch (never bind random device)
        do {
            var lc = BMSConnectionLifecycleCoordinator()
            _ = lc.beginRequest(attemptToken: 4, targetDeviceID: nil, nameHint: "YY-BMS")
            let nameless = BMSDiscoveredCandidate(peripheralKey: uuidNew, advertisedName: "", peripheralName: nil)
            XCTAssertEqual(lc.initiateCandidate(nameless, isSavedUUIDAttempt: false), .rejectTargetMismatch)
        }
    }

    /// Round 8 Scenario 6 (NAV-21):
    /// Cached & live name discovery, explicit UUID isolation against same-name different-UUID device,
    /// and strict UUID enforcement on subsequent reconnect after first-time binding.
    func testRound8_Scenario06_CachedNameExplicitUUIDIsolationAndPostBindReconnect() {
        let uuidA = "88888888-FFFF-1111-1111-111111111111"
        let uuidB = "88888888-FFFF-2222-2222-222222222222"

        // 1. First-time bind via advertised name (simulating cached candidate lookup with nil peripheral.name)
        var lc = BMSConnectionLifecycleCoordinator()
        _ = lc.beginRequest(attemptToken: 1, targetDeviceID: nil, nameHint: "YY-BMS")
        let cachedCandidateA = BMSDiscoveredCandidate(peripheralKey: uuidA, advertisedName: "YY-BMS-01", peripheralName: nil)
        XCTAssertEqual(lc.initiateCandidate(cachedCandidateA, isSavedUUIDAttempt: false), .connectNow(peripheralKey: uuidA, attemptToken: 1))
        XCTAssertEqual(lc.handleDidConnect(peripheralKey: uuidA), .proceedDiscoverServices(attemptToken: 1, channelToken: 1))
        XCTAssertEqual(lc.handleChannelReady(peripheralKey: uuidA, channelToken: 1), .emitConnected(attemptToken: 1, channelToken: 1))

        // 2. Subsequent reconnect after uuidA is persisted: explicit UUID=A MUST reject same-name uuidB
        _ = lc.beginRequest(attemptToken: 2, targetDeviceID: uuidA, nameHint: "YY-BMS")
        let sameNameOtherB = BMSDiscoveredCandidate(peripheralKey: uuidB, advertisedName: "YY-BMS-01", peripheralName: "YY-BMS-01")
        XCTAssertEqual(
            lc.initiateCandidate(sameNameOtherB, isSavedUUIDAttempt: false),
            .rejectTargetMismatch,
            "Once UUID=A is bound, same-name device B must be rejected even if advertised name matches"
        )

        // Drain A cancel and verify A itself is allowed to connect under explicit UUID=A
        XCTAssertEqual(lc.initiateCandidate(cachedCandidateA, isSavedUUIDAttempt: true), .deferUntilCancelDrains(peripheralKey: uuidA, attemptToken: 2))
        XCTAssertEqual(
            lc.handleTermination(peripheralKey: uuidA, kind: .didDisconnect, observedPhysicalState: .disconnected),
            .startDeferredConnect(peripheralKey: uuidA, attemptToken: 2, isSavedUUIDAttempt: true)
        )
        XCTAssertEqual(lc.activeLink?.attemptToken, 2)
    }

    // MARK: - Round 9 Mandatory Regression Groups 1–6 (NAV-22 / NAV-23 / NAV-24)

    /// Round 9 Group 1 (NAV-22):
    /// Active disconnect -> 1.5s cancel drain timeout with observedPhysicalState == .disconnected
    /// (NO deferredConnect at timeout) -> delayed ordinary reconnect reaches `.ready` ->
    /// late old `didDisconnect` arrives and MUST be isolated without tearing down P2.
    func testRound9_Group01_DelayedReconnectAfterActiveDisconnectCancelTimeoutIsolatesLateCallback() {
        let uuidP = "99999999-1111-1111-1111-111111111111"
        var lc = BMSConnectionLifecycleCoordinator()

        // 1. P1 connects and reaches .ready
        XCTAssertEqual(lc.beginRequest(attemptToken: 1, targetDeviceID: uuidP, nameHint: "YY-P"), .none)
        XCTAssertEqual(
            lc.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY-P"], isSavedUUIDAttempt: true),
            .connectNow(peripheralKey: uuidP, attemptToken: 1)
        )
        XCTAssertEqual(lc.handleDidConnect(peripheralKey: uuidP), .proceedDiscoverServices(attemptToken: 1, channelToken: 1))
        XCTAssertEqual(lc.handleChannelReady(peripheralKey: uuidP, channelToken: 1), .emitConnected(attemptToken: 1, channelToken: 1))

        // 2. P1 actively disconnects (`cancelAll()`), then 1.5s drain timeout fires while physical state is .disconnected.
        //    Notice there is NO deferredConnect at this moment.
        XCTAssertEqual(lc.cancelAll(), .cancelPeripheral(peripheralKey: uuidP, cancelledToken: 1))
        XCTAssertNil(lc.deferredConnect)
        XCTAssertEqual(
            lc.handleCancelDrainTimeout(peripheralKey: uuidP, observedPhysicalState: .disconnected),
            .ignoreUnknown
        )
        XCTAssertFalse(lc.hasPendingCancel(for: uuidP))
        XCTAssertTrue(lc.hasUnconfirmedPriorCancel(for: uuidP))
        XCTAssertEqual(lc.unconfirmedPriorCancelsByPeripheral[uuidP], 1)

        // 3. Later, P2 performs a normal reconnect (beginRequest + initiatePeripheral) and reaches .ready
        XCTAssertEqual(lc.beginRequest(attemptToken: 2, targetDeviceID: uuidP, nameHint: "YY-P"), .none)
        XCTAssertEqual(
            lc.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY-P"], isSavedUUIDAttempt: true),
            .connectNow(peripheralKey: uuidP, attemptToken: 2)
        )
        XCTAssertEqual(lc.activeLink?.hasUnconfirmedPriorCancel, true, "Delayed ordinary reconnect must inherit unconfirmed prior cancel isolation")
        XCTAssertEqual(lc.handleDidConnect(peripheralKey: uuidP), .proceedDiscoverServices(attemptToken: 2, channelToken: 1))
        XCTAssertEqual(lc.handleChannelReady(peripheralKey: uuidP, channelToken: 1), .emitConnected(attemptToken: 2, channelToken: 1))

        // 4. Late old didDisconnect from P1 arrives while P2 is physically .connected -> MUST be isolated!
        XCTAssertEqual(
            lc.handleTermination(peripheralKey: uuidP, kind: .didDisconnect, observedPhysicalState: .connected),
            .ignoredStaleCancel(cancelledToken: 0),
            "Late P1 didDisconnect must NOT tear down P2"
        )
        XCTAssertEqual(lc.activeLink?.attemptToken, 2)
        XCTAssertEqual(lc.activeLink?.phase, .ready)
        XCTAssertEqual(lc.activeLink?.hasUnconfirmedPriorCancel, false)
        XCTAssertFalse(lc.hasUnconfirmedPriorCancel(for: uuidP))
        XCTAssertEqual(lc.handleNotification(peripheralKey: uuidP, channelToken: 1), .emitNotification(attemptToken: 2))

        // 5. Subsequent genuine disconnect of P2 (physical .disconnected) must emitDisconnected(2)
        XCTAssertEqual(
            lc.handleTermination(peripheralKey: uuidP, kind: .didDisconnect, observedPhysicalState: .disconnected),
            .emitDisconnected(attemptToken: 2)
        )
        XCTAssertNil(lc.activeLink)
    }

    /// Round 9 Group 2 (NAV-22):
    /// Multiple consecutive cancel drain timeouts on the same peripheral accumulate per-peripheral
    /// unconfirmed cancel count, absorb out-of-order late callbacks, stay isolated from other peripherals,
    /// and are cleanly cleared on Bluetooth unavailable (poweredOff / reset).
    func testRound9_Group02_MultipleConsecutiveCancelTimeoutsAndBluetoothUnavailableClear() {
        let uuidA = "99999999-2222-AAAA-AAAA-AAAAAAAAAAAA"
        let uuidB = "99999999-2222-BBBB-BBBB-BBBBBBBBBBBB"
        var lc = BMSConnectionLifecycleCoordinator()

        // Timeout #1 on uuidA
        _ = lc.beginRequest(attemptToken: 1, targetDeviceID: uuidA, nameHint: "YY-A")
        _ = lc.initiatePeripheral(peripheralKey: uuidA, candidateNames: ["YY-A"], isSavedUUIDAttempt: true)
        _ = lc.handleDidConnect(peripheralKey: uuidA)
        _ = lc.handleChannelReady(peripheralKey: uuidA, channelToken: 1)
        _ = lc.cancelAll()
        _ = lc.handleCancelDrainTimeout(peripheralKey: uuidA, observedPhysicalState: .disconnected)
        XCTAssertEqual(lc.unconfirmedPriorCancelsByPeripheral[uuidA], 1)

        // Timeout #2 on uuidA (no late callback arrived yet)
        _ = lc.beginRequest(attemptToken: 2, targetDeviceID: uuidA, nameHint: "YY-A")
        _ = lc.initiatePeripheral(peripheralKey: uuidA, candidateNames: ["YY-A"], isSavedUUIDAttempt: true)
        _ = lc.handleDidConnect(peripheralKey: uuidA)
        _ = lc.handleChannelReady(peripheralKey: uuidA, channelToken: 1)
        _ = lc.cancelAll()
        _ = lc.handleCancelDrainTimeout(peripheralKey: uuidA, observedPhysicalState: .disconnected)
        XCTAssertEqual(lc.unconfirmedPriorCancelsByPeripheral[uuidA], 2)

        // Independent peripheral uuidB must NOT inherit uuidA's unconfirmed cancel count
        XCTAssertFalse(lc.hasUnconfirmedPriorCancel(for: uuidB))

        // Attempt 3 on uuidA connects and reaches .ready with count == 2
        _ = lc.beginRequest(attemptToken: 3, targetDeviceID: uuidA, nameHint: "YY-A")
        _ = lc.initiatePeripheral(peripheralKey: uuidA, candidateNames: ["YY-A"], isSavedUUIDAttempt: true)
        _ = lc.handleDidConnect(peripheralKey: uuidA)
        _ = lc.handleChannelReady(peripheralKey: uuidA, channelToken: 1)
        XCTAssertEqual(lc.activeLink?.hasUnconfirmedPriorCancel, true)

        // Out-of-order late callbacks #1 (didFailToConnect) and #2 (didDisconnect while physically .connected)
        XCTAssertEqual(
            lc.handleTermination(peripheralKey: uuidA, kind: .didFailToConnect, observedPhysicalState: .connected),
            .ignoredStaleCancel(cancelledToken: 0)
        )
        XCTAssertEqual(lc.unconfirmedPriorCancelsByPeripheral[uuidA], 1)
        XCTAssertEqual(lc.activeLink?.hasUnconfirmedPriorCancel, true)

        XCTAssertEqual(
            lc.handleTermination(peripheralKey: uuidA, kind: .didDisconnect, observedPhysicalState: .connected),
            .ignoredStaleCancel(cancelledToken: 0)
        )
        XCTAssertFalse(lc.hasUnconfirmedPriorCancel(for: uuidA))
        XCTAssertEqual(lc.activeLink?.hasUnconfirmedPriorCancel, false)
        XCTAssertEqual(lc.activeLink?.attemptToken, 3)

        // Genuine disconnect of attempt 3 now emits cleanly
        XCTAssertEqual(
            lc.handleTermination(peripheralKey: uuidA, kind: .didDisconnect, observedPhysicalState: .disconnected),
            .emitDisconnected(attemptToken: 3)
        )

        // Verify Bluetooth unavailable (poweredOff / reset) clears all unconfirmed cancel evidence
        _ = lc.beginRequest(attemptToken: 4, targetDeviceID: uuidA, nameHint: "YY-A")
        _ = lc.initiatePeripheral(peripheralKey: uuidA, candidateNames: ["YY-A"], isSavedUUIDAttempt: true)
        _ = lc.cancelAll()
        _ = lc.handleCancelDrainTimeout(peripheralKey: uuidA, observedPhysicalState: .disconnected)
        XCTAssertTrue(lc.hasUnconfirmedPriorCancel(for: uuidA))

        _ = lc.beginRequest(attemptToken: 5, targetDeviceID: uuidA, nameHint: "YY-A")
        XCTAssertEqual(lc.handleBluetoothUnavailable(), 5)
        XCTAssertTrue(lc.unconfirmedPriorCancelsByPeripheral.isEmpty)
        XCTAssertFalse(lc.hasUnconfirmedPriorCancel(for: uuidA))

        // After BT recovers, new link starts clean with hasUnconfirmedPriorCancel == false
        XCTAssertEqual(
            lc.initiatePeripheral(peripheralKey: uuidA, candidateNames: ["YY-A"], isSavedUUIDAttempt: true),
            .connectNow(peripheralKey: uuidA, attemptToken: 5)
        )
        XCTAssertEqual(lc.activeLink?.hasUnconfirmedPriorCancel, false)
    }

    /// Round 9 Group 3 (NAV-22):
    /// Old cancel callback NEVER arrives -> delayed reconnect P2 reaches `.ready` ->
    /// P2 genuinely disconnects (`observedPhysicalState == .disconnected`) -> MUST immediately emitDisconnected(2),
    /// never swallowed; if the zombie old callback arrives later with no activeLink, it is cleanly absorbed.
    func testRound9_Group03_NeverDeliveredOldCancelGenuineDisconnectNotSwallowed() {
        let uuidP = "99999999-3333-3333-3333-333333333333"
        var lc = BMSConnectionLifecycleCoordinator()

        _ = lc.beginRequest(attemptToken: 1, targetDeviceID: uuidP, nameHint: "YY-P")
        _ = lc.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY-P"], isSavedUUIDAttempt: true)
        _ = lc.handleDidConnect(peripheralKey: uuidP)
        _ = lc.handleChannelReady(peripheralKey: uuidP, channelToken: 1)
        _ = lc.cancelAll()
        _ = lc.handleCancelDrainTimeout(peripheralKey: uuidP, observedPhysicalState: .disconnected)
        XCTAssertTrue(lc.hasUnconfirmedPriorCancel(for: uuidP))

        // Delayed reconnect P2
        _ = lc.beginRequest(attemptToken: 2, targetDeviceID: uuidP, nameHint: "YY-P")
        _ = lc.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY-P"], isSavedUUIDAttempt: true)
        _ = lc.handleDidConnect(peripheralKey: uuidP)
        _ = lc.handleChannelReady(peripheralKey: uuidP, channelToken: 1)
        XCTAssertEqual(lc.activeLink?.hasUnconfirmedPriorCancel, true)

        // Genuine disconnect of P2 while physical state is .disconnected -> MUST NOT be swallowed!
        XCTAssertEqual(
            lc.handleTermination(peripheralKey: uuidP, kind: .didDisconnect, observedPhysicalState: .disconnected),
            .emitDisconnected(attemptToken: 2)
        )
        XCTAssertNil(lc.activeLink)

        // If the zombie P1 callback arrives later while activeLink == nil, consume it silently as ignoredStaleCancel
        XCTAssertEqual(
            lc.handleTermination(peripheralKey: uuidP, kind: .didDisconnect, observedPhysicalState: .disconnected),
            .ignoredStaleCancel(cancelledToken: 0)
        )
        XCTAssertFalse(lc.hasUnconfirmedPriorCancel(for: uuidP))
    }

    /// Production-wired ANT multi-channel mock transport mirroring `CoreBluetoothTransport` (NAV-23):
    /// - Uses real `BMSConnectionLifecycleCoordinator`, real `BMSBLEProfile.endpoints(forService:characteristics:)`,
    ///   and real `triedChannelSignatures` deduplication across shared-notify reconnects.
    /// - NEVER fabricates old `channelToken`s on notifications: every incoming notification uses ONLY the current
    ///   `activeChannelToken` (matching CoreBluetooth's `didUpdateValueFor` reality).
    private final class SharedNotifyProductionWiredBMSTransport: BMSBLETransport {
        struct ChannelSpec: Equatable {
            let serviceUUID: String
            let writeUUID: String?
            let notifyUUID: String
            var signature: String {
                BMSConnectionLifecycleCoordinator.channelSignature(
                    serviceUUID: serviceUUID,
                    writeUUID: writeUUID,
                    notifyUUID: notifyUUID
                )
            }
            var notifyKey: String {
                BMSConnectionLifecycleCoordinator.notifyCharacteristicKey(
                    serviceUUID: serviceUUID,
                    notifyUUID: notifyUUID
                )
            }
        }

        var adapterState: BLEAdapterState = .poweredOn
        var onDiscoveredDevice: ((BLEDiscoveredDevice) -> Void)?
        var onConnected: ((String, String, String?) -> Void)?
        var onDisconnected: ((String?) -> Void)?
        var onNotification: ((Data) -> Void)?
        var onLog: ((String) -> Void)?
        var onConnectedAttempt: ((UInt64, String, String, String?) -> Void)?
        var onDisconnectedAttempt: ((UInt64, String?) -> Void)?
        var onNotificationAttempt: ((UInt64, Data) -> Void)?

        private let lock = NSLock()
        private(set) var lifecycle = BMSConnectionLifecycleCoordinator()
        private let serviceSpecs: [(serviceUUID: String, chars: [BMSBLECharacteristic])]
        private var currentProfile: BMSBLEProfile?
        private var peripheralKey: String = ""
        private var deviceName: String = "ANT-BMS"
        private var remainingChannels: [ChannelSpec] = []
        var triedChannelSignatures: Set<String> {
            lock.withLock { lifecycle.triedChannelSignatures }
        }
        var activeUsedNotifyKeys: Set<String> {
            lock.withLock { lifecycle.activeLink?.usedNotifyKeys ?? [] }
        }
        private(set) var activeChannel: ChannelSpec?
        private(set) var activeChannelToken: UInt64 = 0
        private(set) var physicalReconnectCount: Int = 0
        private(set) var inPlaceSwitchCount: Int = 0
        private(set) var disconnectCalls: Int = 0
        private(set) var connectCalls: Int = 0
        private(set) var writesByChannelSignature: [String: Int] = [:]
        var autoCompleteSharedNotifyReconnect: Bool = true
        var onReconnectPausedForStaleInjection: (() -> Void)?

        init(serviceSpecs: [(serviceUUID: String, chars: [BMSBLECharacteristic])]) {
            self.serviceSpecs = serviceSpecs
        }

        func startScan() {}
        func stopScan() {}

        func connect(deviceID: String?, nameHint: String, profile: BMSBLEProfile) {
            connect(deviceID: deviceID, nameHint: nameHint, profile: profile, attemptToken: 0)
        }

        func connect(deviceID: String?, nameHint: String, profile: BMSBLEProfile, attemptToken: UInt64) {
            let key = deviceID ?? "99999999-4444-4444-4444-444444444444"
            let ready: (UInt64, String, String, String?)? = lock.withLock {
                connectCalls += 1
                currentProfile = profile
                peripheralKey = key
                deviceName = nameHint.isEmpty ? "ANT-BMS" : nameHint
                _ = lifecycle.beginRequest(attemptToken: attemptToken, targetDeviceID: deviceID, nameHint: nameHint)
                if lifecycle.hasPendingCancel(for: key) {
                    _ = lifecycle.handleTermination(peripheralKey: key, kind: .didDisconnect, observedPhysicalState: .disconnected)
                }
                guard case .connectNow = lifecycle.initiatePeripheral(
                    peripheralKey: key,
                    candidateNames: [deviceName],
                    isSavedUUIDAttempt: deviceID != nil
                ) else { return nil }
                return performConnectAndDiscoverLocked()
            }
            if let (tok, name, id, svc) = ready {
                onConnectedAttempt?(tok, name, id, svc)
            }
        }

        private func performConnectAndDiscoverLocked() -> (UInt64, String, String, String?)? {
            guard let profile = currentProfile else { return nil }
            guard case .proceedDiscoverServices(_, let initialTok) = lifecycle.handleDidConnect(peripheralKey: peripheralKey) else {
                return nil
            }
            activeChannelToken = initialTok
            activeChannel = nil
            remainingChannels = []
            for svc in serviceSpecs {
                let endpoints = profile.endpoints(forService: svc.serviceUUID, characteristics: svc.chars)
                for ep in endpoints {
                    let writeUUID = ep.write.map { svc.chars[$0].uuid }
                    let notifyUUID = svc.chars[ep.notify].uuid
                    let spec = ChannelSpec(serviceUUID: svc.serviceUUID, writeUUID: writeUUID, notifyUUID: notifyUUID)
                    if !lifecycle.hasTriedChannelSignature(spec.signature) {
                        remainingChannels.append(spec)
                    }
                }
            }
            guard let peekFirst = remainingChannels.first else { return nil }
            guard case .switched(_, let nextTok) = lifecycle.beginChannelSwitch(
                peripheralKey: peripheralKey,
                nextNotifyKey: peekFirst.notifyKey
            ) else { return nil }
            activeChannelToken = nextTok
            let chosen = remainingChannels.removeFirst()
            activeChannel = chosen
            lifecycle.recordTriedChannelSignature(chosen.signature)
            guard case .emitConnected(let attemptTok, _) = lifecycle.handleChannelReady(
                peripheralKey: peripheralKey,
                channelToken: nextTok
            ) else { return nil }
            return (attemptTok, deviceName, peripheralKey, chosen.serviceUUID)
        }

        func disconnect() {
            lock.withLock {
                disconnectCalls += 1
                activeChannel = nil
                _ = lifecycle.cancelAll()
            }
        }

        func tryNextReadChannel() -> Bool {
            enum NextAction {
                case none
                case emitReady(UInt64, String, String, String?)
                case reconnectStarted
            }
            let action: NextAction = lock.withLock {
                guard let peekNext = remainingChannels.first else { return .none }
                // Delegate notify-reuse detection 100% to production `BMSConnectionLifecycleCoordinator` (NAV-26).
                switch lifecycle.beginChannelSwitch(
                    peripheralKey: peripheralKey,
                    nextNotifyKey: peekNext.notifyKey
                ) {
                case .switched(_, let nextTok):
                    inPlaceSwitchCount += 1
                    activeChannelToken = nextTok
                    let chosen = remainingChannels.removeFirst()
                    activeChannel = chosen
                    lifecycle.recordTriedChannelSignature(chosen.signature)
                    guard case .emitConnected(let attemptTok, _) = lifecycle.handleChannelReady(
                        peripheralKey: peripheralKey,
                        channelToken: nextTok
                    ) else { return .none }
                    return .emitReady(attemptTok, deviceName, peripheralKey, chosen.serviceUUID)
                case .reconnectRequired:
                    physicalReconnectCount += 1
                    activeChannel = nil
                    remainingChannels.removeAll()
                    return .reconnectStarted
                case .ignoreStale:
                    return .none
                }
            }
            switch action {
            case .none:
                return false
            case .emitReady(let tok, let name, let id, let svc):
                DispatchQueue.global().async { [weak self] in
                    self?.onConnectedAttempt?(tok, name, id, svc)
                }
                return true
            case .reconnectStarted:
                onReconnectPausedForStaleInjection?()
                if autoCompleteSharedNotifyReconnect {
                    completeSharedNotifyReconnect()
                }
                return true
            }
        }

        func completeSharedNotifyReconnect() {
            let ready: (UInt64, String, String, String?)? = lock.withLock {
                guard case .startDeferredConnect = lifecycle.handleTermination(
                    peripheralKey: peripheralKey,
                    kind: .didDisconnect,
                    observedPhysicalState: .disconnected
                ) else { return nil }
                return performConnectAndDiscoverLocked()
            }
            if let (tok, name, id, svc) = ready {
                DispatchQueue.global().async { [weak self] in
                    self?.onConnectedAttempt?(tok, name, id, svc)
                }
            }
        }

        func write(_ data: Data, preferWithResponse: Bool) {
            lock.withLock {
                if let sig = activeChannel?.signature {
                    writesByChannelSignature[sig, default: 0] += 1
                }
            }
        }

        /// Simulates a real CoreBluetooth `didUpdateValueFor` callback using ONLY the live `activeChannelToken`
        /// (never passing a fabricated old channel token).
        @discardableResult
        func deliverLiveNotification(_ data: Data) -> Bool {
            let tokenToEmit: UInt64? = lock.withLock {
                if case .emitNotification(let tok) = lifecycle.handleNotification(
                    peripheralKey: peripheralKey,
                    channelToken: activeChannelToken
                ) {
                    return tok
                }
                return nil
            }
            guard let tok = tokenToEmit else { return false }
            onNotificationAttempt?(tok, data)
            return true
        }
    }

    /// Round 9 Group 4 (NAV-23):
    /// Real ANT FFF3 service with Channel A (Write FFF4 / Notify FFF4) and Channel B (Write FFF3 / Notify FFF4)
    /// sharing Notify FFF4:
    /// - Switching from A -> B forces a physical reconnect (`reconnectRequired`) instead of in-place switch.
    /// - Late response from Channel A arriving during disconnect is blocked by real transport isolation
    ///   (`activeLink == nil`, ZERO fabricated old tokens!).
    /// - After reconnect, `triedChannelSignatures` skips Channel A, selects Channel B, and Channel B updates telemetry.
    func testRound9_Group04_SharedNotifyChannelSwitchForcesReconnectAndIsolatesStaleResponse() {
        let uuidANT = "99999999-4444-AAAA-AAAA-AAAAAAAAAAAA"
        let fff3Chars = [
            BMSBLECharacteristic(uuid: "FFF3", canWrite: true, canNotify: false),
            BMSBLECharacteristic(uuid: "FFF4", canWrite: true, canNotify: true)
        ]
        // Confirm real ANTBMSDriver profile produces both shared-notify channels on FFF3
        let endpoints = ANTBMSDriver.bleProfileStatic.endpoints(forService: "FFF3", characteristics: fff3Chars)
        XCTAssertEqual(endpoints.count, 2)
        XCTAssertEqual(endpoints[0], BMSBLEEndpoints(write: 1, notify: 1)) // A: Write FFF4, Notify FFF4
        XCTAssertEqual(endpoints[1], BMSBLEEndpoints(write: 0, notify: 1)) // B: Write FFF3, Notify FFF4

        var nowUptime: TimeInterval = 100.0
        let transport = SharedNotifyProductionWiredBMSTransport(serviceSpecs: [("FFF3", fff3Chars)])
        transport.autoCompleteSharedNotifyReconnect = false

        var staleDeliveredDuringDisconnect: Bool?
        let staleFrameFromChannelA = Self.makeLegacyANTFrame()
        let pausedExp = expectation(description: "shared-notify switch triggered physical reconnect")
        transport.onReconnectPausedForStaleInjection = { [weak transport] in
            // Attempt to deliver Channel A's late response using ONLY live transport state (no fake old token)
            staleDeliveredDuringDisconnect = transport?.deliverLiveNotification(staleFrameFromChannelA)
            pausedExp.fulfill()
        }

        let timing = SmartBMSBLEClient.TimingConfig(
            watchdogTickSec: 0.05,
            staleFrameMinTimeoutSec: 0.2,
            writeModeFlipTimeoutSec: 0.08,
            reconnectBaseDelaySec: 0.5,
            reconnectMaxDelaySec: 1.0
        )
        let client = SmartBMSBLEClient(transport: transport, timing: timing, uptimeProvider: { nowUptime })
        client.connect(config: BMSConfig(enabled: true, kind: .ant, deviceNameHint: "ANT-BMS", preferredDeviceID: uuidANT, pollIntervalSec: 1.0))
        client.syncBarrier()
        client.syncBarrier()
        XCTAssertEqual(transport.activeChannel?.writeUUID, "FFF4")
        XCTAssertEqual(transport.activeChannel?.notifyUUID, "FFF4")

        // Advance time so Channel A times out and watchdog calls tryNextReadChannel()
        nowUptime += 15.0
        wait(for: [pausedExp], timeout: 2.0)
        client.syncBarrier()

        XCTAssertEqual(transport.physicalReconnectCount, 1, "Shared-notify channel switch MUST force physical reconnect")
        XCTAssertEqual(transport.inPlaceSwitchCount, 0)
        XCTAssertEqual(staleDeliveredDuringDisconnect, false, "Late response from Channel A must be blocked during physical teardown without faking tokens")
        XCTAssertNil(client.telemetry.socPercent, "Late Channel A frame must NOT pollute client telemetry")

        // Complete serialized physical reconnect -> skips tried Channel A, binds Channel B (Write FFF3 / Notify FFF4)
        transport.completeSharedNotifyReconnect()
        let chBReadyExp = expectation(description: "Channel B ready after reconnect")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { chBReadyExp.fulfill() }
        wait(for: [chBReadyExp], timeout: 2.0)
        client.syncBarrier()

        XCTAssertEqual(transport.activeChannel?.writeUUID, "FFF3", "After reconnect, must advance to untried Channel B (Write FFF3)")
        XCTAssertEqual(transport.activeChannel?.notifyUUID, "FFF4")
        XCTAssertTrue(client.state.isConnected)
        XCTAssertTrue(transport.deliverLiveNotification(Self.makeLegacyANTFrame()))
        client.syncBarrier()
        XCTAssertEqual(client.telemetry.socPercent, 41)
        client.disconnect()
    }

    /// Round 9 Group 5 (NAV-23):
    /// (a) Distinct-notify alternate channel switches in-place without physical reconnect and succeeds;
    /// (b) Exhausting all channels (including shared-notify channels A & B) safely disconnects and recovers on next attempt.
    func testRound9_Group05_DistinctNotifyInPlaceSharedNotifyReconnectAndAllChannelsExhaustedRecovery() {
        let uuidANT = "99999999-5555-AAAA-AAAA-AAAAAAAAAAAA"

        // (a) Distinct Notify characteristics on FFE0: FFE1 (notify/write) -> FFE2/FFE3 (write/notify) switches in-place
        do {
            var nowUptime: TimeInterval = 100.0
            let ffe0Chars = [
                BMSBLECharacteristic(uuid: "FFE1", canWrite: true, canNotify: true),
                BMSBLECharacteristic(uuid: "FFE2", canWrite: true, canNotify: false),
                BMSBLECharacteristic(uuid: "FFE3", canWrite: false, canNotify: true)
            ]
            let transport = SharedNotifyProductionWiredBMSTransport(serviceSpecs: [("FFE0", ffe0Chars)])
            let timing = SmartBMSBLEClient.TimingConfig(
                watchdogTickSec: 0.05,
                staleFrameMinTimeoutSec: 0.2,
                writeModeFlipTimeoutSec: 0.08,
                reconnectBaseDelaySec: 0.5,
                reconnectMaxDelaySec: 1.0
            )
            let client = SmartBMSBLEClient(transport: transport, timing: timing, uptimeProvider: { nowUptime })
            client.connect(config: BMSConfig(enabled: true, kind: .ant, deviceNameHint: "ANT-BMS", preferredDeviceID: uuidANT, pollIntervalSec: 1.0))
            client.syncBarrier()
            client.syncBarrier()
            XCTAssertEqual(transport.activeChannel?.notifyUUID, "FFE1")

            nowUptime += 15.0
            let exp = expectation(description: "distinct notify switches in place")
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.25) { exp.fulfill() }
            wait(for: [exp], timeout: 2.0)
            client.syncBarrier()

            XCTAssertEqual(transport.inPlaceSwitchCount, 1, "Distinct notify channel should switch in-place")
            XCTAssertEqual(transport.physicalReconnectCount, 0, "Distinct notify channel must NOT force physical reconnect")
            XCTAssertEqual(transport.activeChannel?.notifyUUID, "FFE3")
            XCTAssertTrue(transport.deliverLiveNotification(Self.makeLegacyANTFrame()))
            client.syncBarrier()
            XCTAssertEqual(client.telemetry.socPercent, 41)
            client.disconnect()
        }

        // (b) All shared-notify channels fail -> safe disconnect & backoff reconnect resets triedChannelSignatures and recovers
        do {
            var nowUptime: TimeInterval = 200.0
            let fff3Chars = [
                BMSBLECharacteristic(uuid: "FFF3", canWrite: true, canNotify: false),
                BMSBLECharacteristic(uuid: "FFF4", canWrite: true, canNotify: true)
            ]
            let transport = SharedNotifyProductionWiredBMSTransport(serviceSpecs: [("FFF3", fff3Chars)])
            let timing = SmartBMSBLEClient.TimingConfig(
                watchdogTickSec: 0.05,
                staleFrameMinTimeoutSec: 0.15,
                writeModeFlipTimeoutSec: 0.06,
                reconnectBaseDelaySec: 0.1,
                reconnectMaxDelaySec: 0.2
            )
            let client = SmartBMSBLEClient(transport: transport, timing: timing, uptimeProvider: { nowUptime })
            client.connect(config: BMSConfig(enabled: true, kind: .ant, deviceNameHint: "ANT-BMS", preferredDeviceID: uuidANT, pollIntervalSec: 1.0))
            client.syncBarrier()
            client.syncBarrier()

            // Channel A times out -> shared-notify reconnect to Channel B
            nowUptime += 15.0
            let expB = expectation(description: "switched to B via reconnect")
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.25) { expB.fulfill() }
            wait(for: [expB], timeout: 2.0)
            client.syncBarrier()
            XCTAssertEqual(transport.activeChannel?.writeUUID, "FFF3")
            XCTAssertEqual(transport.physicalReconnectCount, 1)

            // Channel B also silent -> all channels exhausted -> client disconnects and schedules reconnect retry
            nowUptime += 15.0
            let deadline = Date().addingTimeInterval(1.5)
            while Date() < deadline {
                client.syncBarrier()
                if transport.disconnectCalls >= 1 && transport.connectCalls >= 2 {
                    break
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
            client.syncBarrier()

            XCTAssertGreaterThanOrEqual(transport.disconnectCalls, 1)
            XCTAssertGreaterThanOrEqual(transport.connectCalls, 2, "After exhausting all channels, backoff reconnect must retry cleanly")
            XCTAssertTrue(transport.deliverLiveNotification(Self.makeLegacyANTFrame()))
            client.syncBarrier()
            XCTAssertEqual(client.telemetry.socPercent, 41)
            client.disconnect()
        }
    }

    /// Round 9 Group 6 (NAV-24):
    /// Split-packet BLE advertisements for the same UUID merge `advertisedName` and `peripheralName`
    /// field-by-field without overwriting existing valid values; cached lookup & first-time bind succeed;
    /// explicit UUID strictly rejects same-name different-UUID devices.
    func testRound9_Group06_SplitPacketAdvertisementMergePreservesValidNameAndEnforcesExplicitUUID() {
        let uuidA = "99999999-6666-AAAA-AAAA-AAAAAAAAAAAA"
        let uuidB = "99999999-6666-BBBB-BBBB-BBBBBBBBBBBB"

        var cache = BMSDiscoveredCandidateCache()

        // Packet 1: advertisedName = "YY-BMS-01", peripheralName = nil
        let p1 = cache.upsert(peripheralKey: uuidA, advertisedName: "YY-BMS-01", peripheralName: nil)
        XCTAssertEqual(p1.advertisedName, "YY-BMS-01")
        XCTAssertNil(p1.peripheralName)

        // Packet 2 (scan response / GAP update): advertisedName = nil, peripheralName = "BT05"
        // MUST preserve advertisedName == "YY-BMS-01" instead of overwriting with nil!
        let p2 = cache.upsert(peripheralKey: uuidA, advertisedName: nil, peripheralName: "BT05")
        XCTAssertEqual(p2.advertisedName, "YY-BMS-01", "Missing advertisedName in second packet must NOT overwrite existing valid advertisedName")
        XCTAssertEqual(p2.peripheralName, "BT05")
        XCTAssertEqual(p2.displayName, "YY-BMS-01")

        // Packet 3 (empty/whitespace fields): must preserve BOTH existing fields
        let p3 = cache.upsert(peripheralKey: uuidA.lowercased(), advertisedName: "   ", peripheralName: "")
        XCTAssertEqual(p3.advertisedName, "YY-BMS-01")
        XCTAssertEqual(p3.peripheralName, "BT05")

        // Cached lookup with live peripheral.name == "BT05" or nil still preserves advertisedName == "YY-BMS-01"
        let cachedWithLiveGap = cache.candidate(for: uuidA, livePeripheralName: "BT05")
        XCTAssertEqual(cachedWithLiveGap.advertisedName, "YY-BMS-01")
        XCTAssertEqual(cachedWithLiveGap.peripheralName, "BT05")
        let cachedWithNilLive = cache.candidate(for: uuidA, livePeripheralName: nil)
        XCTAssertEqual(cachedWithNilLive.advertisedName, "YY-BMS-01")
        XCTAssertEqual(cachedWithNilLive.peripheralName, "BT05")

        // First-time binding (no configured UUID) using cached merged candidate matches "YY-BMS-01" cleanly
        var lc = BMSConnectionLifecycleCoordinator()
        _ = lc.beginRequest(attemptToken: 1, targetDeviceID: nil, nameHint: "YY-BMS-01")
        XCTAssertEqual(
            lc.initiateCandidate(cachedWithLiveGap, isSavedUUIDAttempt: false),
            .connectNow(peripheralKey: uuidA, attemptToken: 1)
        )
        _ = lc.handleDidConnect(peripheralKey: uuidA)
        _ = lc.handleChannelReady(peripheralKey: uuidA, channelToken: 1)

        // Once explicit UUID=A is bound, a different-UUID device B with identical advertised & GAP name MUST be rejected
        let impostorB = cache.upsert(peripheralKey: uuidB, advertisedName: "YY-BMS-01", peripheralName: "YY-BMS-01")
        _ = lc.beginRequest(attemptToken: 2, targetDeviceID: uuidA, nameHint: "YY-BMS-01")
        XCTAssertEqual(
            lc.initiateCandidate(impostorB, isSavedUUIDAttempt: false),
            .rejectTargetMismatch,
            "Explicit UUID=A must strictly reject same-name device B"
        )
    }

    // MARK: - Round 10 Mandatory Regression Groups 1–4 (NAV-25 / NAV-26)

    /// Round 10 Group 1 (NAV-25):
    /// P1 cancel times out leaving unconfirmed prior cancel -> P2 reconnects and reaches `.ready` ->
    /// P2 is cancelled and P3 is immediately requested (`deferredConnect = P3`) -> while P2 is still
    /// physically `.disconnecting` (or `.connected`), P1's late `didDisconnect` arrives.
    /// Production `BMSConnectionLifecycleCoordinator` MUST consume P1's unconfirmed cancel without
    /// popping P2 from `cancellingLinksByPeripheral` or prematurely releasing P3; only when P2 truly
    /// reaches `.disconnected` (or via bounded drain timeout) may P3 start.
    func testRound10_Group01_OldCallbackDuringPendingCancelNeverPrematurelyReleasesDeferredConnect() {
        let uuidP = "AAAAAAAA-1001-1001-1001-111111111111"
        var lc = BMSConnectionLifecycleCoordinator()

        // 1. P1 connects, actively disconnects, and times out while physically `.disconnected` -> unconfirmed count = 1
        XCTAssertEqual(lc.beginRequest(attemptToken: 1, targetDeviceID: uuidP, nameHint: "YY-P"), .none)
        XCTAssertEqual(
            lc.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY-P"], isSavedUUIDAttempt: true),
            .connectNow(peripheralKey: uuidP, attemptToken: 1)
        )
        XCTAssertEqual(lc.handleDidConnect(peripheralKey: uuidP), .proceedDiscoverServices(attemptToken: 1, channelToken: 1))
        XCTAssertEqual(lc.handleChannelReady(peripheralKey: uuidP, channelToken: 1), .emitConnected(attemptToken: 1, channelToken: 1))
        XCTAssertEqual(lc.cancelAll(), .cancelPeripheral(peripheralKey: uuidP, cancelledToken: 1))
        XCTAssertEqual(lc.handleCancelDrainTimeout(peripheralKey: uuidP, observedPhysicalState: .disconnected), .ignoreUnknown)
        XCTAssertEqual(lc.unconfirmedPriorCancelsByPeripheral[uuidP], 1)

        // 2. P2 reconnects and reaches `.ready`
        XCTAssertEqual(lc.beginRequest(attemptToken: 2, targetDeviceID: uuidP, nameHint: "YY-P"), .none)
        XCTAssertEqual(
            lc.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY-P"], isSavedUUIDAttempt: true),
            .connectNow(peripheralKey: uuidP, attemptToken: 2)
        )
        XCTAssertEqual(lc.handleDidConnect(peripheralKey: uuidP), .proceedDiscoverServices(attemptToken: 2, channelToken: 1))
        XCTAssertEqual(lc.handleChannelReady(peripheralKey: uuidP, channelToken: 1), .emitConnected(attemptToken: 2, channelToken: 1))

        // 3. Cancel P2 and immediately request P3 -> P2 enters cancellingLinksByPeripheral, P3 is deferred
        XCTAssertEqual(
            lc.beginRequest(attemptToken: 3, targetDeviceID: uuidP, nameHint: "YY-P"),
            .cancelPeripheral(peripheralKey: uuidP, cancelledToken: 2)
        )
        XCTAssertEqual(
            lc.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY-P"], isSavedUUIDAttempt: true),
            .deferUntilCancelDrains(peripheralKey: uuidP, attemptToken: 3)
        )
        XCTAssertTrue(lc.hasPendingCancel(for: uuidP))
        XCTAssertEqual(lc.deferredConnect?.attemptToken, 3)

        // 4. P1's late `didDisconnect` arrives while P2 is STILL `.disconnecting`!
        //    MUST NOT pop P2's cancel entry and MUST NOT start P3 prematurely!
        XCTAssertEqual(
            lc.handleTermination(peripheralKey: uuidP, kind: .didDisconnect, observedPhysicalState: .disconnecting),
            .ignoredStaleCancel(cancelledToken: 0),
            "Late P1 didDisconnect while P2 is still .disconnecting MUST NOT prematurely release P3"
        )
        XCTAssertTrue(lc.hasPendingCancel(for: uuidP), "P2 must remain in cancellingLinksByPeripheral")
        XCTAssertNil(lc.activeLink, "P3 must NOT be active yet")
        XCTAssertEqual(lc.deferredConnect?.attemptToken, 3, "P3 must remain deferred")
        XCTAssertFalse(lc.hasUnconfirmedPriorCancel(for: uuidP), "P1's unconfirmed cancel record was consumed")

        // Even an unexpected premature callback while physical state is still `.connected` must NOT release P3
        XCTAssertEqual(
            lc.handleTermination(peripheralKey: uuidP, kind: .didDisconnect, observedPhysicalState: .connected),
            .ignoredStaleCancel(cancelledToken: 0)
        )
        XCTAssertTrue(lc.hasPendingCancel(for: uuidP))
        XCTAssertNil(lc.activeLink)

        // 5. P2 truly finishes disconnecting (`observedPhysicalState == .disconnected`) -> P3 starts cleanly!
        XCTAssertEqual(
            lc.handleTermination(peripheralKey: uuidP, kind: .didDisconnect, observedPhysicalState: .disconnected),
            .startDeferredConnect(peripheralKey: uuidP, attemptToken: 3, isSavedUUIDAttempt: true)
        )
        XCTAssertFalse(lc.hasPendingCancel(for: uuidP))
        XCTAssertEqual(lc.activeLink?.attemptToken, 3)
        XCTAssertEqual(lc.activeLink?.hasUnconfirmedPriorCancel, false)
        XCTAssertEqual(lc.handleDidConnect(peripheralKey: uuidP), .proceedDiscoverServices(attemptToken: 3, channelToken: 1))
        XCTAssertEqual(lc.handleChannelReady(peripheralKey: uuidP, channelToken: 1), .emitConnected(attemptToken: 3, channelToken: 1))

        // 6. P3's genuine disconnect emits cleanly
        XCTAssertEqual(
            lc.handleTermination(peripheralKey: uuidP, kind: .didDisconnect, observedPhysicalState: .disconnected),
            .emitDisconnected(attemptToken: 3)
        )
    }

    /// Round 10 Group 2 (NAV-25):
    /// Repeated consecutive cancels, out-of-order late callbacks during `.disconnecting`, bounded drain
    /// timeout retry & abort when stuck, never-delivered old callbacks with genuine disconnect of new link,
    /// and clean Bluetooth poweredOff/poweredOn recovery.
    func testRound10_Group02_RepeatedCancelsOutOfOrderNeverDeliveredGenuineDisconnectAndBluetoothReset() {
        let uuidP = "AAAAAAAA-1002-1002-1002-222222222222"
        var lc = BMSConnectionLifecycleCoordinator()

        // Accumulate 2 unconfirmed prior cancels (P1, P2)
        for token: UInt64 in [1, 2] {
            _ = lc.beginRequest(attemptToken: token, targetDeviceID: uuidP, nameHint: "YY-P")
            _ = lc.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY-P"], isSavedUUIDAttempt: true)
            _ = lc.handleDidConnect(peripheralKey: uuidP)
            _ = lc.handleChannelReady(peripheralKey: uuidP, channelToken: 1)
            _ = lc.cancelAll()
            _ = lc.handleCancelDrainTimeout(peripheralKey: uuidP, observedPhysicalState: .disconnected)
        }
        XCTAssertEqual(lc.unconfirmedPriorCancelsByPeripheral[uuidP], 2)

        // P3 connects, then cancelled and P4 requested
        _ = lc.beginRequest(attemptToken: 3, targetDeviceID: uuidP, nameHint: "YY-P")
        _ = lc.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY-P"], isSavedUUIDAttempt: true)
        _ = lc.handleDidConnect(peripheralKey: uuidP)
        _ = lc.handleChannelReady(peripheralKey: uuidP, channelToken: 1)
        _ = lc.beginRequest(attemptToken: 4, targetDeviceID: uuidP, nameHint: "YY-P")
        XCTAssertEqual(
            lc.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY-P"], isSavedUUIDAttempt: true),
            .deferUntilCancelDrains(peripheralKey: uuidP, attemptToken: 4)
        )

        // Out-of-order late didFailToConnect (P2) arrives while P3 is still `.disconnecting` -> consumes 1 (2 -> 1), P4 stays deferred
        XCTAssertEqual(
            lc.handleTermination(peripheralKey: uuidP, kind: .didFailToConnect, observedPhysicalState: .disconnecting),
            .ignoredStaleCancel(cancelledToken: 0)
        )
        XCTAssertEqual(lc.unconfirmedPriorCancelsByPeripheral[uuidP], 1)
        XCTAssertTrue(lc.hasPendingCancel(for: uuidP))
        XCTAssertNil(lc.activeLink)

        // Bounded drain timeout while P3 is still `.disconnecting`: retries up to maxCancelDrainRetries, then aborts P4 safely
        XCTAssertEqual(
            lc.handleCancelDrainTimeout(peripheralKey: uuidP, observedPhysicalState: .disconnecting),
            .retryCancel(peripheralKey: uuidP)
        )
        XCTAssertEqual(
            lc.handleCancelDrainTimeout(peripheralKey: uuidP, observedPhysicalState: .disconnecting),
            .retryCancel(peripheralKey: uuidP)
        )
        XCTAssertEqual(
            lc.handleCancelDrainTimeout(peripheralKey: uuidP, observedPhysicalState: .disconnecting),
            .abortDeferredDueToStuckCancel(peripheralKey: uuidP, attemptToken: 4)
        )
        XCTAssertNil(lc.deferredConnect)

        // Later P3 actually disconnects (`.disconnected`), followed by P5 connecting while 1 old cancel (P1) NEVER arrives
        XCTAssertEqual(
            lc.handleTermination(peripheralKey: uuidP, kind: .didDisconnect, observedPhysicalState: .disconnected),
            .ignoredStaleCancel(cancelledToken: 3)
        )
        XCTAssertFalse(lc.hasPendingCancel(for: uuidP))
        XCTAssertEqual(lc.unconfirmedPriorCancelsByPeripheral[uuidP], 1)

        _ = lc.beginRequest(attemptToken: 5, targetDeviceID: uuidP, nameHint: "YY-P")
        XCTAssertEqual(
            lc.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY-P"], isSavedUUIDAttempt: true),
            .connectNow(peripheralKey: uuidP, attemptToken: 5)
        )
        XCTAssertEqual(lc.activeLink?.hasUnconfirmedPriorCancel, true)
        _ = lc.handleDidConnect(peripheralKey: uuidP)
        _ = lc.handleChannelReady(peripheralKey: uuidP, channelToken: 1)

        // P1 callback NEVER arrives; P5 suffers genuine disconnect (`.disconnected`) -> MUST NOT be swallowed!
        XCTAssertEqual(
            lc.handleTermination(peripheralKey: uuidP, kind: .didDisconnect, observedPhysicalState: .disconnected),
            .emitDisconnected(attemptToken: 5)
        )
        XCTAssertNil(lc.activeLink)

        // Bluetooth poweredOff/reset clears all pending cancels and unconfirmed prior cancel evidence while keeping activeRequest
        _ = lc.beginRequest(attemptToken: 6, targetDeviceID: uuidP, nameHint: "YY-P")
        _ = lc.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY-P"], isSavedUUIDAttempt: true)
        _ = lc.beginRequest(attemptToken: 7, targetDeviceID: uuidP, nameHint: "YY-P")
        _ = lc.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY-P"], isSavedUUIDAttempt: true)
        XCTAssertTrue(lc.hasPendingCancel(for: uuidP))
        XCTAssertTrue(lc.hasUnconfirmedPriorCancel(for: uuidP))

        XCTAssertEqual(lc.handleBluetoothUnavailable(), 7)
        XCTAssertFalse(lc.hasPendingCancel(for: uuidP))
        XCTAssertFalse(lc.hasUnconfirmedPriorCancel(for: uuidP))
        XCTAssertNil(lc.deferredConnect)
        XCTAssertEqual(lc.activeRequest?.attemptToken, 7)

        // After Bluetooth recovers, attempt 7 connects cleanly with no stale state
        XCTAssertEqual(
            lc.initiatePeripheral(peripheralKey: uuidP, candidateNames: ["YY-P"], isSavedUUIDAttempt: true),
            .connectNow(peripheralKey: uuidP, attemptToken: 7)
        )
        XCTAssertEqual(lc.activeLink?.hasUnconfirmedPriorCancel, false)
    }

    /// Round 10 Group 3 (NAV-26):
    /// Real `ANTBMSDriver` FFF0 candidate sequence (Write/Notify):
    /// A: FFF2/FFF1 -> B: FFF1/FFF2 -> C: FFF1/FFF1
    /// - A -> B uses distinct Notify (FFF1 -> FFF2): switches in-place via production `beginChannelSwitch`.
    /// - B -> C is non-adjacent to A, yet C reuses A's Notify FFF1 on the same physical link:
    ///   production `BMSConnectionLifecycleCoordinator.beginChannelSwitch(nextNotifyKey:)` MUST detect
    ///   `usedNotifyKeys.contains("FFF0|FFF1")` and force `.reconnectRequired`.
    /// - Late response from Channel A during teardown is blocked (zero fabricated tokens).
    /// - After physical reconnect, `usedNotifyKeys` is cleared while `triedChannelSignatures` is preserved,
    ///   skipping A & B and landing directly on C (FFF1/FFF1) which receives live telemetry cleanly.
    func testRound10_Group03_RealANTFFF0NonAdjacentNotifyReuseForcesReconnectAndIsolatesStaleResponse() {
        let uuidANT = "AAAAAAAA-1003-1003-1003-333333333333"
        let fff0Chars = [
            BMSBLECharacteristic(uuid: "FFF1", canWrite: true, canNotify: true),
            BMSBLECharacteristic(uuid: "FFF2", canWrite: true, canNotify: true)
        ]

        // Verify real ANTBMSDriver profile produces exact A -> B -> C order on FFF0
        let endpoints = ANTBMSDriver.bleProfileStatic.endpoints(forService: "FFF0", characteristics: fff0Chars)
        XCTAssertEqual(endpoints.count, 3)
        XCTAssertEqual(endpoints[0], BMSBLEEndpoints(write: 1, notify: 0)) // A: Write FFF2 / Notify FFF1
        XCTAssertEqual(endpoints[1], BMSBLEEndpoints(write: 0, notify: 1)) // B: Write FFF1 / Notify FFF2
        XCTAssertEqual(endpoints[2], BMSBLEEndpoints(write: 0, notify: 0)) // C: Write FFF1 / Notify FFF1

        var nowUptime: TimeInterval = 100.0
        let transport = SharedNotifyProductionWiredBMSTransport(serviceSpecs: [("FFF0", fff0Chars)])
        transport.autoCompleteSharedNotifyReconnect = false

        var staleFromAConsumedDuringTeardown: Bool?
        let staleFrameFromA = Self.makeLegacyANTFrame()
        let reconnectPausedExp = expectation(description: "B -> C non-adjacent Notify FFF1 reuse forced physical reconnect")
        transport.onReconnectPausedForStaleInjection = { [weak transport] in
            staleFromAConsumedDuringTeardown = transport?.deliverLiveNotification(staleFrameFromA)
            reconnectPausedExp.fulfill()
        }

        let timing = SmartBMSBLEClient.TimingConfig(
            watchdogTickSec: 0.05,
            staleFrameMinTimeoutSec: 0.2,
            writeModeFlipTimeoutSec: 0.08,
            reconnectBaseDelaySec: 0.5,
            reconnectMaxDelaySec: 1.0
        )
        let client = SmartBMSBLEClient(transport: transport, timing: timing, uptimeProvider: { nowUptime })
        client.connect(config: BMSConfig(enabled: true, kind: .ant, deviceNameHint: "ANT-BMS", preferredDeviceID: uuidANT, pollIntervalSec: 1.0))
        client.syncBarrier()
        client.syncBarrier()

        let keyFFF1 = BMSConnectionLifecycleCoordinator.notifyCharacteristicKey(serviceUUID: "FFF0", notifyUUID: "FFF1")
        let keyFFF2 = BMSConnectionLifecycleCoordinator.notifyCharacteristicKey(serviceUUID: "FFF0", notifyUUID: "FFF2")
        let sigA = BMSConnectionLifecycleCoordinator.channelSignature(serviceUUID: "FFF0", writeUUID: "FFF2", notifyUUID: "FFF1")
        let sigB = BMSConnectionLifecycleCoordinator.channelSignature(serviceUUID: "FFF0", writeUUID: "FFF1", notifyUUID: "FFF2")
        let sigC = BMSConnectionLifecycleCoordinator.channelSignature(serviceUUID: "FFF0", writeUUID: "FFF1", notifyUUID: "FFF1")

        // Step 1: Starts on Channel A (Write FFF2 / Notify FFF1)
        XCTAssertEqual(transport.activeChannel?.writeUUID, "FFF2")
        XCTAssertEqual(transport.activeChannel?.notifyUUID, "FFF1")
        XCTAssertEqual(transport.activeUsedNotifyKeys, [keyFFF1])
        XCTAssertEqual(transport.physicalReconnectCount, 0)
        XCTAssertEqual(transport.inPlaceSwitchCount, 0)

        // Step 2: Channel A times out -> switches in-place to Channel B (Write FFF1 / Notify FFF2)
        nowUptime += 15.0
        let chBExp = expectation(description: "A -> B in-place switch completed")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.25) { chBExp.fulfill() }
        wait(for: [chBExp], timeout: 2.0)
        client.syncBarrier()

        XCTAssertEqual(transport.activeChannel?.writeUUID, "FFF1")
        XCTAssertEqual(transport.activeChannel?.notifyUUID, "FFF2")
        XCTAssertEqual(transport.inPlaceSwitchCount, 1, "A -> B has distinct Notify and should switch in-place")
        XCTAssertEqual(transport.physicalReconnectCount, 0, "A -> B must NOT trigger unnecessary reconnect")
        XCTAssertEqual(transport.activeUsedNotifyKeys, [keyFFF1, keyFFF2])

        // Step 3: Channel B times out -> next is Channel C (Write FFF1 / Notify FFF1), reusing A's Notify!
        nowUptime += 15.0
        wait(for: [reconnectPausedExp], timeout: 2.0)
        client.syncBarrier()

        XCTAssertEqual(transport.physicalReconnectCount, 1, "Non-adjacent Notify FFF1 reuse (B -> C) MUST force physical reconnect")
        XCTAssertEqual(staleFromAConsumedDuringTeardown, false, "Late response from A must be blocked during physical teardown")
        XCTAssertNil(client.telemetry.socPercent, "Late frame from A must NOT pollute telemetry")
        XCTAssertEqual(transport.triedChannelSignatures, [sigA, sigB])

        // Step 4: Complete physical reconnect -> usedNotifyKeys resets to only C's FFF0|FFF1,
        //         triedChannelSignatures skips A & B, and lands directly on Channel C (FFF1/FFF1).
        transport.completeSharedNotifyReconnect()
        let chCReadyExp = expectation(description: "Channel C ready after physical reconnect")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { chCReadyExp.fulfill() }
        wait(for: [chCReadyExp], timeout: 2.0)
        client.syncBarrier()

        XCTAssertEqual(transport.activeChannel?.writeUUID, "FFF1")
        XCTAssertEqual(transport.activeChannel?.notifyUUID, "FFF1")
        XCTAssertEqual(transport.activeUsedNotifyKeys, [keyFFF1], "New physical link must have fresh usedNotifyKeys")
        XCTAssertEqual(transport.triedChannelSignatures, [sigA, sigB, sigC])
        XCTAssertTrue(client.state.isConnected)
        XCTAssertTrue(transport.deliverLiveNotification(Self.makeLegacyANTFrame()))
        client.syncBarrier()
        XCTAssertEqual(client.telemetry.socPercent, 41)
        client.disconnect()
    }

    /// Round 10 Group 4 (NAV-26):
    /// Verifies (a) distinct-notify in-place switch without reconnect, (b) adjacent-notify reuse forces
    /// reconnect, and (c) exhausting all FFF0 candidates (A, B, C) cleanly disconnects and clears
    /// `triedChannelSignatures` on the next connection attempt so all candidates recover.
    func testRound10_Group04_DistinctNotifyInPlaceAdjacentReuseReconnectAndAllChannelsExhaustedRecovery() {
        let uuidANT = "AAAAAAAA-1004-1004-1004-444444444444"

        // (a) Distinct-notify in-place switch (FFE0: FFE2/FFE3 -> FFE3/FFE2)
        do {
            let ffe0Chars = [
                BMSBLECharacteristic(uuid: "FFE2", canWrite: true, canNotify: true),
                BMSBLECharacteristic(uuid: "FFE3", canWrite: true, canNotify: true)
            ]
            var nowUptime: TimeInterval = 200.0
            let transport = SharedNotifyProductionWiredBMSTransport(serviceSpecs: [("FFE0", ffe0Chars)])
            let timing = SmartBMSBLEClient.TimingConfig(
                watchdogTickSec: 0.05,
                staleFrameMinTimeoutSec: 0.2,
                writeModeFlipTimeoutSec: 0.08,
                reconnectBaseDelaySec: 0.5,
                reconnectMaxDelaySec: 1.0
            )
            let client = SmartBMSBLEClient(transport: transport, timing: timing, uptimeProvider: { nowUptime })
            client.connect(config: BMSConfig(enabled: true, kind: .ant, deviceNameHint: "ANT-BMS", preferredDeviceID: uuidANT, pollIntervalSec: 1.0))
            client.syncBarrier()
            client.syncBarrier()
            XCTAssertEqual(transport.activeChannel?.notifyUUID, "FFE3")

            nowUptime += 15.0
            let switchedExp = expectation(description: "distinct notify in-place switch")
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.25) { switchedExp.fulfill() }
            wait(for: [switchedExp], timeout: 2.0)
            client.syncBarrier()

            XCTAssertEqual(transport.activeChannel?.notifyUUID, "FFE2")
            XCTAssertEqual(transport.inPlaceSwitchCount, 1)
            XCTAssertEqual(transport.physicalReconnectCount, 0)
            XCTAssertTrue(transport.deliverLiveNotification(Self.makeLegacyANTFrame()))
            client.syncBarrier()
            XCTAssertEqual(client.telemetry.socPercent, 41)
            client.disconnect()
        }

        // (b) Adjacent-notify reuse forces reconnect (FFF3: FFF4/FFF4 -> FFF3/FFF4)
        do {
            let fff3Chars = [
                BMSBLECharacteristic(uuid: "FFF3", canWrite: true, canNotify: false),
                BMSBLECharacteristic(uuid: "FFF4", canWrite: true, canNotify: true)
            ]
            var nowUptime: TimeInterval = 300.0
            let transport = SharedNotifyProductionWiredBMSTransport(serviceSpecs: [("FFF3", fff3Chars)])
            let timing = SmartBMSBLEClient.TimingConfig(
                watchdogTickSec: 0.05,
                staleFrameMinTimeoutSec: 0.2,
                writeModeFlipTimeoutSec: 0.08,
                reconnectBaseDelaySec: 0.5,
                reconnectMaxDelaySec: 1.0
            )
            let client = SmartBMSBLEClient(transport: transport, timing: timing, uptimeProvider: { nowUptime })
            client.connect(config: BMSConfig(enabled: true, kind: .ant, deviceNameHint: "ANT-BMS", preferredDeviceID: uuidANT, pollIntervalSec: 1.0))
            client.syncBarrier()
            client.syncBarrier()
            XCTAssertEqual(transport.activeChannel?.writeUUID, "FFF4")

            nowUptime += 15.0
            let switchedExp = expectation(description: "adjacent notify reuse reconnect")
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { switchedExp.fulfill() }
            wait(for: [switchedExp], timeout: 2.0)
            client.syncBarrier()

            XCTAssertEqual(transport.activeChannel?.writeUUID, "FFF3")
            XCTAssertEqual(transport.activeChannel?.notifyUUID, "FFF4")
            XCTAssertEqual(transport.physicalReconnectCount, 1)
            XCTAssertEqual(transport.inPlaceSwitchCount, 0)
            client.disconnect()
        }

        // (c) Exhausting all FFF0 channels (A, B, C) disconnects cleanly and next connect clears tried signatures
        do {
            let fff0Chars = [
                BMSBLECharacteristic(uuid: "FFF1", canWrite: true, canNotify: true),
                BMSBLECharacteristic(uuid: "FFF2", canWrite: true, canNotify: true)
            ]
            var nowUptime: TimeInterval = 400.0
            let transport = SharedNotifyProductionWiredBMSTransport(serviceSpecs: [("FFF0", fff0Chars)])
            let timing = SmartBMSBLEClient.TimingConfig(
                watchdogTickSec: 0.05,
                staleFrameMinTimeoutSec: 0.2,
                writeModeFlipTimeoutSec: 0.08,
                reconnectBaseDelaySec: 0.15,
                reconnectMaxDelaySec: 0.3
            )
            let client = SmartBMSBLEClient(transport: transport, timing: timing, uptimeProvider: { nowUptime })
            client.connect(config: BMSConfig(enabled: true, kind: .ant, deviceNameHint: "ANT-BMS", preferredDeviceID: uuidANT, pollIntervalSec: 1.0))
            client.syncBarrier()
            client.syncBarrier()

            // Advance through A -> B (in-place) -> C (reconnect) -> exhausted (disconnect + fresh reconnect to A)
            for _ in 0..<3 {
                nowUptime += 15.0
                let stepExp = expectation(description: "advance channel step")
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { stepExp.fulfill() }
                wait(for: [stepExp], timeout: 2.0)
                client.syncBarrier()
            }

            XCTAssertEqual(transport.connectCalls, 2, "Exhausting all 3 candidates must trigger clean reconnect attempt")
            XCTAssertEqual(transport.activeChannel?.writeUUID, "FFF2", "Fresh reconnect must reset triedChannelSignatures and restart from A")
            XCTAssertEqual(transport.activeChannel?.notifyUUID, "FFF1")
            XCTAssertTrue(transport.deliverLiveNotification(Self.makeLegacyANTFrame()))
            client.syncBarrier()
            XCTAssertEqual(client.telemetry.socPercent, 41)
            client.disconnect()
        }
    }
}
#endif
