// Non-blocking POSIX UDP socket bound to Wi-Fi interface (en0) adapted from CarWithin.
import Darwin
import Foundation

/// 网卡 IPv4 发现工具：确保九号投屏绑定到 Wi-Fi 热点（en0），从而让高德导航继续走蜂窝流量互不干扰。
public enum NetworkInterfaceDiscovery {
    public static func wifiIPv4Address() -> String? {
        localIPv4Addresses(interface: "en0").first
    }

    public static func localIPv4Addresses(interface: String? = nil) -> [String] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var result: [String] = []
        var current = first
        while let entry = current {
            defer { current = entry.pointee.ifa_next }
            let name = String(cString: entry.pointee.ifa_name)
            guard interface == nil || interface == name,
                  let address = entry.pointee.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET),
                  entry.pointee.ifa_flags & UInt32(IFF_UP) != 0,
                  entry.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let value = String(cString: host)
                if interface != nil && (value.hasPrefix("169.254.") || value.hasPrefix("0.")) { continue }
                if name == "en0" { result.insert(value, at: 0) }
                else { result.append(value) }
            }
        }
        return result
    }

    /// 根据当前 Wi-Fi 网段自动推测仪表默认 IP（192.168.1.x -> 192.168.1.1，192.168.169.x -> 192.168.169.1）
    public static func inferredGatewayIP(from wifiIP: String) -> String? {
        let parts = wifiIP.split(separator: ".")
        guard parts.count == 4 else { return nil }
        return "\(parts[0]).\(parts[1]).\(parts[2]).1"
    }
}

public final class NinebotUDPSocket: @unchecked Sendable {
    public let localPort: UInt16
    public let remotePort: UInt16

    private let lock = NSLock()
    private var descriptor: Int32 = -1

    public init(localIP: String, localPort: UInt16, remoteIP: String, remotePort: UInt16, reuseAddress: Bool = true) throws {
        self.localPort = localPort
        self.remotePort = remotePort

        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { throw NinebotSocketError.operation("创建 UDP socket", errno) }

        do {
            var sendBuffer: Int32 = 256 * 1_024
            _ = setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &sendBuffer, socklen_t(MemoryLayout.size(ofValue: sendBuffer)))
            var noSigPipe: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout.size(ofValue: noSigPipe)))
            if reuseAddress {
                var reuse: Int32 = 1
                _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout.size(ofValue: reuse)))
            }

            var localAddress = try Self.address(ip: localIP, port: localPort)
            let bindResult = withUnsafePointer(to: &localAddress) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bindResult == 0 else {
                throw NinebotSocketError.operation("绑定 \(localIP):\(localPort)", errno)
            }

            var remoteAddress = try Self.address(ip: remoteIP, port: remotePort)
            let connectResult = withUnsafePointer(to: &remoteAddress) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard connectResult == 0 else {
                throw NinebotSocketError.operation("连接 \(remoteIP):\(remotePort)", errno)
            }

            let flags = fcntl(fd, F_GETFL, 0)
            if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
            descriptor = fd
        } catch {
            Darwin.close(fd)
            throw error
        }
    }

    deinit { close() }

    public func send(_ data: Data, retryOnBackpressure: Bool = true) throws {
        var attempt = 0
        while true {
            lock.lock()
            guard descriptor >= 0 else {
                lock.unlock()
                throw NinebotSocketError.closed
            }
            let (sent, code) = data.withUnsafeBytes { bytes -> (Int, Int32) in
                guard let baseAddress = bytes.baseAddress else { return (0, 0) }
                let sent = Darwin.send(descriptor, baseAddress, bytes.count, 0)
                return (sent, sent < 0 ? errno : 0)
            }
            lock.unlock()

            if sent >= 0 {
                guard sent == data.count else { throw NinebotSocketError.shortWrite(expected: data.count, actual: sent) }
                return
            }
            let retryable = code == EAGAIN || code == EWOULDBLOCK || code == ENOBUFS || code == EINTR
            guard retryOnBackpressure, retryable, attempt < 4 else {
                throw NinebotSocketError.operation("发送 UDP 数据", code)
            }
            attempt += 1
            usleep(useconds_t(1_000 * attempt))
        }
    }

    public func receive() throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard descriptor >= 0 else { throw NinebotSocketError.closed }
        var bytes = [UInt8](repeating: 0, count: 2_048)
        let count = Darwin.recv(descriptor, &bytes, bytes.count, MSG_DONTWAIT)
        if count > 0 { return Data(bytes.prefix(count)) }
        if count == 0 { return nil }
        let code = errno
        if code == EAGAIN || code == EWOULDBLOCK || code == EINTR || code == ECONNREFUSED { return nil }
        throw NinebotSocketError.operation("接收 UDP 数据", code)
    }

    public func close() {
        lock.lock()
        let fd = descriptor
        descriptor = -1
        lock.unlock()
        if fd >= 0 { Darwin.close(fd) }
    }

    private static func address(ip: String, port: UInt16) throws -> sockaddr_in {
        var value = sockaddr_in()
        value.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        value.sin_family = sa_family_t(AF_INET)
        value.sin_port = port.bigEndian
        guard inet_pton(AF_INET, ip, &value.sin_addr) == 1 else {
            throw NinebotSocketError.invalidAddress(ip)
        }
        return value
    }
}

public enum NinebotSocketError: LocalizedError, Sendable {
    case invalidAddress(String)
    case operation(String, Int32)
    case shortWrite(expected: Int, actual: Int)
    case closed

    public var isTransient: Bool {
        guard case .operation(_, let code) = self else { return false }
        return code == EAGAIN || code == EWOULDBLOCK || code == ENOBUFS || code == EINTR
            || code == ECONNREFUSED || code == EADDRNOTAVAIL || code == ENETUNREACH
            || code == EHOSTUNREACH || code == ENETDOWN
    }

    public var isAddressInUse: Bool {
        guard case .operation(_, let code) = self else { return false }
        return code == EADDRINUSE
    }

    public var errorDescription: String? {
        switch self {
        case .invalidAddress(let address):
            return "IPv4 地址无效：\(address)"
        case .operation(let operation, let code):
            if code == EADDRINUSE {
                return "\(operation)失败：端口已被占用（请彻底关闭后台的「九号出行」App 后重试）"
            }
            return "\(operation)失败：\(String(cString: strerror(code))) (errno \(code))"
        case .shortWrite(let expected, let actual):
            return "UDP 数据发送不完整：期望 \(expected) 字节，实际 \(actual) 字节"
        case .closed:
            return "UDP socket 已关闭"
        }
    }
}
