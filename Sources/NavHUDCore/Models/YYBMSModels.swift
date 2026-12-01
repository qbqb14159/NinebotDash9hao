import Foundation

/// 彦阳保护板协议变体
public enum YYBMSProtocolVariant: String, Codable, Equatable, Sendable {
    case unknown = "探测中"
    case yybmsB = "YYBMS B"
    case legacyA = "YYBMS 旧 A"
}

/// 彦阳保护板 BLE 候选通道（严格对应 CarWithin 验证通道）
public struct YYBMSChannel: Equatable, Hashable, Sendable {
    public let serviceUUID: String
    public let writeUUID: String
    public let notifyUUID: String

    public init(serviceUUID: String, writeUUID: String, notifyUUID: String) {
        self.serviceUUID = serviceUUID
        self.writeUUID = writeUUID
        self.notifyUUID = notifyUUID
    }

    public static let allChannels: [YYBMSChannel] = [
        YYBMSChannel(serviceUUID: "FFE0", writeUUID: "FFE2", notifyUUID: "FFE1"),
        YYBMSChannel(serviceUUID: "FFE0", writeUUID: "FFE1", notifyUUID: "FFE1"),
        YYBMSChannel(serviceUUID: "FEE9", writeUUID: "D44BC439-ABFD-45A2-B575-925416129600", notifyUUID: "FEE1"),
        YYBMSChannel(serviceUUID: "FEE9", writeUUID: "8EC90001-F315-4F60-9FB8-838830DAEA50", notifyUUID: "8EC90002-F315-4F60-9FB8-838830DAEA50")
    ]
}

/// 彦阳保护板充放电运行状态
public enum YYBMSOperatingState: Int, Codable, Equatable, Sendable {
    case idle = 1
    case charging = 2
    case discharging = 4

    public var title: String {
        switch self {
        case .idle: return "静置"
        case .charging: return "充电/回收"
        case .discharging: return "放电输出"
        }
    }
}

/// 彦阳保护板单帧解析读数（保留字段可用性，绝不把未知字段伪造为 0）
public struct YYBMSReading: Equatable, Sendable {
    public var variant: YYBMSProtocolVariant
    public var address: Int

    /// 总压（V）
    public var voltage: Double
    /// 实时电流（A）：放电输出为正，充电/动能回收为负；nil 表示未确认（如旧 A）
    public var current: Double?
    /// 实时功率（W）：放电输出为正，动能回收为负；nil 表示未确认
    public var power: Int?
    /// 电量 SOC（0...100）；nil 表示当前帧未提供
    public var soc: Int?
    /// 健康度 SOH（0...100）
    public var soh: Int?
    /// 额定容量（Ah）
    public var capacityAh: Double?
    /// 剩余容量（Ah）
    public var remainingAh: Double?

    /// 逐串单体电压（V）
    public var cells: [Double?]
    /// 电池温度探头（°C）
    public var temperatures: [Double?]
    /// MOS 管温度（°C）
    public var mosTemperature: Double?

    /// 保护位与告警位（YYBMS B 寄存器 152 解析）
    public var protectionBits: UInt64
    public var warningBits: UInt64
    public var operatingState: YYBMSOperatingState?

    /// 附加诊断信息（型号、产品名、循环次数、均衡位等）
    public var details: [String: String]

    public init(
        variant: YYBMSProtocolVariant,
        address: Int = 1,
        voltage: Double,
        current: Double? = nil,
        power: Int? = nil,
        soc: Int? = nil,
        soh: Int? = nil,
        capacityAh: Double? = nil,
        remainingAh: Double? = nil,
        cells: [Double?] = [],
        temperatures: [Double?] = [],
        mosTemperature: Double? = nil,
        protectionBits: UInt64 = 0,
        warningBits: UInt64 = 0,
        operatingState: YYBMSOperatingState? = nil,
        details: [String: String] = [:]
    ) {
        self.variant = variant
        self.address = address
        self.voltage = voltage
        self.current = current
        self.power = power
        self.soc = soc
        self.soh = soh
        self.capacityAh = capacityAh
        self.remainingAh = remainingAh
        self.cells = cells
        self.temperatures = temperatures
        self.mosTemperature = mosTemperature
        self.protectionBits = protectionBits
        self.warningBits = warningBits
        self.operatingState = operatingState
        self.details = details
    }

    public var hasAlarm: Bool {
        protectionBits != 0 || warningBits != 0
    }

    public var alarmSummary: String? {
        guard hasAlarm else { return nil }
        if protectionBits != 0 && warningBits != 0 {
            return String(format: "保护 0x%llX / 告警 0x%llX", protectionBits, warningBits)
        } else if protectionBits != 0 {
            return String(format: "保护触发 0x%llX", protectionBits)
        } else {
            return String(format: "异常告警 0x%llX", warningBits)
        }
    }

    public var maxBatteryTemperature: Double? {
        temperatures.compactMap { $0 }.max()
    }

    public var cellDelta: Double? {
        let valid = cells.compactMap { $0 }
        guard valid.count >= 2, let low = valid.min(), let high = valid.max() else { return nil }
        return high - low
    }

    public var minCellVoltage: Double? { cells.compactMap { $0 }.min() }
    public var maxCellVoltage: Double? { cells.compactMap { $0 }.max() }
}

/// 带单调时间戳的 BMS 样本（5 秒过期保护）
public struct YYBMSSample: Equatable, Sendable {
    public let reading: YYBMSReading
    public let uptime: TimeInterval

    public init(reading: YYBMSReading, uptime: TimeInterval) {
        self.reading = reading
        self.uptime = uptime
    }

    public func isFresh(at now: TimeInterval, maximumAge: TimeInterval = 5.0) -> Bool {
        now >= uptime && (now - uptime) <= maximumAge
    }
}

/// 蓝牙连接生命周期阶段
public enum YYBMSConnectionPhase: String, Equatable, Sendable {
    case idle = "未连接"
    case bluetoothUnavailable = "蓝牙不可用"
    case scanning = "正在扫描"
    case connecting = "正在连接"
    case discovering = "发现服务"
    case subscribing = "订阅通道"
    case waitingForData = "校验数据"
    case receiving = "已连接"
    case stale = "数据过期"
    case reconnecting = "等待重连"
    case protocolError = "协议不兼容"
}

/// 扫描到的候选蓝牙设备
public struct DiscoveredYYBMSDevice: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let rssi: Int
    public let isLikelyYanyang: Bool
    public let advertisedServices: [String]

    public init(id: UUID, name: String, rssi: Int, isLikelyYanyang: Bool, advertisedServices: [String] = []) {
        self.id = id
        self.name = name
        self.rssi = rssi
        self.isLikelyYanyang = isLikelyYanyang
        self.advertisedServices = advertisedServices
    }
}
