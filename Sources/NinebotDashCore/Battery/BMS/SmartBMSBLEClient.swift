// Copyright (c) 2026 Fancy (zyfzsi) <https://github.com/zyfzsi/NinebotDash>
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License v3.0 with additional terms under Section 7 (see NOTICE).
// Modified 2026-12-04 by chang797 for upstream review.

import Foundation

/// BMS-agnostic BLE client managing connection lifecycle, read-only polling,
/// automatic write-mode fallback (writeWithoutResponse <-> writeWithResponse),
/// silent-disconnect watchdog, and exponential-backoff reconnection.
public final class SmartBMSBLEClient {
    public struct TimingConfig: Sendable {
        public var watchdogTickSec: TimeInterval
        public var staleFrameMinTimeoutSec: TimeInterval
        public var writeModeFlipTimeoutSec: TimeInterval
        public var reconnectBaseDelaySec: TimeInterval
        public var reconnectMaxDelaySec: TimeInterval

        public static let standard = TimingConfig()

        public init(
            watchdogTickSec: TimeInterval = 0.5,
            staleFrameMinTimeoutSec: TimeInterval = 15.0,
            writeModeFlipTimeoutSec: TimeInterval = 4.5,
            reconnectBaseDelaySec: TimeInterval = 2.0,
            reconnectMaxDelaySec: TimeInterval = 20.0
        ) {
            self.watchdogTickSec = max(0.05, watchdogTickSec)
            self.staleFrameMinTimeoutSec = max(0.5, staleFrameMinTimeoutSec)
            self.writeModeFlipTimeoutSec = max(0.2, writeModeFlipTimeoutSec)
            self.reconnectBaseDelaySec = max(0.05, reconnectBaseDelaySec)
            self.reconnectMaxDelaySec = max(self.reconnectBaseDelaySec, reconnectMaxDelaySec)
        }
    }

    private let transport: BMSBLETransport
    private let timing: TimingConfig
    private let uptimeProvider: () -> TimeInterval
    private let queue = DispatchQueue(label: "NinebotDash.bms.client", qos: .userInitiated)
    private let stateLock = NSLock()

    private var driver: BMSDriver = BMSDriverRegistry.makeDriver(for: .auto)
    private var activeConfig: BMSConfig = .default

    private var userWantsConnection = false
    private var backgroundStandbyMode = false
    private var deferredReconnectAfterStandby = false
    private var hasSentInitialHandshake = false
    private var isReconnectingDisconnect = false
    private var reconnectAttempt = 0
    private var reconnectBackoff = ReconnectBackoffTracker()
    private var connectedAtUptime: TimeInterval = 0
    private var lastValidFrameUptime: TimeInterval?
    private var lastPollUptime: TimeInterval?
    private var channelGeneration: UInt64 = 0
    private var preferWriteWithResponse = false
    private var hasFlippedWriteModeInSession = false
    private var watchdogTimer: DispatchSourceTimer?
    private var reconnectWorkItem: DispatchWorkItem?
    private var pendingTailWorkItems: [UInt64: DispatchWorkItem] = [:]
    private var tailWriteSeq: UInt64 = 0

    private var _state: BMSConnectionState = .disconnected
    private var _connectedDeviceID: String?
    private var _connectionGeneration: UInt64 = 0
    /// Monotonic connection request token incremented whenever a new connect/reconnect/disconnect
    /// request is initiated (NAV-14). Isolates late transport callbacks from older attempts.
    private var _activeConnectAttemptToken: UInt64 = 0
    /// Attempt token of the currently established live session, or nil when not connected.
    private var _connectedAttemptToken: UInt64?
    /// Target device UUID bound when the current connection request started (nil for first-time discovery).
    private var expectedTargetDeviceID: String?
    private var _rawTelemetry = BMSTelemetry()
    private var _telemetry = BMSTelemetry()
    private var _peakPowerWatts: Double = 0.0
    private var _peakRegenWatts: Double = 0.0
    private var _validFrames: UInt64 = 0
    private var _droppedBytes: UInt64 = 0

    public var onStateChanged: ((BMSConnectionState) -> Void)?
    public var onTelemetryUpdated: ((BMSTelemetry) -> Void)?
    /// Atomic connection + device UUID + generation + telemetry update envelope (NAV-11).
    public var onLiveUpdate: ((BMSLiveUpdateEnvelope) -> Void)?
    public var onConnectedDeviceUpdated: ((String, String) -> Void)? // (deviceName, deviceID)
    /// Generation-bound connected device callback (NAV-14) so UI preferred-device persistence
    /// can reject late callbacks from superseded connection attempts.
    public var onConnectedDeviceUpdatedWithGeneration: ((String, String, UInt64) -> Void)? // (deviceName, deviceID, generation)
    public var onLog: ((String) -> Void)?

    public var state: BMSConnectionState {
        stateLock.withLock { _state }
    }

    /// Actual online peripheral UUID/ID reported by the BLE transport when connected (distinct from `preferredDeviceID`).
    public var connectedDeviceID: String? {
        stateLock.withLock { _connectedDeviceID }
    }

    /// Monotonic connection generation incremented on every connect/connected/disconnect/reconnect transition.
    public var connectionGeneration: UInt64 {
        stateLock.withLock { _connectionGeneration }
    }

    public var telemetry: BMSTelemetry {
        stateLock.withLock { _telemetry }
    }

    public var frameStats: (valid: UInt64, dropped: UInt64) {
        stateLock.withLock { (_validFrames, _droppedBytes) }
    }

    public init(
        transport: BMSBLETransport,
        timing: TimingConfig = .standard,
        uptimeProvider: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.transport = transport
        self.timing = timing
        self.uptimeProvider = uptimeProvider
        wireTransportCallbacks()
    }

    deinit {
        disconnect()
    }

    public func updateConfig(_ config: BMSConfig) {
        queue.async { [weak self] in
            guard let self else { return }
            let normalized = config.normalized()
            let kindChanged = self.activeConfig.kind != normalized.kind
            let matchCodeChanged = self.activeConfig.lanbaoMatchCode != normalized.lanbaoMatchCode
            let polarityChanged = self.activeConfig.invertCurrentDirection != normalized.invertCurrentDirection
            self.activeConfig = normalized
            if (kindChanged || matchCodeChanged) && !self.userWantsConnection {
                self.driver = BMSDriverRegistry.makeDriver(for: normalized.kind, lanbaoMatchCode: normalized.lanbaoMatchCode)
            }
            if polarityChanged {
                let updated: (BMSTelemetry, BMSConnectionState, String?, UInt64)? = self.stateLock.withLock {
                    self._peakPowerWatts = 0.0
                    self._peakRegenWatts = 0.0
                    guard self._rawTelemetry.hasValidBatteryData else {
                        self._telemetry.peakPowerWatts = 0.0
                        self._telemetry.peakRegenWatts = 0.0
                        return nil
                    }
                    var next = self._rawTelemetry.applyingCurrentPolarity(
                        invert: normalized.invertCurrentDirection
                    )
                    if let p = next.dischargePowerWatts {
                        if p > self._peakPowerWatts { self._peakPowerWatts = p }
                        if p < self._peakRegenWatts { self._peakRegenWatts = p }
                    }
                    next.peakPowerWatts = self._peakPowerWatts
                    next.peakRegenWatts = self._peakRegenWatts
                    next.sourceDeviceUUID = self._connectedDeviceID
                    next.connectionGeneration = self._connectionGeneration
                    self._telemetry = next
                    return (self._telemetry, self._state, self._connectedDeviceID, self._connectionGeneration)
                }
                if let (telemetry, state, deviceID, gen) = updated {
                    self.onTelemetryUpdated?(telemetry)
                    self.emitLiveUpdate(state: state, deviceID: deviceID, generation: gen, telemetry: telemetry)
                }
            }
        }
    }

    public func connect(config: BMSConfig) {
        queue.async { [weak self] in
            guard let self else { return }
            let normalized = config.normalized()
            guard normalized.isDeviceConfigured else {
                self.setState(.error(message: "请先扫描并选择蓝牙 BMS / 计量模块"))
                return
            }

            self.cancelTimers()
            self.activeConfig = normalized
            self.driver = BMSDriverRegistry.makeDriver(for: normalized.kind, lanbaoMatchCode: normalized.lanbaoMatchCode)
            self.driver.reset()
            self.userWantsConnection = true
            self.isReconnectingDisconnect = false
            self.reconnectAttempt = 0
            self.reconnectBackoff.reset()
            self.connectedAtUptime = 0
            self.lastValidFrameUptime = nil
            self.lastPollUptime = nil
            self.preferWriteWithResponse = false
            self.hasFlippedWriteModeInSession = false
            let targetUUID = normalized.preferredDeviceID?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.expectedTargetDeviceID = (targetUUID?.isEmpty == false) ? targetUUID : nil

            let transition = self.stateLock.withLock { () -> (BMSTelemetry, UInt64, UInt64, Bool) in
                self._activeConnectAttemptToken &+= 1
                self._connectedAttemptToken = nil
                self._connectionGeneration &+= 1
                self._connectedDeviceID = nil
                self._peakPowerWatts = 0.0
                self._peakRegenWatts = 0.0
                self._rawTelemetry.clearLiveReadings()
                self._rawTelemetry.detectedKind = nil
                self._rawTelemetry.detectedProtocolLabel = nil
                self._rawTelemetry.deviceModel = nil
                self._rawTelemetry.firmwareVersion = nil
                self._rawTelemetry.sourceDeviceUUID = nil
                self._rawTelemetry.connectionGeneration = self._connectionGeneration
                self._telemetry = self._rawTelemetry
                let stateChanged = self._state != .connecting
                self._state = .connecting
                return (self._telemetry, self._connectionGeneration, self._activeConnectAttemptToken, stateChanged)
            }
            self.onTelemetryUpdated?(transition.0)
            if transition.3 {
                self.onStateChanged?(.connecting)
            }
            self.emitLiveUpdate(state: .connecting, deviceID: nil, generation: transition.1, telemetry: transition.0)

            let label = normalized.deviceNameHint.isEmpty
                ? (normalized.preferredDeviceID ?? normalized.kind.displayName)
                : normalized.deviceNameHint
            self.emitLog("正在连接蓝牙 BMS / 计量模块（\(normalized.kind.displayName) · 目标=\(label)）")
            self.transport.connect(
                deviceID: normalized.preferredDeviceID,
                nameHint: normalized.deviceNameHint,
                profile: self.driver.bleProfile(forDeviceNameHint: normalized.deviceNameHint),
                attemptToken: transition.2
            )
        }
    }

    public func disconnect() {
        queue.async { [weak self] in
            guard let self else { return }
            self.userWantsConnection = false
            self.deferredReconnectAfterStandby = false
            self.hasSentInitialHandshake = false
            self.isReconnectingDisconnect = false
            self.reconnectAttempt = 0
            self.reconnectBackoff.reset()
            self.cancelTimers()
            self.driver.reset()
            self.lastValidFrameUptime = nil
            self.lastPollUptime = nil
            self.expectedTargetDeviceID = nil
            let transition = self.stateLock.withLock { () -> (BMSTelemetry, UInt64, Bool) in
                self._activeConnectAttemptToken &+= 1
                self._connectedAttemptToken = nil
                self._connectionGeneration &+= 1
                self._connectedDeviceID = nil
                self._peakPowerWatts = 0.0
                self._peakRegenWatts = 0.0
                self._rawTelemetry.clearLiveReadings()
                self._rawTelemetry.sourceDeviceUUID = nil
                self._rawTelemetry.connectionGeneration = self._connectionGeneration
                self._telemetry = self._rawTelemetry
                let stateChanged = self._state != .disconnected
                self._state = .disconnected
                return (self._telemetry, self._connectionGeneration, stateChanged)
            }
            self.onTelemetryUpdated?(transition.0)
            self.transport.disconnect()
            if transition.2 {
                self.onStateChanged?(.disconnected)
            }
            self.emitLiveUpdate(state: .disconnected, deviceID: nil, generation: transition.1, telemetry: transition.0)
            self.emitLog("已主动断开蓝牙 BMS 连接")
        }
    }

    public func resetTripPeaks() {
        queue.async { [weak self] in
            guard let self else { return }
            let updated: (BMSTelemetry, BMSConnectionState, String?, UInt64) = self.stateLock.withLock {
                self._peakPowerWatts = 0.0
                self._peakRegenWatts = 0.0
                self._telemetry.peakPowerWatts = 0.0
                self._telemetry.peakRegenWatts = 0.0
                return (self._telemetry, self._state, self._connectedDeviceID, self._connectionGeneration)
            }
            self.onTelemetryUpdated?(updated.0)
            self.emitLiveUpdate(state: updated.1, deviceID: updated.2, generation: updated.3, telemetry: updated.0)
        }
    }

    /// Suspends periodic BMS polling, watchdog timers, and reconnect loops while the app is
    /// backgrounded without active projection or HTTP preview clients.
    public func setBackgroundStandbyMode(_ enabled: Bool) {
        queue.async { [weak self] in
            guard let self, self.backgroundStandbyMode != enabled else { return }
            self.backgroundStandbyMode = enabled
            if enabled {
                let hadPendingReconnect = (self.reconnectWorkItem != nil)
                self.cancelTimers()
                if self.userWantsConnection && !self.state.isConnected && hadPendingReconnect {
                    self.deferredReconnectAfterStandby = true
                }
                if self.userWantsConnection {
                    self.emitLog("未推流退入后台，蓝牙 BMS 已进入低功耗待机（暂停轮询与后台重连）")
                }
            } else {
                guard self.userWantsConnection else {
                    self.deferredReconnectAfterStandby = false
                    return
                }
                let now = self.uptimeProvider()
                if self.state.isConnected {
                    self.connectedAtUptime = now
                    if self.lastValidFrameUptime != nil {
                        self.lastValidFrameUptime = now
                    }
                    self.lastPollUptime = nil
                    self.emitLog("回到前台或开始推流，蓝牙 BMS 已恢复电量采集")
                    self.startWatchdogTimerOnQueue()
                    if !self.hasSentInitialHandshake || self.lastValidFrameUptime == nil {
                        self.hasSentInitialHandshake = true
                        let handshake = self.driver.initialHandshakeFrames()
                        if !handshake.isEmpty {
                            self.sendFramesOnQueue(handshake, now: now)
                        }
                    } else {
                        let pollFrames = self.driver.nextPollFrames(
                            uptime: now,
                            connectedAtUptime: self.connectedAtUptime,
                            lastValidFrameUptime: self.lastValidFrameUptime,
                            lastPollUptime: nil,
                            pollIntervalSec: self.activeConfig.pollIntervalSec
                        )
                        if !pollFrames.isEmpty {
                            self.sendFramesOnQueue(pollFrames, now: now)
                        }
                    }
                } else {
                    self.deferredReconnectAfterStandby = false
                    self.reconnectWorkItem?.cancel()
                    self.reconnectWorkItem = nil
                    self.reconnectBackoff.reset()
                    if case .connecting = self.state {
                        return
                    }
                    self.reconnectAttempt = 0
                    self.isReconnectingDisconnect = false
                    let targetUUID = self.activeConfig.preferredDeviceID?.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.expectedTargetDeviceID = (targetUUID?.isEmpty == false) ? targetUUID : nil
                    let attemptToken = self.stateLock.withLock { () -> UInt64 in
                        self._activeConnectAttemptToken &+= 1
                        self._connectedAttemptToken = nil
                        return self._activeConnectAttemptToken
                    }
                    self.setState(.connecting)
                    self.emitLog("回到前台或开始推流，蓝牙 BMS 已重置退避并立即重连…")
                    self.transport.connect(
                        deviceID: self.activeConfig.preferredDeviceID,
                        nameHint: self.activeConfig.deviceNameHint,
                        profile: self.driver.bleProfile(forDeviceNameHint: self.activeConfig.deviceNameHint),
                        attemptToken: attemptToken
                    )
                }
            }
        }
    }

    public func syncBarrier() {
        queue.sync {}
    }

    /// Optional motion hint forwarded to tiered-polling BMS drivers (e.g. `YanyangBMSDriver`)
    /// so `pack` frame sampling runs at 0.6s while moving and relaxes to 1.5s while idle.
    public func setVehicleMoving(_ moving: Bool?) {
        queue.async { [weak self] in
            guard let self else { return }
            (self.driver as? YanyangBMSDriver)?.setVehicleMoving(moving)
        }
    }

    // MARK: - Transport Wiring

    private func wireTransportCallbacks() {
        transport.onConnectedAttempt = { [weak self] attemptToken, name, id, serviceUUID in
            self?.queue.async {
                self?.handleConnectedOnQueue(
                    attemptToken: attemptToken,
                    deviceName: name,
                    deviceID: id,
                    activeServiceUUID: serviceUUID
                )
            }
        }
        transport.onDisconnectedAttempt = { [weak self] attemptToken, reason in
            self?.queue.async {
                self?.handleDisconnectedOnQueue(attemptToken: attemptToken, reason: reason)
            }
        }
        transport.onNotificationAttempt = { [weak self] attemptToken, chunk in
            self?.queue.async {
                self?.handleNotificationOnQueue(attemptToken: attemptToken, chunk: chunk)
            }
        }
        // Fallback wiring for legacy transports that only emit un-tokenized callbacks:
        // capture the active attempt token synchronously at callback origin BEFORE hopping onto `queue`.
        transport.onConnected = { [weak self] name, id, serviceUUID in
            guard let self else { return }
            let capturedToken = self.stateLock.withLock { self._activeConnectAttemptToken }
            self.queue.async {
                self.handleConnectedOnQueue(
                    attemptToken: capturedToken,
                    deviceName: name,
                    deviceID: id,
                    activeServiceUUID: serviceUUID
                )
            }
        }
        transport.onDisconnected = { [weak self] reason in
            guard let self else { return }
            let capturedToken = self.stateLock.withLock { self._activeConnectAttemptToken }
            self.queue.async {
                self.handleDisconnectedOnQueue(attemptToken: capturedToken, reason: reason)
            }
        }
        transport.onNotification = { [weak self] chunk in
            guard let self else { return }
            let capturedToken = self.stateLock.withLock { self._connectedAttemptToken ?? 0 }
            self.queue.async {
                self.handleNotificationOnQueue(attemptToken: capturedToken, chunk: chunk)
            }
        }
        transport.onLog = { [weak self] msg in
            self?.emitLog(msg)
        }
    }

    private func handleConnectedOnQueue(
        attemptToken: UInt64,
        deviceName: String,
        deviceID: String,
        activeServiceUUID: String?
    ) {
        guard userWantsConnection else { return }
        let currentToken = stateLock.withLock { _activeConnectAttemptToken }
        guard attemptToken != 0, attemptToken == currentToken else { return }

        let cleanedID = deviceID.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedID = cleanedID.isEmpty ? nil : cleanedID
        // NAV-14 / NAV-17: When user explicitly requested a target UUID, reject callbacks from any other device UUID,
        // and actively disconnect + recover rather than leaving the client permanently stuck in `.connecting`.
        if let expected = expectedTargetDeviceID, !expected.isEmpty {
            guard let actual = resolvedID, actual.caseInsensitiveCompare(expected) == .orderedSame else {
                emitLog("收到非目标 BMS 设备建链回调（实际=\(resolvedID ?? "未知")，预期=\(expected)），已安全断开并恢复目标连接")
                forceReconnectOnQueue(reason: "目标 BMS 设备 UUID 不匹配")
                return
            }
        }

        cancelTimers()
        driver.reset()
        driver.onConnected(deviceName: deviceName, activeServiceUUID: activeServiceUUID)
        channelGeneration &+= 1
        isReconnectingDisconnect = false
        reconnectAttempt = 0
        reconnectBackoff.reset()
        let now = uptimeProvider()
        connectedAtUptime = now
        lastValidFrameUptime = nil
        lastPollUptime = nil
        preferWriteWithResponse = false
        hasFlippedWriteModeInSession = false

        let displayLabel = deviceName.isEmpty
            ? (activeConfig.deviceNameHint.isEmpty ? activeConfig.kind.displayName : activeConfig.deviceNameHint)
            : deviceName
        CustomDiagnosticLogStore.shared.log(
            level: .info,
            module: .yybms,
            event: "bms_connected",
            message: "Smart BMS connected (\(displayLabel), driver=\(activeConfig.kind.rawValue))",
            kv: [
                "driver": activeConfig.kind.rawValue,
                "service": activeServiceUUID ?? "none"
            ]
        )
        let nextState: BMSConnectionState = .connected(deviceName: displayLabel)
        let connectedTransition = stateLock.withLock { () -> (BMSTelemetry, UInt64, Bool) in
            _connectedAttemptToken = attemptToken
            _connectionGeneration &+= 1
            _connectedDeviceID = resolvedID
            _peakPowerWatts = 0.0
            _peakRegenWatts = 0.0
            _rawTelemetry.clearLiveReadings()
            _rawTelemetry.sourceDeviceUUID = resolvedID
            _rawTelemetry.connectionGeneration = _connectionGeneration
            _telemetry = _rawTelemetry
            let changed = _state != nextState
            _state = nextState
            return (_telemetry, _connectionGeneration, changed)
        }
        onTelemetryUpdated?(connectedTransition.0)
        if connectedTransition.2 {
            onStateChanged?(nextState)
        }
        emitLiveUpdate(state: nextState, deviceID: resolvedID, generation: connectedTransition.1, telemetry: connectedTransition.0)
        emitLog("蓝牙 BMS 已建链（\(displayLabel) · 服务=\(activeServiceUUID ?? "默认")），开始只读采集电量…")
        let trimmedName = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        onConnectedDeviceUpdated?(trimmedName, deviceID)
        onConnectedDeviceUpdatedWithGeneration?(trimmedName, deviceID, connectedTransition.1)

        hasSentInitialHandshake = false
        if !backgroundStandbyMode {
            hasSentInitialHandshake = true
            let handshake = driver.initialHandshakeFrames()
            sendFramesOnQueue(handshake, now: now)
            startWatchdogTimerOnQueue()
        }
    }

    private func handleDisconnectedOnQueue(attemptToken: UInt64, reason: String?) {
        let currentToken = stateLock.withLock { _activeConnectAttemptToken }
        guard attemptToken != 0, attemptToken == currentToken else { return }

        if isReconnectingDisconnect {
            isReconnectingDisconnect = false
            return
        }
        cancelTimers()
        driver.reset()
        hasSentInitialHandshake = false
        lastValidFrameUptime = nil
        lastPollUptime = nil
        CustomDiagnosticLogStore.shared.log(
            level: .info,
            module: .yybms,
            event: "bms_disconnected",
            message: "Smart BMS disconnected (reason=\(reason ?? "unknown"))",
            kv: [
                "driver": activeConfig.kind.rawValue,
                "reason": reason ?? "unknown"
            ]
        )

        let cleared = stateLock.withLock { () -> (BMSTelemetry, UInt64) in
            _connectedAttemptToken = nil
            _connectionGeneration &+= 1
            _connectedDeviceID = nil
            _peakPowerWatts = 0.0
            _peakRegenWatts = 0.0
            _rawTelemetry.clearLiveReadings()
            _rawTelemetry.sourceDeviceUUID = nil
            _rawTelemetry.connectionGeneration = _connectionGeneration
            _telemetry = _rawTelemetry
            return (_telemetry, _connectionGeneration)
        }
        onTelemetryUpdated?(cleared.0)
        emitLiveUpdate(state: .disconnected, deviceID: nil, generation: cleared.1, telemetry: cleared.0)

        guard userWantsConnection else {
            if state != .disconnected {
                setState(.disconnected)
            }
            return
        }
        scheduleReconnectOnQueue(reason: reason ?? "连接中断")
    }

    private func handleNotificationOnQueue(attemptToken: UInt64, chunk: Data) {
        guard userWantsConnection, state.isConnected, !backgroundStandbyMode else { return }
        let activeConnectedToken = stateLock.withLock { _connectedAttemptToken }
        guard attemptToken != 0, activeConnectedToken == attemptToken else { return }
        let nowUptime = uptimeProvider()
        let nowDate = Date()
        var decodeResult = BMSDecodeResult()
        var snapshot: (BMSTelemetry, BMSConnectionState, String?, UInt64)?

        let invertPolarity = activeConfig.invertCurrentDirection
        stateLock.withLock {
            decodeResult = driver.ingestNotification(chunk, into: &_rawTelemetry, now: nowDate, uptime: nowUptime)
            if decodeResult.validFrames > 0 {
                _validFrames &+= UInt64(decodeResult.validFrames)
            }
            if decodeResult.droppedBytes > 0 {
                _droppedBytes &+= UInt64(decodeResult.droppedBytes)
            }
            if decodeResult.telemetryUpdated {
                var next = _rawTelemetry.applyingCurrentPolarity(invert: invertPolarity)
                if let p = next.dischargePowerWatts {
                    if p > _peakPowerWatts { _peakPowerWatts = p }
                    if p < _peakRegenWatts { _peakRegenWatts = p }
                }
                next.peakPowerWatts = _peakPowerWatts
                next.peakRegenWatts = _peakRegenWatts
                next.sourceDeviceUUID = _connectedDeviceID
                next.connectionGeneration = _connectionGeneration
                _telemetry = next
                snapshot = (_telemetry, _state, _connectedDeviceID, _connectionGeneration)
            }
        }

        if let diag = decodeResult.diagnosticMessage {
            emitLog(diag)
        }
        if decodeResult.validFrames > 0 {
            let wasFirst = (lastValidFrameUptime == nil)
            lastValidFrameUptime = nowUptime
            if wasFirst, let label = decodeResult.protocolLabel {
                emitLog("BMS 协议数据就绪：\(label)")
                CustomDiagnosticLogStore.shared.log(
                    level: .info,
                    module: .yybms,
                    event: "bms_protocol_ready",
                    message: "Smart BMS protocol frame ready (\(label))",
                    kv: ["protocol": label, "driver": activeConfig.kind.rawValue]
                )
            }
        }
        if let (snap, curState, devID, gen) = snapshot {
            onTelemetryUpdated?(snap)
            emitLiveUpdate(state: curState, deviceID: devID, generation: gen, telemetry: snap)
        }
    }

    private func sendFramesOnQueue(_ frames: [Data], now: TimeInterval) {
        guard !frames.isEmpty, !backgroundStandbyMode else { return }
        lastPollUptime = now
        let mode = preferWriteWithResponse
        let generation = channelGeneration
        for (idx, frame) in frames.enumerated() {
            if idx == 0 {
                transport.write(frame, preferWithResponse: mode)
            } else {
                let delayMs = idx * 140
                tailWriteSeq &+= 1
                let seq = tailWriteSeq
                let item = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.pendingTailWorkItems.removeValue(forKey: seq)
                    guard self.userWantsConnection, self.state.isConnected, !self.backgroundStandbyMode,
                          self.channelGeneration == generation else { return }
                    self.transport.write(frame, preferWithResponse: self.preferWriteWithResponse)
                }
                pendingTailWorkItems[seq] = item
                queue.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: item)
            }
        }
    }

    // MARK: - Watchdog, Write-Mode Auto-Fallback & Reconnect

    private func startWatchdogTimerOnQueue() {
        watchdogTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let intervalMs = max(50, Int((timing.watchdogTickSec * 1000.0).rounded()))
        timer.schedule(deadline: .now() + .milliseconds(intervalMs), repeating: .milliseconds(intervalMs), leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in
            self?.handleWatchdogTickOnQueue()
        }
        watchdogTimer = timer
        timer.resume()
    }

    private func handleWatchdogTickOnQueue() {
        guard userWantsConnection, state.isConnected else { return }
        let now = uptimeProvider()

        // 1. Write-mode auto-fallback: if no valid frame arrived after initial handshake,
        //    flip between WriteWithoutResponse and WriteWithResponse once (handles picky HM-10/Telink chips).
        if lastValidFrameUptime == nil,
           !hasFlippedWriteModeInSession,
           connectedAtUptime > 0,
           (now - connectedAtUptime) >= timing.writeModeFlipTimeoutSec {
            hasFlippedWriteModeInSession = true
            preferWriteWithResponse.toggle()
            emitLog("BMS 暂未收到回包，自动切换 BLE 写入模式为「\(preferWriteWithResponse ? "Write With Response" : "Write Without Response")」重试…")
            let retryFrames = driver.initialHandshakeFrames()
            if !retryFrames.isEmpty {
                sendFramesOnQueue(retryFrames, now: now)
            }
            return
        }

        // Try unused read channels only until the first valid frame on this connection.
        let staleTimeout = max(timing.staleFrameMinTimeoutSec, activeConfig.pollIntervalSec * 4.0)
        let ref = lastValidFrameUptime ?? connectedAtUptime
        if ref > 0 && (now - ref) >= staleTimeout {
            if lastValidFrameUptime == nil, transport.tryNextReadChannel() {
                cancelTimers()
                hasSentInitialHandshake = false
                channelGeneration &+= 1
                setState(.connecting)
                emitLog("当前 BMS 通道未收到有效回包，正在尝试下一蓝牙通道")
                return
            }
            let reason = lastValidFrameUptime == nil ? "未收到 BMS 数据回包" : "BMS 数据超时中断"
            emitLog("蓝牙 BMS 超过 \(String(format: "%.0f", staleTimeout))s 无有效帧，主动断开重连（\(reason)）")
            forceReconnectOnQueue(reason: reason)
            return
        }

        // Driver periodic read-only poll
        let pollFrames = driver.nextPollFrames(
            uptime: now,
            connectedAtUptime: connectedAtUptime,
            lastValidFrameUptime: lastValidFrameUptime,
            lastPollUptime: lastPollUptime,
            pollIntervalSec: activeConfig.pollIntervalSec
        )
        if !pollFrames.isEmpty {
            sendFramesOnQueue(pollFrames, now: now)
        }
    }

    private func forceReconnectOnQueue(reason: String) {
        cancelTimers()
        isReconnectingDisconnect = true
        let cleared = stateLock.withLock { () -> (BMSTelemetry, UInt64) in
            self._activeConnectAttemptToken &+= 1
            self._connectedAttemptToken = nil
            _connectionGeneration &+= 1
            _connectedDeviceID = nil
            _peakPowerWatts = 0.0
            _peakRegenWatts = 0.0
            _rawTelemetry.clearLiveReadings()
            _rawTelemetry.sourceDeviceUUID = nil
            _rawTelemetry.connectionGeneration = _connectionGeneration
            _telemetry = _rawTelemetry
            return (_telemetry, _connectionGeneration)
        }
        transport.disconnect()
        onTelemetryUpdated?(cleared.0)
        emitLiveUpdate(state: .disconnected, deviceID: nil, generation: cleared.1, telemetry: cleared.0)
        scheduleReconnectOnQueue(reason: reason)
    }

    private var usesDefaultReconnectTiming: Bool {
        abs(timing.reconnectBaseDelaySec - TimingConfig.standard.reconnectBaseDelaySec) < 0.0001
            && abs(timing.reconnectMaxDelaySec - TimingConfig.standard.reconnectMaxDelaySec) < 0.0001
    }

    private func scheduleReconnectOnQueue(reason: String) {
        reconnectWorkItem?.cancel()
        guard userWantsConnection else { return }
        if backgroundStandbyMode {
            deferredReconnectAfterStandby = true
            setState(.reconnecting(attempt: reconnectAttempt, reason: "后台低功耗待机暂停重连"))
            return
        }
        reconnectAttempt += 1
        let delay: TimeInterval
        let stageSuffix: String
        let backoffStageName: String
        if usesDefaultReconnectTiming {
            let decision = reconnectBackoff.nextDelay(now: uptimeProvider(), isBackground: backgroundStandbyMode)
            delay = decision.delaySec
            stageSuffix = " [backoff=\(decision.stage.rawValue)]"
            backoffStageName = decision.stage.rawValue
        } else {
            let expFactor = pow(1.6, Double(min(reconnectAttempt - 1, 6)))
            delay = min(timing.reconnectMaxDelaySec, timing.reconnectBaseDelaySec * expFactor)
            stageSuffix = ""
            backoffStageName = "custom_exponential"
        }
        setState(.reconnecting(attempt: reconnectAttempt, reason: reason))
        emitLog(String(format: "蓝牙 BMS 将在 %.1fs 后尝试第 %d 次自动重连（原因：%@）%@", delay, reconnectAttempt, reason, stageSuffix))
        CustomDiagnosticLogStore.shared.log(
            level: .info,
            module: .yybms,
            event: "bms_reconnect_scheduled",
            message: "Smart BMS reconnect scheduled in \(String(format: "%.1fs", delay)) (attempt #\(reconnectAttempt), stage=\(backoffStageName))",
            kv: [
                "attempt": "\(reconnectAttempt)",
                "delay_s": String(format: "%.1f", delay),
                "stage": backoffStageName,
                "bg": backgroundStandbyMode ? "true" : "false",
                "reason": reason
            ]
        )

        let item = DispatchWorkItem { [weak self] in
            guard let self, self.userWantsConnection else { return }
            self.isReconnectingDisconnect = false
            let targetUUID = self.activeConfig.preferredDeviceID?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.expectedTargetDeviceID = (targetUUID?.isEmpty == false) ? targetUUID : nil
            let attemptToken = self.stateLock.withLock { () -> UInt64 in
                self._activeConnectAttemptToken &+= 1
                self._connectedAttemptToken = nil
                return self._activeConnectAttemptToken
            }
            self.setState(.connecting)
            self.transport.connect(
                deviceID: self.activeConfig.preferredDeviceID,
                nameHint: self.activeConfig.deviceNameHint,
                profile: self.driver.bleProfile(forDeviceNameHint: self.activeConfig.deviceNameHint),
                attemptToken: attemptToken
            )
        }
        reconnectWorkItem = item
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func cancelTimers() {
        watchdogTimer?.cancel()
        watchdogTimer = nil
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        for item in pendingTailWorkItems.values {
            item.cancel()
        }
        pendingTailWorkItems.removeAll()
    }

    private func setState(_ newState: BMSConnectionState) {
        let update = stateLock.withLock { () -> (Bool, BMSTelemetry, String?, UInt64) in
            guard _state != newState else {
                return (false, _telemetry, _connectedDeviceID, _connectionGeneration)
            }
            _state = newState
            return (true, _telemetry, _connectedDeviceID, _connectionGeneration)
        }
        if update.0 {
            onStateChanged?(newState)
            emitLiveUpdate(state: newState, deviceID: update.2, generation: update.3, telemetry: update.1)
        }
    }

    private func emitLiveUpdate(
        state: BMSConnectionState,
        deviceID: String?,
        generation: UInt64,
        telemetry: BMSTelemetry
    ) {
        onLiveUpdate?(BMSLiveUpdateEnvelope(
            telemetry: telemetry,
            state: state,
            deviceUUID: deviceID,
            connectionGeneration: generation,
            capturedUptime: ProcessInfo.processInfo.systemUptime
        ))
    }

    private func emitLog(_ message: String) {
        onLog?(message)
    }
}
