package com.ninebotfighterhud.app.core.ble

import java.security.MessageDigest
import java.util.Locale
import javax.crypto.Cipher
import javax.crypto.spec.SecretKeySpec

sealed class NinebotV2CryptoException(message: String) : Exception(message) {
    class InvalidKeyLength(n: Int) : NinebotV2CryptoException("离线蓝牙密钥长度无效（实际 $n 字节，需 16 或 32 字节）")
    class InvalidAuthParamLength(n: Int) : NinebotV2CryptoException("车辆认证随机数长度无效（实际 $n 字节）")
    class InvalidBlockLength(n: Int) : NinebotV2CryptoException("AES 块长度无效（实际 $n 字节）")
    class InvalidFrameHeader : NinebotV2CryptoException("无效的九号 V2 帧头或指令码")
    class ChecksumMismatch : NinebotV2CryptoException("0x5B 预通信校验和不匹配")
    class InvalidPreCommPayload(n: Int) : NinebotV2CryptoException("0x5B 预通信负载长度无效（实际 $n 字节）")
    class VehicleNotPaired : NinebotV2CryptoException("车辆尚未完成蓝牙配对（0x5B index=0）")
    class AuthRejected(val index: Int) : NinebotV2CryptoException("车辆拒绝了 0x5D 认证（index=$index，请核对 32 位离线密钥）")
    class InvalidSNLength(n: Int) : NinebotV2CryptoException("车辆 SN 长度无效（实际 $n 字节）")
    class CounterZeroDowngrade : NinebotV2CryptoException("检测到 serial=0 降级异常帧，已拒绝")
    class StaleSerial : NinebotV2CryptoException("检测到过期或重放会话序号，已拒绝")
    class SerialExhausted : NinebotV2CryptoException("会话序号已达上限，需重新连接")
    class MacVerificationFailed : NinebotV2CryptoException("密文会话帧 MAC 校验失败")
    class FrameTooShort(n: Int) : NinebotV2CryptoException("帧长度过短（$n 字节）")
    class PayloadTooLarge(n: Int) : NinebotV2CryptoException("帧负载超长（$n 字节）")
    class ForbiddenTargetBoard(board: Int) : NinebotV2CryptoException(
        String.format(Locale.US, "安全拦截：禁止向非 TFT 板地址 0x%02X 发送投屏指令", board)
    )
    class NotAuthenticated : NinebotV2CryptoException("车辆蓝牙会话尚未通过认证")
}

data class NinebotV2HandshakeInfo(
    val sn: String,
    val preCommIndex: Int,
    val authIndex: Int,
    val diagnosticSummary: String = ""
)

data class EncryptedWireFrame(
    val wire: ByteArray,
    val counter: Long
)

data class DecryptedPlainFrame(
    val plain: ByteArray,
    val counter: Long
)

/**
 * 九号 V2 蓝牙只读加密会话引擎（1:1 对齐 iOS `NinebotV2SessionCipher`）：
 * - `serial == 0`（`0x5B PRE_COMM`）：固定 seed 掩码 XOR + 16-bit 按位取反校验和；
 * - `serial > 0`（`0x5D AUTH`、只读 `cmd=0x01` 与白名单 `0x23:0x71`）：AES-128-CTR + 4 字节 CBC-MAC + 滚动序号。
 */
class NinebotV2SessionCipher {
    private var aesKeyBytes: ByteArray = deriveKey(null, null)
    private var authPrefix8: ByteArray = ByteArray(8)
    var txCounter: Long = 0L
        private set
    var rxCounter: Long = 0L
        private set

    val aesKey: ByteArray
        get() = aesKeyBytes.copyOf()

    fun reset() {
        txCounter = 0L
        rxCounter = 0L
        authPrefix8 = ByteArray(8)
        aesKeyBytes = deriveKey(null, null)
    }

    fun configurePreComm(bleName: String) {
        reset()
        aesKeyBytes = deriveKey(bleNameKeyMaterial(bleName), null)
    }

    fun activateAuthSession(bleKey: ByteArray, authParam: ByteArray) {
        if (bleKey.size != 16 && bleKey.size != 32) {
            throw NinebotV2CryptoException.InvalidKeyLength(bleKey.size)
        }
        if (authParam.size != 16) {
            throw NinebotV2CryptoException.InvalidAuthParamLength(authParam.size)
        }
        authPrefix8 = authParam.copyOfRange(0, 8)
        txCounter = 1L
        rxCounter = 1L
        aesKeyBytes = deriveKey(bleKey, authParam)
    }

    fun updateDerivedKeyPreservingCounters(bleKey: ByteArray, authParam: ByteArray) {
        if (bleKey.size != 16 && bleKey.size != 32) {
            throw NinebotV2CryptoException.InvalidKeyLength(bleKey.size)
        }
        if (authParam.size != 16) {
            throw NinebotV2CryptoException.InvalidAuthParamLength(authParam.size)
        }
        authPrefix8 = authParam.copyOfRange(0, 8)
        aesKeyBytes = deriveKey(bleKey, authParam)
    }

    fun encryptSetPassword(bleBoard: Int = 0x04, newPassword16: ByteArray): EncryptedWireFrame {
        if (newPassword16.size != 16) {
            throw NinebotV2CryptoException.InvalidKeyLength(newPassword16.size)
        }
        val plain = ByteArray(23)
        plain[0] = 0x5A
        plain[1] = 0xA5.toByte()
        plain[2] = 16
        plain[3] = 0x3E
        plain[4] = bleBoard.toByte()
        plain[5] = 0x5C
        plain[6] = 0x00
        System.arraycopy(newPassword16, 0, plain, 7, 16)
        return encryptFrameInternal(plain)
    }

    fun encryptPreComm(bleBoard: Int = 0x04): EncryptedWireFrame {
        val plain = byteArrayOf(0x5A, 0xA5.toByte(), 0x00, 0x3E, bleBoard.toByte(), 0x5B, 0x00)
        return encryptFrameInternal(plain)
    }

    fun encryptAuth(bleBoard: Int = 0x04, vehicleSN: ByteArray): EncryptedWireFrame {
        if (vehicleSN.isEmpty() || vehicleSN.size > 64) {
            throw NinebotV2CryptoException.InvalidSNLength(vehicleSN.size)
        }
        val plain = ByteArray(7 + vehicleSN.size)
        plain[0] = 0x5A
        plain[1] = 0xA5.toByte()
        plain[2] = vehicleSN.size.toByte()
        plain[3] = 0x3E
        plain[4] = bleBoard.toByte()
        plain[5] = 0x5D
        plain[6] = 0x00
        System.arraycopy(vehicleSN, 0, plain, 7, vehicleSN.size)
        return encryptFrameInternal(plain)
    }

    fun encryptRead(board: Int, register: Int, readLength: Int): EncryptedWireFrame {
        val plain = byteArrayOf(
            0x5A, 0xA5.toByte(), 0x01, 0x3E,
            board.toByte(), 0x01, register.toByte(), readLength.toByte()
        )
        return encryptFrameInternal(plain)
    }

    fun encryptTFTProjectionCommand(
        tftBoard: Int = 0x23,
        command: NinebotTFTProjectionCommand
    ): EncryptedWireFrame {
        val b = tftBoard and 0xFF
        if (b == 0x01 || b == 0x04 || b == 0x09 || b == 0x16 || b == 0x3E) {
            throw NinebotV2CryptoException.ForbiddenTargetBoard(b)
        }
        val payload = command.payloadBytes
        val plain = ByteArray(7 + payload.size)
        plain[0] = 0x5A
        plain[1] = 0xA5.toByte()
        plain[2] = payload.size.toByte()
        plain[3] = 0x3E
        plain[4] = b.toByte()
        plain[5] = 0x71
        plain[6] = command.indexByte.toByte()
        System.arraycopy(payload, 0, plain, 7, payload.size)
        return encryptFrameInternal(plain)
    }

    fun decryptFrame(frame: ByteArray): DecryptedPlainFrame {
        if (frame.size < 13) throw NinebotV2CryptoException.FrameTooShort(frame.size)
        if ((frame[0].toInt() and 0xFF) != 0x5A || (frame[1].toInt() and 0xFF) != 0xA5) {
            throw NinebotV2CryptoException.InvalidFrameHeader()
        }
        val payloadLen = frame[2].toInt() and 0xFF
        if (payloadLen > MAX_PAYLOAD_LENGTH) {
            throw NinebotV2CryptoException.PayloadTooLarge(payloadLen)
        }
        if (frame.size != payloadLen + 13) {
            throw NinebotV2CryptoException.InvalidFrameHeader()
        }

        val tailOffset = frame.size - 6
        val header = frame.copyOfRange(0, 3)
        val encBody = frame.copyOfRange(3, tailOffset)
        val lowSerial = (((frame[tailOffset + 4].toInt() and 0xFF) shl 8) or (frame[tailOffset + 5].toInt() and 0xFF)).toLong()

        var highSerial = rxCounter and 0xFFFF_0000L
        if ((lowSerial and 0x8000L) == 0L && (rxCounter and 0x8000L) != 0L) {
            if (highSerial >= 0xFFFF_0000L) throw NinebotV2CryptoException.SerialExhausted()
            highSerial += 0x1_0000L
        }
        val serial = highSerial or lowSerial

        if (serial == 0L) {
            if (rxCounter != 0L || txCounter != 0L) {
                throw NinebotV2CryptoException.CounterZeroDowngrade()
            }
            val mask = encryptAesBlock(SEED_CONSTANT, aesKeyBytes)
            val body = ByteArray(encBody.size)
            for (i in encBody.indices) {
                body[i] = (encBody[i].toInt() xor mask[i % 16].toInt()).toByte()
            }
            val rxSum = (frame[tailOffset + 2].toInt() and 0xFF) or ((frame[tailOffset + 3].toInt() and 0xFF) shl 8)
            if (preCommChecksum(body) != rxSum) {
                throw NinebotV2CryptoException.ChecksumMismatch()
            }
            return DecryptedPlainFrame(header + body, 0L)
        }

        if (serial <= rxCounter) {
            throw NinebotV2CryptoException.StaleSerial()
        }

        val nonce12 = makeNonce12(serial)
        val decBody = ctrXOR(encBody, nonce12)
        val expectedTag = cbcMACTag(header, decBody, nonce12)
        val receivedTag = frame.copyOfRange(tailOffset, tailOffset + 4)
        if (!constantTimeEqual(receivedTag, expectedTag)) {
            throw NinebotV2CryptoException.MacVerificationFailed()
        }

        rxCounter = serial
        return DecryptedPlainFrame(header + decBody, serial)
    }

    internal fun encryptFrameInternal(plain: ByteArray, forcedCounter: Long? = null): EncryptedWireFrame {
        if (plain.size < 7) throw NinebotV2CryptoException.FrameTooShort(plain.size)
        if ((plain[0].toInt() and 0xFF) != 0x5A || (plain[1].toInt() and 0xFF) != 0xA5) {
            throw NinebotV2CryptoException.InvalidFrameHeader()
        }
        val payloadLen = plain[2].toInt() and 0xFF
        if (payloadLen > MAX_PAYLOAD_LENGTH) {
            throw NinebotV2CryptoException.PayloadTooLarge(payloadLen)
        }
        if (plain.size != payloadLen + 7) {
            throw NinebotV2CryptoException.InvalidFrameHeader()
        }

        val header = plain.copyOfRange(0, 3)
        val body = plain.copyOfRange(3, plain.size)

        val serial: Long = if (forcedCounter != null) {
            forcedCounter
        } else {
            val prev = maxOf(txCounter, rxCounter)
            if (prev == 0L) 0L else {
                if (prev >= 0xFFFF_FFFFL) throw NinebotV2CryptoException.SerialExhausted()
                prev + 1L
            }
        }

        if (serial == 0L) {
            val mask = encryptAesBlock(SEED_CONSTANT, aesKeyBytes)
            val encBody = ByteArray(body.size)
            for (i in body.indices) {
                encBody[i] = (body[i].toInt() xor mask[i % 16].toInt()).toByte()
            }
            val sum = preCommChecksum(body)
            val wire = ByteArray(plain.size + 6)
            System.arraycopy(header, 0, wire, 0, 3)
            System.arraycopy(encBody, 0, wire, 3, encBody.size)
            val tail = plain.size
            wire[tail] = 0x00
            wire[tail + 1] = 0x00
            wire[tail + 2] = (sum and 0xFF).toByte()
            wire[tail + 3] = ((sum ushr 8) and 0xFF).toByte()
            wire[tail + 4] = 0x00
            wire[tail + 5] = 0x00
            return EncryptedWireFrame(wire, 0L)
        }

        val nonce12 = makeNonce12(serial)
        val encBody = ctrXOR(body, nonce12)
        val tag = cbcMACTag(header, body, nonce12)

        val wire = ByteArray(plain.size + 6)
        System.arraycopy(header, 0, wire, 0, 3)
        System.arraycopy(encBody, 0, wire, 3, encBody.size)
        val tail = plain.size
        System.arraycopy(tag, 0, wire, tail, 4)
        wire[tail + 4] = ((serial ushr 8) and 0xFF).toByte()
        wire[tail + 5] = (serial and 0xFF).toByte()
        if (forcedCounter == null) {
            txCounter = serial
        }
        return EncryptedWireFrame(wire, serial)
    }

    // Mock vehicle helpers for unit tests
    fun encryptMockVehiclePreCommResponse(
        sourceBoard: Int = 0x04,
        pairedIndex: Int = 0x01,
        authParam: ByteArray,
        vehicleSN: ByteArray
    ): ByteArray {
        if (authParam.size != 16) throw NinebotV2CryptoException.InvalidAuthParamLength(authParam.size)
        val payload = authParam + vehicleSN
        val plain = ByteArray(7 + payload.size)
        plain[0] = 0x5A
        plain[1] = 0xA5.toByte()
        plain[2] = payload.size.toByte()
        plain[3] = sourceBoard.toByte()
        plain[4] = 0x3E
        plain[5] = 0x5B
        plain[6] = pairedIndex.toByte()
        System.arraycopy(payload, 0, plain, 7, payload.size)
        return encryptFrameInternal(plain, forcedCounter = 0L).wire
    }

    fun encryptMockVehicleAuthResponse(
        sourceBoard: Int = 0x04,
        authIndex: Int = 0x01,
        counter: Long
    ): ByteArray {
        val plain = byteArrayOf(0x5A, 0xA5.toByte(), 0x00, sourceBoard.toByte(), 0x3E, 0x5D, authIndex.toByte())
        return encryptFrameInternal(plain, forcedCounter = counter).wire
    }

    fun encryptMockVehicleSetPasswordResponse(
        sourceBoard: Int = 0x04,
        setIndex: Int,
        counter: Long
    ): ByteArray {
        val plain = byteArrayOf(0x5A, 0xA5.toByte(), 0x00, sourceBoard.toByte(), 0x3E, 0x5C, setIndex.toByte())
        return encryptFrameInternal(plain, forcedCounter = counter).wire
    }

    fun encryptMockVehicleReadResponse(
        sourceBoard: Int,
        register: Int,
        payload: ByteArray,
        counter: Long
    ): ByteArray {
        val plain = ByteArray(7 + payload.size)
        plain[0] = 0x5A
        plain[1] = 0xA5.toByte()
        plain[2] = payload.size.toByte()
        plain[3] = sourceBoard.toByte()
        plain[4] = 0x3E
        plain[5] = 0x04
        plain[6] = register.toByte()
        System.arraycopy(payload, 0, plain, 7, payload.size)
        return encryptFrameInternal(plain, forcedCounter = counter).wire
    }

    fun encryptMockVehicleTFTFrame(
        sourceBoard: Int = 0x23,
        index: Int,
        payload: ByteArray,
        counter: Long
    ): ByteArray {
        val plain = ByteArray(7 + payload.size)
        plain[0] = 0x5A
        plain[1] = 0xA5.toByte()
        plain[2] = payload.size.toByte()
        plain[3] = sourceBoard.toByte()
        plain[4] = 0x3E
        plain[5] = 0x71
        plain[6] = index.toByte()
        System.arraycopy(payload, 0, plain, 7, payload.size)
        return encryptFrameInternal(plain, forcedCounter = counter).wire
    }

    private fun makeNonce12(serial: Long): ByteArray {
        val out = ByteArray(12)
        out[0] = ((serial ushr 24) and 0xFF).toByte()
        out[1] = ((serial ushr 16) and 0xFF).toByte()
        out[2] = ((serial ushr 8) and 0xFF).toByte()
        out[3] = (serial and 0xFF).toByte()
        System.arraycopy(authPrefix8, 0, out, 4, 8)
        return out
    }

    private fun cbcMACTag(header: ByteArray, body: ByteArray, nonce12: ByteArray): ByteArray {
        if (body.size > 255) throw NinebotV2CryptoException.PayloadTooLarge(body.size)
        val b0 = ByteArray(16)
        b0[0] = 0x59
        System.arraycopy(nonce12, 0, b0, 1, 12)
        b0[13] = 0x00
        b0[14] = 0x00
        b0[15] = body.size.toByte()
        var x = encryptAesBlock(b0, aesKeyBytes)

        val aad = ByteArray(16)
        aad[0] = header[0]
        aad[1] = header[1]
        aad[2] = header[2]
        for (i in 0 until 16) x[i] = (x[i].toInt() xor aad[i].toInt()).toByte()
        x = encryptAesBlock(x, aesKeyBytes)

        var off = 0
        while (off < body.size) {
            val end = minOf(off + 16, body.size)
            for (j in 0 until (end - off)) {
                x[j] = (x[j].toInt() xor body[off + j].toInt()).toByte()
            }
            x = encryptAesBlock(x, aesKeyBytes)
            off += 16
        }

        val s0Input = ByteArray(16)
        s0Input[0] = 0x01
        System.arraycopy(nonce12, 0, s0Input, 1, 12)
        val s0 = encryptAesBlock(s0Input, aesKeyBytes)
        return ByteArray(4) { i -> (x[i].toInt() xor s0[i].toInt()).toByte() }
    }

    private fun ctrXOR(data: ByteArray, nonce12: ByteArray): ByteArray {
        if (data.isEmpty()) return ByteArray(0)
        val out = ByteArray(data.size)
        var blockIndex = 1
        var off = 0
        while (off < data.size) {
            val ctrBlock = ByteArray(16)
            ctrBlock[0] = 0x01
            System.arraycopy(nonce12, 0, ctrBlock, 1, 12)
            ctrBlock[15] = (blockIndex and 0xFF).toByte()
            val ks = encryptAesBlock(ctrBlock, aesKeyBytes)
            val end = minOf(off + 16, data.size)
            for (j in 0 until (end - off)) {
                out[off + j] = (data[off + j].toInt() xor ks[j].toInt()).toByte()
            }
            blockIndex = (blockIndex + 1) and 0xFF
            off += 16
        }
        return out
    }

    companion object {
        const val MAX_PAYLOAD_LENGTH = 242

        val SEED_CONSTANT: ByteArray = byteArrayOf(
            0x97.toByte(), 0xCF.toByte(), 0xB8.toByte(), 0x02,
            0x84.toByte(), 0x41, 0x43, 0xDE.toByte(),
            0x56, 0x00, 0x2B, 0x3B,
            0x34, 0x78, 0x0A, 0x5D
        )

        fun bleNameKeyMaterial(bleName: String): ByteArray {
            val utf8 = bleName.toByteArray(Charsets.UTF_8)
            return if (utf8.size <= 16) utf8 else utf8.copyOfRange(utf8.size - 16, utf8.size)
        }

        fun deriveKey(first: ByteArray?, second: ByteArray?): ByteArray {
            fun pad16(v: ByteArray?): ByteArray {
                if (v == null) return SEED_CONSTANT.copyOf()
                val out = ByteArray(16)
                val len = minOf(16, v.size)
                System.arraycopy(v, 0, out, 0, len)
                return out
            }
            val material = ByteArray(32)
            System.arraycopy(pad16(first), 0, material, 0, 16)
            System.arraycopy(pad16(second), 0, material, 16, 16)
            val digest = MessageDigest.getInstance("SHA-1").digest(material)
            return digest.copyOfRange(0, 16)
        }

        fun preCommChecksum(body: ByteArray): Int {
            var total = 0
            for (b in body) {
                total = (total + (b.toInt() and 0xFF)) and 0xFFFF
            }
            return total.inv() and 0xFFFF
        }

        private val aesCipherLocal = object : ThreadLocal<Cipher>() {
            override fun initialValue(): Cipher = Cipher.getInstance("AES/ECB/NoPadding")
        }

        private fun encryptAesBlock(block: ByteArray, key: ByteArray): ByteArray {
            if (key.size != 16) throw NinebotV2CryptoException.InvalidKeyLength(key.size)
            if (block.size != 16) throw NinebotV2CryptoException.InvalidBlockLength(block.size)
            val cipher = aesCipherLocal.get() ?: Cipher.getInstance("AES/ECB/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"))
            return cipher.doFinal(block)
        }

        private fun constantTimeEqual(a: ByteArray, b: ByteArray): Boolean {
            if (a.size != b.size) return false
            var diff = 0
            for (i in a.indices) {
                diff = diff or (a[i].toInt() xor b[i].toInt())
            }
            return diff == 0
        }
    }
}
