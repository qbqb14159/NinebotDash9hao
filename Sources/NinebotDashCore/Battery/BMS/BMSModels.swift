// Copyright (c) 2026 Fancy (zyfzsi) <https://github.com/zyfzsi/NinebotDash>
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License v3.0 with additional terms under Section 7 (see NOTICE).
// Modified 2026-12-04 by chang797 for upstream review.

import Foundation

/// Supported smart BLE BMS protection board & metering module families (extensible read-only driver registry).
/// All protocol frame layouts reference open-source specs (`patman15/aiobmsble`,
/// `syssi/esphome-*-bms`, `maibms`) and emit strictly read-only status/info query commands.
public enum BMSKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case auto = "auto"
    case jikong = "jikong"
    case jbd = "jbd"
    case ant = "ant"
    case daly = "daly"
    case tianpower = "tianpower"
    case yanyang = "yanyang"
    case lanbao = "lanbao"
    case luxing = "luxing"
    case lsd = "lsd"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "自动识别（推荐）"
        case .jikong: return "极空 BMS (JK)"
        case .jbd: return "嘉佰达 / 小象 (JBD)"
        case .ant: return "蚂蚁 BMS (ANT)"
        case .daly: return "达锂 / 百衡 (Daly)"
        case .tianpower: return "天邦达 (TianPower)"
        case .yanyang: return "彦阳 BMS (YYBMS)"
        case .lanbao: return "蓝宝计量板 (Lanbao)"
        case .luxing: return "陆行电量计 (LuXing)"
        case .lsd: return "里德计量器 (e管家)"
        }
    }

    public var shortBadge: String {
        switch self {
        case .auto: return "自动"
        case .jikong: return "极空"
        case .jbd: return "嘉佰达"
        case .ant: return "蚂蚁"
        case .daly: return "达锂"
        case .tianpower: return "天邦达"
        case .yanyang: return "彦阳"
        case .lanbao: return "蓝宝"
        case .luxing: return "陆行"
        case .lsd: return "里德"
        }
    }

    public var subtitle: String {
        switch self {
        case .auto: return "建链后自动探测极空 / 嘉佰达 / 蚂蚁 / 达锂 / 天邦达 / 彦阳 / 蓝宝 / 陆行 / 里德计量器协议（改蓝牙名亦可识别）"
        case .jikong: return "支持极空 JK02 24S 与 32S 主动均衡板（自动识别固件版本偏移）"
        case .jbd: return "支持嘉佰达 / 小象 / LLT Power / Overkill 保护板（兼容 0.01A/0.1A 量纲）"
        case .ant: return "自动读取新旧蚂蚁协议，支持 FFE0/FFE1、FFE2/FFE3、FFE4/FFE5 与 FFF0/FFF3-FFF4 备用通道"
        case .daly: return "自动兼容达锂/百衡 Modbus（0xD2 / 0x81）与经典 0xA5 三代协议"
        case .tianpower: return "支持天邦达（TP_*）智能锂电保护板"
        case .yanyang: return "支持武汉彦阳 YYBMS / Heltec 智能保护板（BLE Modbus RTU 只读协议）"
        case .lanbao: return "支持蓝宝（BLUEBABE）FA50 双表蓝牙计量模块（兼容中继 BMS 单体/压差，支持自定义匹配码）"
        case .luxing: return "支持陆行（EM2APP / EM02）蓝牙电量计（Modbus RTU 只读协议，兼容中继 BMS 单体与温度）"
        case .lsd: return "支持里德（LDEMO / LM2xxx）LSD 帧蓝牙计量器，适配极核 AE5 等车型（e管家 FF00 只读协议，兼容实时电压 / 电流 / SOC / 容量 / 温度）"
        }
    }

    public static var concreteKinds: [BMSKind] {
        [.jikong, .jbd, .ant, .daly, .tianpower, .yanyang, .lanbao, .luxing, .lsd]
    }
}

/// Persisted user configuration for independent Bluetooth Smart BMS / metering module telemetry.
public struct BMSConfig: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var kind: BMSKind
    public var deviceNameHint: String
    public var preferredDeviceID: String?
    public var pollIntervalSec: Double
    public var autoConnectOnStream: Bool
    public var usePowerFallbackWhenNoVehicleOrController: Bool
    public var invertCurrentDirection: Bool
    public var lanbaoMatchCode: String

    public static let `default` = BMSConfig()

    public init(
        enabled: Bool = false,
        kind: BMSKind = .auto,
        deviceNameHint: String = "",
        preferredDeviceID: String? = nil,
        pollIntervalSec: Double = 3.0,
        autoConnectOnStream: Bool = true,
        usePowerFallbackWhenNoVehicleOrController: Bool = true,
        invertCurrentDirection: Bool = false,
        lanbaoMatchCode: String = ""
    ) {
        self.enabled = enabled
        self.kind = kind
        self.deviceNameHint = deviceNameHint.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedID = preferredDeviceID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.preferredDeviceID = (cleanedID?.isEmpty == false) ? cleanedID : nil
        self.pollIntervalSec = min(max(pollIntervalSec, 1.5), 30.0)
        self.autoConnectOnStream = autoConnectOnStream
        self.usePowerFallbackWhenNoVehicleOrController = usePowerFallbackWhenNoVehicleOrController
        self.invertCurrentDirection = invertCurrentDirection
        self.lanbaoMatchCode = lanbaoMatchCode.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, kind, deviceNameHint, preferredDeviceID,
             pollIntervalSec, autoConnectOnStream, usePowerFallbackWhenNoVehicleOrController,
             invertCurrentDirection, lanbaoMatchCode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            enabled: try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false,
            kind: try c.decodeIfPresent(BMSKind.self, forKey: .kind) ?? .auto,
            deviceNameHint: try c.decodeIfPresent(String.self, forKey: .deviceNameHint) ?? "",
            preferredDeviceID: try c.decodeIfPresent(String.self, forKey: .preferredDeviceID),
            pollIntervalSec: try c.decodeIfPresent(Double.self, forKey: .pollIntervalSec) ?? 3.0,
            autoConnectOnStream: try c.decodeIfPresent(Bool.self, forKey: .autoConnectOnStream) ?? true,
            usePowerFallbackWhenNoVehicleOrController: try c.decodeIfPresent(Bool.self, forKey: .usePowerFallbackWhenNoVehicleOrController) ?? true,
            invertCurrentDirection: try c.decodeIfPresent(Bool.self, forKey: .invertCurrentDirection) ?? false,
            lanbaoMatchCode: try c.decodeIfPresent(String.self, forKey: .lanbaoMatchCode) ?? ""
        )
    }

    public var isDeviceConfigured: Bool {
        !deviceNameHint.isEmpty || preferredDeviceID != nil
    }

    public func normalized() -> BMSConfig {
        BMSConfig(
            enabled: enabled,
            kind: kind,
            deviceNameHint: deviceNameHint,
            preferredDeviceID: preferredDeviceID,
            pollIntervalSec: pollIntervalSec,
            autoConnectOnStream: autoConnectOnStream,
            usePowerFallbackWhenNoVehicleOrController: usePowerFallbackWhenNoVehicleOrController,
            invertCurrentDirection: invertCurrentDirection,
            lanbaoMatchCode: lanbaoMatchCode
        )
    }
}

/// Connection lifecycle state for an independent BLE BMS / metering module link.
public enum BMSConnectionState: Equatable, Sendable {
    case disconnected
    case scanning
    case connecting
    case connected(deviceName: String)
    case reconnecting(attempt: Int, reason: String)
    case error(message: String)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    public var isActive: Bool {
        switch self {
        case .scanning, .connecting, .connected, .reconnecting:
            return true
        case .disconnected, .error:
            return false
        }
    }

    public var statusText: String {
        switch self {
        case .disconnected: return "未连接"
        case .scanning: return "正在搜索附近 BMS / 计量模块…"
        case .connecting: return "正在连接 BMS / 计量模块…"
        case .connected(let name): return name.isEmpty ? "已连接" : "已连接（\(name)）"
        case .reconnecting(let attempt, let reason): return "重连中（第 \(attempt) 次：\(reason)）"
        case .error(let message): return message
        }
    }
}

/// Normalized live battery telemetry emitted by any smart BMS driver.
/// Electrical sign convention:
/// - `currentAmps`: positive = charging / regen, negative = discharging
/// - `dischargePowerWatts`: positive = motor drive draw, negative = regen / charging
public struct BMSTelemetry: Sendable, Equatable {
    public var socPercent: Int?
    public var packVoltageVolts: Double?
    public var currentAmps: Double?
    public var dischargePowerWatts: Double?
    public var peakPowerWatts: Double = 0.0
    public var peakRegenWatts: Double = 0.0
    public var remainingCapacityAh: Double?
    public var designCapacityAh: Double?
    public var cycleCount: Int?

    public var cellCount: Int?
    public var batteryChemistry: BatteryChemistry? = nil
    public var cellVoltagesVolts: [Double] = []
    public var minCellVolts: Double?
    public var maxCellVolts: Double?
    public var deltaCellMillivolts: Int?
    /// Unix seconds of the last measured cell frame, not the last telemetry refresh.
    public var cellDeltaSampleTimestamp: TimeInterval?

    public var temperaturesC: [Double] = []
    public var mosfetTempC: Double?

    public var chargeMosfetOn: Bool?
    public var dischargeMosfetOn: Bool?
    public var balancingActive: Bool?
    public var faultCode: UInt64 = 0
    public var faultSummary: String?

    public var detectedKind: BMSKind?
    public var detectedProtocolLabel: String?
    public var deviceModel: String?
    public var firmwareVersion: String?

    public var lastUpdatedAt: Date?
    public var lastUpdatedUptime: TimeInterval?
    /// Dedicated monotonic uptime stamped ONLY by frames that actually refresh voltage & current (power).
    /// Non-power frames (SOC, temperatures, cell voltages, status/faults) must NEVER advance this timestamp.
    public var powerUpdatedUptime: TimeInterval?
    /// Dedicated monotonic uptime stamped ONLY by frames that actually carry a valid SOC reading (even if value unchanged).
    public var socUpdatedUptime: TimeInterval?
    /// Dedicated monotonic uptime stamped ONLY by frames that actually carry a valid remaining capacity (Ah) reading.
    public var remainingCapacityUpdatedUptime: TimeInterval?
    /// True when `remainingCapacityAh` was derived from `designCapacityAh * socPercent / 100` rather than measured by hardware.
    public var isRemainingCapacityDerivedFromSoc: Bool = false
    /// Capture-time online BMS peripheral UUID bound atomically when this telemetry snapshot was produced.
    public var sourceDeviceUUID: String?
    /// Capture-time monotonic connection generation bound atomically when this telemetry snapshot was produced.
    public var connectionGeneration: UInt64?

    public init() {}

    private var hasAnyFieldLevelTimestamp: Bool {
        powerUpdatedUptime != nil || socUpdatedUptime != nil || remainingCapacityUpdatedUptime != nil
    }

    /// Authoritative monotonic uptime for `dischargePowerWatts` freshness.
    /// Uses dedicated `powerUpdatedUptime` whenever stamped by a driver (e.g. `YanyangBMSDriver`);
    /// falls back to `lastUpdatedUptime` only for legacy/direct callers that never stamp field-level uptimes.
    public var effectivePowerUpdatedUptime: TimeInterval? {
        if let powerUpdatedUptime {
            return powerUpdatedUptime
        }
        return (!hasAnyFieldLevelTimestamp && dischargePowerWatts != nil) ? lastUpdatedUptime : nil
    }

    /// Authoritative monotonic uptime for `socPercent` freshness (NAV-08).
    /// Never extended by unrelated pack/voltage/current/temperature frames once field-level timestamps are in use.
    public var effectiveSocUpdatedUptime: TimeInterval? {
        if let socUpdatedUptime {
            return socUpdatedUptime
        }
        return (!hasAnyFieldLevelTimestamp && socPercent != nil) ? lastUpdatedUptime : nil
    }

    /// Authoritative monotonic uptime for `remainingCapacityAh` freshness (NAV-08 / NAV-11).
    /// Never extended by unrelated pack/voltage/current/temperature frames once field-level timestamps are in use,
    /// and never treats SOC-derived capacity as independently measured Ah.
    public var effectiveRemainingCapacityUpdatedUptime: TimeInterval? {
        guard !isRemainingCapacityDerivedFromSoc else { return nil }
        if let remainingCapacityUpdatedUptime {
            return remainingCapacityUpdatedUptime
        }
        return (!hasAnyFieldLevelTimestamp && remainingCapacityAh != nil) ? lastUpdatedUptime : nil
    }

    public var hasValidBatteryData: Bool {
        socPercent != nil || (packVoltageVolts.map { $0 >= 10.0 && $0 <= 130.0 } ?? false)
    }

    /// Recomputes `dischargePowerWatts`, `minCellVolts`, `maxCellVolts`, and `deltaCellMillivolts`
    /// from raw fields whenever updated.
    public mutating func refreshDerivedMetrics() {
        if let v = packVoltageVolts, let i = currentAmps {
            let p = -(v * i)
            dischargePowerWatts = abs(p) < 0.05 ? 0.0 : p
        }
        if !cellVoltagesVolts.isEmpty {
            let valid = cellVoltagesVolts.filter { $0 > 0.5 && $0 < 5.5 }
            if let lo = valid.min(), let hi = valid.max() {
                minCellVolts = lo
                maxCellVolts = hi
                if deltaCellMillivolts == nil || deltaCellMillivolts == 0 {
                    deltaCellMillivolts = max(0, Int(((hi - lo) * 1000.0).rounded()))
                }
            }
        }
    }

    /// Returns a copy with `currentAmps` and `dischargePowerWatts` flipped when `invert == true`,
    /// without mutating raw driver telemetry or clobbering driver-provided cell voltage extremes.
    public func applyingCurrentPolarity(invert: Bool) -> BMSTelemetry {
        guard invert, let cur = currentAmps else { return self }
        var copy = self
        let flipped = (cur == 0.0) ? 0.0 : -cur
        copy.currentAmps = flipped
        if let v = copy.packVoltageVolts {
            let p = -(v * flipped)
            copy.dischargePowerWatts = abs(p) < 0.05 ? 0.0 : p
        }
        return copy
    }

    public mutating func clearLiveReadings() {
        socPercent = nil
        packVoltageVolts = nil
        currentAmps = nil
        dischargePowerWatts = nil
        peakPowerWatts = 0.0
        peakRegenWatts = 0.0
        remainingCapacityAh = nil
        designCapacityAh = nil
        cycleCount = nil
        cellCount = nil
        batteryChemistry = nil
        cellVoltagesVolts.removeAll()
        minCellVolts = nil
        maxCellVolts = nil
        deltaCellMillivolts = nil
        cellDeltaSampleTimestamp = nil
        temperaturesC.removeAll()
        mosfetTempC = nil
        chargeMosfetOn = nil
        dischargeMosfetOn = nil
        balancingActive = nil
        faultCode = 0
        faultSummary = nil
        lastUpdatedAt = nil
        lastUpdatedUptime = nil
        powerUpdatedUptime = nil
        socUpdatedUptime = nil
        remainingCapacityUpdatedUptime = nil
        isRemainingCapacityDerivedFromSoc = false
        sourceDeviceUUID = nil
        connectionGeneration = nil
    }
}

/// Atomic capture-time BMS update envelope binding telemetry, connection state, peripheral UUID,
/// and monotonic connection generation together so late MainActor/Combine deliveries can never
/// re-tag an old battery's sample with a newly connected battery's UUID (NAV-11C).
public struct BMSLiveUpdateEnvelope: Equatable, Sendable {
    public let telemetry: BMSTelemetry
    public let state: BMSConnectionState
    public let deviceUUID: String?
    public let connectionGeneration: UInt64
    public let capturedUptime: TimeInterval

    public init(
        telemetry: BMSTelemetry,
        state: BMSConnectionState,
        deviceUUID: String?,
        connectionGeneration: UInt64,
        capturedUptime: TimeInterval
    ) {
        self.telemetry = telemetry
        self.state = state
        self.deviceUUID = deviceUUID
        self.connectionGeneration = connectionGeneration
        self.capturedUptime = capturedUptime
    }
}

/// Unified BMS target matching policy shared between CoreBluetoothTransport and SmartBMSBLEClient (NAV-17).
/// - When a non-empty `configuredDeviceID` (UUID) is explicitly configured, ONLY that exact UUID may match
///   (case-insensitive); same-name devices with different UUIDs MUST NOT hijack or replace the target.
/// - When `configuredDeviceID` is nil/empty (first-time discovery), name-hint matching is permitted.
public enum BMSDeviceTargetMatcher {
    public static func normalizedUUID(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed.uppercased()
    }

    public static func matchesNameHint(_ candidateName: String?, targetHint: String?) -> Bool {
        guard let rawTarget = targetHint?.trimmingCharacters(in: .whitespacesAndNewlines), !rawTarget.isEmpty,
              let rawName = candidateName?.trimmingCharacters(in: .whitespacesAndNewlines), !rawName.isEmpty else {
            return false
        }
        let target = rawTarget.uppercased()
        let name = rawName.uppercased()
        return name == target || name.contains(target) || target.contains(name)
    }

    public static func matches(
        configuredDeviceID: String?,
        nameHint: String?,
        candidateDeviceID: String,
        candidateNames: [String?]
    ) -> Bool {
        if let expectedUUID = normalizedUUID(configuredDeviceID) {
            guard let actualUUID = normalizedUUID(candidateDeviceID) else { return false }
            return actualUUID == expectedUUID
        }
        for name in candidateNames {
            if matchesNameHint(name, targetHint: nameHint) {
                return true
            }
        }
        return false
    }
}

/// Discovered BMS BLE candidate preserving both advertisement local name and GAP peripheral name
/// across scan discovery, cached lookup, and lifecycle initiation (NAV-21 / NAV-24).
public struct BMSDiscoveredCandidate: Sendable, Equatable {
    public let peripheralKey: String
    public let advertisedName: String?
    public let peripheralName: String?

    public init(peripheralKey: String, advertisedName: String? = nil, peripheralName: String? = nil) {
        self.peripheralKey = peripheralKey
        let trimmedAdv = advertisedName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGap = peripheralName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.advertisedName = (trimmedAdv?.isEmpty == false) ? trimmedAdv : nil
        self.peripheralName = (trimmedGap?.isEmpty == false) ? trimmedGap : nil
    }

    public var candidateNames: [String?] {
        [advertisedName, peripheralName]
    }

    public var displayName: String {
        advertisedName ?? peripheralName ?? ""
    }

    /// Merges a newer split-packet observation field-by-field so a missing `advertisedName` or
    /// `peripheralName` in a subsequent packet never overwrites an existing valid name (NAV-24).
    public func merged(with newer: BMSDiscoveredCandidate) -> BMSDiscoveredCandidate {
        BMSDiscoveredCandidate(
            peripheralKey: peripheralKey,
            advertisedName: newer.advertisedName ?? advertisedName,
            peripheralName: newer.peripheralName ?? peripheralName
        )
    }
}

/// Per-peripheral cache merging split BLE advertisement and scan-response packets field-by-field (NAV-24).
public struct BMSDiscoveredCandidateCache: Sendable, Equatable {
    private var entries: [String: BMSDiscoveredCandidate] = [:]

    public init() {}

    private static func cacheKey(for peripheralKey: String) -> String {
        BMSDeviceTargetMatcher.normalizedUUID(peripheralKey) ?? peripheralKey
    }

    @discardableResult
    public mutating func upsert(
        peripheralKey: String,
        advertisedName: String? = nil,
        peripheralName: String? = nil
    ) -> BMSDiscoveredCandidate {
        let key = Self.cacheKey(for: peripheralKey)
        let incoming = BMSDiscoveredCandidate(
            peripheralKey: peripheralKey,
            advertisedName: advertisedName,
            peripheralName: peripheralName
        )
        let merged = entries[key]?.merged(with: incoming) ?? incoming
        if merged.advertisedName != nil || merged.peripheralName != nil {
            entries[key] = merged
        }
        return merged
    }

    public func candidate(for peripheralKey: String, livePeripheralName: String? = nil) -> BMSDiscoveredCandidate {
        let key = Self.cacheKey(for: peripheralKey)
        let live = BMSDiscoveredCandidate(
            peripheralKey: peripheralKey,
            advertisedName: nil,
            peripheralName: livePeripheralName
        )
        if let cached = entries[key] {
            return cached.merged(with: live)
        }
        return live
    }

    public mutating func removeAll() {
        entries.removeAll()
    }
}

/// Observable physical state of a CoreBluetooth `CBPeripheral` (NAV-19).
/// Mapped directly from `CBPeripheral.state` without fabricating application-layer tokens.
public enum BMSPhysicalPeripheralState: Sendable, Equatable {
    case disconnected
    case connecting
    case connected
    case disconnecting
    case unknown
}

/// Physical termination callback kind delivered by CoreBluetooth (NAV-19).
public enum BMSTerminationEventKind: Sendable, Equatable {
    case didDisconnect
    case didFailToConnect
}

/// Production BMS BLE connection lifecycle coordinator used directly by `CoreBluetoothTransport` (NAV-16 / NAV-17 / NAV-19 / NAV-20 / NAV-21).
/// Decouples:
/// 1. User connection request (`activeRequest`, identified by `attemptToken` + target UUID/name),
/// 2. Underlying physical peripheral link (`activeLink`, bound to its own `attemptToken`, `phase`,
///    `channelToken`, and `hasUnconfirmedPriorCancel` safety flag),
/// 3. In-flight cancelled links (`cancellingLinksByPeripheral`, FIFO per peripheral key with bounded
///    drain timeout retries) so late callbacks for a reused `CBPeripheral` instance NEVER inherit or
///    tear down a newer `attemptToken`,
/// 4. Serialized `deferredConnect` when reconnecting the same `CBPeripheral` before the prior cancel finishes,
/// 5. Intra-connection GATT channel switches (`channelToken`), decoupling physical link liveness from
///    multi-channel read fallback (ANT / dual-service BMS).
public struct BMSConnectionLifecycleCoordinator: Sendable, Equatable {
    public static let maxCancelDrainRetries: Int = 2

    public enum LinkPhase: Sendable, Equatable {
        case connecting
        case connected
        case ready
    }

    public struct ActiveRequest: Sendable, Equatable {
        public let attemptToken: UInt64
        public let targetDeviceID: String?
        public let nameHint: String
    }

    public struct ActiveLink: Sendable, Equatable {
        public let attemptToken: UInt64
        public let peripheralKey: String
        public var phase: LinkPhase
        public var channelToken: UInt64
        /// True when this link started after a prior cancel drain timed out with `observedPhysicalState == .disconnected`.
        /// Used conservatively with observable `CBPeripheral.state` and callback kind to absorb a late prior
        /// disconnect/fail without ever swallowing a real disconnect of this link.
        public var hasUnconfirmedPriorCancel: Bool
        /// All GATT notify characteristic keys (`normalizedService|normalizedNotify`) already used on this
        /// physical connection (NAV-26). Cleared automatically when a new physical connection starts.
        public var usedNotifyKeys: Set<String>

        public init(
            attemptToken: UInt64,
            peripheralKey: String,
            phase: LinkPhase,
            channelToken: UInt64,
            hasUnconfirmedPriorCancel: Bool,
            usedNotifyKeys: Set<String> = []
        ) {
            self.attemptToken = attemptToken
            self.peripheralKey = peripheralKey
            self.phase = phase
            self.channelToken = channelToken
            self.hasUnconfirmedPriorCancel = hasUnconfirmedPriorCancel
            self.usedNotifyKeys = usedNotifyKeys
        }
    }

    public struct CancellingLink: Sendable, Equatable {
        public let attemptToken: UInt64
        public var drainTimeoutCount: Int

        public init(attemptToken: UInt64, drainTimeoutCount: Int = 0) {
            self.attemptToken = attemptToken
            self.drainTimeoutCount = drainTimeoutCount
        }
    }

    public struct DeferredConnect: Sendable, Equatable {
        public let attemptToken: UInt64
        public let peripheralKey: String
        public let isSavedUUIDAttempt: Bool
    }

    public enum BeginRequestAction: Sendable, Equatable {
        case none
        case cancelPeripheral(peripheralKey: String, cancelledToken: UInt64)
    }

    public enum InitiateAction: Sendable, Equatable {
        case rejectTargetMismatch
        case ignoreNoActiveRequest
        case deferUntilCancelDrains(peripheralKey: String, attemptToken: UInt64)
        case connectNow(peripheralKey: String, attemptToken: UInt64)
    }

    public enum DidConnectAction: Sendable, Equatable {
        case proceedDiscoverServices(attemptToken: UInt64, channelToken: UInt64)
        case ignoreDuplicateOrStale
        case cancelUnexpectedPeripheral(peripheralKey: String)
    }

    public enum ChannelSwitchAction: Sendable, Equatable {
        case switched(attemptToken: UInt64, channelToken: UInt64)
        case reconnectRequired(peripheralKey: String, attemptToken: UInt64)
        case ignoreStale
    }

    public enum ChannelReadyAction: Sendable, Equatable {
        case emitConnected(attemptToken: UInt64, channelToken: UInt64)
        case ignoreStale
    }

    public enum NotificationAction: Sendable, Equatable {
        case emitNotification(attemptToken: UInt64)
        case ignoreStale
    }

    public enum TerminationAction: Sendable, Equatable {
        case ignoredStaleCancel(cancelledToken: UInt64)
        case startDeferredConnect(peripheralKey: String, attemptToken: UInt64, isSavedUUIDAttempt: Bool)
        case reissueConnectAfterLateCancel(peripheralKey: String, attemptToken: UInt64)
        case retryCancel(peripheralKey: String)
        case abortDeferredDueToStuckCancel(peripheralKey: String, attemptToken: UInt64)
        case emitDisconnected(attemptToken: UInt64)
        case ignoreUnknown
    }

    public private(set) var activeRequest: ActiveRequest?
    public private(set) var activeLink: ActiveLink?
    public private(set) var cancellingLinksByPeripheral: [String: [CancellingLink]] = [:]
    public private(set) var unconfirmedPriorCancelsByPeripheral: [String: Int] = [:]
    public private(set) var deferredConnect: DeferredConnect?
    /// Channel signatures already attempted during the current connection request (`attemptToken`).
    /// Preserved across `.reconnectRequired` physical reconnects (NAV-23 / NAV-26) and cleared on
    /// new request (`beginRequest`), explicit disconnect (`cancelAll`), or Bluetooth unavailable.
    public private(set) var triedChannelSignatures: Set<String> = []

    public init() {}

    public static func channelSignature(serviceUUID: String?, writeUUID: String?, notifyUUID: String) -> String {
        "\(BMSChecksum.normalizeUUID(serviceUUID ?? ""))|\(BMSChecksum.normalizeUUID(writeUUID ?? ""))|\(BMSChecksum.normalizeUUID(notifyUUID))"
    }

    public static func notifyCharacteristicKey(serviceUUID: String?, notifyUUID: String) -> String {
        "\(BMSChecksum.normalizeUUID(serviceUUID ?? ""))|\(BMSChecksum.normalizeUUID(notifyUUID))"
    }

    public func hasTriedChannelSignature(_ signature: String) -> Bool {
        triedChannelSignatures.contains(signature)
    }

    public mutating func recordTriedChannelSignature(_ signature: String) {
        let trimmed = signature.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        triedChannelSignatures.insert(trimmed)
    }

    public func isActivePeripheral(_ peripheralKey: String) -> Bool {
        activeLink?.peripheralKey == peripheralKey
    }

    public func isReadyPeripheral(_ peripheralKey: String) -> Bool {
        activeLink?.peripheralKey == peripheralKey && activeLink?.phase == .ready
    }

    public func hasPendingCancel(for peripheralKey: String) -> Bool {
        !(cancellingLinksByPeripheral[peripheralKey]?.isEmpty ?? true)
    }

    public func hasUnconfirmedPriorCancel(for peripheralKey: String) -> Bool {
        (unconfirmedPriorCancelsByPeripheral[peripheralKey] ?? 0) > 0
    }

    private mutating func decrementUnconfirmedPriorCancel(for peripheralKey: String) -> Bool {
        guard let count = unconfirmedPriorCancelsByPeripheral[peripheralKey], count > 0 else {
            return false
        }
        if count <= 1 {
            unconfirmedPriorCancelsByPeripheral.removeValue(forKey: peripheralKey)
        } else {
            unconfirmedPriorCancelsByPeripheral[peripheralKey] = count - 1
        }
        return true
    }

    private mutating func consumeOneUnconfirmedPriorCancel(for peripheralKey: String, link: inout ActiveLink) {
        _ = decrementUnconfirmedPriorCancel(for: peripheralKey)
        link.hasUnconfirmedPriorCancel = hasUnconfirmedPriorCancel(for: peripheralKey)
    }

    /// Registers a brand-new connection request (`attemptToken`).
    /// Any previously active link is transitioned into `cancellingLinksByPeripheral` so its late
    /// disconnect/fail callbacks are absorbed without ever touching the new request or token.
    public mutating func beginRequest(
        attemptToken: UInt64,
        targetDeviceID: String?,
        nameHint: String
    ) -> BeginRequestAction {
        let cleanedID = BMSDeviceTargetMatcher.normalizedUUID(targetDeviceID)
        let cleanedHint = nameHint.trimmingCharacters(in: .whitespacesAndNewlines)
        activeRequest = ActiveRequest(
            attemptToken: attemptToken,
            targetDeviceID: cleanedID,
            nameHint: cleanedHint
        )
        deferredConnect = nil
        triedChannelSignatures.removeAll()
        if let existing = activeLink {
            activeLink = nil
            cancellingLinksByPeripheral[existing.peripheralKey, default: []].append(
                CancellingLink(attemptToken: existing.attemptToken)
            )
            return .cancelPeripheral(peripheralKey: existing.peripheralKey, cancelledToken: existing.attemptToken)
        }
        return .none
    }

    /// Cancels all active/pending BMS connection intent (explicit `disconnect()`).
    public mutating func cancelAll() -> BeginRequestAction {
        activeRequest = nil
        deferredConnect = nil
        triedChannelSignatures.removeAll()
        if let existing = activeLink {
            activeLink = nil
            cancellingLinksByPeripheral[existing.peripheralKey, default: []].append(
                CancellingLink(attemptToken: existing.attemptToken)
            )
            return .cancelPeripheral(peripheralKey: existing.peripheralKey, cancelledToken: existing.attemptToken)
        }
        return .none
    }

    /// Evaluates a discovered BMS candidate (preserving both advertised and GAP names) and attempts
    /// to initiate a physical connection for the currently active request (NAV-21).
    public mutating func initiateCandidate(
        _ candidate: BMSDiscoveredCandidate,
        isSavedUUIDAttempt: Bool
    ) -> InitiateAction {
        initiatePeripheral(
            peripheralKey: candidate.peripheralKey,
            candidateNames: candidate.candidateNames,
            isSavedUUIDAttempt: isSavedUUIDAttempt
        )
    }

    /// Attempts to start a physical BLE connection to `peripheralKey` (`peripheral.identifier.uuidString`)
    /// for the currently active request. Serializes same-peripheral reconnects while a prior cancel is draining.
    public mutating func initiatePeripheral(
        peripheralKey: String,
        candidateNames: [String?],
        isSavedUUIDAttempt: Bool
    ) -> InitiateAction {
        guard let req = activeRequest else {
            return .ignoreNoActiveRequest
        }
        guard BMSDeviceTargetMatcher.matches(
            configuredDeviceID: req.targetDeviceID,
            nameHint: req.nameHint,
            candidateDeviceID: peripheralKey,
            candidateNames: candidateNames
        ) else {
            return .rejectTargetMismatch
        }
        if hasPendingCancel(for: peripheralKey) {
            deferredConnect = DeferredConnect(
                attemptToken: req.attemptToken,
                peripheralKey: peripheralKey,
                isSavedUUIDAttempt: isSavedUUIDAttempt
            )
            return .deferUntilCancelDrains(peripheralKey: peripheralKey, attemptToken: req.attemptToken)
        }
        deferredConnect = nil
        activeLink = ActiveLink(
            attemptToken: req.attemptToken,
            peripheralKey: peripheralKey,
            phase: .connecting,
            channelToken: 1,
            hasUnconfirmedPriorCancel: hasUnconfirmedPriorCancel(for: peripheralKey)
        )
        return .connectNow(peripheralKey: peripheralKey, attemptToken: req.attemptToken)
    }

    /// Handles `centralManager(_:didConnect:)` for `peripheralKey`.
    public mutating func handleDidConnect(peripheralKey: String) -> DidConnectAction {
        if let link = activeLink,
           link.peripheralKey == peripheralKey,
           (link.phase == .connected || link.phase == .ready),
           activeRequest?.attemptToken == link.attemptToken {
            // Stale or duplicate didConnect while this same peripheral is already connected/ready:
            // ignore without cancelling the active physical link.
            return .ignoreDuplicateOrStale
        }
        guard var link = activeLink,
              link.peripheralKey == peripheralKey,
              link.phase == .connecting,
              activeRequest?.attemptToken == link.attemptToken else {
            return .cancelUnexpectedPeripheral(peripheralKey: peripheralKey)
        }
        link.phase = .connected
        activeLink = link
        return .proceedDiscoverServices(attemptToken: link.attemptToken, channelToken: link.channelToken)
    }

    /// Transitions an already-connected physical link to a new candidate GATT channel (NAV-20 / NAV-23 / NAV-26).
    /// - Records every notify characteristic key (`normalizedService|normalizedNotify`) used on this physical
    ///   connection in `activeLink.usedNotifyKeys`.
    /// - When `nextNotifyKey` reuses ANY previously used notify characteristic on the same physical link
    ///   (adjacent OR non-adjacent, e.g. ANT FFF0 `FFF2/FFF1 -> FFF1/FFF2 -> FFF1/FFF1`), OR when
    ///   `sharesNotifyCharacteristic == true`, CoreBluetooth cannot distinguish a late prior-channel response
    ///   arriving on the same `CBCharacteristic`. The coordinator tears down and schedules a serialized
    ///   reconnect under the same `attemptToken` (clearing `usedNotifyKeys` on the new physical link while
    ///   preserving `triedChannelSignatures`) to establish a real transport isolation boundary.
    public mutating func beginChannelSwitch(
        peripheralKey: String,
        nextNotifyKey: String? = nil,
        sharesNotifyCharacteristic: Bool = false
    ) -> ChannelSwitchAction {
        guard var link = activeLink,
              link.peripheralKey == peripheralKey,
              (link.phase == .connected || link.phase == .ready),
              activeRequest?.attemptToken == link.attemptToken else {
            return .ignoreStale
        }
        let normalizedNextNotifyKey: String? = nextNotifyKey.flatMap {
            let trimmed = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        let reusesPriorNotify = sharesNotifyCharacteristic
            || (normalizedNextNotifyKey != nil && link.usedNotifyKeys.contains(normalizedNextNotifyKey!))
        if reusesPriorNotify {
            activeLink = nil
            cancellingLinksByPeripheral[peripheralKey, default: []].append(
                CancellingLink(attemptToken: link.attemptToken)
            )
            deferredConnect = DeferredConnect(
                attemptToken: link.attemptToken,
                peripheralKey: peripheralKey,
                isSavedUUIDAttempt: true
            )
            return .reconnectRequired(peripheralKey: peripheralKey, attemptToken: link.attemptToken)
        }
        if let key = normalizedNextNotifyKey {
            link.usedNotifyKeys.insert(key)
        }
        link.phase = .connected
        link.channelToken &+= 1
        activeLink = link
        return .switched(attemptToken: link.attemptToken, channelToken: link.channelToken)
    }

    /// Handles GATT notify channel readiness for `peripheralKey` and optional `channelToken`.
    /// Only accepts `.connected` phase and matching `channelToken`; never accepts duplicate ready in `.ready`.
    public mutating func handleChannelReady(
        peripheralKey: String,
        channelToken: UInt64? = nil
    ) -> ChannelReadyAction {
        guard var link = activeLink,
              link.peripheralKey == peripheralKey,
              link.phase == .connected,
              activeRequest?.attemptToken == link.attemptToken else {
            return .ignoreStale
        }
        if let expectedChannel = channelToken, expectedChannel != link.channelToken {
            return .ignoreStale
        }
        link.phase = .ready
        activeLink = link
        return .emitConnected(attemptToken: link.attemptToken, channelToken: link.channelToken)
    }

    /// Handles incoming GATT notification chunk for `peripheralKey` and optional `channelToken`.
    public func handleNotification(
        peripheralKey: String,
        channelToken: UInt64? = nil
    ) -> NotificationAction {
        guard let link = activeLink,
              link.peripheralKey == peripheralKey,
              link.phase == .ready,
              activeRequest?.attemptToken == link.attemptToken else {
            return .ignoreStale
        }
        if let expectedChannel = channelToken, expectedChannel != link.channelToken {
            return .ignoreStale
        }
        return .emitNotification(attemptToken: link.attemptToken)
    }

    /// Handles `didDisconnectPeripheral` or `didFailToConnect` for `peripheralKey` using observable
    /// `CBPeripheral.state` (`observedPhysicalState`) and callback `kind` (NAV-16 / NAV-19 / NAV-22 / NAV-25).
    public mutating func handleTermination(
        peripheralKey: String,
        kind: BMSTerminationEventKind = .didDisconnect,
        observedPhysicalState: BMSPhysicalPeripheralState = .disconnected
    ) -> TerminationAction {
        if var pending = cancellingLinksByPeripheral[peripheralKey], !pending.isEmpty {
            // NAV-25: While the physical peripheral is NOT yet `.disconnected` (e.g. `.disconnecting`,
            // `.connected`, `.connecting`), a termination callback CANNOT prove that the current
            // cancellation has completed. Never pop `pending` or release `deferredConnect` prematurely:
            // consume an unconfirmed prior cancel record if present and keep waiting for the true
            // `.disconnected` termination (or bounded drain timeout).
            if observedPhysicalState != .disconnected {
                _ = decrementUnconfirmedPriorCancel(for: peripheralKey)
                return .ignoredStaleCancel(cancelledToken: 0)
            }
            let cancelled = pending.removeFirst()
            if pending.isEmpty {
                cancellingLinksByPeripheral.removeValue(forKey: peripheralKey)
            } else {
                cancellingLinksByPeripheral[peripheralKey] = pending
            }
            if pending.isEmpty,
               let deferred = deferredConnect,
               deferred.peripheralKey == peripheralKey,
               deferred.attemptToken == activeRequest?.attemptToken,
               activeLink == nil {
                deferredConnect = nil
                activeLink = ActiveLink(
                    attemptToken: deferred.attemptToken,
                    peripheralKey: deferred.peripheralKey,
                    phase: .connecting,
                    channelToken: 1,
                    hasUnconfirmedPriorCancel: hasUnconfirmedPriorCancel(for: deferred.peripheralKey)
                )
                return .startDeferredConnect(
                    peripheralKey: deferred.peripheralKey,
                    attemptToken: deferred.attemptToken,
                    isSavedUUIDAttempt: deferred.isSavedUUIDAttempt
                )
            }
            return .ignoredStaleCancel(cancelledToken: cancelled.attemptToken)
        }

        guard var link = activeLink, link.peripheralKey == peripheralKey else {
            if decrementUnconfirmedPriorCancel(for: peripheralKey) {
                return .ignoredStaleCancel(cancelledToken: 0)
            }
            return .ignoreUnknown
        }

        // NAV-19 / NAV-22: Physical-state & callback-kind invariants when distinguishing late prior events
        // from real termination of `activeLink`:
        // 1. A link already in `.connected` or `.ready` CANNOT legitimately emit `didFailToConnect`.
        if kind == .didFailToConnect && (link.phase == .connected || link.phase == .ready) {
            if link.hasUnconfirmedPriorCancel || hasUnconfirmedPriorCancel(for: peripheralKey) {
                consumeOneUnconfirmedPriorCancel(for: peripheralKey, link: &link)
                activeLink = link
            }
            return .ignoredStaleCancel(cancelledToken: 0)
        }

        // 2. If `activeLink` has unconfirmed prior cancel(s) (either from a deferred connect or a later
        //    ordinary reconnect after an earlier cancel-drain timeout), use observable `CBPeripheral.state`
        //    so we neither misattribute a late prior callback to the new attemptToken nor swallow a
        //    genuine disconnect when the physical link is gone.
        if link.hasUnconfirmedPriorCancel || hasUnconfirmedPriorCancel(for: peripheralKey) {
            switch link.phase {
            case .connecting:
                consumeOneUnconfirmedPriorCancel(for: peripheralKey, link: &link)
                activeLink = link
                if observedPhysicalState == .connecting || observedPhysicalState == .connected {
                    // Underlying peripheral is still connecting/connected for the new attempt;
                    // this callback is strictly a late acknowledgement from the prior cancelled attempt.
                    return .ignoredStaleCancel(cancelledToken: 0)
                }
                // Observable physical state is disconnected: re-issue connect once under the same
                // active attempt without falsely emitting a disconnect or stalling forever.
                return .reissueConnectAfterLateCancel(
                    peripheralKey: link.peripheralKey,
                    attemptToken: link.attemptToken
                )

            case .connected, .ready:
                if observedPhysicalState == .connected {
                    // Physical link is still live -> late didDisconnect from prior cancelled session.
                    consumeOneUnconfirmedPriorCancel(for: peripheralKey, link: &link)
                    activeLink = link
                    return .ignoredStaleCancel(cancelledToken: 0)
                }
                // Physical link is actually disconnected -> genuine disconnect of activeLink;
                // never swallow it even if the old cancel callback never arrived.
                activeLink = nil
                return .emitDisconnected(attemptToken: link.attemptToken)
            }
        }

        activeLink = nil
        return .emitDisconnected(attemptToken: link.attemptToken)
    }

    /// Safety timeout when CoreBluetooth has not yet delivered a disconnect callback for a cancelled peripheral (NAV-19 / NAV-22).
    /// NEVER treats timeout alone as proof that the physical link ended:
    /// - If `observedPhysicalState != .disconnected`, retries cancel up to `maxCancelDrainRetries`, then fails the
    ///   deferred attempt safely instead of launching an overlapping link on a still-live peripheral.
    /// - Only when `observedPhysicalState == .disconnected` clears the pending cancel queue and records
    ///   `unconfirmedPriorCancelsByPeripheral[peripheralKey]` so BOTH an immediate `deferredConnect` AND any
    ///   subsequent ordinary reconnect inherit isolation against late prior callbacks.
    public mutating func handleCancelDrainTimeout(
        peripheralKey: String,
        observedPhysicalState: BMSPhysicalPeripheralState = .disconnected
    ) -> TerminationAction {
        guard var pending = cancellingLinksByPeripheral[peripheralKey], !pending.isEmpty else {
            return .ignoreUnknown
        }

        if observedPhysicalState != .disconnected {
            var head = pending[0]
            head.drainTimeoutCount += 1
            pending[0] = head
            cancellingLinksByPeripheral[peripheralKey] = pending

            if head.drainTimeoutCount <= Self.maxCancelDrainRetries {
                return .retryCancel(peripheralKey: peripheralKey)
            }
            // Bounded retry exhausted while physical link is still not disconnected:
            // abort deferred attempt so upper layer backs off cleanly instead of deadlocking or overlapping.
            if let deferred = deferredConnect,
               deferred.peripheralKey == peripheralKey,
               deferred.attemptToken == activeRequest?.attemptToken {
                deferredConnect = nil
                return .abortDeferredDueToStuckCancel(
                    peripheralKey: peripheralKey,
                    attemptToken: deferred.attemptToken
                )
            }
            return .ignoreUnknown
        }

        // Physical state is confirmed `.disconnected`: record unconfirmed prior cancel count per peripheral
        // before clearing pending cancel queue so delayed reconnects also inherit stale-callback isolation.
        unconfirmedPriorCancelsByPeripheral[peripheralKey, default: 0] += pending.count
        cancellingLinksByPeripheral.removeValue(forKey: peripheralKey)
        if let deferred = deferredConnect,
           deferred.peripheralKey == peripheralKey,
           deferred.attemptToken == activeRequest?.attemptToken,
           activeLink == nil {
            deferredConnect = nil
            activeLink = ActiveLink(
                attemptToken: deferred.attemptToken,
                peripheralKey: deferred.peripheralKey,
                phase: .connecting,
                channelToken: 1,
                hasUnconfirmedPriorCancel: hasUnconfirmedPriorCancel(for: deferred.peripheralKey)
            )
            return .startDeferredConnect(
                peripheralKey: deferred.peripheralKey,
                attemptToken: deferred.attemptToken,
                isSavedUUIDAttempt: deferred.isSavedUUIDAttempt
            )
        }
        return .ignoreUnknown
    }

    /// Handles Bluetooth poweredOff / unauthorized / resetting: clears all pending cancel queues,
    /// unconfirmed prior cancel evidence, tried channel signatures, and active links while preserving
    /// `activeRequest` so `.poweredOn` can resume.
    public mutating func handleBluetoothUnavailable() -> UInt64? {
        cancellingLinksByPeripheral.removeAll()
        unconfirmedPriorCancelsByPeripheral.removeAll()
        triedChannelSignatures.removeAll()
        deferredConnect = nil
        if let link = activeLink {
            activeLink = nil
            return link.attemptToken
        }
        return activeRequest?.attemptToken
    }
}

/// A request and notification endpoint belonging to a single GATT service.
public struct BMSBLEChannel: Equatable, Sendable {
    public let service: String
    public let write: String
    public let notify: String
}

public struct BMSBLECharacteristic: Sendable {
    public let uuid: String
    public let canWrite: Bool
    public let canNotify: Bool

    public init(uuid: String, canWrite: Bool, canNotify: Bool) {
        self.uuid = uuid
        self.canWrite = canWrite
        self.canNotify = canNotify
    }
}

public struct BMSBLEEndpoints: Equatable, Sendable {
    public let write: Int?
    public let notify: Int
}

/// Declarative GATT profile used to discover and bind a BMS BLE peripheral.
public struct BMSBLEProfile: Sendable, Equatable {
    public let preferredServiceUUIDs: [String]
    public let fallbackServiceUUIDs: [String]
    public let preferredNotifyUUIDs: [String]
    public let preferredWriteUUIDs: [String]
    public let nameHintPrefixes: [String]
    public let manufacturerIDs: [UInt16]
    public let skipMtuRequest: Bool
    public let allowAnyNotifyCharacteristicFallback: Bool
    public let additionalChannels: [BMSBLEChannel]

    public init(
        preferredServiceUUIDs: [String],
        fallbackServiceUUIDs: [String] = [],
        preferredNotifyUUIDs: [String],
        preferredWriteUUIDs: [String],
        nameHintPrefixes: [String] = [],
        manufacturerIDs: [UInt16] = [],
        skipMtuRequest: Bool = true,
        allowAnyNotifyCharacteristicFallback: Bool = true,
        additionalChannels: [BMSBLEChannel] = []
    ) {
        self.preferredServiceUUIDs = preferredServiceUUIDs
        self.fallbackServiceUUIDs = fallbackServiceUUIDs
        self.preferredNotifyUUIDs = preferredNotifyUUIDs
        self.preferredWriteUUIDs = preferredWriteUUIDs
        self.nameHintPrefixes = nameHintPrefixes
        self.manufacturerIDs = manufacturerIDs
        self.skipMtuRequest = skipMtuRequest
        self.allowAnyNotifyCharacteristicFallback = allowAnyNotifyCharacteristicFallback
        self.additionalChannels = additionalChannels
    }

    public var allCandidateServiceUUIDs: [String] {
        var services = preferredServiceUUIDs + fallbackServiceUUIDs
        for channel in additionalChannels where !services.contains(where: { BMSChecksum.uuidMatches($0, expected: channel.service) }) {
            services.append(channel.service)
        }
        return services
    }

    /// Keep the characteristic handles distinct even when an adapter uses the same UUID twice.
    public func endpoints(forService service: String, characteristics: [BMSBLECharacteristic]) -> [BMSBLEEndpoints] {
        func index(_ uuid: String, supporting property: KeyPath<BMSBLECharacteristic, Bool>) -> Int? {
            characteristics.firstIndex { $0[keyPath: property] && BMSChecksum.uuidMatches($0.uuid, expected: uuid) }
        }
        let primaryService = (preferredServiceUUIDs + fallbackServiceUUIDs).contains { BMSChecksum.uuidMatches(service, expected: $0) }
        let preferredNotify = preferredNotifyUUIDs.lazy.compactMap { index($0, supporting: \.canNotify) }.first
        let preferredWrite = preferredWriteUUIDs.lazy.compactMap { index($0, supporting: \.canWrite) }.first
        var matches: [BMSBLEEndpoints] = []
        if primaryService, let preferredNotify, let preferredWrite {
            matches.append(.init(write: preferredWrite, notify: preferredNotify))
        }

        let channels = additionalChannels.filter { BMSChecksum.uuidMatches(service, expected: $0.service) }
        for channel in channels {
            if let write = index(channel.write, supporting: \.canWrite),
               let notify = index(channel.notify, supporting: \.canNotify) {
                let pair = BMSBLEEndpoints(write: write, notify: notify)
                if !matches.contains(pair) { matches.append(pair) }
            }
        }
        if !matches.isEmpty || !primaryService { return matches }

        // Preserve the existing generic fallback without borrowing an endpoint from a partial ANT pair
        // or standard GATT infrastructure characteristics (2A05 Service Changed / 2B29 Client Features).
        let legacyIndices = characteristics.indices.filter { i in
            !channels.contains { BMSChecksum.uuidMatches(characteristics[i].uuid, expected: $0.write) ||
                BMSChecksum.uuidMatches(characteristics[i].uuid, expected: $0.notify) }
        }
        let fallbackNotify = legacyIndices.first {
            characteristics[$0].canNotify && !BMSChecksum.uuidMatches(characteristics[$0].uuid, expected: "2A05")
        }
        let duplexWrite = preferredWrite.flatMap { characteristics[$0].canNotify ? $0 : nil }
        guard let notify = preferredNotify ?? (allowAnyNotifyCharacteristicFallback ? (fallbackNotify ?? duplexWrite) : nil) else { return [] }
        let write = preferredWrite ?? (
            characteristics[notify].canWrite
                ? notify
                : legacyIndices.first {
                    characteristics[$0].canWrite && !BMSChecksum.uuidMatches(characteristics[$0].uuid, expected: "2B29")
                }
        )
        return [.init(write: write, notify: notify)]
    }
}

/// Independent BLE transport channel dedicated to the smart BMS slot so it stays online
/// simultaneously alongside Ninebot vehicle NUS BLE and external motor controller BLE.
public protocol BMSBLETransport: AnyObject {
    var adapterState: BLEAdapterState { get }
    var onDiscoveredDevice: ((BLEDiscoveredDevice) -> Void)? { get set }
    /// Invoked once notify/write GATT characteristics are ready.
    /// Parameters: `(deviceName, deviceID, activeServiceUUID)`
    var onConnected: ((String, String, String?) -> Void)? { get set }
    var onDisconnected: ((String?) -> Void)? { get set }
    var onNotification: ((Data) -> Void)? { get set }
    var onLog: ((String) -> Void)? { get set }

    /// Attempt-token-bound transport callbacks (NAV-14) preserving the originating connection request identity
    /// before events enter asynchronous client queues.
    var onConnectedAttempt: ((UInt64, String, String, String?) -> Void)? { get set }
    var onDisconnectedAttempt: ((UInt64, String?) -> Void)? { get set }
    var onNotificationAttempt: ((UInt64, Data) -> Void)? { get set }

    func startScan()
    func stopScan()
    func connect(deviceID: String?, nameHint: String, profile: BMSBLEProfile)
    func connect(deviceID: String?, nameHint: String, profile: BMSBLEProfile, attemptToken: UInt64)
    func disconnect()
    func write(_ data: Data, preferWithResponse: Bool)
    /// Starts the next endpoint on the same connection. Readiness is reported via onConnected.
    func tryNextReadChannel() -> Bool
}

public extension BMSBLETransport {
    var onConnectedAttempt: ((UInt64, String, String, String?) -> Void)? {
        get { nil }
        set {}
    }
    var onDisconnectedAttempt: ((UInt64, String?) -> Void)? {
        get { nil }
        set {}
    }
    var onNotificationAttempt: ((UInt64, Data) -> Void)? {
        get { nil }
        set {}
    }
    func connect(deviceID: String?, nameHint: String, profile: BMSBLEProfile, attemptToken: UInt64) {
        connect(deviceID: deviceID, nameHint: nameHint, profile: profile)
    }
    func tryNextReadChannel() -> Bool { false }
}

/// Deterministic offline mock transport for BMS driver/client unit testing and read-only auditing.
public final class MockBMSBLETransport: BMSBLETransport {
    public var adapterState: BLEAdapterState = .poweredOn
    public var onDiscoveredDevice: ((BLEDiscoveredDevice) -> Void)?
    public var onConnected: ((String, String, String?) -> Void)?
    public var onDisconnected: ((String?) -> Void)?
    public var onNotification: ((Data) -> Void)?
    public var onLog: ((String) -> Void)?
    public var onConnectedAttempt: ((UInt64, String, String, String?) -> Void)?
    public var onDisconnectedAttempt: ((UInt64, String?) -> Void)?
    public var onNotificationAttempt: ((UInt64, Data) -> Void)?

    private let lock = NSLock()
    public private(set) var writtenFrames: [Data] = []
    public private(set) var writtenModes: [Bool] = [] // preferWithResponse flags
    public private(set) var connectCount: Int = 0
    public private(set) var disconnectCount: Int = 0
    public private(set) var isConnected: Bool = false
    public private(set) var lastConnectedProfile: BMSBLEProfile?
    public private(set) var lastAttemptToken: UInt64 = 0
    public var simulatedDeviceName: String = "JK-BMS-72V"
    public var simulatedDeviceID: String = "MOCK-BMS-01"
    public var simulatedServiceUUID: String? = "FFE0"
    public var onWriteHook: ((Data, Bool) -> Void)?
    public var onTryNextReadChannel: (() -> Bool)?

    public init() {}

    public func startScan() {}
    public func stopScan() {}

    public func connect(deviceID: String?, nameHint: String, profile: BMSBLEProfile) {
        connect(deviceID: deviceID, nameHint: nameHint, profile: profile, attemptToken: 0)
    }

    public func connect(deviceID: String?, nameHint: String, profile: BMSBLEProfile, attemptToken: UInt64) {
        let (devName, devID, svcUUID): (String, String, String?) = lock.withLock {
            connectCount += 1
            isConnected = true
            lastConnectedProfile = profile
            lastAttemptToken = attemptToken
            return (
                nameHint.isEmpty ? simulatedDeviceName : nameHint,
                deviceID ?? simulatedDeviceID,
                simulatedServiceUUID
            )
        }
        if let cb = onConnectedAttempt, attemptToken != 0 {
            cb(attemptToken, devName, devID, svcUUID)
        } else {
            onConnected?(devName, devID, svcUUID)
        }
    }

    public func disconnect() {
        let (wasConnected, token): (Bool, UInt64) = lock.withLock {
            let prev = isConnected
            let tok = lastAttemptToken
            isConnected = false
            disconnectCount += 1
            return (prev, tok)
        }
        if wasConnected {
            if let cb = onDisconnectedAttempt, token != 0 {
                cb(token, "主动断开")
            } else {
                onDisconnected?("主动断开")
            }
        }
    }

    public func write(_ data: Data, preferWithResponse: Bool) {
        lock.withLock {
            writtenFrames.append(data)
            writtenModes.append(preferWithResponse)
        }
        onWriteHook?(data, preferWithResponse)
    }

    public func tryNextReadChannel() -> Bool { onTryNextReadChannel?() ?? false }

    public func simulateNotification(_ chunk: Data) {
        onNotification?(chunk)
    }

    public func simulateUnexpectedDisconnect(reason: String = "模拟 BMS 断链") {
        lock.withLock { isConnected = false }
        onDisconnected?(reason)
    }

    public func clearRecordedWrites() {
        lock.withLock {
            writtenFrames.removeAll()
            writtenModes.removeAll()
        }
    }
}

/// Shared pure-Swift checksum & binary helpers for all BMS protocols.
public enum BMSChecksum {
    /// Reflected LSB-first CRC-16 with configurable polynomial (init `0xFFFF`).
    /// Standard Modbus uses `0xA001`; Lanbao FA50 metering protocol uses `0xC328`.
    public static func crc16Reflected(_ bytes: ArraySlice<UInt8>, polynomial: UInt16) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for b in bytes {
            crc ^= UInt16(b)
            for _ in 0..<8 {
                if (crc & 0x0001) != 0 {
                    crc = (crc >> 1) ^ polynomial
                } else {
                    crc >>= 1
                }
            }
        }
        return crc
    }

    /// CRC-16/MODBUS (poly 0xA001, init 0xFFFF).
    public static func crc16Modbus(_ bytes: ArraySlice<UInt8>) -> UInt16 {
        crc16Reflected(bytes, polynomial: 0xA001)
    }

    public static func crc16Modbus(_ data: Data) -> UInt16 {
        let arr = [UInt8](data)
        return crc16Modbus(arr[...])
    }

    /// Low 8-bit sum of bytes (`sum & 0xFF`).
    public static func sum8(_ bytes: ArraySlice<UInt8>) -> UInt8 {
        var acc: UInt32 = 0
        for b in bytes { acc &+= UInt32(b) }
        return UInt8(acc & 0xFF)
    }

    /// Low 16-bit sum of bytes (`sum & 0xFFFF`).
    public static func sum16(_ bytes: ArraySlice<UInt8>) -> UInt16 {
        var acc: UInt32 = 0
        for b in bytes { acc &+= UInt32(b) }
        return UInt16(acc & 0xFFFF)
    }

    /// JBD 16-bit two's complement checksum (`(0x10000 - sum) & 0xFFFF`).
    public static func jbdChecksum(_ bytes: ArraySlice<UInt8>) -> UInt16 {
        var acc: UInt32 = 0
        for b in bytes { acc &+= UInt32(b) }
        return UInt16((0x10000 &- (acc & 0xFFFF)) & 0xFFFF)
    }

    public static func readUInt16BE(_ b: [UInt8], at i: Int) -> UInt16 {
        (UInt16(b[i]) << 8) | UInt16(b[i + 1])
    }

    public static func readInt16BE(_ b: [UInt8], at i: Int) -> Int16 {
        Int16(bitPattern: readUInt16BE(b, at: i))
    }

    public static func readUInt32BE(_ b: [UInt8], at i: Int) -> UInt32 {
        (UInt32(b[i]) << 24) | (UInt32(b[i + 1]) << 16) | (UInt32(b[i + 2]) << 8) | UInt32(b[i + 3])
    }

    public static func readInt32BE(_ b: [UInt8], at i: Int) -> Int32 {
        Int32(bitPattern: readUInt32BE(b, at: i))
    }

    public static func readUInt16LE(_ b: [UInt8], at i: Int) -> UInt16 {
        UInt16(b[i]) | (UInt16(b[i + 1]) << 8)
    }

    public static func readInt16LE(_ b: [UInt8], at i: Int) -> Int16 {
        Int16(bitPattern: readUInt16LE(b, at: i))
    }

    public static func readUInt32LE(_ b: [UInt8], at i: Int) -> UInt32 {
        UInt32(b[i]) | (UInt32(b[i + 1]) << 8) | (UInt32(b[i + 2]) << 16) | (UInt32(b[i + 3]) << 24)
    }

    public static func readInt32LE(_ b: [UInt8], at i: Int) -> Int32 {
        Int32(bitPattern: readUInt32LE(b, at: i))
    }

    public static func asciiPrintable(_ b: [UInt8], range: Range<Int>) -> String {
        guard range.lowerBound >= 0, range.upperBound <= b.count else { return "" }
        var chars: [Character] = []
        for idx in range {
            let v = b[idx]
            if v < 0x20 || v > 0x7E { break }
            chars.append(Character(UnicodeScalar(v)))
        }
        return String(chars).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func uuidMatches(_ actual: String, expected: String) -> Bool {
        let a = normalizeUUID(actual)
        let e = normalizeUUID(expected)
        return !a.isEmpty && a == e
    }

    public static func normalizeUUID(_ raw: String) -> String {
        let u = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if u.count == 4 { return "0000\(u)-0000-1000-8000-00805F9B34FB" }
        if u.count == 8 { return "\(u)-0000-1000-8000-00805F9B34FB" }
        return u
    }
}
