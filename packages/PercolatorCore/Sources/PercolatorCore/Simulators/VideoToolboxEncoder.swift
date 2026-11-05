import CoreMedia
import CoreVideo
import Foundation
import PercolatorProtocol
import VideoToolbox

/// The production `FrameEncoding` (#289): a real-time `VTCompressionSession` (HEVC when preferred and hardware
/// accelerated, else H.264, software allowed), BGRA ring snapshots copied into a pooled `CVPixelBuffer` and scaled to
/// the configured size by a `VTPixelTransferSession`. One `encode` in flight at a time (a second throws "busy"). Every VideoToolbox call runs on one serial queue (an `encode` and the `stop` that
/// invalidates the session never overlap); the lock guards the state shared with callers.
final class VideoToolboxEncoder: FrameEncoding, @unchecked Sendable {
    /// Bits per pixel per frame for `AverageBitRate` (× `frameRate`), capped at `maxBitRate`.
    static let bitsPerPixel = 0.1
    static let frameRate = 30
    static let maxBitRate = 8_000_000
    static let minBitRate = 500_000
    static let keyframeIntervalSeconds = 10

    private let queue = DispatchQueue(label: "percolator.simulator.video-encoder", qos: .userInteractive)
    private let lock = NSLock()
    // Guarded by `lock`; the session objects are only used on `queue`.
    private var session: VTCompressionSession?
    private var transfer: VTPixelTransferSession?
    private var config: EncoderConfig?
    private var stopped = false
    private var forceNext = false
    private var pending: (id: UInt64, continuation: CheckedContinuation<EncodedFrame?, any Error>)?
    private var nextID: UInt64 = 0
    /// `queue` only: reused native-size source buffers, rebuilt when the ring size changes.
    private var sourcePool: CVPixelBufferPool?
    private var sourcePoolSize = (width: 0, height: 0)
    /// Test seam: runs on the queue at the start of every encode (a test parks the queue here).
    private let encodeGate: (@Sendable () -> Void)?

    init(encodeGate: (@Sendable () -> Void)? = nil) {
        self.encodeGate = encodeGate
    }

    /// True while an `encode` has not completed (test seam).
    var isEncoding: Bool { lock.withLock { pending != nil } }
    /// `queue` only: the last presentation time handed to the session (times must increase).
    private var lastPts: Int64 = -1

    func configure(codecPrefs: [SimulatorCodec], width: Int, height: Int) async throws -> EncoderConfig {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<EncoderConfig, any Error>) in
            queue.async {
                continuation.resume(with: Result { try self.configureOnQueue(codecPrefs: codecPrefs, width: width, height: height) })
            }
        }
    }

    func encode(_ pixels: Data, width: Int, height: Int, bytesPerRow: Int, ptsUs: UInt64, forceKeyframe: Bool) async throws -> EncodedFrame? {
        guard width > 0, height > 0, bytesPerRow >= width * 4, pixels.count >= bytesPerRow * (height - 1) + width * 4 else {
            throw Self.failure("Invalid frame geometry")
        }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<EncodedFrame?, any Error>) in
            let admission = lock.withLock { () -> Admission in
                guard !stopped else { return .refused(Self.stoppedError) }
                guard session != nil else { return .refused(Self.notConfiguredError) }
                guard pending == nil else { return .refused(Self.busyError) }
                nextID += 1
                pending = (nextID, continuation)
                return .admitted(nextID)
            }
            let id: UInt64
            switch admission {
            case .admitted(let admitted): id = admitted
            case .refused(let error):
                continuation.resume(throwing: error)
                return
            }
            queue.async {
                let result = Result {
                    try self.encodeOnQueue(pixels, width: width, height: height, bytesPerRow: bytesPerRow, ptsUs: ptsUs,
                                           forceKeyframe: forceKeyframe)
                }
                self.finish(id, result)
            }
        }
    }

    private enum Admission {
        case admitted(UInt64)
        case refused(ProtocolError)
    }

    /// Idempotent. A waiting `encode` throws at once; the session is invalidated on the queue after any running encode.
    func stop() async {
        let waiting = lock.withLock {
            stopped = true
            defer { pending = nil }
            return pending
        }
        waiting?.continuation.resume(throwing: Self.stoppedError)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                self.teardownOnQueue()
                continuation.resume()
            }
        }
    }

    // MARK: - Queue

    private func configureOnQueue(codecPrefs: [SimulatorCodec], width: Int, height: Int) throws -> EncoderConfig {
        guard !codecPrefs.isEmpty else { throw Self.failure("No codec was requested") }
        guard width > 0, height > 0 else { throw Self.failure("Invalid video size") }
        guard !lock.withLock({ stopped }) else { throw Self.stoppedError }
        teardownOnQueue()
        var seen: Set<SimulatorCodec> = []
        for codec in codecPrefs where (codec == .hevc || codec == .h264) && seen.insert(codec).inserted {
            guard let made = Self.makeSession(codec: codec, width: width, height: height) else { continue }
            lastPts = -1
            guard let parameterSets = try? prime(made, codec: codec, width: width, height: height) else {
                VTCompressionSessionInvalidate(made)
                continue
            }
            var pixelTransfer: VTPixelTransferSession?
            guard VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &pixelTransfer) == noErr,
                  let pixelTransfer else {
                VTCompressionSessionInvalidate(made)
                throw Self.failure("Couldn't create a pixel transfer session")
            }
            // Best-effort: averaging (not decimating) downsampling when the ring is larger than the target.
            _ = VTSessionSetProperty(pixelTransfer, key: kVTPixelTransferPropertyKey_DownsamplingMode,
                                     value: kVTDownsamplingMode_Average)
            let config = EncoderConfig(codec: codec, pixelWidth: width, pixelHeight: height, parameterSets: parameterSets)
            let installed = lock.withLock {
                guard !stopped else { return false }
                session = made
                transfer = pixelTransfer
                self.config = config
                forceNext = true
                return true
            }
            guard installed else {
                VTCompressionSessionInvalidate(made)
                VTPixelTransferSessionInvalidate(pixelTransfer)
                throw Self.stoppedError
            }
            return config
        }
        throw Self.failure("No usable video encoder for \(codecPrefs)")
    }

    private func encodeOnQueue(_ pixels: Data, width: Int, height: Int, bytesPerRow: Int, ptsUs: UInt64,
                               forceKeyframe: Bool) throws -> EncodedFrame? {
        let current = lock.withLock { () -> (VTCompressionSession, VTPixelTransferSession, EncoderConfig, Bool)? in
            guard !stopped, let session, let transfer, let config else { return nil }
            defer { forceNext = false }
            return (session, transfer, config, forceNext)
        }
        guard let (session, transfer, config, configured) = current else { throw Self.stoppedError }
        encodeGate?()
        let source = try Self.pixelBuffer(copying: pixels, width: width, height: height, bytesPerRow: bytesPerRow,
                                          pool: try pool(width: width, height: height))
        var input = source
        if width != config.pixelWidth || height != config.pixelHeight {
            let scaled = try Self.pixelBuffer(width: config.pixelWidth, height: config.pixelHeight,
                                              pool: VTCompressionSessionGetPixelBufferPool(session))
            let status = VTPixelTransferSessionTransferImage(transfer, from: source, to: scaled)
            guard status == noErr else { throw Self.failure("Scaling failed (\(status))") }
            input = scaled
        }
        let pts = max(Int64(clamping: ptsUs), lastPts + 1)
        lastPts = pts
        return try Self.encodeSync(session, input, pts: pts, forceKeyframe: forceKeyframe || configured).frame
    }

    private func pool(width: Int, height: Int) throws -> CVPixelBufferPool {
        if let sourcePool, sourcePoolSize == (width, height) { return sourcePool }
        let attributes = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ] as CFDictionary
        var made: CVPixelBufferPool?
        guard CVPixelBufferPoolCreate(nil, nil, attributes, &made) == kCVReturnSuccess, let made else {
            throw Self.failure("Couldn't create a pixel buffer pool")
        }
        sourcePool = made
        sourcePoolSize = (width, height)
        return made
    }

    /// Encodes one gray frame so the parameter sets are known before the first real frame (the next frame is forced
    /// to a keyframe).
    private func prime(_ session: VTCompressionSession, codec: SimulatorCodec, width: Int, height: Int) throws -> [Data] {
        let buffer = try Self.pixelBuffer(width: width, height: height, pool: VTCompressionSessionGetPixelBufferPool(session))
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            memset(base, 0x80, CVPixelBufferGetBytesPerRow(buffer) * height)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        lastPts = 0
        let output = try Self.encodeSync(session, buffer, pts: 0, forceKeyframe: true)
        guard let format = output.format else { throw Self.failure("The encoder produced no format") }
        return try Self.parameterSets(format, codec: codec)
    }

    private func teardownOnQueue() {
        let (oldSession, oldTransfer) = lock.withLock {
            defer {
                session = nil
                transfer = nil
                config = nil
            }
            return (session, transfer)
        }
        if let oldSession {
            VTCompressionSessionCompleteFrames(oldSession, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(oldSession)
        }
        if let oldTransfer { VTPixelTransferSessionInvalidate(oldTransfer) }
        sourcePool = nil
        sourcePoolSize = (0, 0)
    }

    private func finish(_ id: UInt64, _ result: Result<EncodedFrame?, any Error>) {
        let waiting = lock.withLock { () -> CheckedContinuation<EncodedFrame?, any Error>? in
            guard let pending, pending.id == id else { return nil }
            self.pending = nil
            return pending.continuation
        }
        waiting?.resume(with: result)
    }

    // MARK: - VideoToolbox

    private static func makeSession(codec: SimulatorCodec, width: Int, height: Int) -> VTCompressionSession? {
        let codecType = codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
        let specification = [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: kCFBooleanTrue] as CFDictionary
        let sourceAttributes = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ] as CFDictionary
        var made: VTCompressionSession?
        let status = VTCompressionSessionCreate(allocator: nil, width: Int32(clamping: width), height: Int32(clamping: height),
                                                codecType: codecType, encoderSpecification: specification,
                                                imageBufferAttributes: sourceAttributes, compressedDataAllocator: nil,
                                                outputCallback: nil, refcon: nil, compressionSessionOut: &made)
        guard status == noErr, let made else { return nil }
        let bitRate = min(maxBitRate, max(minBitRate, Int(Double(width * height) * bitsPerPixel) * frameRate))
        let profile = codec == .hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel
        let required: [(CFString, CFTypeRef)] = [
            (kVTCompressionPropertyKey_RealTime, kCFBooleanTrue),
            (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse),
            (kVTCompressionPropertyKey_ProfileLevel, profile),
        ]
        for (key, value) in required where VTSessionSetProperty(made, key: key, value: value) != noErr {
            VTCompressionSessionInvalidate(made)
            return nil
        }
        // Tuning: an encoder that refuses one of these still encodes.
        let tuning: [(CFString, CFTypeRef)] = [
            (kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, keyframeIntervalSeconds as CFNumber),
            (kVTCompressionPropertyKey_MaxKeyFrameInterval, keyframeIntervalSeconds * frameRate as CFNumber),
            (kVTCompressionPropertyKey_ExpectedFrameRate, frameRate as CFNumber),
            (kVTCompressionPropertyKey_AverageBitRate, bitRate as CFNumber),
            (kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, kCFBooleanTrue),
            (kVTCompressionPropertyKey_MaxFrameDelayCount, 0 as CFNumber),
        ]
        for (key, value) in tuning { _ = VTSessionSetProperty(made, key: key, value: value) }
        guard VTCompressionSessionPrepareToEncodeFrames(made) == noErr else {
            VTCompressionSessionInvalidate(made)
            return nil
        }
        // HEVC only when hardware accelerated (software HEVC is too slow for real time); H.264 may run in software.
        if codec == .hevc, !isHardwareAccelerated(made) {
            VTCompressionSessionInvalidate(made)
            return nil
        }
        return made
    }

    private static func isHardwareAccelerated(_ session: VTCompressionSession) -> Bool {
        var value: CFTypeRef?
        let status = withUnsafeMutablePointer(to: &value) {
            VTSessionCopyProperty(session, key: kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder,
                                  allocator: nil, valueOut: $0)
        }
        guard status == noErr, let value, CFGetTypeID(value) == CFBooleanGetTypeID() else { return false }
        return CFBooleanGetValue(unsafeDowncast(value, to: CFBoolean.self))
    }

    /// What one output handler call produced (the handler may run on a VideoToolbox thread).
    private final class Output: @unchecked Sendable {
        let lock = NSLock()
        var status: OSStatus = noErr
        var frame: EncodedFrame?
        var format: CMFormatDescription?
        var called = false
    }

    /// Encodes `buffer` and waits for its output (`CompleteFrames` through `pts`). nil frame = dropped.
    private static func encodeSync(_ session: VTCompressionSession, _ buffer: CVPixelBuffer, pts: Int64,
                                   forceKeyframe: Bool) throws -> (frame: EncodedFrame?, format: CMFormatDescription?) {
        let output = Output()
        let time = CMTime(value: pts, timescale: 1_000_000)
        let properties = forceKeyframe ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary : nil
        let status = VTCompressionSessionEncodeFrame(session, imageBuffer: buffer, presentationTimeStamp: time, duration: .invalid,
                                                     frameProperties: properties, infoFlagsOut: nil) { status, flags, sample in
            let frame = (status == noErr && !flags.contains(.frameDropped)) ? sample.flatMap(Self.encodedFrame) : nil
            let format = sample.flatMap(CMSampleBufferGetFormatDescription)
            output.lock.withLock {
                output.called = true
                output.status = status
                output.frame = frame
                output.format = format
            }
        }
        guard status == noErr else { throw failure("Encoding failed (\(status))") }
        let completed = VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: time)
        guard completed == noErr else { throw failure("Encoding failed (\(completed))") }
        return try output.lock.withLock {
            guard output.status == noErr else { throw failure("Encoding failed (\(output.status))") }
            return (output.frame, output.format)
        }
    }

    private static func encodedFrame(_ sample: CMSampleBuffer) -> EncodedFrame? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0 else { return nil }
        var payload = Data(count: length)
        let status = payload.withUnsafeMutableBytes { raw in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
        }
        guard status == noErr else { return nil }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[String: Any]]
        let notSync = attachments?.first?[kCMSampleAttachmentKey_NotSync as String] as? Bool ?? false
        return EncodedFrame(payload: payload, keyframe: !notSync)
    }

    /// The SPS/PPS (H.264) or VPS/SPS/PPS (HEVC) in `format`; NAL lengths must be 4 bytes (what decoders assume).
    private static func parameterSets(_ format: CMFormatDescription, codec: SimulatorCodec) throws -> [Data] {
        typealias Getter = (CMFormatDescription, Int, UnsafeMutablePointer<UnsafePointer<UInt8>?>?, UnsafeMutablePointer<Int>?,
                            UnsafeMutablePointer<Int>?, UnsafeMutablePointer<Int32>?) -> OSStatus
        let get: Getter = codec == .hevc
            ? { CMVideoFormatDescriptionGetHEVCParameterSetAtIndex($0, parameterSetIndex: $1, parameterSetPointerOut: $2,
                                                                   parameterSetSizeOut: $3, parameterSetCountOut: $4,
                                                                   nalUnitHeaderLengthOut: $5) }
            : { CMVideoFormatDescriptionGetH264ParameterSetAtIndex($0, parameterSetIndex: $1, parameterSetPointerOut: $2,
                                                                   parameterSetSizeOut: $3, parameterSetCountOut: $4,
                                                                   nalUnitHeaderLengthOut: $5) }
        var count = 0
        var nalLength: Int32 = 0
        guard get(format, 0, nil, nil, &count, &nalLength) == noErr, count > 0, nalLength == 4 else {
            throw failure("The encoder produced no parameter sets")
        }
        return try (0..<count).map { index in
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            guard get(format, index, &pointer, &size, nil, nil) == noErr, let pointer, size > 0 else {
                throw failure("The encoder produced an empty parameter set")
            }
            return Data(bytes: pointer, count: size)
        }
    }

    private static func pixelBuffer(width: Int, height: Int, pool: CVPixelBufferPool?) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        if let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer,
           CVPixelBufferGetWidth(buffer) == width, CVPixelBufferGetHeight(buffer) == height {
            return buffer
        }
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        let status = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &buffer)
        guard status == kCVReturnSuccess, let buffer else { throw failure("Couldn't allocate a pixel buffer (\(status))") }
        return buffer
    }

    /// A pooled BGRA buffer holding a copy of `pixels`, row by row (`bytesPerRow` may exceed `width * 4`).
    private static func pixelBuffer(copying pixels: Data, width: Int, height: Int, bytesPerRow: Int,
                                    pool: CVPixelBufferPool) throws -> CVPixelBuffer {
        let buffer = try pixelBuffer(width: width, height: height, pool: pool)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw failure("Couldn't map a pixel buffer") }
        let destinationStride = CVPixelBufferGetBytesPerRow(buffer)
        let rowBytes = width * 4
        pixels.withUnsafeBytes { raw in
            guard let source = raw.baseAddress else { return }
            for row in 0..<height {
                memcpy(base + row * destinationStride, source + row * bytesPerRow, rowBytes)
            }
        }
        return buffer
    }

    private static func failure(_ message: String) -> ProtocolError {
        ProtocolError(code: .simulatorUnavailable, message: message)
    }

    private static var stoppedError: ProtocolError { failure("The video encoder was stopped") }
    private static var notConfiguredError: ProtocolError { failure("The video encoder isn't configured") }
    private static var busyError: ProtocolError { failure("The video encoder is busy with another frame") }
}
