// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core

import com.zyfzsi.ninebotdash.core.stream.BackgroundPowerPolicy
import com.zyfzsi.ninebotdash.core.stream.DashboardWiFiBackgroundApplier
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BackgroundWiFiPolicyTest {

    private fun baseInput(
        appForeground: Boolean = false,
        powerSavingEnabled: Boolean = true,
        isStreaming: Boolean = false,
        hasHTTPStreamClients: Boolean = false,
        isVehicleBLEConnected: Boolean = false,
        hasEverConnectedBLE: Boolean = true,
        autoConnectAndCastEnabled: Boolean = true,
        hasDetectedDashboardWiFi: Boolean = true,
        isUnambiguousDashboardSubnet: Boolean = false,
        isAmbiguousSubnetSuppressed: Boolean = false,
        hasActivePendingAutoCastWindow: Boolean = false,
        hasAutoCastDelayTarget: Boolean = false,
        stoppedByDashboardExit: Boolean = false,
        idle5013ConsecutiveMisses: Int = 0
    ) = BackgroundPowerPolicy.DashboardWiFiBackgroundInput(
        appForeground = appForeground,
        powerSavingEnabled = powerSavingEnabled,
        isStreaming = isStreaming,
        hasHTTPStreamClients = hasHTTPStreamClients,
        isVehicleBLEConnected = isVehicleBLEConnected,
        hasEverConnectedBLE = hasEverConnectedBLE,
        autoConnectAndCastEnabled = autoConnectAndCastEnabled,
        hasDetectedDashboardWiFi = hasDetectedDashboardWiFi,
        isUnambiguousDashboardSubnet = isUnambiguousDashboardSubnet,
        isAmbiguousSubnetSuppressed = isAmbiguousSubnetSuppressed,
        hasActivePendingAutoCastWindow = hasActivePendingAutoCastWindow,
        hasAutoCastDelayTarget = hasAutoCastDelayTarget,
        stoppedByDashboardExit = stoppedByDashboardExit,
        idle5013ConsecutiveMisses = idle5013ConsecutiveMisses
    )

    @Test
    fun wifi01AmbiguousHomeSubnetQuietModeAppliesEvenWhenPowerSavingDisabled() {
        // WIFI-01: On home 192.168.1.x / 192.168.0.x in background with BLE offline,
        // quiet mode must silence background connect scan & periodic Wi-Fi polling even if powerSavingEnabled=false.
        val decision = BackgroundPowerPolicy.evaluateDashboardWiFiBackground(
            baseInput(
                appForeground = false,
                powerSavingEnabled = false,
                isVehicleBLEConnected = false,
                hasDetectedDashboardWiFi = true,
                isUnambiguousDashboardSubnet = false
            )
        )
        assertTrue(decision.isAmbiguousHomeQuiet)
        assertFalse(decision.allowBackgroundConnectScan)
        assertFalse(decision.shouldRunPeriodicWiFiPoll)
        assertNull(decision.idle5013ProbeIntervalSec)
    }

    @Test
    fun wifi01UnambiguousDashboardSubnetKeepsPendingAutoCastScanAndPeriodicPollActive() {
        val decision = BackgroundPowerPolicy.evaluateDashboardWiFiBackground(
            baseInput(
                appForeground = false,
                powerSavingEnabled = false,
                isVehicleBLEConnected = false,
                hasDetectedDashboardWiFi = true,
                isUnambiguousDashboardSubnet = true,
                hasActivePendingAutoCastWindow = true
            )
        )
        assertFalse(decision.isAmbiguousHomeQuiet)
        assertTrue(decision.allowBackgroundConnectScan)
        assertTrue(decision.shouldRunPeriodicWiFiPoll)
    }

    @Test
    fun wifi02Idle5013ProbeIntervalBacksOffTo30sAfterThreeConsecutiveMissesOnAmbiguousSubnet() {
        // Ambiguous subnet + BLE connected + stoppedByDashboardExit: 0..2 misses -> 3.0s, >=3 misses -> 30.0s
        val fast = BackgroundPowerPolicy.evaluateDashboardWiFiBackground(
            baseInput(
                appForeground = true,
                isVehicleBLEConnected = true,
                hasDetectedDashboardWiFi = true,
                isUnambiguousDashboardSubnet = false,
                stoppedByDashboardExit = true,
                idle5013ConsecutiveMisses = 2
            )
        )
        assertEquals(3.0, fast.idle5013ProbeIntervalSec ?: -1.0, 1e-6)

        val backedOff = BackgroundPowerPolicy.evaluateDashboardWiFiBackground(
            baseInput(
                appForeground = true,
                isVehicleBLEConnected = true,
                hasDetectedDashboardWiFi = true,
                isUnambiguousDashboardSubnet = false,
                stoppedByDashboardExit = true,
                idle5013ConsecutiveMisses = 3
            )
        )
        assertEquals(30.0, backedOff.idle5013ProbeIntervalSec ?: -1.0, 1e-6)

        // Unambiguous dashboard subnet stays at 3.0s even with >=3 misses
        val unambiguous = BackgroundPowerPolicy.evaluateDashboardWiFiBackground(
            baseInput(
                appForeground = true,
                isVehicleBLEConnected = false,
                hasDetectedDashboardWiFi = true,
                isUnambiguousDashboardSubnet = true,
                stoppedByDashboardExit = true,
                idle5013ConsecutiveMisses = 5
            )
        )
        assertEquals(3.0, unambiguous.idle5013ProbeIntervalSec ?: -1.0, 1e-6)

        // Streaming active disables idle 5013 probe
        val streaming = BackgroundPowerPolicy.evaluateDashboardWiFiBackground(
            baseInput(
                isStreaming = true,
                isVehicleBLEConnected = true,
                hasDetectedDashboardWiFi = true,
                isUnambiguousDashboardSubnet = true,
                stoppedByDashboardExit = true,
                idle5013ConsecutiveMisses = 0
            )
        )
        assertNull(streaming.idle5013ProbeIntervalSec)
    }

    @Test
    fun applierDeduplicatesIdenticalSnapshotsAndRespondsToForceFlag() {
        val applier = DashboardWiFiBackgroundApplier()
        val firstInput = baseInput(appForeground = true, powerSavingEnabled = true)

        val r1 = applier.apply(firstInput, pauseXiaoha = false, force = false)
        assertTrue(r1.shouldUpdateBLEStandby)
        assertTrue(r1.shouldUpdateTransportBackground)
        assertTrue(r1.shouldUpdateWiFiTimer)

        // Identical input with force=false produces no-op update flags
        val r2 = applier.apply(firstInput, pauseXiaoha = false, force = false)
        assertFalse(r2.shouldUpdateBLEStandby)
        assertFalse(r2.shouldUpdateTransportBackground)
        assertFalse(r2.shouldUpdateWiFiTimer)

        // Identical input with force=true re-emits all update flags
        val r3 = applier.apply(firstInput, pauseXiaoha = false, force = true)
        assertTrue(r3.shouldUpdateBLEStandby)
        assertTrue(r3.shouldUpdateTransportBackground)
        assertTrue(r3.shouldUpdateWiFiTimer)

        // Transitioning to background idle triggers BLE standby + transport + Wi-Fi timer updates
        val bgInput = baseInput(appForeground = false, powerSavingEnabled = true)
        val r4 = applier.apply(bgInput, pauseXiaoha = true, force = false)
        assertTrue(r4.bleStandby)
        assertTrue(r4.shouldUpdateBLEStandby)
        assertTrue(r4.shouldUpdateTransportBackground)
        assertTrue(r4.shouldUpdateWiFiTimer)

        applier.reset()
        assertNull(applier.lastApplied)
    }
}
