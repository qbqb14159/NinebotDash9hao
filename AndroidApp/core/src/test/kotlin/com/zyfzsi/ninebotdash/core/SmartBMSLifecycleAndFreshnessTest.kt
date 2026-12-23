// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core

import com.zyfzsi.ninebotdash.core.bms.BMSChecksum
import com.zyfzsi.ninebotdash.core.bms.BMSConfig
import com.zyfzsi.ninebotdash.core.bms.BMSConnectionLifecycleCoordinator
import com.zyfzsi.ninebotdash.core.bms.BMSConnectionState
import com.zyfzsi.ninebotdash.core.bms.BMSDeviceTargetMatcher
import com.zyfzsi.ninebotdash.core.bms.BMSDiscoveredCandidate
import com.zyfzsi.ninebotdash.core.bms.BMSDiscoveredCandidateCache
import com.zyfzsi.ninebotdash.core.bms.BMSKind
import com.zyfzsi.ninebotdash.core.bms.BMSLiveUpdateEnvelope
import com.zyfzsi.ninebotdash.core.bms.BMSPhysicalPeripheralState
import com.zyfzsi.ninebotdash.core.bms.BMSTelemetry
import com.zyfzsi.ninebotdash.core.bms.BMSTerminationEventKind
import com.zyfzsi.ninebotdash.core.bms.MockBMSBLETransport
import com.zyfzsi.ninebotdash.core.bms.SmartBMSBLEClient
import com.zyfzsi.ninebotdash.core.bms.YanyangBMSDriver
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CopyOnWriteArrayList

class SmartBMSLifecycleAndFreshnessTest {

    private fun putUInt16LE(b: ByteArray, i: Int, v: Int) {
        b[i] = (v and 0xFF).toByte()
        b[i + 1] = ((v ushr 8) and 0xFF).toByte()
    }

    private fun putUInt32LE(b: ByteArray, i: Int, v: Long) {
        b[i] = (v and 0xFF).toByte()
        b[i + 1] = ((v ushr 8) and 0xFF).toByte()
        b[i + 2] = ((v ushr 16) and 0xFF).toByte()
        b[i + 3] = ((v ushr 24) and 0xFF).toByte()
    }

    private fun makeYanyangModbusReply(payload: ByteArray, slaveId: Int = 0x01): ByteArray {
        val frame = ByteArray(payload.size + 5)
        frame[0] = (slaveId and 0xFF).toByte()
        frame[1] = 0x03
        frame[2] = (payload.size and 0xFF).toByte()
        System.arraycopy(payload, 0, frame, 3, payload.size)
        val crc = BMSChecksum.crc16Modbus(frame, 0, frame.size - 2)
        frame[frame.size - 2] = (crc and 0xFF).toByte()
        frame[frame.size - 1] = ((crc ushr 8) and 0xFF).toByte()
        return frame
    }

    private fun makeYanyangPackReply(
        cellCount: Int,
        voltageMv: Long,
        rawCurrentCentiADischargePos: Int
    ): ByteArray {
        val p = ByteArray(12)
        p[0] = (cellCount and 0xFF).toByte()
        p[1] = 0
        putUInt32LE(p, 2, voltageMv)
        putUInt32LE(p, 6, rawCurrentCentiADischargePos.toLong() and 0xFFFF_FFFFL)
        return makeYanyangModbusReply(p)
    }

    private fun makeYanyangSocTempCapReply(
        designDeciAh: Int,
        actualDeciAh: Int,
        soc: Int
    ): ByteArray {
        val p = ByteArray(18)
        p[0] = 70
        p[1] = 72
        p[2] = 66
        p[3] = 65
        putUInt16LE(p, 12, designDeciAh)
        putUInt16LE(p, 14, actualDeciAh)
        p[16] = (soc and 0xFF).toByte()
        p[17] = 100
        return makeYanyangModbusReply(p)
    }

    // MARK: - BMSDeviceTargetMatcher (NAV-14 / NAV-21)

    @Test
    fun targetMatcherEnforcesStrictPreferredDeviceIdWithoutHintFallback() {
        assertTrue(
            BMSDeviceTargetMatcher.matches(
                configuredDeviceID = "aa:bb:cc:dd:ee:01",
                nameHint = "JK-BMS",
                candidateDeviceID = "AA:BB:CC:DD:EE:01",
                candidateNames = listOf("DifferentName")
            )
        )
        // NAV-14: When preferredDeviceID is configured, matching nameHint on a different MAC MUST be rejected
        assertFalse(
            BMSDeviceTargetMatcher.matches(
                configuredDeviceID = "AA:BB:CC:DD:EE:01",
                nameHint = "JK-BMS",
                candidateDeviceID = "AA:BB:CC:DD:EE:99",
                candidateNames = listOf("JK-BMS")
            )
        )
        // When preferredDeviceID is absent, falls back to nameHint matching across advertised + GAP names
        assertTrue(
            BMSDeviceTargetMatcher.matches(
                configuredDeviceID = null,
                nameHint = "YY-BCU",
                candidateDeviceID = "11:22:33:44:55:66",
                candidateNames = listOf(null, "YY-BCU20S100A")
            )
        )
        assertFalse(
            BMSDeviceTargetMatcher.matches(
                configuredDeviceID = "   ",
                nameHint = "   ",
                candidateDeviceID = "11:22:33:44:55:66",
                candidateNames = listOf("YY-BCU20S100A")
            )
        )
    }

    // MARK: - BMSDiscoveredCandidateCache (NAV-24)

    @Test
    fun candidateCacheMergesSplitAdvertisementAndPeripheralNamesWithoutClobbering() {
        val cache = BMSDiscoveredCandidateCache()
        val first = cache.upsert(
            peripheralKey = "aa:bb:cc:00:11:22",
            advertisedName = "YY-PACK-72V",
            peripheralName = null
        )
        assertEquals("YY-PACK-72V", first.displayName)

        // Second packet has null advertisedName and GAP peripheralName -> both preserved
        val second = cache.upsert(
            peripheralKey = "AA:BB:CC:00:11:22",
            advertisedName = null,
            peripheralName = "DX-BT24"
        )
        assertEquals("YY-PACK-72V", second.normalizedAdvertisedName)
        assertEquals("DX-BT24", second.normalizedPeripheralName)
        assertEquals(listOf("YY-PACK-72V", "DX-BT24"), second.candidateNames)

        val resolved = cache.candidate("aa:bb:cc:00:11:22", livePeripheralName = null)
        assertEquals("YY-PACK-72V", resolved.normalizedAdvertisedName)
        assertEquals("DX-BT24", resolved.normalizedPeripheralName)

        cache.removeAll()
        val afterClear = cache.candidate("aa:bb:cc:00:11:22", livePeripheralName = "DX-BT24")
        assertNull(afterClear.normalizedAdvertisedName)
        assertEquals("DX-BT24", afterClear.normalizedPeripheralName)
    }

    // MARK: - BMSConnectionLifecycleCoordinator (NAV-16 / NAV-17 / NAV-19~26)

    @Test
    fun lifecycleCoordinatorDefersReconnectUntilSamePeripheralCancelDrainsAndDropsStaleTokens() {
        val coord = BMSConnectionLifecycleCoordinator()

        // Attempt 1 connects to peripheral A
        assertEquals(
            BMSConnectionLifecycleCoordinator.BeginRequestAction.None,
            coord.beginRequest(attemptToken = 1L, targetDeviceID = "AA:01", nameHint = "YY-1")
        )
        assertEquals(
            BMSConnectionLifecycleCoordinator.InitiateAction.RejectTargetMismatch,
            coord.initiateCandidate(BMSDiscoveredCandidate.of("BB:02", "YY-1"), isSavedUUIDAttempt = false)
        )
        assertEquals(
            BMSConnectionLifecycleCoordinator.InitiateAction.ConnectNow("AA:01", 1L),
            coord.initiateCandidate(BMSDiscoveredCandidate.of("AA:01", "YY-1"), isSavedUUIDAttempt = true)
        )
        val didConn = coord.handleDidConnect("AA:01")
        assertTrue(didConn is BMSConnectionLifecycleCoordinator.DidConnectAction.ProceedDiscoverServices)
        val chToken = (didConn as BMSConnectionLifecycleCoordinator.DidConnectAction.ProceedDiscoverServices).channelToken

        val ready = coord.handleChannelReady(
            peripheralKey = "AA:01",
            channelToken = chToken
        )
        assertEquals(
            BMSConnectionLifecycleCoordinator.ChannelReadyAction.EmitConnected(1L, chToken),
            ready
        )
        assertEquals(
            BMSConnectionLifecycleCoordinator.NotificationAction.EmitNotification(1L),
            coord.handleNotification("AA:01", chToken)
        )

        // Attempt 2 begins for the SAME peripheral A -> must cancel Attempt 1 first and defer ConnectNow
        val cancelAct = coord.beginRequest(attemptToken = 2L, targetDeviceID = "AA:01", nameHint = "YY-1")
        assertEquals(
            BMSConnectionLifecycleCoordinator.BeginRequestAction.CancelPeripheral("AA:01", 1L),
            cancelAct
        )
        assertTrue(coord.hasPendingCancel("AA:01"))

        val deferAct = coord.initiateCandidate(BMSDiscoveredCandidate.of("AA:01", "YY-1"), isSavedUUIDAttempt = true)
        assertEquals(
            BMSConnectionLifecycleCoordinator.InitiateAction.DeferUntilCancelDrains("AA:01", 2L),
            deferAct
        )

        // Stale notification from Attempt 1 must be ignored
        assertEquals(
            BMSConnectionLifecycleCoordinator.NotificationAction.IgnoreStale,
            coord.handleNotification("AA:01", chToken)
        )

        // Physical DID_DISCONNECT for Attempt 1 drains the cancel queue and immediately starts deferred Attempt 2
        val termAct = coord.handleTermination(
            peripheralKey = "AA:01",
            kind = BMSTerminationEventKind.DID_DISCONNECT,
            observedPhysicalState = BMSPhysicalPeripheralState.DISCONNECTED
        )
        assertEquals(
            BMSConnectionLifecycleCoordinator.TerminationAction.StartDeferredConnect("AA:01", 2L, true),
            termAct
        )
        assertFalse(coord.hasPendingCancel("AA:01"))
        assertEquals(2L, coord.activeLink?.attemptToken)
    }

    @Test
    fun lifecycleCoordinatorRequiresReconnectWhenChannelSwitchReusesNotifyCharacteristic() {
        val coord = BMSConnectionLifecycleCoordinator()
        coord.beginRequest(attemptToken = 10L, targetDeviceID = "AA:02", nameHint = "JK")
        coord.initiatePeripheral("AA:02", listOf("JK"), isSavedUUIDAttempt = true)
        val didConn = coord.handleDidConnect("AA:02") as BMSConnectionLifecycleCoordinator.DidConnectAction.ProceedDiscoverServices
        val notifyKey1 = BMSConnectionLifecycleCoordinator.notifyCharacteristicKey("FFE0", "FFE1")
        val notifyKey3 = BMSConnectionLifecycleCoordinator.notifyCharacteristicKey("FFE0", "FFE3")
        val sw0 = coord.beginChannelSwitch("AA:02", nextNotifyKey = notifyKey1) as BMSConnectionLifecycleCoordinator.ChannelSwitchAction.Switched
        coord.handleChannelReady("AA:02", sw0.channelToken)

        // Switching to a channel with a DISTINCT notify UUID succeeds in-place
        val sw1 = coord.beginChannelSwitch("AA:02", nextNotifyKey = notifyKey3)
        assertTrue(sw1 is BMSConnectionLifecycleCoordinator.ChannelSwitchAction.Switched)
        val sw1Token = (sw1 as BMSConnectionLifecycleCoordinator.ChannelSwitchAction.Switched).channelToken
        coord.handleChannelReady("AA:02", sw1Token)

        // NAV-26: Reusing an already-used notify UUID (non-adjacent FFE0|FFE1) requires physical reconnect
        val sw2 = coord.beginChannelSwitch("AA:02", nextNotifyKey = notifyKey1)
        assertEquals(
            BMSConnectionLifecycleCoordinator.ChannelSwitchAction.ReconnectRequired("AA:02", 10L),
            sw2
        )
    }

    // MARK: - YanyangBMSDriver Field-Level Freshness (NAV-08 / NAV-11)

    @Test
    fun yanyangFieldLevelFreshnessIsolatesPackPowerFromSocAndCapacityTimestamps() {
        val driver = YanyangBMSDriver()
        var tel = BMSTelemetry()

        // 1. At t=10.0, SOC/temp/cap frame sets socUpdatedUptimeSec and remainingCapacityUpdatedUptimeSec
        val (t1, r1) = driver.ingestNotification(
            makeYanyangSocTempCapReply(designDeciAh = 500, actualDeciAh = 400, soc = 80),
            tel,
            nowWallMs = 10_000L,
            uptimeSec = 10.0
        )
        tel = t1
        assertEquals(1, r1.validFrames)
        assertEquals(80, tel.socPercent)
        assertEquals(40.0, tel.remainingCapacityAh ?: 0.0, 0.01)
        assertEquals(10.0, tel.socUpdatedUptimeSec ?: -1.0, 1e-6)
        assertEquals(10.0, tel.remainingCapacityUpdatedUptimeSec ?: -1.0, 1e-6)
        assertFalse(tel.isRemainingCapacityDerivedFromSoc)

        // 2. At t=40.0, Pack frame updates voltage/current/power ONLY — MUST NOT refresh SOC/remAh timestamps!
        val (t2, r2) = driver.ingestNotification(
            makeYanyangPackReply(cellCount = 20, voltageMv = 75_000L, rawCurrentCentiADischargePos = 1000),
            tel,
            nowWallMs = 40_000L,
            uptimeSec = 40.0
        )
        tel = t2
        assertEquals(1, r2.validFrames)
        assertEquals(40.0, tel.effectivePowerUpdatedUptimeSec ?: -1.0, 1e-6)
        assertEquals(10.0, tel.effectiveSocUpdatedUptimeSec ?: -1.0, 1e-6)
        assertEquals(10.0, tel.effectiveRemainingCapacityUpdatedUptimeSec ?: -1.0, 1e-6)

        // 3. At t=50.0, 0% SOC with 0 Ah clears stale remainingCapacityAh to 0.0 (not retaining old 40.0Ah)
        val (t3, _) = driver.ingestNotification(
            makeYanyangSocTempCapReply(designDeciAh = 500, actualDeciAh = 0, soc = 0),
            tel,
            nowWallMs = 50_000L,
            uptimeSec = 50.0
        )
        assertEquals(0, t3.socPercent)
        assertEquals(0.0, t3.remainingCapacityAh ?: -1.0, 1e-6)
        assertEquals(50.0, t3.socUpdatedUptimeSec ?: -1.0, 1e-6)
        assertFalse(t3.isRemainingCapacityDerivedFromSoc)

        // 4. At t=60.0, positive SOC with 0 actualAh derives remainingCapacityAh from designAh*SOC and marks derived=true
        val (t4, _) = driver.ingestNotification(
            makeYanyangSocTempCapReply(designDeciAh = 500, actualDeciAh = 0, soc = 50),
            t3,
            nowWallMs = 60_000L,
            uptimeSec = 60.0
        )
        assertEquals(50, t4.socPercent)
        assertEquals(25.0, t4.remainingCapacityAh ?: -1.0, 0.01)
        assertNull(t4.remainingCapacityUpdatedUptimeSec)
        assertTrue(t4.isRemainingCapacityDerivedFromSoc)
    }

    // MARK: - SmartBMSBLEClient Atomic Envelopes, Target Mismatch & Stale Token Drop (NAV-11/14/16/17)

    @Test
    fun smartBmsClientEmitsAtomicEnvelopesAndDropsStaleAttemptCallbacks() {
        val transport = MockBMSBLETransport().apply {
            simulatedDeviceName = "YY-BCU20S"
            simulatedDeviceID = "AA:BB:CC:DD:EE:01"
            simulatedServiceUUID = "FFE0"
        }
        val envelopes = CopyOnWriteArrayList<BMSLiveUpdateEnvelope>()
        val connectedEvents = CopyOnWriteArrayList<Triple<String, String, Long>>()
        var nowSec = 100.0
        val client = SmartBMSBLEClient(
            transport = transport,
            timing = SmartBMSBLEClient.TimingConfig(0.05, 20.0, 5.0, 0.2, 1.0),
            clockSec = { nowSec }
        )
        client.onLiveUpdate = { envelopes.add(it) }
        client.onConnectedDeviceUpdatedWithGeneration = { name, id, gen ->
            connectedEvents.add(Triple(name, id, gen))
        }

        client.connect(
            BMSConfig(
                enabled = true,
                kind = BMSKind.YANYANG,
                preferredDeviceID = "AA:BB:CC:DD:EE:01",
                deviceNameHint = "YY-BCU20S",
                pollIntervalSec = 3.0
            )
        )
        client.syncBarrier()
        client.syncBarrier()

        val activeToken = transport.lastAttemptToken
        assertTrue(activeToken > 0L)
        assertTrue(client.state.isConnected)
        assertTrue(connectedEvents.isNotEmpty())
        val firstConnectedGen = connectedEvents.last().third
        assertTrue(firstConnectedGen > 0L)

        // Valid notification on active attempt token updates telemetry & emits envelope with matching generation
        transport.simulateNotification(activeToken, makeYanyangSocTempCapReply(500, 420, 84))
        client.syncBarrier()
        assertEquals(84, client.telemetry.socPercent)
        assertEquals("AA:BB:CC:DD:EE:01", client.telemetry.sourceDeviceUUID)
        assertTrue(envelopes.any { it.connectionGeneration == firstConnectedGen && it.telemetry.socPercent == 84 })

        // Stale notification on an old attempt token MUST be ignored completely (NAV-17)
        val staleToken = activeToken - 1L
        transport.simulateNotification(staleToken, makeYanyangSocTempCapReply(500, 100, 20))
        client.syncBarrier()
        assertEquals(84, client.telemetry.socPercent)

        // Envelopes must have monotonically non-decreasing generations
        for (i in 1 until envelopes.size) {
            assertTrue(
                "Generation regressed: ${envelopes[i - 1].connectionGeneration} -> ${envelopes[i].connectionGeneration}",
                envelopes[i].connectionGeneration >= envelopes[i - 1].connectionGeneration
            )
        }
        client.shutdown()
    }

    @Test
    fun smartBmsClientActivelyDisconnectsOnTargetDeviceMismatch() {
        val transport = MockBMSBLETransport().apply {
            simulatedDeviceName = "YY-BCU20S"
            simulatedDeviceID = "FF:FF:FF:FF:FF:99" // wrong device!
            simulatedServiceUUID = "FFE0"
            autoConnectOnRequest = false
        }
        val connectedEvents = CopyOnWriteArrayList<String>()
        val client = SmartBMSBLEClient(
            transport = transport,
            timing = SmartBMSBLEClient.TimingConfig(0.05, 20.0, 5.0, 5.0, 10.0),
            clockSec = { 200.0 }
        )
        client.onConnectedDeviceUpdatedWithGeneration = { _, id, _ -> connectedEvents.add(id) }

        client.connect(
            BMSConfig(
                enabled = true,
                kind = BMSKind.YANYANG,
                preferredDeviceID = "AA:BB:CC:DD:EE:01",
                deviceNameHint = "YY-BCU20S"
            )
        )
        client.syncBarrier()
        // Simulate BLE stack mistakenly connecting a same-name device with a different UUID
        transport.onConnectedAttempt?.invoke(transport.lastAttemptToken, "YY-BCU20S", "FF:FF:FF:FF:FF:99", "FFE0")
        client.syncBarrier()

        // NAV-14 / NAV-16: Mismatched peripheral must be actively disconnected and never reported as connected device
        assertFalse(client.state.isConnected)
        assertTrue(transport.disconnectCount >= 1)
        assertTrue(connectedEvents.isEmpty())
        assertNull(client.telemetry.socPercent)
        client.shutdown()
    }

    @Test
    fun smartBmsClientSameProtocolDeviceSwitchDisconnectsBumpsGenerationAndClearsStaleSoc() {
        val transport = MockBMSBLETransport().apply {
            simulatedDeviceName = "YY-PACK-A"
            simulatedDeviceID = "AA:BB:CC:DD:EE:01"
            simulatedServiceUUID = "FFE0"
        }
        val envelopes = CopyOnWriteArrayList<BMSLiveUpdateEnvelope>()
        var nowSec = 300.0
        val client = SmartBMSBLEClient(
            transport = transport,
            timing = SmartBMSBLEClient.TimingConfig(0.05, 20.0, 5.0, 0.2, 1.0),
            clockSec = { nowSec }
        )
        client.onLiveUpdate = { envelopes.add(it) }

        // 1. Connect to Yanyang A and receive 85% SOC
        val cfgA = BMSConfig(
            enabled = true,
            kind = BMSKind.YANYANG,
            preferredDeviceID = "AA:BB:CC:DD:EE:01",
            deviceNameHint = "YY-PACK-A",
            pollIntervalSec = 3.0
        )
        client.connect(cfgA)
        client.syncBarrier()
        client.syncBarrier()
        val tokenA = transport.lastAttemptToken
        val genA = client.connectionGeneration
        assertTrue(client.state.isConnected)
        transport.simulateNotification(tokenA, makeYanyangSocTempCapReply(500, 425, 85))
        client.syncBarrier()
        assertEquals(85, client.telemetry.socPercent)
        assertEquals("AA:BB:CC:DD:EE:01", client.telemetry.sourceDeviceUUID)

        // 2. Switch to same-protocol Yanyang B (20% SOC) via updateConfig -> must disconnect A,
        //    bump generation immediately, clear live readings, and connect B
        val disconnectsBeforeSwitch = transport.disconnectCount
        transport.simulatedDeviceName = "YY-PACK-B"
        transport.simulatedDeviceID = "AA:BB:CC:DD:EE:02"
        val cfgB = cfgA.copy(
            preferredDeviceID = "AA:BB:CC:DD:EE:02",
            deviceNameHint = "YY-PACK-B"
        )
        client.updateConfig(cfgB)
        client.syncBarrier()
        client.syncBarrier()

        assertTrue("Switching same-protocol target must actively disconnect old link", transport.disconnectCount > disconnectsBeforeSwitch)
        assertTrue("Connection generation must bump on target switch", client.connectionGeneration > genA)
        val clearedEnvelope = envelopes.firstOrNull { it.connectionGeneration > genA && it.telemetry.socPercent == null }
        assertNotNull("Must emit cleared-telemetry envelope immediately after bumping generation", clearedEnvelope)

        // Stale delayed packet from device A (old attempt token) must be dropped
        transport.simulateNotification(tokenA, makeYanyangSocTempCapReply(500, 425, 85))
        client.syncBarrier()
        assertNull("Stale 85% packet from device A must not repopulate telemetry", client.telemetry.socPercent)

        // Device B reports 20% SOC on its new attempt token
        val tokenB = transport.lastAttemptToken
        assertTrue(tokenB > tokenA)
        transport.simulateNotification(tokenB, makeYanyangSocTempCapReply(500, 100, 20))
        client.syncBarrier()
        assertEquals(20, client.telemetry.socPercent)
        assertEquals("AA:BB:CC:DD:EE:02", client.telemetry.sourceDeviceUUID)
        assertTrue(envelopes.last().connectionGeneration > genA)
        client.shutdown()
    }

    @Test
    fun yanyangBackupChannelFallbackSucceedsWhenFfe0SilentAndTriggersReconnectWhenExhausted() {
        // 1. Coordinator channel-advance predicate (P2-01): relies on remainingChannelCount, never additionalChannels
        assertTrue(BMSConnectionLifecycleCoordinator.canAdvanceToNextReadChannel(isConnected = true, isNotifiedReady = true, remainingChannelCount = 1))
        assertFalse(BMSConnectionLifecycleCoordinator.canAdvanceToNextReadChannel(isConnected = true, isNotifiedReady = true, remainingChannelCount = 0))
        assertFalse(BMSConnectionLifecycleCoordinator.canAdvanceToNextReadChannel(isConnected = false, isNotifiedReady = true, remainingChannelCount = 2))
        assertFalse(BMSConnectionLifecycleCoordinator.canAdvanceToNextReadChannel(isConnected = true, isNotifiedReady = false, remainingChannelCount = 2))

        // 2. End-to-end SmartBMSBLEClient: FFE0 silent -> channel switch to FFF0 succeeds without reconnect -> frames decode
        var switchCount1 = 0
        val transport = MockBMSBLETransport().apply {
            simulatedDeviceName = "YY-BCU20S"
            simulatedDeviceID = "AA:BB:CC:DD:EE:03"
            simulatedServiceUUID = "FFE0"
            onTryNextReadChannel = {
                switchCount1 += 1
                true
            }
        }
        var nowSec = 500.0
        val client = SmartBMSBLEClient(
            transport = transport,
            timing = SmartBMSBLEClient.TimingConfig(
                watchdogTickSec = 0.03,
                staleFrameMinTimeoutSec = 1.0,
                writeModeFlipTimeoutSec = 0.3,
                reconnectBaseDelaySec = 0.05,
                reconnectMaxDelaySec = 0.1
            ),
            clockSec = { nowSec }
        )
        client.connect(
            BMSConfig(
                enabled = true,
                kind = BMSKind.YANYANG,
                preferredDeviceID = "AA:BB:CC:DD:EE:03",
                deviceNameHint = "YY-BCU20S",
                pollIntervalSec = 1.0
            )
        )
        client.syncBarrier()
        client.syncBarrier()
        assertEquals(1, transport.connectCount)
        val token1 = transport.lastAttemptToken

        // FFE0 receives no frames past staleTimeout (max(1.0, 1.5*4.0) = 6.0s) -> triggers tryNextReadChannel (FFE0 -> FFF0)
        nowSec += 6.5
        val deadlineSwitch = System.currentTimeMillis() + 1500L
        while (System.currentTimeMillis() < deadlineSwitch && switchCount1 < 1) {
            Thread.sleep(20)
        }
        assertTrue("Silent FFE0 must invoke backup channel fallback", switchCount1 >= 1)
        assertEquals("Successful FFF0 fallback should not force a full reconnect", 1, transport.connectCount)

        // Backup channel FFF0 completes ready callback and returns valid Yanyang SOC frame
        transport.onConnectedAttempt?.invoke(token1, "YY-BCU20S", "AA:BB:CC:DD:EE:03", "FFF0")
        client.syncBarrier()
        transport.simulateNotification(token1, makeYanyangSocTempCapReply(500, 350, 70))
        client.syncBarrier()
        assertEquals(70, client.telemetry.socPercent)
        client.shutdown()

        // 3. When all backup channels are exhausted (tryNextReadChannel returns false), upper layer triggers reconnect
        var switchCount2 = 0
        val exhaustedTransport = MockBMSBLETransport().apply {
            simulatedDeviceName = "YY-BCU20S"
            simulatedDeviceID = "AA:BB:CC:DD:EE:04"
            simulatedServiceUUID = "FFE0"
            onTryNextReadChannel = {
                switchCount2 += 1
                false
            }
        }
        var nowSec2 = 600.0
        val exhaustedClient = SmartBMSBLEClient(
            transport = exhaustedTransport,
            timing = SmartBMSBLEClient.TimingConfig(
                watchdogTickSec = 0.03,
                staleFrameMinTimeoutSec = 1.0,
                writeModeFlipTimeoutSec = 0.3,
                reconnectBaseDelaySec = 0.05,
                reconnectMaxDelaySec = 0.1
            ),
            clockSec = { nowSec2 }
        )
        exhaustedClient.connect(
            BMSConfig(
                enabled = true,
                kind = BMSKind.YANYANG,
                preferredDeviceID = "AA:BB:CC:DD:EE:04",
                deviceNameHint = "YY-BCU20S",
                pollIntervalSec = 1.0
            )
        )
        exhaustedClient.syncBarrier()
        exhaustedClient.syncBarrier()
        assertEquals(1, exhaustedTransport.connectCount)

        nowSec2 += 6.5
        val deadlineReconnect = System.currentTimeMillis() + 1500L
        while (System.currentTimeMillis() < deadlineReconnect && exhaustedTransport.connectCount < 2) {
            Thread.sleep(20)
        }
        assertTrue("Exhausted channel list must trigger tryNextReadChannel", switchCount2 >= 1)
        assertTrue("Exhausted channel fallback returning false must trigger upper-layer reconnect", exhaustedTransport.connectCount >= 2)
        exhaustedClient.shutdown()
    }
}
