// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import com.zyfzsi.ninebotdash.core.bms.YanyangBMSDriver
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Phase 2 Codex review regression tests (core module):
 * - Scenario 13: YanyangPollScheduler degraded >= 2.0s spacing & fairness guard
 * - Scenario 14 (core): YanyangBMSDriver degraded spacing after 3 consecutive timeouts
 */
class YanyangDriverCodexRegressionTest {

    @Test
    fun cellsUseOnlyMovingIdleSlotsAndRespectPackAndDueGroups() {
        val scheduler = YanyangPollScheduler()
        YanyangPollGroup.values().forEach { scheduler.recordSuccess(it, 0.0) }
        scheduler.recordSuccess(YanyangPollGroup.PACK, 1.8)
        assertTrue(scheduler.nextPollPlan(1.99, true).delaySec > 0.0)
        assertTrue(scheduler.nextPollPlan(2.0, false).delaySec > 0.0)
        assertEquals(YanyangPollGroup.CELLS, scheduler.nextPollPlan(2.0, true).group)
        assertEquals(0.0, scheduler.nextPollPlan(2.0, true).delaySec, 0.0)
        assertEquals(YanyangPollGroup.PACK, scheduler.nextPollPlan(2.26, true).group)
        assertEquals(YanyangPollGroup.PACK, scheduler.nextPollPlan(2.5, true).group)

        scheduler.recordSuccess(YanyangPollGroup.PACK, 4.0)
        assertEquals(YanyangPollGroup.SOC_TEMP_CAP, scheduler.nextPollPlan(4.0, true).group)
        scheduler.recordSuccess(YanyangPollGroup.SOC_TEMP_CAP, 9.9)
        scheduler.recordSuccess(YanyangPollGroup.CELLS, 7.0)
        scheduler.recordSuccess(YanyangPollGroup.PACK, 9.9)
        assertEquals(YanyangPollGroup.STATUS_FAULT, scheduler.nextPollPlan(10.0, true).group)
        scheduler.recordSuccess(YanyangPollGroup.STATUS_FAULT, 10.0)
        assertEquals(YanyangPollGroup.BALANCING, scheduler.nextPollPlan(10.0, true).group)
        scheduler.recordSuccess(YanyangPollGroup.BALANCING, 10.0)
        scheduler.recordSuccess(YanyangPollGroup.PACK, 17.0)
        scheduler.recordSuccess(YanyangPollGroup.SOC_TEMP_CAP, 17.0)
        assertEquals(YanyangPollGroup.CELLS, scheduler.nextPollPlan(17.0, false).group)
    }

    @Test
    fun cellsBackOffInStagesAndOnlyRealCellSuccessesRestoreFasterPolling() {
        val scheduler = YanyangPollScheduler()
        fun cellsDue(now: Double): Boolean {
            for (group in YanyangPollGroup.values()) {
                if (group != YanyangPollGroup.CELLS) scheduler.recordSuccess(group, now)
            }
            val plan = scheduler.nextPollPlan(now, true)
            return plan.group == YanyangPollGroup.CELLS && plan.delaySec == 0.0
        }

        scheduler.recordAttempt(YanyangPollGroup.CELLS, 0.0)
        scheduler.recordTimeout(1.5)
        assertFalse(cellsDue(4.9))
        assertTrue(cellsDue(5.0))
        scheduler.recordAttempt(YanyangPollGroup.CELLS, 5.0)
        scheduler.backOffCellPolling()
        assertFalse(cellsDue(10.0))
        assertTrue(cellsDue(15.0))
        scheduler.recordSuccess(YanyangPollGroup.CELLS, 15.1)
        assertFalse(cellsDue(21.0))
        scheduler.recordSuccess(YanyangPollGroup.CELLS, 25.2)
        assertFalse(cellsDue(28.0))
        assertTrue(cellsDue(30.3))
        scheduler.recordSuccess(YanyangPollGroup.CELLS, 30.4)
        assertFalse(cellsDue(33.0))
        scheduler.recordSuccess(YanyangPollGroup.CELLS, 35.5)
        assertTrue(cellsDue(37.5))
    }

    @Test
    fun p2_01_schedulerDegradedBackoffEnforcesTwoSecondSpacingBetweenAttempts() {
        val scheduler = YanyangPollScheduler()
        scheduler.recordSuccess(YanyangPollGroup.PACK, nowSec = 10.0)
        scheduler.recordSuccess(YanyangPollGroup.SOC_TEMP_CAP, nowSec = 12.0)
        scheduler.recordSuccess(YanyangPollGroup.CELLS, nowSec = 10.0)
        scheduler.recordSuccess(YanyangPollGroup.STATUS_FAULT, nowSec = 10.0)
        scheduler.recordSuccess(YanyangPollGroup.BALANCING, nowSec = 10.0)

        // 3 consecutive PACK attempts + timeouts -> enters degraded mode (2.0s interval)
        scheduler.recordAttempt(YanyangPollGroup.PACK, nowSec = 11.0)
        scheduler.recordTimeout(nowSec = 11.0)
        scheduler.recordAttempt(YanyangPollGroup.PACK, nowSec = 12.5)
        scheduler.recordTimeout(nowSec = 12.5)
        scheduler.recordAttempt(YanyangPollGroup.PACK, nowSec = 14.0)
        scheduler.recordTimeout(nowSec = 14.0)
        assertTrue(scheduler.isFallbackDegraded)

        // At t=14.5 (only 0.5s after attempt at 14.0), pack MUST wait ~1.5s remaining (>= 2.0s total spacing).
        val planTooSoon = scheduler.nextPollPlan(nowSec = 14.5, isMoving = true)
        assertEquals(YanyangPollGroup.PACK, planTooSoon.group)
        assertTrue(
            "Expected degraded backoff delaySec >= 1.4s at t=14.5 after attempt at 14.0, got ${planTooSoon.delaySec}",
            planTooSoon.delaySec >= 1.4
        )

        // At t=16.0 (2.0s after attempt at 14.0), pack becomes due again.
        val planDue = scheduler.nextPollPlan(nowSec = 16.0, isMoving = true)
        assertEquals(YanyangPollGroup.PACK, planDue.group)
        assertEquals(0.0, planDue.delaySec, 1e-6)
    }

    @Test
    fun p2_01_schedulerFairnessGuardYieldsToDueSecondaryAfterTwoConsecutivePackPolls() {
        val scheduler = YanyangPollScheduler()
        // All groups succeed at t=0.0
        scheduler.recordSuccess(YanyangPollGroup.PACK, nowSec = 0.0)
        scheduler.recordSuccess(YanyangPollGroup.SOC_TEMP_CAP, nowSec = 0.0)
        scheduler.recordSuccess(YanyangPollGroup.CELLS, nowSec = 0.0)
        scheduler.recordSuccess(YanyangPollGroup.STATUS_FAULT, nowSec = 0.0)
        scheduler.recordSuccess(YanyangPollGroup.BALANCING, nowSec = 0.0)

        // Perform 2 consecutive PACK polls (e.g. at t=1.0 and t=2.0)
        scheduler.recordAttempt(YanyangPollGroup.PACK, nowSec = 1.0)
        scheduler.recordSuccess(YanyangPollGroup.PACK, nowSec = 1.1)
        scheduler.recordAttempt(YanyangPollGroup.PACK, nowSec = 2.0)
        scheduler.recordSuccess(YanyangPollGroup.PACK, nowSec = 2.1)
        assertTrue(scheduler.consecutivePackPollsSinceSecondary >= 2)
        assertFalse(scheduler.isFallbackDegraded)

        // At t=5.0, BOTH PACK (interval 0.6s) and SOC_TEMP_CAP (interval 4.0s) are overdue.
        // Fairness guard must yield to SOC_TEMP_CAP instead of starving it behind PACK.
        val plan = scheduler.nextPollPlan(nowSec = 5.0, isMoving = true)
        assertEquals(YanyangPollGroup.SOC_TEMP_CAP, plan.group)
        assertEquals(0.0, plan.delaySec, 1e-6)

        // After secondary poll is attempted/succeeded, counter resets and PACK can resume.
        scheduler.recordAttempt(YanyangPollGroup.SOC_TEMP_CAP, nowSec = 5.0)
        scheduler.recordSuccess(YanyangPollGroup.SOC_TEMP_CAP, nowSec = 5.1)
        assertEquals(0, scheduler.consecutivePackPollsSinceSecondary)
        val nextPlan = scheduler.nextPollPlan(nowSec = 5.2, isMoving = true)
        assertEquals(YanyangPollGroup.PACK, nextPlan.group)
    }

    @Test
    fun p2_01_yanyangDriverEnforcesDegradedSpacingAfterThreeConsecutiveTimeouts() {
        val driver = YanyangBMSDriver()
        driver.setVehicleMoving(true)
        val hs = driver.initialHandshakeFrames()
        assertEquals(1, hs.size)

        // Drive 3 consecutive timeouts (each >= 1.5s)
        var t = 100.0
        driver.nextPollFrames(t, 100.0, 0.0, 100.0, 1.5)
        t += 1.6
        driver.nextPollFrames(t, 100.0, 0.0, t - 1.6, 1.5) // timeout #1
        t += 1.6
        driver.nextPollFrames(t, 100.0, 0.0, t - 1.6, 1.5) // timeout #2
        t += 1.6
        driver.nextPollFrames(t, 100.0, 0.0, t - 1.6, 1.5) // timeout #3 -> enters degraded

        assertTrue("Driver must enter fallback degraded mode after 3 timeouts", driver.isPollFallbackDegraded)

        // Immediately after timeout #3 (+0.5s), driver MUST throttle (no frame emitted)
        val tooSoon = driver.nextPollFrames(t + 0.5, 100.0, 0.0, t, 1.5)
        assertTrue("Driver should throttle during degraded backoff, but emitted ${tooSoon.size} frames", tooSoon.isEmpty())

        // After >= 2.0s degraded spacing (+2.1s), driver emits a single PACK retry frame
        val afterBackoff = driver.nextPollFrames(t + 2.1, 100.0, 0.0, t, 1.5)
        assertEquals("Driver should emit 1 retry frame after >= 2.0s degraded backoff", 1, afterBackoff.size)
    }
}
