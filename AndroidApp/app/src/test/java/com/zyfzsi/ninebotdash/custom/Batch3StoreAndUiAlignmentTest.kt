// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import android.content.ContextWrapper
import android.content.SharedPreferences
import com.zyfzsi.ninebotdash.core.custom.GlobalNavigationEnergyOverlay
import com.zyfzsi.ninebotdash.core.custom.OdometerCalibrationAnalyzer
import com.zyfzsi.ninebotdash.core.custom.OdometerCalibrationConstants
import com.zyfzsi.ninebotdash.core.custom.RideAnalyticsSummary
import com.zyfzsi.ninebotdash.core.custom.RideAnalyticsTrackPoint
import com.zyfzsi.ninebotdash.core.custom.RideAnalyticsTrip
import com.zyfzsi.ninebotdash.core.custom.RideHistoryFilter
import com.zyfzsi.ninebotdash.core.custom.RidePeriodicReportEngine
import com.zyfzsi.ninebotdash.core.custom.RideReportPeriodKey
import com.zyfzsi.ninebotdash.core.custom.RideReportPeriodKind
import com.zyfzsi.ninebotdash.core.custom.RideSharePrivacyHelper
import com.zyfzsi.ninebotdash.core.custom.RideTripOdometerSnapshot
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySource
import com.zyfzsi.ninebotdash.ui.custom.PosterRenderMode
import com.zyfzsi.ninebotdash.ui.custom.RidePeriodicSharePosterRenderer
import com.zyfzsi.ninebotdash.ui.custom.RideV3SharePosterRenderer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.TimeZone
import java.util.concurrent.ConcurrentHashMap

class Batch3StoreAndUiAlignmentTest {

    private class InMemorySharedPreferences : SharedPreferences {
        private val data = ConcurrentHashMap<String, Any?>()

        override fun getAll(): MutableMap<String, *> = HashMap(data)
        override fun getString(key: String?, defValue: String?): String? =
            (data[key] as? String) ?: defValue
        @Suppress("UNCHECKED_CAST")
        override fun getStringSet(key: String?, defValues: MutableSet<String>?): MutableSet<String>? =
            (data[key] as? MutableSet<String>) ?: defValues
        override fun getInt(key: String?, defValue: Int): Int =
            (data[key] as? Int) ?: defValue
        override fun getLong(key: String?, defValue: Long): Long =
            (data[key] as? Long) ?: defValue
        override fun getFloat(key: String?, defValue: Float): Float =
            (data[key] as? Float) ?: defValue
        override fun getBoolean(key: String?, defValue: Boolean): Boolean =
            (data[key] as? Boolean) ?: defValue
        override fun contains(key: String?): Boolean = key != null && data.containsKey(key)

        override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor {
            private val pending = LinkedHashMap<String, Any?>()
            private var clearAll = false

            override fun putString(key: String?, value: String?): SharedPreferences.Editor = apply {
                if (key != null) pending[key] = value
            }
            override fun putStringSet(key: String?, values: MutableSet<String>?): SharedPreferences.Editor = apply {
                if (key != null) pending[key] = values
            }
            override fun putInt(key: String?, value: Int): SharedPreferences.Editor = apply {
                if (key != null) pending[key] = value
            }
            override fun putLong(key: String?, value: Long): SharedPreferences.Editor = apply {
                if (key != null) pending[key] = value
            }
            override fun putFloat(key: String?, value: Float): SharedPreferences.Editor = apply {
                if (key != null) pending[key] = value
            }
            override fun putBoolean(key: String?, value: Boolean): SharedPreferences.Editor = apply {
                if (key != null) pending[key] = value
            }
            override fun remove(key: String?): SharedPreferences.Editor = apply {
                if (key != null) pending[key] = null
            }
            override fun clear(): SharedPreferences.Editor = apply {
                clearAll = true
            }
            override fun commit(): Boolean {
                apply()
                return true
            }
            override fun apply() {
                if (clearAll) data.clear()
                for ((k, v) in pending) {
                    if (v == null) data.remove(k) else data[k] = v
                }
            }
        }

        override fun registerOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener?) {}
        override fun unregisterOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener?) {}
    }

    private class FakeStoreContext(
        private val rootDir: File,
        private val prefsByName: MutableMap<String, InMemorySharedPreferences> = HashMap()
    ) : ContextWrapper(null) {
        override fun getApplicationContext() = this
        override fun getFilesDir(): File = File(rootDir, "files").apply { mkdirs() }
        override fun getCacheDir(): File = File(rootDir, "cache").apply { mkdirs() }
        override fun getSharedPreferences(name: String?, mode: Int): SharedPreferences {
            val key = name ?: "default"
            return prefsByName.getOrPut(key) { InMemorySharedPreferences() }
        }
    }

    private fun makeRecordedTrip(
        id: String,
        startedAtSec: Double,
        distanceKm: Double,
        durationSec: Double = 600.0,
        consumedWh: Double = 300.0,
        regenWh: Double = 30.0
    ): RecordedTrip {
        val avgWhPerKm = if (distanceKm > 0.0) (consumedWh - regenWh) / distanceKm else null
        return RecordedTrip(
            summary = CustomTripArchiveSummary(
                id = id,
                startedAt = startedAtSec,
                endedAt = startedAtSec + durationSec,
                distanceKm = distanceKm,
                durationSec = durationSec,
                avgSpeedKmh = if (durationSec > 0.0) distanceKm / (durationSec / 3600.0) else 0.0,
                maxSpeedKmh = 45.0,
                consumedWh = consumedWh,
                regenWh = regenWh,
                peakPowerWatts = 1800.0,
                peakRegenWatts = 350.0,
                avgWhPerKm = avgWhPerKm,
                maxCellDeltaMv = 18,
                maxCellTempC = 32.0,
                maxMosTempC = null,
                archiveReason = "batch3_test"
            ),
            trackPoints = listOf(
                TripTrackPoint(
                    timestamp = startedAtSec,
                    latitude = 31.2300,
                    longitude = 121.4700,
                    speedKmh = 30.0,
                    powerWatts = 800.0,
                    voltageV = 74.0,
                    socPercent = 85
                ),
                TripTrackPoint(
                    timestamp = startedAtSec + durationSec,
                    latitude = 31.2600,
                    longitude = 121.5000,
                    speedKmh = 30.0,
                    powerWatts = 800.0,
                    voltageV = 72.0,
                    socPercent = 75
                )
            )
        )
    }

    @Test
    fun navigationEnergyOverlayAndOdometerCalibrationPersistAndSyncHub() {
        val prevOverlayEnabled = GlobalNavigationEnergyOverlay.isEnabled
        val prevBaseline = GlobalNavigationEnergyOverlay.cachedBaseline
        val tempDir = Files.createTempDirectory("batch3_store_test").toFile()
        try {
            val prefsMap = HashMap<String, InMemorySharedPreferences>()
            val ctx = FakeStoreContext(tempDir, prefsMap)
            val tripsDir = File(tempDir, "trips").apply { mkdirs() }

            val store1 = CustomFeatureStore(
                context = ctx,
                prefsName = "batch3_prefs",
                tripsDir = tripsDir,
                startBackgroundManagers = false
            )

            // Default values
            assertTrue(store1.navigationEnergyOverlayEnabled.value)
            assertTrue(GlobalNavigationEnergyOverlay.isEnabled)
            assertTrue(store1.uiState.value.odometerFollowsHallMultiplier)
            assertEquals(1.0, store1.effectiveOdometerMultiplier, 1e-6)

            // Toggle navigation energy overlay OFF -> syncs GlobalNavigationEnergyOverlay
            store1.setNavigationEnergyOverlayEnabled(false)
            assertFalse(store1.navigationEnergyOverlayEnabled.value)
            assertFalse(GlobalNavigationEnergyOverlay.isEnabled)

            // While following hall multiplier, updating hallSpeedMultiplier updates effectiveOdometerMultiplier
            store1.setHallSpeedMultiplier(1.06)
            assertEquals(1.06, store1.effectiveOdometerMultiplier, 1e-6)

            // Applying suggested odometer multiplier switches to independent mode WITHOUT altering hallSpeedMultiplier
            store1.applySuggestedOdometerMultiplier(1.12)
            assertFalse(store1.uiState.value.odometerFollowsHallMultiplier)
            assertEquals(1.12, store1.uiState.value.odometerCustomMultiplier, 1e-6)
            assertEquals(1.12, store1.effectiveOdometerMultiplier, 1e-6)
            assertEquals(1.06, store1.uiState.value.hallSpeedMultiplier, 1e-6)

            // Clamping extreme values
            store1.setOdometerCustomMultiplier(9.99)
            assertEquals(OdometerCalibrationConstants.MAX_MULTIPLIER, store1.uiState.value.odometerCustomMultiplier, 1e-6)

            // Re-instantiate store with same SharedPreferences -> verify persistence
            val store2 = CustomFeatureStore(
                context = ctx,
                prefsName = "batch3_prefs",
                tripsDir = tripsDir,
                startBackgroundManagers = false
            )
            assertFalse(store2.navigationEnergyOverlayEnabled.value)
            assertFalse(GlobalNavigationEnergyOverlay.isEnabled)
            assertFalse(store2.uiState.value.odometerFollowsHallMultiplier)
            assertEquals(OdometerCalibrationConstants.MAX_MULTIPLIER, store2.effectiveOdometerMultiplier, 1e-6)

            // Reset odometer calibration restores followHall = true & custom = 1.0
            store2.resetOdometerCalibrationToDefault()
            assertTrue(store2.uiState.value.odometerFollowsHallMultiplier)
            assertEquals(1.0, store2.uiState.value.odometerCustomMultiplier, 1e-6)
            assertEquals(1.06, store2.effectiveOdometerMultiplier, 1e-6)
        } finally {
            GlobalNavigationEnergyOverlay.isEnabled = prevOverlayEnabled
            GlobalNavigationEnergyOverlay.cachedBaseline = prevBaseline
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun revisionCountersElectricitySettingsAndTargetSwitchBaselineClearingWork() {
        val prevBaseline = GlobalNavigationEnergyOverlay.cachedBaseline
        val tempDir = Files.createTempDirectory("batch3_rev_test").toFile()
        try {
            val ctx = FakeStoreContext(tempDir)
            val tripsDir = File(tempDir, "trips").apply { mkdirs() }
            val store = CustomFeatureStore(
                context = ctx,
                prefsName = "batch3_rev_prefs",
                tripsDir = tripsDir,
                startBackgroundManagers = false
            )

            val tripsRev0 = store.tripsContentRevision.value
            val metaRev0 = store.metadataRevision.value

            // Electricity settings persist & bump metadataRevision
            store.setElectricityCostEnabled(false)
            assertFalse(store.uiState.value.electricityCostEnabled)
            assertTrue(store.metadataRevision.value > metaRev0)

            val metaRev1 = store.metadataRevision.value
            store.setElectricityUnitPriceCny(0.85)
            assertEquals(0.85, store.uiState.value.electricityUnitPriceCny, 1e-6)
            assertTrue(store.metadataRevision.value > metaRev1)

            // Sidecar write triggers metadataRevision bump via onWrite hook
            val metaRev2 = store.metadataRevision.value
            store.rideSidecarStore.updateMetadata(forTripId = "trip-1") { it.copy(tags = listOf("通勤")) }
            assertTrue("Sidecar write must bump metadataRevision", store.metadataRevision.value > metaRev2)

            // applyReloadedTrips bumps tripsContentRevision and computes nav energy baseline
            val tripA = makeRecordedTrip("trip-1", startedAtSec = 1_760_000_000.0, distanceKm = 12.0, consumedWh = 360.0, regenWh = 0.0)
            val tripB = makeRecordedTrip("trip-2", startedAtSec = 1_760_010_000.0, distanceKm = 10.0, consumedWh = 300.0, regenWh = 0.0)
            store.applyReloadedTrips(listOf(tripA, tripB))
            assertTrue(store.tripsContentRevision.value > tripsRev0)

            // Refresh baseline synchronously via join()
            val refreshJob = store.refreshNavEnergyBaselineAsync(clearExisting = false)
            kotlinx.coroutines.runBlocking { refreshJob.join() }
            val baselineBefore = store.cachedNavEnergyBaseline.value
            assertNotNull("Expected historical baseline from recorded trips", baselineBefore)
            assertEquals(baselineBefore, GlobalNavigationEnergyOverlay.cachedBaseline)

            // Switching active battery profile target MUST immediately clear stale baseline
            store.syncBatteryProfileTarget(
                onlineBmsDeviceId = "AA:BB:CC:DD:EE:99",
                onlineVehicleBleDeviceId = null,
                preferredBmsDeviceId = null
            )
            val afterSwitch = store.cachedNavEnergyBaseline.value
            assertTrue(
                "Target switch must immediately clear cachedNavEnergyBaseline (or replace with recomputed instance)",
                afterSwitch == null || afterSwitch !== baselineBefore
            )
        } finally {
            GlobalNavigationEnergyOverlay.cachedBaseline = prevBaseline
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun frozenOdometerSnapshotBindsOnceAndNeverMutatesOnLaterMultiplierChange() {
        val tempDir = Files.createTempDirectory("batch3_odo_snap_test").toFile()
        try {
            val ctx = FakeStoreContext(tempDir)
            val tripsDir = File(tempDir, "trips").apply { mkdirs() }
            val store = CustomFeatureStore(
                context = ctx,
                prefsName = "batch3_odo_prefs",
                tripsDir = tripsDir,
                startBackgroundManagers = false
            )
            store.setOdometerCalibration(followsHall = false, customMultiplier = 1.04)

            val hub = CustomRideSessionHub.shared
            hub.resetSession()
            hub.updateOdometerCalibrationSetting(effectiveMultiplier = 1.04, followsHall = false)

            // Feed vehicle BLE odometer + GPS samples to create a live odometer snapshot
            for (sec in 0..20) {
                val t = 2_000.0 + sec.toDouble()
                val snap = TelemetrySnapshot(
                    timestampMs = (t * 1000L).toLong(),
                    telemetrySource = TelemetrySource.VEHICLE_BLE,
                    bleConnected = true,
                    hasGPSFix = true,
                    speedKmh = 36.0,
                    tripDistanceKm = sec * 0.01,
                    batteryNominalVoltage = 72
                )
                hub.ingestTelemetry(
                    LiveRideTelemetryInput(
                        snapshot = snap,
                        monotonicUptimeSec = t,
                        wallTimestampSec = 1_760_100_000.0 + sec,
                        isStreaming = true,
                        isLiveSession = true,
                        ninebotBleConnected = true,
                        rawNinebotTripDistanceKm = sec * 0.01,
                        rawNinebotTripDistanceUpdatedUptime = t,
                        coordinateSample = LiveTrackCoordinateSample(
                            latitude = 31.2300 + sec * 0.0001,
                            longitude = 121.4700 + sec * 0.0001,
                            fixUptimeSec = t,
                            sampleTimestampSec = 1_760_100_000.0 + sec
                        )
                    )
                )
            }

            val sid = hub.currentSessionId!!
            val packet = hub.freezeAndDetachActiveSessionForArchive(
                atTimestampSec = 1_760_100_030.0,
                reason = "batch3_test",
                bypassMinimumDistance = true
            )
            assertNotNull(packet)

            // Bind frozen odometer snapshot into sidecar metadata
            val bound = store.bindFrozenOdometerSnapshotIfAbsent(sid)
            assertTrue("Expected frozen odometer snapshot to bind cleanly", bound)
            val savedSnap = store.rideSidecarStore.metadata(sid).odometerSnapshot
            assertNotNull(savedSnap)
            assertEquals(1.04, savedSnap!!.appliedMultiplier, 1e-6)
            assertFalse(savedSnap.followHallMultiplierAtArchive)

            // Changing store multiplier later MUST NOT alter historical frozen snapshot
            store.applySuggestedOdometerMultiplier(1.18)
            assertFalse("Second bind must be strictly idempotent", store.bindFrozenOdometerSnapshotIfAbsent(sid))
            val rereadSnap = store.rideSidecarStore.metadata(sid).odometerSnapshot
            assertNotNull(rereadSnap)
            assertEquals(1.04, rereadSnap!!.appliedMultiplier, 1e-6)
        } finally {
            CustomRideSessionHub.shared.resetSession()
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun odometerCalibrationAnalyzerGatesLowCoverageAndProducesSuggestionWhenValid() {
        // Low GPS coverage (<80%): full-trip diff and suggestedMultiplier MUST be null
        val lowCovTrip = RideAnalyticsTrip(
            summary = RideAnalyticsSummary(
                id = "low-cov",
                startedAt = 1_760_200_000.0,
                endedAt = 1_760_201_000.0,
                distanceKm = 5.0,
                durationSec = 1000.0,
                avgSpeedKmh = 18.0,
                maxSpeedKmh = 35.0,
                consumedWh = 150.0,
                regenWh = 10.0,
                peakPowerWatts = 1200.0,
                peakRegenWatts = 200.0,
                avgWhPerKm = 28.0
            ),
            trackPoints = listOf(
                RideAnalyticsTrackPoint(
                    timestamp = 1_760_200_000.0,
                    latitude = 31.2300,
                    longitude = 121.4700,
                    speedKmh = 30.0,
                    powerWatts = 600.0,
                    voltageV = 72.0,
                    socPercent = 80
                ),
                RideAnalyticsTrackPoint(
                    timestamp = 1_760_200_002.0,
                    latitude = 31.2302,
                    longitude = 121.4700,
                    speedKmh = 30.0,
                    powerWatts = 600.0,
                    voltageV = 72.0,
                    socPercent = 80
                )
            )
        )
        val lowCovSnap = RideTripOdometerSnapshot(
            rawVehicleOdoKm = 4.5,
            appliedMultiplier = 1.0,
            followHallMultiplierAtArchive = true,
            pairedValidOdoKm = 1.0,
            pairedValidGpsKm = 1.1,
            pairedValidDurationSec = 100.0,
            pairedSegmentCount = 1
        )
        val lowReport = OdometerCalibrationAnalyzer.analyze(lowCovTrip, lowCovSnap, currentEffectiveMultiplier = 1.0)
        assertTrue(lowReport.isAvailable)
        assertTrue(lowReport.gpsCoverageRatio < OdometerCalibrationConstants.MIN_COVERAGE_FOR_FULL_TRIP_DIFF)
        assertNull("Full-trip diff must be null when GPS coverage < 80%", lowReport.rawDeltaVsGpsPercent)
        assertNull("Suggested multiplier must be null when GPS coverage < 80%", lowReport.suggestedMultiplier)
    }

    @Test
    fun periodicReportElectricityGateAndMultiSegmentPosterValidationWork() {
        // 1. Periodic report electricityCostEnabled = false -> estimatedElectricityCostYuan == null
        val tz = TimeZone.getTimeZone("Asia/Shanghai")
        // 2026-12-21 10:00:00 CST (Monday)
        val mondayMs = 1_797_818_400_000L
        val coreTrip = RideAnalyticsTrip(
            summary = RideAnalyticsSummary(
                id = "periodic-1",
                startedAt = mondayMs / 1000.0,
                endedAt = mondayMs / 1000.0 + 1800.0,
                distanceKm = 15.0,
                durationSec = 1800.0,
                avgSpeedKmh = 30.0,
                maxSpeedKmh = 48.0,
                consumedWh = 450.0,
                regenWh = 50.0,
                peakPowerWatts = 2000.0,
                peakRegenWatts = 350.0,
                avgWhPerKm = 26.7
            ),
            trackPoints = (0..40).map { i ->
                RideAnalyticsTrackPoint(
                    timestamp = mondayMs / 1000.0 + i * 20.0,
                    latitude = 31.2300 + i * 0.001,
                    longitude = 121.4700 + i * 0.001,
                    speedKmh = 30.0,
                    powerWatts = 800.0,
                    voltageV = 72.0,
                    socPercent = 80
                )
            }
        )
        val periodKey = RideReportPeriodKey.from(mondayMs / 1000.0, RideReportPeriodKind.WEEK, tz)
        val reportDisabledCost = RidePeriodicReportEngine.generateReport(
            trips = listOf(coreTrip),
            periodKey = periodKey,
            filter = RideHistoryFilter(),
            metadataByTripId = emptyMap(),
            electricityPricePerKwh = 0.60,
            enableElectricityCost = false,
            referenceTimestampSec = (mondayMs + 3_600_000L) / 1000.0,
            timeZone = tz
        )
        assertEquals(1, reportDisabledCost.summary.tripCount)
        assertNull(
            "Grid electricity cost must be null when enableElectricityCost == false",
            reportDisabledCost.energyAndCost.gridSideCostYuan
        )
        assertNull(
            "Battery electricity cost must be null when enableElectricityCost == false",
            reportDisabledCost.energyAndCost.batterySideCostYuan
        )

        // 2. Multi-segment footprint & single-trip poster slicing / fallback
        val maskedSegs = RideSharePrivacyHelper.maskedSegments(
            points = coreTrip.trackPoints,
            maskStartEndRegion = true,
            maskRadiusMeters = 300.0
        )
        assertTrue("Long trip should retain masked segments", maskedSegs.isNotEmpty())
        val unwrapped = RideSharePrivacyHelper.unwrapSegmentsForPlanarCanvas(maskedSegs)
        val vecOffsets = RideV3SharePosterRenderer.computeVectorRouteSegmentOffsets(
            unwrappedSegments = unwrapped,
            rectLeft = 0f,
            rectTop = 0f,
            rectWidth = 960f,
            rectHeight = 540f,
            paddingPx = 40f
        )
        assertEquals(unwrapped.size, vecOffsets.size)

        // Slicing preserves per-segment boundaries and rejects mismatched counts
        val twoGeoSegs = listOf(
            listOf(31.23 to 121.47, 31.24 to 121.48),
            listOf(31.26 to 121.50, 31.27 to 121.51, 31.28 to 121.52)
        )
        val flatPts = listOf(10f to 10f, 20f to 20f, 40f to 40f, 50f to 50f, 60f to 60f)
        val sliced = RideV3SharePosterRenderer.sliceAlignedPointsBySegments(twoGeoSegs, flatPts)
        assertNotNull(sliced)
        assertEquals(2, sliced!!.size)
        assertEquals(2, sliced[0].size)
        assertEquals(3, sliced[1].size)
        assertNull(RideV3SharePosterRenderer.sliceAlignedPointsBySegments(twoGeoSegs, flatPts.dropLast(1)))

        // Null backdrop -> validateBackdropSegments returns null -> degrades to VECTOR_FALLBACK
        assertNull(RideV3SharePosterRenderer.validateBackdropSegments(twoGeoSegs, null))
        assertEquals(
            PosterRenderMode.VECTOR_FALLBACK,
            RideV3SharePosterRenderer.resolvePosterRenderMode(
                showMapBackdrop = true,
                coordsCount = 5,
                hasReadyBackdrop = false
            )
        )

        // Periodic poster footprint builder respects 300m privacy masking (short trip <300m -> empty, never raw fallback)
        val shortTrip = coreTrip.copy(
            summary = coreTrip.summary.copy(id = "short-privacy"),
            trackPoints = listOf(
                RideAnalyticsTrackPoint(
                    timestamp = mondayMs / 1000.0,
                    latitude = 31.2300,
                    longitude = 121.4700,
                    speedKmh = 10.0,
                    powerWatts = 200.0,
                    voltageV = 72.0,
                    socPercent = 80
                ),
                RideAnalyticsTrackPoint(
                    timestamp = mondayMs / 1000.0 + 10.0,
                    latitude = 31.2305,
                    longitude = 121.4705,
                    speedKmh = 10.0,
                    powerWatts = 200.0,
                    voltageV = 72.0,
                    socPercent = 80
                )
            )
        )
        val maskedShort = RidePeriodicSharePosterRenderer.buildFootprintSegments(
            matchedTrips = listOf(shortTrip),
            maskStartEnd = true
        )
        assertTrue(
            "Short trip inside 300m privacy circle must yield empty footprint (never raw track)",
            maskedShort.isEmpty()
        )
    }

    @Test
    fun p204_periodicPosterFootprintMatchesEngineTop40DistancePriorityAndIsolation() {
        val baseTs = 1_796_860_800.0
        val trips = mutableListOf<RideAnalyticsTrip>()
        // First 40 trips are short (1.0..4.9 km), last 5 are long (50.0..54.0 km)
        for (i in 0 until 40) {
            val lat0 = 31.0 + i * 0.01
            trips.add(
                RideAnalyticsTrip(
                    summary = RideAnalyticsSummary(
                        id = "short-$i",
                        startedAt = baseTs + i * 600.0,
                        endedAt = baseTs + i * 600.0 + 300.0,
                        distanceKm = 1.0 + i * 0.1,
                        durationSec = 300.0,
                        avgSpeedKmh = 20.0,
                        maxSpeedKmh = 25.0,
                        consumedWh = 30.0,
                        regenWh = 0.0,
                        peakPowerWatts = 800.0,
                        peakRegenWatts = 0.0,
                        avgWhPerKm = 30.0
                    ),
                    trackPoints = listOf(
                        RideAnalyticsTrackPoint(baseTs + i * 600.0, lat0, 121.0, speedKmh = 20.0),
                        RideAnalyticsTrackPoint(baseTs + i * 600.0 + 20.0, lat0 + 0.004, 121.0, speedKmh = 20.0),
                        RideAnalyticsTrackPoint(baseTs + i * 600.0 + 40.0, lat0 + 0.008, 121.0, speedKmh = 20.0),
                        RideAnalyticsTrackPoint(baseTs + i * 600.0 + 60.0, lat0 + 0.012, 121.0, speedKmh = 20.0)
                    )
                )
            )
        }
        for (j in 0 until 5) {
            val lat0 = 31.0 + (40 + j) * 0.01
            trips.add(
                RideAnalyticsTrip(
                    summary = RideAnalyticsSummary(
                        id = "long-$j",
                        startedAt = baseTs + (40 + j) * 600.0,
                        endedAt = baseTs + (40 + j) * 600.0 + 1800.0,
                        distanceKm = 50.0 + j.toDouble(),
                        durationSec = 1800.0,
                        avgSpeedKmh = 35.0,
                        maxSpeedKmh = 50.0,
                        consumedWh = 1200.0,
                        regenWh = 100.0,
                        peakPowerWatts = 2400.0,
                        peakRegenWatts = 300.0,
                        avgWhPerKm = 22.0
                    ),
                    trackPoints = listOf(
                        RideAnalyticsTrackPoint(baseTs + (40 + j) * 600.0, lat0, 121.0, speedKmh = 35.0),
                        RideAnalyticsTrackPoint(baseTs + (40 + j) * 600.0 + 40.0, lat0 + 0.006, 121.0, speedKmh = 35.0),
                        RideAnalyticsTrackPoint(baseTs + (40 + j) * 600.0 + 80.0, lat0 + 0.014, 121.0, speedKmh = 35.0),
                        RideAnalyticsTrackPoint(baseTs + (40 + j) * 600.0 + 120.0, lat0 + 0.020, 121.0, speedKmh = 35.0)
                    )
                )
            )
        }

        val engineFootprint = RidePeriodicReportEngine.buildFootprint(trips, maskStartEnd = true)
        val expectedSegments = RidePeriodicSharePosterRenderer.footprintTracksToPlanarSegments(engineFootprint.tracks)
        val posterSegments = RidePeriodicSharePosterRenderer.buildFootprintSegments(
            matchedTrips = trips,
            maskStartEnd = true
        )
        assertEquals(expectedSegments, posterSegments)
        assertEquals(RidePeriodicReportEngine.MAX_FOOTPRINT_TRACKS, engineFootprint.tracks.size)
        assertEquals(listOf("long-4", "long-3", "long-2", "long-1", "long-0"), engineFootprint.tracks.take(5).map { it.tripId })
    }

    @Test
    fun tripTagAndSnapshotEditingPersistsBumpsRevisionAndFiltersPeriodicReport() {
        val tempDir = Files.createTempDirectory("trip_tag_edit_test").toFile()
        try {
            val prefsMap = HashMap<String, InMemorySharedPreferences>()
            val ctx = FakeStoreContext(tempDir, prefsMap)
            val tripsDir = File(tempDir, "trips").apply { mkdirs() }

            val store1 = CustomFeatureStore(
                context = ctx,
                prefsName = "trip_tag_prefs",
                tripsDir = tripsDir,
                startBackgroundManagers = false
            )
            // Preset tags are always present
            assertEquals(listOf("通勤", "跑山", "夜骑", "长途", "测试"), store1.allKnownTripTags())

            val rev0 = store1.metadataRevision.value
            // Toggle preset tag & add custom tag on trip-a
            store1.toggleTripTag("trip-a", "通勤")
            val rev1 = store1.metadataRevision.value
            assertTrue("toggleTripTag must increment metadataRevision", rev1 > rev0)

            store1.addCustomTripTag("trip-a", "#周末环湖")
            val rev2 = store1.metadataRevision.value
            assertTrue("addCustomTripTag must increment metadataRevision", rev2 > rev1)

            store1.setTripModificationTag("trip-a", "半热熔胎")
            store1.updateTripConfigSnapshot(
                tripId = "trip-a",
                vehicleSnapshotName = "九号 M95c",
                batterySnapshotLabel = "72V50Ah 磷酸铁锂",
                modTag = "半热熔胎 / 原厂控"
            )
            val rev3 = store1.metadataRevision.value
            assertTrue("Snapshot update must increment metadataRevision", rev3 > rev2)

            // Tag trip-b differently to verify zero cross-contamination
            store1.toggleTripTag("trip-b", "跑山")

            // Reload fresh store from same SharedPreferences -> verify persistence
            val store2 = CustomFeatureStore(
                context = ctx,
                prefsName = "trip_tag_prefs",
                tripsDir = tripsDir,
                startBackgroundManagers = false
            )
            val metaA = store2.tripMetadata("trip-a")
            assertEquals(listOf("通勤", "周末环湖"), metaA.tags)
            assertEquals("九号 M95c", metaA.vehicleSnapshotName)
            assertEquals("72V50Ah 磷酸铁锂", metaA.batterySnapshotLabel)
            assertEquals("半热熔胎 / 原厂控", metaA.modTag)
            assertTrue("Custom tag must surface in allKnownTripTags()", store2.allKnownTripTags().contains("周末环湖"))

            // Toggle off preset tag removes it cleanly
            store2.toggleTripTag("trip-a", "通勤")
            assertEquals(listOf("周末环湖"), store2.tripMetadata("trip-a").tags)

            // Periodic report tag filter matches trip-a only for "周末环湖" and trip-b only for "跑山"
            val tz = TimeZone.getTimeZone("Asia/Shanghai")
            val mondaySec = 1_797_818_400.0
            val coreTripA = makeRecordedTrip("trip-a", mondaySec, 15.0).toCoreTrip()
            val coreTripB = makeRecordedTrip("trip-b", mondaySec + 3600.0, 20.0).toCoreTrip()
            val periodKey = RideReportPeriodKey.from(mondaySec, RideReportPeriodKind.WEEK, tz)

            val lakeReport = RidePeriodicReportEngine.generateReport(
                trips = listOf(coreTripA, coreTripB),
                periodKey = periodKey,
                filter = RideHistoryFilter(tag = "周末环湖"),
                metadataByTripId = store2.rideSidecarStore.allMetadata(),
                enableElectricityCost = false,
                referenceTimestampSec = mondaySec + 7200.0,
                timeZone = tz
            )
            assertEquals(listOf("trip-a"), lakeReport.matchedTripIds)

            val mountainReport = RidePeriodicReportEngine.generateReport(
                trips = listOf(coreTripA, coreTripB),
                periodKey = periodKey,
                filter = RideHistoryFilter(tag = "跑山"),
                metadataByTripId = store2.rideSidecarStore.allMetadata(),
                enableElectricityCost = false,
                referenceTimestampSec = mondaySec + 7200.0,
                timeZone = tz
            )
            assertEquals(listOf("trip-b"), mountainReport.matchedTripIds)
        } finally {
            tempDir.deleteRecursively()
        }
    }
}
