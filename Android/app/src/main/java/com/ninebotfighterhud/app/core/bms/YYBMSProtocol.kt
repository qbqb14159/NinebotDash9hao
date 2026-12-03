package com.ninebotfighterhud.app.core.bms

import com.ninebotfighterhud.app.core.models.YYBMSCurrentPolarity
import com.ninebotfighterhud.app.core.models.YYBMSOperatingState
import com.ninebotfighterhud.app.core.models.YYBMSProtocolVariant
import com.ninebotfighterhud.app.core.models.YYBMSReading
import java.util.Locale
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

private class ByteReader(val bytes: ByteArray) {
    fun u8(index: Int): Int = bytes[index].toInt() and 0xFF
    fun le16(index: Int): Int = u8(index) or (u8(index + 1) shl 8)
    fun be16(index: Int): Int = (u8(index) shl 8) or u8(index + 1)
    fun le32(index: Int): Long = le16(index).toLong() or (le16(index + 2).toLong() shl 16)
    fun li32(index: Int): Int = le32(index).toInt()
    fun bi16(index: Int): Int = be16(index).toShort().toInt()

    fun asciiText(index: Int, count: Int): String {
        val upper = min(bytes.size, index + count)
        if (index >= upper) return ""
        val sb = StringBuilder()
        for (i in index until upper) {
            val v = u8(i)
            if (v == 0) break
            if (v in 32..126) sb.append(v.toChar())
        }
        return sb.toString().trim()
    }
}

/** 彦阳保护板（YYBMS）严格只读 Modbus RTU FC03 协议状态机（1:1 对齐 iOS） */
class YYBMSProtocol {
    var variant: YYBMSProtocolVariant = YYBMSProtocolVariant.UNKNOWN
        private set
    var slaveAddress: Int = 1
        private set
    var lastError: String? = null
        private set
    var crcMismatchCount: Int = 0
        private set
    var currentPolarity: YYBMSCurrentPolarity = YYBMSCurrentPolarity.AUTO
    var halted: Boolean = false
        private set

    private val buffer = ArrayList<Byte>(256)
    private var pendingCommand: Int? = null
    private var sentAt: Double = 0.0
    private var lastFragmentAt: Double = 0.0
    private var nextAllowedAt: Double = 0.0
    private var step: Int = 0
    private var probeAttempts: Int = 0
    private var addressDiscoveryTried: Boolean = false

    private var cellCount: Int = 0
    private var thermalEnabled: Boolean = true
    private var battSensors: Int = 0
    private var mosSensors: Int = 0
    private var balanceSensors: Int = 0
    private var mainReceivedAt: Double = Double.NEGATIVE_INFINITY
    private var auxiliaryReceivedAt: Double = Double.NEGATIVE_INFINITY
    private var currentReading: YYBMSReading? = null

    fun reset() {
        variant = YYBMSProtocolVariant.UNKNOWN
        slaveAddress = 1
        lastError = null
        halted = false
        buffer.clear()
        pendingCommand = null
        sentAt = 0.0
        lastFragmentAt = 0.0
        nextAllowedAt = 0.0
        step = 0
        probeAttempts = 0
        addressDiscoveryTried = false
        cellCount = 0
        thermalEnabled = true
        battSensors = 0
        mosSensors = 0
        balanceSensors = 0
        mainReceivedAt = Double.NEGATIVE_INFINITY
        auxiliaryReceivedAt = Double.NEGATIVE_INFINITY
        currentReading = null
    }

    fun nextRequest(now: Double): ByteArray? {
        if (halted) return null
        checkTimeout(now)
        if (pendingCommand != null || halted || now < nextAllowedAt) return null

        val command: Int
        val count: Int
        when {
            step == -1 -> { command = 0; count = 1 }
            variant == YYBMSProtocolVariant.UNKNOWN && probeAttempts < 2 -> { command = 63; count = 4 }
            variant == YYBMSProtocolVariant.LEGACY_A -> when (step % 3) {
                0 -> { command = 1; count = 47 }
                1 -> { command = 48; count = 42 }
                else -> { command = 90; count = 22 }
            }
            else -> if (step % 2 == 0) { command = 1; count = 79 } else { command = 80; count = 80 }
        }

        val address = if (command == 0) 0 else slaveAddress
        val raw = appendCRC(
            byteArrayOf(
                address.toByte(),
                0x03,
                ((command ushr 8) and 0xFF).toByte(),
                (command and 0xFF).toByte(),
                ((count ushr 8) and 0xFF).toByte(),
                (count and 0xFF).toByte()
            )
        )
        if (!permitsOutbound(raw)) {
            halted = true
            lastError = "只读命令白名单校验失败"
            return null
        }

        pendingCommand = command
        sentAt = now
        nextAllowedAt = now + 0.3
        buffer.clear()
        return raw
    }

    private fun checkTimeout(now: Double) {
        val command = pendingCommand ?: return
        if (now - sentAt < 3.0) return
        if (buffer.isNotEmpty() && (now - lastFragmentAt) < 3.0 && (now - sentAt) < 10.0) return
        pendingCommand = null
        buffer.clear()
        lastError = "彦阳保护板读取超时"
        if (variant == YYBMSProtocolVariant.UNKNOWN) {
            when {
                command == 63 -> probeAttempts += 1
                command == 1 && !addressDiscoveryTried -> {
                    addressDiscoveryTried = true
                    step = -1
                }
                else -> {
                    variant = YYBMSProtocolVariant.LEGACY_A
                    step = 0
                }
            }
        }
    }

    fun append(data: ByteArray, now: Double): List<YYBMSReading> {
        checkTimeout(now)
        if (halted) return emptyList()
        lastFragmentAt = now

        val results = mutableListOf<YYBMSReading>()
        val start = max(0, data.size - MAXIMUM_BUFFER_BYTES * 2)
        for (idx in start until data.size) {
            if (buffer.size >= MAXIMUM_BUFFER_BYTES) {
                buffer.removeAt(0)
                lastError = "接收缓冲已满"
            }
            buffer.add(data[idx])
            while (buffer.isNotEmpty()) {
                val before = buffer.size
                results.addAll(drain(now))
                if (buffer.size == before) break
            }
        }
        return results
    }

    private fun completeRequest(now: Double) {
        pendingCommand = null
        lastError = null
        nextAllowedAt = now + 0.3
    }

    private fun drain(now: Double): List<YYBMSReading> {
        if (buffer.isEmpty()) return emptyList()
        val b0 = buffer[0].toInt() and 0xFF
        if (b0 == 0 || b0 > 247) {
            buffer.removeAt(0)
            return emptyList()
        }
        if (buffer.size < 3) return emptyList()
        val b1 = buffer[1].toInt() and 0xFF
        if (b1 != 0x03 && b1 != 0x83) {
            buffer.removeAt(0)
            return emptyList()
        }
        val b2 = buffer[2].toInt() and 0xFF
        val frameLength = if (b1 == 0x03) b2 + 5 else 5
        if (frameLength > 167 || (b1 == 0x03 && (b2 % 2 != 0))) {
            buffer.removeAt(0)
            return emptyList()
        }
        if (buffer.size < frameLength) return emptyList()

        val frame = ByteArray(frameLength) { buffer[it] }
        val expected = appendCRC(frame.copyOfRange(0, frameLength - 2))
        if (!expected.contentEquals(frame)) {
            buffer.removeAt(0)
            crcMismatchCount += 1
            lastError = "彦阳 CRC 校验失败"
            return emptyList()
        }
        buffer.subList(0, frameLength).clear()

        val command = pendingCommand ?: return emptyList()
        if (command != 0 && b0 != slaveAddress) return emptyList()
        if (b1 == 0x83) {
            sentAt = now - 10.0
            checkTimeout(now)
            return emptyList()
        }

        val expectedPayloadLen = when (command) {
            63 -> 8
            0 -> 2
            80 -> 160
            48 -> 84
            90 -> 44
            else -> if (variant == YYBMSProtocolVariant.LEGACY_A) 94 else 158
        }
        if (b2 != expectedPayloadLen) return emptyList()

        val d = ByteReader(frame.copyOfRange(3, frameLength - 2))
        completeRequest(now)

        if (command == 0) {
            val discovered = d.le16(0)
            if (discovered !in 1..247) {
                variant = YYBMSProtocolVariant.LEGACY_A
                step = 0
                return emptyList()
            }
            slaveAddress = discovered
            probeAttempts = 0
            step = 0
            return emptyList()
        }

        if (command == 63) {
            variant = if (d.le32(0) == MAGIC_SBDM) YYBMSProtocolVariant.YYBMS_B else YYBMSProtocolVariant.LEGACY_A
            probeAttempts = 2
            step = 0
            return emptyList()
        }

        return if (variant == YYBMSProtocolVariant.LEGACY_A) {
            parseLegacyA(command, d, now)
        } else {
            parseYYBMSB(command, d, now)
        }
    }

    private fun parseLegacyA(command: Int, d: ByteReader, now: Double): List<YYBMSReading> {
        if (command == 1) {
            val count = d.u8(12)
            val sensors = d.u8(13)
            val voltage = (d.be16(22).toLong() or (d.be16(24).toLong() shl 16)).toDouble() / 1000.0
            if (count !in 1..25 || sensors > 4 || voltage !in 1.0..200.0) {
                lastError = "彦阳旧 A 布局不兼容"
                return emptyList()
            }
            val rawCells = List(min(count, 18)) { d.be16(44 + it * 2) }
            val sum = rawCells.sum().toDouble() / 1000.0
            val tolerance = max(1.0, voltage * 0.1)
            val extra = count - rawCells.size
            if (!rawCells.all { it in 500..6000 } ||
                voltage < sum + extra * 0.5 - tolerance ||
                voltage > sum + extra * 6.0 + tolerance
            ) {
                return emptyList()
            }
            val prevCells = if (now - auxiliaryReceivedAt <= 5.0) currentReading?.cells.orEmpty() else emptyList()
            cellCount = count
            val cells = List(count) { i ->
                when {
                    i < rawCells.size -> rawCells[i] / 1000.0
                    i < prevCells.size -> prevCells[i]
                    else -> null
                }
            }
            val serial = (0 until 6).joinToString("") { String.format(Locale.US, "%04X", d.be16(it * 2)) }
            thermalEnabled = serial.take(4) !in THERMAL_SKIP_PREFIXES
            val temps = if (thermalEnabled) {
                listOf(81, 80, 83, 82).take(sensors).map { pos ->
                    val raw = d.u8(pos)
                    if (raw in 1..127) (raw - 40).toDouble() else null
                }
            } else emptyList()
            val reading = YYBMSReading(
                variant = YYBMSProtocolVariant.LEGACY_A,
                address = slaveAddress,
                voltage = voltage,
                cells = cells,
                temperatures = temps,
                details = mapOf(
                    "协议" to "YYBMS 旧 A（仅已验证字段）",
                    "原始电流（方向未确认）" to String.format(Locale.US, "%.2f A", d.bi16(26) / 100.0),
                    "原始 SOC" to d.be16(38).toString(),
                    "串数" to count.toString(),
                    "地址" to slaveAddress.toString()
                )
            )
            currentReading = reading
            mainReceivedAt = now
            step = 1
            return listOf(reading)
        }

        if (command == 48 && cellCount > 18 && currentReading != null) {
            val prev = currentReading!!
            val updatedCells = prev.cells.toMutableList()
            for (index in 18 until min(cellCount, updatedCells.size)) {
                val raw = d.be16(40 + (index - 18) * 2)
                updatedCells[index] = if (raw in 500..6000) raw / 1000.0 else null
            }
            val updated = prev.copy(cells = updatedCells)
            currentReading = updated
            auxiliaryReceivedAt = now
            step = 2
            if (now - mainReceivedAt <= 5.0) return listOf(updated)
        } else {
            step = 0
        }
        return emptyList()
    }

    private fun parseYYBMSB(command: Int, d: ByteReader, now: Double): List<YYBMSReading> {
        if (command == 1) {
            if (d.le32(124) != MAGIC_SBDM) {
                halted = true
                lastError = "彦阳基础块魔数不符，停止解析"
                return emptyList()
            }
            val count = d.u8(148)
            val battS = d.u8(103)
            val mosS = d.u8(104)
            val balS = d.u8(105)
            if (count !in 1..25 || battS > 8 || mosS > 1 || balS > 1) return emptyList()
            val voltage = d.li32(150).toDouble() / 1000.0
            if (voltage <= 0.0 || voltage > 200.0) return emptyList()

            variant = YYBMSProtocolVariant.YYBMS_B
            cellCount = count
            battSensors = battS
            mosSensors = mosS
            balanceSensors = balS

            val rawCurrent = d.li32(154).toDouble() / 100.0
            val previous = currentReading
            val resolvedOp = if (previous != null && now - auxiliaryReceivedAt <= 5.0) previous.operatingState else null
            val signedCurrent = resolveSignedCurrent(rawCurrent, resolvedOp)
            val power = (voltage * signedCurrent).roundToInt()

            val serial = (2 until 10).joinToString("") { String.format(Locale.US, "%02X", d.u8(it)) }
            thermalEnabled = serial.take(4) !in THERMAL_SKIP_PREFIXES

            val baseDetails = mapOf(
                "协议" to "YYBMS B",
                "型号" to d.asciiText(12, 26),
                "产品" to d.asciiText(38, 36),
                "原始电流" to String.format(Locale.US, "%+.2f A", rawCurrent),
                "电流极性" to currentPolarity.title,
                "串数" to count.toString(),
                "地址" to slaveAddress.toString()
            )
            val reading = if (previous != null && now - auxiliaryReceivedAt <= 5.0) {
                previous.copy(
                    variant = YYBMSProtocolVariant.YYBMS_B,
                    address = slaveAddress,
                    voltage = voltage,
                    current = signedCurrent,
                    power = power,
                    details = baseDetails
                )
            } else {
                YYBMSReading(
                    variant = YYBMSProtocolVariant.YYBMS_B,
                    address = slaveAddress,
                    voltage = voltage,
                    current = signedCurrent,
                    power = power,
                    details = baseDetails
                )
            }

            currentReading = reading
            mainReceivedAt = now
            step = 1
            return listOf(reading)
        }

        val prev = currentReading
        if (command != 80 || cellCount <= 0 || now - mainReceivedAt > 5.0 || prev == null) {
            step = 0
            return emptyList()
        }

        val stateBits = ((d.le32(144) ushr 26) and 3L).toInt()
        val opState = when (stateBits) {
            1 -> YYBMSOperatingState.CHARGING
            2 -> YYBMSOperatingState.DISCHARGING
            else -> YYBMSOperatingState.IDLE
        }

        val parsedRaw = prev.details["原始电流"]?.replace(" A", "")?.toDoubleOrNull()
        val signedCurrent = when {
            parsedRaw != null -> resolveSignedCurrent(parsedRaw, opState)
            prev.current != null -> resolveSignedCurrent(prev.current, opState)
            else -> null
        }
        val power = signedCurrent?.let { (prev.voltage * it).roundToInt() }

        val rawSOC = d.u8(80)
        val rawSOH = d.u8(81)
        val cells = List(cellCount) { i ->
            val raw = d.le16(2 + i * 2)
            if (raw !in listOf(0, 20, 35, 36) && raw <= 5000) raw / 1000.0 else null
        }

        fun parseThermal(pos: Int): Double? {
            val raw = d.u8(pos)
            return if (raw != 0 && raw != 166) (raw - 40).toDouble() else null
        }

        val temps = mutableListOf<Double?>()
        var mosTemp: Double? = null
        if (thermalEnabled) {
            if (mosSensors > 0) mosTemp = parseThermal(64)
            if (balanceSensors > 0) temps.add(parseThermal(65))
            for (i in 0 until battSensors) temps.add(parseThermal(66 + i))
        }

        val faults = d.le32(152)
        val protectionMask = 0x3FFFL or (3L shl 17) or (0x7FL shl 25)
        val warningMask = (1L shl 14) or (0x3FL shl 19)

        val updatedDetails = prev.details.toMutableMap().apply {
            this["循环次数"] = d.u8(95).toString()
            this["均衡位"] = String.format(Locale.US, "%08X", d.le32(118))
        }

        val updated = prev.copy(
            current = signedCurrent,
            power = power,
            soc = rawSOC.takeIf { it <= 100 },
            soh = rawSOH.takeIf { it <= 100 },
            capacityAh = d.le16(76) / 10.0,
            remainingAh = d.le16(78) / 10.0,
            cells = cells,
            temperatures = temps,
            mosTemperature = mosTemp,
            protectionBits = faults and protectionMask,
            warningBits = faults and warningMask,
            operatingState = opState,
            details = updatedDetails
        )

        currentReading = updated
        auxiliaryReceivedAt = now
        step = 0
        return listOf(updated)
    }

    private fun resolveSignedCurrent(rawCurrent: Double, operatingState: YYBMSOperatingState?): Double =
        when (currentPolarity) {
            YYBMSCurrentPolarity.AUTO -> when {
                rawCurrent < -0.05 -> rawCurrent
                operatingState == YYBMSOperatingState.CHARGING -> -abs(rawCurrent)
                else -> rawCurrent
            }
            YYBMSCurrentPolarity.NORMAL -> rawCurrent
            YYBMSCurrentPolarity.INVERTED -> -rawCurrent
        }

    companion object {
        const val MAXIMUM_BUFFER_BYTES = 4096
        private const val MAGIC_SBDM = 0x4D44_4253L
        private val THERMAL_SKIP_PREFIXES = setOf("0001", "5948", "0008", "0009", "000A", "010A")
        private val BT_DIGITS_REGEX = Regex("^BT[0-9]+$")

        fun isLikelyYanyang(name: String, serviceUUIDs: List<String>): Boolean {
            val upper = name.trim().uppercase(Locale.US)
            if (upper.startsWith("CJ01")) return false
            if (BT_DIGITS_REGEX.matches(upper)) return true
            if (upper.startsWith("YYBMS") || upper.startsWith("YY-") || upper.startsWith("彦阳")) return true
            return serviceUUIDs.any {
                val u = it.uppercase(Locale.US).replace("0000-1000-8000-00805F9B34FB", "")
                u == "FEE9" || u == "0000FEE9-"
            }
        }

        fun crc16Modbus(bytes: ByteArray): Int {
            var crc = 0xFFFF
            for (b in bytes) {
                crc = crc xor (b.toInt() and 0xFF)
                repeat(8) {
                    crc = if ((crc and 1) == 0) (crc ushr 1) else ((crc ushr 1) xor 0xA001)
                }
            }
            return crc and 0xFFFF
        }

        fun appendCRC(bytes: ByteArray): ByteArray {
            val crc = crc16Modbus(bytes)
            return bytes + byteArrayOf((crc and 0xFF).toByte(), ((crc ushr 8) and 0xFF).toByte())
        }

        fun permitsOutbound(data: ByteArray): Boolean {
            if (data.size != 8) return false
            val addr = data[0].toInt() and 0xFF
            val fc = data[1].toInt() and 0xFF
            if (addr > 247 || fc != 0x03) return false
            if (!appendCRC(data.copyOfRange(0, 6)).contentEquals(data)) return false
            val r = ByteReader(data)
            val pair = r.be16(2) to r.be16(4)
            if (addr == 0) return pair == (0 to 1)
            return pair in ALLOWED_READ_PAIRS
        }

        private val ALLOWED_READ_PAIRS = setOf(
            63 to 4,
            1 to 79,
            80 to 80,
            1 to 47,
            48 to 42,
            90 to 22
        )
    }
}
