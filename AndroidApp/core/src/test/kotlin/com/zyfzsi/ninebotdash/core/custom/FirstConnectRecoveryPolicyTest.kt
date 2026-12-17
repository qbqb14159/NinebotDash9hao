package com.zyfzsi.ninebotdash.core.custom

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class FirstConnectRecoveryPolicyTest {

    @Test
    fun policyConstantsMatchIosAndAndroidSpec() {
        assertEquals(8_000L, FirstConnectRecoveryPolicy.NINEBOT_GATT_SETUP_TIMEOUT_MS)
        assertEquals(15_000L, FirstConnectRecoveryPolicy.SAVED_MAC_GATT_CONNECT_TIMEOUT_MS)
        assertEquals(8.0, FirstConnectRecoveryPolicy.WIFI_FIRST_HEARTBEAT_INITIAL_WAIT_SEC, 1e-9)
        assertArrayEquals(
            doubleArrayOf(2.0, 6.0, 15.0, 30.0),
            FirstConnectRecoveryPolicy.WIFI_FIRST_CONNECT_COOLDOWN_LADDER_SEC,
            1e-9
        )
    }

    @Test
    fun cooldownLadderClampsAtThirtySeconds() {
        assertEquals(0.0, FirstConnectRecoveryPolicy.cooldownSec(0), 1e-9)
        assertEquals(0.0, FirstConnectRecoveryPolicy.cooldownSec(-1), 1e-9)
        assertEquals(2.0, FirstConnectRecoveryPolicy.cooldownSec(1), 1e-9)
        assertEquals(6.0, FirstConnectRecoveryPolicy.cooldownSec(2), 1e-9)
        assertEquals(15.0, FirstConnectRecoveryPolicy.cooldownSec(3), 1e-9)
        assertEquals(30.0, FirstConnectRecoveryPolicy.cooldownSec(4), 1e-9)
        assertEquals(30.0, FirstConnectRecoveryPolicy.cooldownSec(5), 1e-9)
        assertEquals(30.0, FirstConnectRecoveryPolicy.cooldownSec(10), 1e-9)
    }

    @Test
    fun initialEightSecondWaitBoundary() {
        val state = FirstConnectWiFiRecoveryState()
        val startedAt = 100.0

        assertFalse(
            state.shouldTriggerRecovery(
                startedAt = startedAt,
                now = 107.99,
                hasReceivedHeartbeat = false
            )
        )
        assertNull(state.nextAttemptNumber(startedAt = startedAt, lastHeartbeatReply = null, now = 107.99))

        assertTrue(
            state.shouldTriggerRecovery(
                startedAt = startedAt,
                now = 108.0,
                hasReceivedHeartbeat = false
            )
        )
        assertEquals(1, state.nextAttemptNumber(startedAt = startedAt, lastHeartbeatReply = null, now = 108.0))
    }

    @Test
    fun steppedRecoveryTimelineMatchesLadder() {
        val state = FirstConnectWiFiRecoveryState()
        val startedAt = 100.0
        val expectedTriggerTimes = listOf(108.0, 110.0, 116.0, 131.0, 161.0, 191.0)
        val triggered = mutableListOf<Double>()

        for (tick in 100..200) {
            val now = tick.toDouble()
            val attempt = state.nextAttemptNumber(
                startedAt = startedAt,
                lastHeartbeatReply = null,
                now = now
            )
            if (attempt != null) {
                assertEquals(triggered.size + 1, attempt)
                triggered.add(now)
                state.recordRecoveryTriggered(now)
            }
        }

        assertEquals(expectedTriggerTimes, triggered)
        assertEquals(6, state.attemptCount)
        assertEquals(191.0, state.lastRecoveryAt!!, 1e-9)
    }

    @Test
    fun suppressedWhenHeartbeatReceivedOrPortConflictPresent() {
        val state = FirstConnectWiFiRecoveryState()
        val startedAt = 100.0

        assertFalse(
            state.shouldTriggerRecovery(
                startedAt = startedAt,
                now = 120.0,
                hasReceivedHeartbeat = true,
                hasPortConflict = false
            )
        )
        assertNull(state.nextAttemptNumber(startedAt = startedAt, lastHeartbeatReply = 105.0, now = 120.0))

        assertFalse(
            state.shouldTriggerRecovery(
                startedAt = startedAt,
                now = 120.0,
                hasReceivedHeartbeat = false,
                hasPortConflict = true
            )
        )
        assertNull(
            state.nextAttemptNumber(
                startedAt = startedAt,
                lastHeartbeatReply = null,
                now = 120.0,
                hasPortConflict = true
            )
        )
    }

    @Test
    fun resetClearsAttemptCountAndTimestamp() {
        val state = FirstConnectWiFiRecoveryState()
        state.recordRecoveryTriggered(108.0)
        state.recordRecoveryTriggered(110.0)
        assertEquals(2, state.attemptCount)
        assertEquals(110.0, state.lastRecoveryAt!!, 1e-9)

        state.reset()
        assertEquals(0, state.attemptCount)
        assertNull(state.lastRecoveryAt)
        assertEquals(1, state.nextAttemptNumber(startedAt = 200.0, lastHeartbeatReply = null, now = 208.0))
    }
}
