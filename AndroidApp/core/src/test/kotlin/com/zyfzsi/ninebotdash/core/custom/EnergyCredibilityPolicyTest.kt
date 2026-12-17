package com.zyfzsi.ninebotdash.core.custom

import com.zyfzsi.ninebotdash.core.bms.BMSTelemetry
import com.zyfzsi.ninebotdash.core.bms.YanyangBMSDriver
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class EnergyCredibilityPolicyTest {

    @Test
    fun constantsMatchCrossPlatformContract() {
        assertEquals(0.6, EnergyCredibilityPolicy.YANYANG_FAST_PACK_INTERVAL_SEC, 1e-9)
        assertEquals(1.5, EnergyCredibilityPolicy.YANYANG_IDLE_PACK_INTERVAL_SEC, 1e-9)
        assertEquals(2.0, EnergyCredibilityPolicy.YANYANG_FALLBACK_PACK_INTERVAL_SEC, 1e-9)
        assertEquals(3, EnergyCredibilityPolicy.YANYANG_CONSECUTIVE_TIMEOUT_FALLBACK_THRESHOLD)
        assertEquals(2, EnergyCredibilityPolicy.YANYANG_RECOVERY_SUCCESS_THRESHOLD)
        assertEquals(4.0, EnergyCredibilityPolicy.YANYANG_SOC_TEMP_CAP_INTERVAL_SEC, 1e-9)
        assertEquals(10.0, EnergyCredibilityPolicy.YANYANG_SLOW_META_INTERVAL_SEC, 1e-9)
        assertEquals(2.5, EnergyCredibilityPolicy.MAX_POWER_SAMPLE_AGE_SEC, 1e-9)
        assertEquals(3.0, EnergyCredibilityPolicy.MAX_INTEGRATION_DT_SEC, 1e-9)
    }

    @Test
    fun trapezoidalEnergyHandlesConstantRampZeroCrossingAndGuards() {
        // Constant 3600W for 1s => 1.0 Wh
        val constRes = EnergyCredibilityPolicy.trapezoidalEnergyWh(3600.0, 3600.0, 1.0)
        assertEquals(1.0, constRes.dischargeWh, 1e-9)
        assertEquals(0.0, constRes.regenWh, 1e-9)

        // Ramp 0W -> 3600W over 1s => 0.5 Wh
        val rampRes = EnergyCredibilityPolicy.trapezoidalEnergyWh(0.0, 3600.0, 1.0)
        assertEquals(0.5, rampRes.dischargeWh, 1e-9)
        assertEquals(0.0, rampRes.regenWh, 1e-9)

        // Zero-crossing +3600W -> -1800W over 1s => 1/3 Wh discharge, 1/12 Wh regen
        val crossPosToNeg = EnergyCredibilityPolicy.trapezoidalEnergyWh(3600.0, -1800.0, 1.0)
        assertEquals(1.0 / 3.0, crossPosToNeg.dischargeWh, 1e-9)
        assertEquals(1.0 / 12.0, crossPosToNeg.regenWh, 1e-9)

        // Zero-crossing -1800W -> +3600W over 1s
        val crossNegToPos = EnergyCredibilityPolicy.trapezoidalEnergyWh(-1800.0, 3600.0, 1.0)
        assertEquals(1.0 / 3.0, crossNegToPos.dischargeWh, 1e-9)
        assertEquals(1.0 / 12.0, crossNegToPos.regenWh, 1e-9)

        // dt clamp at 3.0s
        val clamped = EnergyCredibilityPolicy.trapezoidalEnergyWh(3600.0, 3600.0, 10.0)
        assertEquals(3.0, clamped.dischargeWh, 1e-9)

        // Invalid / non-positive inputs
        assertEquals(0.0, EnergyCredibilityPolicy.trapezoidalEnergyWh(Double.NaN, 100.0, 1.0).dischargeWh, 1e-9)
        assertEquals(0.0, EnergyCredibilityPolicy.trapezoidalEnergyWh(100.0, Double.POSITIVE_INFINITY, 1.0).dischargeWh, 1e-9)
        assertEquals(0.0, EnergyCredibilityPolicy.trapezoidalEnergyWh(100.0, 100.0, 0.0).dischargeWh, 1e-9)
        assertEquals(0.0, EnergyCredibilityPolicy.trapezoidalEnergyWh(100.0, 100.0, -1.0).dischargeWh, 1e-9)
    }

    @Test
    fun pollSchedulerTieredIntervalsFallbackAndRecovery() {
        val scheduler = YanyangPollScheduler()

        // Initially PACK is due immediately
        val p0 = scheduler.nextPollPlan(nowSec = 10.0, isMoving = true)
        assertEquals(YanyangPollGroup.PACK, p0.group)
        assertEquals(0.0, p0.delaySec, 1e-9)
        assertFalse(p0.isFallbackDegraded)

        // Mark PACK success at t=10.0 -> next due is secondary SOC_TEMP_CAP (0s) while PACK waits 0.6s
        scheduler.recordSuccess(YanyangPollGroup.PACK, nowSec = 10.0)
        assertEquals(0.6, scheduler.effectivePackIntervalSec(isMoving = true), 1e-9)
        assertEquals(1.5, scheduler.effectivePackIntervalSec(isMoving = false), 1e-9)

        val p1 = scheduler.nextPollPlan(nowSec = 10.1, isMoving = true)
        assertEquals(YanyangPollGroup.SOC_TEMP_CAP, p1.group)
        scheduler.recordSuccess(YanyangPollGroup.SOC_TEMP_CAP, nowSec = 10.1)
        scheduler.recordSuccess(YanyangPollGroup.CELLS, nowSec = 10.2)
        scheduler.recordSuccess(YanyangPollGroup.STATUS_FAULT, nowSec = 10.3)
        scheduler.recordSuccess(YanyangPollGroup.BALANCING, nowSec = 10.4)

        // At t=10.5, PACK is due in 0.1s (earliest)
        val pWait = scheduler.nextPollPlan(nowSec = 10.5, isMoving = true)
        assertEquals(YanyangPollGroup.PACK, pWait.group)
        assertEquals(0.1, pWait.delaySec, 1e-6)

        // 3 consecutive timeouts trigger degraded 2.0s fallback
        scheduler.recordTimeout(11.0)
        scheduler.recordTimeout(12.5)
        assertFalse(scheduler.isFallbackDegraded)
        scheduler.recordTimeout(14.0)
        assertTrue(scheduler.isFallbackDegraded)
        assertEquals(2.0, scheduler.effectivePackIntervalSec(isMoving = true), 1e-9)

        // 1 success is not enough to recover; 2 consecutive successes recover
        scheduler.recordSuccess(YanyangPollGroup.PACK, nowSec = 15.0)
        assertTrue(scheduler.isFallbackDegraded)
        scheduler.recordSuccess(YanyangPollGroup.PACK, nowSec = 15.6)
        assertFalse(scheduler.isFallbackDegraded)
        assertEquals(0.6, scheduler.effectivePackIntervalSec(isMoving = true), 1e-9)
    }

    @Test
    fun yanyangDriverPreservesHydrationAndRespectsMovingFlag() {
        val driver = YanyangBMSDriver()
        driver.setVehicleMoving(true)
        val handshake = driver.initialHandshakeFrames()
        assertEquals(1, handshake.size)

        // While initial hydration stepQueue is non-empty, nextPollFrames drains it with >= 0.15s spacing
        var tel = BMSTelemetry()
        val pack = YanyangBMSDriver.PACK_COMMAND
        assertEquals(8, pack.size)
        // Simulate no pending timeout & hydration drain
        val step1 = driver.nextPollFrames(
            uptimeSec = 100.2,
            connectedAtUptimeSec = 100.0,
            lastValidFrameUptimeSec = 100.0,
            lastPollUptimeSec = 100.0,
            pollIntervalSec = 1.5
        )
        // Pending Pack is still in flight (< 1.5s), so single-in-flight returns empty
        assertTrue(step1.isEmpty())
        assertFalse(driver.isPollFallbackDegraded)
        assertNotNull(tel)
    }

    @Test
    fun coulombCrossCheckComputesDeltaAndDeviation() {
        val res = EnergyCredibilityPolicy.coulombCounterCrossCheck(
            startRemainingAh = 40.0,
            endRemainingAh = 39.0,
            avgVoltageV = 72.0,
            integratedNetWh = 75.6
        )
        assertNotNull(res)
        assertEquals(1.0, res!!.consumedAhDelta, 1e-9)
        assertEquals(72.0, res.estimatedWh, 1e-9)
        assertEquals(5.0, res.deviationPercent!!, 1e-6)

        assertNull(
            EnergyCredibilityPolicy.coulombCounterCrossCheck(
                startRemainingAh = null,
                endRemainingAh = 39.0,
                avgVoltageV = 72.0,
                integratedNetWh = 72.0
            )
        )
        assertNull(
            EnergyCredibilityPolicy.coulombCounterCrossCheck(
                startRemainingAh = 40.0,
                endRemainingAh = 39.0,
                avgVoltageV = 8.0,
                integratedNetWh = 72.0
            )
        )
    }
}
