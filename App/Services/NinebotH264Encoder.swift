// VideoToolbox hardware H.264 Baseline encoder with Full-Range NV12 SIMD conversion (eliminates washed-out grays on TFT).
import Accelerate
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
    private let lock = NSLock()
    private var _handler: ((Result<H264EncodedFrame, Error>) -> Void)?

    var handler: ((Result<H264EncodedFrame, Error>) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _handler
        }
        set {
            lock.lock()
            _handler = newValue
            lock.unlock()
        }
    }

    func invoke(_ result: Result<H264EncodedFrame, Error>) {
        let cb = handler
        cb?(result)
    }
}

private let h264OutputCallback: VTCompressionOutputCallback = { reference, _, status, infoFlags, sampleBuffer in
    guard let reference else { return }
    let box = Unmanaged<H264CallbackBox>.fromOpaque(reference).takeUnretainedValue()
    guard status == noErr else {
        box.invoke(.failure(NinebotH264EncoderError.compression(status)))
        return
    }
    if infoFlags.contains(.frameDropped) || sampleBuffer == nil {
        box.invoke(.failure(NinebotH264EncoderError.frameDropped))
        return
    }
    guard let sampleBuffer, CMSampleBufferDataIsReady(sampleBuffer) else {
        box.invoke(.failure(NinebotH264EncoderError.missingSampleBuffer))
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

        box.invoke(.success(H264EncodedFrame(
            data: annexB,
            isKeyframe: isKeyframe,
            presentationTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        )))
    } catch {
        box.invoke(.failure(error))
    }
}

final class NinebotH264Encoder {
    private var session: VTCompressionSession?
    private let callbackBox = H264CallbackBox()
    private let width: Int
    private let height: Int
    private let fps: Int
    private var nv12Pool: CVPixelBufferPool?
    private var vImageConversionInfo: vImage_ARGBToYpCbCr?

    init(
        width: Int,
        height: Int,
        fps: Int,
        bitrate: Int,
        profileLevel: CFString = kVTProfileLevel_H264_Baseline_AutoLevel,
        output: @escaping (Result<H264EncodedFrame, Error>) -> Void
    ) throws {
        self.width = width
        self.height = height
        self.fps = max(1, fps)
        callbackBox.handler = output

        // 初始化 Full-Range (Y: 0..255, CbCr: 0..255) NV12 SIMD 转换表与池化缓冲，消除车机黑底发灰
        var pixelRange = vImage_YpCbCrPixelRange(
            Yp_bias: 0,
            CbCr_bias: 128,
            YpRangeMax: 255,
            CbCrRangeMax: 255,
            YpMax: 255,
            YpMin: 0,
            CbCrMax: 255,
            CbCrMin: 0
        )
        var convInfo = vImage_ARGBToYpCbCr()
        var sessionPixelFormat: OSType = kCVPixelFormatType_32BGRA
        if let matrix = kvImage_ARGBToYpCbCrMatrix_ITU_R_601_4,
           vImageConvert_ARGBToYpCbCr_GenerateConversion(
               matrix,
               &pixelRange,
               &convInfo,
               kvImageARGB8888,
               kvImage420Yp8_CbCr8,
               vImage_Flags(kvImageNoFlags)
           ) == kvImageNoError {
            self.vImageConversionInfo = convInfo
            let poolAttrs: [CFString: Any] = [kCVPixelBufferPoolMinimumBufferCountKey: 3]
            let bufAttrs: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
            ]
            var pool: CVPixelBufferPool?
            if CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs as CFDictionary, bufAttrs as CFDictionary, &pool) == kCVReturnSuccess {
                self.nv12Pool = pool
                sessionPixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            }
        }

        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: sessionPixelFormat,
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
        let encodeBuffer: CVPixelBuffer
        if CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA,
           let converted = convertBGRAToFullRangeNV12(pixelBuffer) {
            encodeBuffer = converted
        } else {
            encodeBuffer = pixelBuffer
        }
        var flags = VTEncodeInfoFlags()
        let props: CFDictionary? = forceKeyframe ? ([kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary) : nil
        let status = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: encodeBuffer,
            presentationTimeStamp: presentationTime,
            duration: CMTime(value: 1, timescale: CMTimeScale(fps)),
            frameProperties: props,
            sourceFrameRefcon: nil,
            infoFlagsOut: &flags
        )
        guard status == noErr else { throw NinebotH264EncoderError.encode(status) }
    }

    private func convertBGRAToFullRangeNV12(_ src: CVPixelBuffer) -> CVPixelBuffer? {
        guard var info = vImageConversionInfo else { return nil }
        let srcW = CVPixelBufferGetWidth(src)
        let srcH = CVPixelBufferGetHeight(src)
        guard srcW == width, srcH == height, srcW % 2 == 0, srcH % 2 == 0 else { return nil }

        var dstOpt: CVPixelBuffer?
        if let pool = nv12Pool {
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &dstOpt)
        }
        guard let dst = dstOpt else { return nil }

        CVPixelBufferLockBaseAddress(src, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(src, .readOnly) }
        CVPixelBufferLockBaseAddress(dst, [])
        defer { CVPixelBufferUnlockBaseAddress(dst, []) }

        guard let srcBase = CVPixelBufferGetBaseAddress(src),
              let yBase = CVPixelBufferGetBaseAddressOfPlane(dst, 0),
              let cbcrBase = CVPixelBufferGetBaseAddressOfPlane(dst, 1) else {
            return nil
        }

        var srcBuf = vImage_Buffer(
            data: srcBase,
            height: vImagePixelCount(srcH),
            width: vImagePixelCount(srcW),
            rowBytes: CVPixelBufferGetBytesPerRow(src)
        )
        var yBuf = vImage_Buffer(
            data: yBase,
            height: vImagePixelCount(srcH),
            width: vImagePixelCount(srcW),
            rowBytes: CVPixelBufferGetBytesPerRowOfPlane(dst, 0)
        )
        var cbcrBuf = vImage_Buffer(
            data: cbcrBase,
            height: vImagePixelCount(srcH / 2),
            width: vImagePixelCount(srcW / 2),
            rowBytes: CVPixelBufferGetBytesPerRowOfPlane(dst, 1)
        )
        // 32BGRA [B, G, R, A] -> ARGB permute [3, 2, 1, 0]
        var permute: [UInt8] = [3, 2, 1, 0]
        let err = vImageConvert_ARGB8888To420Yp8_CbCr8(
            &srcBuf,
            &yBuf,
            &cbcrBuf,
            &info,
            &permute,
            vImage_Flags(kvImageNoFlags)
        )
        return err == kvImageNoError ? dst : nil
    }

    func complete() {
        guard let session else { return }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
    }

    func invalidate() {
        callbackBox.handler = nil
        if let session {
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(session)
            self.session = nil
        }
        if let pool = nv12Pool {
            CVPixelBufferPoolFlush(pool, [])
            nv12Pool = nil
        }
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
