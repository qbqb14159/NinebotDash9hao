package com.ninebotfighterhud.app.core.telemetry

import com.ninebotfighterhud.app.core.models.BumpFilterLevel
import com.ninebotfighterhud.app.core.models.GeoCoordinate
import com.ninebotfighterhud.app.core.navigation.CoordinateTransform
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

data class GPSSample(
    val coordinateWGS84: GeoCoordinate,
    val speedMetersPerSecond: Double,
    val speedAccuracy: Double = -1.0,
    val courseDegrees: Double,
    val courseAccuracyDegrees: Double = -1.0,
    val horizontalAccuracy: Double,
    val fixAgeSeconds: Double = 0.0,
    val timestamp: Double
)

data class IMUSample(
    val eastG: Double,
    val northG: Double,
    val upG: Double = 0.0,
    val deviceForwardG: Double = 0.0,
    val rotationRateMag: Double = 0.0,
    val timestamp: Double
)

data class FusionDiagnostics(
    var preFusionKmh: Double = 0.0,
    var targetKmh: Double = 0.0,
    var imuDeltaKmhOverTau: Double = 0.0,
    var effectiveLagSec: Double = 1.4,
    var bumpIntensity: Double = 0.0,
    var isStationaryLocked: Boolean = true,
    var imuSampleCount: Long = 0L
)

data class TelemetrySnapshot(
    val speedKmh: Double = 0.0,
    val displaySpeedKmh: Double = 0.0,
    val longitudinalG: Double = 0.0,
    val headingDegrees: Double = 0.0,
    val gpsLocked: Boolean = false,
    val isStationaryZUPT: Boolean = true,
    val bumpIntensity: Double = 0.0,
    val tripDistanceKm: Double = 0.0,
    val maxSpeedKmh: Double = 0.0,
    val avgSpeedKmh: Double = 0.0,
    val rideDurationSeconds: Double = 0.0,
    val lastCoordinateWGS84: GeoCoordinate? = null
)

/**
 * 2D 水平矢量 + Smith Predictor + 垂直轴颠簸感知自适应速度融合引擎（1:1 复刻 iOS `TelemetryFusionEngine`）
 */
class TelemetryFusionEngine {
    var snapshot: TelemetrySnapshot = TelemetrySnapshot()
        private set
    val diagnostics: FusionDiagnostics = FusionDiagnostics()

    var gpsInternalLagSeconds: Double = 1.4
    var bumpFilterLevel: BumpFilterLevel = BumpFilterLevel.STANDARD

    val currentAccelBiasG: Double
        get() = hypot(biasX, biasY) / G_TO_MPS2

    private var vx: Double = 0.0
    private var vy: Double = 0.0
    private var directionLocked: Boolean = false
    private var velocityDirectionUnknown: Boolean = false
    private var pendingCorrectionMps: Double = 0.0

    private var filtAx: Double = 0.0
    private var filtAy: Double = 0.0
    private var biasX: Double = 0.0
    private var biasY: Double = 0.0
    private var lastFwdMps2: Double = 0.0
    private var smoothedForwardG: Double = 0.0

    private val upGWindow = ArrayDeque<Double>(24)
    private var bumpIntensity: Double = 0.0

    private var lowMotionSince: Double? = null
    private var calmCruiseSince: Double? = null
    private var launchUnconfirmedSince: Double? = null

    private var recentDeltaVx: Double = 0.0
    private var recentDeltaVy: Double = 0.0
    private var worldNorthOffsetRad: Double? = null
    private var lastGPSCourseDeg: Double? = null
    private var lastGPSCourseUptime: Double = 0.0
    private var recentTurnRad: Double = 0.0

    private data class AccelPoint(val t: Double, val a: Double)
    private val fwdAccelTrace = ArrayList<AccelPoint>(260)

    private var headingSin: Double = 0.0
    private var headingCos: Double = 1.0
    private var hasHeadingInit: Boolean = false

    private var lastIMUTimestamp: Double? = null
    private var lastGPSTimestamp: Double? = null
    private var lastGPSSpeedMps: Double = 0.0
    private var prevGPSSpeedMps: Double = 0.0
    private var hasValidGPS: Boolean = false
    private var lastValidGPSCoord: GeoCoordinate? = null
    private var pendingJumpAnchorCoord: GeoCoordinate? = null
    private var pendingJumpConfirmCount: Int = 0
    private var activeMovingSeconds: Double = 0.0
    private var lastTickTimestamp: Double? = null

    fun resetTrip() {
        snapshot = snapshot.copy(
            tripDistanceKm = 0.0,
            maxSpeedKmh = 0.0,
            avgSpeedKmh = 0.0,
            rideDurationSeconds = 0.0
        )
        activeMovingSeconds = 0.0
        lastValidGPSCoord = snapshot.lastCoordinateWGS84
        pendingJumpAnchorCoord = null
        pendingJumpConfirmCount = 0
    }

    fun resetAll() {
        snapshot = TelemetrySnapshot()
        diagnostics.preFusionKmh = 0.0
        diagnostics.targetKmh = 0.0
        diagnostics.imuDeltaKmhOverTau = 0.0
        diagnostics.effectiveLagSec = gpsInternalLagSeconds
        diagnostics.bumpIntensity = 0.0
        diagnostics.isStationaryLocked = true
        diagnostics.imuSampleCount = 0L
        vx = 0.0; vy = 0.0
        directionLocked = false
        velocityDirectionUnknown = false
        pendingCorrectionMps = 0.0
        filtAx = 0.0; filtAy = 0.0
        biasX = 0.0; biasY = 0.0
        lastFwdMps2 = 0.0
        smoothedForwardG = 0.0
        upGWindow.clear()
        bumpIntensity = 0.0
        lowMotionSince = null
        calmCruiseSince = null
        launchUnconfirmedSince = null
        recentDeltaVx = 0.0; recentDeltaVy = 0.0
        worldNorthOffsetRad = null
        lastGPSCourseDeg = null
        lastGPSCourseUptime = 0.0
        recentTurnRad = 0.0
        fwdAccelTrace.clear()
        headingSin = 0.0; headingCos = 1.0
        hasHeadingInit = false
        lastIMUTimestamp = null
        lastGPSTimestamp = null
        lastGPSSpeedMps = 0.0
        prevGPSSpeedMps = 0.0
        hasValidGPS = false
        lastValidGPSCoord = null
        activeMovingSeconds = 0.0
        lastTickTimestamp = null
    }

    fun ingestIMU(sample: IMUSample): TelemetrySnapshot {
        diagnostics.imuSampleCount += 1L
        val lastT = lastIMUTimestamp
        val dt = if (lastT != null && sample.timestamp > lastT) min(0.12, sample.timestamp - lastT) else 0.02
        lastIMUTimestamp = sample.timestamp
        val uptime = sample.timestamp

        val hasHorizontalWorld = abs(sample.eastG) > 1e-6 || abs(sample.northG) > 1e-6
        val rawAxMps2: Double
        val rawAyMps2: Double
        if (hasHorizontalWorld) {
            rawAxMps2 = sample.eastG * G_TO_MPS2
            rawAyMps2 = sample.northG * G_TO_MPS2
        } else {
            val rad = snapshot.headingDegrees * PI / 180.0
            val fwd = sample.deviceForwardG * G_TO_MPS2
            rawAxMps2 = fwd * sin(rad)
            rawAyMps2 = fwd * cos(rad)
        }

        upGWindow.addLast(sample.upG)
        if (upGWindow.size > 20) upGWindow.removeFirst()
        val upMean = upGWindow.sum() / max(1, upGWindow.size)
        val upVar = upGWindow.sumOf { (it - upMean) * (it - upMean) } / max(1, upGWindow.size)
        val upRMS = sqrt(upVar)
        val rawBumpFromVertical = ((upRMS - 0.080) / 0.22).coerceIn(0.0, 1.0)
        val rawBumpFromGyro = ((sample.rotationRateMag - 1.05) / 2.2).coerceIn(0.0, 1.0)
        val instantBump = max(rawBumpFromVertical, rawBumpFromGyro)
        val bumpTau = if (instantBump > bumpIntensity) 0.05 else 0.45
        bumpIntensity += (instantBump - bumpIntensity) * (dt / (bumpTau + dt))
        diagnostics.bumpIntensity = bumpIntensity

        val strong = bumpFilterLevel == BumpFilterLevel.STRONG
        val baseTau = if (strong) 0.085 else 0.065
        val bumpExtraTau = (if (strong) 0.16 else 0.11) * bumpIntensity
        val lpTau = baseTau + bumpExtraTau
        val lpAlpha = dt / (lpTau + dt)
        filtAx += (rawAxMps2 - filtAx) * lpAlpha
        filtAy += (rawAyMps2 - filtAy) * lpAlpha

        val corrAx = filtAx - biasX
        val corrAy = filtAy - biasY
        val corrMag = hypot(corrAx, corrAy)

        val isStillSample = corrMag < 0.32 && sample.rotationRateMag < 0.22 && upRMS < 0.08
        if (isStillSample) {
            if (lowMotionSince == null) lowMotionSince = uptime
        } else {
            lowMotionSince = null
        }

        if (corrMag < 0.42 && sample.rotationRateMag < 0.65 && bumpIntensity < 0.35) {
            if (calmCruiseSince == null) calmCruiseSince = uptime
        } else {
            calmCruiseSince = null
        }

        val stillDuration = lowMotionSince?.let { uptime - it } ?: 0.0
        val calmDuration = calmCruiseSince?.let { uptime - it } ?: 0.0
        val curSpeed = hypot(vx, vy)

        if (stillDuration > 0.60 && curSpeed < 0.6 && (!hasValidGPS || lastGPSSpeedMps < 1.2)) {
            val biasRate = min(0.06, dt * 0.6)
            biasX = (biasX + (filtAx - biasX) * biasRate).coerceIn(-1.2, 1.2)
            biasY = (biasY + (filtAy - biasY) * biasRate).coerceIn(-1.2, 1.2)
        }

        val gyroGate = if (curSpeed < 1.8) {
            when {
                sample.rotationRateMag > 2.2 -> 0.0
                sample.rotationRateMag > 1.2 -> (2.2 - sample.rotationRateMag) / 1.0
                else -> 1.0
            }
        } else {
            val softStart = if (strong) 2.2 else 2.8
            val hardStop = if (strong) 4.0 else 4.8
            when {
                sample.rotationRateMag > hardStop -> 0.0
                sample.rotationRateMag > softStart -> (hardStop - sample.rotationRateMag) / (hardStop - softStart)
                else -> 1.0
            }
        }

        val baseDeadband = if (curSpeed < 0.8) (if (strong) 0.34 else 0.28) else (if (strong) 0.22 else 0.18)
        val dynamicDeadband = baseDeadband + (if (strong) 0.62 else 0.45) * bumpIntensity
        val rawBumpAttenuation = 1.0 - (if (strong) 0.72 else 0.56) * bumpIntensity
        val bumpAttenuation = if (corrMag > 1.2) max(rawBumpAttenuation, if (strong) 0.48 else 0.60) else rawBumpAttenuation

        var cleanAx = 0.0
        var cleanAy = 0.0
        if (corrMag > dynamicDeadband && gyroGate > 0.0) {
            val scale = ((corrMag - dynamicDeadband) / corrMag) * gyroGate * bumpAttenuation
            cleanAx = (corrAx * scale).coerceIn(-10.5, 10.5)
            cleanAy = (corrAy * scale).coerceIn(-10.5, 10.5)
        }

        if (calmDuration > 0.80 && curSpeed > 1.5) {
            val calmFade = max(0.0, 1.0 - (calmDuration - 0.80) / 0.60)
            cleanAx *= calmFade
            cleanAy *= calmFade
        }

        val waitingMidRideDirection = velocityDirectionUnknown && !directionLocked && curSpeed > 0.35
        val signedFwd = when {
            curSpeed > 0.35 && directionLocked -> (cleanAx * vx + cleanAy * vy) / curSpeed
            !waitingMidRideDirection && hypot(cleanAx, cleanAy) > 0.05 -> hypot(cleanAx, cleanAy)
            else -> 0.0
        }
        lastFwdMps2 = signedFwd
        smoothedForwardG = smoothedForwardG * 0.65 + (signedFwd / G_TO_MPS2) * 0.35
        recordForwardAccel(uptime, signedFwd)

        val decay = max(0.0, 1.0 - dt * 0.8)
        recentDeltaVx = recentDeltaVx * decay + cleanAx * dt
        recentDeltaVy = recentDeltaVy * decay + cleanAy * dt

        val turnDecay = max(0.0, 1.0 - dt * 0.14)
        val activeGyro = max(0.0, sample.rotationRateMag - 0.18)
        recentTurnRad = min(6.28, recentTurnRad * turnDecay + activeGyro * dt)

        val prevVx = vx
        val prevVy = vy
        var nextVx = if (waitingMidRideDirection) prevVx else prevVx + cleanAx * dt
        var nextVy = if (waitingMidRideDirection) prevVy else prevVy + cleanAy * dt

        if (curSpeed > 0.25 && (prevVx * nextVx + prevVy * nextVy) < 0.0) {
            nextVx = 0.0
            nextVy = 0.0
            pendingCorrectionMps = 0.0
        }

        var nextSpeed = hypot(nextVx, nextVy)
        if (!directionLocked && nextSpeed >= 0.42) {
            directionLocked = true
            launchUnconfirmedSince = uptime
        }

        val unconfirmedAt = launchUnconfirmedSince
        if (unconfirmedAt != null) {
            if (hasValidGPS && lastGPSSpeedMps > 0.8) {
                launchUnconfirmedSince = null
            } else if (uptime - unconfirmedAt > 1.8 && hasValidGPS && lastGPSSpeedMps < 0.25 && sample.rotationRateMag < 0.25) {
                val biasRate = min(0.18, dt * 3.5)
                biasX = (biasX + (filtAx - biasX) * biasRate).coerceIn(-1.2, 1.2)
                biasY = (biasY + (filtAy - biasY) * biasRate).coerceIn(-1.2, 1.2)
                nextVx *= 0.72
                nextVy *= 0.72
                nextSpeed = hypot(nextVx, nextVy)
                if (nextSpeed < 0.25) {
                    nextVx = 0.0; nextVy = 0.0; nextSpeed = 0.0
                    launchUnconfirmedSince = null
                    directionLocked = false
                }
            } else if (uptime - unconfirmedAt > 3.0 && stillDuration > 0.35) {
                nextVx *= 0.82
                nextVy *= 0.82
                nextSpeed = hypot(nextVx, nextVy)
                if (nextSpeed < 0.25) {
                    nextVx = 0.0; nextVy = 0.0; nextSpeed = 0.0
                    launchUnconfirmedSince = null
                }
            }
        }

        val gpsDeceleratingOrSlow = !hasValidGPS || lastGPSSpeedMps < 1.2 ||
            (lastGPSSpeedMps < 4.5 && lastGPSSpeedMps <= prevGPSSpeedMps + 0.15)
        val zuptActive = (stillDuration > 0.42 && nextSpeed < 1.6 && (!hasValidGPS || lastGPSSpeedMps < 0.85)) ||
            (stillDuration > 0.78 && gpsDeceleratingOrSlow && nextSpeed < 3.5 && (!hasValidGPS || lastGPSSpeedMps < 1.0))

        diagnostics.isStationaryLocked = zuptActive

        if (zuptActive) {
            pendingCorrectionMps = 0.0
            val bleed = max(0.0, 1.0 - dt * 8.0)
            nextVx *= bleed
            nextVy *= bleed
            nextSpeed = hypot(nextVx, nextVy)
            if (nextSpeed < 0.22) {
                nextVx = 0.0; nextVy = 0.0
                directionLocked = false
                velocityDirectionUnknown = false
            }
        }

        val lastGPS = lastGPSTimestamp
        if (lastGPS != null && (uptime - lastGPS) > 4.0 && stillDuration > 0.8) {
            nextVx *= 0.90
            nextVy *= 0.90
        }

        vx = nextVx
        vy = nextVy

        if (!zuptActive) {
            applyPendingCorrection(dt)
        }

        updateDerivedStats(uptime, zuptActive)
        return snapshot
    }

    fun ingestGPS(sample: GPSSample): TelemetrySnapshot {
        if (sample.horizontalAccuracy < 0.0 || sample.horizontalAccuracy > 65.0) {
            snapshot = snapshot.copy(gpsLocked = false)
            return snapshot
        }

        val uptime = sample.timestamp
        val clampedGPS = max(0.0, sample.speedMetersPerSecond)
        val curSpeed = hypot(vx, vy)
        diagnostics.preFusionKmh = curSpeed * 3.6

        val validCourseDeg: Double? = if (sample.courseDegrees in 0.0..360.0 &&
            (sample.courseAccuracyDegrees < 0.0 || sample.courseAccuracyDegrees <= 25.0)
        ) sample.courseDegrees else null

        val prevCourse = lastGPSCourseDeg
        val courseStepDeg = if (validCourseDeg != null && prevCourse != null && (uptime - lastGPSCourseUptime) <= 3.0) {
            var d = abs(validCourseDeg - prevCourse) % 360.0
            if (d > 180.0) d = 360.0 - d
            d
        } else 999.0

        val hasRecentIMU = lastIMUTimestamp?.let { abs(uptime - it) < 0.35 } ?: false

        if (!hasValidGPS) {
            val initSpeed = if (clampedGPS < 0.28) 0.0 else clampedGPS
            if (curSpeed < 0.35 && initSpeed > 0.0) {
                setVelocityMagnitude(initSpeed)
                velocityDirectionUnknown = true
            }
            diagnostics.targetKmh = initSpeed * 3.6
            diagnostics.imuDeltaKmhOverTau = 0.0
            diagnostics.effectiveLagSec = effectiveLag(sample.fixAgeSeconds)
            prevGPSSpeedMps = clampedGPS
            lastGPSSpeedMps = clampedGPS
            lastGPSTimestamp = uptime
            recordGPSCourse(validCourseDeg, uptime)
            hasValidGPS = true
            updateHeadingAndTrip(sample, clampedGPS, 1.0)
            updateDerivedStats(uptime, snapshot.isStationaryZUPT)
            return snapshot
        }

        val dtGPS = lastGPSTimestamp?.let { max(0.1, uptime - it) } ?: 1.0
        val gpsDelta = clampedGPS - lastGPSSpeedMps
        val deltaMag = hypot(recentDeltaVx, recentDeltaVy)
        var headingRealigned = false

        if (!directionLocked && clampedGPS >= 1.2 && deltaMag >= 0.40 && abs(gpsDelta) >= 0.40) {
            val sign = if (gpsDelta >= 0.0) 1.0 else -1.0
            val ux = sign * recentDeltaVx / deltaMag
            val uy = sign * recentDeltaVy / deltaMag
            val mag = max(curSpeed, clampedGPS)
            vx = ux * mag
            vy = uy * mag
            directionLocked = true
            velocityDirectionUnknown = false
            if (validCourseDeg != null) {
                updateWorldNorthOffset(atan2(uy, ux), validCourseDeg * PI / 180.0)
            }
        }

        if (validCourseDeg != null && clampedGPS >= 3.0 && courseStepDeg < 18.0 &&
            deltaMag >= 0.75 && abs(gpsDelta) >= 0.70
        ) {
            val sign = if (gpsDelta >= 0.0) 1.0 else -1.0
            val travelAngle = atan2(sign * recentDeltaVy, sign * recentDeltaVx)
            updateWorldNorthOffset(travelAngle, validCourseDeg * PI / 180.0)
        }

        val northOffset = worldNorthOffsetRad
        if (northOffset != null && validCourseDeg != null && clampedGPS >= 2.5) {
            val targetTheta = wrapAngle(northOffset - validCourseDeg * PI / 180.0)
            val speedNow = hypot(vx, vy)
            if (speedNow > 0.25) {
                val curTheta = atan2(vy, vx)
                val angleErr = abs(wrapAngle(targetTheta - curTheta))
                if (angleErr > 0.61) {
                    rotateVelocity(targetTheta, if (angleErr > 0.85) 1.0 else 0.75)
                    directionLocked = true
                    headingRealigned = true
                } else if (angleErr > 0.14) {
                    rotateVelocity(targetTheta, 0.35)
                    directionLocked = true
                }
            }
        }

        if (!headingRealigned && directionLocked && clampedGPS >= 2.0 && deltaMag >= 0.75 && abs(gpsDelta) >= 1.0) {
            val speedNow = hypot(vx, vy)
            if (speedNow > 0.35) {
                val sign = if (gpsDelta >= 0.0) 1.0 else -1.0
                val ex = sign * recentDeltaVx / deltaMag
                val ey = sign * recentDeltaVy / deltaMag
                val cosAlign = (vx * ex + vy * ey) / speedNow
                val isPerp = abs(cosAlign) < 0.45
                val isUTurn = cosAlign <= -0.45 && recentTurnRad >= 1.4 && gpsDelta >= 1.0 &&
                    clampedGPS > speedNow + 1.0 && (lastGPSSpeedMps >= prevGPSSpeedMps - 0.1 || gpsDelta >= 1.8)
                if (isPerp || isUTurn) {
                    vx = ex * speedNow
                    vy = ey * speedNow
                    headingRealigned = true
                }
            }
        }

        if (headingRealigned) {
            fwdAccelTrace.clear()
            recentTurnRad = 0.0
            if (lastFwdMps2 < 0.0 && gpsDelta > 0.0) lastFwdMps2 = 0.0
        }

        val tau = effectiveLag(sample.fixAgeSeconds)
        val stillDuration = lowMotionSince?.let { uptime - it } ?: 0.0

        if (hasRecentIMU && stillDuration > 0.65 && curSpeed < 0.35 && clampedGPS < 6.0 && clampedGPS <= lastGPSSpeedMps + 0.35) {
            pendingCorrectionMps = 0.0
            diagnostics.targetKmh = 0.0
            diagnostics.imuDeltaKmhOverTau = 0.0
            diagnostics.effectiveLagSec = tau
            prevGPSSpeedMps = lastGPSSpeedMps
            lastGPSSpeedMps = clampedGPS
            lastGPSTimestamp = uptime
            recordGPSCourse(validCourseDeg, uptime)
            updateHeadingAndTrip(sample, clampedGPS, dtGPS)
            updateDerivedStats(uptime, snapshot.isStationaryZUPT)
            return snapshot
        }

        if (hasRecentIMU) {
            val calmDuration = calmCruiseSince?.let { uptime - it } ?: 0.0
            val rawDeltaV = integrateForwardAccel(uptime - tau, uptime)
            val maxAccelDelta = min(7.5, 4.6 * tau)
            val maxBrakeDelta = min(9.5, 6.2 * tau)
            var clampedDeltaV = if (calmDuration > 1.6) 0.0 else rawDeltaV.coerceIn(-maxBrakeDelta, maxAccelDelta)
            if (bumpIntensity > 0.35) {
                clampedDeltaV *= max(0.25, 1.0 - bumpIntensity * 0.65)
            }
            if (gpsDelta >= 1.0 && clampedDeltaV < 0.0 && lastFwdMps2 > -1.5) {
                clampedDeltaV = 0.0
            }
            val targetSpeed = if (clampedGPS < 0.30 && stillDuration > 0.40 && abs(lastFwdMps2) < 0.45) {
                0.0
            } else {
                max(0.0, clampedGPS + clampedDeltaV)
            }
            val alignedSpeed = hypot(vx, vy)
            var gain = when {
                abs(targetSpeed - alignedSpeed) >= 2.2 -> 0.88
                calmDuration > 1.5 || bumpIntensity > 0.45 -> 0.86
                abs(lastFwdMps2) > 0.65 -> 0.68
                else -> 0.76
            }
            if (sample.speedAccuracy > 2.5) gain *= 0.78

            pendingCorrectionMps = (targetSpeed - alignedSpeed) * gain
            diagnostics.targetKmh = targetSpeed * 3.6
            diagnostics.imuDeltaKmhOverTau = clampedDeltaV * 3.6
            diagnostics.effectiveLagSec = tau
        } else {
            if (dtGPS in 0.2..3.0) {
                val gpsAccelG = ((clampedGPS - lastGPSSpeedMps) / (dtGPS * G_TO_MPS2)).coerceIn(-1.5, 1.5)
                smoothedForwardG = smoothedForwardG * 0.5 + gpsAccelG * 0.5
            }
            setVelocityMagnitude(if (clampedGPS < 0.28) 0.0 else clampedGPS)
            pendingCorrectionMps = 0.0
            diagnostics.targetKmh = clampedGPS * 3.6
            diagnostics.imuDeltaKmhOverTau = 0.0
            diagnostics.effectiveLagSec = sample.fixAgeSeconds
        }

        prevGPSSpeedMps = lastGPSSpeedMps
        lastGPSSpeedMps = clampedGPS
        lastGPSTimestamp = uptime
        recordGPSCourse(validCourseDeg, uptime)
        updateHeadingAndTrip(sample, clampedGPS, dtGPS)
        updateDerivedStats(uptime, snapshot.isStationaryZUPT)
        return snapshot
    }

    private fun applyPendingCorrection(dt: Double) {
        var cur = hypot(vx, vy)
        if (abs(pendingCorrectionMps) <= 0.005) return
        val alpha = 1.0 - exp(-dt / 0.08)
        val desired = pendingCorrectionMps * alpha
        val maxStep = 16.0 * dt
        val applied = desired.coerceIn(-maxStep, maxStep)
        pendingCorrectionMps -= applied
        cur = max(0.0, cur + applied)
        if (cur < 0.22 && lastGPSSpeedMps < 0.40 && abs(pendingCorrectionMps) < 0.2) {
            cur = 0.0
            pendingCorrectionMps = 0.0
            directionLocked = false
        }
        setVelocityMagnitude(cur)
    }

    private fun updateHeadingAndTrip(sample: GPSSample, measuredSpeed: Double, dtGPS: Double) {
        var heading = snapshot.headingDegrees
        if (sample.courseDegrees >= 0.0 && measuredSpeed >= 1.2) {
            val rad = sample.courseDegrees * PI / 180.0
            if (!hasHeadingInit) {
                headingSin = sin(rad)
                headingCos = cos(rad)
                hasHeadingInit = true
            } else {
                val alpha = if (measuredSpeed >= 4.0) 0.55 else 0.30
                headingSin = headingSin * (1.0 - alpha) + sin(rad) * alpha
                headingCos = headingCos * (1.0 - alpha) + cos(rad) * alpha
            }
            val smoothed = atan2(headingSin, headingCos) * 180.0 / PI
            heading = (smoothed + 360.0) % 360.0
        }

        var tripKm = snapshot.tripDistanceKm
        val prevCoord = lastValidGPSCoord
        if (prevCoord != null && sample.horizontalAccuracy <= 35.0) {
            val stepMeters = CoordinateTransform.distanceMeters(prevCoord, sample.coordinateWGS84)
            val maxPlausible = max(15.0, (max(measuredSpeed, lastGPSSpeedMps) + 15.0) * max(1.0, dtGPS))
            if (stepMeters >= 1.5 && stepMeters <= maxPlausible && (measuredSpeed >= 0.6 || stepMeters >= 6.0)) {
                tripKm += stepMeters / 1000.0
                lastValidGPSCoord = sample.coordinateWGS84
                pendingJumpAnchorCoord = null
                pendingJumpConfirmCount = 0
            } else if (stepMeters > maxPlausible) {
                val candidate = pendingJumpAnchorCoord
                if (candidate != null) {
                    val deltaFromCandidate = CoordinateTransform.distanceMeters(candidate, sample.coordinateWGS84)
                    if (deltaFromCandidate <= maxPlausible) {
                        pendingJumpConfirmCount += 1
                        pendingJumpAnchorCoord = sample.coordinateWGS84
                        if (pendingJumpConfirmCount >= 2) {
                            lastValidGPSCoord = sample.coordinateWGS84
                            pendingJumpAnchorCoord = null
                            pendingJumpConfirmCount = 0
                        }
                    } else {
                        pendingJumpAnchorCoord = sample.coordinateWGS84
                        pendingJumpConfirmCount = 1
                    }
                } else {
                    pendingJumpAnchorCoord = sample.coordinateWGS84
                    pendingJumpConfirmCount = 1
                }
            }
        } else if (sample.horizontalAccuracy <= 35.0) {
            lastValidGPSCoord = sample.coordinateWGS84
            pendingJumpAnchorCoord = null
            pendingJumpConfirmCount = 0
        }

        snapshot = snapshot.copy(
            headingDegrees = heading,
            tripDistanceKm = tripKm,
            gpsLocked = true,
            lastCoordinateWGS84 = sample.coordinateWGS84
        )
    }

    private fun updateDerivedStats(now: Double, zuptActive: Boolean) {
        val lastGPS = lastGPSTimestamp
        if (lastGPS != null && (now - lastGPS) > 8.0 && snapshot.gpsLocked) {
            snapshot = snapshot.copy(gpsLocked = false)
        }
        val rawKmh = max(0.0, hypot(vx, vy) * 3.6)
        val spd = if (rawKmh < 0.65) 0.0 else rawKmh
        val fwdG = if (abs(smoothedForwardG) < 0.01) 0.0 else smoothedForwardG

        var rideDur = snapshot.rideDurationSeconds
        val prevTick = lastTickTimestamp
        if (prevTick != null && now > prevTick) {
            val dt = min(2.0, now - prevTick)
            if (spd >= 1.5) {
                activeMovingSeconds += dt
                rideDur += dt
            }
        }
        lastTickTimestamp = now

        val maxSpd = max(snapshot.maxSpeedKmh, spd)
        val avgSpd = if (activeMovingSeconds >= 3.0) {
            snapshot.tripDistanceKm / (activeMovingSeconds / 3600.0)
        } else snapshot.avgSpeedKmh

        snapshot = snapshot.copy(
            speedKmh = spd,
            displaySpeedKmh = spd,
            longitudinalG = fwdG,
            isStationaryZUPT = zuptActive,
            bumpIntensity = bumpIntensity,
            maxSpeedKmh = maxSpd,
            avgSpeedKmh = avgSpd,
            rideDurationSeconds = rideDur
        )
    }

    private fun effectiveLag(fixAge: Double): Double =
        fixAge.coerceIn(0.0, 1.5) + gpsInternalLagSeconds.coerceIn(0.0, 2.5)

    private fun wrapAngle(rad: Double): Double = atan2(sin(rad), cos(rad))

    private fun recordGPSCourse(courseDeg: Double?, uptime: Double) {
        if (courseDeg != null) {
            lastGPSCourseDeg = courseDeg
            lastGPSCourseUptime = uptime
        }
    }

    private fun updateWorldNorthOffset(travelAngleRad: Double, courseRad: Double) {
        val measuredNorth = wrapAngle(travelAngleRad + courseRad)
        val existing = worldNorthOffsetRad
        worldNorthOffsetRad = if (existing != null) {
            val diff = wrapAngle(measuredNorth - existing)
            val alpha = if (abs(diff) > 0.9) 0.65 else 0.35
            wrapAngle(existing + diff * alpha)
        } else measuredNorth
    }

    private fun rotateVelocity(targetAngle: Double, weight: Double) {
        val cur = hypot(vx, vy)
        if (cur <= 0.12) return
        val curAngle = atan2(vy, vx)
        val err = wrapAngle(targetAngle - curAngle)
        val newAngle = curAngle + err * weight.coerceIn(0.0, 1.0)
        vx = cos(newAngle) * cur
        vy = sin(newAngle) * cur
    }

    private fun setVelocityMagnitude(targetMag: Double) {
        val mag = max(0.0, targetMag)
        if (mag <= 0.001) {
            vx = 0.0; vy = 0.0
            return
        }
        val cur = hypot(vx, vy)
        if (cur > 0.12) {
            val ratio = mag / cur
            vx *= ratio
            vy *= ratio
        } else {
            val rMag = hypot(recentDeltaVx, recentDeltaVy)
            if (rMag > 0.2) {
                vx = (recentDeltaVx / rMag) * mag
                vy = (recentDeltaVy / rMag) * mag
            } else {
                vx = mag
                vy = 0.0
            }
        }
    }

    private fun recordForwardAccel(uptime: Double, accelMps2: Double) {
        fwdAccelTrace.add(AccelPoint(uptime, accelMps2))
        val cutoff = uptime - 4.5
        if (fwdAccelTrace.size > 260) {
            val idx = fwdAccelTrace.indexOfFirst { it.t >= cutoff }
            if (idx > 0) fwdAccelTrace.subList(0, idx).clear()
        }
    }

    private fun integrateForwardAccel(startTime: Double, endTime: Double): Double {
        if (endTime <= startTime || fwdAccelTrace.isEmpty()) return 0.0
        var total = 0.0
        var prevT = startTime
        for (pt in fwdAccelTrace) {
            if (pt.t in startTime..endTime) {
                val step = (pt.t - prevT).coerceIn(0.0, 0.10)
                total += pt.a * step
                prevT = pt.t
            }
        }
        return total
    }

    companion object {
        private const val G_TO_MPS2 = 9.80665
    }
}
