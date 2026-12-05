package com.ninebotfighterhud.app.core.navigation

import android.graphics.Bitmap
import com.ninebotfighterhud.app.core.models.CyclingRouteMode
import com.ninebotfighterhud.app.core.models.GeoCoordinate
import com.ninebotfighterhud.app.core.models.ManeuverType
import com.ninebotfighterhud.app.core.models.NavHUDState
import com.ninebotfighterhud.app.core.models.NavRoute
import com.ninebotfighterhud.app.core.models.NavStep
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

class NavigationEngine(
    private val offRouteThresholdMeters: Double = 45.0,
    private val offRouteConfirmSeconds: Double = 3.0,
    private val rerouteCooldownSeconds: Double = 12.0
) {
    data class RerouteTrigger(
        val originGCJ02: GeoCoordinate,
        val destinationGCJ02: GeoCoordinate,
        val destinationName: String,
        val mode: CyclingRouteMode
    )

    var activeRoute: NavRoute? = null
        private set
    var currentStepIndex: Int = 0
        private set
    var hudState: NavHUDState = NavHUDState.freeCruise()
        private set
    var didAutoArrive: Boolean = false
        private set

    private var offRouteSince: Double? = null
    private var lastRerouteTriggeredAt: Double = Double.NEGATIVE_INFINITY
    private var arrivedSinceUptime: Double? = null
    private var pendingAdvanceStep: Int? = null
    private var pendingAdvanceHits: Int = 0
    private var lastGoodLocationGCJ02: GeoCoordinate? = null

    fun startNavigation(route: NavRoute) {
        activeRoute = route
        currentStepIndex = 0
        offRouteSince = null
        arrivedSinceUptime = null
        pendingAdvanceStep = null
        pendingAdvanceHits = 0
        lastGoodLocationGCJ02 = null
        didAutoArrive = false
        val firstStep = route.steps.firstOrNull()
        val nextStep = route.steps.getOrNull(1)
        val initialManeuver = if (nextStep == null && (firstStep?.distanceMeters ?: route.totalDistanceMeters) < 60.0) {
            ManeuverType.DESTINATION
        } else {
            firstStep?.maneuver ?: ManeuverType.STRAIGHT
        }
        hudState = NavHUDState(
            isNavigating = true,
            maneuver = initialManeuver,
            distanceToTurnMeters = firstStep?.distanceMeters ?: route.totalDistanceMeters,
            roadName = nextStep?.roadName?.takeIf { it.isNotEmpty() }
                ?: firstStep?.roadName?.takeIf { it.isNotEmpty() }
                ?: route.destinationName,
            actionText = firstStep?.action?.takeIf { it.isNotEmpty() } ?: initialManeuver.chineseVerb,
            remainingDistanceMeters = route.totalDistanceMeters,
            remainingDurationSeconds = route.totalDurationSeconds,
            currentLocationGCJ02 = route.fullPolyline.firstOrNull(),
            upcomingPolylineGCJ02 = route.fullPolyline.take(60),
            mapSnapshotBitmap = hudState.mapSnapshotBitmap,
            mapCenterGCJ02 = hudState.mapCenterGCJ02,
            mapMetersPerPixel = hudState.mapMetersPerPixel,
            mapSafePanRadiusMeters = hudState.mapSafePanRadiusMeters
        )
    }

    fun stopNavigation() {
        activeRoute = null
        currentStepIndex = 0
        offRouteSince = null
        arrivedSinceUptime = null
        pendingAdvanceStep = null
        pendingAdvanceHits = 0
        lastGoodLocationGCJ02 = null
        hudState = NavHUDState.freeCruise()
    }

    fun updateMapSnapshot(
        bitmap: Bitmap?,
        centerGCJ02: GeoCoordinate?,
        metersPerPixel: Double,
        safePanRadiusMeters: Double = 0.0,
        isWeakNetwork: Boolean
    ) {
        hudState = hudState.copy(
            mapSnapshotBitmap = bitmap,
            mapCenterGCJ02 = centerGCJ02,
            mapMetersPerPixel = metersPerPixel,
            mapSafePanRadiusMeters = safePanRadiusMeters,
            isWeakNetwork = isWeakNetwork
        )
    }

    fun updateLocation(
        wgs84: GeoCoordinate,
        speedKmh: Double,
        uptime: Double,
        alreadyGCJ02: Boolean = false,
        courseDegrees: Double? = null,
        horizontalAccuracy: Double? = null
    ): RerouteTrigger? {
        if (!wgs84.isValid) return null
        if (horizontalAccuracy != null && (horizontalAccuracy < 0.0 || horizontalAccuracy > 50.0)) {
            return null
        }

        val gcj = if (alreadyGCJ02) wgs84 else CoordinateTransform.wgs84ToGCJ02(wgs84)
        val prevGood = lastGoodLocationGCJ02
        val inferredCourse: Double? = when {
            courseDegrees != null && courseDegrees >= 0.0 && courseDegrees.isFinite() -> courseDegrees
            prevGood != null && CoordinateTransform.distanceMeters(prevGood, gcj) >= 3.0 ->
                CoordinateTransform.bearingDegrees(prevGood, gcj)
            else -> null
        }
        lastGoodLocationGCJ02 = gcj
        hudState = hudState.copy(currentLocationGCJ02 = gcj)

        val route = activeRoute
        if (route == null || route.steps.isEmpty()) {
            hudState = hudState.copy(isNavigating = false, maneuver = ManeuverType.FREE_CRUISE)
            return null
        }

        val currentMatch = bestSegmentMatch(gcj, route.steps[currentStepIndex].polyline)
        val currentRemainingBeforeAdvance = remainingDistance(route.steps[currentStepIndex], currentMatch)

        val searchUpper = min(route.steps.lastIndex, currentStepIndex + 5)
        var bestStep = currentStepIndex
        var bestMatch = currentMatch
        for (sIdx in (currentStepIndex + 1)..searchUpper) {
            val candidate = bestSegmentMatch(gcj, route.steps[sIdx].polyline)
            if (candidate.distance < bestMatch.distance) {
                bestStep = sIdx
                bestMatch = candidate
            }
        }

        var activeMatch = currentMatch
        if (bestStep > currentStepIndex) {
            val headingAligned = if (inferredCourse != null && bestMatch.segmentBearing != null) {
                angularDeltaDegrees(inferredCourse, bestMatch.segmentBearing) <= 65.0
            } else {
                true
            }
            val decisivelyCloser = (bestMatch.distance + 10.0) < currentMatch.distance
            val passedOrNearTurn = currentRemainingBeforeAdvance <= 35.0
            val immediateNextTurnPass = bestStep == currentStepIndex + 1 &&
                currentRemainingBeforeAdvance <= 20.0 &&
                bestMatch.distance <= 20.0 &&
                headingAligned

            if (immediateNextTurnPass) {
                currentStepIndex = bestStep
                activeMatch = bestMatch
                pendingAdvanceStep = null
                pendingAdvanceHits = 0
            } else if (headingAligned && (passedOrNearTurn || decisivelyCloser || currentMatch.distance > 35.0)) {
                if (pendingAdvanceStep == bestStep) {
                    pendingAdvanceHits += 1
                } else {
                    pendingAdvanceStep = bestStep
                    pendingAdvanceHits = 1
                }
                if (pendingAdvanceHits >= 2) {
                    currentStepIndex = bestStep
                    activeMatch = bestMatch
                    pendingAdvanceStep = null
                    pendingAdvanceHits = 0
                }
            } else {
                pendingAdvanceStep = null
                pendingAdvanceHits = 0
            }
        } else {
            pendingAdvanceStep = null
            pendingAdvanceHits = 0
        }

        val step = route.steps[currentStepIndex]
        val remainingInStep = remainingDistance(step, activeMatch)

        var futureDistance = 0.0
        var futureDuration = 0.0
        for (idx in (currentStepIndex + 1) until route.steps.size) {
            futureDistance += route.steps[idx].distanceMeters
            futureDuration += route.steps[idx].durationSeconds
        }
        val totalRemaining = max(0.0, remainingInStep + futureDistance)

        val distToDest = CoordinateTransform.distanceMeters(gcj, route.destination)
        val isNearFinalLeg = currentStepIndex >= max(0, route.steps.size - 2) || totalRemaining <= 100.0
        if (distToDest <= 25.0 && isNearFinalLeg) {
            val since = arrivedSinceUptime
            if (since != null) {
                if ((uptime - since) >= 3.0) {
                    didAutoArrive = true
                    stopNavigation()
                    return null
                }
            } else {
                arrivedSinceUptime = uptime
            }
            hudState = hudState.copy(
                isNavigating = true,
                maneuver = ManeuverType.DESTINATION,
                distanceToTurnMeters = distToDest,
                roadName = route.destinationName,
                actionText = "已到达",
                remainingDistanceMeters = distToDest,
                remainingDurationSeconds = 0.0,
                isOffRoute = false
            )
            return null
        } else {
            arrivedSinceUptime = null
        }

        val speedMps = max(speedKmh / 3.6, 5.0)
        val etaSec = max(30.0, (remainingInStep / speedMps) + futureDuration)

        val isSnapped = activeMatch.distance <= 25.0 && activeMatch.projectedPoint != null
        val upcoming = mutableListOf<GeoCoordinate>()
        activeMatch.projectedPoint?.let { upcoming.add(it) } ?: step.polyline.firstOrNull()?.let { upcoming.add(it) }
        if (activeMatch.segmentIndex + 1 < step.polyline.size) {
            upcoming.addAll(step.polyline.subList(activeMatch.segmentIndex + 1, step.polyline.size))
        }
        for (idx in (currentStepIndex + 1) until min(route.steps.size, currentStepIndex + 4)) {
            upcoming.addAll(route.steps[idx].polyline)
        }

        val nextStep = route.steps.getOrNull(currentStepIndex + 1)
        val maneuver: ManeuverType
        val actionText: String
        if (nextStep == null && remainingInStep < 60.0) {
            maneuver = ManeuverType.DESTINATION
            actionText = "到达终点"
        } else {
            maneuver = step.maneuver
            actionText = step.action.ifEmpty { step.maneuver.chineseVerb }
        }
        val roadName = nextStep?.roadName?.takeIf { it.isNotEmpty() }
            ?: step.roadName.takeIf { it.isNotEmpty() }
            ?: route.destinationName

        var reroute: RerouteTrigger? = null
        val isOffRoute: Boolean
        val effectiveDist = min(activeMatch.distance, bestMatch.distance)
        if (effectiveDist < Double.MAX_VALUE && effectiveDist > offRouteThresholdMeters) {
            isOffRoute = true
            val since = offRouteSince
            if (since == null) {
                offRouteSince = uptime
            } else if ((uptime - since) >= offRouteConfirmSeconds &&
                (uptime - lastRerouteTriggeredAt) >= rerouteCooldownSeconds
            ) {
                lastRerouteTriggeredAt = uptime
                offRouteSince = null
                reroute = RerouteTrigger(gcj, route.destination, route.destinationName, route.mode)
            }
        } else {
            isOffRoute = false
            offRouteSince = null
        }

        hudState = hudState.copy(
            isNavigating = true,
            maneuver = maneuver,
            distanceToTurnMeters = remainingInStep,
            roadName = roadName,
            actionText = actionText,
            remainingDistanceMeters = totalRemaining,
            remainingDurationSeconds = etaSec,
            isOffRoute = isOffRoute,
            matchedLocationGCJ02 = if (isSnapped) activeMatch.projectedPoint else null,
            isLocationSnapped = isSnapped,
            upcomingPolylineGCJ02 = upcoming.take(80)
        )
        return reroute
    }

    private data class SegmentMatch(
        val segmentIndex: Int,
        val t: Double,
        val distance: Double,
        val projectedPoint: GeoCoordinate?,
        val segmentBearing: Double?
    )

    private fun bestSegmentMatch(point: GeoCoordinate, poly: List<GeoCoordinate>): SegmentMatch {
        if (poly.size < 2) {
            return SegmentMatch(0, 0.0, Double.MAX_VALUE, poly.firstOrNull(), null)
        }
        var bestIdx = 0
        var bestT = 0.0
        var bestDist = Double.MAX_VALUE
        for (i in 0 until poly.lastIndex) {
            val (dist, t) = CoordinateTransform.distanceToSegment(point, poly[i], poly[i + 1])
            if (dist < bestDist) {
                bestDist = dist
                bestIdx = i
                bestT = t
            }
        }
        val a = poly[bestIdx]
        val b = poly[bestIdx + 1]
        val proj = GeoCoordinate(
            latitude = a.latitude + (b.latitude - a.latitude) * bestT,
            longitude = a.longitude + (b.longitude - a.longitude) * bestT
        )
        val bearing = if (CoordinateTransform.distanceMeters(a, b) >= 1.0) {
            CoordinateTransform.bearingDegrees(a, b)
        } else null
        return SegmentMatch(bestIdx, bestT, bestDist, proj, bearing)
    }

    private fun remainingDistance(step: NavStep, match: SegmentMatch): Double {
        if (step.polyline.size < 2 || match.segmentIndex >= step.polyline.lastIndex) {
            return step.distanceMeters
        }
        var total = 0.0
        val segLen = CoordinateTransform.distanceMeters(step.polyline[match.segmentIndex], step.polyline[match.segmentIndex + 1])
        total += segLen * (1.0 - match.t)
        for (i in (match.segmentIndex + 1) until step.polyline.lastIndex) {
            total += CoordinateTransform.distanceMeters(step.polyline[i], step.polyline[i + 1])
        }
        return total
    }

    private fun angularDeltaDegrees(a: Double, b: Double): Double {
        val diff = abs((a - b) % 360.0)
        return if (diff > 180.0) 360.0 - diff else diff
    }
}
