// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import android.os.SystemClock
import com.zyfzsi.ninebotdash.core.custom.LiveEnergyConsumptionInput
import com.zyfzsi.ninebotdash.core.custom.NavigationEnergyOverlayState
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.renderer.DashCanvas
import com.zyfzsi.ninebotdash.renderer.DashColor
import com.zyfzsi.ninebotdash.renderer.DashFontWeight
import com.zyfzsi.ninebotdash.renderer.DashRect
import com.zyfzsi.ninebotdash.renderer.DashTextAlign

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
    val navigationEnergy: NavigationEnergyOverlayState = NavigationEnergyOverlayState(),
    private val clockSec: () -> Double = { AndroidTelemetryClock.nowUptimeSec() }
) {
    fun reset() {
        powerWaveform.reset()
        safetyGuardian.reset()
        navigationEnergy.reset()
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

        if (!isDemo && sessionHub != null) {
            val batteryInput = sessionHub.currentBatteryEnergyInput(
                snapshot = snapshot,
                atMonotonicUptimeSec = monotonicUptimeSec,
                isDemoOrPreview = false
            )
            val m = overlaySnapshot.energyMetrics
            val liveEnergy = LiveEnergyConsumptionInput(
                rollingWhPerKm = m.whPerKm,
                rollingWindowKm = m.windowDistanceKm,
                sessionDistanceKm = m.sessionDistanceKm,
                sessionConsumedWh = m.consumedWh,
                sessionRegenWh = m.regenWh
            )
            val prediction = navigationEnergy.evaluatePrediction(
                navigation = snapshot.navigation,
                batteryInput = batteryInput,
                liveEnergy = liveEnergy,
                monotonicUptime = monotonicUptimeSec
            )
            val primaryBounds = if (prediction != null) {
                drawNavigationEnergyPill(
                    canvas = canvas,
                    pill = NavigationEnergyOverlayState.compactPillText(prediction),
                    isLightTheme = isLightTheme
                )
            } else {
                null
            }

            // F02: Secondary target-arrival-SOC reverse solver pill (strictly decoupled from forward prediction)
            val targetEval = navigationEnergy.evaluateTargetSoc(
                navigation = snapshot.navigation,
                batteryInput = batteryInput,
                liveEnergy = liveEnergy,
                primaryPrediction = prediction,
                monotonicUptime = monotonicUptimeSec
            )
            if (targetEval != null) {
                val targetPill = com.zyfzsi.ninebotdash.core.custom.GlobalNavigationTargetSocOverlay
                    .compactPillText(targetEval)
                drawTargetSocPill(
                    canvas = canvas,
                    primaryBounds = primaryBounds,
                    pill = targetPill,
                    isLightTheme = isLightTheme
                )
            }
        }
    }

    companion object {
        private fun drawNavigationEnergyPill(
            canvas: DashCanvas,
            pill: NavigationEnergyOverlayState.CompactPillPresentation,
            isLightTheme: Boolean
        ): NavigationEnergyOverlayState.PillBounds {
            val screen = canvas.screen
            val keepout = screen.floatingKeepout
            val topRightKeepoutMaxY = if (keepout != null && keepout.maxX > screen.width * 0.55) {
                keepout.maxY
            } else {
                null
            }
            val bounds = NavigationEnergyOverlayState.pillBounds(
                screenWidth = screen.width,
                screenHeight = screen.height,
                topInset = screen.topInset,
                bottomInset = screen.bottomInset,
                floatingTopRightKeepoutMaxY = topRightKeepoutMaxY,
                textLength = pill.text.length
            )
            drawCompactPill(
                canvas = canvas,
                bounds = bounds,
                pill = pill,
                isLightTheme = isLightTheme,
                fontSize = 11.5
            )
            return bounds
        }

        private fun drawTargetSocPill(
            canvas: DashCanvas,
            primaryBounds: NavigationEnergyOverlayState.PillBounds?,
            pill: NavigationEnergyOverlayState.CompactPillPresentation,
            isLightTheme: Boolean
        ) {
            val screen = canvas.screen
            val bounds = if (primaryBounds != null) {
                NavigationEnergyOverlayState.targetSocPillBounds(
                    primaryBounds = primaryBounds,
                    screenWidth = screen.width,
                    screenHeight = screen.height,
                    bottomInset = screen.bottomInset,
                    textLength = pill.text.length
                )
            } else {
                val keepout = screen.floatingKeepout
                val topRightKeepoutMaxY = if (keepout != null && keepout.maxX > screen.width * 0.55) {
                    keepout.maxY
                } else {
                    null
                }
                NavigationEnergyOverlayState.pillBounds(
                    screenWidth = screen.width,
                    screenHeight = screen.height,
                    topInset = screen.topInset,
                    bottomInset = screen.bottomInset,
                    floatingTopRightKeepoutMaxY = topRightKeepoutMaxY,
                    textLength = pill.text.length
                )
            }
            drawCompactPill(
                canvas = canvas,
                bounds = bounds,
                pill = pill,
                isLightTheme = isLightTheme,
                fontSize = 10.5
            )
        }

        private fun drawCompactPill(
            canvas: DashCanvas,
            bounds: NavigationEnergyOverlayState.PillBounds,
            pill: NavigationEnergyOverlayState.CompactPillPresentation,
            isLightTheme: Boolean,
            fontSize: Double
        ) {
            val rect = DashRect(x = bounds.x, y = bounds.y, width = bounds.width, height = bounds.height)

            val accent: DashColor
            val fill: DashColor
            val stroke: DashColor
            val textColor: DashColor

            if (isLightTheme) {
                when (pill.tone) {
                    NavigationEnergyOverlayState.PillTone.SAFE -> {
                        accent = DashColor(r = 16.0, g = 185.0, b = 129.0, a = 1.0)
                        fill = DashColor(r = 236.0, g = 253.0, b = 245.0, a = 0.94)
                        stroke = DashColor(r = 16.0, g = 185.0, b = 129.0, a = 0.85)
                        textColor = DashColor(r = 6.0, g = 95.0, b = 70.0, a = 1.0)
                    }
                    NavigationEnergyOverlayState.PillTone.WARNING -> {
                        accent = DashColor(r = 217.0, g = 119.0, b = 6.0, a = 1.0)
                        fill = DashColor(r = 255.0, g = 251.0, b = 235.0, a = 0.94)
                        stroke = DashColor(r = 245.0, g = 158.0, b = 11.0, a = 0.88)
                        textColor = DashColor(r = 146.0, g = 64.0, b = 14.0, a = 1.0)
                    }
                    NavigationEnergyOverlayState.PillTone.DANGER -> {
                        accent = DashColor(r = 220.0, g = 38.0, b = 38.0, a = 1.0)
                        fill = DashColor(r = 254.0, g = 242.0, b = 242.0, a = 0.94)
                        stroke = DashColor(r = 239.0, g = 68.0, b = 68.0, a = 0.90)
                        textColor = DashColor(r = 153.0, g = 27.0, b = 27.0, a = 1.0)
                    }
                    NavigationEnergyOverlayState.PillTone.MUTED -> {
                        accent = DashColor(r = 100.0, g = 116.0, b = 139.0, a = 1.0)
                        fill = DashColor(r = 248.0, g = 250.0, b = 252.0, a = 0.92)
                        stroke = DashColor(r = 148.0, g = 163.0, b = 184.0, a = 0.80)
                        textColor = DashColor(r = 51.0, g = 65.0, b = 85.0, a = 1.0)
                    }
                }
            } else {
                when (pill.tone) {
                    NavigationEnergyOverlayState.PillTone.SAFE -> {
                        accent = DashColor(r = 52.0, g = 211.0, b = 153.0, a = 1.0)
                        fill = DashColor(r = 12.0, g = 42.0, b = 32.0, a = 0.88)
                        stroke = DashColor(r = 52.0, g = 211.0, b = 153.0, a = 0.80)
                        textColor = DashColor(r = 236.0, g = 253.0, b = 245.0, a = 0.96)
                    }
                    NavigationEnergyOverlayState.PillTone.WARNING -> {
                        accent = DashColor(r = 255.0, g = 179.0, b = 48.0, a = 1.0)
                        fill = DashColor(r = 52.0, g = 34.0, b = 10.0, a = 0.90)
                        stroke = DashColor(r = 255.0, g = 179.0, b = 48.0, a = 0.85)
                        textColor = DashColor(r = 255.0, g = 251.0, b = 235.0, a = 0.96)
                    }
                    NavigationEnergyOverlayState.PillTone.DANGER -> {
                        accent = DashColor(r = 255.0, g = 79.0, b = 79.0, a = 1.0)
                        fill = DashColor(r = 56.0, g = 14.0, b = 18.0, a = 0.90)
                        stroke = DashColor(r = 255.0, g = 79.0, b = 79.0, a = 0.88)
                        textColor = DashColor(r = 255.0, g = 255.0, b = 255.0, a = 0.96)
                    }
                    NavigationEnergyOverlayState.PillTone.MUTED -> {
                        accent = DashColor(r = 148.0, g = 163.0, b = 184.0, a = 1.0)
                        fill = DashColor(r = 24.0, g = 30.0, b = 40.0, a = 0.86)
                        stroke = DashColor(r = 148.0, g = 163.0, b = 184.0, a = 0.65)
                        textColor = DashColor(r = 226.0, g = 232.0, b = 240.0, a = 0.92)
                    }
                }
            }

            canvas.save()
            canvas.drawPill(rect = rect, fill = fill, stroke = stroke, radius = rect.height * 0.5)
            canvas.fillCircle(
                cx = rect.minX + 12.0,
                cy = rect.midY,
                radius = 3.5,
                color = accent
            )
            canvas.drawText(
                text = pill.text,
                x = rect.minX + 21.0,
                y = rect.midY,
                size = fontSize,
                weight = DashFontWeight.BOLD,
                color = textColor,
                align = DashTextAlign.LEFT,
                monoDigits = true
            )
            canvas.restore()
        }
    }
}
