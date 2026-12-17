package com.zyfzsi.ninebotdash.core.custom

import com.zyfzsi.ninebotdash.core.ble.BLEAdapterState
import com.zyfzsi.ninebotdash.core.ble.BLEDiscoveredDevice
import com.zyfzsi.ninebotdash.core.controller.ControllerBLEProfile
import com.zyfzsi.ninebotdash.core.controller.ControllerBLETransport
import com.zyfzsi.ninebotdash.core.controller.ExternalControllerBLEClient
import com.zyfzsi.ninebotdash.core.controller.ExternalControllerConfig
import com.zyfzsi.ninebotdash.core.controller.ExternalControllerKind
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ReconnectBackoffPolicyTest {

    @Test
    fun constantsMatchIosSpec() {
        assertEquals(60_000L, ReconnectBackoffPolicy.SHORT_WINDOW_MS)
        assertEquals(600_000L, ReconnectBackoffPolicy.MEDIUM_WINDOW_MS)
        assertArrayEquals(
            longArrayOf(2_000L, 4_000L, 8_000L, 15_000L),
            ReconnectBackoffPolicy.SHORT_DELAYS_MS
        )
        assertArrayEquals(
            longArrayOf(30_000L, 60_000L),
            ReconnectBackoffPolicy.MEDIUM_DELAYS_MS
        )
        assertEquals(180_000L, ReconnectBackoffPolicy.LONG_FOREGROUND_DELAY_MS)
        assertEquals(300_000L, ReconnectBackoffPolicy.LONG_BACKGROUND_DELAY_MS)
        assertEquals(12_000L, ReconnectBackoffPolicy.FALLBACK_SCAN_WINDOW_MS)
        assertEquals(3_000L, ReconnectBackoffPolicy.CONNECTED_REPROBE_FAST_INTERVAL_MS)
        assertEquals(15_000L, ReconnectBackoffPolicy.CONNECTED_REPROBE_SLOW_INTERVAL_MS)
        assertEquals(60_000L, ReconnectBackoffPolicy.CONNECTED_REPROBE_SLOWDOWN_AFTER_MS)
        assertEquals(60_000L, ReconnectBackoffPolicy.WAKE_LOCK_RELEASE_NO_HEARTBEAT_MS)
    }

    @Test
    fun threeStageLadderForegroundAndBackground() {
        val tracker = ReconnectBackoffTracker()

        // Stage 1: Short disconnect (0 ..< 60s) -> 2s, 4s, 8s, 15s, 15s
        val d1 = tracker.nextDelay(nowMs = 100_000L, isBackground = false)
        assertEquals(ReconnectBackoffStage.SHORT, d1.stage)
        assertEquals(2_000L, d1.delayMs)
        assertEquals(1, d1.totalAttempt)

        val d2 = tracker.nextDelay(nowMs = 102_000L, isBackground = false)
        assertEquals(ReconnectBackoffStage.SHORT, d2.stage)
        assertEquals(4_000L, d2.delayMs)

        val d3 = tracker.nextDelay(nowMs = 106_000L, isBackground = false)
        assertEquals(ReconnectBackoffStage.SHORT, d3.stage)
        assertEquals(8_000L, d3.delayMs)

        val d4 = tracker.nextDelay(nowMs = 114_000L, isBackground = false)
        assertEquals(ReconnectBackoffStage.SHORT, d4.stage)
        assertEquals(15_000L, d4.delayMs)

        val d5 = tracker.nextDelay(nowMs = 129_000L, isBackground = false)
        assertEquals(ReconnectBackoffStage.SHORT, d5.stage)
        assertEquals(15_000L, d5.delayMs)

        // Stage 2: Medium disconnect (60 ..< 600s) -> 30s, 60s, 60s
        val m1 = tracker.nextDelay(nowMs = 160_000L, isBackground = false)
        assertEquals(ReconnectBackoffStage.MEDIUM, m1.stage)
        assertEquals(30_000L, m1.delayMs)
        assertEquals(1, m1.attemptInStage)

        val m2 = tracker.nextDelay(nowMs = 190_000L, isBackground = false)
        assertEquals(ReconnectBackoffStage.MEDIUM, m2.stage)
        assertEquals(60_000L, m2.delayMs)

        val m3 = tracker.nextDelay(nowMs = 250_000L, isBackground = true)
        assertEquals(ReconnectBackoffStage.MEDIUM, m3.stage)
        assertEquals(60_000L, m3.delayMs)

        // Stage 3: Long disconnect (>= 600s) -> foreground 180s, background 300s
        val lFg = tracker.nextDelay(nowMs = 700_000L, isBackground = false)
        assertEquals(ReconnectBackoffStage.LONG, lFg.stage)
        assertEquals(180_000L, lFg.delayMs)

        val lBg = tracker.nextDelay(nowMs = 880_000L, isBackground = true)
        assertEquals(ReconnectBackoffStage.LONG, lBg.stage)
        assertEquals(300_000L, lBg.delayMs)
        assertEquals(ReconnectBackoffStage.LONG, tracker.snapshot.currentStage)
        assertEquals(10, tracker.snapshot.totalAttempts)
    }

    @Test
    fun resetRestoresShortStageImmediately() {
        val tracker = ReconnectBackoffTracker()
        tracker.nextDelay(nowMs = 100_000L, isBackground = false)
        val longDecision = tracker.nextDelay(nowMs = 800_000L, isBackground = true)
        assertEquals(ReconnectBackoffStage.LONG, longDecision.stage)
        assertEquals(300_000L, longDecision.delayMs)

        tracker.reset()
        assertNull(tracker.snapshot.disconnectStartedAtMs)
        assertEquals(0, tracker.snapshot.totalAttempts)
        assertEquals(ReconnectBackoffStage.SHORT, tracker.snapshot.currentStage)

        val recovered = tracker.nextDelay(nowMs = 805_000L, isBackground = false)
        assertEquals(ReconnectBackoffStage.SHORT, recovered.stage)
        assertEquals(2_000L, recovered.delayMs)
        assertEquals(1, recovered.totalAttempt)
    }

    @Test
    fun connectedReprobeSlowdownAndPowerLockThreshold() {
        assertEquals(3_000L, ReconnectBackoffPolicy.connectedReprobeIntervalMs(0L))
        assertEquals(3_000L, ReconnectBackoffPolicy.connectedReprobeIntervalMs(59_999L))
        assertEquals(15_000L, ReconnectBackoffPolicy.connectedReprobeIntervalMs(60_000L))
        assertEquals(15_000L, ReconnectBackoffPolicy.connectedReprobeIntervalMs(180_000L))

        val tracker = ConnectedReprobeTracker()
        tracker.start(nowMs = 500_000L)
        assertFalse(tracker.isSlowedDown)
        assertEquals(3_000L, tracker.nextIntervalMs(559_000L))
        assertFalse(tracker.isSlowedDown)
        assertEquals(15_000L, tracker.nextIntervalMs(560_000L))
        assertTrue(tracker.isSlowedDown)

        tracker.reset()
        assertFalse(tracker.isSlowedDown)
        tracker.start(nowMs = 565_000L)
        assertEquals(3_000L, tracker.nextIntervalMs(568_000L))
        assertFalse(tracker.isSlowedDown)

        assertFalse(ReconnectBackoffPolicy.shouldReleasePowerLocks(0L))
        assertFalse(ReconnectBackoffPolicy.shouldReleasePowerLocks(59_999L))
        assertTrue(ReconnectBackoffPolicy.shouldReleasePowerLocks(60_000L))
        assertTrue(ReconnectBackoffPolicy.shouldReleasePowerLocks(120_000L))
    }

    @Test
    fun externalControllerClientForegroundReturnResetsLongBackoffAndReconnectsImmediately() {
        class RecordingControllerTransport : ControllerBLETransport {
            override var adapterState: BLEAdapterState = BLEAdapterState.POWERED_ON
            override var onDiscoveredDevice: ((BLEDiscoveredDevice) -> Unit)? = null
            override var onConnected: ((Long, String, String) -> Unit)? = null
            override var onDisconnected: ((Long, String?) -> Unit)? = null
            override var onNotification: ((Long, ByteArray) -> Unit)? = null
            override var onLog: ((String) -> Unit)? = null

            private val lock = Any()
            var connectCount: Int = 0
                private set
            var lastAttemptToken: Long = 0L
                private set

            override fun startScan() {}
            override fun stopScan() {}
            override fun connect(
                deviceID: String?,
                nameHint: String,
                profile: ControllerBLEProfile,
                attemptToken: Long
            ) {
                synchronized(lock) {
                    connectCount += 1
                    lastAttemptToken = attemptToken
                }
            }

            override fun disconnect() {}
            override fun writeWithoutResponse(data: ByteArray) {}

            fun simulateDisconnect(reason: String) {
                val token = synchronized(lock) { lastAttemptToken }
                onDisconnected?.invoke(token, reason)
            }
        }

        val transport = RecordingControllerTransport()
        var currentUptimeSec = 1000.0
        val logs = mutableListOf<String>()

        val client = ExternalControllerBLEClient(
            transport = transport,
            timing = ExternalControllerBLEClient.TimingConfig.STANDARD,
            clockSec = { currentUptimeSec }
        )
        client.onLog = { logs.add(it) }

        val config = ExternalControllerConfig(
            enabled = true,
            kind = ExternalControllerKind.FARDRIVER,
            deviceNameHint = "FD-TEST"
        )
        client.connect(config)
        client.syncBarrier()
        assertEquals(1, transport.connectCount)

        // First disconnect at t=1000 -> short stage (2.0s)
        transport.simulateDisconnect("链路断开")
        client.syncBarrier()
        assertTrue(logs.any { it.contains("2.0s") && it.contains("[backoff=short]") })

        // Long disconnect (> 600s elapsed) -> long stage (180.0s)
        currentUptimeSec = 1700.0
        transport.simulateDisconnect("长期失联")
        client.syncBarrier()
        assertTrue(logs.any { it.contains("180.0s") && it.contains("[backoff=long]") })
        val countBeforeForeground = transport.connectCount

        // Enter background then return to foreground -> immediately cancels 180s timer, resets backoff, and reconnects
        client.setBackgroundStandbyMode(true)
        client.syncBarrier()
        client.setBackgroundStandbyMode(false)
        client.syncBarrier()
        assertEquals(countBeforeForeground + 1, transport.connectCount)

        // Subsequent disconnect starts fresh at short stage (2.0s)
        logs.clear()
        currentUptimeSec = 1705.0
        transport.simulateDisconnect("重连失败")
        client.syncBarrier()
        assertTrue(logs.any { it.contains("2.0s") && it.contains("[backoff=short]") })

        client.disconnect()
        client.syncBarrier()
    }
}
