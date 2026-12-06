package com.ninebotfighterhud.app.core.ble

import java.security.SecureRandom
import java.util.Locale

object NinebotVehicleBLEConstants {
    const val NUS_SERVICE_UUID = "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
    const val NUS_WRITE_CHAR_UUID = "6E400002-B5A3-F393-E0A9-E50E24DCCA9E"
    const val NUS_NOTIFY_CHAR_UUID = "6E400003-B5A3-F393-E0A9-E50E24DCCA9E"
    const val CCCD_UUID = "00002902-0000-1000-8000-00805F9B34FB"

    const val BLE_BOARD = 0x04
    const val DIS_BOARD = 0x01
    const val TFT_BOARD = 0x23
    const val SPEED_REGISTER = 0x26        // DIS 0x01:0x26 -> u16 LE * 0.1 km/h
    const val NOS_REGISTER = 0x5E          // DIS 0x01:0x5E -> 2B rNos (low=nos_value 0..100, high=nos_open 0/1)
    const val TRIP_DISTANCE_REGISTER = 0xB9 // DIS 0x01:0xB9 -> u16 LE * 0.01 km
    const val TIRE_PRESSURE_REGISTER = 0x8A // BLE 0x04:0x8A -> 10B rTirePressureRealTimeInfo
}

/** 九号原厂氮气实时状态（来自 DIS 0x01:0x5E，2 字节：低字节为剩余百分比 0..100，高字节为氮气开关状态 0/1） */
data class FactoryNosReading(
    val percent: Int,
    val isOpen: Boolean
)

data class TirePressureReading(
    val frontPressureBar: Double? = null,
    val frontTemperatureC: Double? = null,
    val rearPressureBar: Double? = null,
    val rearTemperatureC: Double? = null
) {
    val hasSamples: Boolean
        get() = frontPressureBar != null || frontTemperatureC != null ||
            rearPressureBar != null || rearTemperatureC != null

    val hasPressureOrTempAlert: Boolean
        get() {
            val pressures = listOfNotNull(frontPressureBar, rearPressureBar)
            val temps = listOfNotNull(frontTemperatureC, rearTemperatureC)
            return pressures.any { it < 1.8 || it > 3.2 } || temps.any { it >= 65.0 }
        }

    companion object {
        const val PAYLOAD_LENGTH = 10

        fun decode(data: ByteArray): TirePressureReading? {
            if (data.size < PAYLOAD_LENGTH) return null
            fun sample(idx: Int): Double? {
                val v = data[idx].toInt() and 0xFF
                return if (v == 0) null else v.toDouble()
            }
            return TirePressureReading(
                frontPressureBar = sample(3)?.div(50.0),
                frontTemperatureC = sample(5)?.minus(40.0),
                rearPressureBar = sample(2)?.div(50.0),
                rearTemperatureC = sample(4)?.minus(40.0)
            )
        }
    }
}

enum class NinebotTFTProjectionMode(
    val rawValue: String,
    val payloadByte: Int,
    val title: String,
    val shortName: String
) {
    SIMPLE_NAVI("simple_navi", 0x01, "标准开屏 (0x01 · 推荐)", "标准 0x01"),
    MAP_NAVI("map_navi", 0x02, "兼容导航容器 (0x02 · 备用)", "兼容 0x02");

    companion object {
        fun fromRaw(raw: String?): NinebotTFTProjectionMode =
            entries.firstOrNull { it.rawValue == raw } ?: SIMPLE_NAVI
    }
}

sealed class NinebotTFTProjectionCommand {
    data class Start(val mode: NinebotTFTProjectionMode) : NinebotTFTProjectionCommand()
    data object Stop : NinebotTFTProjectionCommand()
    data object KeepaliveReply : NinebotTFTProjectionCommand()
    data object ExitAck : NinebotTFTProjectionCommand()

    val indexByte: Int
        get() = when (this) {
            is Start, Stop -> 0x00
            KeepaliveReply -> 0x30
            ExitAck -> 0xFF
        }

    val payloadBytes: ByteArray
        get() = when (this) {
            is Start -> byteArrayOf(mode.payloadByte.toByte())
            Stop -> byteArrayOf(0x00)
            KeepaliveReply -> byteArrayOf(0x01)
            ExitAck -> ByteArray(0)
        }

    val logDescription: String
        get() = when (this) {
            is Start -> String.format(Locale.US, "开屏(%s, idx=0x00 data=%02X)", mode.shortName, mode.payloadByte)
            Stop -> "优雅退屏(idx=0x00 data=00)"
            KeepaliveReply -> "探活应答(idx=0x30 data=01)"
            ExitAck -> "退屏确认ACK(idx=0xFF)"
        }
}

sealed class NinebotTFTProjectionState {
    data object Idle : NinebotTFTProjectionState()
    data class Starting(val mode: NinebotTFTProjectionMode, val attempt: Int, val maxAttempts: Int) : NinebotTFTProjectionState()
    data class Active(val mode: NinebotTFTProjectionMode, val keepaliveReplies: Int) : NinebotTFTProjectionState()
    data object Stopping : NinebotTFTProjectionState()
    data object DashboardExited : NinebotTFTProjectionState()
    data class Fallback(val message: String) : NinebotTFTProjectionState()

    val statusText: String
        get() = when (this) {
            Idle -> "待命"
            is Starting -> "正在唤醒仪表（第 $attempt/$maxAttempts 次）…"
            is Active -> if (keepaliveReplies > 0) "仪表已开屏（保活 $keepaliveReplies 次）" else "仪表已开屏"
            Stopping -> "正在退出投屏…"
            DashboardExited -> "仪表端已退出投屏"
            is Fallback -> message
        }
}

data class NinebotBLECredentials(
    val sn: String,
    val bleKeyHex: String,
    val preferredDeviceAddress: String? = null,
    val preferredDeviceName: String? = null
) {
    val effectiveBLEName: String
        get() = preferredDeviceName?.takeIf { it.isNotBlank() } ?: sn

    val bleKeyData: ByteArray?
        get() = NinebotHexUtils.decodeHex(bleKeyHex)

    val isConfigured: Boolean
        get() {
            val len = bleKeyData?.size ?: 0
            return sn.length >= 4 && (len == 16 || len == 32)
        }

    val maskedBLEKey: String
        get() = if (bleKeyHex.length >= 8) "${bleKeyHex.take(4)}****${bleKeyHex.takeLast(4)}" else "****"
}

object NinebotBLECredentialParser {
    fun validateSN(raw: String): String {
        val cleaned = raw.trim().uppercase(Locale.US)
        if (cleaned.length !in 4..32 || !cleaned.all { it.isLetterOrDigit() || it == '-' || it == '_' }) {
            throw IllegalArgumentException("车辆 SN / 蓝牙名格式无效（4–32 位字母数字）")
        }
        return cleaned
    }

    fun normalizeHexKey(raw: String): String {
        var s = raw.trim()
        if (s.isEmpty()) throw IllegalArgumentException("请输入 32 位（或 64 位）十六进制离线蓝牙密钥")
        if (s.lowercase(Locale.US).startsWith("0x")) {
            s = s.drop(2)
        }
        val cleaned = s.replace(" ", "").replace(":", "").replace("-", "").lowercase(Locale.US)
        val decoded = NinebotHexUtils.decodeHex(cleaned)
        if ((cleaned.length != 32 && cleaned.length != 64) || decoded == null || (decoded.size != 16 && decoded.size != 32)) {
            throw IllegalArgumentException("离线蓝牙密钥格式无效，需为 32 位或 64 位十六进制字符")
        }
        return cleaned
    }
}

data class NinebotRegisterResponse(
    val sourceBoard: Int,
    val destinationBoard: Int,
    val command: Int,
    val register: Int,
    val payload: ByteArray,
    val counter: Long
) {
    companion object {
        fun decodeSpeedKmh(payload: ByteArray): Double? {
            if (payload.size < 2) return null
            val u16 = (payload[0].toInt() and 0xFF) or ((payload[1].toInt() and 0xFF) shl 8)
            if (u16 > 3000) return null
            return u16 * 0.1
        }

        fun decodeTripDistanceKm(payload: ByteArray): Double? {
            if (payload.size < 2) return null
            val u16 = (payload[0].toInt() and 0xFF) or ((payload[1].toInt() and 0xFF) shl 8)
            if (u16 == 0xFFFF) return null
            return u16 * 0.01
        }

        /** 解析 DIS 0x01:0x5E 九号原厂氮气状态（2B: b0=nos_value 0..100%, b1=nos_open 0/1） */
        fun decodeFactoryNos(payload: ByteArray): FactoryNosReading? {
            if (payload.size < 2) return null
            val b0 = payload[0].toInt() and 0xFF
            val b1 = payload[1].toInt() and 0xFF
            val u16 = b0 or (b1 shl 8)
            if (u16 == 0xFFFF || b0 > 100 || b1 > 1) return null
            return FactoryNosReading(percent = b0, isOpen = b1 != 0)
        }
    }
}

class NinebotV2ReadOnlySession(
    bleName: String,
    sn: String,
    bleKey: ByteArray
) {
    sealed class SetPasswordStepResult {
        data object WaitingButtonPress : SetPasswordStepResult()
        data class Confirmed(val authWire: ByteArray) : SetPasswordStepResult()
    }

    var isAuthenticated: Boolean = false
        private set
    var lastAuthDiagnosticSummary: String? = null
        private set

    private val bleName: String
    private val fallbackSN: String
    private val bleKeyData: ByteArray
    private val cipher = NinebotV2SessionCipher()

    private var pendingPreCommIndex: Int = 0
    private var pendingVehicleSN: ByteArray? = null
    private var pendingAuthParam: ByteArray? = null
    private var preCommCompleted: Boolean = false

    init {
        val cleanedName = bleName.trim()
        val cleanedSN = sn.trim().uppercase(Locale.US)
        if (cleanedName.isEmpty() || cleanedSN.isEmpty()) {
            throw NinebotV2CryptoException.InvalidSNLength(0)
        }
        if (bleKey.size != 16 && bleKey.size != 32) {
            throw NinebotV2CryptoException.InvalidKeyLength(bleKey.size)
        }
        this.bleName = cleanedName
        this.fallbackSN = cleanedSN
        this.bleKeyData = bleKey.copyOf()
    }

    fun reset() {
        isAuthenticated = false
        lastAuthDiagnosticSummary = null
        pendingPreCommIndex = 0
        pendingVehicleSN = null
        pendingAuthParam = null
        preCommCompleted = false
        cipher.reset()
    }

    fun makePreCommChallenge(bleBoard: Int = NinebotVehicleBLEConstants.BLE_BOARD): ByteArray {
        reset()
        cipher.configurePreComm(bleName)
        return cipher.encryptPreComm(bleBoard).wire
    }

    fun handlePreCommResponse(frame: ByteArray, bleBoard: Int = NinebotVehicleBLEConstants.BLE_BOARD): ByteArray {
        val (plain, _) = cipher.decryptFrame(frame)
        if (plain.size < 7 ||
            (plain[3].toInt() and 0xFF) != bleBoard ||
            (plain[4].toInt() and 0xFF) != 0x3E ||
            (plain[5].toInt() and 0xFF) != 0x5B
        ) {
            lastAuthDiagnosticSummary = "precomm_invalid len=${plain.size}"
            throw NinebotV2CryptoException.InvalidFrameHeader()
        }
        val payloadLen = plain[2].toInt() and 0xFF
        if (7 + payloadLen != plain.size) throw NinebotV2CryptoException.InvalidFrameHeader()
        val idx = plain[6].toInt() and 0xFF
        val payload = plain.copyOfRange(7, 7 + payloadLen)
        lastAuthDiagnosticSummary = String.format(
            Locale.US,
            "0x5B src=0x%02X idx=%d payload=%dB paired=%s",
            plain[3].toInt() and 0xFF, idx, payload.size, if (idx != 0) "yes" else "no"
        )
        if (payload.size <= 16 || payload.size > 80) {
            throw NinebotV2CryptoException.InvalidPreCommPayload(payload.size)
        }
        if (idx == 0) throw NinebotV2CryptoException.VehicleNotPaired()

        val authParam = payload.copyOfRange(0, 16)
        val vehicleSN = payload.copyOfRange(16, payload.size)
        pendingPreCommIndex = idx
        pendingVehicleSN = vehicleSN
        pendingAuthParam = authParam
        preCommCompleted = true

        cipher.activateAuthSession(bleKeyData, authParam)
        return cipher.encryptAuth(bleBoard, vehicleSN).wire
    }

    fun handlePreCommResponseForExplicitPairing(
        frame: ByteArray,
        newPassword16: ByteArray,
        bleBoard: Int = NinebotVehicleBLEConstants.BLE_BOARD
    ): Pair<ByteArray, String> {
        val (plain, _) = cipher.decryptFrame(frame)
        if (plain.size < 7 ||
            (plain[3].toInt() and 0xFF) != bleBoard ||
            (plain[4].toInt() and 0xFF) != 0x3E ||
            (plain[5].toInt() and 0xFF) != 0x5B
        ) {
            throw NinebotV2CryptoException.InvalidFrameHeader()
        }
        val payloadLen = plain[2].toInt() and 0xFF
        if (7 + payloadLen != plain.size) throw NinebotV2CryptoException.InvalidFrameHeader()
        val idx = plain[6].toInt() and 0xFF
        val payload = plain.copyOfRange(7, 7 + payloadLen)
        if (payload.size <= 16 || payload.size > 80) {
            throw NinebotV2CryptoException.InvalidPreCommPayload(payload.size)
        }
        val authParam = payload.copyOfRange(0, 16)
        val vehicleSN = payload.copyOfRange(16, payload.size)
        pendingPreCommIndex = idx
        pendingVehicleSN = vehicleSN
        pendingAuthParam = authParam
        preCommCompleted = true

        val rawName = NinebotV2SessionCipher.bleNameKeyMaterial(bleName)
        val namePad16 = ByteArray(16)
        System.arraycopy(rawName, 0, namePad16, 0, minOf(16, rawName.size))
        cipher.activateAuthSession(namePad16, authParam)
        val wire = cipher.encryptSetPassword(bleBoard, newPassword16).wire
        val decodedSN = printableASCII(vehicleSN) ?: fallbackSN
        return wire to decodedSN
    }

    fun handleSetPasswordResponse(
        frame: ByteArray,
        newPassword16: ByteArray,
        bleBoard: Int = NinebotVehicleBLEConstants.BLE_BOARD
    ): SetPasswordStepResult {
        val vehicleSN = pendingVehicleSN
        val authParam = pendingAuthParam
        if (!preCommCompleted || vehicleSN == null || authParam == null) {
            throw NinebotV2CryptoException.InvalidFrameHeader()
        }
        val (plain, _) = cipher.decryptFrame(frame)
        if (plain.size < 7 ||
            (plain[3].toInt() and 0xFF) != bleBoard ||
            (plain[4].toInt() and 0xFF) != 0x3E ||
            (plain[5].toInt() and 0xFF) != 0x5C
        ) {
            throw NinebotV2CryptoException.InvalidFrameHeader()
        }
        val setIdx = plain[6].toInt() and 0xFF
        if (setIdx == 0) return SetPasswordStepResult.WaitingButtonPress
        if (setIdx != 1) throw NinebotV2CryptoException.AuthRejected(setIdx)
        cipher.updateDerivedKeyPreservingCounters(newPassword16, authParam)
        val authWire = cipher.encryptAuth(bleBoard, vehicleSN).wire
        return SetPasswordStepResult.Confirmed(authWire)
    }

    fun handleAuthResponse(frame: ByteArray, bleBoard: Int = NinebotVehicleBLEConstants.BLE_BOARD): NinebotV2HandshakeInfo {
        val vehicleSN = pendingVehicleSN
        if (!preCommCompleted || vehicleSN == null) {
            throw NinebotV2CryptoException.InvalidFrameHeader()
        }
        val (plain, serial) = cipher.decryptFrame(frame)
        if (plain.size < 7 ||
            (plain[3].toInt() and 0xFF) != bleBoard ||
            (plain[4].toInt() and 0xFF) != 0x3E ||
            (plain[5].toInt() and 0xFF) != 0x5D
        ) {
            throw NinebotV2CryptoException.InvalidFrameHeader()
        }
        val authIdx = plain[6].toInt() and 0xFF
        val summary = String.format(Locale.US, "0x5D src=0x%02X idx=%d serial=%d", plain[3].toInt() and 0xFF, authIdx, serial)
        lastAuthDiagnosticSummary = summary
        if (authIdx != 1) throw NinebotV2CryptoException.AuthRejected(authIdx)
        isAuthenticated = true
        val decodedSN = printableASCII(vehicleSN) ?: fallbackSN
        return NinebotV2HandshakeInfo(decodedSN, pendingPreCommIndex, authIdx, summary)
    }

    fun makeReadRegisterFrame(board: Int, register: Int, readLength: Int): EncryptedWireFrame {
        if (!isAuthenticated) throw NinebotV2CryptoException.NotAuthenticated()
        return cipher.encryptRead(board, register, readLength)
    }

    fun makeTFTProjectionFrame(
        tftBoard: Int = NinebotVehicleBLEConstants.TFT_BOARD,
        command: NinebotTFTProjectionCommand
    ): EncryptedWireFrame {
        if (!isAuthenticated) throw NinebotV2CryptoException.NotAuthenticated()
        return cipher.encryptTFTProjectionCommand(tftBoard, command)
    }

    fun parseEncryptedResponse(frame: ByteArray): NinebotRegisterResponse {
        if (!isAuthenticated) throw NinebotV2CryptoException.NotAuthenticated()
        val (plain, ctr) = cipher.decryptFrame(frame)
        if (plain.size < 7) throw NinebotV2CryptoException.FrameTooShort(plain.size)
        val payloadLen = plain[2].toInt() and 0xFF
        if (7 + payloadLen > plain.size) throw NinebotV2CryptoException.FrameTooShort(plain.size)
        return NinebotRegisterResponse(
            sourceBoard = plain[3].toInt() and 0xFF,
            destinationBoard = plain[4].toInt() and 0xFF,
            command = plain[5].toInt() and 0xFF,
            register = plain[6].toInt() and 0xFF,
            payload = plain.copyOfRange(7, 7 + payloadLen),
            counter = ctr
        )
    }

    companion object {
        fun generateRandom16ByteKeyHex(): String {
            val bytes = ByteArray(16)
            SecureRandom().nextBytes(bytes)
            return NinebotHexUtils.encodeHex(bytes)
        }

        private fun printableASCII(data: ByteArray): String? {
            if (data.isEmpty() || data.size > 64) return null
            if (data.any { (it.toInt() and 0xFF) !in 0x20..0x7E }) return null
            return String(data, Charsets.US_ASCII)
        }
    }
}

class NinebotFrameAccumulator(private val maxBufferBytes: Int = 2048) {
    private val buffer = ArrayList<Byte>(256)

    fun reset() {
        buffer.clear()
    }

    fun feed(chunk: ByteArray): List<ByteArray> {
        if (chunk.isEmpty()) return emptyList()
        for (b in chunk) buffer.add(b)
        if (buffer.size > maxBufferBytes) {
            val drop = buffer.size - maxBufferBytes
            buffer.subList(0, drop).clear()
        }
        val frames = mutableListOf<ByteArray>()
        while (true) {
            val f = extractNextFrame() ?: break
            frames.add(f)
        }
        return frames
    }

    private fun extractNextFrame(): ByteArray? {
        while (buffer.size >= 3) {
            val sync = findSyncHeader()
            if (sync == null) {
                val keepLast = buffer.lastOrNull() == 0x5A.toByte()
                buffer.clear()
                if (keepLast) buffer.add(0x5A)
                return null
            }
            if (sync > 0) buffer.subList(0, sync).clear()
            if (buffer.size < 3) return null
            val lenByte = buffer[2].toInt() and 0xFF
            if (lenByte > NinebotV2SessionCipher.MAX_PAYLOAD_LENGTH) {
                buffer.removeAt(0)
                continue
            }
            val totalLen = lenByte + 13
            if (buffer.size < totalLen) return null
            val frame = ByteArray(totalLen) { buffer[it] }
            buffer.subList(0, totalLen).clear()
            return frame
        }
        return null
    }

    private fun findSyncHeader(): Int? {
        for (i in 0 until buffer.size - 1) {
            if ((buffer[i].toInt() and 0xFF) == 0x5A && (buffer[i + 1].toInt() and 0xFF) == 0xA5) {
                return i
            }
        }
        return null
    }
}

object NinebotHexUtils {
    fun decodeHex(hex: String): ByteArray? {
        if (hex.length % 2 != 0) return null
        val out = ByteArray(hex.length / 2)
        var i = 0
        while (i < hex.length) {
            val hi = hexNibble(hex[i]) ?: return null
            val lo = hexNibble(hex[i + 1]) ?: return null
            out[i / 2] = ((hi shl 4) or lo).toByte()
            i += 2
        }
        return out
    }

    fun encodeHex(bytes: ByteArray): String =
        bytes.joinToString("") { String.format(Locale.US, "%02x", it.toInt() and 0xFF) }

    private fun hexNibble(c: Char): Int? = when (c) {
        in '0'..'9' -> c - '0'
        in 'a'..'f' -> c - 'a' + 10
        in 'A'..'F' -> c - 'A' + 10
        else -> null
    }
}
