import Foundation

/// 九号车辆蓝牙 NUS（Nordic UART Service）标准 UUID 与板卡地址常量
public enum NinebotVehicleBLEConstants {
    public static let nusServiceUUID = "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let nusWriteCharUUID = "6E400002-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let nusNotifyCharUUID = "6E400003-B5A3-F393-E0A9-E50E24DCCA9E"

    public static let bleBoard: UInt8 = 0x04
    public static let disBoard: UInt8 = 0x01
    public static let tftBoard: UInt8 = 0x23
    public static let speedRegister: UInt8 = 0x26        // DIS 0x01:0x26 -> u16 LE * 0.1 km/h
    public static let nosRegister: UInt8 = 0x5E          // DIS 0x01:0x5E -> 2B rNos (low=nos_value 0..100, high=nos_open 0/1)
    public static let tripDistanceRegister: UInt8 = 0xB9 // DIS 0x01:0xB9 -> u16 LE * 0.01 km
    public static let tirePressureRegister: UInt8 = 0x8A // BLE 0x04:0x8A -> 10B rTirePressureRealTimeInfo
}

/// 九号原厂氮气实时状态（来自 DIS `0x01:0x5E`，2 字节：低字节为剩余百分比 0..100，高字节为氮气开关状态 0/1）
public struct FactoryNosReading: Equatable, Sendable {
    public var percent: Int
    public var isOpen: Bool

    public init(percent: Int, isOpen: Bool) {
        self.percent = percent
        self.isOpen = isOpen
    }
}

/// 九号原厂胎压与胎温实时读数（来自 BLE 板 `0x04` 寄存器 `0x8A`，10 字节；0 表示未安装传感器）
public struct TirePressureReading: Equatable, Codable, Sendable {
    public static let payloadLength: Int = 10

    public var frontPressureBar: Double?
    public var frontTemperatureC: Double?
    public var rearPressureBar: Double?
    public var rearTemperatureC: Double?

    public init(
        frontPressureBar: Double? = nil,
        frontTemperatureC: Double? = nil,
        rearPressureBar: Double? = nil,
        rearTemperatureC: Double? = nil
    ) {
        self.frontPressureBar = frontPressureBar
        self.frontTemperatureC = frontTemperatureC
        self.rearPressureBar = rearPressureBar
        self.rearTemperatureC = rearTemperatureC
    }

    public var hasSamples: Bool {
        frontPressureBar != nil || frontTemperatureC != nil
            || rearPressureBar != nil || rearTemperatureC != nil
    }

    public var hasPressureOrTempAlert: Bool {
        let pressures = [frontPressureBar, rearPressureBar].compactMap { $0 }
        let temps = [frontTemperatureC, rearTemperatureC].compactMap { $0 }
        if pressures.contains(where: { $0 < 1.8 || $0 > 3.2 }) { return true }
        if temps.contains(where: { $0 >= 65.0 }) { return true }
        return false
    }

    public static func decode(_ data: Data) -> TirePressureReading? {
        guard data.count >= payloadLength else { return nil }
        let b = Array(data.prefix(6))
        func sample(_ idx: Int) -> Double? {
            b[idx] == 0 ? nil : Double(b[idx])
        }
        return TirePressureReading(
            frontPressureBar: sample(3).map { $0 / 50.0 },
            frontTemperatureC: sample(5).map { $0 - 40.0 },
            rearPressureBar: sample(2).map { $0 / 50.0 },
            rearTemperatureC: sample(4).map { $0 - 40.0 }
        )
    }
}

/// 九号彩屏仪表 `0x23:0x71` 开屏模式（`0x01` 标准投屏层，部分固件备用 `0x02` 兼容导航容器）
public enum NinebotTFTProjectionMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case simpleNavi = "simple_navi"
    case mapNavi = "map_navi"

    public var id: String { rawValue }

    public var payloadByte: UInt8 {
        switch self {
        case .simpleNavi: return 0x01
        case .mapNavi: return 0x02
        }
    }

    public var title: String {
        switch self {
        case .simpleNavi: return "标准开屏 (0x01 · 推荐)"
        case .mapNavi: return "兼容导航容器 (0x02 · 备用)"
        }
    }

    public var shortName: String {
        switch self {
        case .simpleNavi: return "标准 0x01"
        case .mapNavi: return "兼容 0x02"
        }
    }
}

/// 闭合白名单 TFT 投屏控制指令（`dst = 0x23, cmd = 0x71`），编译期确保无法构造任何写参/控车命令
public enum NinebotTFTProjectionCommand: Equatable, Sendable {
    /// `idx = 0x00, data = [0x01 | 0x02]` -> 唤起仪表投屏画面
    case start(NinebotTFTProjectionMode)
    /// `idx = 0x00, data = [0x00]` -> 优雅退出仪表投屏画面
    case stop
    /// `idx = 0x30, data = [0x01]` -> 回复仪表主动发来的探活询问
    case keepaliveReply
    /// `idx = 0xFF, data = []` -> 回复仪表主动退屏的空载荷 ACK
    case exitAck

    public var indexByte: UInt8 {
        switch self {
        case .start, .stop: return 0x00
        case .keepaliveReply: return 0x30
        case .exitAck: return 0xFF
        }
    }

    public var payloadBytes: [UInt8] {
        switch self {
        case .start(let mode): return [mode.payloadByte]
        case .stop: return [0x00]
        case .keepaliveReply: return [0x01]
        case .exitAck: return []
        }
    }

    public var expectsAck: Bool {
        switch self {
        case .start, .stop: return true
        case .keepaliveReply, .exitAck: return false
        }
    }

    public var logDescription: String {
        switch self {
        case .start(let mode):
            return String(format: "开屏(%@, idx=0x00 data=%02X)", mode.shortName, mode.payloadByte)
        case .stop:
            return "优雅退屏(idx=0x00 data=00)"
        case .keepaliveReply:
            return "探活应答(idx=0x30 data=01)"
        case .exitAck:
            return "退屏确认ACK(idx=0xFF)"
        }
    }
}

/// 仪表 BLE 开屏状态机
public enum NinebotTFTProjectionState: Equatable, Sendable {
    case idle
    case starting(mode: NinebotTFTProjectionMode, attempt: Int, maxAttempts: Int)
    case active(mode: NinebotTFTProjectionMode, keepaliveReplies: Int)
    case stopping
    case dashboardExited
    case fallback(message: String)

    public var statusText: String {
        switch self {
        case .idle: return "待命"
        case .starting(_, let attempt, let max): return "正在唤醒仪表（第 \(attempt)/\(max) 次）…"
        case .active(_, let replies): return replies > 0 ? "仪表已开屏（保活 \(replies) 次）" : "仪表已开屏"
        case .stopping: return "正在退出投屏…"
        case .dashboardExited: return "仪表端已退出投屏"
        case .fallback(let msg): return msg
        }
    }
}

/// 用户提供的离线蓝牙凭证（仅本地 Keychain 加密保存，绝不硬编码或上传）
public struct NinebotBLECredentials: Codable, Sendable, Equatable {
    public var sn: String
    public var bleKeyHex: String
    public var preferredPeripheralID: String?
    public var preferredDeviceName: String?

    public init(
        sn: String,
        bleKeyHex: String,
        preferredPeripheralID: String? = nil,
        preferredDeviceName: String? = nil
    ) {
        self.sn = sn.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self.bleKeyHex = bleKeyHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.preferredPeripheralID = preferredPeripheralID
        let trimmed = preferredDeviceName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.preferredDeviceName = (trimmed?.isEmpty == false) ? trimmed : nil
    }

    /// 用于 `0x5B PRE_COMM` 密钥派生的真实蓝牙广播名（默认回退 SN）
    public var effectiveBLEName: String {
        if let preferredDeviceName, !preferredDeviceName.isEmpty {
            return preferredDeviceName
        }
        return sn
    }

    public var bleKeyData: Data? {
        Data(ninebotHexString: bleKeyHex)
    }

    public var isConfigured: Bool {
        let len = bleKeyData?.count ?? 0
        return sn.count >= 4 && (len == 16 || len == 32)
    }

    public var maskedBLEKey: String {
        guard bleKeyHex.count >= 8 else { return "****" }
        return "\(bleKeyHex.prefix(4))****\(bleKeyHex.suffix(4))"
    }
}

public enum NinebotBLECredentialError: LocalizedError, Equatable, Sendable {
    case emptyKey
    case invalidHexKey
    case invalidSN

    public var errorDescription: String? {
        switch self {
        case .emptyKey: return "请输入 32 位（或 64 位）十六进制离线蓝牙密钥"
        case .invalidHexKey: return "离线蓝牙密钥格式无效，需为 32 位或 64 位十六进制字符"
        case .invalidSN: return "车辆 SN / 蓝牙名格式无效（4–32 位字母数字）"
        }
    }
}

public enum NinebotBLECredentialParser {
    public static func validateSN(_ raw: String) throws -> String {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard cleaned.count >= 4, cleaned.count <= 32,
              cleaned.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            throw NinebotBLECredentialError.invalidSN
        }
        return cleaned
    }

    public static func normalizeHexKey(_ raw: String) throws -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { throw NinebotBLECredentialError.emptyKey }
        if s.lowercased().hasPrefix("0x") {
            s = String(s.dropFirst(2))
        }
        let cleaned = s.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: "-", with: "")
            .lowercased()
        guard (cleaned.count == 32 || cleaned.count == 64),
              let decoded = Data(ninebotHexString: cleaned),
              (decoded.count == 16 || decoded.count == 32) else {
            throw NinebotBLECredentialError.invalidHexKey
        }
        return cleaned
    }
}

/// 解密后的九号寄存器应答 / TFT 帧
public struct NinebotRegisterResponse: Sendable, Equatable {
    public let sourceBoard: UInt8
    public let destinationBoard: UInt8
    public let command: UInt8
    public let register: UInt8
    public let payload: Data
    public let counter: UInt32

    public init(
        sourceBoard: UInt8,
        destinationBoard: UInt8,
        command: UInt8,
        register: UInt8,
        payload: Data,
        counter: UInt32
    ) {
        self.sourceBoard = sourceBoard
        self.destinationBoard = destinationBoard
        self.command = command
        self.register = register
        self.payload = payload
        self.counter = counter
    }

    /// 解析 DIS `0x01:0x26` 原车霍尔实时车速（u16 LE * 0.1 km/h）
    public static func decodeSpeedKmh(from payload: Data) -> Double? {
        guard payload.count >= 2 else { return nil }
        let u16 = UInt16(payload[payload.startIndex]) | (UInt16(payload[payload.startIndex + 1]) << 8)
        guard u16 <= 3000 else { return nil }
        return Double(u16) * 0.1
    }

    /// 解析 DIS `0x01:0xB9` 原车单次里程（u16 LE * 0.01 km，过滤 0xFFFF 无效哨兵）
    public static func decodeTripDistanceKm(from payload: Data) -> Double? {
        guard payload.count >= 2 else { return nil }
        let u16 = UInt16(payload[payload.startIndex]) | (UInt16(payload[payload.startIndex + 1]) << 8)
        guard u16 != 0xFFFF else { return nil }
        return Double(u16) * 0.01
    }

    /// 解析 DIS `0x01:0x5E` 九号原厂氮气状态（2B: b0=nos_value 0..100%, b1=nos_open 0/1）
    public static func decodeFactoryNos(from payload: Data) -> FactoryNosReading? {
        guard payload.count >= 2 else { return nil }
        let b0 = payload[payload.startIndex]
        let b1 = payload[payload.startIndex + 1]
        let u16 = UInt16(b0) | (UInt16(b1) << 8)
        guard u16 != 0xFFFF, b0 <= 100, b1 <= 1 else { return nil }
        return FactoryNosReading(percent: Int(b0), isOpen: b1 != 0)
    }
}

/// 九号 V2 只读 + 白名单开屏会话状态机
public final class NinebotV2ReadOnlySession {
    public private(set) var isAuthenticated: Bool = false
    public private(set) var lastAuthDiagnosticSummary: String?

    private let bleName: String
    private let fallbackSN: String
    private let bleKeyData: Data
    private let cipher = NinebotV2SessionCipher()

    private var pendingPreCommIndex: UInt8 = 0
    private var pendingVehicleSN: Data?
    private var pendingAuthParam: Data?
    private var preCommCompleted: Bool = false

    public enum SetPasswordStepResult: Equatable, Sendable {
        case waitingButtonPress
        case confirmed(authWire: Data)
    }

    /// 本地生成 16 字节密码学安全随机密钥（32 位小写 Hex，绝不经过网络）
    public static func generateRandom16ByteKeyHex() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).ninebotHexString
    }

    public init(bleName: String, sn: String, bleKey: Data) throws {
        let cleanedName = bleName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedSN = sn.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !cleanedName.isEmpty, !cleanedSN.isEmpty else {
            throw NinebotV2CryptoError.invalidSNLength(0)
        }
        guard bleKey.count == 16 || bleKey.count == 32 else {
            throw NinebotV2CryptoError.invalidKeyLength(bleKey.count)
        }
        self.bleName = cleanedName
        self.fallbackSN = cleanedSN
        self.bleKeyData = bleKey
    }

    public func reset() {
        isAuthenticated = false
        lastAuthDiagnosticSummary = nil
        pendingPreCommIndex = 0
        pendingVehicleSN = nil
        preCommCompleted = false
        cipher.reset()
    }

    public func makePreCommChallenge(bleBoard: UInt8 = NinebotVehicleBLEConstants.bleBoard) throws -> Data {
        reset()
        cipher.configurePreComm(bleName: bleName)
        return try cipher.encryptPreComm(bleBoard: bleBoard).wire
    }

    public func handlePreCommResponse(_ frame: Data, bleBoard: UInt8 = NinebotVehicleBLEConstants.bleBoard) throws -> Data {
        let (plain, _) = try cipher.decryptFrame(frame)
        let bytes = [UInt8](plain)
        guard bytes.count >= 7,
              bytes[3] == bleBoard,
              bytes[4] == 0x3E,
              bytes[5] == 0x5B else {
            lastAuthDiagnosticSummary = "precomm_invalid len=\(bytes.count)"
            throw NinebotV2CryptoError.invalidFrameHeader
        }
        let payloadLen = Int(bytes[2])
        guard 7 + payloadLen == bytes.count else {
            throw NinebotV2CryptoError.invalidFrameHeader
        }
        let idx = bytes[6]
        let payload = Data(bytes[7..<(7 + payloadLen)])
        lastAuthDiagnosticSummary = String(
            format: "0x5B src=0x%02X idx=%u payload=%dB paired=%@",
            bytes[3], idx, payload.count, idx != 0 ? "yes" : "no"
        )
        guard payload.count > 16, payload.count <= 80 else {
            throw NinebotV2CryptoError.invalidPreCommPayload(payload.count)
        }
        guard idx != 0 else {
            throw NinebotV2CryptoError.vehicleNotPaired
        }

        let authParam = Data(payload.prefix(16))
        let vehicleSN = Data(payload.dropFirst(16))
        pendingPreCommIndex = idx
        pendingVehicleSN = vehicleSN
        pendingAuthParam = authParam
        preCommCompleted = true

        try cipher.activateAuthSession(bleKey: bleKeyData, authParam: authParam)
        return try cipher.encryptAuth(bleBoard: bleBoard, vehicleSN: vehicleSN).wire
    }

    /// 显式按 P 键配对入口（第一步）：解析 `0x5B` 应答，以 `bleName + authParam` 加密构造 `0x5C SET_PWD` 帧
    public func handlePreCommResponseForExplicitPairing(
        _ frame: Data,
        newPassword16: Data,
        bleBoard: UInt8 = NinebotVehicleBLEConstants.bleBoard
    ) throws -> (wire: Data, sn: String) {
        let (plain, _) = try cipher.decryptFrame(frame)
        let bytes = [UInt8](plain)
        guard bytes.count >= 7,
              bytes[3] == bleBoard,
              bytes[4] == 0x3E,
              bytes[5] == 0x5B else {
            throw NinebotV2CryptoError.invalidFrameHeader
        }
        let payloadLen = Int(bytes[2])
        guard 7 + payloadLen == bytes.count else {
            throw NinebotV2CryptoError.invalidFrameHeader
        }
        let idx = bytes[6]
        let payload = Data(bytes[7..<(7 + payloadLen)])
        guard payload.count > 16, payload.count <= 80 else {
            throw NinebotV2CryptoError.invalidPreCommPayload(payload.count)
        }
        let authParam = Data(payload.prefix(16))
        let vehicleSN = Data(payload.dropFirst(16))
        pendingPreCommIndex = idx
        pendingVehicleSN = vehicleSN
        pendingAuthParam = authParam
        preCommCompleted = true

        // 0x5C 阶段使用 bleName 后 16 字节（不足补 0）+ authParam 派生会话密钥
        var namePad16 = Array(NinebotV2SessionCipher.bleNameKeyMaterial(bleName))
        if namePad16.count < 16 {
            namePad16.append(contentsOf: repeatElement(0, count: 16 - namePad16.count))
        }
        try cipher.activateAuthSession(bleKey: Data(namePad16), authParam: authParam)
        let (wire, _) = try cipher.encryptSetPassword(bleBoard: bleBoard, newPassword16: newPassword16)
        let decodedSN = Self.printableASCII(vehicleSN) ?? fallbackSN
        return (wire, decodedSN)
    }

    /// 显式按 P 键配对入口（第二步）：解析 `0x5C` 回包（idx=0 表示车机已就绪等按 P 键；idx=1 表示确认成功并切换新密钥构造 `0x5D`）
    public func handleSetPasswordResponse(
        _ frame: Data,
        newPassword16: Data,
        bleBoard: UInt8 = NinebotVehicleBLEConstants.bleBoard
    ) throws -> SetPasswordStepResult {
        guard preCommCompleted, let vehicleSN = pendingVehicleSN, let authParam = pendingAuthParam else {
            throw NinebotV2CryptoError.invalidFrameHeader
        }
        let (plain, _) = try cipher.decryptFrame(frame)
        let bytes = [UInt8](plain)
        guard bytes.count >= 7,
              bytes[3] == bleBoard,
              bytes[4] == 0x3E,
              bytes[5] == 0x5C else {
            throw NinebotV2CryptoError.invalidFrameHeader
        }
        let setIdx = bytes[6]
        if setIdx == 0 {
            return .waitingButtonPress
        }
        guard setIdx == 1 else {
            throw NinebotV2CryptoError.authRejected(index: setIdx)
        }
        try cipher.updateDerivedKeyPreservingCounters(bleKey: newPassword16, authParam: authParam)
        let (authWire, _) = try cipher.encryptAuth(bleBoard: bleBoard, vehicleSN: vehicleSN)
        return .confirmed(authWire: authWire)
    }

    public func handleAuthResponse(_ frame: Data, bleBoard: UInt8 = NinebotVehicleBLEConstants.bleBoard) throws -> NinebotV2HandshakeInfo {
        guard preCommCompleted, let vehicleSN = pendingVehicleSN else {
            throw NinebotV2CryptoError.invalidFrameHeader
        }
        let (plain, serial) = try cipher.decryptFrame(frame)
        let bytes = [UInt8](plain)
        guard bytes.count >= 7,
              bytes[3] == bleBoard,
              bytes[4] == 0x3E,
              bytes[5] == 0x5D else {
            throw NinebotV2CryptoError.invalidFrameHeader
        }
        let authIdx = bytes[6]
        let summary = String(format: "0x5D src=0x%02X idx=%u serial=%u", bytes[3], authIdx, serial)
        lastAuthDiagnosticSummary = summary
        guard authIdx == 1 else {
            throw NinebotV2CryptoError.authRejected(index: authIdx)
        }
        isAuthenticated = true
        let decodedSN = Self.printableASCII(vehicleSN) ?? fallbackSN
        return NinebotV2HandshakeInfo(
            sn: decodedSN,
            preCommIndex: pendingPreCommIndex,
            authIndex: authIdx,
            diagnosticSummary: summary
        )
    }

    public func makeReadRegisterFrame(board: UInt8, register: UInt8, readLength: UInt8) throws -> (wire: Data, counter: UInt32) {
        guard isAuthenticated else { throw NinebotV2CryptoError.notAuthenticated }
        return try cipher.encryptRead(board: board, register: register, readLength: readLength)
    }

    public func makeTFTProjectionFrame(
        tftBoard: UInt8 = NinebotVehicleBLEConstants.tftBoard,
        command: NinebotTFTProjectionCommand
    ) throws -> (wire: Data, counter: UInt32) {
        guard isAuthenticated else { throw NinebotV2CryptoError.notAuthenticated }
        return try cipher.encryptTFTProjectionCommand(tftBoard: tftBoard, command: command)
    }

    public func parseEncryptedResponse(_ frame: Data) throws -> NinebotRegisterResponse {
        guard isAuthenticated else { throw NinebotV2CryptoError.notAuthenticated }
        let (plain, ctr) = try cipher.decryptFrame(frame)
        let bytes = [UInt8](plain)
        guard bytes.count >= 7 else {
            throw NinebotV2CryptoError.frameTooShort(bytes.count)
        }
        let payloadLen = Int(bytes[2])
        guard 7 + payloadLen <= bytes.count else {
            throw NinebotV2CryptoError.frameTooShort(bytes.count)
        }
        return NinebotRegisterResponse(
            sourceBoard: bytes[3],
            destinationBoard: bytes[4],
            command: bytes[5],
            register: bytes[6],
            payload: Data(bytes[7..<(7 + payloadLen)]),
            counter: ctr
        )
    }

    private static func printableASCII(_ data: Data) -> String? {
        guard !data.isEmpty, data.count <= 64 else { return nil }
        for b in data {
            guard b >= 0x20 && b <= 0x7E else { return nil }
        }
        return String(data: data, encoding: .ascii)
    }
}

/// BLE NUS 通知流拆包/粘包重组器（`5A A5 LEN ...`，单帧长 `LEN + 13`）
public final class NinebotFrameAccumulator {
    private var buffer = Data()
    private let maxBufferBytes: Int

    public init(maxBufferBytes: Int = 2048) {
        self.maxBufferBytes = maxBufferBytes
    }

    public func reset() {
        buffer.removeAll(keepingCapacity: true)
    }

    public func feed(_ chunk: Data) -> [Data] {
        guard !chunk.isEmpty else { return [] }
        buffer.append(chunk)
        if buffer.count > maxBufferBytes {
            buffer.removeFirst(buffer.count - maxBufferBytes)
        }
        var frames: [Data] = []
        while let f = extractNextFrame() {
            frames.append(f)
        }
        return frames
    }

    private func extractNextFrame() -> Data? {
        while buffer.count >= 3 {
            guard let syncIndex = findSyncHeader(in: buffer) else {
                if buffer.last == 0x5A {
                    buffer = Data([0x5A])
                } else {
                    buffer.removeAll(keepingCapacity: true)
                }
                return nil
            }
            if syncIndex > 0 {
                buffer.removeFirst(syncIndex)
            }
            guard buffer.count >= 3 else { return nil }
            let lenByte = Int(buffer[buffer.startIndex + 2])
            guard lenByte <= NinebotV2SessionCipher.maxPayloadLength else {
                buffer.removeFirst(1)
                continue
            }
            let totalLength = lenByte + 13
            guard buffer.count >= totalLength else {
                return nil
            }
            let frame = Data(buffer.prefix(totalLength))
            buffer.removeFirst(totalLength)
            return frame
        }
        return nil
    }

    private func findSyncHeader(in data: Data) -> Int? {
        let bytes = [UInt8](data)
        guard bytes.count >= 2 else { return nil }
        for i in 0..<(bytes.count - 1) {
            if bytes[i] == 0x5A && bytes[i + 1] == 0xA5 {
                return i
            }
        }
        return nil
    }
}

// MARK: - Hex Helpers

public extension Data {
    init?(ninebotHexString hex: String) {
        let chars = Array(hex)
        guard chars.count % 2 == 0 else { return nil }
        var out = Data(capacity: chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let hi = ninebotHexNibble(chars[i]), let lo = ninebotHexNibble(chars[i + 1]) else {
                return nil
            }
            out.append((hi << 4) | lo)
            i += 2
        }
        self = out
    }

    var ninebotHexString: String {
        map { String(format: "%02x", $0) }.joined()
    }
}

private func ninebotHexNibble(_ c: Character) -> UInt8? {
    switch c {
    case "0"..."9": return UInt8(c.asciiValue! - Character("0").asciiValue!)
    case "a"..."f": return UInt8(c.asciiValue! - Character("a").asciiValue! + 10)
    case "A"..."F": return UInt8(c.asciiValue! - Character("A").asciiValue! + 10)
    default: return nil
    }
}
