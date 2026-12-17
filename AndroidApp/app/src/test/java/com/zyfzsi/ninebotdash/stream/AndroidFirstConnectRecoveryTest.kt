package com.zyfzsi.ninebotdash.stream

import com.zyfzsi.ninebotdash.core.custom.FirstConnectWiFiRecoveryState
import com.zyfzsi.ninebotdash.stream.AndroidNinebotStreamer.Companion.ProactiveNoReplyAction
import org.junit.Assert.assertEquals
import org.junit.Test

class AndroidFirstConnectRecoveryTest {

    @Test
    fun firstConnectTriggersAtEightSecondsAndFollowsSteppedLadder() {
        val state = FirstConnectWiFiRecoveryState()
        val startedAt = 100.0
        var lastSocketRecoveryTime = startedAt - 5.5
        var consecutiveNoReplyRecoveries = 0

        assertEquals(
            ProactiveNoReplyAction.None,
            AndroidNinebotStreamer.evaluateProactiveNoReplyAction(
                startedAt = startedAt,
                lastHeartbeatReply = null,
                lastSocketRecoveryTime = lastSocketRecoveryTime,
                consecutiveNoReplyRecoveries = consecutiveNoReplyRecoveries,
                hasPortConflict = false,
                firstConnectState = state,
                now = 107.9
            )
        )

        val expectedTriggerTimes = listOf(108.0, 110.0, 116.0, 131.0, 161.0, 191.0)
        val triggeredTimes = mutableListOf<Double>()

        for (tick in 100..200) {
            val now = tick.toDouble()
            val action = AndroidNinebotStreamer.evaluateProactiveNoReplyAction(
                startedAt = startedAt,
                lastHeartbeatReply = null,
                lastSocketRecoveryTime = lastSocketRecoveryTime,
                consecutiveNoReplyRecoveries = consecutiveNoReplyRecoveries,
                hasPortConflict = false,
                firstConnectState = state,
                now = now
            )
            if (action is ProactiveNoReplyAction.FirstConnectNoHeartbeat) {
                assertEquals(triggeredTimes.size + 1, action.attemptNumber)
                triggeredTimes.add(now)
                lastSocketRecoveryTime = now
                consecutiveNoReplyRecoveries += 1
                state.recordRecoveryTriggered(now)
            } else {
                assertEquals(ProactiveNoReplyAction.None, action)
            }
        }

        assertEquals(expectedTriggerTimes, triggeredTimes)
    }

    @Test
    fun afterFirstHeartbeatAndResetSubsequentSilenceTriggersHeartbeatLost() {
        val state = FirstConnectWiFiRecoveryState()
        val startedAt = 100.0
        state.recordRecoveryTriggered(108.0)

        // First heartbeat arrives at t=109 -> state & consecutiveNoReplyRecoveries reset
        val lastHeartbeatReply = 109.0
        state.reset()
        val consecutiveNoReplyRecoveries = 0

        assertEquals(
            ProactiveNoReplyAction.None,
            AndroidNinebotStreamer.evaluateProactiveNoReplyAction(
                startedAt = startedAt,
                lastHeartbeatReply = lastHeartbeatReply,
                lastSocketRecoveryTime = 108.0,
                consecutiveNoReplyRecoveries = consecutiveNoReplyRecoveries,
                hasPortConflict = false,
                firstConnectState = state,
                now = 116.9
            )
        )

        assertEquals(
            ProactiveNoReplyAction.HeartbeatLost(8),
            AndroidNinebotStreamer.evaluateProactiveNoReplyAction(
                startedAt = startedAt,
                lastHeartbeatReply = lastHeartbeatReply,
                lastSocketRecoveryTime = 108.0,
                consecutiveNoReplyRecoveries = consecutiveNoReplyRecoveries,
                hasPortConflict = false,
                firstConnectState = state,
                now = 117.0
            )
        )
    }

    @Test
    fun portConflictTakesPrecedenceOverFirstConnectRecovery() {
        val state = FirstConnectWiFiRecoveryState()
        val action = AndroidNinebotStreamer.evaluateProactiveNoReplyAction(
            startedAt = 100.0,
            lastHeartbeatReply = null,
            lastSocketRecoveryTime = 94.5,
            consecutiveNoReplyRecoveries = 0,
            hasPortConflict = true,
            firstConnectState = state,
            now = 108.0
        )
        assertEquals(ProactiveNoReplyAction.PortConflictNoReply, action)
    }

    @Test
    fun unsupportedOrAwaitingP2pLinkSuppressesRecovery() {
        val state = FirstConnectWiFiRecoveryState()
        assertEquals(
            ProactiveNoReplyAction.None,
            AndroidNinebotStreamer.evaluateProactiveNoReplyAction(
                startedAt = 100.0,
                lastHeartbeatReply = null,
                lastSocketRecoveryTime = 94.5,
                consecutiveNoReplyRecoveries = 0,
                hasPortConflict = false,
                firstConnectState = state,
                now = 120.0,
                unsupportedDashboardDetected = true
            )
        )
        assertEquals(
            ProactiveNoReplyAction.None,
            AndroidNinebotStreamer.evaluateProactiveNoReplyAction(
                startedAt = 100.0,
                lastHeartbeatReply = null,
                lastSocketRecoveryTime = 94.5,
                consecutiveNoReplyRecoveries = 0,
                hasPortConflict = false,
                firstConnectState = state,
                now = 120.0,
                awaitingP2pLink = true
            )
        )
    }

    @Test
    fun failedSocketRebuildDoesNotAdvanceAttemptCount() {
        val state = FirstConnectWiFiRecoveryState()
        val firstAction = AndroidNinebotStreamer.evaluateProactiveNoReplyAction(
            startedAt = 100.0,
            lastHeartbeatReply = null,
            lastSocketRecoveryTime = 94.5,
            consecutiveNoReplyRecoveries = 0,
            hasPortConflict = false,
            firstConnectState = state,
            now = 108.0
        )
        assertEquals(ProactiveNoReplyAction.FirstConnectNoHeartbeat(1), firstAction)

        // Simulate attemptSocketRecoveryOnWorker returning false (do NOT call recordRecoveryTriggered)
        assertEquals(0, state.attemptCount)

        val retryAction = AndroidNinebotStreamer.evaluateProactiveNoReplyAction(
            startedAt = 100.0,
            lastHeartbeatReply = null,
            lastSocketRecoveryTime = 108.0,
            consecutiveNoReplyRecoveries = 1,
            hasPortConflict = false,
            firstConnectState = state,
            now = 110.0
        )
        assertEquals(ProactiveNoReplyAction.FirstConnectNoHeartbeat(1), retryAction)
    }
}
