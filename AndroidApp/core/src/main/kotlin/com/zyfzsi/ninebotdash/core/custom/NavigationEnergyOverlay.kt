// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import com.zyfzsi.ninebotdash.core.navigation.NavigationHUDState
import com.zyfzsi.ninebotdash.core.navigation.NavigationPOI
import com.zyfzsi.ninebotdash.core.navigation.NavigationStatus
import com.zyfzsi.ninebotdash.core.navigation.NavigationTravelMode
import java.util.Locale
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.roundToLong

// MARK: - Global Navigation Energy Overlay Context (Pure Kotlin Thread-Safe State, 1:1 with NavigationEnergyOverlay.swift)

object GlobalNavigationEnergyOverlay {
    private val lock = Any()
    private var _isEnabled: Boolean = true
    private var _cachedBaseline: HistoricalEnergyBaseline = HistoricalEnergyBaseline()
    private var _activeRouteTotalDistanceMeters: Double? = null
    private var _initialRouteTotalDistanceMeters: Double? = null
    private var _hasRerouted: Boolean = false
    private var _navSessionID: Long = 0L
    private var _lockedDestinationName: String = ""
    private var _contextRevision: Long = 0L
    private var _onDiagnosticLog: ((String) -> Unit)? = null

    /** Thread-safe diagnostic logger hooked to `[NAV]` log channel for unavailable arrival SOC diagnostics. */
    var onDiagnosticLog: ((String) -> Unit)?
        get() = synchronized(lock) { _onDiagnosticLog }
        set(value) = synchronized(lock) { _onDiagnosticLog = value }

    var isEnabled: Boolean
        get() = synchronized(lock) { _isEnabled }
        set(value) = synchronized(lock) { _isEnabled = value }

    var cachedBaseline: HistoricalEnergyBaseline
        get() = synchronized(lock) { _cachedBaseline }
        set(value) = synchronized(lock) {
            _cachedBaseline = value
            _contextRevision += 1L
        }

    var activeRouteTotalDistanceMeters: Double?
        get() = synchronized(lock) { _activeRouteTotalDistanceMeters }
        set(value) = synchronized(lock) { _activeRouteTotalDistanceMeters = value }

    var initialRouteTotalDistanceMeters: Double?
        get() = synchronized(lock) { _initialRouteTotalDistanceMeters }
        set(value) = synchronized(lock) { _initialRouteTotalDistanceMeters = value }

    var hasRerouted: Boolean
        get() = synchronized(lock) { _hasRerouted }
        set(value) = synchronized(lock) { _hasRerouted = value }

    val navSessionID: Long
        get() = synchronized(lock) { _navSessionID }

    val contextRevision: Long
        get() = synchronized(lock) { _contextRevision }

    /** Bumps the invalidation revision whenever battery identity, connection state, profile, or baseline changes (NAV-06). */
    fun bumpContextRevision() = synchronized(lock) {
        _contextRevision += 1L
    }

    /** Deterministic navigation session start hook (NAV-07): locks original route total distance before any HUD frame or reroute. */
    fun beginNavigationSession(
        sessionID: Long,
        destinationName: String,
        initialTotalDistanceMeters: Double
    ) = synchronized(lock) {
        _navSessionID = sessionID
        _lockedDestinationName = destinationName
        val validMeters = if (initialTotalDistanceMeters.isFinite() && initialTotalDistanceMeters > 0.0) {
            initialTotalDistanceMeters
        } else {
            null
        }
        _initialRouteTotalDistanceMeters = validMeters
        _activeRouteTotalDistanceMeters = validMeters
        _hasRerouted = false
        _contextRevision += 1L
    }

    /** Deterministic reroute hook (NAV-07): preserves `_initialRouteTotalDistanceMeters` untouched while recording reroute state. */
    fun markRerouted(sessionID: Long, newRouteTotalDistanceMeters: Double) = synchronized(lock) {
        if (sessionID != _navSessionID && _navSessionID != 0L) return@synchronized
        _hasRerouted = true
        if (newRouteTotalDistanceMeters.isFinite() && newRouteTotalDistanceMeters > 0.0) {
            _activeRouteTotalDistanceMeters = newRouteTotalDistanceMeters
        }
        _contextRevision += 1L
    }

    fun endNavigationSession() {
        resetNavigationSessionBaseline()
    }

    fun resetNavigationSessionBaseline() = synchronized(lock) {
        _navSessionID = 0L
        _lockedDestinationName = ""
        _activeRouteTotalDistanceMeters = null
        _initialRouteTotalDistanceMeters = null
        _hasRerouted = false
        _contextRevision += 1L
    }
}

// MARK: - Production Route Session Coordinator (NAV-12 / NAV-15 / NAV-18)

/**
 * Decouples in-flight async `routeRequestID` and `planningDestination`
 * from the committed active navigation `activeSessionID` and `activeDestination`.
 */
class NavigationRouteSessionCoordinator {
    data class RequestFailureOutcome(
        val isCurrentRequest: Boolean,
        val hasActiveSession: Boolean,
        val activeDestination: NavigationPOI?
    )

    data class RouteRequestToken(
        val requestID: Long,
        val baseSessionID: Long
    )

    data class RerouteRequestToken(
        val requestID: Long,
        val sessionID: Long
    )

    var activeSessionID: Long = 0L
        private set

    var routeRequestID: Long = 0L
        private set

    var activeDestination: NavigationPOI? = null
        private set

    var planningDestination: NavigationPOI? = null
        private set

    private var nextSessionSequence: Long = 0L

    /** Begins an async route-planning request without disturbing the currently active session or destination. */
    fun beginRouteRequest(destination: NavigationPOI? = null): RouteRequestToken {
        routeRequestID += 1L
        planningDestination = destination
        return RouteRequestToken(routeRequestID, activeSessionID)
    }

    /**
     * Commits a newly planned route once its async request succeeds; returns the newly allocated
     * `activeSessionID`, or `null` if the request was superseded/cancelled.
     */
    fun commitNewSession(requestID: Long, destination: NavigationPOI? = null): Long? {
        if (requestID != routeRequestID) return null
        nextSessionSequence += 1L
        activeSessionID = nextSessionSequence
        if (destination != null) {
            activeDestination = destination
        } else if (planningDestination != null) {
            activeDestination = planningDestination
        }
        planningDestination = null
        return activeSessionID
    }

    /** Immediately commits a pre-fetched candidate route selection, superseding any in-flight request. */
    fun commitImmediateSession(destination: NavigationPOI? = null): Long {
        routeRequestID += 1L
        nextSessionSequence += 1L
        activeSessionID = nextSessionSequence
        if (destination != null) {
            activeDestination = destination
        }
        planningDestination = null
        return activeSessionID
    }

    /** Handles failure or cancellation of an in-flight route request without ever mutating `activeSessionID` or `activeDestination` (NAV-15). */
    fun failOrCancelRouteRequest(requestID: Long): RequestFailureOutcome {
        if (requestID != routeRequestID) {
            return RequestFailureOutcome(
                isCurrentRequest = false,
                hasActiveSession = activeSessionID != 0L,
                activeDestination = activeDestination
            )
        }
        planningDestination = null
        return RequestFailureOutcome(
            isCurrentRequest = true,
            hasActiveSession = activeSessionID != 0L,
            activeDestination = activeDestination
        )
    }

    /** Begins an automatic reroute bound strictly to the active committed session. */
    fun beginRerouteRequest(): RerouteRequestToken? {
        if (activeSessionID == 0L) return null
        routeRequestID += 1L
        return RerouteRequestToken(routeRequestID, activeSessionID)
    }

    fun isCurrentRequest(requestID: Long): Boolean = requestID == routeRequestID

    fun canApplyReroute(requestID: Long, sessionID: Long): Boolean =
        sessionID != 0L && activeSessionID == sessionID && routeRequestID == requestID

    fun endSession() {
        routeRequestID += 1L
        activeSessionID = 0L
        activeDestination = null
        planningDestination = null
    }

    companion object {
        /**
         * Production HUD restoration helper shared by Android controller and unit tests (NAV-18).
         */
        fun resolveHUDStateAfterPlanningEnded(
            outcome: RequestFailureOutcome,
            engineRestoredHUD: NavigationHUDState?,
            fallbackMode: NavigationTravelMode,
            isCancellation: Boolean
        ): NavigationHUDState? {
            if (!outcome.isCurrentRequest) return null
            if (outcome.hasActiveSession && engineRestoredHUD != null) {
                return engineRestoredHUD
            }
            return if (isCancellation) {
                NavigationHUDState(travelMode = fallbackMode)
            } else {
                NavigationHUDState(status = NavigationStatus.ERROR, travelMode = fallbackMode)
            }
        }
    }
}

// MARK: - Overlay State & Compact Pill Presenter (Pure Kotlin; Canvas drawing lives in :app)

class NavigationEnergyOverlayState {
    enum class PillTone {
        SAFE,
        WARNING,
        DANGER,
        MUTED
    }

    data class CompactPillPresentation(
        val text: String,
        val tone: PillTone
    )

    data class PillBounds(
        val x: Double,
        val y: Double,
        val width: Double,
        val height: Double
    )

    private val lock = Any()
    private val smoother = NavigationEnergyPredictionSmoother()
    private val targetSocSmoother = NavigationTargetSocSmoother()
    private var lastDiagLogUptime: Double = Double.NEGATIVE_INFINITY
    private var lastDiagReason: NavigationEnergyUnavailableReason? = null

    fun reset() = synchronized(lock) {
        smoother.reset()
        targetSocSmoother.reset()
        lastDiagLogUptime = Double.NEGATIVE_INFINITY
        lastDiagReason = null
    }

    /**
     * Evaluates the target arrival SOC reverse solver when `GlobalNavigationTargetSocOverlay.isEnabled` is true.
     * Strictly read-only on `GlobalNavigationEnergyOverlay` and decoupled from forward arrival prediction.
     */
    fun evaluateTargetSoc(
        navigation: NavigationHUDState?,
        batteryInput: LiveBatteryEnergyInput,
        liveEnergy: LiveEnergyConsumptionInput,
        primaryPrediction: NavigationEnergyPrediction?,
        monotonicUptime: Double,
        roadSpeedLimitKmh: Double? = null
    ): NavigationTargetSocEvaluation? {
        if (!GlobalNavigationTargetSocOverlay.isEnabled) return null
        val nav = navigation ?: return null
        if (nav.isDemoRoute) return null
        if (nav.status != NavigationStatus.NAVIGATING &&
            nav.status != NavigationStatus.REROUTING &&
            nav.status != NavigationStatus.ARRIVED
        ) {
            return null
        }

        val forwardPred = primaryPrediction ?: run {
            val initialDistM = GlobalNavigationEnergyOverlay.initialRouteTotalDistanceMeters
            val hasRerouted = GlobalNavigationEnergyOverlay.hasRerouted
            val totalDistM = GlobalNavigationEnergyOverlay.activeRouteTotalDistanceMeters
            val target = NavigationRouteEnergyTarget(
                isNavigating = true,
                isArrived = nav.status == NavigationStatus.ARRIVED,
                isRerouting = nav.status == NavigationStatus.REROUTING,
                isDemoRoute = nav.isDemoRoute,
                remainingDistanceMeters = nav.remainingDistanceMeters,
                remainingDurationSeconds = if (nav.remainingDurationSeconds > 0.0) nav.remainingDurationSeconds else null,
                routeTotalDistanceMeters = totalDistM,
                initialRouteTotalDistanceMeters = initialDistM,
                hasRerouted = hasRerouted,
                trafficLightsCount = null,
                travelMode = nav.travelMode,
                usedLongDistanceFallback = false
            )
            NavigationEnergyPredictor.predict(
                battery = batteryInput,
                liveEnergy = liveEnergy,
                baseline = GlobalNavigationEnergyOverlay.cachedBaseline,
                target = target
            )
        }

        val resolvedSourceKey = NavigationEnergyPredictor.resolvedBatterySourceCacheKey(batteryInput)
        val routeKey = "${GlobalNavigationEnergyOverlay.navSessionID}|${nav.destinationName}|$resolvedSourceKey"
        val targetSoc = GlobalNavigationTargetSocOverlay.targetArrivalSocPercent
        val ecoReport = GlobalNavigationTargetSocOverlay.cachedEcoSpeedReport
        val combinedRev = GlobalNavigationTargetSocOverlay.combinedContextRevision
        val evaluation = synchronized(lock) {
            targetSocSmoother.update(
                contextRevision = combinedRev,
                routeKey = routeKey,
                uptimeSec = monotonicUptime,
                isRerouting = nav.status == NavigationStatus.REROUTING,
                battery = batteryInput,
                liveEnergy = liveEnergy,
                baseline = GlobalNavigationEnergyOverlay.cachedBaseline,
                prediction = forwardPred,
                targetArrivalSocPercent = targetSoc,
                remainingDistanceMeters = nav.remainingDistanceMeters,
                roadSpeedLimitKmh = roadSpeedLimitKmh,
                ecoSpeedReport = ecoReport
            )
        }
        GlobalNavigationTargetSocOverlay.latestEvaluation = evaluation
        return evaluation
    }

    /**
     * Production evaluation entry point (NAV-09 / NAV-10):
     * - Purely read-only on `GlobalNavigationEnergyOverlay` (NEVER mutates `hasRerouted` during `.rerouting` frames).
     * - Cache identity uses `NavigationEnergyPredictor.resolvedBatterySourceCacheKey(batteryInput)`.
     */
    fun evaluatePrediction(
        navigation: NavigationHUDState?,
        batteryInput: LiveBatteryEnergyInput,
        liveEnergy: LiveEnergyConsumptionInput,
        monotonicUptime: Double
    ): NavigationEnergyPrediction? {
        if (!GlobalNavigationEnergyOverlay.isEnabled) return null
        val nav = navigation ?: return null
        if (nav.isDemoRoute) return null
        if (nav.status != NavigationStatus.NAVIGATING &&
            nav.status != NavigationStatus.REROUTING &&
            nav.status != NavigationStatus.ARRIVED
        ) {
            return null
        }

        val initialDistM = GlobalNavigationEnergyOverlay.initialRouteTotalDistanceMeters
        val hasRerouted = GlobalNavigationEnergyOverlay.hasRerouted
        val totalDistM = run {
            val cached = GlobalNavigationEnergyOverlay.activeRouteTotalDistanceMeters
            if (cached != null && cached.isFinite() && cached > 0.0) {
                cached
            } else if (!hasRerouted && nav.routeProgress > 0.05 && nav.routeProgress < 0.995 && nav.remainingDistanceMeters > 0.0) {
                nav.remainingDistanceMeters / (1.0 - nav.routeProgress)
            } else {
                null
            }
        }

        val target = NavigationRouteEnergyTarget(
            isNavigating = true,
            isArrived = nav.status == NavigationStatus.ARRIVED,
            isRerouting = nav.status == NavigationStatus.REROUTING,
            isDemoRoute = nav.isDemoRoute,
            remainingDistanceMeters = nav.remainingDistanceMeters,
            remainingDurationSeconds = if (nav.remainingDurationSeconds > 0.0) nav.remainingDurationSeconds else null,
            routeTotalDistanceMeters = totalDistM,
            initialRouteTotalDistanceMeters = initialDistM,
            hasRerouted = hasRerouted,
            trafficLightsCount = null,
            travelMode = nav.travelMode,
            usedLongDistanceFallback = false
        )

        val baseline = GlobalNavigationEnergyOverlay.cachedBaseline
        val resolvedSourceKey = NavigationEnergyPredictor.resolvedBatterySourceCacheKey(batteryInput)
        val distAnchor = (initialDistM ?: totalDistM ?: 0.0).roundToLong()
        val routeKey = "${GlobalNavigationEnergyOverlay.navSessionID}|${nav.destinationName}|$distAnchor|${if (hasRerouted) 1 else 0}|$resolvedSourceKey|${GlobalNavigationEnergyOverlay.contextRevision}"
        var diagMessage: String? = null
        val pred = synchronized(lock) {
            val result = smoother.update(
                routeKey = routeKey,
                uptimeSec = monotonicUptime,
                battery = batteryInput,
                liveEnergy = liveEnergy,
                baseline = baseline,
                target = target
            )
            if (!result.isAvailable) {
                val reasonChanged = result.unavailableReason != lastDiagReason
                val cooldownElapsed = !lastDiagLogUptime.isFinite() || (monotonicUptime - lastDiagLogUptime) >= 15.0
                if (reasonChanged || cooldownElapsed) {
                    lastDiagLogUptime = monotonicUptime
                    lastDiagReason = result.unavailableReason
                    diagMessage = String.format(
                        Locale.US,
                        "到达电量不可用：unavailableReason=%s | bmsConnected=%s bmsIsFresh=%s bmsSoc=%s bmsRemAh=%s bmsDesignAh=%s bmsNominalV=%s | baselineScope=%s rollingWindowKm=%.2f",
                        result.unavailableReason?.rawValue ?: "null",
                        batteryInput.bmsConnected,
                        batteryInput.bmsIsFresh,
                        batteryInput.bmsSocPercent?.toString() ?: "nil",
                        batteryInput.bmsRemainingAh?.let { String.format(Locale.US, "%.1f", it) } ?: "nil",
                        batteryInput.bmsDesignAh?.let { String.format(Locale.US, "%.1f", it) } ?: "nil",
                        batteryInput.bmsNominalVoltageV?.let { String.format(Locale.US, "%.2f", it) } ?: "nil",
                        baseline.scope.rawValue,
                        liveEnergy.rollingWindowKm
                    )
                }
            } else {
                lastDiagReason = null
            }
            result
        }
        if (diagMessage != null) {
            GlobalNavigationEnergyOverlay.onDiagnosticLog?.invoke(diagMessage!!)
        }
        return pred
    }

    companion object {
        fun pillBounds(
            screenWidth: Double,
            screenHeight: Double,
            topInset: Double = 0.0,
            bottomInset: Double = 0.0,
            floatingTopRightKeepoutMaxY: Double? = null,
            textLength: Int
        ): PillBounds {
            val w = max(320.0, screenWidth)
            val h = max(240.0, screenHeight)
            val estimatedW = min(224.0, max(144.0, textLength.toDouble() * 8.2 + 28.0))
            val pillH = 26.0
            val marginRight = 14.0
            val x = max(12.0, w - estimatedW - marginRight)
            var y = max(8.0, topInset + 8.0)
            if (floatingTopRightKeepoutMaxY != null && y < floatingTopRightKeepoutMaxY + 6.0) {
                y = floatingTopRightKeepoutMaxY + 6.0
            }
            val maxY = max(y, h - pillH - max(12.0, bottomInset + 8.0))
            return PillBounds(x = x, y = min(y, maxY), width = estimatedW, height = pillH)
        }

        fun compactPillText(prediction: NavigationEnergyPrediction): CompactPillPresentation {
            if (!prediction.isAvailable) {
                return when (prediction.unavailableReason) {
                    NavigationEnergyUnavailableReason.MISSING_BATTERY_CAPACITY ->
                        CompactPillPresentation("到达 --% · 缺容量", PillTone.MUTED)
                    NavigationEnergyUnavailableReason.INSUFFICIENT_ENERGY_DATA ->
                        CompactPillPresentation("到达 --% · 样本不足", PillTone.MUTED)
                    NavigationEnergyUnavailableReason.NO_BATTERY_TELEMETRY ->
                        CompactPillPresentation("到达 --% · 无电量", PillTone.MUTED)
                    else ->
                        CompactPillPresentation("到达 --%", PillTone.MUTED)
                }
            }

            if (prediction.isArrived && prediction.arrivalSocPercent != null) {
                return CompactPillPresentation("已到达 · 余 ${prediction.arrivalSocPercent.roundToInt()}%", PillTone.SAFE)
            }

            val approxPrefix = if (prediction.confidence == NavigationEnergyConfidence.LOW) "~" else ""
            val arrSoc = prediction.arrivalSocPercent ?: return CompactPillPresentation("到达 --%", PillTone.MUTED)

            if (!prediction.canReachDestination) {
                val deficitPct = abs(arrSoc).roundToInt()
                return CompactPillPresentation("电量不足 · 缺约 $deficitPct%", PillTone.DANGER)
            }

            val arrInt = arrSoc.roundToInt()
            val tone = when {
                arrSoc < 10.0 -> PillTone.DANGER
                arrSoc <= 20.0 -> PillTone.WARNING
                else -> PillTone.SAFE
            }

            val rtSoc = prediction.roundTripArrivalSocPercent
            if (rtSoc != null) {
                val isReroutedEst = prediction.roundTripMode == NavigationRoundTripMode.REROUTED_ORIGINAL_BASELINE_ESTIMATE
                val rtPrefix = if (prediction.confidence == NavigationEnergyConfidence.LOW || isReroutedEst) "~" else ""
                return if (prediction.canCompleteRoundTrip) {
                    CompactPillPresentation("到 $approxPrefix$arrInt% · 往返 $rtPrefix${rtSoc.roundToInt()}%", tone)
                } else {
                    val suffix = if (isReroutedEst) "返程不足(估)" else "返程不足"
                    CompactPillPresentation(
                        "到 $approxPrefix$arrInt% · $suffix",
                        if (tone == PillTone.SAFE) PillTone.WARNING else tone
                    )
                }
            }
            return CompactPillPresentation("到 $approxPrefix$arrInt%", tone)
        }

        /** Computes secondary target-SOC pill bounds stacked cleanly below [primaryBounds]. */
        fun targetSocPillBounds(
            primaryBounds: PillBounds,
            screenWidth: Double,
            screenHeight: Double,
            bottomInset: Double = 0.0,
            textLength: Int
        ): PillBounds {
            val w = max(320.0, screenWidth)
            val h = max(240.0, screenHeight)
            val estimatedW = min(224.0, max(136.0, textLength.toDouble() * 8.0 + 24.0))
            val pillH = 22.0
            val marginRight = 14.0
            val x = max(12.0, w - estimatedW - marginRight)
            val y = primaryBounds.y + primaryBounds.height + 4.0
            val maxY = max(y, h - pillH - max(12.0, bottomInset + 8.0))
            return PillBounds(x = x, y = min(y, maxY), width = estimatedW, height = pillH)
        }
    }
}

// MARK: - Global Target Arrival SOC Overlay Context (F02, 1:1 with GlobalNavigationTargetSocOverlay in Swift)

object GlobalNavigationTargetSocOverlay {
    private val lock = Any()
    private var _isEnabled: Boolean = false
    private var _targetArrivalSocPercent: Double = 20.0
    private var _cachedEcoSpeedReport: EcoSpeedAnalyticsReport? = null
    private var _latestEvaluation: NavigationTargetSocEvaluation? = null
    private var _targetContextRevision: Long = 0L

    var isEnabled: Boolean
        get() = synchronized(lock) { _isEnabled }
        set(value) = synchronized(lock) {
            if (_isEnabled != value) {
                _isEnabled = value
                _targetContextRevision += 1L
                if (!value) {
                    _latestEvaluation = null
                }
            }
        }

    var targetArrivalSocPercent: Double
        get() = synchronized(lock) { _targetArrivalSocPercent }
        set(value) = synchronized(lock) {
            val clamped = if (value.isFinite()) min(90.0, max(5.0, value)) else 20.0
            if (abs(_targetArrivalSocPercent - clamped) > 1e-6) {
                _targetArrivalSocPercent = clamped
                _targetContextRevision += 1L
            }
        }

    var cachedEcoSpeedReport: EcoSpeedAnalyticsReport?
        get() = synchronized(lock) { _cachedEcoSpeedReport }
        set(value) = synchronized(lock) {
            _cachedEcoSpeedReport = value
            _targetContextRevision += 1L
        }

    var latestEvaluation: NavigationTargetSocEvaluation?
        get() = synchronized(lock) { _latestEvaluation }
        set(value) = synchronized(lock) { _latestEvaluation = value }

    val targetContextRevision: Long
        get() = synchronized(lock) { _targetContextRevision }

    val combinedContextRevision: Long
        get() = GlobalNavigationEnergyOverlay.contextRevision * 10_000L + targetContextRevision

    fun bumpTargetContextRevision() = synchronized(lock) {
        _targetContextRevision += 1L
    }

    fun reset() = synchronized(lock) {
        _isEnabled = false
        _targetArrivalSocPercent = 20.0
        _cachedEcoSpeedReport = null
        _latestEvaluation = null
        _targetContextRevision += 1L
    }

    fun compactPillText(
        evaluation: NavigationTargetSocEvaluation
    ): NavigationEnergyOverlayState.CompactPillPresentation {
        val targetInt = evaluation.targetArrivalSocPercent.roundToInt()
        val range = evaluation.suggestedEcoSpeedRange
        val allowed = evaluation.allowedWhPerKm
        return when (evaluation.status) {
            NavigationTargetSocStatus.UNREACHABLE ->
                NavigationEnergyOverlayState.CompactPillPresentation(
                    text = evaluation.compactDashboardHint ?: "目标 $targetInt% 难以达成",
                    tone = NavigationEnergyOverlayState.PillTone.DANGER
                )
            NavigationTargetSocStatus.INSUFFICIENT_DATA ->
                NavigationEnergyOverlayState.CompactPillPresentation(
                    text = evaluation.compactDashboardHint ?: "目标 $targetInt% · 样本不足",
                    tone = NavigationEnergyOverlayState.PillTone.MUTED
                )
            NavigationTargetSocStatus.NORMAL -> {
                val text = evaluation.compactDashboardHint ?: when {
                    range != null ->
                        "稳住 ${range.minSpeedKmh.roundToInt()}-${range.maxSpeedKmh.roundToInt()} km/h → $targetInt%"
                    allowed != null ->
                        "限 ≤${allowed.roundToInt()} Wh/km → $targetInt%"
                    else ->
                        "当前可达目标 $targetInt%"
                }
                NavigationEnergyOverlayState.CompactPillPresentation(
                    text = text,
                    tone = NavigationEnergyOverlayState.PillTone.SAFE
                )
            }
            NavigationTargetSocStatus.NEAR_BUDGET -> {
                val text = evaluation.compactDashboardHint ?: when {
                    range != null ->
                        "接近预算 ${range.minSpeedKmh.roundToInt()}-${range.maxSpeedKmh.roundToInt()} km/h → $targetInt%"
                    allowed != null ->
                        "接近预算 ≤${allowed.roundToInt()} Wh/km → $targetInt%"
                    else ->
                        "接近预算 → 目标 $targetInt%"
                }
                NavigationEnergyOverlayState.CompactPillPresentation(
                    text = text,
                    tone = NavigationEnergyOverlayState.PillTone.WARNING
                )
            }
            NavigationTargetSocStatus.OVER_BUDGET -> {
                val text = evaluation.compactDashboardHint ?: when {
                    range != null ->
                        "控速 ${range.minSpeedKmh.roundToInt()}-${range.maxSpeedKmh.roundToInt()} km/h → $targetInt%"
                    allowed != null ->
                        "控耗 ≤${allowed.roundToInt()} Wh/km → $targetInt%"
                    else ->
                        "超出预算 → 目标 $targetInt%"
                }
                NavigationEnergyOverlayState.CompactPillPresentation(
                    text = text,
                    tone = NavigationEnergyOverlayState.PillTone.WARNING
                )
            }
        }
    }
}
