// Copyright (c) 2026 Fancy (zyfzsi) <https://github.com/zyfzsi/NinebotDash>
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License v3.0 with additional terms under Section 7 (see NOTICE).

package com.zyfzsi.ninebotdash.core.bms

import com.zyfzsi.ninebotdash.core.custom.CustomDiagLevel
import com.zyfzsi.ninebotdash.core.custom.CustomDiagModule
import com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore
import com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticSanitizer
import com.zyfzsi.ninebotdash.core.custom.ReconnectBackoffTracker
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToLong

/**
 * BMS-agnostic BLE client managing connection lifecycle, read-only polling,
 * automatic write-mode fallback (writeWithoutResponse <-> writeWithResponse),
 * silent-disconnect watchdog, and exponential-backoff reconnection.
 * Exact 1:1 Kotlin port of Swift `SmartBMSBLEClient.swift`.
 */
class SmartBMSBLEClient(
    private val transport: BMSBLETransport,
    private val timing: TimingConfig = TimingConfig.STANDARD,
    private val clockSec: () -> Double = { System.nanoTime() / 1_000_000_000.0 }
) {
    data class TimingConfig(
        val watchdogTickSec: Double = 0.5,
        val staleFrameMinTimeoutSec: Double = 15.0,
        val writeModeFlipTimeoutSec: Double = 4.5,
        val reconnectBaseDelaySec: Double = 2.0,
        val reconnectMaxDelaySec: Double = 20.0
    ) {
        companion object {
            val STANDARD = TimingConfig()
        }
    }

    private val worker = Executors.newSingleThreadScheduledExecutor { r ->
        Thread(r, "NinebotDash-BMSClient").apply { isDaemon = true }
    }
    private val stateLock = Any()

    private var driver: BMSDriver = BMSDriverRegistry.makeDriver(BMSKind.AUTO)
    private var activeConfig: BMSConfig = BMSConfig.DEFAULT

    private var userWantsConnection = false
    private var backgroundStandbyMode = false
    private var deferredReconnectAfterStandby = false
    private var hasSentInitialHandshake = false
    private var isReconnectingDisconnect = false
    private var reconnectAttempt = 0
    private val reconnectBackoff = ReconnectBackoffTracker()
    private var connectedAtUptimeSec = 0.0
    private var lastValidFrameUptimeSec: Double? = null
    private var lastPollUptimeSec: Double? = null
    private var channelGeneration: Long = 0L
    private var preferWriteWithResponse = false
    private var hasFlippedWriteModeInSession = false
    private var watchdogFuture: ScheduledFuture<*>? = null
    private var reconnectFuture: ScheduledFuture<*>? = null
    private val pendingTailFutures = ArrayList<ScheduledFuture<*>>()

    private var _state: BMSConnectionState = BMSConnectionState.Disconnected
    private var _connectedDeviceID: String? = null
    private var _connectionGeneration: Long = 0L
    /** Monotonic connection request token incremented on every connect/reconnect/disconnect (NAV-14). */
    private var _activeConnectAttemptToken: Long = 0L
    /** Attempt token of the currently established live session, or null when not connected. */
    private var _connectedAttemptToken: Long? = null
    /** Target device UUID bound when the current connection request started (null for first-time discovery). */
    private var expectedTargetDeviceID: String? = null
    private var _rawTelemetry = BMSTelemetry()
    private var _telemetry = BMSTelemetry()
    private var _peakPowerWatts: Double = 0.0
    private var _peakRegenWatts: Double = 0.0
    private var _validFrames: Long = 0L
    private var _droppedBytes: Long = 0L

    var onStateChanged: ((BMSConnectionState) -> Unit)? = null
    var onTelemetryUpdated: ((BMSTelemetry) -> Unit)? = null
    /** Atomic connection + device UUID + generation + telemetry update envelope (NAV-11). */
    var onLiveUpdate: ((BMSLiveUpdateEnvelope) -> Unit)? = null
    var onConnectedDeviceUpdated: ((deviceName: String, deviceID: String) -> Unit)? = null
    /** Generation-bound connected device callback (NAV-14) so UI preferred-device persistence rejects stale callbacks. */
    var onConnectedDeviceUpdatedWithGeneration: ((deviceName: String, deviceID: String, generation: Long) -> Unit)? = null
    var onLog: ((String) -> Unit)? = null

    val state: BMSConnectionState get() = synchronized(stateLock) { _state }
    val connectedDeviceID: String? get() = synchronized(stateLock) { _connectedDeviceID }
    val connectionGeneration: Long get() = synchronized(stateLock) { _connectionGeneration }
    val telemetry: BMSTelemetry get() = synchronized(stateLock) { _telemetry }
    val frameStats: Pair<Long, Long> get() = synchronized(stateLock) { _validFrames to _droppedBytes }

    init {
        wireTransportCallbacks()
    }

    private data class PolarityUpdate(
        val telemetry: BMSTelemetry,
        val state: BMSConnectionState,
        val deviceID: String?,
        val generation: Long
    )

    private data class ConnectTransition(
        val telemetry: BMSTelemetry,
        val generation: Long,
        val attemptToken: Long,
        val stateChanged: Boolean
    )

    private data class StateTransition(
        val telemetry: BMSTelemetry,
        val generation: Long,
        val stateChanged: Boolean
    )

    fun updateConfig(config: BMSConfig) {
        worker.execute {
            val normalized = config.normalized()
            val prevTargetID = activeConfig.preferredDeviceID?.trim()?.takeIf { it.isNotEmpty() }
            val nextTargetID = normalized.preferredDeviceID?.trim()?.takeIf { it.isNotEmpty() }
            val connectedID = synchronized(stateLock) { _connectedDeviceID }?.trim()?.takeIf { it.isNotEmpty() }
            val connectedMismatch = nextTargetID != null && connectedID != null &&
                !connectedID.equals(nextTargetID, ignoreCase = true)
            // When already connected to `connectedID`, filling in the same MAC (`null -> connectedID`)
            // is a harmless bind-back and MUST NOT disconnect the live link.
            val targetChanged = when {
                connectedID != null && nextTargetID != null -> !connectedID.equals(nextTargetID, ignoreCase = true)
                else -> (prevTargetID != null || nextTargetID != null) &&
                    !(prevTargetID != null && nextTargetID != null && prevTargetID.equals(nextTargetID, ignoreCase = true))
            }
            val kindChanged = activeConfig.kind != normalized.kind
            val matchCodeChanged = activeConfig.lanbaoMatchCode != normalized.lanbaoMatchCode
            val polarityChanged = activeConfig.invertCurrentDirection != normalized.invertCurrentDirection

            if (userWantsConnection && normalized.enabled && normalized.isDeviceConfigured &&
                (targetChanged || connectedMismatch || kindChanged || matchCodeChanged)
            ) {
                emitLog("检测到 BMS 目标或协议变更，主动断开旧连接并切换新目标")
                connectOnWorker(normalized, disconnectExistingFirst = true)
                return@execute
            }

            activeConfig = normalized
            if ((kindChanged || matchCodeChanged) && !userWantsConnection) {
                driver = BMSDriverRegistry.makeDriver(normalized.kind, normalized.lanbaoMatchCode)
            }
            if (polarityChanged) {
                val updated = synchronized(stateLock) {
                    _peakPowerWatts = 0.0
                    _peakRegenWatts = 0.0
                    if (!_rawTelemetry.hasValidBatteryData) {
                        _telemetry = _telemetry.copy(peakPowerWatts = 0.0, peakRegenWatts = 0.0)
                        return@synchronized null
                    }
                    val polarized = _rawTelemetry.withCurrentPolarity(normalized.invertCurrentDirection)
                    polarized.dischargePowerWatts?.let { p ->
                        if (p > _peakPowerWatts) _peakPowerWatts = p
                        if (p < _peakRegenWatts) _peakRegenWatts = p
                    }
                    _telemetry = polarized.copy(
                        peakPowerWatts = _peakPowerWatts,
                        peakRegenWatts = _peakRegenWatts,
                        sourceDeviceUUID = _connectedDeviceID,
                        connectionGeneration = _connectionGeneration
                    )
                    PolarityUpdate(_telemetry, _state, _connectedDeviceID, _connectionGeneration)
                }
                if (updated != null) {
                    onTelemetryUpdated?.invoke(updated.telemetry)
                    emitLiveUpdate(updated.state, updated.deviceID, updated.generation, updated.telemetry)
                }
            }
        }
    }

    fun connect(config: BMSConfig) {
        worker.execute {
            val normalized = config.normalized()
            val hadExistingLink = synchronized(stateLock) {
                _state.isConnected || _state is BMSConnectionState.Connecting || _connectedDeviceID != null
            }
            connectOnWorker(normalized, disconnectExistingFirst = hadExistingLink)
        }
    }

    private fun connectOnWorker(normalized: BMSConfig, disconnectExistingFirst: Boolean) {
        if (!normalized.isDeviceConfigured) {
            setState(BMSConnectionState.Error("请先扫描并选择蓝牙 BMS / 计量模块"))
            return
        }

        cancelTimers()
        activeConfig = normalized
        driver = BMSDriverRegistry.makeDriver(normalized.kind, normalized.lanbaoMatchCode)
        driver.reset()
        userWantsConnection = true
        isReconnectingDisconnect = false
        reconnectAttempt = 0
        reconnectBackoff.reset()
        connectedAtUptimeSec = 0.0
        lastValidFrameUptimeSec = null
        lastPollUptimeSec = null
        preferWriteWithResponse = false
        hasFlippedWriteModeInSession = false
        expectedTargetDeviceID = normalized.preferredDeviceID?.trim()?.takeIf { it.isNotEmpty() }

        val transition = synchronized(stateLock) {
            _activeConnectAttemptToken += 1L
            _connectedAttemptToken = null
            _connectionGeneration += 1L
            _connectedDeviceID = null
            _peakPowerWatts = 0.0
            _peakRegenWatts = 0.0
            _rawTelemetry = _rawTelemetry.clearLiveReadings().copy(
                detectedKind = null,
                detectedProtocolLabel = null,
                deviceModel = null,
                firmwareVersion = null,
                sourceDeviceUUID = null,
                connectionGeneration = _connectionGeneration
            )
            _telemetry = _rawTelemetry
            val changed = _state != BMSConnectionState.Connecting
            _state = BMSConnectionState.Connecting
            ConnectTransition(_telemetry, _connectionGeneration, _activeConnectAttemptToken, changed)
        }
        if (disconnectExistingFirst) {
            isReconnectingDisconnect = true
            transport.disconnect()
            isReconnectingDisconnect = false
        }
        onTelemetryUpdated?.invoke(transition.telemetry)
        if (transition.stateChanged) {
            onStateChanged?.invoke(BMSConnectionState.Connecting)
        }
        emitLiveUpdate(BMSConnectionState.Connecting, null, transition.generation, transition.telemetry)

        val label = normalized.deviceNameHint.ifEmpty {
            normalized.preferredDeviceID ?: normalized.kind.displayName
        }
        emitLog("正在连接蓝牙 BMS / 计量模块（${normalized.kind.displayName} · 目标=$label）")
        transport.connect(
            deviceID = normalized.preferredDeviceID,
            nameHint = normalized.deviceNameHint,
            profile = driver.bleProfileForDeviceNameHint(normalized.deviceNameHint),
            attemptToken = transition.attemptToken
        )
    }

    fun disconnect() {
        worker.execute {
            userWantsConnection = false
            deferredReconnectAfterStandby = false
            hasSentInitialHandshake = false
            isReconnectingDisconnect = false
            reconnectAttempt = 0
            reconnectBackoff.reset()
            cancelTimers()
            driver.reset()
            lastValidFrameUptimeSec = null
            lastPollUptimeSec = null
            expectedTargetDeviceID = null
            val transition = synchronized(stateLock) {
                _activeConnectAttemptToken += 1L
                _connectedAttemptToken = null
                _connectionGeneration += 1L
                _connectedDeviceID = null
                _peakPowerWatts = 0.0
                _peakRegenWatts = 0.0
                _rawTelemetry = _rawTelemetry.clearLiveReadings().copy(
                    sourceDeviceUUID = null,
                    connectionGeneration = _connectionGeneration
                )
                _telemetry = _rawTelemetry
                val changed = _state != BMSConnectionState.Disconnected
                _state = BMSConnectionState.Disconnected
                StateTransition(_telemetry, _connectionGeneration, changed)
            }
            onTelemetryUpdated?.invoke(transition.telemetry)
            transport.disconnect()
            if (transition.stateChanged) {
                onStateChanged?.invoke(BMSConnectionState.Disconnected)
            }
            emitLiveUpdate(BMSConnectionState.Disconnected, null, transition.generation, transition.telemetry)
            emitLog("已主动断开蓝牙 BMS 连接")
        }
    }

    fun resetTripPeaks() {
        worker.execute {
            val updated = synchronized(stateLock) {
                _peakPowerWatts = 0.0
                _peakRegenWatts = 0.0
                _telemetry = _telemetry.copy(peakPowerWatts = 0.0, peakRegenWatts = 0.0)
                PolarityUpdate(_telemetry, _state, _connectedDeviceID, _connectionGeneration)
            }
            onTelemetryUpdated?.invoke(updated.telemetry)
            emitLiveUpdate(updated.state, updated.deviceID, updated.generation, updated.telemetry)
        }
    }

    fun setVehicleMoving(moving: Boolean?) {
        worker.execute {
            (driver as? YanyangBMSDriver)?.setVehicleMoving(moving)
        }
    }

    fun shutdown() {
        disconnect()
        worker.shutdown()
    }

    /**
     * Suspends periodic BMS polling, watchdog timers, and reconnect loops while the app is
     * backgrounded without active projection or HTTP preview clients.
     */
    fun setBackgroundStandbyMode(enabled: Boolean) {
        worker.execute {
            if (backgroundStandbyMode == enabled) return@execute
            backgroundStandbyMode = enabled
            if (enabled) {
                val hadPendingReconnect = (reconnectFuture != null)
                cancelTimers()
                if (userWantsConnection && !state.isConnected && hadPendingReconnect) {
                    deferredReconnectAfterStandby = true
                }
                if (userWantsConnection) {
                    emitLog("未推流退入后台，蓝牙 BMS 已进入低功耗待机（暂停轮询与后台重连）")
                }
            } else {
                if (!userWantsConnection) {
                    deferredReconnectAfterStandby = false
                    return@execute
                }
                val now = clockSec()
                if (state.isConnected) {
                    connectedAtUptimeSec = now
                    if (lastValidFrameUptimeSec != null) {
                        lastValidFrameUptimeSec = now
                    }
                    lastPollUptimeSec = null
                    emitLog("回到前台或开始推流，蓝牙 BMS 已恢复电量采集")
                    startWatchdogOnWorker()
                    if (!hasSentInitialHandshake || lastValidFrameUptimeSec == null) {
                        hasSentInitialHandshake = true
                        val handshake = driver.initialHandshakeFrames()
                        if (handshake.isNotEmpty()) {
                            sendFramesOnWorker(handshake, now)
                        }
                    } else {
                        val pollFrames = driver.nextPollFrames(
                            uptimeSec = now,
                            connectedAtUptimeSec = connectedAtUptimeSec,
                            lastValidFrameUptimeSec = lastValidFrameUptimeSec,
                            lastPollUptimeSec = null,
                            pollIntervalSec = activeConfig.pollIntervalSec
                        )
                        if (pollFrames.isNotEmpty()) {
                            sendFramesOnWorker(pollFrames, now)
                        }
                    }
                } else {
                    deferredReconnectAfterStandby = false
                    reconnectFuture?.cancel(false)
                    reconnectFuture = null
                    reconnectBackoff.reset()
                    if (state is BMSConnectionState.Connecting) return@execute
                    reconnectAttempt = 0
                    isReconnectingDisconnect = false
                    expectedTargetDeviceID = activeConfig.preferredDeviceID?.trim()?.takeIf { it.isNotEmpty() }
                    val attemptToken = synchronized(stateLock) {
                        _activeConnectAttemptToken += 1L
                        _connectedAttemptToken = null
                        _activeConnectAttemptToken
                    }
                    setState(BMSConnectionState.Connecting)
                    emitLog("回到前台或开始推流，蓝牙 BMS 已重置退避并立即重连…")
                    transport.connect(
                        deviceID = activeConfig.preferredDeviceID,
                        nameHint = activeConfig.deviceNameHint,
                        profile = driver.bleProfileForDeviceNameHint(activeConfig.deviceNameHint),
                        attemptToken = attemptToken
                    )
                }
            }
        }
    }

    fun syncBarrier() {
        runCatching { worker.submit {}.get(3, TimeUnit.SECONDS) }
    }

    private fun wireTransportCallbacks() {
        transport.onConnectedAttempt = { attemptToken, name, id, serviceUUID ->
            worker.execute { handleConnectedOnWorker(attemptToken, name, id, serviceUUID) }
        }
        transport.onDisconnectedAttempt = { attemptToken, reason ->
            worker.execute { handleDisconnectedOnWorker(attemptToken, reason) }
        }
        transport.onNotificationAttempt = { attemptToken, chunk ->
            worker.execute { handleNotificationOnWorker(attemptToken, chunk) }
        }
        // Fallback wiring for legacy transports that only emit un-tokenized callbacks:
        // capture active attempt token synchronously at callback origin BEFORE hopping onto worker.
        transport.onConnected = { name, id, serviceUUID ->
            val capturedToken = synchronized(stateLock) { _activeConnectAttemptToken }
            worker.execute { handleConnectedOnWorker(capturedToken, name, id, serviceUUID) }
        }
        transport.onDisconnected = { reason ->
            val capturedToken = synchronized(stateLock) { _activeConnectAttemptToken }
            worker.execute { handleDisconnectedOnWorker(capturedToken, reason) }
        }
        transport.onNotification = { chunk ->
            val capturedToken = synchronized(stateLock) { _connectedAttemptToken ?: 0L }
            worker.execute { handleNotificationOnWorker(capturedToken, chunk) }
        }
        transport.onLog = { msg -> emitLog(msg) }
    }

    private fun handleConnectedOnWorker(
        attemptToken: Long,
        deviceName: String,
        deviceID: String,
        activeServiceUUID: String?
    ) {
        if (!userWantsConnection) return
        val currentToken = synchronized(stateLock) { _activeConnectAttemptToken }
        if (attemptToken == 0L || attemptToken != currentToken) return

        val resolvedID = deviceID.trim().takeIf { it.isNotEmpty() }
        // NAV-14 / NAV-17: When user explicitly requested a target UUID, reject callbacks from any other device UUID,
        // and actively disconnect + recover rather than leaving the client permanently stuck in Connecting.
        val expected = expectedTargetDeviceID
        if (!expected.isNullOrEmpty()) {
            if (resolvedID == null || !resolvedID.equals(expected, ignoreCase = true)) {
                emitLog("收到非目标 BMS 设备建链回调（实际=${resolvedID ?: "未知"}，预期=$expected），已安全断开并恢复目标连接")
                forceReconnectOnWorker("目标 BMS 设备 UUID 不匹配")
                return
            }
        }

        cancelTimers()
        driver.reset()
        driver.onConnected(deviceName, activeServiceUUID)
        channelGeneration += 1L
        isReconnectingDisconnect = false
        reconnectAttempt = 0
        reconnectBackoff.reset()
        val now = clockSec()
        connectedAtUptimeSec = now
        lastValidFrameUptimeSec = null
        lastPollUptimeSec = null
        preferWriteWithResponse = false
        hasFlippedWriteModeInSession = false

        val displayLabel = deviceName.ifEmpty {
            activeConfig.deviceNameHint.ifEmpty { activeConfig.kind.displayName }
        }
        val nextState = BMSConnectionState.Connected(displayLabel)
        val transition = synchronized(stateLock) {
            _connectedAttemptToken = attemptToken
            _connectionGeneration += 1L
            _connectedDeviceID = resolvedID
            _peakPowerWatts = 0.0
            _peakRegenWatts = 0.0
            _rawTelemetry = _rawTelemetry.clearLiveReadings().copy(
                sourceDeviceUUID = resolvedID,
                connectionGeneration = _connectionGeneration
            )
            _telemetry = _rawTelemetry
            val changed = _state != nextState
            _state = nextState
            StateTransition(_telemetry, _connectionGeneration, changed)
        }
        onTelemetryUpdated?.invoke(transition.telemetry)
        if (transition.stateChanged) {
            onStateChanged?.invoke(nextState)
        }
        emitLiveUpdate(nextState, resolvedID, transition.generation, transition.telemetry)
        emitLog("蓝牙 BMS 已建链（$displayLabel · 服务=${activeServiceUUID ?: "默认"}），开始只读采集电量…")
        CustomDiagnosticLogStore.shared.log(
            CustomDiagLevel.INFO,
            CustomDiagModule.YYBMS,
            "bms_connected",
            kv = mapOf(
                "kind" to activeConfig.kind.name,
                "device" to CustomDiagnosticSanitizer.fingerprintDeviceID(resolvedID ?: deviceID),
                "service" to (activeServiceUUID ?: "default")
            )
        )
        val trimmedName = deviceName.trim()
        onConnectedDeviceUpdated?.invoke(trimmedName, deviceID)
        onConnectedDeviceUpdatedWithGeneration?.invoke(trimmedName, deviceID, transition.generation)

        hasSentInitialHandshake = false
        if (!backgroundStandbyMode) {
            hasSentInitialHandshake = true
            val handshake = driver.initialHandshakeFrames()
            sendFramesOnWorker(handshake, now)
            startWatchdogOnWorker()
        }
    }

    private fun handleDisconnectedOnWorker(attemptToken: Long, reason: String?) {
        val currentToken = synchronized(stateLock) { _activeConnectAttemptToken }
        if (attemptToken == 0L || attemptToken != currentToken) return

        if (isReconnectingDisconnect) {
            isReconnectingDisconnect = false
            return
        }
        cancelTimers()
        driver.reset()
        hasSentInitialHandshake = false
        lastValidFrameUptimeSec = null
        lastPollUptimeSec = null

        val cleared = synchronized(stateLock) {
            _connectedAttemptToken = null
            _connectionGeneration += 1L
            _connectedDeviceID = null
            _peakPowerWatts = 0.0
            _peakRegenWatts = 0.0
            _rawTelemetry = _rawTelemetry.clearLiveReadings().copy(
                sourceDeviceUUID = null,
                connectionGeneration = _connectionGeneration
            )
            _telemetry = _rawTelemetry
            _telemetry to _connectionGeneration
        }
        onTelemetryUpdated?.invoke(cleared.first)
        emitLiveUpdate(BMSConnectionState.Disconnected, null, cleared.second, cleared.first)
        CustomDiagnosticLogStore.shared.log(
            CustomDiagLevel.INFO,
            CustomDiagModule.YYBMS,
            "bms_disconnected",
            kv = mapOf(
                "reason" to (reason ?: "unknown"),
                "userWants" to userWantsConnection.toString()
            )
        )

        if (!userWantsConnection) {
            if (state != BMSConnectionState.Disconnected) {
                setState(BMSConnectionState.Disconnected)
            }
            return
        }
        scheduleReconnectOnWorker(reason ?: "连接中断")
    }

    private fun handleNotificationOnWorker(attemptToken: Long, chunk: ByteArray) {
        if (!userWantsConnection || !state.isConnected || backgroundStandbyMode) return
        val activeConnectedToken = synchronized(stateLock) { _connectedAttemptToken }
        if (attemptToken == 0L || activeConnectedToken != attemptToken) return

        val nowUptime = clockSec()
        val nowWall = System.currentTimeMillis()
        var decodeResult = BMSDecodeResult()
        var snapshot: PolarityUpdate? = null

        val invertPolarity = activeConfig.invertCurrentDirection
        synchronized(stateLock) {
            val pair = driver.ingestNotification(chunk, _rawTelemetry, nowWall, nowUptime)
            _rawTelemetry = pair.first
            decodeResult = pair.second
            if (decodeResult.validFrames > 0) _validFrames += decodeResult.validFrames
            if (decodeResult.droppedBytes > 0) _droppedBytes += decodeResult.droppedBytes
            if (decodeResult.telemetryUpdated) {
                val polarized = _rawTelemetry.withCurrentPolarity(invertPolarity)
                polarized.dischargePowerWatts?.let { p ->
                    if (p > _peakPowerWatts) _peakPowerWatts = p
                    if (p < _peakRegenWatts) _peakRegenWatts = p
                }
                _telemetry = polarized.copy(
                    peakPowerWatts = _peakPowerWatts,
                    peakRegenWatts = _peakRegenWatts,
                    sourceDeviceUUID = _connectedDeviceID,
                    connectionGeneration = _connectionGeneration
                )
                snapshot = PolarityUpdate(_telemetry, _state, _connectedDeviceID, _connectionGeneration)
            }
        }

        decodeResult.diagnosticMessage?.let { emitLog(it) }
        if (decodeResult.validFrames > 0) {
            val wasFirst = (lastValidFrameUptimeSec == null)
            lastValidFrameUptimeSec = nowUptime
            if (wasFirst && decodeResult.protocolLabel != null) {
                emitLog("BMS 协议数据就绪：${decodeResult.protocolLabel}")
                CustomDiagnosticLogStore.shared.log(
                    CustomDiagLevel.INFO,
                    CustomDiagModule.YYBMS,
                    "bms_protocol_ready",
                    kv = mapOf("protocol" to decodeResult.protocolLabel!!)
                )
            }
        }
        snapshot?.let { snap ->
            onTelemetryUpdated?.invoke(snap.telemetry)
            emitLiveUpdate(snap.state, snap.deviceID, snap.generation, snap.telemetry)
        }
    }

    private fun sendFramesOnWorker(frames: List<ByteArray>, now: Double) {
        if (frames.isEmpty() || backgroundStandbyMode) return
        lastPollUptimeSec = now
        val mode = preferWriteWithResponse
        val generation = channelGeneration
        frames.forEachIndexed { idx, frame ->
            if (idx == 0) {
                transport.write(frame, mode)
            } else {
                var scheduledRef: ScheduledFuture<*>? = null
                val fut = worker.schedule({
                    scheduledRef?.let { pendingTailFutures.remove(it) }
                    if (userWantsConnection && state.isConnected && !backgroundStandbyMode && channelGeneration == generation) {
                        transport.write(frame, preferWriteWithResponse)
                    }
                }, idx * 140L, TimeUnit.MILLISECONDS)
                scheduledRef = fut
                pendingTailFutures.add(fut)
            }
        }
    }

    private fun startWatchdogOnWorker() {
        watchdogFuture?.cancel(false)
        val intervalMs = max(50L, (timing.watchdogTickSec * 1000.0).roundToLong())
        watchdogFuture = worker.scheduleAtFixedRate(
            { handleWatchdogTickOnWorker() },
            intervalMs,
            intervalMs,
            TimeUnit.MILLISECONDS
        )
    }

    private fun handleWatchdogTickOnWorker() {
        if (!userWantsConnection || !state.isConnected) return
        val now = clockSec()

        // 1. Auto-flip BLE write mode once if no valid reply after initial handshake
        if (lastValidFrameUptimeSec == null &&
            !hasFlippedWriteModeInSession &&
            connectedAtUptimeSec > 0.0 &&
            (now - connectedAtUptimeSec) >= timing.writeModeFlipTimeoutSec
        ) {
            hasFlippedWriteModeInSession = true
            preferWriteWithResponse = !preferWriteWithResponse
            val modeName = if (preferWriteWithResponse) "Write With Response" else "Write Without Response"
            emitLog("BMS 暂未收到回包，自动切换 BLE 写入模式为「$modeName」重试…")
            val retryFrames = driver.initialHandshakeFrames()
            if (retryFrames.isNotEmpty()) {
                sendFramesOnWorker(retryFrames, now)
            }
            return
        }

        // 2. Try unused read channels only until the first valid frame on this connection,
        //    otherwise trigger silent-disconnect watchdog reconnect.
        val staleTimeout = max(timing.staleFrameMinTimeoutSec, activeConfig.pollIntervalSec * 4.0)
        val ref = lastValidFrameUptimeSec ?: connectedAtUptimeSec
        if (ref > 0.0 && (now - ref) >= staleTimeout) {
            if (lastValidFrameUptimeSec == null && transport.tryNextReadChannel()) {
                cancelTimers()
                hasSentInitialHandshake = false
                channelGeneration += 1L
                setState(BMSConnectionState.Connecting)
                emitLog("当前 BMS 通道未收到有效回包，正在尝试下一蓝牙通道")
                return
            }
            val reason = if (lastValidFrameUptimeSec == null) "未收到 BMS 数据回包" else "BMS 数据超时中断"
            emitLog(String.format(Locale.US, "蓝牙 BMS 超过 %.0fs 无有效帧，主动断开重连（%s）", staleTimeout, reason))
            forceReconnectOnWorker(reason)
            return
        }

        // 3. Periodic read-only poll
        val pollFrames = driver.nextPollFrames(
            uptimeSec = now,
            connectedAtUptimeSec = connectedAtUptimeSec,
            lastValidFrameUptimeSec = lastValidFrameUptimeSec,
            lastPollUptimeSec = lastPollUptimeSec,
            pollIntervalSec = activeConfig.pollIntervalSec
        )
        if (pollFrames.isNotEmpty()) {
            sendFramesOnWorker(pollFrames, now)
        }
    }

    private fun forceReconnectOnWorker(reason: String) {
        cancelTimers()
        isReconnectingDisconnect = true
        val cleared = synchronized(stateLock) {
            _activeConnectAttemptToken += 1L
            _connectedAttemptToken = null
            _connectionGeneration += 1L
            _connectedDeviceID = null
            _peakPowerWatts = 0.0
            _peakRegenWatts = 0.0
            _rawTelemetry = _rawTelemetry.clearLiveReadings().copy(
                sourceDeviceUUID = null,
                connectionGeneration = _connectionGeneration
            )
            _telemetry = _rawTelemetry
            _telemetry to _connectionGeneration
        }
        transport.disconnect()
        onTelemetryUpdated?.invoke(cleared.first)
        emitLiveUpdate(BMSConnectionState.Disconnected, null, cleared.second, cleared.first)
        scheduleReconnectOnWorker(reason)
    }

    private val usesDefaultReconnectTiming: Boolean
        get() = abs(timing.reconnectBaseDelaySec - TimingConfig.STANDARD.reconnectBaseDelaySec) < 0.0001 &&
            abs(timing.reconnectMaxDelaySec - TimingConfig.STANDARD.reconnectMaxDelaySec) < 0.0001

    private fun scheduleReconnectOnWorker(reason: String) {
        reconnectFuture?.cancel(false)
        if (!userWantsConnection) return
        if (backgroundStandbyMode) {
            deferredReconnectAfterStandby = true
            setState(BMSConnectionState.Reconnecting(reconnectAttempt, "后台低功耗待机暂停重连"))
            return
        }
        reconnectAttempt += 1
        val delaySec: Double
        val stageSuffix: String
        if (usesDefaultReconnectTiming) {
            val nowMs = (clockSec() * 1000.0).roundToLong()
            val decision = reconnectBackoff.nextDelay(nowMs = nowMs, isBackground = backgroundStandbyMode)
            delaySec = decision.delaySec
            stageSuffix = " [backoff=${decision.stage.tag}]"
        } else {
            val expFactor = 1.6.pow(min(reconnectAttempt - 1, 6))
            delaySec = min(timing.reconnectMaxDelaySec, timing.reconnectBaseDelaySec * expFactor)
            stageSuffix = ""
        }
        setState(BMSConnectionState.Reconnecting(reconnectAttempt, reason))
        emitLog(String.format(Locale.US, "蓝牙 BMS 将在 %.1fs 后尝试第 %d 次自动重连（原因：%s）%s", delaySec, reconnectAttempt, reason, stageSuffix))
        CustomDiagnosticLogStore.shared.log(
            CustomDiagLevel.INFO,
            CustomDiagModule.YYBMS,
            "bms_reconnect_scheduled",
            kv = mapOf(
                "attempt" to reconnectAttempt.toString(),
                "delaySec" to String.format(Locale.US, "%.2f", delaySec),
                "reason" to reason
            )
        )

        reconnectFuture = worker.schedule({
            if (!userWantsConnection) return@schedule
            isReconnectingDisconnect = false
            expectedTargetDeviceID = activeConfig.preferredDeviceID?.trim()?.takeIf { it.isNotEmpty() }
            val attemptToken = synchronized(stateLock) {
                _activeConnectAttemptToken += 1L
                _connectedAttemptToken = null
                _activeConnectAttemptToken
            }
            setState(BMSConnectionState.Connecting)
            transport.connect(
                deviceID = activeConfig.preferredDeviceID,
                nameHint = activeConfig.deviceNameHint,
                profile = driver.bleProfileForDeviceNameHint(activeConfig.deviceNameHint),
                attemptToken = attemptToken
            )
        }, (delaySec * 1000.0).roundToLong(), TimeUnit.MILLISECONDS)
    }

    private fun cancelTimers() {
        watchdogFuture?.cancel(false)
        watchdogFuture = null
        reconnectFuture?.cancel(false)
        reconnectFuture = null
        for (fut in pendingTailFutures) {
            fut.cancel(false)
        }
        pendingTailFutures.clear()
    }

    private fun setState(newState: BMSConnectionState) {
        val update = synchronized(stateLock) {
            if (_state == newState) {
                null
            } else {
                _state = newState
                PolarityUpdate(_telemetry, _state, _connectedDeviceID, _connectionGeneration)
            }
        }
        if (update != null) {
            onStateChanged?.invoke(newState)
            emitLiveUpdate(update.state, update.deviceID, update.generation, update.telemetry)
        }
    }

    private fun emitLiveUpdate(
        state: BMSConnectionState,
        deviceID: String?,
        generation: Long,
        telemetry: BMSTelemetry
    ) {
        onLiveUpdate?.invoke(
            BMSLiveUpdateEnvelope(
                telemetry = telemetry,
                state = state,
                deviceUUID = deviceID,
                connectionGeneration = generation,
                capturedUptimeSec = clockSec()
            )
        )
    }

    private fun emitLog(message: String) {
        onLog?.invoke(message)
    }
}
