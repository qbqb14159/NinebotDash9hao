// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import com.zyfzsi.ninebotdash.core.hottheme.MiniJson
import com.zyfzsi.ninebotdash.core.navigation.CyclingNavigationEngine
import com.zyfzsi.ninebotdash.core.navigation.NavigationGeoPoint
import com.zyfzsi.ninebotdash.core.navigation.NavigationHUDState
import com.zyfzsi.ninebotdash.core.navigation.NavigationManeuver
import com.zyfzsi.ninebotdash.core.navigation.NavigationPOI
import com.zyfzsi.ninebotdash.core.navigation.NavigationRoute
import com.zyfzsi.ninebotdash.core.navigation.NavigationRouteStep
import com.zyfzsi.ninebotdash.core.navigation.NavigationStatus
import com.zyfzsi.ninebotdash.core.navigation.NavigationTravelMode
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class NavigationEnergyPredictorTest {

    private fun resolveVectorFile(filename: String): File {
        val candidates = listOf(
            File("Custom/test_vectors/$filename"),
            File("../Custom/test_vectors/$filename"),
            File("../../Custom/test_vectors/$filename")
        )
        return candidates.firstOrNull { it.exists() }
            ?: error("Could not locate test vector file: $filename from ${File(".").absolutePath}")
    }

    @Test
    fun goldenVectorsNavigationEnergyPredictionParity() {
        val file = resolveVectorFile("navigation_energy_prediction_vectors.json")
        val root = MiniJson.parseObject(file.readText())
        val tol = (root["tolerance"] as Number).toDouble()

        @Suppress("UNCHECKED_CAST")
        val scenarios = root["scenarios"] as List<Map<String, Any?>>
        assertEquals(4, scenarios.size)

        for (sc in scenarios) {
            val name = sc["name"] as String
            @Suppress("UNCHECKED_CAST")
            val b = sc["battery"] as Map<String, Any?>
            @Suppress("UNCHECKED_CAST")
            val l = sc["liveEnergy"] as Map<String, Any?>
            @Suppress("UNCHECKED_CAST")
            val h = sc["baseline"] as Map<String, Any?>
            @Suppress("UNCHECKED_CAST")
            val t = sc["target"] as Map<String, Any?>
            @Suppress("UNCHECKED_CAST")
            val exp = sc["expected"] as Map<String, Any?>

            val battery = LiveBatteryEnergyInput(
                isDemoOrPreview = b["isDemoOrPreview"] as Boolean,
                bmsConnected = b["bmsConnected"] as Boolean,
                bmsIsFresh = b["bmsIsFresh"] as Boolean,
                bmsSocPercent = (b["bmsSocPercent"] as? Number)?.toInt(),
                bmsRemainingAh = (b["bmsRemainingAh"] as? Number)?.toDouble(),
                bmsDesignAh = (b["bmsDesignAh"] as? Number)?.toDouble(),
                bmsNominalVoltageV = (b["bmsNominalVoltageV"] as? Number)?.toDouble(),
                vehicleBleConnected = b["vehicleBleConnected"] as Boolean,
                vehicleSocPercent = (b["vehicleSocPercent"] as? Number)?.toInt(),
                activeDeviceUUID = b["activeDeviceUUID"] as? String,
                confirmedProfilePackWh = (b["confirmedProfilePackWh"] as? Number)?.toDouble()
            )
            val live = LiveEnergyConsumptionInput(
                rollingWhPerKm = (l["rollingWhPerKm"] as? Number)?.toDouble(),
                rollingWindowKm = (l["rollingWindowKm"] as Number).toDouble(),
                sessionDistanceKm = (l["sessionDistanceKm"] as Number).toDouble(),
                sessionConsumedWh = (l["sessionConsumedWh"] as Number).toDouble(),
                sessionRegenWh = (l["sessionRegenWh"] as Number).toDouble()
            )
            val baseline = HistoricalEnergyBaseline(
                scope = NavigationEnergyBaselineScope.fromRaw(h["scope"] as? String),
                weightedWhPerKm = (h["weightedWhPerKm"] as? Number)?.toDouble(),
                p25WhPerKm = (h["p25WhPerKm"] as? Number)?.toDouble(),
                p75WhPerKm = (h["p75WhPerKm"] as? Number)?.toDouble(),
                sampleTripCount = (h["sampleTripCount"] as Number).toInt(),
                sampleDistanceKm = (h["sampleDistanceKm"] as Number).toDouble(),
                historicalAvgSpeedKmh = (h["historicalAvgSpeedKmh"] as? Number)?.toDouble()
            )
            val target = NavigationRouteEnergyTarget(
                isNavigating = t["isNavigating"] as Boolean,
                isArrived = t["isArrived"] as Boolean,
                isRerouting = t["isRerouting"] as Boolean,
                isDemoRoute = t["isDemoRoute"] as Boolean,
                remainingDistanceMeters = (t["remainingDistanceMeters"] as Number).toDouble(),
                remainingDurationSeconds = (t["remainingDurationSeconds"] as? Number)?.toDouble(),
                routeTotalDistanceMeters = (t["routeTotalDistanceMeters"] as? Number)?.toDouble(),
                trafficLightsCount = (t["trafficLightsCount"] as? Number)?.toInt(),
                travelMode = NavigationTravelMode.fromRaw(t["travelMode"] as? String),
                usedLongDistanceFallback = t["usedLongDistanceFallback"] as Boolean
            )

            val res = NavigationEnergyPredictor.predict(battery, live, baseline, target)

            assertEquals("$name: isAvailable", exp["isAvailable"] as Boolean, res.isAvailable)
            assertEquals("$name: isArrived", exp["isArrived"] as Boolean, res.isArrived)
            assertEquals("$name: unavailableReason", exp["unavailableReason"] as? String, res.unavailableReason?.rawValue)
            assertEquals("$name: confidence", exp["confidence"] as? String, res.confidence?.rawValue)
            assertEquals("$name: batterySource", exp["batterySource"] as? String, res.batterySource?.rawValue)
            assertEquals("$name: liveBlendWeight", (exp["liveBlendWeight"] as Number).toDouble(), res.liveBlendWeight, tol)
            assertEquals("$name: routeAdjustmentFactor", (exp["routeAdjustmentFactor"] as Number).toDouble(), res.routeAdjustmentFactor, tol)
            assertEquals("$name: canReachDestination", exp["canReachDestination"] as Boolean, res.canReachDestination)
            assertEquals("$name: roundTripDistanceKm", (exp["roundTripDistanceKm"] as Number).toDouble(), res.roundTripDistanceKm, tol)
            assertEquals("$name: canCompleteRoundTrip", exp["canCompleteRoundTrip"] as Boolean, res.canCompleteRoundTrip)

            val expEff = (exp["effectiveWhPerKm"] as? Number)?.toDouble()
            if (expEff == null) assertNull(res.effectiveWhPerKm) else assertEquals("$name: effectiveWhPerKm", expEff, res.effectiveWhPerKm!!, tol)

            val expConsume = (exp["estimatedConsumptionWh"] as? Number)?.toDouble()
            if (expConsume == null) assertNull(res.estimatedConsumptionWh) else assertEquals("$name: estimatedConsumptionWh", expConsume, res.estimatedConsumptionWh!!, tol)

            val expArrSoc = (exp["arrivalSocPercent"] as? Number)?.toDouble()
            if (expArrSoc == null) assertNull(res.arrivalSocPercent) else assertEquals("$name: arrivalSocPercent", expArrSoc, res.arrivalSocPercent!!, tol)

            val expRtSoc = (exp["roundTripArrivalSocPercent"] as? Number)?.toDouble()
            if (expRtSoc == null) assertNull(res.roundTripArrivalSocPercent) else assertEquals("$name: roundTripArrivalSocPercent", expRtSoc, res.roundTripArrivalSocPercent!!, tol)
        }
    }

    @Test
    fun nav11AndNav13_contradictoryBmsAndZeroSocConservativeGuard() {
        val baseline = HistoricalEnergyBaseline(
            scope = NavigationEnergyBaselineScope.EXACT_UUID,
            weightedWhPerKm = 30.0,
            p25WhPerKm = 28.0,
            p75WhPerKm = 32.0,
            sampleTripCount = 4,
            sampleDistanceKm = 20.0
        )
        val target = NavigationRouteEnergyTarget(
            isNavigating = true,
            remainingDistanceMeters = 5000.0,
            routeTotalDistanceMeters = 10000.0
        )

        // NAV-13: 0% BMS SOC paired with positive Ah (even 2Ah/50Ah) MUST reject as contradictory, never use Ah or BLE
        val contradictoryZeroSoc = LiveBatteryEnergyInput(
            bmsConnected = true,
            bmsIsFresh = true,
            bmsSocPercent = 0,
            bmsRemainingAh = 2.0,
            bmsDesignAh = 50.0,
            bmsNominalVoltageV = 72.0,
            vehicleBleConnected = true,
            vehicleSocPercent = 85,
            vehicleConfirmedProfilePackWh = 3600.0
        )
        val predContradict = NavigationEnergyPredictor.predict(
            contradictoryZeroSoc,
            LiveEnergyConsumptionInput(),
            baseline,
            target
        )
        assertFalse(predContradict.isAvailable)
        assertEquals(NavigationEnergyUnavailableReason.NO_BATTERY_TELEMETRY, predContradict.unavailableReason)

        // NAV-13: Valid 0% BMS SOC with 0 Ah MUST NOT fall back to optimistic vehicle BLE 85%
        val validZeroSoc = LiveBatteryEnergyInput(
            bmsConnected = true,
            bmsIsFresh = true,
            bmsSocPercent = 0,
            bmsRemainingAh = 0.0,
            bmsDesignAh = 50.0,
            bmsNominalVoltageV = 72.0,
            vehicleBleConnected = true,
            vehicleSocPercent = 85,
            vehicleConfirmedProfilePackWh = 3600.0
        )
        val predZero = NavigationEnergyPredictor.predict(validZeroSoc, LiveEnergyConsumptionInput(), baseline, target)
        assertTrue(predZero.isAvailable)
        assertEquals(NavigationEnergyBatterySource.YANYANG_BMS_AH, predZero.batterySource)
        assertEquals(0.0, predZero.currentSocPercent!!, 1e-6)
        assertFalse(predZero.canReachDestination)

        // NAV-11B: Valid 0% BMS SOC without known pack capacity MUST degrade conservatively, never fall back to BLE
        val zeroSocNoCap = LiveBatteryEnergyInput(
            bmsConnected = true,
            bmsIsFresh = true,
            bmsSocPercent = 0,
            vehicleBleConnected = true,
            vehicleSocPercent = 85,
            vehicleConfirmedProfilePackWh = 3600.0
        )
        val predZeroNoCap = NavigationEnergyPredictor.predict(zeroSocNoCap, LiveEnergyConsumptionInput(), baseline, target)
        assertFalse(predZeroNoCap.isAvailable)
        assertEquals(NavigationEnergyUnavailableReason.MISSING_BATTERY_CAPACITY, predZeroNoCap.unavailableReason)
    }

    @Test
    fun nav04AndNav07AndNav09AndNav10_overlayReadOnlyDuringReroutingAndSharedSourceCacheKey() {
        GlobalNavigationEnergyOverlay.resetNavigationSessionBaseline()
        GlobalNavigationEnergyOverlay.isEnabled = true
        GlobalNavigationEnergyOverlay.cachedBaseline = HistoricalEnergyBaseline(
            scope = NavigationEnergyBaselineScope.EXACT_UUID,
            weightedWhPerKm = 30.0,
            p25WhPerKm = 28.0,
            p75WhPerKm = 32.0,
            sampleTripCount = 4,
            sampleDistanceKm = 25.0
        )
        GlobalNavigationEnergyOverlay.beginNavigationSession(
            sessionID = 10L,
            destinationName = "陆家嘴",
            initialTotalDistanceMeters = 10_000.0
        )

        val overlay = NavigationEnergyOverlayState()
        val batBms = LiveBatteryEnergyInput(
            bmsConnected = true,
            bmsIsFresh = true,
            bmsSocPercent = 80,
            bmsRemainingAh = 40.0,
            bmsDesignAh = 50.0,
            bmsNominalVoltageV = 72.0,
            vehicleBleConnected = true,
            vehicleSocPercent = 50,
            vehicleConfirmedProfilePackWh = 3600.0
        )
        val reroutingHud = NavigationHUDState(
            status = NavigationStatus.REROUTING,
            destinationName = "陆家嘴",
            remainingDistanceMeters = 6000.0,
            routeProgress = 0.4
        )

        // NAV-10: In-flight REROUTING frame MUST NOT mutate GlobalNavigationEnergyOverlay.hasRerouted
        val predDuringReroute = overlay.evaluatePrediction(reroutingHud, batBms, LiveEnergyConsumptionInput(), 100.0)
        assertNotNull(predDuringReroute)
        assertFalse(GlobalNavigationEnergyOverlay.hasRerouted)
        assertEquals(NavigationRoundTripMode.EXACT_INITIAL_ROUTE, predDuringReroute!!.roundTripMode)

        // Once reroute commits via markRerouted, initial distance is preserved and mode flips to reroutedOriginalBaselineEstimate
        GlobalNavigationEnergyOverlay.markRerouted(sessionID = 10L, newRouteTotalDistanceMeters = 14_000.0)
        assertTrue(GlobalNavigationEnergyOverlay.hasRerouted)
        assertEquals(10_000.0, GlobalNavigationEnergyOverlay.initialRouteTotalDistanceMeters!!, 1e-6)
        val navHud = reroutingHud.copy(status = NavigationStatus.NAVIGATING, remainingDistanceMeters = 8000.0)
        val predAfterReroute = overlay.evaluatePrediction(navHud, batBms, LiveEnergyConsumptionInput(), 105.0)!!
        assertEquals(NavigationRoundTripMode.REROUTED_ORIGINAL_BASELINE_ESTIMATE, predAfterReroute.roundTripMode)
        assertEquals(18.0, predAfterReroute.roundTripDistanceKm, 1e-4)

        // NAV-09: Battery source fallback invalidates cache immediately (even within 2s throttle window)
        val batBleFallback = batBms.copy(bmsIsFresh = false)
        val predFallback = overlay.evaluatePrediction(navHud, batBleFallback, LiveEnergyConsumptionInput(), 105.5)!!
        assertEquals(NavigationEnergyBatterySource.VEHICLE_BLE_SOC, predFallback.batterySource)
        assertEquals(50.0, predFallback.currentSocPercent!!, 1e-6)

        GlobalNavigationEnergyOverlay.resetNavigationSessionBaseline()
    }

    @Test
    fun nav12AndNav15AndNav18_coordinatorSessionIsolationAndEngineHudRestoration() {
        val poiA = NavigationPOI("a", "目的地A", "路A", "浦东", NavigationGeoPoint(31.23, 121.47))
        val poiB = NavigationPOI("b", "目的地B", "路B", "浦东", NavigationGeoPoint(31.24, 121.48))
        val poiC = NavigationPOI("c", "目的地C", "路C", "浦东", NavigationGeoPoint(31.25, 121.49))

        val coord = NavigationRouteSessionCoordinator()
        val reqA = coord.beginRouteRequest(poiA)
        val sessionA = coord.commitNewSession(reqA.requestID)
        assertNotNull(sessionA)
        assertEquals(poiA, coord.activeDestination)

        // NAV-15: A -> B (cancelled) -> C (failed) must preserve A and NEVER restore uncommitted B
        val reqB = coord.beginRouteRequest(poiB)
        val reqC = coord.beginRouteRequest(poiC)
        val outB = coord.failOrCancelRouteRequest(reqB.requestID)
        assertFalse(outB.isCurrentRequest)
        assertEquals(poiA, coord.activeDestination)

        val outC = coord.failOrCancelRouteRequest(reqC.requestID)
        assertTrue(outC.isCurrentRequest)
        assertTrue(outC.hasActiveSession)
        assertEquals(poiA, outC.activeDestination)
        assertEquals(sessionA, coord.activeSessionID)
        assertNull(coord.planningDestination)

        // NAV-18: CyclingNavigationEngine restores real progressed remaining distance after planning failure
        val engine = CyclingNavigationEngine()
        val route = NavigationRoute(
            travelMode = NavigationTravelMode.ELECTROBIKE,
            origin = NavigationGeoPoint(31.2300, 121.4700),
            destination = NavigationGeoPoint(31.2390, 121.4700),
            destinationName = "目的地A",
            totalDistanceMeters = 1000.0,
            totalDurationSeconds = 200.0,
            steps = listOf(
                NavigationRouteStep(
                    instruction = "向北直行",
                    roadName = "世纪大道",
                    orientation = "北",
                    distanceMeters = 1000.0,
                    durationSeconds = 200.0,
                    maneuver = NavigationManeuver.STRAIGHT,
                    rawAction = "直行",
                    polyline = listOf(
                        NavigationGeoPoint(31.2300, 121.4700),
                        NavigationGeoPoint(31.2345, 121.4700),
                        NavigationGeoPoint(31.2390, 121.4700)
                    )
                )
            )
        )
        engine.startRoute(route, uptime = 10.0)
        // Advance rider ~500m north (convert roughly via GCJ/WGS close match; feed route midpoint)
        // Use simple update at midpoint so matchedCumulativeMeters advances well past 0
        val midWgs = NavigationGeoPoint(31.2365, 121.4655) // near GCJ (31.2345, 121.4700) in Shanghai
        val out1 = engine.update(midWgs, gpsAccuracyMeters = 5.0, headingDegrees = 0.0, speedKmh = 20.0, uptime = 20.0)
        assertTrue("Route progress must advance", out1.hudState.routeProgress > 0.1)

        engine.markPlanning("目的地C", NavigationTravelMode.ELECTROBIKE)
        engine.markPlanningFailed()
        val restored = engine.currentActiveNavigationHUDState()
        assertNotNull(restored)
        assertEquals(NavigationStatus.NAVIGATING, restored!!.status)
        assertEquals("目的地A", restored.destinationName)
        assertTrue(
            "Restored remaining distance (${restored.remainingDistanceMeters}) must reflect real progress, not reset to 1000m",
            restored.remainingDistanceMeters < 950.0
        )

        val resolved = NavigationRouteSessionCoordinator.resolveHUDStateAfterPlanningEnded(
            outcome = outC,
            engineRestoredHUD = restored,
            fallbackMode = NavigationTravelMode.ELECTROBIKE,
            isCancellation = false
        )
        assertEquals(restored, resolved)
    }
}
