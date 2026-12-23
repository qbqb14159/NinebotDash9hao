// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.core.battery.BatteryChemistry
import com.zyfzsi.ninebotdash.core.bms.BMSConnectionState
import com.zyfzsi.ninebotdash.core.bms.BMSLiveUpdateEnvelope
import com.zyfzsi.ninebotdash.core.bms.BMSTelemetry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * §31 Build 40 real-device road test regression tests in `:app`:
 * 1. 15S ternary exact nominal voltage (54.75V) for navigation energy prediction while keeping
 *    commercial tier snapping (60.0V) for standard stats.
 * 2. 15s BMS SOC/remainingAh freshness gate vs 5s power freshness gate isolation.
 */
class Section31EnergyAndFreshnessRegressionTest {

    @Test
    fun fifteenSeriesTernaryUsesExact54Point75VForNavEnergyWhileStatsStay60V() {
        // Commercial tier snapping for general stats remains 60.0V
        assertEquals(
            60.0,
            CustomRideSessionHub.nominalVoltageForSpec(15, BatteryChemistry.TERNARY_LITHIUM)!!,
            1e-6
        )
        assertEquals(
            54.75,
            CustomRideSessionHub.exactNominalVoltageForSpec(15, BatteryChemistry.TERNARY_LITHIUM)!!,
            1e-6
        )
        assertEquals(
            48.0,
            CustomRideSessionHub.exactNominalVoltageForSpec(15, BatteryChemistry.LFP)!!,
            1e-6
        )

        // CustomBatteryPackProfile exposes both effectiveNominalVoltageV (60.0V) and exactNominalVoltageV (54.75V)
        val profile15S = CustomBatteryPackProfile(
            chemistry = BatteryChemistry.TERNARY_LITHIUM,
            cellCount = 15,
            capacityAh = 40.0
        )
        assertEquals(60.0, profile15S.effectiveNominalVoltageV!!, 1e-6)
        assertEquals(54.75, profile15S.exactNominalVoltageV!!, 1e-6)
        assertEquals(2400.0, profile15S.effectivePackWh!!, 1e-6)
        assertEquals(2190.0, profile15S.exactPackWh!!, 1e-6)

        // Unprofiled 15S ternary Yanyang BMS telemetry -> currentBatteryEnergyInput derives exact 54.75V
        val hub = CustomRideSessionHub()
        val tel = BMSTelemetry(
                socPercent = 82,
                packVoltageVolts = 57.5,
                currentAmps = -10.0,
                remainingCapacityAh = 32.8,
                designCapacityAh = 40.0,
                cellCount = 15,
                batteryChemistry = BatteryChemistry.TERNARY_LITHIUM,
                lastUpdatedUptimeSec = 1000.0,
                powerUpdatedUptimeSec = 1000.0,
                socUpdatedUptimeSec = 1000.0,
                remainingCapacityUpdatedUptimeSec = 1000.0,
                sourceDeviceUUID = "AA:BB:CC:DD:EE:15",
                connectionGeneration = 1L
            )
            hub.updateBMSLiveEnvelope(
                BMSLiveUpdateEnvelope(
                    telemetry = tel,
                    state = BMSConnectionState.Connected("YY-15S"),
                    deviceUUID = "AA:BB:CC:DD:EE:15",
                    connectionGeneration = 1L,
                    capturedUptimeSec = 1000.0
                )
            )
            val energyInput = hub.currentBatteryEnergyInput(atMonotonicUptimeSec = 1002.0)
            assertTrue(energyInput.bmsConnected)
            assertTrue(energyInput.bmsIsFresh)
            assertEquals(82, energyInput.bmsSocPercent)
            assertEquals(54.75, energyInput.bmsNominalVoltageV!!, 1e-6)
    }

    @Test
    fun bmsSocAndRemainingAhUse15sFreshnessGateIsolatedFrom5sPowerGate() {
        val hub = CustomRideSessionHub()
        val tel = BMSTelemetry(
                socPercent = 76,
                packVoltageVolts = 55.2,
                currentAmps = -8.0,
                remainingCapacityAh = 30.4,
                designCapacityAh = 40.0,
                cellCount = 15,
                batteryChemistry = BatteryChemistry.TERNARY_LITHIUM,
                lastUpdatedUptimeSec = 2000.0,
                powerUpdatedUptimeSec = 2000.0,
                socUpdatedUptimeSec = 2000.0,
                remainingCapacityUpdatedUptimeSec = 2000.0,
                sourceDeviceUUID = "AA:BB:CC:DD:EE:16",
                connectionGeneration = 2L
            )
            hub.updateBMSLiveEnvelope(
                BMSLiveUpdateEnvelope(
                    telemetry = tel,
                    state = BMSConnectionState.Connected("YY-15S"),
                    deviceUUID = "AA:BB:CC:DD:EE:16",
                    connectionGeneration = 2L,
                    capturedUptimeSec = 2000.0
                )
            )

            // At age = 8.0s (> 5s power gate, <= 15s SOC/remAh gate): nav energy input MUST stay fresh
            val at8s = hub.currentBatteryEnergyInput(atMonotonicUptimeSec = 2008.0)
            assertTrue("SOC/remAh must remain fresh at 8s under 15s gate", at8s.bmsIsFresh)
            assertEquals(76, at8s.bmsSocPercent)
            assertNotNull(at8s.bmsRemainingAh)
            assertEquals(30.4, at8s.bmsRemainingAh!!, 1e-6)

            // At age = 16.0s (> 15s SOC/remAh gate): nav energy input MUST expire
            val at16s = hub.currentBatteryEnergyInput(atMonotonicUptimeSec = 2016.0)
            assertFalse("SOC/remAh must expire after 15s", at16s.bmsIsFresh)
            assertNull(at16s.bmsSocPercent)
            assertNull(at16s.bmsRemainingAh)
    }
}
