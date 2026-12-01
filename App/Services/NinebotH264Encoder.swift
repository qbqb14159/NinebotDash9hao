// VideoToolbox hardware H.264 Baseline encoder adapted from CarWithin.
import AVFoundation
import Foundation
import NavHUDCore
import VideoToolbox

struct H264EncodedFrame {
    let data: Data
    let isKeyframe: Bool
    let presentationTime: CMTime
}

private final class H264CallbackBox {
    var handler: ((Result<H264EncodedFrame, Error>) -> Void)?
}

private let h264OutputCallback: VTCompressionOutputCallback = { reference, _, status, infoFlags, sampleBuffer in
    guard let reference else { return }
    let box = Unmanaged<H264CallbackBox>.fromOpaque(reference).takeUnretainedValue()
    guard status == noErr else {
        box.handler?(.failure(NinebotH264EncoderError.compression(status)))
        return
    }
    if infoFlags.contains(.frameDropped) || sampleBuffer == nil {
        box.handler?(.failure(NinebotH264EncoderError.frameDropped))
        return
    }
    guard let sampleBuffer, CMSampleBufferDataIsReady(sampleBuffer) else {
        box.handler?(.failure(NinebotH264EncoderError.missingSampleBuffer))
        return
    }

    do {
        var notSync = false
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
           let first = attachments.first {
            notSync = (first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
        }
        let isKeyframe = !notSync

        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
            throw NinebotH264EncoderError.missingBlockBuffer
        }
        let length = CMBlockBufferGetDataLength(blockBuffer)
        var avcc = Data(count: length)
        let copyStatus = avcc.withUnsafeMutableBytes { bytes -> OSStatus in
            guard let destination = bytes.baseAddress else { return kCMBlockBufferBadCustomBlockSourceErr }
            return CMBlockBufferCopyDataBytes(blockBuffer, atOffset: 0, dataLength: length, destination: destination)
        }
        guard copyStatus == kCMBlockBufferNoErr else {
            throw NinebotH264EncoderError.blockCopy(copyStatus)
        }

        var annexB = try H264AnnexB.convertFromAVCC(avcc)

        if isKeyframe, let format = CMSampleBufferGetFormatDescription(sampleBuffer) {
            var parameterSets = Data()
            var setCount = 0
            var nalHeaderLen: Int32 = 0
            for index in 0..<2 {
                var ptr: UnsafePointer<UInt8>?
                var size = 0
                let psStatus = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    format,
                    parameterSetIndex: index,
                    parameterSetPointerOut: &ptr,
                    parameterSetSizeOut: &size,
                    parameterSetCountOut: &setCount,
                    nalUnitHeaderLengthOut: &nalHeaderLen
                )
                if psStatus == noErr, let ptr, size > 0 {
                    parameterSets.append(contentsOf: [0, 0, 0, 1])
                    parameterSets.append(ptr, count: size)
                }
            }
            if !H264AnnexB.containsNAL(type: 7, in: annexB) || !H264AnnexB.containsNAL(type: 8, in: annexB) {
                annexB = parameterSets + annexB
            }
        }

        guard !isKeyframe || (H264AnnexB.containsNAL(type: 7, in: annexB) && H264AnnexB.containsNAL(type: 8, in: annexB)) else {
            throw NinebotH264EncoderError.missingParameterSets
        }

        box.handler?(.success(H264EncodedFrame(
            data: annexB,
            isKeyframe: isKeyframe,
            presentationTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        )))
    } catch {
        box.handler?(.failure(error))
    }
}

final class NinebotH264Encoder {
    private var session: VTCompressionSession?
    private let callbackBox = H264CallbackBox()
    private let fps: Int

    init(
        width: Int,
        height: Int,
        fps: Int,
        bitrate: Int,
        profileLevel: CFString = kVTProfileLevel_H264_Baseline_AutoLevel,
        output: @escaping (Result<H264EncodedFrame, Error>) -> Void
    ) throws {
        self.fps = max(1, fps)
        callbackBox.handler = output

        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey: true
        ]

        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary,
            compressedDataAllocator: nil,
            outputCallback: h264OutputCallback,
            refcon: Unmanaged.passUnretained(callbackBox).toOpaque(),
            compressionSessionOut: &created
        )
        guard status == noErr, let created else {
            throw NinebotH264EncoderError.create(status)
        }
        session = created
        do {
            try configure(created, bitrate: bitrate, profileLevel: profileLevel)
        } catch {
            VTCompressionSessionInvalidate(created)
            session = nil
            throw error
        }
    }

    private func configure(_ created: VTCompressionSession, bitrate: Int, profileLevel: CFString) throws {
        try setProperty(kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        try setProperty(kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        try setProperty(kVTCompressionPropertyKey_ProfileLevel, value: profileLevel)
        try setProperty(kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber)
        try setProperty(kVTCompressionPropertyKey_ExpectedFrameRate, value: fps as CFNumber)
        try setProperty(kVTCompressionPropertyKey_MaxKeyFrameInterval, value: fps as CFNumber)
        try setProperty(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: 1 as CFNumber)
        let byteLimit = max(1, bitrate * 3 / 2 / 8)
        try setProperty(kVTCompressionPropertyKey_DataRateLimits, value: [byteLimit, 1] as CFArray)
        try? setProperty(kVTCompressionPropertyKey_MaxFrameDelayCount, value: 0 as CFNumber)
        try? setProperty(kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, value: kCFBooleanTrue)

        let prepStatus = VTCompressionSessionPrepareToEncodeFrames(created)
        guard prepStatus == noErr else { throw NinebotH264EncoderError.prepare(prepStatus) }
    }

    /// 在线动态调整 H.264 编码码率（供 NinebotCongestionGovernor 拥塞降级/恢复时无重建平滑生效）
    func updateBitrate(_ bitrate: Int) {
        let clamped = max(450_000, bitrate)
        try? setProperty(kVTCompressionPropertyKey_AverageBitRate, value: clamped as CFNumber)
        let byteLimit = max(1, clamped * 3 / 2 / 8)
        try? setProperty(kVTCompressionPropertyKey_DataRateLimits, value: [byteLimit, 1] as CFArray)
    }

    deinit { invalidate() }

    func encode(_ pixelBuffer: CVPixelBuffer, presentationTime: CMTime, forceKeyframe: Bool) throws {
        guard let session else { throw NinebotH264EncoderError.invalidated }
        var flags = VTEncodeInfoFlags()
        let props: CFDictionary? = forceKeyframe ? ([kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary) : nil
        let status = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: presentationTime,
            duration: CMTime(value: 1, timescale: CMTimeScale(fps)),
            frameProperties: props,
            sourceFrameRefcon: nil,
            infoFlagsOut: &flags
        )
        guard status == noErr else { throw NinebotH264EncoderError.encode(status) }
    }

    func complete() {
        guard let session else { return }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
    }

    func invalidate() {
        guard let session else { return }
        VTCompressionSessionInvalidate(session)
        self.session = nil
        callbackBox.handler = nil
    }

    private func setProperty(_ key: CFString, value: CFTypeRef) throws {
        guard let session else { throw NinebotH264EncoderError.invalidated }
        let status = VTSessionSetProperty(session, key: key, value: value)
        guard status == noErr else { throw NinebotH264EncoderError.property(key as String, status) }
    }
}

enum NinebotH264EncoderError: LocalizedError {
    case create(OSStatus)
    case property(String, OSStatus)
    case prepare(OSStatus)
    case encode(OSStatus)
    case compression(OSStatus)
    case blockCopy(OSStatus)
    case missingSampleBuffer
    case missingBlockBuffer
    case missingParameterSets
    case frameDropped
    case invalidated

    var isInvalidSession: Bool {
        switch self {
        case .encode(let code), .compression(let code):
            return code == kVTInvalidSessionErr || code == -12903
        default:
            return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .frameDropped: return "编码器丢弃一帧"
        case .create(let code): return "无法创建 H.264 编码器（\(code)）"
        case .property(let key, let code): return "编码器参数 \(key) 不受支持（\(code)）"
        case .prepare(let code): return "H.264 编码器初始化失败（\(code)）"
        case .encode(let code): return "H.264 编码帧提交失败（\(code)）"
        case .compression(let code): return "H.264 硬件压缩失败（\(code)）"
        case .blockCopy(let code): return "读取 H.264 压缩输出失败（\(code)）"
        case .missingSampleBuffer: return "编码器未返回样本缓冲"
        case .missingBlockBuffer: return "编码器输出缺少数据块"
        case .missingParameterSets: return "H.264 关键帧缺少 SPS/PPS"
        case .invalidated: return "H.264 编码器已关闭"
        }
    }
}
