// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import com.zyfzsi.ninebotdash.core.hottheme.MiniJson
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test
import java.io.File

/**
 * 1:1 Android JUnit replay of all 3 cross-platform Ride V3 golden vectors:
 * - `Custom/test_vectors/v3_behavior_and_stops_vectors.json` (Phase 1A)
 * - `Custom/test_vectors/v3_power_energy_cost_vectors.json` (Phase 1B)
 * - `Custom/test_vectors/v3_splits_and_battery_vectors.json` (Phase 1C)
 */
class RideV3GoldenVectorsTest {

    private fun vectorsDirectory(): File {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").canonicalFile
        repeat(8) {
            val cur = dir ?: return@repeat
            val candidate = File(cur, "Custom/test_vectors")
            if (candidate.isDirectory) return candidate
            dir = cur.parentFile
        }
        error("Could not locate Custom/test_vectors starting from ${System.getProperty("user.dir")}")
    }

    private fun loadJson(filename: String): Map<String, Any?> {
        val file = File(vectorsDirectory(), filename)
        return MiniJson.parseObject(file.readText(Charsets.UTF_8))
    }

    @Suppress("UNCHECKED_CAST")
    private fun Map<String, Any?>.obj(key: String): Map<String, Any?> = this[key] as Map<String, Any?>

    @Suppress("UNCHECKED_CAST")
    private fun Map<String, Any?>.objOrNull(key: String): Map<String, Any?>? = this[key] as? Map<String, Any?>

    @Suppress("UNCHECKED_CAST")
    private fun Map<String, Any?>.arr(key: String): List<Map<String, Any?>> =
        (this[key] as List<Any?>).map { it as Map<String, Any?> }

    @Suppress("UNCHECKED_CAST")
    private fun Map<String, Any?>.dblArr(key: String): List<Double> =
        (this[key] as List<Any?>).map { (it as Number).toDouble() }

    private fun Map<String, Any?>.dbl(key: String): Double = (this[key] as Number).toDouble()
    private fun Map<String, Any?>.dblOrNull(key: String): Double? = (this[key] as Number?)?.toDouble()
    private fun Map<String, Any?>.int(key: String): Int = (this[key] as Number).toInt()
    private fun Map<String, Any?>.intOrNull(key: String): Int? = (this[key] as Number?)?.toInt()
    private fun Map<String, Any?>.bool(key: String): Boolean = this[key] as Boolean
    private fun Map<String, Any?>.str(key: String): String = this[key] as String
    private fun Map<String, Any?>.strOrNull(key: String): String? = this[key] as String?

    private fun assertOptionalDouble(
        label: String,
        expected: Double?,
        actual: Double?,
        tol: Double
    ) {
        if (expected == null) {
            assertNull("$label expected null, got $actual", actual)
        } else {
            assertNotNull("$label expected $expected, got null", actual)
            assertEquals(label, expected, actual!!, tol)
        }
    }

    private fun assertOptionalInt(label: String, expected: Int?, actual: Int?) {
        assertEquals(label, expected, actual)
    }

    private fun assertOptionalString(label: String, expected: String?, actual: String?) {
        assertEquals(label, expected, actual)
    }

    // MARK: - 1. Phase 1A: Behavior & Stops Golden Vectors

    @Test
    fun phase1ABehaviorAndStopsGoldenVectors() {
        val root = loadJson("v3_behavior_and_stops_vectors.json")
        val c = root.obj("constants")
        val thr = RideAnalyticsThresholds.DEFAULT

        assertEquals(c.dbl("maxContinuousGapSec"), thr.maxContinuousGapSec, 1e-9)
        assertEquals(c.dbl("movingSpeedThresholdKmh"), thr.movingSpeedThresholdKmh, 1e-9)
        assertEquals(c.dbl("enterStopSpeedKmh"), thr.enterStopSpeedKmh, 1e-9)
        assertEquals(c.dbl("exitStopSpeedKmh"), thr.exitStopSpeedKmh, 1e-9)
        assertEquals(c.dbl("minStopDurationSec"), thr.minStopDurationSec, 1e-9)
        assertEquals(c.dbl("exitStopMinDurationSec"), thr.exitStopMinDurationSec, 1e-9)
        assertEquals(c.dbl("exitStopMinDisplacementMeters"), thr.exitStopMinDisplacementMeters, 1e-9)
        assertEquals(c.dbl("defaultElectricityPricePerKwh"), thr.defaultElectricityPricePerKwh, 1e-9)
        assertEquals(c.dbl("defaultChargingEfficiency"), thr.defaultChargingEfficiency, 1e-9)

        val scenarios = root.arr("scenarios")
        assertEquals(10, scenarios.size)

        for (sc in scenarios) {
            val name = sc.str("name")
            val pts = sc.arr("points").map { p ->
                RideAnalyticsTrackPoint(
                    timestamp = p.dbl("t"),
                    latitude = p.dbl("lat"),
                    longitude = p.dbl("lon"),
                    speedKmh = p.dbl("speedKmh"),
                    gearRaw = p.intOrNull("gearRaw")
                )
            }
            val trip = RideAnalyticsTrip(
                summary = RideAnalyticsSummary(
                    id = name,
                    durationSec = sc.dbl("summaryDurationSec"),
                    distanceKm = sc.dbl("summaryDistanceKm"),
                    movingDurationSec = sc.dblOrNull("summaryMovingDurationSec")
                ),
                trackPoints = pts
            )

            val res = RideBehaviorAnalyzer.analyze(trip, thr)
            val exp = sc.obj("expected")

            assertEquals("$name validIntervalCount", exp.int("validIntervalCount"), res.validIntervalCount)
            assertEquals("$name gapCount", exp.int("gapCount"), res.gapCount)
            assertEquals("$name effectiveMovingDurationSec", exp.dbl("effectiveMovingDurationSec"), res.effectiveMovingDurationSec, 1e-4)
            assertEquals("$name effectiveStoppedDurationSec", exp.dbl("effectiveStoppedDurationSec"), res.effectiveStoppedDurationSec, 1e-4)
            assertEquals("$name unknownDurationSec", exp.dbl("unknownDurationSec"), res.unknownDurationSec, 1e-4)
            assertEquals("$name dataCoverageRatio", exp.dbl("dataCoverageRatio"), res.dataCoverageRatio, 1e-4)
            assertOptionalDouble("$name movingRatio", exp.dblOrNull("movingRatio"), res.movingRatio, 1e-4)
            assertEquals("$name confidence", exp.str("confidence"), res.confidence.rawValue)
            assertEquals("$name stopCount", exp.int("stopCount"), res.stopCount)
            assertEquals("$name totalConfirmedStopDurationSec", exp.dbl("totalConfirmedStopDurationSec"), res.totalConfirmedStopDurationSec, 1e-4)
            assertOptionalDouble("$name longestStopDurationSec", exp.dblOrNull("longestStopDurationSec"), res.longestStopDurationSec, 1e-4)

            if (exp.containsKey("longestContinuousRideDurationSec")) {
                assertEquals("$name longestContinuousRideDurationSec", exp.dbl("longestContinuousRideDurationSec"), res.longestContinuousRideDurationSec, 1e-4)
            }
            if (exp.containsKey("longestContinuousRideDistanceKm")) {
                assertEquals("$name longestContinuousRideDistanceKm", exp.dbl("longestContinuousRideDistanceKm"), res.longestContinuousRideDistanceKm, 1e-6)
            }
            if (exp.containsKey("stationaryZoneDurationSec")) {
                val statDur = res.speedZones.first { it.zone == RideSpeedZone.STATIONARY }.durationSec
                assertEquals("$name stationaryZoneDurationSec", exp.dbl("stationaryZoneDurationSec"), statDur, 1e-4)
            }

            assertOptionalDouble("$name speedP50Kmh", exp.dblOrNull("speedP50Kmh"), res.speedP50Kmh, 1e-4)
            assertOptionalDouble("$name speedP85Kmh", exp.dblOrNull("speedP85Kmh"), res.speedP85Kmh, 1e-4)
            assertOptionalDouble("$name speedP95Kmh", exp.dblOrNull("speedP95Kmh"), res.speedP95Kmh, 1e-4)
            assertEquals("$name gearCoverageRatio", exp.dbl("gearCoverageRatio"), res.gearCoverageRatio, 1e-4)

            val expGears = exp.obj("gearDurations")
            assertEquals("$name gear count", expGears.size, res.gearDistribution.size)
            for ((k, v) in expGears) {
                val g = k.toInt()
                val actualDur = res.gearDistribution.firstOrNull { it.gearRaw == g }?.durationSec
                assertNotNull("$name missing gear $g", actualDur)
                assertEquals("$name gear $g dur", (v as Number).toDouble(), actualDur!!, 1e-4)
            }
        }
    }

    // MARK: - 2. Phase 1B: Power, Energy & Electricity Cost Golden Vectors

    @Test
    fun phase1BPowerEnergyCostGoldenVectors() {
        val root = loadJson("v3_power_energy_cost_vectors.json")
        assertEquals(2, root.int("schemaVersion"))
        assertEquals("1B-2", root.str("batch"))

        val c = root.obj("constants")
        val cfg = RidePowerEnergyConfig.DEFAULT
        assertEquals(c.dbl("maxPowerGapSec"), cfg.maxPowerGapSec, 1e-9)
        assertEquals(c.dbl("powerDeadbandWatts"), cfg.powerDeadbandWatts, 1e-9)
        assertEquals(c.dbl("currentDeadbandAmps"), cfg.currentDeadbandAmps, 1e-9)
        assertEquals(c.dbl("highPowerThresholdWatts"), cfg.highPowerThresholdWatts, 1e-9)
        assertEquals(c.dblArr("sustainedPeakWindowsSec"), cfg.sustainedPeakWindowsSec)
        assertEquals(c.dbl("electricityPricePerKwh"), cfg.electricityPricePerKwh, 1e-9)
        assertEquals(c.dbl("chargingEfficiency"), cfg.chargingEfficiency, 1e-9)
        assertEquals(c.dbl("groupedEnergyMinCoverageRatio"), cfg.groupedEnergyMinCoverageRatio, 1e-9)
        assertEquals(c.dbl("minDistanceForEfficiencyKm"), cfg.minDistanceForEfficiencyKm, 1e-9)

        // 1B-1 Power scenarios
        val powerScenarios = root.arr("scenarios")
        assertEquals(6, powerScenarios.size)
        for (sc in powerScenarios) {
            val name = sc.str("name")
            val pts = sc.arr("points").map { p ->
                RideAnalyticsTrackPoint(
                    timestamp = p.dbl("t"),
                    powerWatts = p.dblOrNull("powerWatts"),
                    currentA = p.dblOrNull("currentA")
                )
            }
            val trip = RideAnalyticsTrip(
                summary = RideAnalyticsSummary(
                    id = name,
                    durationSec = sc.dbl("summaryDurationSec"),
                    distanceKm = sc.dbl("summaryDistanceKm")
                ),
                trackPoints = pts
            )
            val res = RidePowerAnalyzer.analyze(trip, cfg)
            val exp = sc.obj("expected")

            assertEquals("$name validPowerDurationSec", exp.dbl("validPowerDurationSec"), res.validPowerDurationSec, 1e-6)
            assertEquals("$name validPowerIntervalCount", exp.int("validPowerIntervalCount"), res.validPowerIntervalCount)
            assertEquals("$name powerGapCount", exp.int("powerGapCount"), res.powerGapCount)
            assertEquals("$name powerCoverageRatio", exp.dbl("powerCoverageRatio"), res.powerCoverageRatio, 1e-6)
            assertEquals("$name dischargeDurationSec", exp.dbl("dischargeDurationSec"), res.dischargeDurationSec, 1e-6)
            assertOptionalDouble("$name avgDischargePowerWatts", exp.dblOrNull("avgDischargePowerWatts"), res.avgDischargePowerWatts, 1e-6)
            assertOptionalDouble("$name avgNetPowerWatts", exp.dblOrNull("avgNetPowerWatts"), res.avgNetPowerWatts, 1e-6)
            assertOptionalDouble("$name peakDischargePowerWatts", exp.dblOrNull("peakDischargePowerWatts"), res.peakDischargePowerWatts, 1e-6)
            assertOptionalDouble("$name peakRegenPowerWatts", exp.dblOrNull("peakRegenPowerWatts"), res.peakRegenPowerWatts, 1e-6)
            assertEquals("$name highPowerDurationSec", exp.dbl("highPowerDurationSec"), res.highPowerDurationSec, 1e-6)
            assertOptionalDouble("$name highPowerRatio", exp.dblOrNull("highPowerRatio"), res.highPowerRatio, 1e-6)

            // 7 power zones must sum to validPowerDurationSec within 1e-9
            assertEquals("$name powerZones sum", res.validPowerDurationSec, res.powerZones.sumOf { it.durationSec }, 1e-9)
            val expZones = exp.obj("powerZones")
            for (z in res.powerZones) {
                assertEquals("$name zone ${z.zone.rawValue}", expZones.dbl(z.zone.rawValue), z.durationSec, 1e-6)
            }

            val expPeaks = exp.obj("sustainedPeaks")
            for (peak in res.sustainedPeaks) {
                val key = peak.windowSec.toInt().toString()
                val ep = expPeaks.obj(key)
                assertOptionalDouble("$name peak[$key] avg", ep.dblOrNull("averageWatts"), peak.averageWatts, 1e-6)
                assertOptionalDouble("$name peak[$key] start", ep.dblOrNull("startTimestamp"), peak.startTimestamp, 1e-6)
                assertOptionalDouble("$name peak[$key] end", ep.dblOrNull("endTimestamp"), peak.endTimestamp, 1e-6)
                assertOptionalString("$name peak[$key] reason", ep.strOrNull("unavailableReason"), peak.unavailableReason?.rawValue)
            }

            assertEquals("$name validCurrentDurationSec", exp.dbl("validCurrentDurationSec"), res.validCurrentDurationSec, 1e-6)
            assertEquals("$name dischargeCurrentDurationSec", exp.dbl("dischargeCurrentDurationSec"), res.dischargeCurrentDurationSec, 1e-6)
            assertOptionalDouble("$name avgDischargeCurrentA", exp.dblOrNull("avgDischargeCurrentA"), res.avgDischargeCurrentA, 1e-6)
            assertOptionalDouble("$name peakDischargeCurrentA", exp.dblOrNull("peakDischargeCurrentA"), res.peakDischargeCurrentA, 1e-6)
            assertOptionalString("$name unavailableReason", exp.strOrNull("unavailableReason"), res.unavailableReason?.rawValue)
        }

        // 1B-2 Energy & Cost scenarios
        val energyScenarios = root.arr("energyScenarios")
        assertEquals(5, energyScenarios.size)
        for (sc in energyScenarios) {
            val name = sc.str("name")
            val pts = sc.arr("points").map { p ->
                RideAnalyticsTrackPoint(
                    timestamp = p.dbl("t"),
                    speedKmh = p.dbl("speedKmh"),
                    powerWatts = p.dblOrNull("powerWatts"),
                    currentA = p.dblOrNull("currentA"),
                    gearRaw = p.intOrNull("gearRaw")
                )
            }
            val trip = RideAnalyticsTrip(
                summary = RideAnalyticsSummary(
                    id = name,
                    durationSec = sc.dbl("summaryDurationSec"),
                    distanceKm = sc.dbl("summaryDistanceKm"),
                    consumedWh = sc.dbl("summaryConsumedWh"),
                    regenWh = sc.dbl("summaryRegenWh"),
                    bmsConsumedAhDelta = sc.dblOrNull("summaryBmsConsumedAhDelta")
                ),
                trackPoints = pts
            )
            val report = RidePowerEnergyAnalyzer.analyze(trip, cfg, RideAnalyticsThresholds.DEFAULT)
            val e = report.energy
            val cost = report.electricityCost
            val exp = sc.obj("expected")

            assertOptionalString("$name basis", exp.strOrNull("basis"), e.basis?.rawValue)
            assertOptionalDouble("$name consumedWh", exp.dblOrNull("consumedWh"), e.consumedWh, 1e-6)
            assertOptionalDouble("$name regenWh", exp.dblOrNull("regenWh"), e.regenWh, 1e-6)
            assertOptionalDouble("$name netWh", exp.dblOrNull("netWh"), e.netWh, 1e-6)
            assertEquals("$name trackConsumedWh", exp.dbl("trackConsumedWh"), e.trackConsumedWh, 1e-6)
            assertEquals("$name trackRegenWh", exp.dbl("trackRegenWh"), e.trackRegenWh, 1e-6)
            assertOptionalDouble("$name whPerKm", exp.dblOrNull("whPerKm"), e.whPerKm, 1e-6)
            assertOptionalDouble("$name kwhPer100Km", exp.dblOrNull("kwhPer100Km"), e.kwhPer100Km, 1e-6)
            assertOptionalDouble("$name ahPerKm", exp.dblOrNull("ahPerKm"), e.ahPerKm, 1e-6)
            assertOptionalDouble("$name regenRatio", exp.dblOrNull("regenRatio"), e.regenRatio, 1e-6)
            assertOptionalDouble("$name regenEquivalentDistanceKm", exp.dblOrNull("regenEquivalentDistanceKm"), e.regenEquivalentDistanceKm, 1e-6)
            assertEquals("$name jointSpeedPowerCoverageRatio", exp.dbl("jointSpeedPowerCoverageRatio"), e.jointSpeedPowerCoverageRatio, 1e-6)
            assertOptionalDouble("$name movingConsumedWh", exp.dblOrNull("movingConsumedWh"), e.movingConsumedWh, 1e-6)
            assertOptionalDouble("$name movingRegenWh", exp.dblOrNull("movingRegenWh"), e.movingRegenWh, 1e-6)
            assertOptionalDouble("$name movingNetWh", exp.dblOrNull("movingNetWh"), e.movingNetWh, 1e-6)
            assertOptionalDouble("$name stoppedConsumedWh", exp.dblOrNull("stoppedConsumedWh"), e.stoppedConsumedWh, 1e-6)
            assertOptionalDouble("$name stoppedRegenWh", exp.dblOrNull("stoppedRegenWh"), e.stoppedRegenWh, 1e-6)
            assertOptionalDouble("$name stoppedNetWh", exp.dblOrNull("stoppedNetWh"), e.stoppedNetWh, 1e-6)
            assertOptionalString("$name groupedEnergyUnavailableReason", exp.strOrNull("groupedEnergyUnavailableReason"), e.groupedEnergyUnavailableReason?.rawValue)

            val expZoneConsumed = exp.obj("speedZoneConsumedWh")
            for ((zk, zv) in expZoneConsumed) {
                val stat = e.speedZoneEnergy.firstOrNull { it.zone.rawValue == zk }
                assertNotNull("$name missing speedZone $zk", stat)
                assertEquals("$name speedZone $zk consumedWh", (zv as Number).toDouble(), stat!!.consumedWh, 1e-6)
            }

            assertEquals("$name gearPowerCoverageRatio", exp.dbl("gearPowerCoverageRatio"), e.gearPowerCoverageRatio, 1e-6)
            val expGearConsumed = exp.obj("gearConsumedWh")
            for ((gk, gv) in expGearConsumed) {
                val stat = e.gearEnergy.firstOrNull { it.gearRaw == gk.toInt() }
                assertNotNull("$name missing gear $gk", stat)
                assertEquals("$name gear $gk consumedWh", (gv as Number).toDouble(), stat!!.consumedWh, 1e-6)
            }

            assertOptionalDouble("$name batterySideNetKwh", exp.dblOrNull("batterySideNetKwh"), cost.batterySideNetKwh, 1e-6)
            assertOptionalDouble("$name gridSideKwh", exp.dblOrNull("gridSideKwh"), cost.gridSideKwh, 1e-6)
            assertOptionalDouble("$name batterySideCost", exp.dblOrNull("batterySideCost"), cost.batterySideCost, 1e-6)
            assertOptionalDouble("$name gridSideCost", exp.dblOrNull("gridSideCost"), cost.gridSideCost, 1e-6)
            assertOptionalString("$name costUnavailableReason", exp.strOrNull("costUnavailableReason"), cost.unavailableReason?.rawValue)
            assertOptionalString("$name unavailableReason", exp.strOrNull("unavailableReason"), e.unavailableReason?.rawValue)
        }
    }

    // MARK: - 3. Phase 1C: Splits & Basic Battery Golden Vectors

    @Test
    fun phase1CSplitsAndBatteryGoldenVectors() {
        val root = loadJson("v3_splits_and_battery_vectors.json")
        assertEquals(1, root.int("schemaVersion"))
        assertEquals("1C-2", root.str("batch"))

        val c = root.obj("constants")
        val sCfgDefault = RideSplitConfig.DEFAULT
        val bCfgDefault = RideBatteryConfig.DEFAULT

        assertEquals(c.dblArr("splitLengthPresetsKm"), RideSplitLengthPreset.entries.map { it.km })
        assertEquals(c.dbl("defaultSplitLengthKm"), sCfgDefault.splitLengthKm, 1e-9)
        assertEquals(RideElevationAccumulator.DEFAULT_ELEVATION_HYSTERESIS_METERS, sCfgDefault.elevationHysteresisMeters, 1e-9)
        assertEquals(c.dbl("minCoverageRatio"), sCfgDefault.minCoverageRatio, 1e-9)
        assertEquals(c.dbl("minDistanceForEfficiencyKm"), sCfgDefault.minDistanceForEfficiencyKm, 1e-9)
        assertEquals(c.dbl("maxContinuousGapSec"), sCfgDefault.thresholds.maxContinuousGapSec, 1e-9)
        assertEquals(c.dbl("maxPowerGapSec"), sCfgDefault.powerEnergyConfig.maxPowerGapSec, 1e-9)
        assertEquals(c.dbl("powerDeadbandWatts"), sCfgDefault.powerEnergyConfig.powerDeadbandWatts, 1e-9)
        assertEquals(c.dbl("minValidVoltageV"), bCfgDefault.minValidVoltageV, 1e-9)
        assertEquals(c.dbl("maxValidVoltageV"), bCfgDefault.maxValidVoltageV, 1e-9)
        assertEquals(c.int("maxValidCellDeltaMv"), bCfgDefault.maxValidCellDeltaMv)
        assertEquals(c.dbl("minConfirmedCapacityAh"), bCfgDefault.minConfirmedCapacityAh, 1e-9)
        assertEquals(c.dbl("maxConfirmedCapacityAh"), bCfgDefault.maxConfirmedCapacityAh, 1e-9)
        assertEquals(c.dbl("maxTelemetryGapSec"), bCfgDefault.maxTelemetryGapSec, 1e-9)
        assertEquals(c.dbl("maxCurrentGapSec"), bCfgDefault.maxCurrentGapSec, 1e-9)
        assertEquals(c.dbl("currentDeadbandAmps"), bCfgDefault.currentDeadbandAmps, 1e-9)
        assertEquals("time_weighted_piecewise_linear_cdf", c.str("p95Method"))

        // 1C-1 Split scenarios
        val splitScenarios = root.arr("splitScenarios")
        assertEquals(8, splitScenarios.size)
        for (sc in splitScenarios) {
            val name = sc.str("name")
            val pts = sc.arr("points").map { p ->
                RideAnalyticsTrackPoint(
                    timestamp = p.dbl("t"),
                    altitudeMeters = p.dbl("altitudeMeters"),
                    speedKmh = p.dbl("speedKmh"),
                    powerWatts = p.dblOrNull("powerWatts"),
                    socPercent = p.intOrNull("socPercent")
                )
            }
            val trip = RideAnalyticsTrip(
                summary = RideAnalyticsSummary(id = name),
                trackPoints = pts
            )
            val report = RideSplitAnalyzer.analyze(
                trip,
                RideSplitConfig.create(
                    splitLengthKm = sc.dbl("splitLengthKm"),
                    elevationHysteresisMeters = c.dbl("elevationHysteresisMeters")
                )
            )
            val exp = sc.obj("expected")

            assertOptionalString("$name unavailableReason", exp.strOrNull("unavailableReason"), report.unavailableReason?.rawValue)
            val expSegs = exp.arr("segments")
            assertEquals("$name segment count", expSegs.size, report.segments.size)

            // Conservation checks
            val tc = report.totalsCheck
            assertEquals("$name dist conservation", tc.trackDistanceKm, tc.splitsDistanceKm, 1e-6)
            assertEquals("$name validDur conservation", tc.trackValidDurationSec, tc.splitsValidDurationSec, 1e-6)
            assertEquals("$name movingDur conservation", tc.trackMovingDurationSec, tc.splitsMovingDurationSec, 1e-6)
            assertEquals("$name stoppedDur conservation", tc.trackStoppedDurationSec, tc.splitsStoppedDurationSec, 1e-6)
            assertEquals("$name consumedWh conservation", tc.trackConsumedWh, tc.splitsConsumedWh, 1e-6)
            assertEquals("$name regenWh conservation", tc.trackRegenWh, tc.splitsRegenWh, 1e-6)
            assertEquals("$name elevGain conservation", tc.trackElevationGainMeters, tc.splitsElevationGainMeters, 1e-6)
            assertEquals("$name elevLoss conservation", tc.trackElevationLossMeters, tc.splitsElevationLossMeters, 1e-6)
            assertEquals("$name stopCount conservation", tc.trackStopCount, tc.splitsStopCount)

            for (i in expSegs.indices) {
                val es = expSegs[i]
                val seg = report.segments[i]
                val tag = "$name seg[${seg.index}]"
                assertEquals("$tag index", es.int("index"), seg.index)
                assertEquals("$tag actualDistanceKm", es.dbl("actualDistanceKm"), seg.actualDistanceKm, 1e-6)
                assertEquals("$tag isPartialTail", es.bool("isPartialTail"), seg.isPartialTail)
                assertEquals("$tag validDurationSec", es.dbl("validDurationSec"), seg.validDurationSec, 1e-6)
                assertEquals("$tag movingDurationSec", es.dbl("movingDurationSec"), seg.movingDurationSec, 1e-6)
                assertEquals("$tag stoppedDurationSec", es.dbl("stoppedDurationSec"), seg.stoppedDurationSec, 1e-6)
                assertOptionalDouble("$tag avgSpeedKmh", es.dblOrNull("avgSpeedKmh"), seg.avgSpeedKmh, 1e-6)
                assertEquals("$tag maxSpeedKmh", es.dbl("maxSpeedKmh"), seg.maxSpeedKmh, 1e-6)
                assertEquals("$tag powerCoverageRatio", es.dbl("powerCoverageRatio"), seg.powerCoverageRatio, 1e-6)
                assertOptionalDouble("$tag consumedWh", es.dblOrNull("consumedWh"), seg.consumedWh, 1e-6)
                assertOptionalDouble("$tag regenWh", es.dblOrNull("regenWh"), seg.regenWh, 1e-6)
                assertOptionalDouble("$tag netWh", es.dblOrNull("netWh"), seg.netWh, 1e-6)
                assertOptionalDouble("$tag whPerKm", es.dblOrNull("whPerKm"), seg.whPerKm, 1e-6)
                assertOptionalString("$tag powerUnavailableReason", es.strOrNull("powerUnavailableReason"), seg.powerUnavailableReason?.rawValue)
                assertOptionalString("$tag efficiencyUnavailableReason", es.strOrNull("efficiencyUnavailableReason"), seg.efficiencyUnavailableReason?.rawValue)
                assertOptionalDouble("$tag elevationGainMeters", es.dblOrNull("elevationGainMeters"), seg.elevationGainMeters, 1e-6)
                assertOptionalDouble("$tag elevationLossMeters", es.dblOrNull("elevationLossMeters"), seg.elevationLossMeters, 1e-6)
                assertOptionalString("$tag elevationUnavailableReason", es.strOrNull("elevationUnavailableReason"), seg.elevationUnavailableReason?.rawValue)
                assertEquals("$tag stopCount", es.int("stopCount"), seg.stopCount)
                assertOptionalInt("$tag startSocPercent", es.intOrNull("startSocPercent"), seg.startSocPercent)
                assertOptionalInt("$tag endSocPercent", es.intOrNull("endSocPercent"), seg.endSocPercent)
                assertOptionalInt("$tag socDeltaPercent", es.intOrNull("socDeltaPercent"), seg.socDeltaPercent)
            }

            // R1C1-01: cross-preset elevation hysteresis invariance across [0.5, 1.0, 2.0, 5.0] km
            if (name == "cross_preset_elevation_hysteresis_invariance") {
                for (preset in RideSplitLengthPreset.entries) {
                    val altReport = RideSplitAnalyzer.analyze(
                        trip,
                        RideSplitConfig.create(
                            splitLengthKm = preset.km,
                            elevationHysteresisMeters = c.dbl("elevationHysteresisMeters")
                        )
                    )
                    assertEquals("R1C1-01 preset=${preset.km} gain", 2.5, altReport.totalsCheck.trackElevationGainMeters, 1e-9)
                    assertEquals("R1C1-01 preset=${preset.km} loss", 2.5, altReport.totalsCheck.trackElevationLossMeters, 1e-9)
                    assertEquals("R1C1-01 preset=${preset.km} splitsGain", 2.5, altReport.totalsCheck.splitsElevationGainMeters, 1e-9)
                    assertEquals("R1C1-01 preset=${preset.km} splitsLoss", 2.5, altReport.totalsCheck.splitsElevationLossMeters, 1e-9)
                }
            }
        }

        // 1C-2 Battery scenarios
        val batteryScenarios = root.arr("batteryScenarios")
        assertEquals(10, batteryScenarios.size)
        for (sc in batteryScenarios) {
            val name = sc.str("name")
            val sumObj = sc.obj("summary")
            val pts = sc.arr("points").map { p ->
                RideAnalyticsTrackPoint(
                    timestamp = p.dbl("t"),
                    voltageV = p.dblOrNull("voltageV"),
                    cellDeltaMv = p.intOrNull("cellDeltaMv"),
                    currentA = p.dblOrNull("currentA")
                )
            }
            val trip = RideAnalyticsTrip(
                summary = RideAnalyticsSummary(
                    id = name,
                    durationSec = sumObj.dbl("durationSec"),
                    startVoltageV = sumObj.dblOrNull("startVoltageV"),
                    endVoltageV = sumObj.dblOrNull("endVoltageV"),
                    maxCellDeltaMv = sumObj.intOrNull("maxCellDeltaMv"),
                    peakDischargeCurrentA = sumObj.dblOrNull("peakDischargeCurrentA")
                ),
                trackPoints = pts
            )
            val bCfg = RideBatteryConfig.create(confirmedCapacityAh = sc.dblOrNull("confirmedCapacityAh"))
            val report = RideBatteryAnalyzer.analyze(trip, bCfg)
            val exp = sc.obj("expected")

            assertEquals("$name referenceDurationSec", exp.dbl("referenceDurationSec"), report.referenceDurationSec, 1e-6)

            val ev = exp.obj("voltage")
            val v = report.voltage
            assertOptionalString("$name v.basis", ev.strOrNull("basis"), v.basis?.rawValue)
            assertEquals("$name v.sampleCount", ev.int("sampleCount"), v.sampleCount)
            assertEquals("$name v.validDurationSec", ev.dbl("validDurationSec"), v.validDurationSec, 1e-6)
            assertEquals("$name v.coverageRatio", ev.dbl("coverageRatio"), v.coverageRatio, 1e-6)
            assertOptionalDouble("$name v.minVoltageV", ev.dblOrNull("minVoltageV"), v.minVoltageV, 1e-6)
            assertOptionalDouble("$name v.maxVoltageV", ev.dblOrNull("maxVoltageV"), v.maxVoltageV, 1e-6)
            assertOptionalDouble("$name v.voltageSpanV", ev.dblOrNull("voltageSpanV"), v.voltageSpanV, 1e-6)
            assertOptionalDouble("$name v.minVoltageTimestamp", ev.dblOrNull("minVoltageTimestamp"), v.minVoltageTimestamp, 1e-6)
            assertOptionalDouble("$name v.maxVoltageTimestamp", ev.dblOrNull("maxVoltageTimestamp"), v.maxVoltageTimestamp, 1e-6)
            assertOptionalDouble("$name v.avgVoltageV", ev.dblOrNull("avgVoltageV"), v.avgVoltageV, 1e-6)
            assertOptionalDouble("$name v.startVoltageV", ev.dblOrNull("startVoltageV"), v.startVoltageV, 1e-6)
            assertOptionalDouble("$name v.endVoltageV", ev.dblOrNull("endVoltageV"), v.endVoltageV, 1e-6)
            assertOptionalDouble("$name v.voltageDropV", ev.dblOrNull("voltageDropV"), v.voltageDropV, 1e-6)
            assertOptionalString("$name v.extremesUnavailableReason", ev.strOrNull("extremesUnavailableReason"), v.extremesUnavailableReason?.rawValue)
            assertOptionalString("$name v.avgUnavailableReason", ev.strOrNull("avgUnavailableReason"), v.avgUnavailableReason?.rawValue)
            assertOptionalString("$name v.voltageDropUnavailableReason", ev.strOrNull("voltageDropUnavailableReason"), v.voltageDropUnavailableReason?.rawValue)
            assertOptionalString("$name v.unavailableReason", ev.strOrNull("unavailableReason"), v.unavailableReason?.rawValue)

            val ed = exp.obj("cellDelta")
            val d = report.cellDelta
            assertOptionalString("$name d.basis", ed.strOrNull("basis"), d.basis?.rawValue)
            assertEquals("$name d.sampleCount", ed.int("sampleCount"), d.sampleCount)
            assertEquals("$name d.validDurationSec", ed.dbl("validDurationSec"), d.validDurationSec, 1e-6)
            assertEquals("$name d.coverageRatio", ed.dbl("coverageRatio"), d.coverageRatio, 1e-6)
            assertOptionalInt("$name d.minCellDeltaMv", ed.intOrNull("minCellDeltaMv"), d.minCellDeltaMv)
            assertOptionalInt("$name d.maxCellDeltaMv", ed.intOrNull("maxCellDeltaMv"), d.maxCellDeltaMv)
            assertOptionalDouble("$name d.maxCellDeltaTimestamp", ed.dblOrNull("maxCellDeltaTimestamp"), d.maxCellDeltaTimestamp, 1e-6)
            assertOptionalInt("$name d.summaryMaxCellDeltaMv", ed.intOrNull("summaryMaxCellDeltaMv"), d.summaryMaxCellDeltaMv)
            assertOptionalDouble("$name d.avgCellDeltaMv", ed.dblOrNull("avgCellDeltaMv"), d.avgCellDeltaMv, 1e-6)
            assertOptionalDouble("$name d.p95CellDeltaMv", ed.dblOrNull("p95CellDeltaMv"), d.p95CellDeltaMv, 1e-6)
            assertOptionalString("$name d.distributionUnavailableReason", ed.strOrNull("distributionUnavailableReason"), d.distributionUnavailableReason?.rawValue)
            assertOptionalString("$name d.unavailableReason", ed.strOrNull("unavailableReason"), d.unavailableReason?.rawValue)

            val ec = exp.obj("cRate")
            val cr = report.cRate
            assertOptionalDouble("$name cr.confirmedCapacityAh", ec.dblOrNull("confirmedCapacityAh"), cr.confirmedCapacityAh, 1e-6)
            assertOptionalString("$name cr.basis", ec.strOrNull("basis"), cr.basis?.rawValue)
            assertEquals("$name cr.validCurrentDurationSec", ec.dbl("validCurrentDurationSec"), cr.validCurrentDurationSec, 1e-6)
            assertEquals("$name cr.dischargeCurrentDurationSec", ec.dbl("dischargeCurrentDurationSec"), cr.dischargeCurrentDurationSec, 1e-6)
            assertEquals("$name cr.currentCoverageRatio", ec.dbl("currentCoverageRatio"), cr.currentCoverageRatio, 1e-6)
            assertOptionalDouble("$name cr.avgDischargeCurrentA", ec.dblOrNull("avgDischargeCurrentA"), cr.avgDischargeCurrentA, 1e-6)
            assertOptionalDouble("$name cr.peakDischargeCurrentA", ec.dblOrNull("peakDischargeCurrentA"), cr.peakDischargeCurrentA, 1e-6)
            assertOptionalDouble("$name cr.avgDischargeCRate", ec.dblOrNull("avgDischargeCRate"), cr.avgDischargeCRate, 1e-6)
            assertOptionalDouble("$name cr.peakDischargeCRate", ec.dblOrNull("peakDischargeCRate"), cr.peakDischargeCRate, 1e-6)
            assertOptionalString("$name cr.avgUnavailableReason", ec.strOrNull("avgUnavailableReason"), cr.avgUnavailableReason?.rawValue)
            assertOptionalString("$name cr.peakUnavailableReason", ec.strOrNull("peakUnavailableReason"), cr.peakUnavailableReason?.rawValue)
        }
    }
}
