// Read-only YYBMS Modbus FC03 protocol engine adapted from CarWithin / maibms (MIT).
// Strictly read-only: only FC03 read-register queries on whitelisted register blocks are ever emitted.
import Foundation

private struct ByteReader {
    let bytes: [UInt8]

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    func u8(_ index: Int) -> Int { Int(bytes[index]) }
    func le16(_ index: Int) -> Int { u8(index) | (u8(index + 1) << 8) }
    func be16(_ index: Int) -> Int { (u8(index) << 8) | u8(index + 1) }
    func le32(_ index: Int) -> UInt32 { UInt32(le16(index)) | (UInt32(le16(index + 2)) << 16) }
    func li32(_ index: Int) -> Int { Int(Int32(bitPattern: le32(index))) }
    func bi16(_ index: Int) -> Int { Int(Int16(bitPattern: UInt16(be16(index)))) }

    func asciiText(_ index: Int, _ count: Int) -> String {
        let upper = min(bytes.count, index + count)
        guard index < upper else { return "" }
        let slice = bytes[index..<upper].prefix { $0 != 0 }.filter { (32...126).contains($0) }
        return (String(bytes: slice, encoding: .ascii) ?? "").trimmingCharacters(in: .whitespaces)
    }
}

/// 彦阳保护板（YYBMS）只读 Modbus RTU FC03 协议状态机。
/// - 支持 YYBMS B 主协议（Profile `0x003F/4` + Summary `0x0001/79` + Status `0x0050/80`）
/// - 支持旧 A 布局识别与读取（`0x0001/47` + `0x0030/42` + `0x005A/22`）
/// - 支持广播从机地址探测（`0x00: 0x0000/1`）
/// - 严格单请求在途、4096B 有界缓冲、任意 BLE 分片重组、逐字节错误重同步、出站白名单闸门
public final class YYBMSProtocol {
    public static let maximumBufferBytes = 4096
    private static let magicSBDM: UInt32 = 0x4D44_4253 // "SBDM" little-endian
    private static let thermalSkipPrefixes: Set<String> = ["0001", "5948", "0008", "0009", "000A", "010A"]

    public private(set) var variant: YYBMSProtocolVariant = .unknown
    public private(set) var slaveAddress: Int = 1
    public private(set) var lastError: String?
    public private(set) var crcMismatchCount: Int = 0
    /// 电流方向极性模式（支持不同批次 YYBMS 固件及反接场景，确保动能回收为负功率）
    public var currentPolarity: YYBMSCurrentPolarity = .auto
    public private(set) var halted: Bool = false

    private(set) var buffer: [UInt8] = []
    private var pendingCommand: Int?
    private var sentAt: TimeInterval = 0
    private var lastFragmentAt: TimeInterval = 0
    private var nextAllowedAt: TimeInterval = 0
    private var step: Int = 0
    private var probeAttempts: Int = 0
    private var addressDiscoveryTried: Bool = false

    private var cellCount: Int = 0
    private var thermalEnabled: Bool = true
    private var sensorCounts: (battery: Int, mos: Int, balance: Int) = (0, 0, 0)
    private var mainReceivedAt: TimeInterval = -.infinity
    private var auxiliaryReceivedAt: TimeInterval = -.infinity

    private var currentReading: YYBMSReading?

    public init() {}

    public func reset() {
        variant = .unknown
        slaveAddress = 1
        lastError = nil
        halted = false
        buffer.removeAll(keepingCapacity: true)
        pendingCommand = nil
        sentAt = 0
        lastFragmentAt = 0
        nextAllowedAt = 0
        step = 0
        probeAttempts = 0
        addressDiscoveryTried = false
        cellCount = 0
        thermalEnabled = true
        sensorCounts = (0, 0, 0)
        mainReceivedAt = -.infinity
        auxiliaryReceivedAt = -.infinity
        currentReading = nil
    }

    // MARK: - Device Hint Identification

    /// 识别可能是彦阳保护板的蓝牙名称/服务（仅用于 UI 提示排序，通用 FFE0 仍允许手动选择）
    public static func isLikelyYanyang(name: String, serviceUUIDs: [String]) -> Bool {
        let upper = name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !upper.hasPrefix("CJ01") else { return false }
        if upper.range(of: "^BT[0-9]+$", options: .regularExpression) != nil {
            return true
        }
        if ["YYBMS", "YY-", "彦阳"].contains(where: { upper.hasPrefix($0) }) {
            return true
        }
        let normalizedServices = serviceUUIDs.map {
            $0.uppercased().replacingOccurrences(of: "0000-1000-8000-00805F9B34FB", with: "")
        }
        return normalizedServices.contains { $0 == "FEE9" || $0 == "0000FEE9-" }
    }

    // MARK: - CRC16 & Strict Outbound Read-Only Whitelist

    public static func crc16Modbus(_ bytes: [UInt8]) -> UInt16 {
        bytes.reduce(UInt16.max) { crc, byte in
            var value = crc ^ UInt16(byte)
            for _ in 0..<8 {
                value = (value & 1 == 0) ? (value >> 1) : ((value >> 1) ^ 0xA001)
            }
            return value
        }
    }

    public static func appendCRC(_ bytes: [UInt8]) -> [UInt8] {
        let crc = crc16Modbus(bytes)
        return bytes + [UInt8(truncatingIfNeeded: crc), UInt8(crc >> 8)]
    }

    /// BLE 写入边界二次白名单校验：只允许经过验证的 FC03 只读寄存器查询帧。
    public static func permitsOutbound(_ data: Data) -> Bool {
        let b = [UInt8](data)
        guard b.count == 8, b[0] <= 247, b[1] == 0x03 else { return false }
        guard appendCRC(Array(b.prefix(6))) == b else { return false }
        let reader = ByteReader(b)
        let pair = (reader.be16(2), reader.be16(4))
        if b[0] == 0 {
            return pair == (0, 1)
        }
        let allowed: [(Int, Int)] = [
            (63, 4),   // Profile / layout probe
            (1, 79),   // YYBMS B summary
            (80, 80),  // YYBMS B status
            (1, 47),   // Legacy A main
            (48, 42),  // Legacy A extended cells
            (90, 22)   // Legacy A auxiliary
        ]
        return allowed.contains { $0 == pair }
    }

    // MARK: - Polling & Timeout

    public func nextRequest(now: TimeInterval) -> Data? {
        guard !halted else { return nil }
        checkTimeout(now: now)
        guard pendingCommand == nil, !halted, now >= nextAllowedAt else { return nil }

        let command: Int
        let count: Int
        if step == -1 {
            command = 0
            count = 1
        } else if variant == .unknown && probeAttempts < 2 {
            command = 63
            count = 4
        } else if variant == .legacyA {
            switch step % 3 {
            case 0: (command, count) = (1, 47)
            case 1: (command, count) = (48, 42)
            default: (command, count) = (90, 22)
            }
        } else {
            (command, count) = (step % 2 == 0) ? (1, 79) : (80, 80)
        }

        let address = (command == 0) ? 0 : slaveAddress
        let raw = Self.appendCRC([
            UInt8(address),
            0x03,
            UInt8((command >> 8) & 0xFF),
            UInt8(command & 0xFF),
            UInt8((count >> 8) & 0xFF),
            UInt8(count & 0xFF)
        ])
        let frame = Data(raw)
        guard Self.permitsOutbound(frame) else {
            halted = true
            lastError = "只读命令白名单校验失败"
            return nil
        }

        pendingCommand = command
        sentAt = now
        nextAllowedAt = now + 0.3
        buffer.removeAll(keepingCapacity: true)
        return frame
    }

    private func checkTimeout(now: TimeInterval) {
        guard let command = pendingCommand, now - sentAt >= 3.0 else { return }
        // 若仍在持续接收 BLE 分片，给予最长 10 秒重组窗口
        if !buffer.isEmpty && (now - lastFragmentAt) < 3.0 && (now - sentAt) < 10.0 {
            return
        }
        pendingCommand = nil
        buffer.removeAll(keepingCapacity: true)
        lastError = "彦阳保护板读取超时"
        if variant == .unknown {
            if command == 63 {
                probeAttempts += 1
            } else if command == 1 && !addressDiscoveryTried {
                addressDiscoveryTried = true
                step = -1
            } else {
                variant = .legacyA
                step = 0
            }
        }
    }

    // MARK: - Inbound Stream Parsing

    public func append(_ data: Data, now: TimeInterval) -> [YYBMSReading] {
        checkTimeout(now: now)
        guard !halted else { return [] }
        lastFragmentAt = now

        var results: [YYBMSReading] = []
        for byte in data.suffix(Self.maximumBufferBytes * 2) {
            if buffer.count >= Self.maximumBufferBytes {
                buffer.removeFirst()
                lastError = "接收缓冲已满"
            }
            buffer.append(byte)
            while !buffer.isEmpty {
                let beforeCount = buffer.count
                results.append(contentsOf: drain(now: now))
                if buffer.count == beforeCount { break }
            }
        }
        return results
    }

    private func completeRequest(now: TimeInterval) {
        pendingCommand = nil
        lastError = nil
        nextAllowedAt = now + 0.3
    }

    private func drain(now: TimeInterval) -> [YYBMSReading] {
        guard !buffer.isEmpty else { return [] }
        guard buffer[0] > 0 && buffer[0] <= 247 else {
            buffer.removeFirst()
            return []
        }
        guard buffer.count >= 3 else { return [] }
        guard buffer[1] == 0x03 || buffer[1] == 0x83 else {
            buffer.removeFirst()
            return []
        }
        let frameLength = (buffer[1] == 0x03) ? (Int(buffer[2]) + 5) : 5
        guard frameLength <= 167, buffer[1] != 0x03 || (buffer[2] % 2 == 0) else {
            buffer.removeFirst()
            return []
        }
        guard buffer.count >= frameLength else { return [] }

        let frame = Array(buffer.prefix(frameLength))
        guard Self.appendCRC(Array(frame.dropLast(2))) == frame else {
            buffer.removeFirst()
            crcMismatchCount += 1
            lastError = "彦阳 CRC 校验失败"
            return []
        }
        buffer.removeFirst(frameLength)

        guard let command = pendingCommand, command == 0 || Int(frame[0]) == slaveAddress else {
            return []
        }
        if frame[1] == 0x83 {
            sentAt = now - 10
            checkTimeout(now: now)
            return []
        }

        let expectedPayloadLength: Int
        switch command {
        case 63: expectedPayloadLength = 8
        case 0: expectedPayloadLength = 2
        case 80: expectedPayloadLength = 160
        case 48: expectedPayloadLength = 84
        case 90: expectedPayloadLength = 44
        default: expectedPayloadLength = (variant == .legacyA) ? 94 : 158
        }

        guard Int(frame[2]) == expectedPayloadLength else { return [] }

        let d = ByteReader(Array(frame[3..<(frameLength - 2)]))
        completeRequest(now: now)

        if command == 0 {
            let discovered = d.le16(0)
            guard (1...247).contains(discovered) else {
                variant = .legacyA
                step = 0
                return []
            }
            slaveAddress = discovered
            probeAttempts = 0
            step = 0
            return []
        }

        if command == 63 {
            variant = (d.le32(0) == Self.magicSBDM) ? .yybmsB : .legacyA
            probeAttempts = 2
            step = 0
            return []
        }

        if variant == .legacyA {
            return parseLegacyA(command: command, d: d, now: now)
        } else {
            return parseYYBMSB(command: command, d: d, now: now)
        }
    }

    private func parseLegacyA(command: Int, d: ByteReader, now: TimeInterval) -> [YYBMSReading] {
        if command == 1 {
            let count = d.u8(12)
            let sensors = d.u8(13)
            let voltage = Double(UInt32(d.be16(22)) | (UInt32(d.be16(24)) << 16)) / 1000.0
            guard (1...25).contains(count), sensors <= 4, (1.0...200.0).contains(voltage) else {
                lastError = "彦阳旧 A 布局不兼容"
                return []
            }
            let rawCells = (0..<min(count, 18)).map { d.be16(44 + $0 * 2) }
            let sum = Double(rawCells.reduce(0, +)) / 1000.0
            let tolerance = max(1.0, voltage * 0.1)
            let extra = count - rawCells.count
            guard rawCells.allSatisfy({ (500...6000).contains($0) }),
                  voltage >= sum + Double(extra) * 0.5 - tolerance,
                  voltage <= sum + Double(extra) * 6.0 + tolerance else {
                return []
            }

            let previousCells = (now - auxiliaryReceivedAt <= 5.0) ? (currentReading?.cells ?? []) : []
            cellCount = count
            let cells: [Double?] = (0..<count).map { index in
                if index < rawCells.count { return Double(rawCells[index]) / 1000.0 }
                if index < previousCells.count { return previousCells[index] }
                return nil
            }
            let serial = (0..<6).map { String(format: "%04X", d.be16($0 * 2)) }.joined()
            thermalEnabled = !Self.thermalSkipPrefixes.contains(String(serial.prefix(4)))
            var temps: [Double?] = []
            if thermalEnabled {
                temps = [81, 80, 83, 82].prefix(sensors).map { pos in
                    let raw = d.u8(pos)
                    return (1...127).contains(raw) ? Double(raw - 40) : nil
                }
            }
            let reading = YYBMSReading(
                variant: .legacyA,
                address: slaveAddress,
                voltage: voltage,
                current: nil,
                power: nil,
                soc: nil,
                cells: cells,
                temperatures: temps,
                details: [
                    "协议": "YYBMS 旧 A（仅已验证字段）",
                    "原始电流（方向未确认）": String(format: "%.2f A", Double(d.bi16(26)) / 100.0),
                    "原始 SOC": String(d.be16(38)),
                    "串数": String(count),
                    "地址": String(slaveAddress)
                ]
            )
            currentReading = reading
            mainReceivedAt = now
            step = 1
            return [reading]
        }

        if command == 48, cellCount > 18, var reading = currentReading {
            for index in 18..<cellCount where index < reading.cells.count {
                let raw = d.be16(40 + (index - 18) * 2)
                reading.cells[index] = (500...6000).contains(raw) ? Double(raw) / 1000.0 : nil
            }
            currentReading = reading
            auxiliaryReceivedAt = now
            step = 2
            if now - mainReceivedAt <= 5.0 {
                return [reading]
            }
        } else {
            step = 0
        }
        return []
    }

    private func parseYYBMSB(command: Int, d: ByteReader, now: TimeInterval) -> [YYBMSReading] {
        if command == 1 {
            guard d.le32(124) == Self.magicSBDM else {
                halted = true
                lastError = "彦阳基础块魔数不符，停止解析"
                return []
            }
            let count = d.u8(148)
            let battSensors = d.u8(103)
            let mosSensors = d.u8(104)
            let balanceSensors = d.u8(105)
            guard (1...25).contains(count), battSensors <= 8, mosSensors <= 1, balanceSensors <= 1 else {
                return []
            }
            let voltage = Double(d.li32(150)) / 1000.0
            guard voltage > 0 && voltage <= 200.0 else { return [] }

            variant = .yybmsB
            cellCount = count
            sensorCounts = (battSensors, mosSensors, balanceSensors)

            let rawCurrent = Double(d.li32(154)) / 100.0
            let previous = currentReading
            let resolvedOp = (previous != nil && now - auxiliaryReceivedAt <= 5.0) ? previous?.operatingState : nil
            let signedCurrent = resolveSignedCurrent(rawCurrent: rawCurrent, operatingState: resolvedOp)
            let power = Int((voltage * signedCurrent).rounded())

            var reading = YYBMSReading(
                variant: .yybmsB,
                address: slaveAddress,
                voltage: voltage,
                current: signedCurrent,
                power: power
            )
            if let previous, now - auxiliaryReceivedAt <= 5.0 {
                reading.cells = previous.cells
                reading.soc = previous.soc
                reading.soh = previous.soh
                reading.capacityAh = previous.capacityAh
                reading.remainingAh = previous.remainingAh
                reading.temperatures = previous.temperatures
                reading.mosTemperature = previous.mosTemperature
                reading.protectionBits = previous.protectionBits
                reading.warningBits = previous.warningBits
                reading.operatingState = previous.operatingState
            }

            let serial = d.bytes[2..<10].map { String(format: "%02X", $0) }.joined()
            thermalEnabled = !Self.thermalSkipPrefixes.contains(String(serial.prefix(4)))
            reading.details = [
                "协议": "YYBMS B",
                "型号": d.asciiText(12, 26),
                "产品": d.asciiText(38, 36),
                "原始电流": String(format: "%+.2f A", rawCurrent),
                "电流极性": currentPolarity.title,
                "串数": String(count),
                "地址": String(slaveAddress)
            ]

            currentReading = reading
            mainReceivedAt = now
            step = 1
            return [reading]
        }

        guard command == 80, cellCount > 0, now - mainReceivedAt <= 5.0, var reading = currentReading else {
            step = 0
            return []
        }

        let stateBits = Int((d.le32(144) >> 26) & 3)
        let opState: YYBMSOperatingState = (stateBits == 1) ? .charging : (stateBits == 2 ? .discharging : .idle)
        reading.operatingState = opState

        if let rawCurrentStr = reading.details["原始电流"],
           let parsedRaw = Double(rawCurrentStr.replacingOccurrences(of: " A", with: "")) {
            let signedCurrent = resolveSignedCurrent(rawCurrent: parsedRaw, operatingState: opState)
            reading.current = signedCurrent
            reading.power = Int((reading.voltage * signedCurrent).rounded())
        } else if let cur = reading.current {
            let signedCurrent = resolveSignedCurrent(rawCurrent: cur, operatingState: opState)
            reading.current = signedCurrent
            reading.power = Int((reading.voltage * signedCurrent).rounded())
        }

        let rawSOC = d.u8(80)
        let rawSOH = d.u8(81)
        reading.soc = rawSOC <= 100 ? rawSOC : nil
        reading.soh = rawSOH <= 100 ? rawSOH : nil
        reading.capacityAh = Double(d.le16(76)) / 10.0
        reading.remainingAh = Double(d.le16(78)) / 10.0

        reading.cells = (0..<cellCount).map { i in
            let raw = d.le16(2 + i * 2)
            return ![0, 20, 35, 36].contains(raw) && raw <= 5000 ? Double(raw) / 1000.0 : nil
        }

        reading.temperatures = []
        reading.mosTemperature = nil
        func parseThermal(_ pos: Int) -> Double? {
            let raw = d.u8(pos)
            return (raw != 0 && raw != 166) ? Double(raw - 40) : nil
        }
        if thermalEnabled {
            if sensorCounts.mos > 0 {
                reading.mosTemperature = parseThermal(64)
            }
            if sensorCounts.balance > 0 {
                reading.temperatures.append(parseThermal(65))
            }
            reading.temperatures.append(contentsOf: (0..<sensorCounts.battery).map { parseThermal(66 + $0) })
        }

        let faults = UInt64(d.le32(152))
        let protectionMask: UInt64 = 0x3FFF | (3 << 17) | (0x7F << 25)
        let warningMask: UInt64 = (1 << 14) | (0x3F << 19)
        reading.protectionBits = faults & protectionMask
        reading.warningBits = faults & warningMask

        reading.details["循环次数"] = String(d.u8(95))
        reading.details["均衡位"] = String(format: "%08X", d.le32(118))

        currentReading = reading
        auxiliaryReceivedAt = now
        step = 0
        return [reading]
    }

    /// 根据用户极性配置与保护板状态位解析真实带符号电流（正=电机输出，负=动能回收/充电）：
    /// - `.auto`：严格保留原始负号（避免短暂动能回收时 `opState` 仍停留在 `.discharging` 被 `abs()` 误洗成正数！），
    ///   仅当原始值为正且 `opState == .charging` 时取负；
    /// - `.normal`：完全采用保护板 `li32(154)` 原始符号；
    /// - `.inverted`：对保护板原始符号整体取反（适配反接或负放电固件）。
    private func resolveSignedCurrent(rawCurrent: Double, operatingState: YYBMSOperatingState?) -> Double {
        switch currentPolarity {
        case .auto:
            if rawCurrent < -0.05 {
                return rawCurrent
            }
            if operatingState == .charging {
                return -abs(rawCurrent)
            }
            return rawCurrent
        case .normal:
            return rawCurrent
        case .inverted:
            return -rawCurrent
        }
    }
}
