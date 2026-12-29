// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.sensor

import com.zyfzsi.ninebotdash.core.custom.CustomDiagLevel
import com.zyfzsi.ninebotdash.core.custom.CustomDiagModule
import com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore
import com.zyfzsi.ninebotdash.core.custom.OdometerCalibrationConstants.MAX_PLAUSIBLE_GPS_SPEED_KMH
import java.util.Locale
import kotlin.math.abs
import kotlin.math.max

internal data class GpsContext(
    val dashboardWiFi: WiFi = WiFi.notDetected,
    val streaming: Boolean = false,
    val streamReady: Boolean = false,
    val background: Boolean = false,
    val bleConnected: Boolean = false,
    val bleKmh: Double? = null,
    val bleAgeSec: Double? = null
) {
    enum class WiFi { notDetected, ambiguous, dashboard }

    // The arbiter can retain wheel speed for six seconds; that is too old for a cross-check.
    val freshBle = bleKmh?.takeIf {
        bleConnected && bleAgeSec != null && bleAgeSec in 0.0..1.5 && it.isFinite() && it >= 0.0
    }
}

internal data class GnssSignal(
    val uptime: Double, val visible: Int, val used: Int, val meanCn0DbHz: Double?
)

internal data class GpsSpeedDecision(
    val mps: Double? = null, val accuracy: Double? = null,
    val source: String = "none", val reason: String = "ok"
)

/** Maintain separate callback and speed continuity: a rejected leg is still useful for diagnostics. */
internal class GpsSpeedMonitor<P : Any>(private val distance: (P, P) -> Double) {
    private var previousPoint: P? = null
    private var previousTime: Double? = null
    private var anchorPoint: P? = null
    private var anchorTime = 0.0
    private var anchorAccuracy: Double? = null
    private var acceptedTime = Double.NEGATIVE_INFINITY
    private var acceptedKmh = 0.0
    private var pendingOrigin: P? = null
    private var pendingKmh = 0.0
    var dtSec: Double? = null
        private set
    var stepM: Double? = null
        private set
    var tripStepM = 0.0
        private set

    fun reset() {
        previousPoint = null
        previousTime = null
        anchorPoint = null
        anchorAccuracy = null
        acceptedTime = Double.NEGATIVE_INFINITY
        pendingOrigin = null
    }

    fun observe(
        point: P?, timestamp: Double, age: Double, accuracy: Double,
        systemMps: Double?, speedAccuracy: Double?, context: GpsContext
    ): GpsSpeedDecision {
        val callback = previousPoint
        dtSec = previousTime?.let { timestamp - it }
        stepM = if (point != null && callback != null) distance(point, callback) else null
        val previous = anchorPoint
        val dt = previous?.let { timestamp - anchorTime }
        val step = if (point == null || previous == null) null
            else if (previous === callback) stepM else distance(point, previous)
        previousPoint = point
        previousTime = timestamp
        tripStepM = 0.0
        // At 5 Hz the next fix is not necessarily a new speed observation.
        if (systemMps == null && age in -1.0..3.0 && accuracy in 0.0..35.0 &&
            dt != null && dt > 0 && (dtSec ?: 0.0) > 0 && step != null &&
            (dt < 0.4 || (dt < 0.95 && step < 2)) && step / dt * 3.6 <= MAX_PLAUSIBLE_GPS_SPEED_KMH) {
            return GpsSpeedDecision(reason = "delta_wait")
        }
        anchorPoint = null
        val pending = pendingOrigin
        pendingOrigin = null
        val previousAccuracy = anchorAccuracy
        anchorAccuracy = null
        if (point == null || accuracy !in 0.0..65.0) return GpsSpeedDecision(reason = "invalid_fix")
        if (age !in -1.0..3.0) return GpsSpeedDecision(reason = "fix_age")
        // An out-of-order callback updates diagnostic dt, but cannot move speed time backwards.
        if ((dtSec ?: 1.0) <= 0 || (dt != null && dt <= 0.0) || timestamp <= acceptedTime) return GpsSpeedDecision(reason = "time_order")

        val wheel = context.freshBle
        val elapsed = timestamp - acceptedTime
        fun implausible(kmh: Double): Boolean {
            if (!kmh.isFinite() || kmh !in 0.0..MAX_PLAUSIBLE_GPS_SPEED_KMH) return true
            if (wheel != null && abs(kmh - wheel) > max(20.0, wheel * 0.45) + 18 * abs(age - (context.bleAgeSec ?: 0.0))) return true
            return elapsed in 0.0..3.0 && kmh - acceptedKmh > 8 + 18 * elapsed
        }

        var result = GpsSpeedDecision()
        if (systemMps != null) {
            if (implausible(systemMps * 3.6)) return GpsSpeedDecision(reason = "system_speed")
            if (speedAccuracy != null && speedAccuracy !in 0.0..5.0) return GpsSpeedDecision(reason = "speed_accuracy")
            result = GpsSpeedDecision(systemMps, speedAccuracy, "system")
        }
        if (previousAccuracy == null || previous == null || dt == null || step == null) {
            if (systemMps == null) result = GpsSpeedDecision(reason = "no_anchor")
        } else if (dt > 3.0) {
            result = result.copy(reason = "gap")
        } else {
            val delta = step / dt * 3.6
            val jump = !delta.isFinite() || delta > MAX_PLAUSIBLE_GPS_SPEED_KMH ||
                (dt >= 0.4 && step >= 5 && (implausible(delta) ||
                    (systemMps != null && abs(delta - systemMps * 3.6) > 25)))
            if (jump) {
                // Independent Doppler speed can remain valid even when the position jumps.
                result = result.copy(reason = "position_jump")
            } else if (systemMps == null) {
                val acc = max(accuracy, previousAccuracy)
                result = when {
                    dt < 0.4 || acc > 35 || step > 90 -> GpsSpeedDecision(reason = "delta_quality")
                    step < 1.2 && acc <= 20 && (wheel ?: 0.0) < 5 -> GpsSpeedDecision(0.0, 1.5, "delta_zero")
                    step < 2 || implausible(delta) -> GpsSpeedDecision(reason = "delta_rejected")
                    // A snap-back looks like a second leg of similar speed but has no net progress.
                    wheel == null && elapsed > 3 && delta > 30 && (pending == null ||
                        abs(pendingKmh - delta) > 15 || distance(point, pending) <= max(step, distance(previous, pending))) -> {
                        pendingOrigin = previous
                        pendingKmh = delta
                        GpsSpeedDecision(reason = "delta_unconfirmed")
                    }
                    else -> GpsSpeedDecision(step / dt, max(3.0, acc / 5), "delta")
                }
            }
        }
        if (result.reason != "position_jump") {
            anchorPoint = point
            anchorTime = timestamp
            anchorAccuracy = accuracy
            if (result.reason == "ok" && previousAccuracy != null && accuracy <= 35 && step != null &&
                step in 1.2..120.0 && dt != null && dt > 0.0 && dt <= 3.0 &&
                step / dt * 3.6 <= MAX_PLAUSIBLE_GPS_SPEED_KMH) tripStepM = step
        }
        result.mps?.let {
            acceptedTime = timestamp
            acceptedKmh = it * 3.6
        }
        return result
    }
}

internal class GpsDiagnostics {
    private data class State(
        val wifi: GpsContext.WiFi, val streaming: Boolean, val ready: Boolean, val background: Boolean,
        val connected: Boolean, val fresh: Boolean, val gnssFresh: Boolean, val reason: String, val source: String
    )
    private var lastState: State? = null
    private var lastTime = Double.NEGATIVE_INFINITY

    fun report(
        context: GpsContext, uptime: Double, age: Double, dt: Double?, step: Double?, accuracy: Double,
        systemMps: Double?, speedAccuracy: Double?, decision: GpsSpeedDecision, fusedKmh: Double,
        signal: GnssSignal?, store: CustomDiagnosticLogStore = CustomDiagnosticLogStore.shared
    ) {
        val gnss = signal?.takeIf { uptime - it.uptime in 0.0..3.0 }
        val state = State(context.dashboardWiFi, context.streaming, context.streamReady, context.background,
            context.bleConnected, context.freshBle != null, gnss != null, decision.reason, decision.source)
        val abnormal = decision.reason != "ok"
        if (state == lastState && uptime - lastTime < (if (abnormal) 1.0 else 10.0)) return
        lastState = state
        lastTime = uptime
        fun number(value: Double?): String = if (value != null && value.isFinite())
            String.format(Locale.US, "%.2f", value) else "-"
        // Explicit allowlist even with export redaction disabled: no coordinates, IDs or Wi-Fi names.
        store.log(
            if (abnormal) CustomDiagLevel.WARN else CustomDiagLevel.INFO, CustomDiagModule.GPS,
            if (abnormal) "gps_anomaly" else "gps_sample", "GPS ${decision.reason} / ${decision.source}",
            kv = mapOf(
                "dashWiFi" to state.wifi.name, "streaming" to state.streaming.toString(),
                "streamReady" to state.ready.toString(), "background" to state.background.toString(),
                "dtSec" to number(dt), "ageSec" to number(age), "accuracyM" to number(accuracy),
                "stepM" to number(step), "deltaKmh" to number(if (dt != null && dt > 0 && step != null) step / dt * 3.6 else null),
                "systemKmh" to number(systemMps?.times(3.6)), "speedAccuracyMps" to number(speedAccuracy),
                "source" to decision.source, "acceptedKmh" to number(decision.mps?.times(3.6)), "fusedKmh" to number(fusedKmh),
                "bleConnected" to state.connected.toString(), "bleKmh" to number(context.bleKmh),
                "bleAgeSec" to number(context.bleAgeSec), "bleFresh" to state.fresh.toString(),
                "reason" to decision.reason, "action" to if (decision.mps == null) "skip_speed" else "fuse",
                "satellitesVisible" to (gnss?.visible?.toString() ?: "-"), "satellitesUsed" to (gnss?.used?.toString() ?: "-"),
                "meanCn0DbHz" to number(gnss?.meanCn0DbHz), "gnssAgeSec" to number(signal?.let { uptime - it.uptime })
            )
        )
    }
}
