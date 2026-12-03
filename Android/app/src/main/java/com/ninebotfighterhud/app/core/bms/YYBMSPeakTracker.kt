package com.ninebotfighterhud.app.core.bms

import com.ninebotfighterhud.app.core.models.YYBMSReading
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

class YYBMSPeakTracker {
    var peakOutputWatts: Int = 0
        private set
    var peakRegenWatts: Int = 0
        private set
    var minVoltageObserved: Double? = null
        private set
    var maxVoltageObserved: Double? = null
        private set

    fun ingest(reading: YYBMSReading) {
        reading.power?.let { power ->
            if (power > peakOutputWatts) peakOutputWatts = power
            if (power < 0 && abs(power) > peakRegenWatts) peakRegenWatts = abs(power)
        }
        if (reading.voltage > 0.0) {
            minVoltageObserved = min(minVoltageObserved ?: reading.voltage, reading.voltage)
            maxVoltageObserved = max(maxVoltageObserved ?: reading.voltage, reading.voltage)
        }
    }

    fun reset() {
        peakOutputWatts = 0
        peakRegenWatts = 0
        minVoltageObserved = null
        maxVoltageObserved = null
    }

    companion object {
        fun estimateRangeKm(
            reading: YYBMSReading?,
            nominalVoltage: Double,
            configuredCapacityAh: Double,
            whPerKm: Double
        ): Double? {
            if (whPerKm <= 1.0 || reading == null) return null
            val voltage = if (reading.voltage > 10.0) reading.voltage else nominalVoltage
            val remAh = reading.remainingAh
            if (remAh != null && remAh > 0.0) {
                return max(0.0, (remAh * voltage) / whPerKm)
            }
            val soc = reading.soc
            if (soc != null) {
                val cap = reading.capacityAh?.takeIf { it > 1.0 } ?: configuredCapacityAh
                if (cap <= 1.0) return null
                return max(0.0, (cap * (soc / 100.0) * nominalVoltage) / whPerKm)
            }
            return null
        }
    }
}
