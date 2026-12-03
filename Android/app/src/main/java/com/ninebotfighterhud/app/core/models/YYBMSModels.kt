package com.ninebotfighterhud.app.core.models

import java.util.Locale

enum class YYBMSProtocolVariant(val displayName: String) {
    UNKNOWN("探测中"),
    YYBMS_B("YYBMS B"),
    LEGACY_A("YYBMS 旧 A")
}

data class YYBMSChannel(
    val serviceUUID: String,
    val writeUUID: String,
    val notifyUUID: String
) {
    companion object {
        val ALL_CHANNELS: List<YYBMSChannel> = listOf(
            YYBMSChannel("0000FFE0-0000-1000-8000-00805F9B34FB", "0000FFE2-0000-1000-8000-00805F9B34FB", "0000FFE1-0000-1000-8000-00805F9B34FB"),
            YYBMSChannel("0000FFE0-0000-1000-8000-00805F9B34FB", "0000FFE1-0000-1000-8000-00805F9B34FB", "0000FFE1-0000-1000-8000-00805F9B34FB"),
            YYBMSChannel("0000FEE9-0000-1000-8000-00805F9B34FB", "D44BC439-ABFD-45A2-B575-925416129600", "0000FEE1-0000-1000-8000-00805F9B34FB"),
            YYBMSChannel("0000FEE9-0000-1000-8000-00805F9B34FB", "8EC90001-F315-4F60-9FB8-838830DAEA50", "8EC90002-F315-4F60-9FB8-838830DAEA50")
        )
    }
}

enum class YYBMSOperatingState(val code: Int, val title: String) {
    IDLE(1, "静置"),
    CHARGING(2, "充电/回收"),
    DISCHARGING(4, "放电输出")
}

data class YYBMSReading(
    val variant: YYBMSProtocolVariant,
    val address: Int = 1,
    val voltage: Double,
    val current: Double? = null,
    val power: Int? = null,
    val soc: Int? = null,
    val soh: Int? = null,
    val capacityAh: Double? = null,
    val remainingAh: Double? = null,
    val cells: List<Double?> = emptyList(),
    val temperatures: List<Double?> = emptyList(),
    val mosTemperature: Double? = null,
    val protectionBits: Long = 0L,
    val warningBits: Long = 0L,
    val operatingState: YYBMSOperatingState? = null,
    val details: Map<String, String> = emptyMap()
) {
    val hasAlarm: Boolean
        get() = protectionBits != 0L || warningBits != 0L

    val alarmSummary: String?
        get() = when {
            !hasAlarm -> null
            protectionBits != 0L && warningBits != 0L ->
                String.format(Locale.US, "保护 0x%X / 告警 0x%X", protectionBits, warningBits)
            protectionBits != 0L ->
                String.format(Locale.US, "保护触发 0x%X", protectionBits)
            else ->
                String.format(Locale.US, "异常告警 0x%X", warningBits)
        }

    val maxBatteryTemperature: Double?
        get() = temperatures.filterNotNull().maxOrNull()

    val minCellVoltage: Double?
        get() = cells.filterNotNull().minOrNull()

    val maxCellVoltage: Double?
        get() = cells.filterNotNull().maxOrNull()

    val cellDelta: Double?
        get() {
            val valid = cells.filterNotNull()
            if (valid.size < 2) return null
            val low = valid.minOrNull() ?: return null
            val high = valid.maxOrNull() ?: return null
            return high - low
        }
}

data class YYBMSSample(
    val reading: YYBMSReading,
    val uptime: Double
) {
    fun isFresh(now: Double, maximumAge: Double = 5.0): Boolean =
        now >= uptime && (now - uptime) <= maximumAge
}

enum class YYBMSConnectionPhase(val displayName: String) {
    IDLE("未连接"),
    BLUETOOTH_UNAVAILABLE("蓝牙不可用"),
    SCANNING("正在扫描"),
    CONNECTING("正在连接"),
    DISCOVERING("发现服务"),
    SUBSCRIBING("订阅通道"),
    WAITING_FOR_DATA("校验数据"),
    RECEIVING("已连接"),
    STALE("数据过期"),
    RECONNECTING("等待重连"),
    PROTOCOL_ERROR("协议不兼容")
}

data class DiscoveredYYBMSDevice(
    val address: String,
    val name: String,
    val rssi: Int,
    val isLikelyYanyang: Boolean,
    val advertisedServices: List<String> = emptyList()
)
