import CKCP
import Foundation

/// 九号 7 寸全彩屏 H.264 / KCP 可靠低延迟通道（复用 skywind3000/kcp + CarWithin 参数调优）
public final class NinebotKCPTransport: @unchecked Sendable {
    private static let mtu: Int32 = 1_400
    private static let maxPendingSegments = 256
    private static let throttleSegments = 64
    private static let responseTimeout: TimeInterval = 8.0

    private let socket: NinebotUDPSocket
    private let connection: UnsafeMutablePointer<ikcpcb>
    private let lock = NSLock()
    private var outputError: Error?
    private var waitingSince: TimeInterval?

    public init(socket: NinebotUDPSocket, conversation: UInt32) throws {
        self.socket = socket
        guard let connection = ikcp_create(conversation, nil) else { throw Failure.setup }
        self.connection = connection
        guard ikcp_setmtu(connection, Self.mtu) == 0 else {
            ikcp_release(connection)
            throw Failure.setup
        }
        ikcp_wndsize(connection, 256, 256)
        ikcp_nodelay(connection, 1, 10, 2, 1)
        connection.pointee.user = Unmanaged.passUnretained(self).toOpaque()
        ikcp_setoutput(connection) { buffer, length, _, context in
            guard let buffer, let context, length > 0 else { return -1 }
            return Unmanaged<NinebotKCPTransport>.fromOpaque(context).takeUnretainedValue()
                .sendDatagram(Data(bytes: buffer, count: Int(length)))
        }
    }

    deinit {
        ikcp_release(connection)
    }

    public var canAcceptFrame: Bool {
        lock.lock()
        defer { lock.unlock() }
        return ikcp_waitsnd(connection) < Self.throttleSegments
    }

    public func enqueueFrame(_ packets: [Data]) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }

        let payloadLimit = Int(connection.pointee.mss)
        let segments = packets.reduce(0) { $0 + ($1.count + payloadLimit - 1) / payloadLimit }
        guard Int(ikcp_waitsnd(connection)) + segments <= Self.maxPendingSegments else { return false }
        for packet in packets {
            let result = packet.withUnsafeBytes { bytes in
                ikcp_send(connection, bytes.bindMemory(to: CChar.self).baseAddress, Int32(bytes.count))
            }
            guard result == packet.count else { throw Failure.enqueue }
        }
        return true
    }

    @discardableResult
    public func poll(at uptime: TimeInterval) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }

        let before = ikcp_waitsnd(connection)
        for _ in 0..<64 {
            let datagram: Data?
            do {
                datagram = try socket.receive()
            } catch let error as NinebotSocketError where error.isTransient {
                break
            }
            guard let datagram else { break }
            guard datagram.count <= Self.mtu else { continue }
            _ = datagram.withUnsafeBytes { bytes in
                ikcp_input(connection, bytes.bindMemory(to: CChar.self).baseAddress, bytes.count)
            }
        }
        let pending = ikcp_waitsnd(connection)
        let acknowledged = pending < before
        if pending == 0 {
            waitingSince = nil
        } else {
            if acknowledged || waitingSince == nil { waitingSince = uptime }
            if let waitingSince, uptime - waitingSince >= Self.responseTimeout {
                throw Failure.noAcknowledgement
            }
        }

        let milliseconds = UInt32(truncatingIfNeeded: Int64(uptime * 1_000))
        ikcp_update(connection, milliseconds)
        if let outputError { throw outputError }
        return acknowledged
    }

    private func sendDatagram(_ data: Data) -> Int32 {
        do {
            try socket.send(data, retryOnBackpressure: false)
            return 0
        } catch let error as NinebotSocketError where error.isTransient {
            return -1
        } catch {
            if outputError == nil { outputError = error }
            return -1
        }
    }

    public enum Failure: LocalizedError, Sendable {
        case setup
        case enqueue
        case noAcknowledgement

        public var errorDescription: String? {
            switch self {
            case .setup: return "无法创建七寸 KCP 视频会话"
            case .enqueue: return "七寸 KCP 视频分包入队失败"
            case .noAcknowledgement: return "七寸仪表 8 秒内未确认 KCP 视频数据，请检查仪表热点与投屏页"
            }
        }
    }
}
