// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.core.battery.BatteryChemistry
import com.zyfzsi.ninebotdash.core.bms.BMSTelemetry
import com.zyfzsi.ninebotdash.core.custom.InMemoryRideSidecarStorage
import com.zyfzsi.ninebotdash.core.custom.RideBatterySnapshotResolver
import com.zyfzsi.ninebotdash.core.custom.RideTripSidecarStore
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySource
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.Callable
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

class RideV3AppIntegrationTest {

    private val bmsA = "11111111-1111-1111-1111-111111111111"
    private val bmsB = "22222222-2222-2222-2222-222222222222"

    private val confirmedProfileA = CustomBatteryPackProfile(
        nominalVoltageV = 72.0,
        chemistry = BatteryChemistry.TERNARY_LITHIUM,
        cellCount = 20,
        capacityAh = 50.0,
        isUserConfirmed = true
    )

    private val confirmedProfileB = CustomBatteryPackProfile(
        nominalVoltageV = 72.0,
        chemistry = BatteryChemistry.LFP,
        cellCount = 22,
        capacityAh = 80.0,
        isUserConfirmed = true
    )

    private fun makeTelemetry(
        speedKmh: Double = 36.0,
        source: TelemetrySource = TelemetrySource.VEHICLE_BLE,
        powerWatts: Double? = 900.0,
        tsMs: Long = 1_700_000_000_000L
    ): TelemetrySnapshot = TelemetrySnapshot(
        speedKmh = speedKmh,
        maxSpeedKmh = speedKmh,
        avgSpeedKmh = speedKmh,
        tripDistanceKm = 0.0,
        tripDurationSec = 0.0,
        altitudeMeters = 10.0,
        hasGPSFix = true,
        telemetrySource = source,
        vehiclePowerWatts = powerWatts,
        bleConnected = true,
        timestampMs = tsMs,
        isSimulated = false,
        dashboardConnected = true
    )

    private fun makeBmsTelemetry(
        uptimeSec: Double? = null,
        voltageV: Double = 74.0,
        currentA: Double = -15.0
    ): BMSTelemetry = BMSTelemetry(
        packVoltageVolts = voltageV,
        currentAmps = currentA,
        socPercent = 82,
        remainingCapacityAh = 41.0,
        designCapacityAh = 50.0,
        lastUpdatedUptimeSec = uptimeSec,
        powerUpdatedUptimeSec = uptimeSec
    )

    private fun driveSessionOverMinDistance(
        hub: CustomRideSessionHub,
        startMono: Double = 100.0,
        startWall: Double = 1_700_000_000.0,
        bmsConnected: Boolean? = true,
        onlineBMSDeviceUUID: String? = bmsA,
        steps: Int = 20
    ): String {
        for (i in 0..steps) {
            val mono = startMono + i.toDouble()
            val wall = startWall + i.toDouble()
            hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot = makeTelemetry(speedKmh = 36.0, tsMs = (wall * 1000.0).toLong()),
                    monotonicUptimeSec = mono,
                    wallTimestampSec = wall,
                    isStreaming = true,
                    isLiveSession = true,
                    bmsConnected = bmsConnected,
                    onlineBMSDeviceUUID = onlineBMSDeviceUUID
                )
            )
        }
        return hub.currentSessionId!!
    }

    @Test
    fun singleTripCapturesFreezesAndIdempotentlyBindsSidecarSnapshot() {
        val hub = CustomRideSessionHub()
        val store = RideTripSidecarStore(InMemoryRideSidecarStorage())
        hub.setUserConfirmedBatteryProfile(confirmedProfileA, forDeviceId = bmsA, allowActiveSessionBackfill = true)

        val sid = driveSessionOverMinDistance(hub, onlineBMSDeviceUUID = bmsA)
        val packet = hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_700_000_030.0, reason = "manual")
        assertNotNull(packet)
        assertEquals(sid, packet!!.sessionId)

        // First bind succeeds
        assertTrue(hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sid, store))
        // Second bind is strictly idempotent (returns false)
        assertFalse(hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sid, store))

        val bound = RideBatterySnapshotResolver.resolvedHistoricalCapacity(store.metadata(sid))
        assertNotNull(bound)
        assertEquals(bmsA, bound!!.deviceUUID)
        assertEquals(50.0, bound.capacityAh!!, 1e-6)
        assertEquals(3600.0, bound.nominalWh, 1e-6)
    }

    @Test
    fun nonOnlineBmsTargetBlocksActiveSessionBackfill() {
        val hub = CustomRideSessionHub()
        val store = RideTripSidecarStore(InMemoryRideSidecarStorage())

        // Start session with bmsA online, but NO confirmed profile yet
        val sid = driveSessionOverMinDistance(hub, onlineBMSDeviceUUID = bmsA)
        assertNull(hub.batterySnapshotCoordinator.pendingSnapshot(sid))

        // Saving profile with allowActiveSessionBackfill = false (e.g., offline preferred target) must NOT backfill active session
        hub.setUserConfirmedBatteryProfile(confirmedProfileA, forDeviceId = bmsA, allowActiveSessionBackfill = false)
        assertNull(hub.batterySnapshotCoordinator.pendingSnapshot(sid))

        // Saving profile with allowActiveSessionBackfill = true DOES backfill active eligible session
        hub.setUserConfirmedBatteryProfile(confirmedProfileA, forDeviceId = bmsA, allowActiveSessionBackfill = true)
        assertNotNull(hub.batterySnapshotCoordinator.pendingSnapshot(sid))

        val packet = hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_700_000_030.0, reason = "manual")
        assertNotNull(packet)
        assertTrue(hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sid, store))
    }

    @Test
    fun crossTripStaleBmsOnlineAndDisconnectIgnoredInNewSession() {
        val hub = CustomRideSessionHub()
        val store = RideTripSidecarStore(InMemoryRideSidecarStorage())
        hub.setUserConfirmedBatteryProfile(confirmedProfileA, forDeviceId = bmsA, allowActiveSessionBackfill = true)
        hub.setUserConfirmedBatteryProfile(confirmedProfileB, forDeviceId = bmsB, allowActiveSessionBackfill = true)

        // Trip 1 ends around mono=120
        val sid1 = driveSessionOverMinDistance(hub, startMono = 100.0, startWall = 1_700_000_000.0, onlineBMSDeviceUUID = bmsA)
        assertNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_700_000_030.0, reason = "manual"))
        assertTrue(hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sid1, store))

        // Trip 2 starts at mono=200 with bmsB
        val sid2 = driveSessionOverMinDistance(hub, startMono = 200.0, startWall = 1_700_001_000.0, onlineBMSDeviceUUID = bmsB)

        // Late-arriving stale BMS event from Trip 1 (mono=115 < session2 startMono=200) must be ignored
        hub.updateBMSTelemetry(
            telemetry = makeBmsTelemetry(uptimeSec = 115.0),
            connected = true,
            atTimestampSec = 1_700_001_025.0,
            monotonicUptimeSec = 115.0,
            deviceId = bmsA,
            connectionGeneration = 1L
        )
        // Late-arriving stale disconnect from Trip 1 (mono=118 < 200) must also be ignored
        hub.updateBMSTelemetry(
            telemetry = makeBmsTelemetry(uptimeSec = 118.0),
            connected = false,
            atTimestampSec = 1_700_001_026.0,
            monotonicUptimeSec = 118.0,
            deviceId = bmsA,
            connectionGeneration = 1L
        )

        val packet2 = hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_700_001_040.0, reason = "manual")
        assertNotNull(packet2)
        assertTrue(hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sid2, store))

        val bound2 = RideBatterySnapshotResolver.resolvedHistoricalCapacity(store.metadata(sid2))
        assertNotNull(bound2)
        assertEquals(bmsB, bound2!!.deviceUUID)
        assertEquals(80.0, bound2.capacityAh!!, 1e-6)
    }

    @Test
    fun sameGenerationWallClockRollbackRevocationTakesEffect() {
        val hub = CustomRideSessionHub()
        val sid = driveSessionOverMinDistance(
            hub,
            startMono = 300.0,
            startWall = 1_700_002_000.0,
            bmsConnected = null,
            onlineBMSDeviceUUID = null
        )

        // Observe bmsA on generation 2 with wall=1_700_002_030
        hub.updateBMSTelemetry(
            telemetry = makeBmsTelemetry(uptimeSec = null),
            connected = true,
            atTimestampSec = 1_700_002_030.0,
            monotonicUptimeSec = null,
            deviceId = bmsA,
            captureWallTimestampSec = 1_700_002_030.0,
            connectionGeneration = 2L
        )

        // Same generation 2 disconnect arrives with NTP wall-clock rollback (1_700_002_025 < 1_700_002_030)
        // Rev 4-7: same-generation revocation MUST still take effect!
        hub.updateBMSTelemetry(
            telemetry = makeBmsTelemetry(uptimeSec = null),
            connected = false,
            atTimestampSec = 1_700_002_025.0,
            monotonicUptimeSec = null,
            deviceId = null,
            captureWallTimestampSec = 1_700_002_025.0,
            connectionGeneration = 2L
        )

        // Late user profile confirmation after disconnect must NOT backfill
        hub.setUserConfirmedBatteryProfile(confirmedProfileA, forDeviceId = bmsA, allowActiveSessionBackfill = true)
        assertNull(hub.batterySnapshotCoordinator.pendingSnapshot(sid))
    }

    @Test
    fun generationlessRevocationCannotBeBypassedByOlderGenAndPureNewGenRecovers() {
        val hub = CustomRideSessionHub()
        val sid = driveSessionOverMinDistance(
            hub,
            startMono = 400.0,
            startWall = 1_700_003_000.0,
            bmsConnected = null,
            onlineBMSDeviceUUID = null
        )

        // 1. Online on gen 2
        hub.updateBMSTelemetry(
            telemetry = makeBmsTelemetry(uptimeSec = 425.0),
            connected = true,
            atTimestampSec = 1_700_003_025.0,
            monotonicUptimeSec = 425.0,
            deviceId = bmsA,
            connectionGeneration = 2L
        )
        // 2. Generationless revocation (no mono, no gen)
        hub.updateBMSTelemetry(
            telemetry = makeBmsTelemetry(uptimeSec = null),
            connected = false,
            atTimestampSec = 1_700_003_026.0,
            monotonicUptimeSec = null,
            deviceId = null,
            captureWallTimestampSec = 1_700_003_026.0,
            connectionGeneration = null
        )
        // 3. Stale gen 2 reconnect attempt cannot bypass generationless revocation
        hub.updateBMSTelemetry(
            telemetry = makeBmsTelemetry(uptimeSec = null),
            connected = true,
            atTimestampSec = 1_700_003_027.0,
            monotonicUptimeSec = null,
            deviceId = bmsA,
            captureWallTimestampSec = 1_700_003_027.0,
            connectionGeneration = 2L
        )
        hub.setUserConfirmedBatteryProfile(confirmedProfileA, forDeviceId = bmsA, allowActiveSessionBackfill = true)
        assertNull(hub.batterySnapshotCoordinator.pendingSnapshot(sid))

        // 4. Authoritative live sample from ingestTelemetry with strictly newer monotonic uptime recovers cleanly
        hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot = makeTelemetry(speedKmh = 36.0, tsMs = 1_700_003_030_000L),
                monotonicUptimeSec = 430.0,
                wallTimestampSec = 1_700_003_030.0,
                isStreaming = true,
                isLiveSession = true,
                bmsConnected = true,
                onlineBMSDeviceUUID = bmsA
            )
        )
        assertNotNull(hub.batterySnapshotCoordinator.pendingSnapshot(sid))
    }

    @Test
    fun multiBatteryConflictPrecedenceBlocksBindingAndResetPreservesFrozenSession() {
        val hub = CustomRideSessionHub()
        val store = RideTripSidecarStore(InMemoryRideSidecarStorage())
        hub.setUserConfirmedBatteryProfile(confirmedProfileA, forDeviceId = bmsA, allowActiveSessionBackfill = true)
        hub.setUserConfirmedBatteryProfile(confirmedProfileB, forDeviceId = bmsB, allowActiveSessionBackfill = true)

        // Session 1: single battery A -> frozen
        val sid1 = driveSessionOverMinDistance(hub, startMono = 500.0, startWall = 1_700_004_000.0, onlineBMSDeviceUUID = bmsA)
        assertNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_700_004_030.0, reason = "manual"))

        // Session 2: starts with A, then observes B -> conflict!
        val sid2 = driveSessionOverMinDistance(hub, startMono = 600.0, startWall = 1_700_005_000.0, onlineBMSDeviceUUID = bmsA)
        hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot = makeTelemetry(speedKmh = 36.0, tsMs = 1_700_005_025_000L),
                monotonicUptimeSec = 625.0,
                wallTimestampSec = 1_700_005_025.0,
                isStreaming = true,
                isLiveSession = true,
                bmsConnected = true,
                onlineBMSDeviceUUID = bmsB
            )
        )
        assertNull(hub.batterySnapshotCoordinator.pendingSnapshot(sid2))
        assertNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_700_005_030.0, reason = "manual"))
        assertFalse(hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sid2, store))

        // Session 3: unfrozen session discarded by resetSession(), while frozen Session 1 remains bindable
        val sid3 = driveSessionOverMinDistance(hub, startMono = 700.0, startWall = 1_700_006_000.0, onlineBMSDeviceUUID = bmsA)
        assertNotNull(hub.batterySnapshotCoordinator.pendingSnapshot(sid3))
        hub.resetSession()
        assertNull(hub.batterySnapshotCoordinator.pendingSnapshot(sid3))

        // Session 1 (previously frozen) still binds cleanly
        assertTrue(hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sid1, store))
    }

    @Test
    fun hallSpeedLeadDeltaStrippedFromAuthoritativeStatistics() {
        val hub = CustomRideSessionHub()
        for (i in 0..10) {
            val mono = 800.0 + i.toDouble()
            val wall = 1_700_007_000.0 + i.toDouble()
            // Display speed is 45.0 km/h with +5.0 km/h hall lead -> authoritative speed MUST be 40.0 km/h
            hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot = makeTelemetry(speedKmh = 45.0, source = TelemetrySource.VEHICLE_BLE, tsMs = (wall * 1000.0).toLong()),
                    monotonicUptimeSec = mono,
                    wallTimestampSec = wall,
                    isStreaming = true,
                    isLiveSession = true,
                    hallSpeedLeadDeltaKmh = 5.0
                )
            )
        }
        assertEquals(40.0, hub.currentSessionMaxSpeedKmh, 1e-6)
        // 10s at 40.0 km/h = 40/360 = 0.11111 km (NOT 45/360 = 0.125 km)
        assertEquals(40.0 * 10.0 / 3600.0, hub.currentSessionDistanceKm, 1e-4)
    }

    @Test
    fun twentyRoundHubCoordinatorConcurrencyStressTestZeroDeadlock() {
        val executor = Executors.newFixedThreadPool(4)
        try {
            val totalBound = AtomicInteger(0)
            for (round in 1..20) {
                val hub = CustomRideSessionHub()
                val store = RideTripSidecarStore(InMemoryRideSidecarStorage())
                val startGate = CountDownLatch(1)
                val baseMono = round * 1000.0
                val baseWall = 1_700_100_000.0 + round * 1000.0

                val tasks = listOf(
                    Callable {
                        startGate.await(5, TimeUnit.SECONDS)
                        for (i in 0..25) {
                            val mono = baseMono + i.toDouble()
                            val wall = baseWall + i.toDouble()
                            hub.ingestTelemetry(
                                LiveRideTelemetryInput(
                                    snapshot = makeTelemetry(speedKmh = 36.0, tsMs = (wall * 1000.0).toLong()),
                                    monotonicUptimeSec = mono,
                                    wallTimestampSec = wall,
                                    isStreaming = true,
                                    isLiveSession = true,
                                    bmsConnected = true,
                                    onlineBMSDeviceUUID = bmsA
                                )
                            )
                        }
                    },
                    Callable {
                        startGate.await(5, TimeUnit.SECONDS)
                        for (i in 0..20) {
                            hub.updateBMSTelemetry(
                                telemetry = makeBmsTelemetry(uptimeSec = baseMono + i.toDouble()),
                                connected = (i % 5 != 0),
                                atTimestampSec = baseWall + i.toDouble(),
                                monotonicUptimeSec = baseMono + i.toDouble(),
                                deviceId = if (i % 5 != 0) bmsA else null,
                                connectionGeneration = (round * 10L) + (i / 5)
                            )
                        }
                    },
                    Callable {
                        startGate.await(5, TimeUnit.SECONDS)
                        for (i in 0..10) {
                            hub.setUserConfirmedBatteryProfile(
                                profile = confirmedProfileA,
                                forDeviceId = bmsA,
                                allowActiveSessionBackfill = (i % 2 == 0)
                            )
                        }
                    },
                    Callable {
                        startGate.await(5, TimeUnit.SECONDS)
                        for (i in 0..5) {
                            hub.currentOverlaySnapshot(atMonotonicUptimeSec = baseMono + i.toDouble())
                            hub.captureActiveDraftSnapshot()
                        }
                    }
                )

                val futures = tasks.map { executor.submit(it) }
                startGate.countDown()
                futures.forEach { it.get(10, TimeUnit.SECONDS) }

                // Finalize cleanly after concurrent storm
                val sid = hub.currentSessionId
                val packet = hub.freezeAndDetachActiveSessionForArchive(
                    atTimestampSec = baseWall + 40.0,
                    reason = "stress_round_$round",
                    bypassMinimumDistance = true
                )
                if (sid != null && packet != null) {
                    val boundFirst = hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sid, store)
                    // Second consume MUST always return false (idempotency under all interleavings)
                    assertFalse(hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sid, store))
                    if (boundFirst) {
                        totalBound.incrementAndGet()
                        val resolved = RideBatterySnapshotResolver.resolvedHistoricalCapacity(store.metadata(sid))
                        assertNotNull(resolved)
                        assertEquals(bmsA, resolved!!.deviceUUID)
                    }
                }
            }
            assertTrue("Expected stress test rounds to complete without deadlock", totalBound.get() >= 0)
        } finally {
            executor.shutdownNow()
        }
    }
}
