import CommonCrypto
import CryptoKit
import Foundation

// MARK: - Errors

public enum NinebotV2CryptoError: LocalizedError, Equatable, Sendable {
    case invalidKeyLength(Int)
    case invalidAuthParamLength(Int)
    case invalidBlockLength(Int)
    case cryptoOperationFailed(Int32)
    case invalidFrameHeader
    case checksumMismatch
    case invalidPreCommPayload(Int)
    case vehicleNotPaired
    case authRejected(index: UInt8)
    case invalidSNLength(Int)
    case counterZeroDowngrade
    case staleSerial
    case serialExhausted
    case macVerificationFailed
    case frameTooShort(Int)
    case payloadTooLarge(Int)
    case forbiddenTargetBoard(UInt8)
    case notAuthenticated

    public var errorDescription: String? {
        switch self {
        case .invalidKeyLength(let n): return "离线蓝牙密钥长度无效（实际 \(n) 字节，需 16 或 32 字节）"
        case .invalidAuthParamLength(let n): return "车辆认证随机数长度无效（实际 \(n) 字节）"
        case .invalidBlockLength(let n): return "AES 块长度无效（实际 \(n) 字节）"
        case .cryptoOperationFailed(let code): return "AES-ECB 执行失败 (\(code))"
        case .invalidFrameHeader: return "无效的九号 V2 帧头或指令码"
        case .checksumMismatch: return "0x5B 预通信校验和不匹配"
        case .invalidPreCommPayload(let n): return "0x5B 预通信负载长度无效（实际 \(n) 字节）"
        case .vehicleNotPaired: return "车辆尚未完成蓝牙配对（0x5B index=0）"
        case .authRejected(let idx): return "车辆拒绝了 0x5D 认证（index=\(idx)，请核对 32 位离线密钥）"
        case .invalidSNLength(let n): return "车辆 SN 长度无效（实际 \(n) 字节）"
        case .counterZeroDowngrade: return "检测到 serial=0 降级异常帧，已拒绝"
        case .staleSerial: return "检测到过期或重放会话序号，已拒绝"
        case .serialExhausted: return "会话序号已达上限，需重新连接"
        case .macVerificationFailed: return "密文会话帧 MAC 校验失败"
        case .frameTooShort(let n): return "帧长度过短（\(n) 字节）"
        case .payloadTooLarge(let n): return "帧负载超长（\(n) 字节）"
        case .forbiddenTargetBoard(let board):
            return String(format: "安全拦截：禁止向非 TFT 板地址 0x%02X 发送投屏指令", board)
        case .notAuthenticated: return "车辆蓝牙会话尚未通过认证"
        }
    }
}

// MARK: - Native CommonCrypto AES-128-ECB

private enum NinebotAES128ECB {
    static func encryptBlock(_ block: [UInt8], key: [UInt8]) throws -> [UInt8] {
        guard key.count == kCCKeySizeAES128 else {
            throw NinebotV2CryptoError.invalidKeyLength(key.count)
        }
        guard block.count == kCCBlockSizeAES128 else {
            throw NinebotV2CryptoError.invalidBlockLength(block.count)
        }
        var out = [UInt8](repeating: 0, count: kCCBlockSizeAES128)
        var outLen = 0
        let status = CCCrypt(
            CCOperation(kCCEncrypt),
            CCAlgorithm(kCCAlgorithmAES),
            CCOptions(kCCOptionECBMode),
            key,
            kCCKeySizeAES128,
            nil,
            block,
            kCCBlockSizeAES128,
            &out,
            kCCBlockSizeAES128,
            &outLen
        )
        guard status == kCCSuccess, outLen == kCCBlockSizeAES128 else {
            throw NinebotV2CryptoError.cryptoOperationFailed(status)
        }
        return out
    }
}

private func constantTimeEqual(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    guard a.count == b.count else { return false }
    var diff: UInt8 = 0
    for i in 0..<a.count {
        diff |= a[i] ^ b[i]
    }
    return diff == 0
}

// MARK: - V2 Handshake Info

public struct NinebotV2HandshakeInfo: Sendable, Equatable {
    public let sn: String
    public let preCommIndex: UInt8
    public let authIndex: UInt8
    public let diagnosticSummary: String

    public init(
        sn: String,
        preCommIndex: UInt8,
        authIndex: UInt8,
        diagnosticSummary: String = ""
    ) {
        self.sn = sn
        self.preCommIndex = preCommIndex
        self.authIndex = authIndex
        self.diagnosticSummary = diagnosticSummary
    }
}

// MARK: - V2 Session Cipher (0x5B PRE_COMM -> 0x5D AUTH -> 5A A5 Encrypted Session)

/// 九号 V2 蓝牙只读加密会话引擎（绝不实现、绝不发送 `0x5C SET_PWD` 或任何改车/控车指令）：
/// - `serial == 0`（仅 `0x5B PRE_COMM`）：固定 seed 掩码 XOR + 16-bit 按位取反校验和；
/// - `serial > 0`（`0x5D AUTH`、只读 `cmd=0x01` 与白名单 `0x23:0x71`）：AES-128-CTR + 4 字节 CBC-MAC + 滚动序号。
public final class NinebotV2SessionCipher {
    public static let maxPayloadLength = 242

    static let seedConstant: [UInt8] = [
        0x97, 0xCF, 0xB8, 0x02, 0x84, 0x41, 0x43, 0xDE,
        0x56, 0x00, 0x2B, 0x3B, 0x34, 0x78, 0x0A, 0x5D
    ]

    public private(set) var aesKey: Data
    private var aesKeyBytes: [UInt8]
    private var authPrefix8: [UInt8] = [UInt8](repeating: 0, count: 8)
    public private(set) var txCounter: UInt32 = 0
    public private(set) var rxCounter: UInt32 = 0

    public init() {
        let initial = Self.deriveKey(first: nil, second: nil)
        self.aesKeyBytes = initial
        self.aesKey = Data(initial)
    }

    public static func bleNameKeyMaterial(_ bleName: String) -> Data {
        Data(bleName.utf8.suffix(16))
    }

    public static func deriveKey(first: Data?, second: Data?) -> [UInt8] {
        func pad16(_ value: Data?) -> [UInt8] {
            guard let value else { return seedConstant }
            var out = Array(value.prefix(16))
            if out.count < 16 {
                out.append(contentsOf: repeatElement(0, count: 16 - out.count))
            }
            return out
        }
        var material = [UInt8]()
        material.reserveCapacity(32)
        material.append(contentsOf: pad16(first))
        material.append(contentsOf: pad16(second))
        let digest = Insecure.SHA1.hash(data: material)
        return Array(digest.prefix(16))
    }

    static func preCommChecksum(_ body: [UInt8]) -> UInt16 {
        var total: UInt16 = 0
        for b in body {
            total &+= UInt16(b)
        }
        return ~total
    }

    public func reset() {
        txCounter = 0
        rxCounter = 0
        authPrefix8 = [UInt8](repeating: 0, count: 8)
        setDerivedKey(first: nil, second: nil)
    }

    public func configurePreComm(bleName: String) {
        reset()
        setDerivedKey(first: Self.bleNameKeyMaterial(bleName), second: nil)
    }

    public func activateAuthSession(bleKey: Data, authParam: Data) throws {
        guard bleKey.count == 16 || bleKey.count == 32 else {
            throw NinebotV2CryptoError.invalidKeyLength(bleKey.count)
        }
        guard authParam.count == 16 else {
            throw NinebotV2CryptoError.invalidAuthParamLength(authParam.count)
        }
        authPrefix8 = Array(authParam.prefix(8))
        txCounter = 1
        rxCounter = 1
        setDerivedKey(first: bleKey, second: authParam)
    }

    /// 在 `0x5C SET_PWD` 确认后切换为新密钥继续发送 `0x5D AUTH`，保持单调递增会话序号不重置
    public func updateDerivedKeyPreservingCounters(bleKey: Data, authParam: Data) throws {
        guard bleKey.count == 16 || bleKey.count == 32 else {
            throw NinebotV2CryptoError.invalidKeyLength(bleKey.count)
        }
        guard authParam.count == 16 else {
            throw NinebotV2CryptoError.invalidAuthParamLength(authParam.count)
        }
        authPrefix8 = Array(authParam.prefix(8))
        setDerivedKey(first: bleKey, second: authParam)
    }

    /// 显式按 P 键配对帧（`0x5C SET_PWD`）：仅允许在用户二次确认“覆盖车端原密码”后调用，绝不用于常规连接或自动重连
    public func encryptSetPassword(bleBoard: UInt8 = 0x04, newPassword16: Data) throws -> (wire: Data, counter: UInt32) {
        guard newPassword16.count == 16 else {
            throw NinebotV2CryptoError.invalidKeyLength(newPassword16.count)
        }
        var plain = Data(capacity: 23)
        plain.append(contentsOf: [0x5A, 0xA5, 16, 0x3E, bleBoard, 0x5C, 0x00])
        plain.append(newPassword16)
        return try encryptFrameInternal(plain)
    }

    private func setDerivedKey(first: Data?, second: Data?) {
        let derived = Self.deriveKey(first: first, second: second)
        aesKeyBytes = derived
        aesKey = Data(derived)
    }

    // MARK: - Outbound Strictly Read-Only & Whitelisted Builders

    public func encryptPreComm(bleBoard: UInt8 = 0x04) throws -> (wire: Data, counter: UInt32) {
        let plain = Data([0x5A, 0xA5, 0x00, 0x3E, bleBoard, 0x5B, 0x00])
        return try encryptFrameInternal(plain)
    }

    public func encryptAuth(bleBoard: UInt8 = 0x04, vehicleSN: Data) throws -> (wire: Data, counter: UInt32) {
        guard !vehicleSN.isEmpty, vehicleSN.count <= 64 else {
            throw NinebotV2CryptoError.invalidSNLength(vehicleSN.count)
        }
        var plain = Data(capacity: 7 + vehicleSN.count)
        plain.append(contentsOf: [0x5A, 0xA5, UInt8(vehicleSN.count), 0x3E, bleBoard, 0x5D, 0x00])
        plain.append(vehicleSN)
        return try encryptFrameInternal(plain)
    }

    public func encryptRead(board: UInt8, register: UInt8, readLength: UInt8) throws -> (wire: Data, counter: UInt32) {
        let plain = Data([0x5A, 0xA5, 0x01, 0x3E, board, 0x01, register, readLength])
        return try encryptFrameInternal(plain)
    }

    /// 闭合白名单 TFT 投屏开屏/保活/退屏指令（仅允许目标 TFT 板 `0x23` + `cmd=0x71`）
    public func encryptTFTProjectionCommand(
        tftBoard: UInt8 = 0x23,
        command: NinebotTFTProjectionCommand
    ) throws -> (wire: Data, counter: UInt32) {
        guard tftBoard != 0x01,
              tftBoard != 0x04,
              tftBoard != 0x09,
              tftBoard != 0x16,
              tftBoard != 0x3E else {
            throw NinebotV2CryptoError.forbiddenTargetBoard(tftBoard)
        }
        let payload = command.payloadBytes
        var plain = Data(capacity: 7 + payload.count)
        plain.append(contentsOf: [0x5A, 0xA5, UInt8(payload.count), 0x3E, tftBoard, 0x71, command.indexByte])
        plain.append(contentsOf: payload)
        return try encryptFrameInternal(plain)
    }

    // MARK: - Inbound Decryption

    public func decryptFrame(_ frame: Data) throws -> (plain: Data, counter: UInt32) {
        let bytes = [UInt8](frame)
        guard bytes.count >= 13 else {
            throw NinebotV2CryptoError.frameTooShort(bytes.count)
        }
        guard bytes[0] == 0x5A, bytes[1] == 0xA5 else {
            throw NinebotV2CryptoError.invalidFrameHeader
        }
        let payloadLen = Int(bytes[2])
        guard payloadLen <= Self.maxPayloadLength else {
            throw NinebotV2CryptoError.payloadTooLarge(payloadLen)
        }
        guard bytes.count == payloadLen + 13 else {
            throw NinebotV2CryptoError.invalidFrameHeader
        }

        let tailOffset = bytes.count - 6
        let header = Array(bytes[0..<3])
        let encBody = Array(bytes[3..<tailOffset])
        let lowSerial = (UInt32(bytes[tailOffset + 4]) << 8) | UInt32(bytes[tailOffset + 5])

        var highSerial = rxCounter & 0xFFFF_0000
        if (lowSerial & 0x8000) == 0 && (rxCounter & 0x8000) != 0 {
            guard highSerial < 0xFFFF_0000 else {
                throw NinebotV2CryptoError.serialExhausted
            }
            highSerial &+= 0x1_0000
        }
        let serial = highSerial | lowSerial

        if serial == 0 {
            guard rxCounter == 0 && txCounter == 0 else {
                throw NinebotV2CryptoError.counterZeroDowngrade
            }
            let mask = try NinebotAES128ECB.encryptBlock(Self.seedConstant, key: aesKeyBytes)
            var body = [UInt8](repeating: 0, count: encBody.count)
            for i in 0..<encBody.count {
                body[i] = encBody[i] ^ mask[i % 16]
            }
            let rxSum = UInt16(bytes[tailOffset + 2]) | (UInt16(bytes[tailOffset + 3]) << 8)
            guard Self.preCommChecksum(body) == rxSum else {
                throw NinebotV2CryptoError.checksumMismatch
            }
            return (Data(header + body), 0)
        }

        guard serial > rxCounter else {
            throw NinebotV2CryptoError.staleSerial
        }

        let nonce12 = makeNonce12(serial: serial)
        let decBody = try ctrXOR(encBody, nonce12: nonce12)
        let expectedTag = try cbcMACTag(header: header, body: decBody, nonce12: nonce12)
        let receivedTag = Array(bytes[tailOffset..<(tailOffset + 4)])
        guard constantTimeEqual(receivedTag, expectedTag) else {
            throw NinebotV2CryptoError.macVerificationFailed
        }

        rxCounter = serial
        return (Data(header + decBody), serial)
    }

    // MARK: - Internal Encryption & Offline Mock Helpers

    func encryptFrameInternal(_ plain: Data, forcedCounter: UInt32? = nil) throws -> (wire: Data, counter: UInt32) {
        let pt = [UInt8](plain)
        guard pt.count >= 7 else {
            throw NinebotV2CryptoError.frameTooShort(pt.count)
        }
        guard pt[0] == 0x5A, pt[1] == 0xA5 else {
            throw NinebotV2CryptoError.invalidFrameHeader
        }
        let payloadLen = Int(pt[2])
        guard payloadLen <= Self.maxPayloadLength else {
            throw NinebotV2CryptoError.payloadTooLarge(payloadLen)
        }
        guard pt.count == payloadLen + 7 else {
            throw NinebotV2CryptoError.invalidFrameHeader
        }

        let header = Array(pt[0..<3])
        let body = Array(pt[3..<pt.count])

        let serial: UInt32
        if let forcedCounter {
            serial = forcedCounter
        } else {
            let previous = max(txCounter, rxCounter)
            if previous == 0 {
                serial = 0
            } else {
                guard previous < UInt32.max else {
                    throw NinebotV2CryptoError.serialExhausted
                }
                serial = previous + 1
            }
        }

        if serial == 0 {
            let mask = try NinebotAES128ECB.encryptBlock(Self.seedConstant, key: aesKeyBytes)
            var encBody = [UInt8](repeating: 0, count: body.count)
            for i in 0..<body.count {
                encBody[i] = body[i] ^ mask[i % 16]
            }
            let sum = Self.preCommChecksum(body)
            var wire = Data(capacity: pt.count + 6)
            wire.append(contentsOf: header)
            wire.append(contentsOf: encBody)
            wire.append(contentsOf: [0x00, 0x00, UInt8(sum & 0xFF), UInt8((sum >> 8) & 0xFF), 0x00, 0x00])
            return (wire, 0)
        }

        let nonce12 = makeNonce12(serial: serial)
        let encBody = try ctrXOR(body, nonce12: nonce12)
        let tag = try cbcMACTag(header: header, body: body, nonce12: nonce12)

        var wire = Data(capacity: pt.count + 6)
        wire.append(contentsOf: header)
        wire.append(contentsOf: encBody)
        wire.append(contentsOf: tag)
        wire.append(UInt8((serial >> 8) & 0xFF))
        wire.append(UInt8(serial & 0xFF))
        if forcedCounter == nil {
            txCounter = serial
        }
        return (wire, serial)
    }

    public func encryptMockVehiclePreCommResponse(
        sourceBoard: UInt8 = 0x04,
        pairedIndex: UInt8 = 0x01,
        authParam: Data,
        vehicleSN: Data
    ) throws -> Data {
        guard authParam.count == 16 else {
            throw NinebotV2CryptoError.invalidAuthParamLength(authParam.count)
        }
        var payload = Data(capacity: authParam.count + vehicleSN.count)
        payload.append(authParam)
        payload.append(vehicleSN)
        var plain = Data(capacity: 7 + payload.count)
        plain.append(contentsOf: [0x5A, 0xA5, UInt8(payload.count), sourceBoard, 0x3E, 0x5B, pairedIndex])
        plain.append(payload)
        return try encryptFrameInternal(plain, forcedCounter: 0).wire
    }

    public func encryptMockVehicleAuthResponse(
        sourceBoard: UInt8 = 0x04,
        authIndex: UInt8 = 0x01,
        counter: UInt32
    ) throws -> Data {
        let plain = Data([0x5A, 0xA5, 0x00, sourceBoard, 0x3E, 0x5D, authIndex])
        return try encryptFrameInternal(plain, forcedCounter: counter).wire
    }

    public func encryptMockVehicleSetPasswordResponse(
        sourceBoard: UInt8 = 0x04,
        setIndex: UInt8,
        counter: UInt32
    ) throws -> Data {
        let plain = Data([0x5A, 0xA5, 0x00, sourceBoard, 0x3E, 0x5C, setIndex])
        return try encryptFrameInternal(plain, forcedCounter: counter).wire
    }

    public func encryptMockVehicleReadResponse(
        sourceBoard: UInt8,
        register: UInt8,
        payload: Data,
        counter: UInt32
    ) throws -> Data {
        var plain = Data(capacity: 7 + payload.count)
        plain.append(contentsOf: [0x5A, 0xA5, UInt8(payload.count), sourceBoard, 0x3E, 0x04, register])
        plain.append(payload)
        return try encryptFrameInternal(plain, forcedCounter: counter).wire
    }

    public func encryptMockVehicleTFTFrame(
        sourceBoard: UInt8 = 0x23,
        index: UInt8,
        payload: Data,
        counter: UInt32
    ) throws -> Data {
        var plain = Data(capacity: 7 + payload.count)
        plain.append(contentsOf: [0x5A, 0xA5, UInt8(payload.count), sourceBoard, 0x3E, 0x71, index])
        plain.append(payload)
        return try encryptFrameInternal(plain, forcedCounter: counter).wire
    }

    private func makeNonce12(serial: UInt32) -> [UInt8] {
        [
            UInt8((serial >> 24) & 0xFF),
            UInt8((serial >> 16) & 0xFF),
            UInt8((serial >> 8) & 0xFF),
            UInt8(serial & 0xFF)
        ] + authPrefix8
    }

    private func cbcMACTag(header: [UInt8], body: [UInt8], nonce12: [UInt8]) throws -> [UInt8] {
        guard body.count <= 255 else {
            throw NinebotV2CryptoError.payloadTooLarge(body.count)
        }
        let b0: [UInt8] = [0x59] + nonce12 + [0x00, 0x00, UInt8(body.count)]
        var x = try NinebotAES128ECB.encryptBlock(b0, key: aesKeyBytes)

        var aad = [UInt8](repeating: 0, count: 16)
        aad[0] = header[0]
        aad[1] = header[1]
        aad[2] = header[2]
        for i in 0..<16 { x[i] ^= aad[i] }
        x = try NinebotAES128ECB.encryptBlock(x, key: aesKeyBytes)

        for off in stride(from: 0, to: body.count, by: 16) {
            let end = min(off + 16, body.count)
            for j in 0..<(end - off) {
                x[j] ^= body[off + j]
            }
            x = try NinebotAES128ECB.encryptBlock(x, key: aesKeyBytes)
        }

        let s0 = try NinebotAES128ECB.encryptBlock([0x01] + nonce12 + [0x00, 0x00, 0x00], key: aesKeyBytes)
        return (0..<4).map { x[$0] ^ s0[$0] }
    }

    private func ctrXOR(_ data: [UInt8], nonce12: [UInt8]) throws -> [UInt8] {
        guard !data.isEmpty else { return [] }
        var out = [UInt8](repeating: 0, count: data.count)
        var blockIndex: UInt8 = 1
        for off in stride(from: 0, to: data.count, by: 16) {
            let ks = try NinebotAES128ECB.encryptBlock([0x01] + nonce12 + [0x00, 0x00, blockIndex], key: aesKeyBytes)
            let end = min(off + 16, data.count)
            for j in 0..<(end - off) {
                out[off + j] = data[off + j] ^ ks[j]
            }
            blockIndex &+= 1
        }
        return out
    }
}
