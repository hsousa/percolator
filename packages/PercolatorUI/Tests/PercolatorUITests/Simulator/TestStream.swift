#if os(macOS)
import CoreMedia
import CoreVideo
import Foundation
import PercolatorClient
import PercolatorProtocol
import VideoToolbox

/// A real H.264/HEVC stream encoded in the test with `VTCompressionSession` (the daemon encoder's settings: real time,
/// no reordering, AVCC/HVCC with 4-byte NAL lengths). Never hand-written bytes.
struct TestStream {
    var config: SimulatorLaneConfig
    var frames: [SimulatorEncodedFrame]

    static func canEncode(_ codec: SimulatorCodec) -> Bool {
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(allocator: nil, width: 64, height: 64, codecType: codecType(codec),
                                                encoderSpecification: nil, imageBufferAttributes: nil,
                                                compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
                                                compressionSessionOut: &session)
        guard status == noErr, let session else { return false }
        VTCompressionSessionInvalidate(session)
        return true
    }

    private static func codecType(_ codec: SimulatorCodec) -> CMVideoCodecType {
        codec == .h264 ? kCMVideoCodecType_H264 : kCMVideoCodecType_HEVC
    }

    /// The encoder's output handler runs on its own thread; `CMSampleBuffer` isn't Sendable, so a plain lock.
    private final class Outputs: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [CMSampleBuffer] = []
        var samples: [CMSampleBuffer] { lock.withLock { stored } }
        func append(_ sample: CMSampleBuffer) { lock.withLock { stored.append(sample) } }
    }

    /// `count` frames (first a keyframe, the rest deltas) of a moving gradient; nil when encoding fails here.
    static func make(_ codec: SimulatorCodec, width: Int = 64, height: Int = 64, count: Int = 3, epoch: UInt32 = 1) -> TestStream? {
        var created: VTCompressionSession?
        guard VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height), codecType: codecType(codec),
                                         encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
                                         outputCallback: nil, refcon: nil, compressionSessionOut: &created) == noErr,
              let session = created else { return nil }
        defer { VTCompressionSessionInvalidate(session) }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: 1000 as CFNumber)
        // As the browser host encodes it (`encoder.m`): the SDK headers don't declare this profile.
        if codec == .hevc444 {
            guard VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel,
                                       value: "HEVC_Main444_AutoLevel" as CFString) == noErr else { return nil }
        }
        let outputs = Outputs()
        for index in 0..<count {
            guard let pixels = gradient(width: width, height: height, shift: index * 8) else { return nil }
            let pts = CMTime(value: CMTimeValue(index) * 33_333, timescale: 1_000_000)
            let options = index == 0 ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary : nil
            let status = VTCompressionSessionEncodeFrame(session, imageBuffer: pixels, presentationTimeStamp: pts,
                                                         duration: .invalid, frameProperties: options, infoFlagsOut: nil) { status, _, sample in
                guard status == noErr, let sample else { return }
                outputs.append(sample)
            }
            guard status == noErr else { return nil }
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: pts)
        }
        let samples = outputs.samples
        guard samples.count == count, let format = CMSampleBufferGetFormatDescription(samples[0]),
              let sets = parameterSets(format, codec: codec) else { return nil }
        let frames = samples.enumerated().compactMap { index, sample in frame(sample, seq: UInt32(index)) }
        guard frames.count == count else { return nil }
        let config = SimulatorLaneConfig(codec: codec, pixelWidth: UInt16(width), pixelHeight: UInt16(height), displayScale: 1,
                                         orientationDegrees: 0, parameterSets: sets, epoch: epoch)
        return TestStream(config: config, frames: frames)
    }

    private static func frame(_ sample: CMSampleBuffer, seq: UInt32) -> SimulatorEncodedFrame? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        let length = CMBlockBufferGetDataLength(block)
        var payload = Data(count: length)
        let status = payload.withUnsafeMutableBytes { raw in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
        }
        guard status == noErr else { return nil }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[String: Any]]
        let notSync = attachments?.first?[kCMSampleAttachmentKey_NotSync as String] as? Bool ?? false
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        return SimulatorEncodedFrame(seq: seq, keyframe: !notSync, ptsUs: UInt64(pts.convertScale(1_000_000, method: .default).value),
                                     payload: payload)
    }

    private static func parameterSets(_ format: CMFormatDescription, codec: SimulatorCodec) -> [Data]? {
        typealias Getter = (CMFormatDescription, Int, UnsafeMutablePointer<UnsafePointer<UInt8>?>?, UnsafeMutablePointer<Int>?,
                            UnsafeMutablePointer<Int>?, UnsafeMutablePointer<Int32>?) -> OSStatus
        let get: Getter = codec != .h264
            ? { CMVideoFormatDescriptionGetHEVCParameterSetAtIndex($0, parameterSetIndex: $1, parameterSetPointerOut: $2,
                                                                   parameterSetSizeOut: $3, parameterSetCountOut: $4,
                                                                   nalUnitHeaderLengthOut: $5) }
            : { CMVideoFormatDescriptionGetH264ParameterSetAtIndex($0, parameterSetIndex: $1, parameterSetPointerOut: $2,
                                                                   parameterSetSizeOut: $3, parameterSetCountOut: $4,
                                                                   nalUnitHeaderLengthOut: $5) }
        var count = 0
        var nalLength: Int32 = 0
        guard get(format, 0, nil, nil, &count, &nalLength) == noErr, count > 0, nalLength == 4 else { return nil }
        var sets: [Data] = []
        for index in 0..<count {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            guard get(format, index, &pointer, &size, nil, nil) == noErr, let pointer, size > 0 else { return nil }
            sets.append(Data(bytes: pointer, count: size))
        }
        return sets
    }

    private static func gradient(width: Int, height: Int, shift: Int) -> CVPixelBuffer? {
        var created: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &created) == kCVReturnSuccess,
              let buffer = created else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            let row = (base + y * rowBytes).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width {
                row[x * 4] = UInt8(truncatingIfNeeded: x * 4 + shift)
                row[x * 4 + 1] = UInt8(truncatingIfNeeded: y * 4)
                row[x * 4 + 2] = UInt8(truncatingIfNeeded: x + y)
                row[x * 4 + 3] = 255
            }
        }
        return buffer
    }
}
#endif
