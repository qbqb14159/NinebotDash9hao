package com.ninebotfighterhud.app.core.streaming

import com.ninebotfighterhud.app.core.models.HUDRenderState
import kotlin.math.abs
import kotlin.math.max

class StreamCadenceController(
    activeFPS: Int = 20,
    idleFPS: Int = 2,
    var idleDrainEnabled: Boolean = true
) {
    data class FrameDecision(
        val shouldEmit: Boolean,
        val shouldForceKeyframe: Boolean
    )

    private data class NavSignature(
        val isNavigating: Boolean,
        val maneuverOrdinal: Int,
        val turnDistanceBucket: Int,
        val displayModeOrdinal: Int,
        val showNavWindow: Boolean
    )

    private data class ThemeSignature(
        val themeOrdinal: Int,
        val safeAreaOrdinal: Int,
        val showPowerWaveformCard: Boolean
    )

    var activeFPS: Int = max(5, activeFPS)
    var idleFPS: Int = max(1, idleFPS)

    private var stationarySince: Double? = null
    private var lastFrameSentAt: Double = Double.NEGATIVE_INFINITY
    private var lastNavSignature: NavSignature? = null
    private var lastThemeSignature: ThemeSignature? = null

    var isIdleDraining: Boolean = false
        private set

    fun reset() {
        stationarySince = null
        lastFrameSentAt = Double.NEGATIVE_INFINITY
        lastNavSignature = null
        lastThemeSignature = null
        isIdleDraining = false
    }

    fun shouldEmitFrame(now: Double, state: HUDRenderState): Boolean =
        evaluateFrame(now, state, forceImmediate = false).shouldEmit

    fun evaluateFrame(
        now: Double,
        state: HUDRenderState,
        forceImmediate: Boolean = false
    ): FrameDecision {
        val dist = if (state.navState.distanceToTurnMeters.isFinite()) state.navState.distanceToTurnMeters else 0.0
        val bucket = when {
            dist < 10.0 -> 0
            dist < 1000.0 -> (dist / 5.0).toInt()
            else -> (dist / 100.0).toInt() + 1000
        }
        val navSig = NavSignature(
            isNavigating = state.navState.isNavigating,
            maneuverOrdinal = state.navState.maneuver.ordinal,
            turnDistanceBucket = bucket,
            displayModeOrdinal = state.navDisplayMode.ordinal,
            showNavWindow = state.shouldShowNavWindow
        )
        val navChanged = lastNavSignature != null && lastNavSignature != navSig
        lastNavSignature = navSig

        val themeSig = ThemeSignature(
            themeOrdinal = state.themeStyle.ordinal,
            safeAreaOrdinal = state.safeAreaMode.ordinal,
            showPowerWaveformCard = state.showPowerWaveformCard
        )
        val themeChanged = lastThemeSignature != null && lastThemeSignature != themeSig
        lastThemeSignature = themeSig

        val wasIdleDraining = isIdleDraining
        val isActiveMotion = state.speedKmh >= 0.8 ||
            abs(state.powerWatts ?: 0) >= 60 ||
            abs(state.longitudinalG) >= 0.06 ||
            state.isRedline ||
            state.sweepProgress < 1.0 ||
            navChanged ||
            themeChanged

        if (!idleDrainEnabled || isActiveMotion) {
            stationarySince = null
            isIdleDraining = false
        } else {
            val since = stationarySince
            if (since == null) {
                stationarySince = now
            } else if ((now - since) >= 2.0) {
                isIdleDraining = true
            }
        }

        val wokeFromIdle = wasIdleDraining && !isIdleDraining
        val targetFPS = if (isIdleDraining) idleFPS else activeFPS
        val interval = 1.0 / max(1, targetFPS).toDouble()
        if (forceImmediate || themeChanged || navChanged || wokeFromIdle || (now - lastFrameSentAt) >= interval - 0.0015) {
            lastFrameSentAt = now
            return FrameDecision(shouldEmit = true, shouldForceKeyframe = themeChanged)
        }
        return FrameDecision(shouldEmit = false, shouldForceKeyframe = false)
    }
}
