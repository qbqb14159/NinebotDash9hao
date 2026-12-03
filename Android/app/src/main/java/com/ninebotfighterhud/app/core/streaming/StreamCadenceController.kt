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

    var activeFPS: Int = max(5, activeFPS)
    var idleFPS: Int = max(1, idleFPS)

    private var stationarySince: Double? = null
    private var lastFrameSentAt: Double = Double.NEGATIVE_INFINITY
    private var lastNavSignature: String = ""
    private var lastThemeSignature: String = ""

    var isIdleDraining: Boolean = false
        private set

    fun reset() {
        stationarySince = null
        lastFrameSentAt = Double.NEGATIVE_INFINITY
        lastNavSignature = ""
        lastThemeSignature = ""
        isIdleDraining = false
    }

    fun shouldEmitFrame(now: Double, state: HUDRenderState): Boolean =
        evaluateFrame(now, state, forceImmediate = false).shouldEmit

    fun evaluateFrame(
        now: Double,
        state: HUDRenderState,
        forceImmediate: Boolean = false
    ): FrameDecision {
        val navSig = "${state.navState.isNavigating}-${state.navState.maneuver.rawValue}-${state.navState.formattedTurnDistance}-${state.navDisplayMode.rawValue}-${state.shouldShowNavWindow}"
        val navChanged = lastNavSignature.isNotEmpty() && navSig != lastNavSignature
        lastNavSignature = navSig

        val themeSig = "${state.themeStyle.rawValue}-${state.safeAreaMode.rawValue}"
        val themeChanged = lastThemeSignature.isNotEmpty() && themeSig != lastThemeSignature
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
