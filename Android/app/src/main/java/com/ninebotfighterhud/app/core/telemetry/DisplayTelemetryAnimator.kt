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
        val dt = dtRaw.coerceIn(0.004, 0.15)
        val targetSpeed = max(0.0, targetSpeedKmh)

        if (!initialized) {
            initialized = true
            displayedSpeedKmh = targetSpeed
            speedVelocityKmhPerSec = 0.0
            displayedG = targetLongitudinalG
            displayedPowerWatts = targetPowerWatts?.toDouble()
            return Output(displayedSpeedKmh, displayedG, targetPowerWatts)
        }

        val error = targetSpeed - displayedSpeedKmh
        val w = speedSpringOmegaOverride ?: speedSpringOmega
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

        displayedSpeedKmh = max(0.0, proposedSpeed)
        speedVelocityKmhPerSec = proposedVel

        if (targetSpeed < 0.6 && displayedSpeedKmh < 0.9) {
            displayedSpeedKmh = 0.0
            speedVelocityKmhPerSec = 0.0
        }

        val gAlpha = 1.0 - exp(-dt / 0.07)
        displayedG += (targetLongitudinalG - displayedG) * gAlpha

        val smoothedPowerInt: Int? = if (targetPowerWatts != null) {
            val targetPower = targetPowerWatts.toDouble()
            val current = displayedPowerWatts
            if (current != null) {
                val tau = if (abs(targetPower) > abs(current)) powerAttackTau else powerReleaseTau
                val pAlpha = 1.0 - exp(-dt / tau)
                val next = current + (targetPower - current) * pAlpha
                displayedPowerWatts = next
                next.roundToInt()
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
