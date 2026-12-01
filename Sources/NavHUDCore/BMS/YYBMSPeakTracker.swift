import Foundation

/// 行程级彦阳功率峰值与剩余续航估算器
public struct YYBMSPeakTracker: Sendable {
    public private(set) var peakOutputWatts: Int = 0
    public private(set) var peakRegenWatts: Int = 0
    public private(set) var minVoltageObserved: Double?
    public private(set) var maxVoltageObserved: Double?

    public init() {}

    public mutating func ingest(_ reading: YYBMSReading) {
        if let power = reading.power {
            if power > peakOutputWatts {
                peakOutputWatts = power
            }
            if power < 0 && abs(power) > peakRegenWatts {
                peakRegenWatts = abs(power)
            }
        }
        if reading.voltage > 0 {
            minVoltageObserved = min(minVoltageObserved ?? reading.voltage, reading.voltage)
            maxVoltageObserved = max(maxVoltageObserved ?? reading.voltage, reading.voltage)
        }
    }

    public mutating func reset() {
        peakOutputWatts = 0
        peakRegenWatts = 0
        minVoltageObserved = nil
        maxVoltageObserved = nil
    }

    /// 根据 YYBMS 剩余容量/SOC 与用户配置的电池参数估算剩余续航（km）
    public static func estimateRangeKm(
        reading: YYBMSReading?,
        nominalVoltage: Double,
        configuredCapacityAh: Double,
        whPerKm: Double
    ) -> Double? {
        guard whPerKm > 1.0, let reading else { return nil }
        let voltage = reading.voltage > 10 ? reading.voltage : nominalVoltage

        if let remainingAh = reading.remainingAh, remainingAh > 0 {
            let remainingWh = remainingAh * voltage
            return max(0, remainingWh / whPerKm)
        }
        if let soc = reading.soc {
            let effectiveCapacity = (reading.capacityAh ?? 0) > 1 ? (reading.capacityAh ?? configuredCapacityAh) : configuredCapacityAh
            guard effectiveCapacity > 1 else { return nil }
            let remainingWh = effectiveCapacity * (Double(soc) / 100.0) * nominalVoltage
            return max(0, remainingWh / whPerKm)
        }
        return nil
    }
}
