// Ninebot instrument streaming wire protocol adapted from xmz28/CarWithin & xmz28/ninebot_pro.
import Foundation

/// 九号 5 寸 / 7 寸 H.264 私有 RTP 封包与 5013 心跳协议
public final class NinebotH264Packetizer: @unchecked Sendable {
    public static let videoPort: UInt16 = 5012
    public static let controlPort: UInt16 = 5013
    public static let headerSize = 20
    public static let chunkSize = 1_380

    private let sequenceLock = NSLock()
    private var nextSequence: UInt16 = 0

    public init(initialSequence: UInt16 = 0) {
        self.nextSequence = initialSequence
    }

    private func takeSequence() -> UInt16 {
        sequenceLock.lock()
        defer { sequenceLock.unlock() }
        let value = nextSequence
        nextSequence &+= 1
        return value
    }

    public func packets(for annexB: Data, timestampMilliseconds: UInt32, isKeyframe: Bool, repeatKeyframe: Bool = false) -> [Data] {
        guard !annexB.isEmpty else { return [] }
        var result: [Data] = []
        let copies = (isKeyframe && repeatKeyframe) ? 2 : 1
        for _ in 0..<copies {
            var offset = 0
            while offset < annexB.count {
                let count = min(Self.chunkSize, annexB.count - offset)
                let first = offset == 0
                let last = offset + count == annexB.count
                var header = [UInt8](repeating: 0, count: Self.headerSize)
                header[0] = 0x90
                header[1] = 0x20 | (last ? 0x80 : 0)
                let sequence = takeSequence()
                header.writeBE(sequence, at: 2)
                header.writeBE(timestampMilliseconds, at: 4)
                header[15] = 1
                header[17] = (isKeyframe ? 1 : 2) | (first ? 0x10 : 0) | (last ? 0x08 : 0)
                let timestampExtension = UInt16(timestampMilliseconds & 0x03FF) | 0x0400
                header.writeLE(timestampExtension, at: 18)

                var packet = Data(header)
                packet.append(annexB.subdata(in: offset..<(offset + count)))
                result.append(packet)
                offset += count
            }
        }
        return result
    }

    public static func heartbeat(counter: UInt32) -> Data {
        var bytes = [UInt8](repeating: 0, count: 20)
        bytes[0] = 0x85
        bytes[1] = 0xCC
        bytes[3] = 4
        bytes.writeLE(counter, at: 12)
        bytes[16] = 2
        return Data(bytes)
    }

    public static let bye = Data([0x80, 0xCB, 0x00, 0x00])

    /// 九号 7 寸心跳应答（24 字节，返回 KCP 会话号 conversation）
    public static func sevenInchHeartbeatReply(_ data: Data) -> (counter: UInt32, conversation: UInt32)? {
        let bytes = [UInt8](data)
        guard bytes.count == 24,
              bytes.starts(with: [0x85, 0xCC, 0, 5]),
              bytes[4..<12].elementsEqual([0, 0, 0, 1, 0, 0, 0, 0]),
              bytes.readLE32(at: 16) == 2 else {
            return nil
        }
        return (bytes.readLE32(at: 12), bytes.readLE32(at: 20))
    }

    /// 九号 5 寸 / 4.3 寸心跳应答（20 字节）
    public static func heartbeatReplyCounter(_ data: Data) -> UInt32? {
        let bytes = [UInt8](data)
        guard bytes.count == 20,
              bytes[0] == 0x85, bytes[1] == 0xCC, bytes[2] == 0, bytes[3] == 4,
              bytes[4] == 0, bytes[5] == 0, bytes[6] == 0, bytes[7] == 1,
              bytes[8] == 0, bytes[9] == 0, bytes[10] == 0, bytes[11] == 0,
              bytes[16] == 2, bytes[17] == 0, bytes[18] == 0, bytes[19] == 0 else {
            return nil
        }
        return bytes.readLE32(at: 12)
    }
}

/// 九号 4.3 寸 JPEG/RTP UDP 封包与 RTCP 心跳协议
public final class NinebotJPEGPacketizer {
    public static let headerSize = 20
    public static let chunkSize = 1_400

    private let ssrc: UInt32
    public private(set) var sequence: UInt16 = 0
    private var packetCount: UInt32 = 0
    private var octetCount: UInt32 = 0

    public init(ssrc: UInt32 = UInt32.random(in: UInt32.min...UInt32.max)) {
        self.ssrc = ssrc
    }

    public func packets(for jpeg: Data, timestamp: UInt32) throws -> [Data] {
        let bytes = [UInt8](jpeg)
        guard bytes.count >= 4,
              bytes[0] == 0xFF, bytes[1] == 0xD8,
              bytes[bytes.count - 2] == 0xFF, bytes[bytes.count - 1] == 0xD9 else {
            throw NinebotProtocolError.invalidJPEG
        }

        var result: [Data] = []
        var offset = 0
        while offset < jpeg.count {
            let count = min(Self.chunkSize, jpeg.count - offset)
            let last = offset + count == jpeg.count
            var header = [UInt8](repeating: 0, count: Self.headerSize)
            header[0] = 0x90
            header[1] = 0x20 | (last ? 0x80 : 0)
            header.writeBE(sequence, at: 2)
            sequence &+= 1
            header.writeBE(timestamp, at: 4)
            header.writeBE(ssrc, at: 8)
            header[15] = 1
            header[17] = 1

            var packet = Data(header)
            packet.append(jpeg.subdata(in: offset..<(offset + count)))
            result.append(packet)
            packetCount &+= 1
            octetCount &+= UInt32(count)
            offset += count
        }
        return result
    }

    public static func heartbeat(counter: UInt32) -> Data {
        var bytes = [UInt8](repeating: 0, count: 16)
        bytes[0] = 0x85
        bytes[1] = 0xCC
        bytes[3] = 3
        bytes[7] = 1
        bytes[8] = 0x6D
        bytes[9] = 0x70
        bytes[10] = 0x76
        bytes.writeLE(counter, at: 12)
        return Data(bytes)
    }

    public func bye(timestamp: UInt32, unixMilliseconds: UInt64) -> Data {
        let reason = Array("jlibrtp says bye bye!".utf8)
        let byeLength = 44
        var bytes = [UInt8](repeating: 0, count: 28 + byeLength)
        bytes[0] = 0x80
        bytes[1] = 200
        bytes[3] = 6
        bytes.writeBE(ssrc, at: 4)
        bytes.writeBE(UInt32(truncatingIfNeeded: unixMilliseconds / 1_000 + 2_208_988_800), at: 8)
        let milliseconds = unixMilliseconds % 1_000
        let fraction = UInt32(Double(milliseconds) * 4_294_967_296.0 / 1_000.0)
        bytes.writeBE(fraction, at: 12)
        bytes.writeBE(timestamp, at: 16)
        bytes.writeBE(packetCount, at: 20)
        bytes.writeBE(octetCount, at: 24)
        bytes[28] = 0x81
        bytes[29] = 203
        bytes.writeBE(UInt16(byeLength / 4 - 1), at: 30)
        bytes.writeBE(ssrc, at: 32)
        bytes[36] = UInt8(reason.count)
        bytes.replaceSubrange(37..<(37 + reason.count), with: reason)
        return Data(bytes)
    }
}

/// AVCC（VideoToolbox 输出）严格转 Annex-B 起始码格式（规避 256-511B 长度前缀误判 Bug）
public enum H264AnnexB {
    public static func convertFromAVCC(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        guard !bytes.isEmpty else { return data }

        var result = Data()
        result.reserveCapacity(bytes.count + 16)
        var index = 0
        while index < bytes.count {
            guard bytes.count - index >= 4 else { throw NinebotProtocolError.incompleteAVCCLength }
            let size = Int(bytes.readBE32(at: index))
            index += 4
            guard size > 0, size <= bytes.count - index else { throw NinebotProtocolError.unknownH264Framing }
            result.append(contentsOf: [0, 0, 0, 1])
            result.append(contentsOf: bytes[index..<(index + size)])
            index += size
        }
        return result
    }

    public static func containsNAL(type: UInt8, in data: Data) -> Bool {
        let bytes = [UInt8](data)
        guard bytes.count >= 4 else { return false }
        for index in 0..<(bytes.count - 3) {
            let length = startCodeLength(in: bytes, at: index)
            if length > 0, index + length < bytes.count,
               (bytes[index + length] & 0x1F) == type {
                return true
            }
        }
        return false
    }

    private static func startCodeLength(in bytes: [UInt8], at index: Int) -> Int {
        guard index + 2 < bytes.count, bytes[index] == 0, bytes[index + 1] == 0 else { return 0 }
        if bytes[index + 2] == 1 { return 3 }
        if index + 3 < bytes.count, bytes[index + 2] == 0, bytes[index + 3] == 1 { return 4 }
        return 0
    }
}

public enum NinebotProtocolError: LocalizedError, Sendable {
    case incompleteAVCCLength
    case unknownH264Framing
    case invalidJPEG

    public var errorDescription: String? {
        switch self {
        case .incompleteAVCCLength: return "H.264 AVCC 长度前缀不完整"
        case .unknownH264Framing: return "未知 H.264 封装格式"
        case .invalidJPEG: return "JPEG 数据头尾不完整"
        }
    }
}

private extension Array where Element == UInt8 {
    mutating func writeBE(_ value: UInt16, at index: Int) {
        self[index] = UInt8(truncatingIfNeeded: value >> 8)
        self[index + 1] = UInt8(truncatingIfNeeded: value)
    }

    mutating func writeBE(_ value: UInt32, at index: Int) {
        for offset in 0..<4 {
            self[index + offset] = UInt8(truncatingIfNeeded: value >> UInt32(24 - offset * 8))
        }
    }

    mutating func writeLE(_ value: UInt16, at index: Int) {
        self[index] = UInt8(truncatingIfNeeded: value)
        self[index + 1] = UInt8(truncatingIfNeeded: value >> 8)
    }

    mutating func writeLE(_ value: UInt32, at index: Int) {
        for offset in 0..<4 {
            self[index + offset] = UInt8(truncatingIfNeeded: value >> UInt32(offset * 8))
        }
    }

    func readBE32(at index: Int) -> UInt32 {
        (UInt32(self[index]) << 24) |
        (UInt32(self[index + 1]) << 16) |
        (UInt32(self[index + 2]) << 8) |
        UInt32(self[index + 3])
    }

    func readLE32(at index: Int) -> UInt32 {
        UInt32(self[index]) |
        (UInt32(self[index + 1]) << 8) |
        (UInt32(self[index + 2]) << 16) |
        (UInt32(self[index + 3]) << 24)
    }
}

/// 九号 5 寸屏 UDP 链路自适应拥塞控制器：
/// - 当 5013 心跳 RTT 持续升高或出现突发高延迟尖峰时，分 4 级平滑下调 H.264 目标码率（100% -> 82% -> 65% -> 50%）
/// - 当拥塞达到 2 级及以上时启用非关键帧隔帧排空，帮助车机嵌入式解码器快速清空 FIFO 积压
/// - 当 RTT 恢复稳定（< 70ms）后逐级自动回升至满画质
public final class NinebotCongestionGovernor: @unchecked Sendable {
    public struct Adjustment: Equatable, Sendable {
        public let level: Int
        public let targetBitrate: Int
        public let drainingQueue: Bool
        public let reason: String
    }

    private static let bitrateRatios: [Double] = [1.0, 0.82, 0.65, 0.50]
    private static let minBitrateBps = 450_000

    public private(set) var baseBitrate: Int
    public private(set) var level: Int = 0
    private var consecutiveHighRttCount: Int = 0
    private var lastChangeUptime: Double = -.infinity
    private var stableCleanSince: Double = 0
    private var skipToggle: Bool = false

    public init(baseBitrate: Int) {
        self.baseBitrate = max(Self.minBitrateBps, baseBitrate)
    }

    public var effectiveBitrate: Int {
        let ratio = Self.bitrateRatios[min(level, Self.bitrateRatios.count - 1)]
        return max(Self.minBitrateBps, Int((Double(baseBitrate) * ratio).rounded()))
    }

    public var isDrainingQueue: Bool {
        level >= 2
    }

    public func reset(baseBitrate newBase: Int? = nil) {
        if let newBase {
            self.baseBitrate = max(Self.minBitrateBps, newBase)
        }
        level = 0
        consecutiveHighRttCount = 0
        lastChangeUptime = -.infinity
        stableCleanSince = 0
        skipToggle = false
    }

    @discardableResult
    public func recordRtt(_ rttMs: Double, at uptime: Double) -> Adjustment? {
        guard rttMs.isFinite, rttMs >= 0 else { return nil }
        let severeSpikeThreshold = (level == 0) ? 180.0 : 260.0
        let mildHighThreshold = (level == 0) ? 90.0 : 120.0

        if rttMs >= severeSpikeThreshold {
            consecutiveHighRttCount += 2
        } else if rttMs >= mildHighThreshold {
            consecutiveHighRttCount += 1
        } else {
            consecutiveHighRttCount = 0
        }

        if consecutiveHighRttCount >= 2 {
            stableCleanSince = uptime
            if level < Self.bitrateRatios.count - 1, (uptime - lastChangeUptime) >= 2.5 {
                level += 1
                lastChangeUptime = uptime
                consecutiveHighRttCount = 0
                return Adjustment(
                    level: level,
                    targetBitrate: effectiveBitrate,
                    drainingQueue: isDrainingQueue,
                    reason: String(format: "RTT %.0fms 偏高，降码率至 %d kbps", rttMs, effectiveBitrate / 1000)
                )
            }
            return nil
        }

        if rttMs < 70.0 {
            if stableCleanSince == 0 { stableCleanSince = uptime }
            let requiredStableSec = (level >= 2) ? 3.5 : 6.0
            let requiredCooldownSec = (level >= 2) ? 3.0 : 4.0
            if level > 0, (uptime - stableCleanSince) >= requiredStableSec, (uptime - lastChangeUptime) >= requiredCooldownSec {
                level -= 1
                lastChangeUptime = uptime
                stableCleanSince = uptime
                return Adjustment(
                    level: level,
                    targetBitrate: effectiveBitrate,
                    drainingQueue: isDrainingQueue,
                    reason: String(format: "RTT %.0fms 稳定，回升码率至 %d kbps", rttMs, effectiveBitrate / 1000)
                )
            }
        } else {
            stableCleanSince = uptime
        }
        return nil
    }

    /// 拥塞 >= 2 级时必须在**渲染与 H.264 编码之前**调用隔帧节流，绝不可丢弃已编码输出的 P 帧（否则破坏参考链引发花屏撕裂）
    public func shouldSkipFrameForDrain(isKeyframe: Bool) -> Bool {
        guard !isKeyframe, level >= 2 else {
            if isKeyframe { skipToggle = false }
            return false
        }
        skipToggle.toggle()
        return skipToggle
    }
}
