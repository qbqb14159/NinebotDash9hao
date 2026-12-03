package com.ninebotfighterhud.app.core.telemetry

import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.roundToInt

/** 仪表显示层临界阻尼动画器（与 iOS v1.1.0 100% 对齐） */
class DisplayTelemetryAnimator {
    data class Output(
        val speedKmh: Double,
        val longitudinalG: Double,
        val powerWatts: Int?
    )

    var speedSpringOmega: Double = 26.0
    var maxSpeedSlewUpKmhPerSec: Double = 75.0
    var maxSpeedSlewDownKmhPerSec: Double = 95.0
    var powerAttackTau: Double = 0.035
    var powerReleaseTau: Double = 0.160

    private var initialized = false
    private var displayedSpeedKmh: Double = 0.0
    private var speedVelocityKmhPerSec: Double = 0.0
    private var displayedG: Double = 0.0
    private var displayedPowerWatts: Double? = null

    fun reset() {
        initialized = false
        displayedSpeedKmh = 0.0
        speedVelocityKmhPerSec = 0.0
        displayedG = 0.0
        displayedPowerWatts = null
    }

    fun step(
        targetSpeedKmh: Double,
        targetLongitudinalG: Double,
        targetPowerWatts: Int?,
        dtRaw: Double,
        speedSpringOmegaOverride: Double? = null
    ): Output {
        val safeRawDt = if (dtRaw.isFinite()) dtRaw else (1.0 / 30.0)
        val dt = safeRawDt.coerceIn(0.004, 0.15)
        val targetSpeed = if (targetSpeedKmh.isFinite()) max(0.0, targetSpeedKmh) else max(0.0, displayedSpeedKmh)
        val safeTargetG = if (targetLongitudinalG.isFinite()) targetLongitudinalG.coerceIn(-4.0, 4.0) else displayedG

        if (!initialized) {
            initialized = true
            displayedSpeedKmh = targetSpeed
            speedVelocityKmhPerSec = 0.0
            displayedG = safeTargetG
            displayedPowerWatts = targetPowerWatts?.toDouble()
            return Output(displayedSpeedKmh, displayedG, targetPowerWatts)
        }

        if (!displayedSpeedKmh.isFinite()) displayedSpeedKmh = targetSpeed
        if (!speedVelocityKmhPerSec.isFinite()) speedVelocityKmhPerSec = 0.0
        if (!displayedG.isFinite()) displayedG = safeTargetG

        val error = targetSpeed - displayedSpeedKmh
        val rawW = speedSpringOmegaOverride ?: speedSpringOmega
        val w = if (rawW.isFinite() && rawW > 0.1) rawW else speedSpringOmega
        val expFactor = exp(-w * dt)
        val c1 = -error
        val c2 = speedVelocityKmhPerSec - w * error
        val newError = -(c1 + c2 * dt) * expFactor
        var proposedSpeed = targetSpeed - newError
        var proposedVel = (c2 - w * (c1 + c2 * dt)) * expFactor

        val delta = proposedSpeed - displayedSpeedKmh
        val maxUp = maxSpeedSlewUpKmhPerSec * dt
        val maxDown = maxSpeedSlewDownKmhPerSec * dt
        if (delta > maxUp) {
            proposedSpeed = displayedSpeedKmh + maxUp
            proposedVel = maxSpeedSlewUpKmhPerSec
        } else if (delta < -maxDown) {
            proposedSpeed = displayedSpeedKmh - maxDown
            proposedVel = -maxSpeedSlewDownKmhPerSec
        }

        displayedSpeedKmh = if (proposedSpeed.isFinite()) max(0.0, proposedSpeed) else targetSpeed
        speedVelocityKmhPerSec = if (proposedVel.isFinite()) proposedVel else 0.0

        if (targetSpeed < 0.6 && displayedSpeedKmh < 0.9) {
            displayedSpeedKmh = 0.0
            speedVelocityKmhPerSec = 0.0
        }

        val gAlpha = 1.0 - exp(-dt / 0.07)
        val nextG = displayedG + (safeTargetG - displayedG) * gAlpha
        displayedG = if (nextG.isFinite()) nextG else safeTargetG

        val smoothedPowerInt: Int? = if (targetPowerWatts != null) {
            val targetPower = targetPowerWatts.toDouble()
            val current = displayedPowerWatts
            if (current != null && current.isFinite()) {
                val tau = if (abs(targetPower) > abs(current)) powerAttackTau else powerReleaseTau
                val pAlpha = 1.0 - exp(-dt / tau)
                val next = current + (targetPower - current) * pAlpha
                displayedPowerWatts = if (next.isFinite()) next else targetPower
                val resolved = displayedPowerWatts ?: targetPower
                if (resolved.isFinite()) resolved.roundToInt() else targetPowerWatts
            } else {
                displayedPowerWatts = targetPower
                targetPowerWatts
            }
        } else {
            displayedPowerWatts = null
            null
        }

        return Output(displayedSpeedKmh, displayedG, smoothedPowerInt)
    }
}
