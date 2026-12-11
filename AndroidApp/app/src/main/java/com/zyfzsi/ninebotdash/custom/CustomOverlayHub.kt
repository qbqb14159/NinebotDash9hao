// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.renderer.DashCanvas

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
    val safetyGuardian: SafetyGuardianState = SafetyGuardianState()
) {
    fun reset() {
        powerWaveform.reset()
        safetyGuardian.reset()
    }

    /** Executes all custom post-frame overlays in a single unified pass. */
    fun drawPostFrame(
        canvas: DashCanvas,
        snapshot: TelemetrySnapshot,
        isLightTheme: Boolean,
        sessionHub: CustomRideSessionHub = CustomRideSessionHub.shared
    ) {
        val energyMetrics = sessionHub.ingestRenderSnapshot(snapshot)
        val bmsState = sessionHub.currentBMSState()

        powerWaveform.recordAndDrawIfEnabled(
            canvas = canvas,
            snapshot = snapshot,
            energyMetrics = energyMetrics,
            isLightTheme = isLightTheme
        )

        safetyGuardian.evaluateAndDrawIfNeeded(
            canvas = canvas,
            snapshot = snapshot,
            bms = bmsState.telemetry,
            bmsConnected = bmsState.connected,
            isLightTheme = isLightTheme
        )
    }
}
