// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import com.zyfzsi.ninebotdash.core.hottheme.MiniJson
import java.util.Locale
import java.util.UUID
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

// MARK: - Phase 7: Data Quality Report, Event Timeline & Sidecar Metadata Models (1:1 with RideExtensionModels.swift)

enum class RideDataQualityGrade(val rawValue: String, val label: String) {
    A("A", "A · 完整高精度"),
    B("B", "B · 良好可用"),
    C("C", "C · 部分缺失"),
    D("D", "D · 仅摘要/稀疏")
}

data class RideDataQualityReport(
    val grade: RideDataQualityGrade,
    val totalPointCount: Int,
    val validGpsRatio: Double,
    val powerCoverageRatio: Double,
    val voltageCoverageRatio: Double,
    val currentCoverageRatio: Double,
    val cellDeltaCoverageRatio: Double,
    val telemetryGapCount: Int,
    val medianIntervalSec: Double?,
    val p95IntervalSec: Double?,
    val notes: List<String>
)

object RideDataQualityAnalyzer {
    fun analyze(
        trip: RideAnalyticsTrip,
        powerReport: RidePowerEnergyReport? = null,
        batteryReport: RideBatteryReport? = null
    ): RideDataQualityReport {
        val pts = trip.trackPoints
        val n = pts.size
        val gpsValidCount = pts.count { RideAnalyticsGeoMath.isValidCoordinate(it.latitude, it.longitude) }
        val gpsRatio = if (n > 0) gpsValidCount.toDouble() / n.toDouble() else 0.0

        val dts = mutableListOf<Double>()
        var gapCount = 0
        var lastTs: Double? = null
        for (p in pts) {
            if (!p.timestamp.isFinite()) continue
            if (lastTs != null) {
                val dt = p.timestamp - lastTs
                if (dt > 0.0) {
                    dts.add(dt)
                    if (dt > RideAnalyticsThresholds.DEFAULT.maxContinuousGapSec) gapCount += 1
                }
            }
            lastTs = p.timestamp
        }
        dts.sort()
        val medDt = if (dts.isEmpty()) null else dts[dts.size / 2]
        val p95Dt = if (dts.isEmpty()) null else dts[min(dts.size - 1, ((dts.size - 1) * 0.95).toInt())]

        val pr = powerReport ?: RidePowerEnergyAnalyzer.analyze(trip)
        val br = batteryReport ?: RideBatteryAnalyzer.analyze(trip)
        val powerCov = pr.power.powerCoverageRatio
        val voltCov = br.voltage.coverageRatio
        val curCov = br.cRate.currentCoverageRatio
        val deltaCov = br.cellDelta.coverageRatio

        val notes = mutableListOf<String>()
        if (n < 2) notes.add("无有效轨迹点，仅展示摘要统计")
        if (gpsRatio < 0.8 && n >= 2) notes.add(String.format(Locale.US, "GPS 有效点占比 %.0f%%", gpsRatio * 100.0))
        if (gapCount > 0) notes.add("存在 $gapCount 处超过 5 秒的遥测断连")
        if (powerCov < 0.85) notes.add(String.format(Locale.US, "功率覆盖率 %.0f%%（部分分段或分组能耗已门控）", powerCov * 100.0))
        if (voltCov < 0.85) notes.add(String.format(Locale.US, "电压覆盖率 %.0f%%", voltCov * 100.0))
        if (notes.isEmpty()) notes.add("GPS 与核心电控/BMS 遥测完整连续")

        val score = (gpsRatio * 0.30) + (powerCov * 0.30) + (voltCov * 0.20) + (deltaCov * 0.20)
        val grade = when {
            n < 2 -> RideDataQualityGrade.D
            score >= 0.88 && gapCount <= 2 -> RideDataQualityGrade.A
            score >= 0.65 -> RideDataQualityGrade.B
            score >= 0.30 -> RideDataQualityGrade.C
            else -> RideDataQualityGrade.D
        }

        return RideDataQualityReport(
            grade = grade,
            totalPointCount = n,
            validGpsRatio = gpsRatio,
            powerCoverageRatio = powerCov,
            voltageCoverageRatio = voltCov,
            currentCoverageRatio = curCov,
            cellDeltaCoverageRatio = deltaCov,
            telemetryGapCount = gapCount,
            medianIntervalSec = medDt,
            p95IntervalSec = p95Dt,
            notes = notes
        )
    }
}

// MARK: - Unified Event Timeline

data class RideTimelineEvent(
    val id: String,
    val category: Category,
    val title: String,
    val detail: String,
    val timestamp: Double,
    val elapsedSec: Double,
    val latitude: Double?,
    val longitude: Double?
) {
    enum class Category(val rawValue: String) {
        START("start"),
        END("end"),
        STOP("stop"),
        PEAK_SPEED("peakSpeed"),
        PEAK_POWER("peakPower"),
        PEAK_REGEN("peakRegen"),
        MIN_VOLTAGE("minVoltage"),
        MAX_CELL_DELTA("maxCellDelta"),
        HARSH_ACCEL("harshAccel"),
        HARSH_BRAKE("harshBrake")
    }
}

object RideEventTimelineBuilder {
    fun build(
        trip: RideAnalyticsTrip,
        behavior: RideBehaviorAnalysis,
        power: RidePowerEnergyReport,
        battery: RideBatteryReport,
        pro: RideProAnalyticsReport
    ): List<RideTimelineEvent> {
        @Suppress("UNUSED_VARIABLE")
        val unusedPower = power
        val startT = trip.trackPoints.firstOrNull()?.timestamp ?: trip.summary.startedAt
        val endT = trip.trackPoints.lastOrNull()?.timestamp ?: trip.summary.endedAt
        val events = mutableListOf<RideTimelineEvent>()

        fun coordNear(ts: Double): Pair<Double?, Double?> {
            val pt = trip.trackPoints.minByOrNull { abs(it.timestamp - ts) } ?: return Pair(null, null)
            return if (RideAnalyticsGeoMath.isValidCoordinate(pt.latitude, pt.longitude)) {
                Pair(pt.latitude, pt.longitude)
            } else {
                Pair(null, null)
            }
        }

        val sc = coordNear(startT)
        events.add(
            RideTimelineEvent(
                id = "start",
                category = RideTimelineEvent.Category.START,
                title = "出发",
                detail = String.format(Locale.US, "总里程 %.2f km", trip.summary.distanceKm),
                timestamp = startT,
                elapsedSec = 0.0,
                latitude = sc.first,
                longitude = sc.second
            )
        )

        behavior.stopEvents.forEachIndexed { idx, stop ->
            val c = coordNear(stop.startTimestamp)
            events.add(
                RideTimelineEvent(
                    id = "stop-$idx",
                    category = RideTimelineEvent.Category.STOP,
                    title = "停车 #${idx + 1}",
                    detail = String.format(Locale.US, "停留 %.0f 秒", stop.durationSec),
                    timestamp = stop.startTimestamp,
                    elapsedSec = max(0.0, stop.startTimestamp - startT),
                    latitude = stop.latitude ?: c.first,
                    longitude = stop.longitude ?: c.second
                )
            )
        }

        trip.trackPoints.maxByOrNull { it.speedKmh }?.takeIf { it.speedKmh > 0.0 }?.let { maxSpdPt ->
            val valid = RideAnalyticsGeoMath.isValidCoordinate(maxSpdPt.latitude, maxSpdPt.longitude)
            events.add(
                RideTimelineEvent(
                    id = "peak-speed",
                    category = RideTimelineEvent.Category.PEAK_SPEED,
                    title = "最高车速",
                    detail = String.format(Locale.US, "%.1f km/h", maxSpdPt.speedKmh),
                    timestamp = maxSpdPt.timestamp,
                    elapsedSec = max(0.0, maxSpdPt.timestamp - startT),
                    latitude = if (valid) maxSpdPt.latitude else null,
                    longitude = if (valid) maxSpdPt.longitude else null
                )
            )
        }

        trip.trackPoints.mapNotNull { p ->
            val w = p.powerWatts ?: return@mapNotNull null
            if (w > 15.0) Pair(p, w) else null
        }.maxByOrNull { it.second }?.let { (pt, w) ->
            val valid = RideAnalyticsGeoMath.isValidCoordinate(pt.latitude, pt.longitude)
            events.add(
                RideTimelineEvent(
                    id = "peak-power",
                    category = RideTimelineEvent.Category.PEAK_POWER,
                    title = "峰值输出功率",
                    detail = "${w.roundToInt()} W",
                    timestamp = pt.timestamp,
                    elapsedSec = max(0.0, pt.timestamp - startT),
                    latitude = if (valid) pt.latitude else null,
                    longitude = if (valid) pt.longitude else null
                )
            )
        }

        val minV = battery.voltage.minVoltageV
        val minVTs = battery.voltage.minVoltageTimestamp
        if (minV != null && minVTs != null) {
            val c = coordNear(minVTs)
            events.add(
                RideTimelineEvent(
                    id = "min-voltage",
                    category = RideTimelineEvent.Category.MIN_VOLTAGE,
                    title = "最低母线电压",
                    detail = String.format(Locale.US, "%.1f V", minV),
                    timestamp = minVTs,
                    elapsedSec = max(0.0, minVTs - startT),
                    latitude = c.first,
                    longitude = c.second
                )
            )
        }

        val maxD = battery.cellDelta.maxCellDeltaMv
        val maxDTs = battery.cellDelta.maxCellDeltaTimestamp
        if (maxD != null && maxDTs != null && maxD > 0) {
            val c = coordNear(maxDTs)
            events.add(
                RideTimelineEvent(
                    id = "max-cell-delta",
                    category = RideTimelineEvent.Category.MAX_CELL_DELTA,
                    title = "最大电芯压差",
                    detail = "$maxD mV",
                    timestamp = maxDTs,
                    elapsedSec = max(0.0, maxDTs - startT),
                    latitude = c.first,
                    longitude = c.second
                )
            )
        }

        for (h in pro.harshEvents.take(8)) {
            val valid = RideAnalyticsGeoMath.isValidCoordinate(h.latitude, h.longitude)
            events.add(
                RideTimelineEvent(
                    id = h.id,
                    category = if (h.kind == RideHarshEvent.Kind.HARSH_ACCELERATION) {
                        RideTimelineEvent.Category.HARSH_ACCEL
                    } else {
                        RideTimelineEvent.Category.HARSH_BRAKE
                    },
                    title = if (h.kind == RideHarshEvent.Kind.HARSH_ACCELERATION) "急加速" else "急减速",
                    detail = String.format(Locale.US, "%.1f m/s² @ %.0f km/h", h.accelerationMps2, h.speedKmh),
                    timestamp = h.timestamp,
                    elapsedSec = max(0.0, h.timestamp - startT),
                    latitude = if (valid) h.latitude else null,
                    longitude = if (valid) h.longitude else null
                )
            )
        }

        val ec = coordNear(endT)
        events.add(
            RideTimelineEvent(
                id = "end",
                category = RideTimelineEvent.Category.END,
                title = "到达终点",
                detail = String.format(Locale.US, "耗时 %.0f 分钟", trip.summary.durationSec / 60.0),
                timestamp = endT,
                elapsedSec = max(0.0, endT - startT),
                latitude = ec.first,
                longitude = ec.second
            )
        )

        return events.sortedBy { it.timestamp }
    }
}

// MARK: - Sidecar Extension Metadata (Zero Schema V1/V2 Mutation)

data class RideTripBatteryCapacitySnapshot(
    val deviceUUID: String? = null,
    val label: String,
    val capacityAh: Double? = null,
    val nominalVoltageV: Double? = null,
    val nominalWh: Double
)

data class RideTripSidecarMetadata(
    val tags: List<String> = emptyList(),
    val vehicleSnapshotName: String? = null,
    val batteryDeviceUUID: String? = null,
    val batterySnapshotLabel: String? = null,
    val batteryCapacityAh: Double? = null,
    val batteryNominalVoltageV: Double? = null,
    val batteryNominalWh: Double? = null,
    val modTag: String? = null
)

/**
 * Pure resolver for V3-03 historical battery identity & capacity snapshot consistency.
 * Guarantees historical trips use ONLY their own bound snapshot and NEVER fall back to current battery settings.
 */
object RideBatterySnapshotResolver {
    /**
     * V3-03b: Independent credibility check for automatic historical battery binding.
     * ONLY an actual online BMS UUID ([RideBatteryProfileTarget.OnlineBMS]) is credible;
     * vehicle BLE, offline preferred BMS, and global default are strictly rejected.
     */
    fun isCredibleHistoricalBatteryTarget(target: RideBatteryProfileTarget): Boolean {
        return target is RideBatteryProfileTarget.OnlineBMS &&
            RideAnalyticsDeviceId.isValidStableDeviceUUID(target.deviceUUID)
    }

    /**
     * V3-03b: Builds a confirmed historical snapshot strictly from a credible online BMS target.
     */
    fun makeConfirmedHistoricalSnapshot(
        target: RideBatteryProfileTarget,
        profile: RideAnalyticsBatteryPackProfile?,
        customLabel: String? = null
    ): RideTripBatteryCapacitySnapshot? {
        if (target !is RideBatteryProfileTarget.OnlineBMS ||
            !RideAnalyticsDeviceId.isValidStableDeviceUUID(target.deviceUUID)
        ) {
            return null
        }
        return makeConfirmedSnapshot(
            deviceUUID = target.deviceUUID,
            profile = profile,
            customLabel = customLabel
        )
    }

    /**
     * Builds a confirmed historical snapshot only when battery identity is credible AND capacity/voltage are user-confirmed.
     */
    fun makeConfirmedSnapshot(
        deviceUUID: String?,
        profile: RideAnalyticsBatteryPackProfile?,
        customLabel: String? = null
    ): RideTripBatteryCapacitySnapshot? {
        if (profile == null || !profile.isUserConfirmed) return null
        val ah = profile.capacityAh
        val v = profile.effectiveNominalVoltageV
        if (ah == null || !ah.isFinite() || ah < 5.0 || ah > 300.0) return null
        if (v == null || !v.isFinite() || v < 24.0 || v > 120.0) return null

        val normUUID = if (RideAnalyticsDeviceId.isValidStableDeviceUUID(deviceUUID)) {
            deviceUUID!!.trim().uppercase(Locale.US)
        } else {
            null
        }
        val explicitLabel = customLabel?.trim()?.takeIf { it.isNotEmpty() }

        if (normUUID == null && explicitLabel == null) return null

        val wh = ah * v
        val finalLabel = explicitLabel ?: if (normUUID != null) {
            val shortId = normUUID.take(8)
            String.format(Locale.US, "%.0fV %.0fAh (%.0fWh) · %s", v, ah, wh, shortId)
        } else {
            return null
        }

        return RideTripBatteryCapacitySnapshot(
            deviceUUID = normUUID,
            label = finalLabel,
            capacityAh = ah,
            nominalVoltageV = v,
            nominalWh = wh
        )
    }

    /**
     * Resolves ONLY the trip's own historical bound capacity (Ah, V, Wh). Never falls back to current battery config.
     */
    fun resolvedHistoricalCapacity(meta: RideTripSidecarMetadata?): RideTripBatteryCapacitySnapshot? {
        if (meta == null) return null
        val normUUID = normalizedUUID(meta.batteryDeviceUUID)
        val normLabel = normalizedLabel(meta.batterySnapshotLabel)
        val ah = meta.batteryCapacityAh?.takeIf { it.isFinite() && it >= 5.0 }
        val v = meta.batteryNominalVoltageV?.takeIf { it.isFinite() && it >= 24.0 }
        val storedWh = meta.batteryNominalWh?.takeIf { it.isFinite() && it > 100.0 }

        val consistentWh = if (ah != null && v != null) ah * v else storedWh
        if (consistentWh == null || consistentWh <= 100.0) return null

        val label = normLabel
            ?: normUUID?.let { "BMS-${it.take(8)}" }
            ?: String.format(Locale.US, "%.0fWh", consistentWh)

        return RideTripBatteryCapacitySnapshot(
            deviceUUID = normUUID,
            label = label,
            capacityAh = ah,
            nominalVoltageV = v,
            nominalWh = consistentWh
        )
    }

    fun normalizedUUID(raw: String?): String? {
        if (!RideAnalyticsDeviceId.isValidStableDeviceUUID(raw)) return null
        val trimmed = raw?.trim() ?: return null
        if (trimmed.isEmpty()) return null
        return trimmed.uppercase(Locale.US)
    }

    fun normalizedLabel(raw: String?): String? {
        return raw?.trim()?.takeIf { it.isNotEmpty() }
    }

    /** Returns a non-null identity key when the trip is bound to a known battery (UUID preferred over label). */
    fun effectiveIdentityKey(meta: RideTripSidecarMetadata?): String? {
        normalizedUUID(meta?.batteryDeviceUUID)?.let { return "uuid:$it" }
        normalizedLabel(meta?.batterySnapshotLabel)?.let { return "label:$it" }
        return null
    }
}

/**
 * Pluggable pure-JVM key-value backing store for [RideTripSidecarStore]
 * (backed by `SharedPreferences` on Android and [InMemoryKeyValueStorage] in pure-JVM tests).
 */
interface RideSidecarKeyValueStorage {
    fun getString(key: String): String?
    fun putString(key: String, value: String)
}

class InMemoryRideSidecarStorage : RideSidecarKeyValueStorage {
    private val map = HashMap<String, String>()
    override fun getString(key: String): String? = synchronized(map) { map[key] }
    override fun putString(key: String, value: String) {
        synchronized(map) { map[key] = value }
    }
}

/**
 * Core testable persistence layer for V3 trip sidecar metadata (zero RecordedTrip V1/V2 schema mutation).
 * Uses `:core` [MiniJson] (zero `org.json` / third-party dependency).
 */
class RideTripSidecarStore(
    private val storage: RideSidecarKeyValueStorage = InMemoryRideSidecarStorage(),
    private val storageKey: String = DEFAULT_STORAGE_KEY
) {
    private val lock = Any()
    private val cache = LinkedHashMap<String, RideTripSidecarMetadata>()

    init {
        storage.getString(storageKey)?.let { raw ->
            decodeAll(raw)?.let { decoded ->
                cache.putAll(decoded)
            }
        }
    }

    fun allMetadata(): Map<String, RideTripSidecarMetadata> = synchronized(lock) {
        LinkedHashMap(cache)
    }

    fun metadata(forTripId: String): RideTripSidecarMetadata = synchronized(lock) {
        cache[forTripId] ?: RideTripSidecarMetadata()
    }

    fun updateMetadata(
        forTripId: String,
        transform: (RideTripSidecarMetadata) -> RideTripSidecarMetadata
    ): RideTripSidecarMetadata = synchronized(lock) {
        val current = cache[forTripId] ?: RideTripSidecarMetadata()
        val updated = transform(current)
        cache[forTripId] = updated
        persistLocked()
        updated
    }

    /**
     * Binds a confirmed historical battery snapshot to [tripId] ONLY if the trip has no existing battery snapshot.
     * Guarantees historical trips are immutable once bound and never overwritten by later battery changes.
     */
    fun bindConfirmedBatterySnapshotIfAbsent(
        forTripId: String,
        deviceUUID: String?,
        profile: RideAnalyticsBatteryPackProfile?,
        customLabel: String? = null
    ): Boolean {
        val snapshot = RideBatterySnapshotResolver.makeConfirmedSnapshot(
            deviceUUID = deviceUUID,
            profile = profile,
            customLabel = customLabel
        ) ?: return false
        return bindSnapshotIfAbsent(forTripId, snapshot)
    }

    /**
     * Binds a pre-validated immutable [RideTripBatteryCapacitySnapshot] ONLY if [forTripId] has no existing battery snapshot.
     */
    fun bindSnapshotIfAbsent(
        forTripId: String,
        snapshot: RideTripBatteryCapacitySnapshot
    ): Boolean {
        if (!snapshot.nominalWh.isFinite() || snapshot.nominalWh <= 100.0) return false
        return synchronized(lock) {
            val current = cache[forTripId] ?: RideTripSidecarMetadata()
            val alreadyHasBattery = RideBatterySnapshotResolver.normalizedUUID(current.batteryDeviceUUID) != null ||
                RideBatterySnapshotResolver.normalizedLabel(current.batterySnapshotLabel) != null ||
                (current.batteryNominalWh != null && current.batteryNominalWh > 100.0)
            if (alreadyHasBattery) return@synchronized false

            cache[forTripId] = current.copy(
                batteryDeviceUUID = snapshot.deviceUUID,
                batterySnapshotLabel = snapshot.label,
                batteryCapacityAh = snapshot.capacityAh,
                batteryNominalVoltageV = snapshot.nominalVoltageV,
                batteryNominalWh = snapshot.nominalWh
            )
            persistLocked()
            true
        }
    }

    private fun persistLocked() {
        val root = LinkedHashMap<String, Any?>()
        for ((tripId, meta) in cache) {
            val entry = LinkedHashMap<String, Any?>()
            entry["tags"] = meta.tags
            if (meta.vehicleSnapshotName != null) entry["vehicleSnapshotName"] = meta.vehicleSnapshotName
            if (meta.batteryDeviceUUID != null) entry["batteryDeviceUUID"] = meta.batteryDeviceUUID
            if (meta.batterySnapshotLabel != null) entry["batterySnapshotLabel"] = meta.batterySnapshotLabel
            if (meta.batteryCapacityAh != null) entry["batteryCapacityAh"] = meta.batteryCapacityAh
            if (meta.batteryNominalVoltageV != null) entry["batteryNominalVoltageV"] = meta.batteryNominalVoltageV
            if (meta.batteryNominalWh != null) entry["batteryNominalWh"] = meta.batteryNominalWh
            if (meta.modTag != null) entry["modTag"] = meta.modTag
            root[tripId] = entry
        }
        storage.putString(storageKey, MiniJson.stringify(root))
    }

    companion object {
        const val DEFAULT_STORAGE_KEY = "custom.rideV3.tripMetadata.v1"

        private fun decodeAll(json: String): Map<String, RideTripSidecarMetadata>? {
            return try {
                val obj = MiniJson.parseObject(json)
                val out = LinkedHashMap<String, RideTripSidecarMetadata>()
                for ((tripId, rawVal) in obj) {
                    @Suppress("UNCHECKED_CAST")
                    val map = rawVal as? Map<String, Any?> ?: continue
                    val tags = (map["tags"] as? List<*>)?.mapNotNull { it as? String } ?: emptyList()
                    out[tripId] = RideTripSidecarMetadata(
                        tags = tags,
                        vehicleSnapshotName = map["vehicleSnapshotName"] as? String,
                        batteryDeviceUUID = map["batteryDeviceUUID"] as? String,
                        batterySnapshotLabel = map["batterySnapshotLabel"] as? String,
                        batteryCapacityAh = (map["batteryCapacityAh"] as? Number)?.toDouble(),
                        batteryNominalVoltageV = (map["batteryNominalVoltageV"] as? Number)?.toDouble(),
                        batteryNominalWh = (map["batteryNominalWh"] as? Number)?.toDouble(),
                        modTag = map["modTag"] as? String
                    )
                }
                out
            } catch (_: Throwable) {
                null
            }
        }
    }
}

/**
 * V3-03a + V3-03b + Rev 4–7: Session-scoped immutable historical battery snapshot coordinator.
 * Exact 1:1 port of Swift `RideSessionBatterySnapshotCoordinator`.
 */
class RideSessionBatterySnapshotCoordinator(
    maxTrackedSessions: Int = 64
) {
    private data class SessionState(
        val observedBMSUUIDs: MutableSet<String> = HashSet(),
        var capturedSnapshot: RideTripBatteryCapacitySnapshot? = null,
        var isConflicted: Boolean = false,
        var isFrozen: Boolean = false,
        var backfillEligibleBMSUUID: String? = null,
        var isEligibilityRevoked: Boolean = false,
        var activeRevocationMonotonicUptime: Double? = null,
        var activeWallOnlyRevocationTimestamp: Double? = null,
        var activeRevocationConnectionGeneration: Long? = null,
        var requiresAuthoritativeOrGenerationProof: Boolean = false,
        var hasUnprovenGenerationlessRevocation: Boolean = false,
        var lastEligibilityEventUptime: Double? = null,
        var lastEligibilityWallTimestamp: Double? = null,
        var lastEligibilityConnectionGeneration: Long? = null
    )

    private val lock = Any()
    private val sessions = HashMap<String, SessionState>()
    private val sessionOrder = ArrayList<String>()
    private val consumedSessionIds = HashSet<String>()
    private val consumedOrder = ArrayList<String>()
    private val maxTrackedSessions: Int = max(8, maxTrackedSessions)

    fun recordObservedTarget(
        sessionId: String,
        target: RideBatteryProfileTarget,
        confirmedProfile: RideAnalyticsBatteryPackProfile? = null,
        customLabel: String? = null,
        eventUptime: Double? = null,
        wallTimestamp: Double? = null,
        connectionGeneration: Long? = null,
        isAuthoritativeLiveSample: Boolean = false,
        allowSnapshotCapture: Boolean = true
    ) {
        if (sessionId.isEmpty()) return
        if (target !is RideBatteryProfileTarget.OnlineBMS) return
        val normUUID = RideBatterySnapshotResolver.normalizedUUID(target.deviceUUID) ?: return

        synchronized(lock) {
            if (sessionId in consumedSessionIds) return
            val state = sessions[sessionId] ?: SessionState()
            if (state.isFrozen) return

            state.observedBMSUUIDs.add(normUUID)
            if (state.observedBMSUUIDs.size > 1) {
                state.isConflicted = true
                state.capturedSnapshot = null
                state.backfillEligibleBMSUUID = null
                upsertSessionLocked(sessionId, state)
                return
            }

            val hasInvalidTimestamp = (eventUptime != null && !eventUptime.isFinite()) ||
                (wallTimestamp != null && !wallTimestamp.isFinite())
            val validMono = if (hasInvalidTimestamp) null else eventUptime
            val validWall = if (hasInvalidTimestamp) null else wallTimestamp

            val canApplyOnlineEligibility = run {
                if (!allowSnapshotCapture || hasInvalidTimestamp) return@run false
                if (state.isEligibilityRevoked) {
                    val hasGenerationProof = run {
                        if (state.hasUnprovenGenerationlessRevocation) return@run false
                        val revGen = state.activeRevocationConnectionGeneration ?: return@run false
                        val evGen = connectionGeneration ?: return@run false
                        if (evGen <= revGen) return@run false
                        val lastGen = state.lastEligibilityConnectionGeneration
                        if (lastGen != null && evGen <= lastGen) return@run false
                        true
                    }

                    // 1. Active revocation carries capture-time connection generation
                    val revGen = state.activeRevocationConnectionGeneration
                    if (revGen != null) {
                        if (connectionGeneration != null) {
                            if (connectionGeneration <= revGen) return@run false
                        } else {
                            if (!isAuthoritativeLiveSample) return@run false
                        }
                    }

                    // 2. Active revocation carries monotonic timestamp
                    val revMono = state.activeRevocationMonotonicUptime
                    if (revMono != null) {
                        if (validMono == null || validMono <= revMono) return@run false
                    }

                    // 3. Wall-only revocation occurred in a monotonic-clock session
                    if (state.requiresAuthoritativeOrGenerationProof) {
                        if (!isAuthoritativeLiveSample && !hasGenerationProof) return@run false
                    }

                    // 4. Pure wall-only sessions (or non-authoritative without generation proof)
                    val revWall = state.activeWallOnlyRevocationTimestamp
                    if (revWall != null && !isAuthoritativeLiveSample && !hasGenerationProof) {
                        if (validWall == null || validWall <= revWall) return@run false
                    }

                    // 5. Require strictly newer than latest accepted eligibility watermark
                    val lastMono = state.lastEligibilityEventUptime
                    if (lastMono != null) {
                        if (validMono != null) {
                            if (validMono <= lastMono) return@run false
                        } else {
                            if (!hasGenerationProof) return@run false
                        }
                    } else {
                        val lastWall = state.lastEligibilityWallTimestamp
                        if (lastWall != null && !isAuthoritativeLiveSample && !hasGenerationProof) {
                            if (validWall == null || validWall <= lastWall) return@run false
                        }
                    }

                    return@run validMono != null || validWall != null || hasGenerationProof
                }

                val lastGen = state.lastEligibilityConnectionGeneration
                if (connectionGeneration != null && lastGen != null && connectionGeneration < lastGen) {
                    return@run false
                }
                val lastMono = state.lastEligibilityEventUptime
                if (validMono != null && lastMono != null) {
                    return@run validMono >= lastMono
                }
                val lastWall = state.lastEligibilityWallTimestamp
                if (validMono == null && validWall != null && lastWall != null) {
                    return@run validWall >= lastWall
                }
                true
            }

            if (canApplyOnlineEligibility) {
                state.isEligibilityRevoked = false
                state.activeRevocationMonotonicUptime = null
                state.activeWallOnlyRevocationTimestamp = null
                state.activeRevocationConnectionGeneration = null
                state.requiresAuthoritativeOrGenerationProof = false
                state.hasUnprovenGenerationlessRevocation = false
                if (state.capturedSnapshot == null) {
                    RideBatterySnapshotResolver.makeConfirmedHistoricalSnapshot(
                        target = RideBatteryProfileTarget.OnlineBMS(normUUID),
                        profile = confirmedProfile,
                        customLabel = customLabel
                    )?.let { snap ->
                        state.capturedSnapshot = snap
                    }
                }
                if (validMono != null) {
                    state.lastEligibilityEventUptime = max(state.lastEligibilityEventUptime ?: validMono, validMono)
                }
                if (validWall != null) {
                    state.lastEligibilityWallTimestamp = max(state.lastEligibilityWallTimestamp ?: validWall, validWall)
                }
                if (connectionGeneration != null) {
                    state.lastEligibilityConnectionGeneration =
                        max(state.lastEligibilityConnectionGeneration ?: connectionGeneration, connectionGeneration)
                }
                state.backfillEligibleBMSUUID = normUUID
            }

            upsertSessionLocked(sessionId, state)
        }
    }

    fun revokeBackfillEligibility(
        sessionId: String,
        eventUptime: Double? = null,
        wallTimestamp: Double? = null,
        isWallTimestampExplicitCapture: Boolean = true,
        connectionGeneration: Long? = null
    ) {
        @Suppress("UNUSED_VARIABLE")
        val unusedFlag = isWallTimestampExplicitCapture
        if (sessionId.isEmpty()) return
        synchronized(lock) {
            if (sessionId in consumedSessionIds) return
            val state = sessions[sessionId] ?: SessionState()
            if (state.isFrozen) return

            val validMono = eventUptime?.takeIf { it.isFinite() }
            val validWall = wallTimestamp?.takeIf { it.isFinite() }

            if (connectionGeneration != null) {
                val lastGen = state.lastEligibilityConnectionGeneration
                if (lastGen != null && connectionGeneration < lastGen) return
                val revGen = state.activeRevocationConnectionGeneration
                if (revGen != null && connectionGeneration < revGen) return
            }
            if (validMono != null) {
                val lastMono = state.lastEligibilityEventUptime
                if (lastMono != null && validMono < lastMono) return
                val revMono = state.activeRevocationMonotonicUptime
                if (revMono != null && validMono < revMono) return
            }

            state.isEligibilityRevoked = true
            state.backfillEligibleBMSUUID = null
            if (connectionGeneration != null) {
                state.activeRevocationConnectionGeneration =
                    max(state.activeRevocationConnectionGeneration ?: connectionGeneration, connectionGeneration)
                state.lastEligibilityConnectionGeneration =
                    max(state.lastEligibilityConnectionGeneration ?: connectionGeneration, connectionGeneration)
            }
            if (validMono != null) {
                state.activeRevocationMonotonicUptime =
                    max(state.activeRevocationMonotonicUptime ?: validMono, validMono)
                state.lastEligibilityEventUptime =
                    max(state.lastEligibilityEventUptime ?: validMono, validMono)
            } else {
                if (connectionGeneration == null) {
                    state.hasUnprovenGenerationlessRevocation = true
                }
                if (validWall != null) {
                    state.activeWallOnlyRevocationTimestamp =
                        max(state.activeWallOnlyRevocationTimestamp ?: validWall, validWall)
                }
                if (state.lastEligibilityEventUptime != null || state.activeRevocationMonotonicUptime != null) {
                    state.requiresAuthoritativeOrGenerationProof = true
                }
            }
            upsertSessionLocked(sessionId, state)
        }
    }

    fun updateConfirmedProfileIfObserved(
        sessionId: String,
        deviceUUID: String,
        profile: RideAnalyticsBatteryPackProfile,
        customLabel: String? = null
    ) {
        if (sessionId.isEmpty()) return
        val normUUID = RideBatterySnapshotResolver.normalizedUUID(deviceUUID) ?: return
        synchronized(lock) {
            if (sessionId in consumedSessionIds) return
            val state = sessions[sessionId] ?: return
            if (state.isFrozen || state.isConflicted) return
            if (state.observedBMSUUIDs != setOf(normUUID)) return
            if (state.backfillEligibleBMSUUID != normUUID) return
            if (state.capturedSnapshot != null) return

            RideBatterySnapshotResolver.makeConfirmedHistoricalSnapshot(
                target = RideBatteryProfileTarget.OnlineBMS(normUUID),
                profile = profile,
                customLabel = customLabel
            )?.let { snap ->
                state.capturedSnapshot = snap
            }
        }
    }

    fun freezeSession(
        sessionId: String,
        liveTarget: RideBatteryProfileTarget? = null,
        confirmedProfile: RideAnalyticsBatteryPackProfile? = null,
        customLabel: String? = null
    ) {
        if (sessionId.isEmpty()) return
        synchronized(lock) {
            if (sessionId in consumedSessionIds) return
            val state = sessions[sessionId] ?: SessionState()
            if (state.isFrozen) return

            if (liveTarget is RideBatteryProfileTarget.OnlineBMS) {
                val normUUID = RideBatterySnapshotResolver.normalizedUUID(liveTarget.deviceUUID)
                if (normUUID != null) {
                    state.observedBMSUUIDs.add(normUUID)
                    if (state.observedBMSUUIDs.size > 1) {
                        state.isConflicted = true
                        state.capturedSnapshot = null
                    } else if (!state.isConflicted && state.capturedSnapshot == null) {
                        state.capturedSnapshot = RideBatterySnapshotResolver.makeConfirmedHistoricalSnapshot(
                            target = RideBatteryProfileTarget.OnlineBMS(normUUID),
                            profile = confirmedProfile,
                            customLabel = customLabel
                        )
                    }
                }
            }

            state.backfillEligibleBMSUUID = null
            state.isFrozen = true
            upsertSessionLocked(sessionId, state)
        }
    }

    fun consumeAndBindIfEligible(
        sessionId: String,
        into: RideTripSidecarStore
    ): Boolean {
        if (sessionId.isEmpty()) return false
        val snapshotToBind: RideTripBatteryCapacitySnapshot? = synchronized(lock) {
            if (sessionId in consumedSessionIds) return@synchronized null
            val state = sessions[sessionId]
            if (state == null || !state.isFrozen) return@synchronized null
            sessions.remove(sessionId)
            sessionOrder.remove(sessionId)
            markConsumedLocked(sessionId)
            if (state.isConflicted) return@synchronized null
            state.capturedSnapshot
        }
        if (snapshotToBind == null) return false
        return into.bindSnapshotIfAbsent(sessionId, snapshotToBind)
    }

    fun discardSession(sessionId: String) {
        if (sessionId.isEmpty()) return
        synchronized(lock) {
            sessions.remove(sessionId)
            sessionOrder.remove(sessionId)
        }
    }

    fun discardUnfrozenSession(sessionId: String) {
        if (sessionId.isEmpty()) return
        synchronized(lock) {
            val state = sessions[sessionId] ?: return
            if (state.isFrozen) return
            sessions.remove(sessionId)
            sessionOrder.remove(sessionId)
        }
    }

    fun pendingSnapshot(forSessionId: String): RideTripBatteryCapacitySnapshot? = synchronized(lock) {
        val state = sessions[forSessionId] ?: return@synchronized null
        if (state.isConflicted) null else state.capturedSnapshot
    }

    private fun upsertSessionLocked(sessionId: String, state: SessionState) {
        if (!sessions.containsKey(sessionId)) {
            sessionOrder.add(sessionId)
            if (sessionOrder.size > maxTrackedSessions) {
                val unfrozenIdx = sessionOrder.indexOfFirst { sessions[it]?.isFrozen == false }
                val evicted = if (unfrozenIdx >= 0) {
                    sessionOrder.removeAt(unfrozenIdx)
                } else {
                    sessionOrder.removeAt(0)
                }
                sessions.remove(evicted)
            }
        }
        sessions[sessionId] = state
    }

    private fun markConsumedLocked(sessionId: String) {
        if (consumedSessionIds.add(sessionId)) {
            consumedOrder.add(sessionId)
            if (consumedOrder.size > maxTrackedSessions * 2) {
                val evicted = consumedOrder.removeAt(0)
                consumedSessionIds.remove(evicted)
            }
        }
    }
}

/**
 * Pure helper for V3-02 share poster privacy masking (never falls back to unmasked route when masked).
 */
object RideSharePrivacyHelper {
    fun maskedCoordinates(
        points: List<RideAnalyticsTrackPoint>,
        maskStartEndRegion: Boolean,
        maskRadiusMeters: Double = 300.0
    ): List<Pair<Double, Double>> {
        val valid = points.filter { RideAnalyticsGeoMath.isValidCoordinate(it.latitude, it.longitude) }
        if (valid.size < 2) return emptyList()
        if (!maskStartEndRegion) {
            return valid.map { Pair(it.latitude, it.longitude) }
        }
        val first = valid.first()
        val last = valid.last()
        val filtered = valid.filter { pt ->
            val dStart = RideAnalyticsGeoMath.haversineMeters(pt.latitude, pt.longitude, first.latitude, first.longitude)
            val dEnd = RideAnalyticsGeoMath.haversineMeters(pt.latitude, pt.longitude, last.latitude, last.longitude)
            dStart >= maskRadiusMeters && dEnd >= maskRadiusMeters
        }
        return if (filtered.size >= 2) filtered.map { Pair(it.latitude, it.longitude) } else emptyList()
    }
}

// MARK: - Phase 2 Core Chart Data & Peak/Gap-Preserving Downsampler (V3-06 Shared Production Algorithm)

enum class RideChartMetricKind(val rawValue: String, val title: String, val unit: String) {
    SPEED("speed", "车速", "km/h"),
    ACCELERATION("acceleration", "加速度", "m/s²"),
    POWER("power", "功率", "W"),
    CURRENT("current", "电流", "A"),
    VOLTAGE("voltage", "电压", "V"),
    SOC("soc", "SOC", "%"),
    CELL_DELTA("cellDelta", "压差", "mV"),
    ALTITUDE("altitude", "海拔", "m"),
    GRADE("grade", "坡度", "%"),
    GEAR("gear", "挡位", "档"),
    CUMULATIVE_WH("cumulativeWh", "累计电量", "Wh")
}

data class RideChartSampleRow(
    val timestamp: Double,
    val elapsedSec: Double,
    val distanceKm: Double,
    val isGapBreakBefore: Boolean,
    val values: Map<RideChartMetricKind, Double>
)

object RideChartDownsampler {
    fun buildRows(raw: List<RideAnalyticsTrackPoint>): List<RideChartSampleRow> {
        val pts = ArrayList<RideAnalyticsTrackPoint>(raw.size)
        var lastTs: Double? = null
        for (p in raw) {
            if (!p.timestamp.isFinite()) continue
            if (lastTs != null && p.timestamp <= lastTs) continue
            lastTs = p.timestamp
            pts.add(p)
        }
        val firstTs = pts.firstOrNull()?.timestamp ?: return emptyList()
        val rows = ArrayList<RideChartSampleRow>(pts.size)
        var accDistKm = 0.0
        var accWh = 0.0

        for (i in pts.indices) {
            val p = pts[i]
            var isGap = false
            var accel: Double? = null
            var gradePct: Double? = null

            if (i > 0) {
                val prev = pts[i - 1]
                val dt = p.timestamp - prev.timestamp
                if (dt > RideAnalyticsThresholds.DEFAULT.maxContinuousGapSec) {
                    isGap = true
                } else if (dt > 0.0) {
                    val dKm = max(0.0, 0.5 * (max(0.0, prev.speedKmh) + max(0.0, p.speedKmh)) / 3600.0 * dt)
                    accDistKm += dKm
                    val a = ((p.speedKmh - prev.speedKmh) / 3.6) / dt
                    if (abs(a) <= 12.0) accel = a
                    if (dKm * 1000.0 >= 5.0 && prev.altitudeMeters != 0.0 && p.altitudeMeters != 0.0) {
                        val g = ((p.altitudeMeters - prev.altitudeMeters) / (dKm * 1000.0)) * 100.0
                        if (abs(g) <= 35.0) gradePct = g
                    }
                    val p0 = prev.powerWatts
                    val p1 = p.powerWatts
                    if (dt <= EnergyCredibilityPolicy.MAX_POWER_SAMPLE_AGE_SEC &&
                        p0 != null && p1 != null && p0.isFinite() && p1.isFinite()
                    ) {
                        accWh += 0.5 * (p0 + p1) * dt / 3600.0
                    }
                }
            }

            val vals = HashMap<RideChartMetricKind, Double>()
            vals[RideChartMetricKind.SPEED] = max(0.0, p.speedKmh)
            if (accel != null) vals[RideChartMetricKind.ACCELERATION] = accel
            val w = p.powerWatts
            if (w != null && w.isFinite()) {
                vals[RideChartMetricKind.POWER] = w
                vals[RideChartMetricKind.CUMULATIVE_WH] = accWh
            }
            val c = p.currentA
            if (c != null && c.isFinite()) vals[RideChartMetricKind.CURRENT] = c
            val v = p.voltageV
            if (v != null && v.isFinite() && v >= 10.0) vals[RideChartMetricKind.VOLTAGE] = v
            p.socPercent?.let { vals[RideChartMetricKind.SOC] = it.toDouble() }
            p.cellDeltaMv?.takeIf { it >= 0 }?.let { vals[RideChartMetricKind.CELL_DELTA] = it.toDouble() }
            if (p.altitudeMeters != 0.0) vals[RideChartMetricKind.ALTITUDE] = p.altitudeMeters
            if (gradePct != null) vals[RideChartMetricKind.GRADE] = gradePct
            p.gearRaw?.let { vals[RideChartMetricKind.GEAR] = it.toDouble() }

            rows.add(
                RideChartSampleRow(
                    timestamp = p.timestamp,
                    elapsedSec = max(0.0, p.timestamp - firstTs),
                    distanceKm = accDistKm,
                    isGapBreakBefore = isGap,
                    values = vals
                )
            )
        }
        return rows
    }

    fun downsamplePreservingExtrema(
        rows: List<RideChartSampleRow>,
        metric: RideChartMetricKind,
        maxPoints: Int
    ): List<RideChartSampleRow> {
        if (rows.size <= maxPoints || maxPoints < 4) return rows
        val bucketCount = maxPoints / 2
        val stride = rows.size.toDouble() / bucketCount.toDouble()
        val selectedIndices = ArrayList<Int>(maxPoints)

        for (b in 0 until bucketCount) {
            val lo = (b.toDouble() * stride).toInt()
            val hi = min(rows.size, ((b + 1).toDouble() * stride).toInt())
            if (lo >= hi) continue
            var minIdx: Int? = null
            var maxIdx: Int? = null
            var minVal = Double.MAX_VALUE
            var maxVal = -Double.MAX_VALUE
            for (idx in lo until hi) {
                val v = rows[idx].values[metric] ?: continue
                if (v < minVal) {
                    minVal = v
                    minIdx = idx
                }
                if (v > maxVal) {
                    maxVal = v
                    maxIdx = idx
                }
            }
            if (minIdx != null && maxIdx != null) {
                if (minIdx <= maxIdx) {
                    selectedIndices.add(minIdx)
                    if (maxIdx != minIdx) selectedIndices.add(maxIdx)
                } else {
                    selectedIndices.add(maxIdx)
                    selectedIndices.add(minIdx)
                }
            }
        }

        val out = ArrayList<RideChartSampleRow>(selectedIndices.size)
        var prevRawIdx: Int? = null
        for (rawIdx in selectedIndices) {
            val src = rows[rawIdx]
            var hasBreak = src.isGapBreakBefore
            val prev = prevRawIdx
            if (prev != null && prev < rawIdx) {
                for (mid in (prev + 1)..rawIdx) {
                    if (rows[mid].isGapBreakBefore || rows[mid].values[metric] == null) {
                        hasBreak = true
                        break
                    }
                }
            }
            if (hasBreak != src.isGapBreakBefore) {
                out.add(src.copy(isGapBreakBefore = true))
            } else {
                out.add(src)
            }
            prevRawIdx = rawIdx
        }
        return out
    }
}

data class RideManualRouteDefinition(
    val id: String = UUID.randomUUID().toString(),
    val name: String,
    val representativeTripId: String,
    val createdAt: Double = System.currentTimeMillis() / 1000.0
)

data class RideMaintenanceReminder(
    val id: String = UUID.randomUUID().toString(),
    val title: String,
    val intervalKm: Double,
    val lastServiceOdometerKm: Double = 0.0,
    val notes: String = ""
) {
    val sanitizedIntervalKm: Double = max(50.0, intervalKm)
    val sanitizedLastServiceOdometerKm: Double = max(0.0, lastServiceOdometerKm)

    fun remainingKm(currentCumulativeKm: Double): Double =
        (sanitizedLastServiceOdometerKm + sanitizedIntervalKm) - max(0.0, currentCumulativeKm)

    fun progressRatio(currentCumulativeKm: Double): Double {
        val elapsed = max(0.0, currentCumulativeKm - sanitizedLastServiceOdometerKm)
        return min(1.0, elapsed / max(1.0, sanitizedIntervalKm))
    }

    companion object {
        val DEFAULT_REMINDERS: List<RideMaintenanceReminder> = listOf(
            RideMaintenanceReminder("maint-tire", "胎压与轮胎磨损检查", 500.0, notes = "检查前后胎压及胎面异物"),
            RideMaintenanceReminder("maint-brake", "刹车片与碟盘检查", 2000.0, notes = "检查来令片厚度与刹车油"),
            RideMaintenanceReminder("maint-gear-oil", "减速箱齿轮油更换", 3000.0, notes = "中置电机车型按里程更换"),
            RideMaintenanceReminder("maint-battery", "电池均衡与插头巡检", 1500.0, notes = "关注满电静置压差与大电流插头温升")
        )
    }
}
