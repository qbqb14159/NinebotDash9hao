package com.ninebotfighterhud.app.services

import android.graphics.Canvas
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.os.Build
import android.os.Bundle
import android.view.Surface
import com.ninebotfighterhud.app.core.streaming.H264AnnexB
import java.io.ByteArrayOutputStream

data class H264EncodedFrame(
    val data: ByteArray,
    val isKeyframe: Boolean
)

/**
 * Android 硬件低延迟 H.264 编码器（MediaCodec + Direct Input Surface）：
 * - 直接 `surface.lockCanvas(null)` -> HUD Canvas 绘制 -> `unlockCanvasAndPost`，零 CPU 色彩转换与内存拷贝
 * - 自动缓存 SPS/PPS 并拼接在每个 IDR 关键帧前（Annex-B 起始码）
 * - 支持实时动态码率调整与按需插 I 帧
 */
class NinebotH264Encoder(
    val width: Int,
    val height: Int,
    val fps: Int,
    initialBitrate: Int,
    private val isSevenInch: Boolean
) {
    private val codec: MediaCodec
    private val inputSurface: Surface
    private val bufferInfo = MediaCodec.BufferInfo()
    private var csdBytes: ByteArray? = null
    private var released = false

    init {
        val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            setInteger(MediaFormat.KEY_BIT_RATE, initialBitrate)
            setInteger(MediaFormat.KEY_FRAME_RATE, fps)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
            setInteger(MediaFormat.KEY_PROFILE, MediaCodecInfo.CodecProfileLevel.AVCProfileBaseline)
            setInteger(
                MediaFormat.KEY_LEVEL,
                if (isSevenInch) MediaCodecInfo.CodecProfileLevel.AVCLevel31
                else MediaCodecInfo.CodecProfileLevel.AVCLevel3
            )
            setInteger(MediaFormat.KEY_BITRATE_MODE, MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_CBR)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                setInteger(MediaFormat.KEY_MAX_B_FRAMES, 0)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
            }
            // Full range 消除九号 5 寸车机黑底发灰
            setInteger(MediaFormat.KEY_COLOR_RANGE, MediaFormat.COLOR_RANGE_FULL)
            setInteger(MediaFormat.KEY_COLOR_STANDARD, MediaFormat.COLOR_STANDARD_BT601_NTSC)
        }

        val encoder = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        try {
            encoder.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        } catch (_: Exception) {
            // 部分 Android SoC 不接受显式 Profile/CBR/LOW_LATENCY 组合，自动回退最兼容配置
            val fallback = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height).apply {
                setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
                setInteger(MediaFormat.KEY_BIT_RATE, initialBitrate)
                setInteger(MediaFormat.KEY_FRAME_RATE, fps)
                setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
            }
            encoder.reset()
            encoder.configure(fallback, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        }
        inputSurface = encoder.createInputSurface()
        encoder.start()
        codec = encoder
    }

    fun updateBitrate(bitrateBps: Int) {
        if (released) return
        val params = Bundle().apply {
            putInt(MediaCodec.PARAMETER_KEY_VIDEO_BITRATE, bitrateBps)
        }
        runCatching { codec.setParameters(params) }
    }

    fun encodeFrame(forceKeyframe: Boolean, drawBlock: (Canvas) -> Unit): H264EncodedFrame? {
        if (released) return null
        if (forceKeyframe) {
            val params = Bundle().apply {
                putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0)
            }
            runCatching { codec.setParameters(params) }
        }

        val canvas = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            inputSurface.lockHardwareCanvas()
        } else {
            inputSurface.lockCanvas(null)
        }
        try {
            drawBlock(canvas)
        } finally {
            inputSurface.unlockCanvasAndPost(canvas)
        }

        return drainOutput()
    }

    private fun drainOutput(): H264EncodedFrame? {
        var latestFrame: H264EncodedFrame? = null
        var attempts = 0
        while (attempts < 8) {
            val timeoutUs = if (latestFrame == null) 12_000L else 0L
            val index = codec.dequeueOutputBuffer(bufferInfo, timeoutUs)
            if (index == MediaCodec.INFO_TRY_AGAIN_LATER) {
                break
            } else if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                attempts++
                continue
            } else if (index >= 0) {
                try {
                    val outBuf = codec.getOutputBuffer(index)
                    if (outBuf != null && bufferInfo.size > 0) {
                        outBuf.position(bufferInfo.offset)
                        outBuf.limit(bufferInfo.offset + bufferInfo.size)
                        val bytes = ByteArray(bufferInfo.size)
                        outBuf.get(bytes)

                        val isConfig = (bufferInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0
                        if (isConfig) {
                            csdBytes = bytes
                        } else {
                            val isKey = (bufferInfo.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME) != 0 ||
                                H264AnnexB.containsNAL(5, bytes)
                            val payload = if (isKey && csdBytes != null && !H264AnnexB.containsNAL(7, bytes)) {
                                val merged = ByteArrayOutputStream(csdBytes!!.size + bytes.size)
                                merged.write(csdBytes!!)
                                merged.write(bytes)
                                merged.toByteArray()
                            } else {
                                bytes
                            }
                            latestFrame = H264EncodedFrame(payload, isKey)
                        }
                    }
                } finally {
                    codec.releaseOutputBuffer(index, false)
                }
                attempts++
            }
        }
        return latestFrame
    }

    fun release() {
        if (released) return
        released = true
        runCatching { codec.stop() }
        runCatching { codec.release() }
        runCatching { inputSurface.release() }
    }
}
