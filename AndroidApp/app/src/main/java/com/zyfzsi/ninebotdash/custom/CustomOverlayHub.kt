// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import android.os.SystemClock
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.renderer.DashCanvas

/**
 * Unified monotonic telemetry clock for Android production runtime.
 *
 * All production freshness/age checks MUST use `SystemClock.elapsedRealtimeNanos()`
 * (which advances across deep sleep, matching `DashboardRuntime`, `AndroidLocationMotionProvider`,
 * and BLE clients). Falls back to `System.nanoTime()` only in unmocked pure-JVM unit tests.
 */
object AndroidTelemetryClock {
    @Volatile
    var clockProvider: (() -> Double)? = null

    fun nowUptimeSec(): Double {
        clockProvider?.let { return it() }
        return try {
            val ns = SystemClock.elapsedRealtimeNanos()
            if (ns > 0L) ns / 1_000_000_000.0 else System.nanoTime() / 1_000_000_000.0
        } catch (_: RuntimeException) {
            System.nanoTime() / 1_000_000_000.0
        }
    }
}

/**
 * Single-gateway post-frame overlay hub invoked from the existing 1-line hook in `AndroidDashboardRenderer`.
 * Exact 1:1 port of iOS `CustomOverlayHub`.
 *
 * Zero-conflict guarantee:
 * - Replaces the existing `powerWaveformFX.recordAndDrawIfEnabled(...)` call in `AndroidDashboardRenderer`
 *   with `customOverlayHub.drawPostFrame(...)` (0 new hook lines in upstream files).
 * - Automatically covers all built-in themes, FluxVM hot-loaded themes, and daytime light mode.
 */
class CustomOverlayHub(
    val powerWaveform: PowerWaveformOverlayState = PowerWaveformOverlayState(),
    val safetyGuardian: SafetyGuardianState = SafetyGuardianState(),
    private val clockSec: () -> Double = { AndroidTelemetryClock.nowUptimeSec() }
) {
    fun reset() {
        powerWaveform.reset()
        safetyGuardian.reset()
    }

    /** Executes all custom post-frame overlays in a single unified read-only pass. */
    fun drawPostFrame(
        canvas: DashCanvas,
        snapshot: TelemetrySnapshot,
        isLightTheme: Boolean,
        sessionHub: CustomRideSessionHub? = CustomRideSessionHub.shared,
        isPreview: Boolean = false,
        monotonicUptimeSec: Double = clockSec()
    ) {
        val isDemo = isPreview ||
            snapshot.isSimulated ||
            snapshot.telemetrySource == com.zyfzsi.ninebotdash.core.telemetry.TelemetrySource.DEMO ||
            sessionHub == null
        val overlaySnapshot = if (isDemo) {
            CustomRideOverlaySnapshot()
        } else {
            sessionHub?.currentOverlaySnapshot(atMonotonicUptimeSec = monotonicUptimeSec)
                ?: CustomRideOverlaySnapshot()
        }

        powerWaveform.recordAndDrawIfEnabled(
            canvas = canvas,
            snapshot = snapshot,
            energyMetrics = overlaySnapshot.energyMetrics,
            isLightTheme = isLightTheme
        )

        safetyGuardian.evaluateAndDrawIfNeeded(
            canvas = canvas,
            snapshot = snapshot,
            bms = if (overlaySnapshot.bmsIsFresh) overlaySnapshot.bmsTelemetry else null,
            bmsConnected = overlaySnapshot.bmsIsFresh && overlaySnapshot.bmsConnected,
            isLightTheme = isLightTheme
        )
    }
}
