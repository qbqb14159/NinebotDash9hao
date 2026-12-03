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
 * - 直接 `surface.lockHardwareCanvas()` -> HUD Canvas 绘制 -> `unlockCanvasAndPost`，零 CPU 色彩转换与内存拷贝
 * - 分级配置回退（优先保留 Baseline + 0 B-frames + 低延迟），避免高通/联发科 SoC 拒绝 CBR/ColorRange 时静默回退到含 B 帧的高 Profile
 * - 逐帧完整排空所有已编码输出缓冲（绝不覆盖丢弃参考帧），自动缓存并前置 SPS/PPS 到每个 IDR 关键帧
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

    /** 最终生效的编码器名称与配置层级（供诊断日志记录，杜绝静默降级黑盒） */
    val activeConfigSummary: String

    init {
        // H.264 Level 3.0 在 848×480 下规范上限约 25.4 FPS，改用 Level 3.1/3.2 解除 30–60 FPS 硬顶
        val targetLevel = when {
            fps > 45 || (isSevenInch && fps > 35) -> MediaCodecInfo.CodecProfileLevel.AVCLevel32
            else -> MediaCodecInfo.CodecProfileLevel.AVCLevel31
        }

        fun baseFormat(): MediaFormat = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            setInteger(MediaFormat.KEY_BIT_RATE, initialBitrate)
            setInteger(MediaFormat.KEY_FRAME_RATE, fps)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        }

        // 4 级渐进配置：优先保住 Baseline + MAX_B_FRAMES=0 + 低延迟，最后才放宽 Profile/Level
        val tiers: List<Pair<String, MediaFormat>> = listOf(
            "T1(Baseline+CBR+LowLatency+FullRange)" to baseFormat().apply {
                setInteger(MediaFormat.KEY_PROFILE, MediaCodecInfo.CodecProfileLevel.AVCProfileBaseline)
                setInteger(MediaFormat.KEY_LEVEL, targetLevel)
                setInteger(MediaFormat.KEY_BITRATE_MODE, MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_CBR)
                setInteger(MediaFormat.KEY_PRIORITY, 0)
                setInteger(MediaFormat.KEY_OPERATING_RATE, fps)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    setInteger(MediaFormat.KEY_MAX_B_FRAMES, 0)
                    setInteger(MediaFormat.KEY_PREPEND_HEADER_TO_SYNC_FRAMES, 1)
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
                }
                // Full range 消除九号 5 寸车机黑底发灰
                setInteger(MediaFormat.KEY_COLOR_RANGE, MediaFormat.COLOR_RANGE_FULL)
                setInteger(MediaFormat.KEY_COLOR_STANDARD, MediaFormat.COLOR_STANDARD_BT601_NTSC)
            },
            "T2(Baseline+LowLatency)" to baseFormat().apply {
                setInteger(MediaFormat.KEY_PROFILE, MediaCodecInfo.CodecProfileLevel.AVCProfileBaseline)
                setInteger(MediaFormat.KEY_LEVEL, targetLevel)
                setInteger(MediaFormat.KEY_PRIORITY, 0)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    setInteger(MediaFormat.KEY_MAX_B_FRAMES, 0)
                    setInteger(MediaFormat.KEY_PREPEND_HEADER_TO_SYNC_FRAMES, 1)
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
                }
            },
            "T3(Baseline+NoBFrames)" to baseFormat().apply {
                setInteger(MediaFormat.KEY_PROFILE, MediaCodecInfo.CodecProfileLevel.AVCProfileBaseline)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    setInteger(MediaFormat.KEY_MAX_B_FRAMES, 0)
                }
            },
            "T4(Compat+NoBFrames)" to baseFormat().apply {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    setInteger(MediaFormat.KEY_MAX_B_FRAMES, 0)
                }
            }
        )

        val encoder = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        var chosenTier: String? = null
        var lastError: Exception? = null
        for ((tierName, fmt) in tiers) {
            try {
                encoder.configure(fmt, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                chosenTier = tierName
                break
            } catch (e: Exception) {
                lastError = e
                runCatching { encoder.reset() }
            }
        }
        if (chosenTier == null) {
            runCatching { encoder.release() }
            throw lastError ?: IllegalStateException("MediaCodec H.264 编码器配置失败")
        }

        inputSurface = encoder.createInputSurface()
        encoder.start()
        codec = encoder
        val codecName = runCatching { encoder.name }.getOrDefault("unknown")
        activeConfigSummary = "$codecName · $chosenTier · ${width}×${height}@${fps}fps · ${initialBitrate / 1000}kbps"
    }

    fun updateBitrate(bitrateBps: Int) {
        if (released) return
        val params = Bundle().apply {
            putInt(MediaCodec.PARAMETER_KEY_VIDEO_BITRATE, bitrateBps)
        }
        runCatching { codec.setParameters(params) }
    }

    /**
     * 绘制一帧到编码器 Surface 并返回本次排空的所有完整 H.264 帧（按输出顺序返回，绝不覆盖丢弃参考帧）。
     */
    fun encodeFrame(forceKeyframe: Boolean, drawBlock: (Canvas) -> Unit): List<H264EncodedFrame> {
        if (released) return emptyList()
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

    private fun extractCsdFromFormat(format: MediaFormat): ByteArray? {
        val csd0 = format.getByteBuffer("csd-0") ?: return null
        val csd1 = format.getByteBuffer("csd-1")
        val merged = ByteArrayOutputStream()
        val dup0 = csd0.duplicate()
        val b0 = ByteArray(dup0.remaining())
        dup0.get(b0)
        merged.write(b0)
        if (csd1 != null) {
            val dup1 = csd1.duplicate()
            val b1 = ByteArray(dup1.remaining())
            dup1.get(b1)
            merged.write(b1)
        }
        return merged.toByteArray().takeIf { it.isNotEmpty() }
    }

    private fun drainOutput(): List<H264EncodedFrame> {
        val frames = ArrayList<H264EncodedFrame>(2)
        var attempts = 0
        while (attempts < 12) {
            val timeoutUs = if (frames.isEmpty()) 15_000L else 0L
            val index = codec.dequeueOutputBuffer(bufferInfo, timeoutUs)
            if (index == MediaCodec.INFO_TRY_AGAIN_LATER) {
                break
            } else if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                runCatching { extractCsdFromFormat(codec.outputFormat) }.getOrNull()?.let { csdBytes = it }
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
                            frames.add(H264EncodedFrame(payload, isKey))
                        }
                    }
                } finally {
                    codec.releaseOutputBuffer(index, false)
                }
                attempts++
            }
        }
        return frames
    }

    fun release() {
        if (released) return
        released = true
        runCatching { codec.stop() }
        runCatching { codec.release() }
        runCatching { inputSurface.release() }
    }
}
