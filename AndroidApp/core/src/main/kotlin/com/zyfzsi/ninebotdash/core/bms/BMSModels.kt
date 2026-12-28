// Copyright (c) 2026 Fancy (zyfzsi) <https://github.com/zyfzsi/NinebotDash>
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License v3.0 with additional terms under Section 7 (see NOTICE).

package com.zyfzsi.ninebotdash.core.bms

import com.zyfzsi.ninebotdash.core.battery.BatteryChemistry
import com.zyfzsi.ninebotdash.core.ble.BLEAdapterState
import com.zyfzsi.ninebotdash.core.ble.BLEDiscoveredDevice
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Supported smart BLE BMS protection board & metering module families (extensible read-only driver registry).
 * Exact 1:1 Kotlin port of Swift `BMSModels.swift`.
 * Protocol specs reference open-source `patman15/aiobmsble`, `syssi/esphome-*-bms`, & `maibms`.
 */
enum class BMSKind(
    val rawValue: String,
    val displayName: String,
    val shortBadge: String,
    val subtitle: String
) {
    AUTO(
        "auto",
        "自动识别（推荐）",
        "自动",
        "建链后自动探测极空 / 嘉佰达 / 蚂蚁 / 达锂 / 天邦达 / 彦阳 / 蓝宝 / 陆行 / 里德计量器协议（改蓝牙名亦可识别）"
    ),
    JIKONG(
        "jikong",
        "极空 BMS (JK)",
        "极空",
        "支持极空 JK02 24S 与 32S 主动均衡板（自动识别固件版本偏移）"
    ),
    JBD(
        "jbd",
        "嘉佰达 / 小象 (JBD)",
        "嘉佰达",
        "支持嘉佰达 / 小象 / LLT Power / Overkill 保护板（兼容 0.01A/0.1A 量纲）"
    ),
    ANT(
        "ant",
        "蚂蚁 BMS (ANT)",
        "蚂蚁",
        "自动读取新旧蚂蚁协议，支持 FFE0/FFE1、FFE2/FFE3、FFE4/FFE5 与 FFF0/FFF3-FFF4 备用通道"
    ),
    DALY(
        "daly",
        "达锂 / 百衡 (Daly)",
        "达锂",
        "自动兼容达锂/百衡 Modbus（0xD2 / 0x81）与经典 0xA5 三代协议"
    ),
    TIANPOWER(
        "tianpower",
        "天邦达 (TianPower)",
        "天邦达",
        "支持天邦达（TP_*）智能锂电保护板"
    ),
    YANYANG(
        "yanyang",
        "彦阳 BMS (YYBMS)",
        "彦阳",
        "支持武汉彦阳 YYBMS / Heltec 智能保护板（BLE Modbus RTU 只读协议）"
    ),
    LANBAO(
        "lanbao",
        "蓝宝计量板 (Lanbao)",
        "蓝宝",
        "支持蓝宝（BLUEBABE）FA50 双表蓝牙计量模块（兼容中继 BMS 单体/压差，支持自定义匹配码）"
    ),
    LUXING(
        "luxing",
        "陆行电量计 (LuXing)",
        "陆行",
        "支持陆行（EM2APP / EM02）蓝牙电量计（Modbus RTU 只读协议，兼容中继 BMS 单体与温度）"
    ),
    LSD(
        "lsd",
        "里德计量器 (e管家)",
        "里德",
        "支持里德（LDEMO / LM2xxx）LSD 帧蓝牙计量器，适配极核 AE5 等车型（e管家 FF00 只读协议，兼容实时电压 / 电流 / SOC / 容量 / 温度）"
    );

    companion object {
        val concreteKinds: List<BMSKind> = listOf(JIKONG, JBD, ANT, DALY, TIANPOWER, YANYANG, LANBAO, LUXING, LSD)

        fun fromRaw(raw: String?): BMSKind =
            entries.firstOrNull { it.rawValue == raw } ?: AUTO
    }
}

/** Persisted user configuration for independent Bluetooth Smart BMS / metering module telemetry. */
data class BMSConfig(
    val enabled: Boolean = false,
    val kind: BMSKind = BMSKind.AUTO,
    val deviceNameHint: String = "",
    val preferredDeviceID: String? = null,
    val pollIntervalSec: Double = 3.0,
    val autoConnectOnStream: Boolean = true,
    val usePowerFallbackWhenNoVehicleOrController: Boolean = true,
    val invertCurrentDirection: Boolean = false,
    val lanbaoMatchCode: String = ""
) {
    val isDeviceConfigured: Boolean
        get() = deviceNameHint.trim().isNotEmpty() || !preferredDeviceID.isNullOrBlank()

    fun normalized(): BMSConfig = copy(
        deviceNameHint = deviceNameHint.trim(),
        preferredDeviceID = preferredDeviceID?.trim()?.takeIf { it.isNotEmpty() },
        pollIntervalSec = pollIntervalSec.coerceIn(1.5, 30.0),
        lanbaoMatchCode = lanbaoMatchCode.trim()
    )

    companion object {
        val DEFAULT = BMSConfig()
    }
}

/** Connection lifecycle state for an independent BLE BMS / metering module link. */
sealed class BMSConnectionState {
    data object Disconnected : BMSConnectionState()
    data object Scanning : BMSConnectionState()
    data object Connecting : BMSConnectionState()
    data class Connected(val deviceName: String) : BMSConnectionState()
    data class Reconnecting(val attempt: Int, val reason: String) : BMSConnectionState()
    data class Error(val message: String) : BMSConnectionState()

    val isConnected: Boolean get() = this is Connected
    val isActive: Boolean
        get() = when (this) {
            Scanning, Connecting, is Connected, is Reconnecting -> true
            Disconnected, is Error -> false
        }

    val statusText: String
        get() = when (this) {
            Disconnected -> "未连接"
            Scanning -> "正在搜索附近 BMS / 计量模块…"
            Connecting -> "正在连接 BMS / 计量模块…"
            is Connected -> if (deviceName.isEmpty()) "已连接" else "已连接（$deviceName）"
            is Reconnecting -> "重连中（第 $attempt 次：$reason）"
            is Error -> message
        }
}

/**
 * Normalized live battery telemetry emitted by any smart BMS driver.
 * Sign convention:
 * - [currentAmps]: positive = charging / regen, negative = discharging
 * - [dischargePowerWatts]: positive = motor drive draw, negative = regen / charging
 */
data class BMSTelemetry(
    val socPercent: Int? = null,
    val packVoltageVolts: Double? = null,
    val currentAmps: Double? = null,
    val dischargePowerWatts: Double? = null,
    val peakPowerWatts: Double = 0.0,
    val peakRegenWatts: Double = 0.0,
    val remainingCapacityAh: Double? = null,
    val designCapacityAh: Double? = null,
    val cycleCount: Int? = null,

    val cellCount: Int? = null,
    /** Hardware-reported battery chemistry when available from BMS registers (e.g. Yanyang reg 75). */
    val batteryChemistry: BatteryChemistry? = null,
    val cellVoltagesVolts: List<Double> = emptyList(),
    val minCellVolts: Double? = null,
    val maxCellVolts: Double? = null,
    val deltaCellMillivolts: Int? = null,

    val temperaturesC: List<Double> = emptyList(),
    val mosfetTempC: Double? = null,

    val chargeMosfetOn: Boolean? = null,
    val dischargeMosfetOn: Boolean? = null,
    val balancingActive: Boolean? = null,
    val faultCode: Long = 0L,
    val faultSummary: String? = null,

    val detectedKind: BMSKind? = null,
    val detectedProtocolLabel: String? = null,
    val deviceModel: String? = null,
    val firmwareVersion: String? = null,

    val lastUpdatedMs: Long? = null,
    val lastUpdatedUptimeSec: Double? = null,
    /** Dedicated monotonic uptime stamped ONLY by frames that actually refresh voltage & current (power). */
    val powerUpdatedUptimeSec: Double? = null,
    /** Dedicated monotonic uptime stamped ONLY by frames that actually carry a valid SOC reading. */
    val socUpdatedUptimeSec: Double? = null,
    /** Dedicated monotonic uptime stamped ONLY by frames that actually carry a valid remaining capacity (Ah) reading. */
    val remainingCapacityUpdatedUptimeSec: Double? = null,
    /** True when [remainingCapacityAh] was derived from `designCapacityAh * socPercent / 100` rather than measured by hardware. */
    val isRemainingCapacityDerivedFromSoc: Boolean = false,
    /** Capture-time online BMS peripheral UUID bound atomically when this telemetry snapshot was produced. */
    val sourceDeviceUUID: String? = null,
    /** Capture-time monotonic connection generation bound atomically when this telemetry snapshot was produced. */
    val connectionGeneration: Long? = null,
    /** Unix seconds of the actual cell frame; unrelated notifications reuse this timestamp. */
    val cellDeltaSampleTimestamp: Double? = null
) {
    private val hasAnyFieldLevelTimestamp: Boolean
        get() = powerUpdatedUptimeSec != null ||
            socUpdatedUptimeSec != null ||
            remainingCapacityUpdatedUptimeSec != null

    /**
     * Authoritative monotonic uptime for [dischargePowerWatts] freshness.
     * Uses dedicated [powerUpdatedUptimeSec] whenever stamped by a driver (e.g. [YanyangBMSDriver]);
     * falls back to [lastUpdatedUptimeSec] only for legacy/direct callers that never stamp field-level uptimes.
     */
    val effectivePowerUpdatedUptimeSec: Double?
        get() = powerUpdatedUptimeSec
            ?: if (!hasAnyFieldLevelTimestamp && dischargePowerWatts != null) lastUpdatedUptimeSec else null

    /**
     * Authoritative monotonic uptime for [socPercent] freshness (NAV-08).
     * Never extended by unrelated pack/voltage/current/temperature frames once field-level timestamps are in use.
     */
    val effectiveSocUpdatedUptimeSec: Double?
        get() = socUpdatedUptimeSec
            ?: if (!hasAnyFieldLevelTimestamp && socPercent != null) lastUpdatedUptimeSec else null

    /**
     * Authoritative monotonic uptime for [remainingCapacityAh] freshness (NAV-08 / NAV-11).
     * Never extended by unrelated pack/voltage/current/temperature frames once field-level timestamps are in use,
     * and never treats SOC-derived capacity as independently measured Ah.
     */
    val effectiveRemainingCapacityUpdatedUptimeSec: Double?
        get() {
            if (isRemainingCapacityDerivedFromSoc) return null
            return remainingCapacityUpdatedUptimeSec
                ?: if (!hasAnyFieldLevelTimestamp && remainingCapacityAh != null) lastUpdatedUptimeSec else null
        }

    val hasValidBatteryData: Boolean
        get() = socPercent != null || (packVoltageVolts != null && packVoltageVolts in 10.0..130.0)

    fun withRefreshedDerivedMetrics(): BMSTelemetry {
        var nextPower = dischargePowerWatts
        if (packVoltageVolts != null && currentAmps != null) {
            val p = -(packVoltageVolts * currentAmps)
            nextPower = if (abs(p) < 0.05) 0.0 else p
        }
        var nextMin = minCellVolts
        var nextMax = maxCellVolts
        var nextDelta = deltaCellMillivolts
        if (cellVoltagesVolts.isNotEmpty()) {
            val valid = cellVoltagesVolts.filter { it > 0.5 && it < 5.5 }
            val lo = valid.minOrNull()
            val hi = valid.maxOrNull()
            if (lo != null && hi != null) {
                nextMin = lo
                nextMax = hi
                if (nextDelta == null || nextDelta == 0) {
                    nextDelta = max(0, ((hi - lo) * 1000.0).roundToInt())
                }
            }
        }
        return copy(
            dischargePowerWatts = nextPower,
            minCellVolts = nextMin,
            maxCellVolts = nextMax,
            deltaCellMillivolts = nextDelta
        )
    }

    /**
     * Returns a copy with [currentAmps] and [dischargePowerWatts] flipped when [invert] is true,
     * without mutating raw driver telemetry or clobbering driver-provided cell voltage extremes.
     */
    fun withCurrentPolarity(invert: Boolean): BMSTelemetry {
        val cur = currentAmps
        if (!invert || cur == null) return this
        val flipped = if (cur == 0.0) 0.0 else -cur
        val nextPower = packVoltageVolts?.let { v ->
            val p = -(v * flipped)
            if (abs(p) < 0.05) 0.0 else p
        } ?: dischargePowerWatts
        return copy(currentAmps = flipped, dischargePowerWatts = nextPower)
    }

    fun clearLiveReadings(): BMSTelemetry = copy(
        socPercent = null,
        packVoltageVolts = null,
        currentAmps = null,
        dischargePowerWatts = null,
        peakPowerWatts = 0.0,
        peakRegenWatts = 0.0,
        remainingCapacityAh = null,
        designCapacityAh = null,
        cycleCount = null,
        cellCount = null,
        batteryChemistry = null,
        cellVoltagesVolts = emptyList(),
        minCellVolts = null,
        maxCellVolts = null,
        deltaCellMillivolts = null,
        cellDeltaSampleTimestamp = null,
        temperaturesC = emptyList(),
        mosfetTempC = null,
        chargeMosfetOn = null,
        dischargeMosfetOn = null,
        balancingActive = null,
        faultCode = 0L,
        faultSummary = null,
        lastUpdatedMs = null,
        lastUpdatedUptimeSec = null,
        powerUpdatedUptimeSec = null,
        socUpdatedUptimeSec = null,
        remainingCapacityUpdatedUptimeSec = null,
        isRemainingCapacityDerivedFromSoc = false,
        sourceDeviceUUID = null,
        connectionGeneration = null
    )
}

/**
 * Atomic capture-time BMS update envelope binding telemetry, connection state, peripheral UUID,
 * and monotonic connection generation together so late UI/async deliveries can never
 * re-tag an old battery's sample with a newly connected battery's UUID (NAV-11C).
 */
data class BMSLiveUpdateEnvelope(
    val telemetry: BMSTelemetry,
    val state: BMSConnectionState,
    val deviceUUID: String?,
    val connectionGeneration: Long,
    val capturedUptimeSec: Double
) {
    val sourceDeviceUUID: String? get() = deviceUUID
    val isConnected: Boolean get() = state.isConnected
}

/**
 * Unified BMS target matching policy shared between AndroidBleTransport and SmartBMSBLEClient (NAV-17).
 * - When a non-empty [configuredDeviceID] (UUID/MAC) is explicitly configured, ONLY that exact ID may match
 *   (case-insensitive); same-name devices with different IDs MUST NOT hijack or replace the target.
 * - When [configuredDeviceID] is null/empty (first-time discovery), name-hint matching is permitted.
 */
object BMSDeviceTargetMatcher {
    fun normalizedUUID(raw: String?): String? {
        val trimmed = raw?.trim() ?: return null
        return if (trimmed.isEmpty()) null else trimmed.uppercase()
    }

    fun matchesNameHint(candidateName: String?, targetHint: String?): Boolean {
        val rawTarget = targetHint?.trim() ?: return false
        val rawName = candidateName?.trim() ?: return false
        if (rawTarget.isEmpty() || rawName.isEmpty()) return false
        val target = rawTarget.uppercase()
        val name = rawName.uppercase()
        return name == target || name.contains(target) || target.contains(name)
    }

    fun matches(
        configuredDeviceID: String?,
        nameHint: String?,
        candidateDeviceID: String,
        candidateNames: List<String?>
    ): Boolean {
        val expectedUUID = normalizedUUID(configuredDeviceID)
        if (expectedUUID != null) {
            val actualUUID = normalizedUUID(candidateDeviceID) ?: return false
            return actualUUID == expectedUUID
        }
        for (name in candidateNames) {
            if (matchesNameHint(name, targetHint = nameHint)) {
                return true
            }
        }
        return false
    }
}

/**
 * Discovered BMS BLE candidate preserving both advertisement local name and GAP peripheral name
 * across scan discovery, cached lookup, and lifecycle initiation (NAV-21 / NAV-24).
 */
data class BMSDiscoveredCandidate(
    val peripheralKey: String,
    val advertisedName: String? = null,
    val peripheralName: String? = null
) {
    val normalizedAdvertisedName: String? = advertisedName?.trim()?.takeIf { it.isNotEmpty() }
    val normalizedPeripheralName: String? = peripheralName?.trim()?.takeIf { it.isNotEmpty() }

    val candidateNames: List<String?>
        get() = listOf(normalizedAdvertisedName, normalizedPeripheralName)

    val displayName: String
        get() = normalizedAdvertisedName ?: normalizedPeripheralName ?: ""

    /**
     * Merges a newer split-packet observation field-by-field so a missing [advertisedName] or
     * [peripheralName] in a subsequent packet never overwrites an existing valid name (NAV-24).
     */
    fun merged(with: BMSDiscoveredCandidate): BMSDiscoveredCandidate = BMSDiscoveredCandidate(
        peripheralKey = peripheralKey,
        advertisedName = with.normalizedAdvertisedName ?: normalizedAdvertisedName,
        peripheralName = with.normalizedPeripheralName ?: normalizedPeripheralName
    )

    companion object {
        fun of(
            peripheralKey: String,
            advertisedName: String? = null,
            peripheralName: String? = null
        ): BMSDiscoveredCandidate = BMSDiscoveredCandidate(
            peripheralKey = peripheralKey,
            advertisedName = advertisedName?.trim()?.takeIf { it.isNotEmpty() },
            peripheralName = peripheralName?.trim()?.takeIf { it.isNotEmpty() }
        )
    }
}

/** Per-peripheral cache merging split BLE advertisement and scan-response packets field-by-field (NAV-24). */
class BMSDiscoveredCandidateCache {
    private val entries = LinkedHashMap<String, BMSDiscoveredCandidate>()

    private fun cacheKey(peripheralKey: String): String =
        BMSDeviceTargetMatcher.normalizedUUID(peripheralKey) ?: peripheralKey

    fun upsert(
        peripheralKey: String,
        advertisedName: String? = null,
        peripheralName: String? = null
    ): BMSDiscoveredCandidate {
        val key = cacheKey(peripheralKey)
        val incoming = BMSDiscoveredCandidate.of(
            peripheralKey = peripheralKey,
            advertisedName = advertisedName,
            peripheralName = peripheralName
        )
        val merged = entries[key]?.merged(incoming) ?: incoming
        if (merged.normalizedAdvertisedName != null || merged.normalizedPeripheralName != null) {
            entries[key] = merged
        }
        return merged
    }

    fun candidate(peripheralKey: String, livePeripheralName: String? = null): BMSDiscoveredCandidate {
        val key = cacheKey(peripheralKey)
        val live = BMSDiscoveredCandidate.of(
            peripheralKey = peripheralKey,
            advertisedName = null,
            peripheralName = livePeripheralName
        )
        val cached = entries[key]
        return cached?.merged(live) ?: live
    }

    fun removeAll() {
        entries.clear()
    }
}

/** Observable physical state of the underlying BLE GATT peripheral (NAV-19). */
enum class BMSPhysicalPeripheralState {
    DISCONNECTED,
    CONNECTING,
    CONNECTED,
    DISCONNECTING,
    UNKNOWN
}

/** Physical termination callback kind delivered by BLE stack (NAV-19). */
enum class BMSTerminationEventKind {
    DID_DISCONNECT,
    DID_FAIL_TO_CONNECT
}

/**
 * Production BMS BLE connection lifecycle coordinator used directly by `AndroidBleTransport`
 * (NAV-16 / NAV-17 / NAV-19 / NAV-20 / NAV-21 / NAV-22 / NAV-23 / NAV-25 / NAV-26).
 * Exact 1:1 Kotlin port of Swift `BMSConnectionLifecycleCoordinator`.
 */
class BMSConnectionLifecycleCoordinator {
    companion object {
        const val MAX_CANCEL_DRAIN_RETRIES: Int = 2

        /**
         * Authoritative gate for attempting the next candidate GATT channel on an already-connected BMS link.
         * Must check [remainingChannelCount] directly rather than `profile.additionalChannels`, because drivers
         * like Yanyang declare backup services (`FFF0`) in `fallbackServiceUUIDs` with empty `additionalChannels`.
         */
        fun canAdvanceToNextReadChannel(
            isConnected: Boolean,
            isNotifiedReady: Boolean,
            remainingChannelCount: Int
        ): Boolean = isConnected && isNotifiedReady && remainingChannelCount > 0

        fun channelSignature(serviceUUID: String?, writeUUID: String?, notifyUUID: String): String =
            "${BMSChecksum.normalizeUUID(serviceUUID.orEmpty())}|${BMSChecksum.normalizeUUID(writeUUID.orEmpty())}|${BMSChecksum.normalizeUUID(notifyUUID)}"

        fun notifyCharacteristicKey(serviceUUID: String?, notifyUUID: String): String =
            "${BMSChecksum.normalizeUUID(serviceUUID.orEmpty())}|${BMSChecksum.normalizeUUID(notifyUUID)}"
    }

    enum class LinkPhase {
        CONNECTING,
        CONNECTED,
        READY
    }

    data class ActiveRequest(
        val attemptToken: Long,
        val targetDeviceID: String?,
        val nameHint: String
    )

    data class ActiveLink(
        val attemptToken: Long,
        val peripheralKey: String,
        val phase: LinkPhase,
        val channelToken: Long,
        val hasUnconfirmedPriorCancel: Boolean,
        val usedNotifyKeys: Set<String> = emptySet()
    )

    data class CancellingLink(
        val attemptToken: Long,
        val drainTimeoutCount: Int = 0
    )

    data class DeferredConnect(
        val attemptToken: Long,
        val peripheralKey: String,
        val isSavedUUIDAttempt: Boolean
    )

    sealed class BeginRequestAction {
        data object None : BeginRequestAction()
        data class CancelPeripheral(val peripheralKey: String, val cancelledToken: Long) : BeginRequestAction()
    }

    sealed class InitiateAction {
        data object RejectTargetMismatch : InitiateAction()
        data object IgnoreNoActiveRequest : InitiateAction()
        data class DeferUntilCancelDrains(val peripheralKey: String, val attemptToken: Long) : InitiateAction()
        data class ConnectNow(val peripheralKey: String, val attemptToken: Long) : InitiateAction()
    }

    sealed class DidConnectAction {
        data class ProceedDiscoverServices(val attemptToken: Long, val channelToken: Long) : DidConnectAction()
        data object IgnoreDuplicateOrStale : DidConnectAction()
        data class CancelUnexpectedPeripheral(val peripheralKey: String) : DidConnectAction()
    }

    sealed class ChannelSwitchAction {
        data class Switched(val attemptToken: Long, val channelToken: Long) : ChannelSwitchAction()
        data class ReconnectRequired(val peripheralKey: String, val attemptToken: Long) : ChannelSwitchAction()
        data object IgnoreStale : ChannelSwitchAction()
    }

    sealed class ChannelReadyAction {
        data class EmitConnected(val attemptToken: Long, val channelToken: Long) : ChannelReadyAction()
        data object IgnoreStale : ChannelReadyAction()
    }

    sealed class NotificationAction {
        data class EmitNotification(val attemptToken: Long) : NotificationAction()
        data object IgnoreStale : NotificationAction()
    }

    sealed class TerminationAction {
        data class IgnoredStaleCancel(val cancelledToken: Long) : TerminationAction()
        data class StartDeferredConnect(
            val peripheralKey: String,
            val attemptToken: Long,
            val isSavedUUIDAttempt: Boolean
        ) : TerminationAction()
        data class ReissueConnectAfterLateCancel(val peripheralKey: String, val attemptToken: Long) : TerminationAction()
        data class RetryCancel(val peripheralKey: String) : TerminationAction()
        data class AbortDeferredDueToStuckCancel(val peripheralKey: String, val attemptToken: Long) : TerminationAction()
        data class EmitDisconnected(val attemptToken: Long) : TerminationAction()
        data object IgnoreUnknown : TerminationAction()
    }

    var activeRequest: ActiveRequest? = null
        private set
    var activeLink: ActiveLink? = null
        private set
    private val _cancellingLinksByPeripheral = LinkedHashMap<String, MutableList<CancellingLink>>()
    val cancellingLinksByPeripheral: Map<String, List<CancellingLink>>
        get() = _cancellingLinksByPeripheral.mapValues { it.value.toList() }

    private val _unconfirmedPriorCancelsByPeripheral = LinkedHashMap<String, Int>()
    val unconfirmedPriorCancelsByPeripheral: Map<String, Int>
        get() = _unconfirmedPriorCancelsByPeripheral.toMap()

    var deferredConnect: DeferredConnect? = null
        private set

    private val _triedChannelSignatures = LinkedHashSet<String>()
    val triedChannelSignatures: Set<String>
        get() = _triedChannelSignatures.toSet()

    fun hasTriedChannelSignature(signature: String): Boolean =
        _triedChannelSignatures.contains(signature)

    fun recordTriedChannelSignature(signature: String) {
        val trimmed = signature.trim()
        if (trimmed.isNotEmpty()) {
            _triedChannelSignatures.add(trimmed)
        }
    }

    fun isActivePeripheral(peripheralKey: String): Boolean =
        activeLink?.peripheralKey == peripheralKey

    fun isReadyPeripheral(peripheralKey: String): Boolean =
        activeLink?.peripheralKey == peripheralKey && activeLink?.phase == LinkPhase.READY

    fun hasPendingCancel(peripheralKey: String): Boolean =
        !_cancellingLinksByPeripheral[peripheralKey].isNullOrEmpty()

    fun hasUnconfirmedPriorCancel(peripheralKey: String): Boolean =
        (_unconfirmedPriorCancelsByPeripheral[peripheralKey] ?: 0) > 0

    private fun decrementUnconfirmedPriorCancel(peripheralKey: String): Boolean {
        val count = _unconfirmedPriorCancelsByPeripheral[peripheralKey] ?: return false
        if (count <= 0) return false
        if (count <= 1) {
            _unconfirmedPriorCancelsByPeripheral.remove(peripheralKey)
        } else {
            _unconfirmedPriorCancelsByPeripheral[peripheralKey] = count - 1
        }
        return true
    }

    private fun consumeOneUnconfirmedPriorCancel(peripheralKey: String, link: ActiveLink): ActiveLink {
        decrementUnconfirmedPriorCancel(peripheralKey)
        return link.copy(hasUnconfirmedPriorCancel = hasUnconfirmedPriorCancel(peripheralKey))
    }

    /**
     * Registers a brand-new connection request ([attemptToken]).
     * Any previously active link is transitioned into [cancellingLinksByPeripheral] so its late
     * disconnect/fail callbacks are absorbed without ever touching the new request or token.
     */
    fun beginRequest(
        attemptToken: Long,
        targetDeviceID: String?,
        nameHint: String
    ): BeginRequestAction {
        val cleanedID = BMSDeviceTargetMatcher.normalizedUUID(targetDeviceID)
        val cleanedHint = nameHint.trim()
        activeRequest = ActiveRequest(
            attemptToken = attemptToken,
            targetDeviceID = cleanedID,
            nameHint = cleanedHint
        )
        deferredConnect = null
        _triedChannelSignatures.clear()
        val existing = activeLink
        if (existing != null) {
            activeLink = null
            _cancellingLinksByPeripheral.getOrPut(existing.peripheralKey) { ArrayList() }
                .add(CancellingLink(attemptToken = existing.attemptToken))
            return BeginRequestAction.CancelPeripheral(
                peripheralKey = existing.peripheralKey,
                cancelledToken = existing.attemptToken
            )
        }
        return BeginRequestAction.None
    }

    /** Cancels all active/pending BMS connection intent (explicit `disconnect()`). */
    fun cancelAll(): BeginRequestAction {
        activeRequest = null
        deferredConnect = null
        _triedChannelSignatures.clear()
        val existing = activeLink
        if (existing != null) {
            activeLink = null
            _cancellingLinksByPeripheral.getOrPut(existing.peripheralKey) { ArrayList() }
                .add(CancellingLink(attemptToken = existing.attemptToken))
            return BeginRequestAction.CancelPeripheral(
                peripheralKey = existing.peripheralKey,
                cancelledToken = existing.attemptToken
            )
        }
        return BeginRequestAction.None
    }

    /** Evaluates a discovered BMS candidate and attempts to initiate a physical connection (NAV-21). */
    fun initiateCandidate(
        candidate: BMSDiscoveredCandidate,
        isSavedUUIDAttempt: Boolean
    ): InitiateAction = initiatePeripheral(
        peripheralKey = candidate.peripheralKey,
        candidateNames = candidate.candidateNames,
        isSavedUUIDAttempt = isSavedUUIDAttempt
    )

    /** Attempts to start a physical BLE connection to [peripheralKey] for the currently active request. */
    fun initiatePeripheral(
        peripheralKey: String,
        candidateNames: List<String?>,
        isSavedUUIDAttempt: Boolean
    ): InitiateAction {
        val req = activeRequest ?: return InitiateAction.IgnoreNoActiveRequest
        if (!BMSDeviceTargetMatcher.matches(
                configuredDeviceID = req.targetDeviceID,
                nameHint = req.nameHint,
                candidateDeviceID = peripheralKey,
                candidateNames = candidateNames
            )
        ) {
            return InitiateAction.RejectTargetMismatch
        }
        if (hasPendingCancel(peripheralKey)) {
            deferredConnect = DeferredConnect(
                attemptToken = req.attemptToken,
                peripheralKey = peripheralKey,
                isSavedUUIDAttempt = isSavedUUIDAttempt
            )
            return InitiateAction.DeferUntilCancelDrains(
                peripheralKey = peripheralKey,
                attemptToken = req.attemptToken
            )
        }
        deferredConnect = null
        activeLink = ActiveLink(
            attemptToken = req.attemptToken,
            peripheralKey = peripheralKey,
            phase = LinkPhase.CONNECTING,
            channelToken = 1L,
            hasUnconfirmedPriorCancel = hasUnconfirmedPriorCancel(peripheralKey)
        )
        return InitiateAction.ConnectNow(
            peripheralKey = peripheralKey,
            attemptToken = req.attemptToken
        )
    }

    /** Handles physical GATT connect callback for [peripheralKey]. */
    fun handleDidConnect(peripheralKey: String): DidConnectAction {
        val link = activeLink
        if (link != null &&
            link.peripheralKey == peripheralKey &&
            (link.phase == LinkPhase.CONNECTED || link.phase == LinkPhase.READY) &&
            activeRequest?.attemptToken == link.attemptToken
        ) {
            return DidConnectAction.IgnoreDuplicateOrStale
        }
        if (link == null ||
            link.peripheralKey != peripheralKey ||
            link.phase != LinkPhase.CONNECTING ||
            activeRequest?.attemptToken != link.attemptToken
        ) {
            return DidConnectAction.CancelUnexpectedPeripheral(peripheralKey)
        }
        val nextLink = link.copy(phase = LinkPhase.CONNECTED)
        activeLink = nextLink
        return DidConnectAction.ProceedDiscoverServices(
            attemptToken = nextLink.attemptToken,
            channelToken = nextLink.channelToken
        )
    }

    /**
     * Transitions an already-connected physical link to a new candidate GATT channel (NAV-20 / NAV-23 / NAV-26).
     * When [nextNotifyKey] reuses ANY previously used notify characteristic on the same physical link
     * (adjacent OR non-adjacent) OR [sharesNotifyCharacteristic] is true, returns [ChannelSwitchAction.ReconnectRequired]
     * to force physical reconnect isolation while preserving [triedChannelSignatures].
     */
    fun beginChannelSwitch(
        peripheralKey: String,
        nextNotifyKey: String? = null,
        sharesNotifyCharacteristic: Boolean = false
    ): ChannelSwitchAction {
        val link = activeLink
        if (link == null ||
            link.peripheralKey != peripheralKey ||
            (link.phase != LinkPhase.CONNECTED && link.phase != LinkPhase.READY) ||
            activeRequest?.attemptToken != link.attemptToken
        ) {
            return ChannelSwitchAction.IgnoreStale
        }
        val normalizedNextNotifyKey = nextNotifyKey?.trim()?.takeIf { it.isNotEmpty() }
        val reusesPriorNotify = sharesNotifyCharacteristic ||
            (normalizedNextNotifyKey != null && link.usedNotifyKeys.contains(normalizedNextNotifyKey))
        if (reusesPriorNotify) {
            activeLink = null
            _cancellingLinksByPeripheral.getOrPut(peripheralKey) { ArrayList() }
                .add(CancellingLink(attemptToken = link.attemptToken))
            deferredConnect = DeferredConnect(
                attemptToken = link.attemptToken,
                peripheralKey = peripheralKey,
                isSavedUUIDAttempt = true
            )
            return ChannelSwitchAction.ReconnectRequired(
                peripheralKey = peripheralKey,
                attemptToken = link.attemptToken
            )
        }
        val nextUsedKeys = if (normalizedNextNotifyKey != null) {
            link.usedNotifyKeys + normalizedNextNotifyKey
        } else {
            link.usedNotifyKeys
        }
        val nextChannelToken = link.channelToken + 1L
        activeLink = link.copy(
            phase = LinkPhase.CONNECTED,
            channelToken = nextChannelToken,
            usedNotifyKeys = nextUsedKeys
        )
        return ChannelSwitchAction.Switched(
            attemptToken = link.attemptToken,
            channelToken = nextChannelToken
        )
    }

    /** Handles GATT notify channel readiness for [peripheralKey] and optional [channelToken]. */
    fun handleChannelReady(
        peripheralKey: String,
        channelToken: Long? = null
    ): ChannelReadyAction {
        val link = activeLink
        if (link == null ||
            link.peripheralKey != peripheralKey ||
            link.phase != LinkPhase.CONNECTED ||
            activeRequest?.attemptToken != link.attemptToken
        ) {
            return ChannelReadyAction.IgnoreStale
        }
        if (channelToken != null && channelToken != link.channelToken) {
            return ChannelReadyAction.IgnoreStale
        }
        val nextLink = link.copy(phase = LinkPhase.READY)
        activeLink = nextLink
        return ChannelReadyAction.EmitConnected(
            attemptToken = nextLink.attemptToken,
            channelToken = nextLink.channelToken
        )
    }

    /** Handles incoming GATT notification chunk for [peripheralKey] and optional [channelToken]. */
    fun handleNotification(
        peripheralKey: String,
        channelToken: Long? = null
    ): NotificationAction {
        val link = activeLink
        if (link == null ||
            link.peripheralKey != peripheralKey ||
            link.phase != LinkPhase.READY ||
            activeRequest?.attemptToken != link.attemptToken
        ) {
            return NotificationAction.IgnoreStale
        }
        if (channelToken != null && channelToken != link.channelToken) {
            return NotificationAction.IgnoreStale
        }
        return NotificationAction.EmitNotification(attemptToken = link.attemptToken)
    }

    /**
     * Handles physical disconnect or connect failure for [peripheralKey] using observable
     * physical state ([observedPhysicalState]) and callback [kind] (NAV-16 / NAV-19 / NAV-22 / NAV-25).
     */
    fun handleTermination(
        peripheralKey: String,
        kind: BMSTerminationEventKind = BMSTerminationEventKind.DID_DISCONNECT,
        observedPhysicalState: BMSPhysicalPeripheralState = BMSPhysicalPeripheralState.DISCONNECTED
    ): TerminationAction {
        val pending = _cancellingLinksByPeripheral[peripheralKey]
        if (!pending.isNullOrEmpty()) {
            // NAV-25: While physical peripheral is NOT yet DISCONNECTED, never pop pending or release deferredConnect.
            if (observedPhysicalState != BMSPhysicalPeripheralState.DISCONNECTED) {
                decrementUnconfirmedPriorCancel(peripheralKey)
                return TerminationAction.IgnoredStaleCancel(cancelledToken = 0L)
            }
            val cancelled = pending.removeAt(0)
            if (pending.isEmpty()) {
                _cancellingLinksByPeripheral.remove(peripheralKey)
            }
            val deferred = deferredConnect
            if (pending.isEmpty() &&
                deferred != null &&
                deferred.peripheralKey == peripheralKey &&
                deferred.attemptToken == activeRequest?.attemptToken &&
                activeLink == null
            ) {
                deferredConnect = null
                activeLink = ActiveLink(
                    attemptToken = deferred.attemptToken,
                    peripheralKey = deferred.peripheralKey,
                    phase = LinkPhase.CONNECTING,
                    channelToken = 1L,
                    hasUnconfirmedPriorCancel = hasUnconfirmedPriorCancel(deferred.peripheralKey)
                )
                return TerminationAction.StartDeferredConnect(
                    peripheralKey = deferred.peripheralKey,
                    attemptToken = deferred.attemptToken,
                    isSavedUUIDAttempt = deferred.isSavedUUIDAttempt
                )
            }
            return TerminationAction.IgnoredStaleCancel(cancelledToken = cancelled.attemptToken)
        }

        val link = activeLink
        if (link == null || link.peripheralKey != peripheralKey) {
            return if (decrementUnconfirmedPriorCancel(peripheralKey)) {
                TerminationAction.IgnoredStaleCancel(cancelledToken = 0L)
            } else {
                TerminationAction.IgnoreUnknown
            }
        }

        // NAV-19 / NAV-22: A link already CONNECTED or READY cannot legitimately emit DID_FAIL_TO_CONNECT.
        if (kind == BMSTerminationEventKind.DID_FAIL_TO_CONNECT &&
            (link.phase == LinkPhase.CONNECTED || link.phase == LinkPhase.READY)
        ) {
            if (link.hasUnconfirmedPriorCancel || hasUnconfirmedPriorCancel(peripheralKey)) {
                activeLink = consumeOneUnconfirmedPriorCancel(peripheralKey, link)
            }
            return TerminationAction.IgnoredStaleCancel(cancelledToken = 0L)
        }

        if (link.hasUnconfirmedPriorCancel || hasUnconfirmedPriorCancel(peripheralKey)) {
            when (link.phase) {
                LinkPhase.CONNECTING -> {
                    activeLink = consumeOneUnconfirmedPriorCancel(peripheralKey, link)
                    if (observedPhysicalState == BMSPhysicalPeripheralState.CONNECTING ||
                        observedPhysicalState == BMSPhysicalPeripheralState.CONNECTED
                    ) {
                        return TerminationAction.IgnoredStaleCancel(cancelledToken = 0L)
                    }
                    return TerminationAction.ReissueConnectAfterLateCancel(
                        peripheralKey = link.peripheralKey,
                        attemptToken = link.attemptToken
                    )
                }

                LinkPhase.CONNECTED, LinkPhase.READY -> {
                    if (observedPhysicalState == BMSPhysicalPeripheralState.CONNECTED) {
                        activeLink = consumeOneUnconfirmedPriorCancel(peripheralKey, link)
                        return TerminationAction.IgnoredStaleCancel(cancelledToken = 0L)
                    }
                    activeLink = null
                    return TerminationAction.EmitDisconnected(attemptToken = link.attemptToken)
                }
            }
        }

        activeLink = null
        return TerminationAction.EmitDisconnected(attemptToken = link.attemptToken)
    }

    /**
     * Safety timeout when the BLE stack has not yet delivered a disconnect callback for a cancelled peripheral
     * (NAV-19 / NAV-22 / NAV-25).
     */
    fun handleCancelDrainTimeout(
        peripheralKey: String,
        observedPhysicalState: BMSPhysicalPeripheralState = BMSPhysicalPeripheralState.DISCONNECTED
    ): TerminationAction {
        val pending = _cancellingLinksByPeripheral[peripheralKey]
        if (pending.isNullOrEmpty()) {
            return TerminationAction.IgnoreUnknown
        }

        if (observedPhysicalState != BMSPhysicalPeripheralState.DISCONNECTED) {
            val head = pending[0]
            val nextCount = head.drainTimeoutCount + 1
            pending[0] = head.copy(drainTimeoutCount = nextCount)
            if (nextCount <= MAX_CANCEL_DRAIN_RETRIES) {
                return TerminationAction.RetryCancel(peripheralKey)
            }
            val deferred = deferredConnect
            if (deferred != null &&
                deferred.peripheralKey == peripheralKey &&
                deferred.attemptToken == activeRequest?.attemptToken
            ) {
                deferredConnect = null
                return TerminationAction.AbortDeferredDueToStuckCancel(
                    peripheralKey = peripheralKey,
                    attemptToken = deferred.attemptToken
                )
            }
            return TerminationAction.IgnoreUnknown
        }

        _unconfirmedPriorCancelsByPeripheral[peripheralKey] =
            (_unconfirmedPriorCancelsByPeripheral[peripheralKey] ?: 0) + pending.size
        _cancellingLinksByPeripheral.remove(peripheralKey)
        val deferred = deferredConnect
        if (deferred != null &&
            deferred.peripheralKey == peripheralKey &&
            deferred.attemptToken == activeRequest?.attemptToken &&
            activeLink == null
        ) {
            deferredConnect = null
            activeLink = ActiveLink(
                attemptToken = deferred.attemptToken,
                peripheralKey = deferred.peripheralKey,
                phase = LinkPhase.CONNECTING,
                channelToken = 1L,
                hasUnconfirmedPriorCancel = hasUnconfirmedPriorCancel(deferred.peripheralKey)
            )
            return TerminationAction.StartDeferredConnect(
                peripheralKey = deferred.peripheralKey,
                attemptToken = deferred.attemptToken,
                isSavedUUIDAttempt = deferred.isSavedUUIDAttempt
            )
        }
        return TerminationAction.IgnoreUnknown
    }

    /**
     * Handles Bluetooth poweredOff / unauthorized / resetting: clears all pending cancel queues,
     * unconfirmed prior cancel evidence, tried channel signatures, and active links while preserving
     * [activeRequest] so poweredOn can resume.
     */
    fun handleBluetoothUnavailable(): Long? {
        _cancellingLinksByPeripheral.clear()
        _unconfirmedPriorCancelsByPeripheral.clear()
        _triedChannelSignatures.clear()
        deferredConnect = null
        val link = activeLink
        if (link != null) {
            activeLink = null
            return link.attemptToken
        }
        return activeRequest?.attemptToken
    }
}

/** A request and notification endpoint belonging to a single GATT service. */
data class BMSBLEChannel(
    val service: String,
    val write: String,
    val notify: String
)

data class BMSBLECharacteristic(
    val uuid: String,
    val canWrite: Boolean,
    val canNotify: Boolean
)

data class BMSBLEEndpoints(
    val write: Int?,
    val notify: Int
)

/** Declarative GATT profile used to discover and bind a BMS BLE peripheral. */
data class BMSBLEProfile(
    val preferredServiceUUIDs: List<String>,
    val fallbackServiceUUIDs: List<String> = emptyList(),
    val preferredNotifyUUIDs: List<String>,
    val preferredWriteUUIDs: List<String>,
    val nameHintPrefixes: List<String> = emptyList(),
    val manufacturerIds: List<Int> = emptyList(),
    val skipMtuRequest: Boolean = true,
    val allowAnyNotifyCharacteristicFallback: Boolean = true,
    val additionalChannels: List<BMSBLEChannel> = emptyList()
) {
    val allCandidateServiceUUIDs: List<String>
        get() {
            val services = ArrayList(preferredServiceUUIDs + fallbackServiceUUIDs)
            for (channel in additionalChannels) {
                if (services.none { BMSChecksum.uuidMatches(it, channel.service) }) {
                    services.add(channel.service)
                }
            }
            return services
        }

    /** Keep characteristic handles distinct even when an adapter uses the same UUID twice. */
    fun endpoints(service: String, characteristics: List<BMSBLECharacteristic>): List<BMSBLEEndpoints> {
        fun indexOfWrite(uuid: String): Int? =
            characteristics.indexOfFirst { it.canWrite && BMSChecksum.uuidMatches(it.uuid, uuid) }.takeIf { it >= 0 }

        fun indexOfNotify(uuid: String): Int? =
            characteristics.indexOfFirst { it.canNotify && BMSChecksum.uuidMatches(it.uuid, uuid) }.takeIf { it >= 0 }

        val primaryService = (preferredServiceUUIDs + fallbackServiceUUIDs).any {
            BMSChecksum.uuidMatches(service, it)
        }
        val preferredNotify = preferredNotifyUUIDs.firstNotNullOfOrNull { indexOfNotify(it) }
        val preferredWrite = preferredWriteUUIDs.firstNotNullOfOrNull { indexOfWrite(it) }
        val matches = ArrayList<BMSBLEEndpoints>()
        if (primaryService && preferredNotify != null && preferredWrite != null) {
            matches.add(BMSBLEEndpoints(write = preferredWrite, notify = preferredNotify))
        }

        val channels = additionalChannels.filter { BMSChecksum.uuidMatches(service, it.service) }
        for (channel in channels) {
            val write = indexOfWrite(channel.write)
            val notify = indexOfNotify(channel.notify)
            if (write != null && notify != null) {
                val pair = BMSBLEEndpoints(write = write, notify = notify)
                if (pair !in matches) matches.add(pair)
            }
        }
        if (matches.isNotEmpty() || !primaryService) return matches

        // Preserve existing generic fallback without borrowing an endpoint from a partial ANT pair
        // or standard GATT infrastructure characteristics (2A05 Service Changed / 2B29 Client Features).
        val legacyIndices = characteristics.indices.filter { i ->
            channels.none {
                BMSChecksum.uuidMatches(characteristics[i].uuid, it.write) ||
                    BMSChecksum.uuidMatches(characteristics[i].uuid, it.notify)
            }
        }
        val fallbackNotify = legacyIndices.firstOrNull {
            characteristics[it].canNotify && !BMSChecksum.uuidMatches(characteristics[it].uuid, "2A05")
        }
        val duplexWrite = preferredWrite?.takeIf { characteristics[it].canNotify }
        val notify = preferredNotify
            ?: (if (allowAnyNotifyCharacteristicFallback) (fallbackNotify ?: duplexWrite) else null)
            ?: return emptyList()
        val write = preferredWrite ?: when {
            characteristics[notify].canWrite -> notify
            else -> legacyIndices.firstOrNull {
                characteristics[it].canWrite && !BMSChecksum.uuidMatches(characteristics[it].uuid, "2B29")
            }
        }
        return listOf(BMSBLEEndpoints(write = write, notify = notify))
    }
}

/** Independent BLE transport channel dedicated to the smart BMS peripheral slot. */
interface BMSBLETransport {
    val adapterState: BLEAdapterState
    var onDiscoveredDevice: ((BLEDiscoveredDevice) -> Unit)?
    var onConnected: ((deviceName: String, deviceID: String, activeServiceUUID: String?) -> Unit)?
    var onDisconnected: ((String?) -> Unit)?
    var onNotification: ((ByteArray) -> Unit)?
    var onLog: ((String) -> Unit)?

    /** Attempt-token-bound transport callbacks (NAV-14) preserving the originating connection request identity. */
    var onConnectedAttempt: ((attemptToken: Long, deviceName: String, deviceID: String, activeServiceUUID: String?) -> Unit)?
        get() = null
        set(_) {}
    var onDisconnectedAttempt: ((attemptToken: Long, reason: String?) -> Unit)?
        get() = null
        set(_) {}
    var onNotificationAttempt: ((attemptToken: Long, payload: ByteArray) -> Unit)?
        get() = null
        set(_) {}

    fun startScan()
    fun stopScan()
    fun connect(deviceID: String?, nameHint: String, profile: BMSBLEProfile)
    fun connect(deviceID: String?, nameHint: String, profile: BMSBLEProfile, attemptToken: Long) {
        connect(deviceID, nameHint, profile)
    }
    fun disconnect()
    fun write(data: ByteArray, preferWithResponse: Boolean)
    /** Starts the next endpoint on the same connection. Readiness is reported via [onConnected] / [onConnectedAttempt]. */
    fun tryNextReadChannel(): Boolean = false
}

/** Deterministic offline mock transport for BMS driver/client unit testing and read-only auditing. */
class MockBMSBLETransport : BMSBLETransport {
    override var adapterState: BLEAdapterState = BLEAdapterState.POWERED_ON
    override var onDiscoveredDevice: ((BLEDiscoveredDevice) -> Unit)? = null
    override var onConnected: ((deviceName: String, deviceID: String, activeServiceUUID: String?) -> Unit)? = null
    override var onDisconnected: ((String?) -> Unit)? = null
    override var onNotification: ((ByteArray) -> Unit)? = null
    override var onLog: ((String) -> Unit)? = null
    override var onConnectedAttempt: ((attemptToken: Long, deviceName: String, deviceID: String, activeServiceUUID: String?) -> Unit)? = null
    override var onDisconnectedAttempt: ((attemptToken: Long, reason: String?) -> Unit)? = null
    override var onNotificationAttempt: ((attemptToken: Long, payload: ByteArray) -> Unit)? = null

    private val lock = Any()
    private val _writtenFrames = ArrayList<ByteArray>()
    private val _writtenModes = ArrayList<Boolean>()
    val writtenFrames: List<ByteArray> get() = synchronized(lock) { _writtenFrames.toList() }
    val writtenModes: List<Boolean> get() = synchronized(lock) { _writtenModes.toList() }
    var connectCount: Int = 0
        private set
    var disconnectCount: Int = 0
        private set
    var isConnected: Boolean = false
        private set
    var lastConnectedProfile: BMSBLEProfile? = null
        private set
    var lastAttemptToken: Long = 0L
        private set
    var simulatedDeviceName: String = "JK-BMS-72V"
    var simulatedDeviceID: String = "MOCK-BMS-01"
    var simulatedServiceUUID: String? = "FFE0"
    var autoConnectOnRequest: Boolean = true
    var onWriteHook: ((ByteArray, Boolean) -> Unit)? = null
    var onTryNextReadChannel: (() -> Boolean)? = null

    override fun startScan() {}
    override fun stopScan() {}

    override fun connect(deviceID: String?, nameHint: String, profile: BMSBLEProfile) {
        connect(deviceID, nameHint, profile, attemptToken = 0L)
    }

    override fun connect(deviceID: String?, nameHint: String, profile: BMSBLEProfile, attemptToken: Long) {
        val quad = synchronized(lock) {
            connectCount += 1
            lastConnectedProfile = profile
            lastAttemptToken = attemptToken
            if (!autoConnectOnRequest) {
                isConnected = false
                return
            }
            isConnected = true
            arrayOf(
                if (nameHint.isEmpty()) simulatedDeviceName else nameHint,
                deviceID ?: simulatedDeviceID,
                simulatedServiceUUID
            )
        }
        val devName = quad[0] ?: ""
        val devID = quad[1] ?: ""
        val svcUUID = quad[2]
        val cb = onConnectedAttempt
        if (cb != null && attemptToken != 0L) {
            cb.invoke(attemptToken, devName, devID, svcUUID)
        } else {
            onConnected?.invoke(devName, devID, svcUUID)
        }
    }

    override fun disconnect() {
        val (wasConnected, token) = synchronized(lock) {
            val prev = isConnected
            val tok = lastAttemptToken
            isConnected = false
            disconnectCount += 1
            prev to tok
        }
        if (wasConnected) {
            val cb = onDisconnectedAttempt
            if (cb != null && token != 0L) {
                cb.invoke(token, "主动断开")
            } else {
                onDisconnected?.invoke("主动断开")
            }
        }
    }

    override fun write(data: ByteArray, preferWithResponse: Boolean) {
        synchronized(lock) {
            _writtenFrames.add(data.copyOf())
            _writtenModes.add(preferWithResponse)
        }
        onWriteHook?.invoke(data.copyOf(), preferWithResponse)
    }

    override fun tryNextReadChannel(): Boolean = onTryNextReadChannel?.invoke() ?: false

    fun simulateNotification(chunk: ByteArray) {
        val token = synchronized(lock) { lastAttemptToken }
        val cb = onNotificationAttempt
        if (cb != null && token != 0L) {
            cb.invoke(token, chunk.copyOf())
        } else {
            onNotification?.invoke(chunk.copyOf())
        }
    }

    fun simulateNotification(attemptToken: Long, chunk: ByteArray) {
        onNotificationAttempt?.invoke(attemptToken, chunk.copyOf())
    }

    fun simulateUnexpectedDisconnect(reason: String = "模拟 BMS 断链") {
        val token = synchronized(lock) {
            isConnected = false
            lastAttemptToken
        }
        val cb = onDisconnectedAttempt
        if (cb != null && token != 0L) {
            cb.invoke(token, reason)
        } else {
            onDisconnected?.invoke(reason)
        }
    }

    fun clearRecordedWrites() {
        synchronized(lock) {
            _writtenFrames.clear()
            _writtenModes.clear()
        }
    }
}

/** Shared pure-Kotlin checksum & binary helpers for all BMS protocols. */
object BMSChecksum {
    /** Reflected LSB-first CRC-16 with configurable polynomial (init `0xFFFF`). */
    fun crc16Reflected(
        bytes: ByteArray,
        polynomial: Int,
        fromIndex: Int = 0,
        toIndex: Int = bytes.size
    ): Int {
        var crc = 0xFFFF
        val poly = polynomial and 0xFFFF
        for (idx in fromIndex until toIndex) {
            crc = crc xor (bytes[idx].toInt() and 0xFF)
            repeat(8) {
                crc = if ((crc and 0x0001) != 0) {
                    (crc ushr 1) xor poly
                } else {
                    crc ushr 1
                }
            }
        }
        return crc and 0xFFFF
    }

    fun crc16Modbus(bytes: ByteArray, fromIndex: Int = 0, toIndex: Int = bytes.size): Int =
        crc16Reflected(bytes, 0xA001, fromIndex, toIndex)

    fun sum8(bytes: ByteArray, fromIndex: Int = 0, toIndex: Int = bytes.size): Int {
        var acc = 0
        for (idx in fromIndex until toIndex) {
            acc += (bytes[idx].toInt() and 0xFF)
        }
        return acc and 0xFF
    }

    fun sum16(bytes: ByteArray, fromIndex: Int = 0, toIndex: Int = bytes.size): Int {
        var acc = 0
        for (idx in fromIndex until toIndex) {
            acc += (bytes[idx].toInt() and 0xFF)
        }
        return acc and 0xFFFF
    }

    fun jbdChecksum(bytes: ByteArray, fromIndex: Int = 0, toIndex: Int = bytes.size): Int {
        var acc = 0
        for (idx in fromIndex until toIndex) {
            acc += (bytes[idx].toInt() and 0xFF)
        }
        return (0x10000 - (acc and 0xFFFF)) and 0xFFFF
    }

    fun readUInt16BE(b: ByteArray, i: Int): Int =
        ((b[i].toInt() and 0xFF) shl 8) or (b[i + 1].toInt() and 0xFF)

    fun readInt16BE(b: ByteArray, i: Int): Int =
        readUInt16BE(b, i).toShort().toInt()

    fun readUInt32BE(b: ByteArray, i: Int): Long =
        ((b[i].toLong() and 0xFF) shl 24) or
            ((b[i + 1].toLong() and 0xFF) shl 16) or
            ((b[i + 2].toLong() and 0xFF) shl 8) or
            (b[i + 3].toLong() and 0xFF)

    fun readInt32BE(b: ByteArray, i: Int): Int =
        readUInt32BE(b, i).toInt()

    fun readUInt16LE(b: ByteArray, i: Int): Int =
        (b[i].toInt() and 0xFF) or ((b[i + 1].toInt() and 0xFF) shl 8)

    fun readInt16LE(b: ByteArray, i: Int): Int =
        readUInt16LE(b, i).toShort().toInt()

    fun readUInt32LE(b: ByteArray, i: Int): Long =
        (b[i].toLong() and 0xFF) or
            ((b[i + 1].toLong() and 0xFF) shl 8) or
            ((b[i + 2].toLong() and 0xFF) shl 16) or
            ((b[i + 3].toLong() and 0xFF) shl 24)

    fun readInt32LE(b: ByteArray, i: Int): Int =
        readUInt32LE(b, i).toInt()

    fun asciiPrintable(b: ByteArray, start: Int, endExclusive: Int): String {
        if (start < 0 || endExclusive > b.size || start >= endExclusive) return ""
        val sb = StringBuilder()
        for (i in start until endExclusive) {
            val v = b[i].toInt() and 0xFF
            if (v < 0x20 || v > 0x7E) break
            sb.append(v.toChar())
        }
        return sb.toString().trim()
    }

    fun normalizeUUID(raw: String): String {
        val u = raw.trim().uppercase()
        return when (u.length) {
            4 -> "0000$u-0000-1000-8000-00805F9B34FB"
            8 -> "$u-0000-1000-8000-00805F9B34FB"
            else -> u
        }
    }

    fun uuidMatches(actual: String, expected: String): Boolean {
        val a = normalizeUUID(actual)
        val e = normalizeUUID(expected)
        return a.isNotEmpty() && a == e
    }
}
