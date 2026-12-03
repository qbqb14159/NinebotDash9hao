package com.ninebotfighterhud.app.core.navigation

import android.graphics.Bitmap
import com.ninebotfighterhud.app.core.models.CyclingRouteMode
import com.ninebotfighterhud.app.core.models.GeoCoordinate
import com.ninebotfighterhud.app.core.models.ManeuverType
import com.ninebotfighterhud.app.core.models.NavHUDState
import com.ninebotfighterhud.app.core.models.NavRoute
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

    fun startNavigation(route: NavRoute) {
        activeRoute = route
        currentStepIndex = 0
        offRouteSince = null
        arrivedSinceUptime = null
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
            mapMetersPerPixel = hudState.mapMetersPerPixel
        )
    }

    fun stopNavigation() {
        activeRoute = null
        currentStepIndex = 0
        offRouteSince = null
        arrivedSinceUptime = null
        hudState = NavHUDState.freeCruise()
    }

    fun updateMapSnapshot(bitmap: Bitmap?, centerGCJ02: GeoCoordinate?, metersPerPixel: Double, isWeakNetwork: Boolean) {
        hudState = hudState.copy(
            mapSnapshotBitmap = bitmap,
            mapCenterGCJ02 = centerGCJ02,
            mapMetersPerPixel = metersPerPixel,
            isWeakNetwork = isWeakNetwork
        )
    }

    fun updateLocation(
        wgs84: GeoCoordinate,
        speedKmh: Double,
        uptime: Double,
        alreadyGCJ02: Boolean = false
    ): RerouteTrigger? {
        val gcj = if (alreadyGCJ02) wgs84 else CoordinateTransform.wgs84ToGCJ02(wgs84)
        hudState = hudState.copy(currentLocationGCJ02 = gcj)

        val route = activeRoute
        if (route == null || route.steps.isEmpty()) {
            hudState = hudState.copy(isNavigating = false, maneuver = ManeuverType.FREE_CRUISE)
            return null
        }

        val distToDest = CoordinateTransform.distanceMeters(gcj, route.destination)
        if (distToDest <= 25.0) {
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
                actionText = "到达终点",
                remainingDistanceMeters = distToDest,
                remainingDurationSeconds = 0.0,
                isOffRoute = false
            )
            return null
        } else {
            arrivedSinceUptime = null
        }

        val searchUpper = min(route.steps.lastIndex, currentStepIndex + 5)
        var bestStep = currentStepIndex
        var bestSegIndex = 0
        var bestT = 0.0
        var bestDistance = Double.MAX_VALUE

        for (sIdx in currentStepIndex..searchUpper) {
            val poly = route.steps[sIdx].polyline
            if (poly.size < 2) continue
            for (i in 0 until poly.lastIndex) {
                val (dist, t) = CoordinateTransform.distanceToSegment(gcj, poly[i], poly[i + 1])
                if (dist < bestDistance) {
                    bestDistance = dist
                    bestStep = sIdx
                    bestSegIndex = i
                    bestT = t
                }
            }
        }

        if (bestStep > currentStepIndex) currentStepIndex = bestStep

        val step = route.steps[currentStepIndex]
        var remainingInStep = 0.0
        if (step.polyline.size >= 2 && bestSegIndex < step.polyline.lastIndex) {
            val segLen = CoordinateTransform.distanceMeters(step.polyline[bestSegIndex], step.polyline[bestSegIndex + 1])
            remainingInStep += segLen * (1.0 - bestT)
            for (i in (bestSegIndex + 1) until step.polyline.lastIndex) {
                remainingInStep += CoordinateTransform.distanceMeters(step.polyline[i], step.polyline[i + 1])
            }
        } else {
            remainingInStep = step.distanceMeters
        }

        var futureDistance = 0.0
        var futureDuration = 0.0
        for (idx in (currentStepIndex + 1) until route.steps.size) {
            futureDistance += route.steps[idx].distanceMeters
            futureDuration += route.steps[idx].durationSeconds
        }
        val totalRemaining = max(0.0, remainingInStep + futureDistance)
        val speedMps = max(speedKmh / 3.6, 5.0)
        val etaSec = max(30.0, (remainingInStep / speedMps) + futureDuration)

        val upcoming = mutableListOf(gcj)
        if (bestSegIndex + 1 < step.polyline.size) {
            upcoming.addAll(step.polyline.subList(bestSegIndex + 1, step.polyline.size))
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
        if (bestDistance < Double.MAX_VALUE && bestDistance > offRouteThresholdMeters) {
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
            upcomingPolylineGCJ02 = upcoming.take(80)
        )
        return reroute
    }
}
