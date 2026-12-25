import CoreVideo
import Foundation

/// 投屏启动阶段聚合诊断追踪器（只记录时间里程碑与稀疏非白像素占比，不保存图像，不改变送帧时序）。
public final class CastStartupDiagnostics: @unchecked Sendable {
    public struct Snapshot: Equatable, Sendable {
        public let modelBadge: String
        public let sessionStartedUptime: Double
        public let firstRenderUptime: Double?
        public let firstRenderMs: Double?
        public let firstFrameSpriteCacheEntries: Int?
        public let firstFrameNonWhitePixelRatio: Double?
        public let firstHeartbeatReplyUptime: Double?
        public let firstWakeAckUptime: Double?
        public let firstIDRSentUptime: Double?
        public let postHeartbeatIDRSentUptime: Double?
        public let postWakeIDRSentUptime: Double?
    }

    private let lock = NSLock()
    private var modelBadge: String = ""
    private var sessionStartedUptime: Double = 0
    private var firstRenderUptime: Double?
    private var firstRenderMs: Double?
    private var firstFrameSpriteCacheEntries: Int?
    private var firstFrameNonWhitePixelRatio: Double?
    private var firstHeartbeatReplyUptime: Double?
    private var firstWakeAckUptime: Double?
    private var firstIDRSentUptime: Double?
    private var postHeartbeatIDRSentUptime: Double?
    private var postWakeIDRSentUptime: Double?

    public init() {}

    public func beginSession(modelBadge: String, uptime: Double) {
        lock.lock()
        defer { lock.unlock() }
        self.modelBadge = modelBadge
        self.sessionStartedUptime = uptime
        self.firstRenderUptime = nil
        self.firstRenderMs = nil
        self.firstFrameSpriteCacheEntries = nil
        self.firstFrameNonWhitePixelRatio = nil
        self.firstHeartbeatReplyUptime = nil
        self.firstWakeAckUptime = nil
        self.firstIDRSentUptime = nil
        self.postHeartbeatIDRSentUptime = nil
        self.postWakeIDRSentUptime = nil
    }

    public var needsFirstFrameProbe: Bool {
        lock.lock()
        defer { lock.unlock() }
        return sessionStartedUptime > 0 && firstFrameNonWhitePixelRatio == nil
    }

    public func recordRender(uptime: Double, renderMs: Double, spriteCacheEntries: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard sessionStartedUptime > 0, firstRenderUptime == nil else { return }
        firstRenderUptime = uptime
        firstRenderMs = renderMs.isFinite ? max(0, renderMs) : nil
        firstFrameSpriteCacheEntries = max(0, spriteCacheEntries)
    }

    public func recordFirstFrameNonWhiteRatio(_ ratio: Double) {
        guard ratio.isFinite else { return }
        let clamped: Double? = {
            lock.lock()
            defer { lock.unlock() }
            guard sessionStartedUptime > 0, firstFrameNonWhitePixelRatio == nil else { return nil }
            let val = min(max(ratio, 0.0), 1.0)
            firstFrameNonWhitePixelRatio = val
            return val
        }()
        guard let clamped else { return }
        CustomDiagnosticLogStore.shared.log(
            level: clamped < 0.01 ? .warn : .info,
            module: .castBoot,
            event: "first_frame_nonwhite_ratio",
            message: "Cast first frame non-white pixel ratio: \(String(format: "%.3f", clamped))",
            kv: ["ratio": String(format: "%.4f", clamped)]
        )
    }

    public func recordHeartbeatReply(uptime: Double) -> String? {
        let result: (line: String, dtMs: Int)? = {
            lock.lock()
            defer { lock.unlock() }
            guard sessionStartedUptime > 0, firstHeartbeatReplyUptime == nil else { return nil }
            firstHeartbeatReplyUptime = uptime
            let line = formatMilestoneLocked(event: "heartbeat_5013", uptime: uptime)
            let dtMs = Int(max(0.0, (uptime - sessionStartedUptime) * 1000.0))
            return (line, dtMs)
        }()
        guard let result else { return nil }
        CustomDiagnosticLogStore.shared.log(
            level: .info,
            module: .castBoot,
            event: "cast_milestone_heartbeat",
            message: result.line,
            kv: ["dt_ms": "\(result.dtMs)"]
        )
        return result.line
    }

    public func recordWakeAck(uptime: Double) -> String? {
        let result: (line: String, dtMs: Int)? = {
            lock.lock()
            defer { lock.unlock() }
            guard sessionStartedUptime > 0, firstWakeAckUptime == nil else { return nil }
            firstWakeAckUptime = uptime
            let line = formatMilestoneLocked(event: "ble_wake_0x71", uptime: uptime)
            let dtMs = Int(max(0.0, (uptime - sessionStartedUptime) * 1000.0))
            return (line, dtMs)
        }()
        guard let result else { return nil }
        CustomDiagnosticLogStore.shared.log(
            level: .info,
            module: .castBoot,
            event: "cast_milestone_wake_ack",
            message: result.line,
            kv: ["dt_ms": "\(result.dtMs)"]
        )
        return result.line
    }

    public func recordFrameSent(isKeyframe: Bool, uptime: Double) -> String? {
        guard isKeyframe else { return nil }
        let result: (event: String, line: String, dtMs: Int)? = {
            lock.lock()
            defer { lock.unlock() }
            guard sessionStartedUptime > 0 else { return nil }
            var event: String?
            if firstIDRSentUptime == nil {
                firstIDRSentUptime = uptime
                event = "first_idr"
            }
            if firstHeartbeatReplyUptime != nil && postHeartbeatIDRSentUptime == nil {
                postHeartbeatIDRSentUptime = uptime
                event = event ?? "post_heartbeat_idr"
            }
            if firstWakeAckUptime != nil && postWakeIDRSentUptime == nil {
                postWakeIDRSentUptime = uptime
                event = event ?? "post_wake_idr"
            }
            guard let event else { return nil }
            let line = formatMilestoneLocked(event: event, uptime: uptime)
            let dtMs = Int(max(0.0, (uptime - sessionStartedUptime) * 1000.0))
            return (event, line, dtMs)
        }()
        guard let result else { return nil }
        CustomDiagnosticLogStore.shared.log(
            level: .info,
            module: .castBoot,
            event: "cast_milestone_\(result.event)",
            message: result.line,
            kv: ["dt_ms": "\(result.dtMs)"]
        )
        return result.line
    }

    public func snapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return Snapshot(
            modelBadge: modelBadge,
            sessionStartedUptime: sessionStartedUptime,
            firstRenderUptime: firstRenderUptime,
            firstRenderMs: firstRenderMs,
            firstFrameSpriteCacheEntries: firstFrameSpriteCacheEntries,
            firstFrameNonWhitePixelRatio: firstFrameNonWhitePixelRatio,
            firstHeartbeatReplyUptime: firstHeartbeatReplyUptime,
            firstWakeAckUptime: firstWakeAckUptime,
            firstIDRSentUptime: firstIDRSentUptime,
            postHeartbeatIDRSentUptime: postHeartbeatIDRSentUptime,
            postWakeIDRSentUptime: postWakeIDRSentUptime
        )
    }

    /// 稀疏采样 16x10 像素格计算非纯白像素比例（仅用于首帧聚合诊断，不保留像素内容）。
    public static func computeNonWhitePixelRatio(pixelBuffer: CVPixelBuffer) -> Double? {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else {
            return nil
        }
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else {
            return nil
        }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard width > 0, height > 0, bytesPerRow >= width * 4 else { return nil }

        let ptr = base.assumingMemoryBound(to: UInt8.self)
        let cols = 16
        let rows = 10
        var nonWhite = 0
        var total = 0

        for r in 0..<rows {
            let py = min(height - 1, max(0, ((r * 2 + 1) * height) / (rows * 2)))
            let rowBase = py * bytesPerRow
            for c in 0..<cols {
                let px = min(width - 1, max(0, ((c * 2 + 1) * width) / (cols * 2)))
                let offset = rowBase + px * 4
                let bPremul = Int(ptr[offset])
                let gPremul = Int(ptr[offset + 1])
                let rPremul = Int(ptr[offset + 2])
                let a = Int(ptr[offset + 3])
                let invA = 255 - a
                let red = min(255, rPremul + invA)
                let g = min(255, gPremul + invA)
                let b = min(255, bPremul + invA)
                if min(red, min(g, b)) < 245 {
                    nonWhite += 1
                }
                total += 1
            }
        }
        guard total > 0 else { return nil }
        return Double(nonWhite) / Double(total)
    }

    private func formatMilestoneLocked(event: String, uptime: Double) -> String {
        let dtMs = max(0, Int(((uptime - sessionStartedUptime) * 1000.0).rounded()))
        let renderPart: String = {
            if let rUp = firstRenderUptime {
                let rDt = max(0, Int(((rUp - sessionStartedUptime) * 1000.0).rounded()))
                let rMs = firstRenderMs.map { String(format: "%.1f", $0) } ?? "-"
                let cache = firstFrameSpriteCacheEntries.map(String.init) ?? "-"
                return "render=+\(rDt)ms(\(rMs)ms,cache=\(cache))"
            }
            return "render=-"
        }()
        let ratioPart: String = {
            if let ratio = firstFrameNonWhitePixelRatio {
                return String(format: "nonWhite=%.0f%%", ratio * 100.0)
            }
            return "nonWhite=-"
        }()
        let hbPart = deltaStringLocked(firstHeartbeatReplyUptime, label: "hb")
        let wakePart = deltaStringLocked(firstWakeAckUptime, label: "wake")
        let idrPart = deltaStringLocked(firstIDRSentUptime, label: "idr")
        let postHbPart = deltaStringLocked(postHeartbeatIDRSentUptime, label: "postHbIdr")
        let postWakePart = deltaStringLocked(postWakeIDRSentUptime, label: "postWakeIdr")
        return "[CAST-DIAG] \(modelBadge) \(event) +\(dtMs)ms | \(renderPart) \(ratioPart) \(hbPart) \(wakePart) \(idrPart) \(postHbPart) \(postWakePart)"
    }

    private func deltaStringLocked(_ timestamp: Double?, label: String) -> String {
        guard let timestamp else { return "\(label)=-" }
        let ms = max(0, Int(((timestamp - sessionStartedUptime) * 1000.0).rounded()))
        return "\(label)=+\(ms)ms"
    }
}
