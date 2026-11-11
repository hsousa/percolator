import CoreMedia
import CoreVideo
import Foundation
import PercolatorProtocol
import Synchronization
import Testing
import VideoToolbox
@testable import PercolatorCore

/// `VideoToolboxEncoder` against the real VideoToolbox: codec choice, sizes, keyframes, a decode round trip, stop.
/// Skipped (not failed) where no compression session can be created (VM/CI without an encoder). `.videoToolboxExclusive`:
/// no other VideoToolbox suite runs meanwhile; `.serialized`: one encoder session at a time inside it. Every encoder is
/// stopped (session invalidated) even when a test throws (`withEncoder`); decodes run off the cooperative pool
/// (`RoundTrip.decodeOffPool`).
@Suite(.serialized, .videoToolboxExclusive, .timeLimit(.minutes(1)),
       .enabled(if: VideoToolboxProbe.canEncode, "no VideoToolbox encoder on this machine"))
struct VideoToolboxEncoderTests {
    static let width = 320
    static let height = 568

    /// Runs `body` with `encoder` and always stops it afterwards (also when `body` throws), so no compression session
    /// outlives the test.
    @discardableResult
    static func withEncoder<T>(_ encoder: VideoToolboxEncoder = VideoToolboxEncoder(),
                               _ body: (VideoToolboxEncoder) async throws -> T) async throws -> T {
        do {
            let value = try await body(encoder)
            await encoder.stop()
            return value
        } catch {
            await encoder.stop()
            throw error
        }
    }

    @Test func encodesKeyframeFirstWithParameterSets() async throws {
        let frames = try await Self.withEncoder { encoder in
            let config = try await encoder.configure(codecPrefs: [.h264], width: Self.width, height: Self.height)
            #expect(config.codec == .h264)
            #expect(config.pixelWidth == Self.width)
            #expect(config.pixelHeight == Self.height)
            #expect(config.parameterSets.count >= 2)
            #expect(config.parameterSets.allSatisfy { !$0.isEmpty })
            var frames: [EncodedFrame] = []
            for index in 0..<6 {
                let pixels = Gradient.bgra(width: Self.width, height: Self.height, shift: index)
                if let frame = try await encoder.encode(pixels, width: Self.width, height: Self.height, bytesPerRow: Self.width * 4,
                                                        ptsUs: UInt64(index) * 33_333, forceKeyframe: index == 0) {
                    frames.append(frame)
                }
            }
            return frames
        }
        #expect(!frames.isEmpty)  // real time: the encoder may drop
        #expect(frames.first?.keyframe == true)
        #expect(frames.allSatisfy { !$0.payload.isEmpty })
    }

    @Test func forceKeyframeYieldsKeyframe() async throws {
        let last = try await Self.withEncoder { encoder in
            _ = try await encoder.configure(codecPrefs: [.h264], width: Self.width, height: Self.height)
            var last: EncodedFrame?
            for index in 0..<4 {
                let pixels = Gradient.bgra(width: Self.width, height: Self.height, shift: index)
                last = try await encoder.encode(pixels, width: Self.width, height: Self.height, bytesPerRow: Self.width * 4,
                                                ptsUs: UInt64(index + 1) * 33_333, forceKeyframe: index == 3)
            }
            return last
        }
        #expect(last?.keyframe == true)
    }

    @Test func scalesToTargetSize() async throws {
        let target = VideoEncodeLane.targetSize(width: Self.width, height: Self.height, maxLongSide: 160)
        let (config, frame) = try await Self.withEncoder { encoder in
            let config = try await encoder.configure(codecPrefs: [.h264], width: target.width, height: target.height)
            let pixels = Gradient.bgra(width: Self.width, height: Self.height, shift: 0)
            let frame = try #require(try await encoder.encode(pixels, width: Self.width, height: Self.height,
                                                              bytesPerRow: Self.width * 4, ptsUs: 1000, forceKeyframe: true))
            return (config, frame)
        }
        #expect(config.pixelHeight == 160)
        #expect(config.pixelWidth % 2 == 0 && config.pixelHeight % 2 == 0)
        let decoded = try await RoundTrip.decodeOffPool([frame], config: config)
        #expect(decoded.first?.width == config.pixelWidth)
        #expect(decoded.first?.height == config.pixelHeight)
        #expect(decoded.first?.isVaried == true)
    }

    @Test func hevcPrefsGiveHevcOrH264Fallback() async throws {
        let config = try await Self.withEncoder { encoder in
            try await encoder.configure(codecPrefs: [.hevc, .h264], width: Self.width, height: Self.height)
        }
        #expect(config.codec == .hevc || config.codec == .h264)
        #expect(config.parameterSets.count >= (config.codec == .hevc ? 3 : 2))
    }

    @Test(arguments: [SimulatorCodec.h264, .hevc]) func roundTripDecodes(codec: SimulatorCodec) async throws {
        let (config, frames, firstShift) = try await Self.withEncoder { encoder in
            let config = try await encoder.configure(codecPrefs: [codec, .h264], width: Self.width, height: Self.height)
            var frames: [EncodedFrame] = []
            var firstShift: Int?
            for index in 0..<6 {
                let pixels = Gradient.bgra(width: Self.width, height: Self.height, shift: index)
                if let frame = try await encoder.encode(pixels, width: Self.width, height: Self.height, bytesPerRow: Self.width * 4,
                                                        ptsUs: UInt64(index + 1) * 33_333, forceKeyframe: index == 0) {
                    frames.append(frame)
                    firstShift = firstShift ?? index
                }
            }
            return (config, frames, firstShift)
        }
        if codec == .h264 || VideoToolboxProbe.hardwareHEVC { #expect(config.codec == codec) }
        #expect(!frames.isEmpty)
        let decoded = try await RoundTrip.decodeOffPool(frames, config: config)
        #expect(decoded.count == frames.count)
        #expect(decoded.allSatisfy { $0.width == config.pixelWidth && $0.height == config.pixelHeight })
        #expect(decoded.first?.isVaried == true)
        if let first = decoded.first, let firstShift { Gradient.expectMatches(first, shift: firstShift) }
    }

    @Test func paddedRowsRoundTrip() async throws {
        let stride = Self.width * 4 + 64
        let (config, frame) = try await Self.withEncoder { encoder in
            let config = try await encoder.configure(codecPrefs: [.h264], width: Self.width, height: Self.height)
            let pixels = Gradient.bgra(width: Self.width, height: Self.height, shift: 0, bytesPerRow: stride)
            let frame = try #require(try await encoder.encode(pixels, width: Self.width, height: Self.height, bytesPerRow: stride,
                                                              ptsUs: 1000, forceKeyframe: true))
            return (config, frame)
        }
        let decoded = try #require(try await RoundTrip.decodeOffPool([frame], config: config).first)
        #expect(decoded.width == Self.width)
        #expect(decoded.isVaried)
        Gradient.expectMatches(decoded, shift: 0)
    }

    @Test func firstEncodeAfterConfigureIsKeyframeWithoutForce() async throws {
        let frame = try await Self.withEncoder { encoder in
            _ = try await encoder.configure(codecPrefs: [.h264], width: Self.width, height: Self.height)
            let pixels = Gradient.bgra(width: Self.width, height: Self.height, shift: 0)
            return try await encoder.encode(pixels, width: Self.width, height: Self.height, bytesPerRow: Self.width * 4,
                                            ptsUs: 1000, forceKeyframe: false)
        }
        #expect(try #require(frame).keyframe)
    }

    @Test func encodeBeforeConfigureThrowsNotConfigured() async throws {
        try await Self.withEncoder { encoder in
            let pixels = Gradient.bgra(width: Self.width, height: Self.height, shift: 0)
            do {
                _ = try await encoder.encode(pixels, width: Self.width, height: Self.height, bytesPerRow: Self.width * 4,
                                             ptsUs: 1000, forceKeyframe: true)
                Issue.record("encode before configure should have thrown")
            } catch {
                #expect("\(error)".contains("isn't configured"))
            }
        }
    }

    @Test func secondConcurrentEncodeThrowsBusy() async throws {
        let gate = DispatchSemaphore(value: 0)
        // Never leave the encoder's queue parked in the gate (a failed `#require` would skip the signal below).
        let opened = Mutex(false)
        let open = { if opened.withLock({ defer { $0 = true }; return !$0 }) { gate.signal() } }
        defer { open() }
        try await Self.withEncoder(VideoToolboxEncoder(encodeGate: { gate.wait() })) { encoder in
            _ = try await encoder.configure(codecPrefs: [.h264], width: Self.width, height: Self.height)
            let pixels = Gradient.bgra(width: Self.width, height: Self.height, shift: 0)
            let first = Task {
                try await encoder.encode(pixels, width: Self.width, height: Self.height, bytesPerRow: Self.width * 4,
                                         ptsUs: 1000, forceKeyframe: true)
            }
            guard await Self.waitUntil({ encoder.isEncoding }) else {
                open()
                Issue.record("the first encode never started")
                _ = await first.result
                return
            }
            do {
                _ = try await encoder.encode(pixels, width: Self.width, height: Self.height, bytesPerRow: Self.width * 4,
                                             ptsUs: 2000, forceKeyframe: false)
                Issue.record("second encode should have thrown")
            } catch {
                #expect("\(error)".contains("busy"))
            }
            open()
            // The first encode is unaffected by the rejected one.
            #expect(try await first.value != nil)
            #expect(!encoder.isEncoding)
        }
    }

    @Test func stopIsIdempotentAndEncodeAfterStopThrows() async throws {
        try await Self.withEncoder { encoder in
            _ = try await encoder.configure(codecPrefs: [.h264], width: Self.width, height: Self.height)
            await encoder.stop()
            await encoder.stop()
            let pixels = Gradient.bgra(width: Self.width, height: Self.height, shift: 0)
            do {
                _ = try await encoder.encode(pixels, width: Self.width, height: Self.height, bytesPerRow: Self.width * 4,
                                             ptsUs: 1000, forceKeyframe: true)
                Issue.record("encode after stop should have thrown")
            } catch {
                #expect("\(error)".contains("stopped"))
            }
            await #expect(throws: (any Error).self) {
                _ = try await encoder.configure(codecPrefs: [.h264], width: Self.width, height: Self.height)
            }
        }
    }

    @Test func stopDuringEncodeReleasesTheWaiterAtOnce() async throws {
        let gate = DispatchSemaphore(value: 0)
        let opened = Mutex(false)
        let open = { if opened.withLock({ defer { $0 = true }; return !$0 }) { gate.signal() } }
        defer { open() }
        try await Self.withEncoder(VideoToolboxEncoder(encodeGate: { gate.wait() })) { encoder in
            _ = try await encoder.configure(codecPrefs: [.h264], width: Self.width, height: Self.height)
            let pixels = Gradient.bgra(width: Self.width, height: Self.height, shift: 0)
            let encoding = Task {
                try await encoder.encode(pixels, width: Self.width, height: Self.height, bytesPerRow: Self.width * 4,
                                         ptsUs: 1000, forceKeyframe: true)
            }
            guard await Self.waitUntil({ encoder.isEncoding }) else {
                open()
                Issue.record("the encode never started")
                _ = await encoding.result
                return
            }
            // The queue is parked inside the encode: stop must still release the waiting caller.
            let stopping = Task { await encoder.stop() }
            let released = await Self.completes(within: .seconds(10)) { await encoding.result }
            open()
            #expect(released != nil)
            if case .success? = released { Issue.record("a stopped encode should throw") }
            await stopping.value
        }
    }

    /// Polls `condition` (a flag flip, not a duration) for up to 10 s, 1 ms apart (never a busy spin on a pool thread).
    static func waitUntil(_ condition: @Sendable () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if condition() { return true }
            do { try await Task.sleep(for: .milliseconds(1)) } catch { break }
        }
        return condition()
    }

    /// `operation`'s value, or nil when it hasn't finished within `limit` (the operation is left running).
    static func completes<T: Sendable>(within limit: Duration, _ operation: @escaping @Sendable () async -> T) async -> T? {
        let (stream, continuation) = AsyncStream<T?>.makeStream()
        Task {
            continuation.yield(await operation())
            continuation.finish()
        }
        let timer = Task {
            try? await Task.sleep(for: limit)
            continuation.yield(nil)
            continuation.finish()
        }
        defer { timer.cancel() }
        for await value in stream { return value }
        return nil
    }

    @Test func emptyPrefsThrow() async throws {
        try await Self.withEncoder { encoder in
            await #expect(throws: (any Error).self) {
                _ = try await encoder.configure(codecPrefs: [], width: Self.width, height: Self.height)
            }
        }
    }

    @Test func shortPixelBufferThrows() async throws {
        try await Self.withEncoder { encoder in
            _ = try await encoder.configure(codecPrefs: [.h264], width: Self.width, height: Self.height)
            await #expect(throws: (any Error).self) {
                _ = try await encoder.encode(Data(count: 16), width: Self.width, height: Self.height, bytesPerRow: Self.width * 4,
                                             ptsUs: 1000, forceKeyframe: true)
            }
        }
    }
}

/// Only one suite tagged `.videoToolboxExclusive` runs at a time (the suite's whole run holds the gate): VideoToolbox
/// suites never share the hardware coder with each other. Waiters queue FIFO.
struct VideoToolboxExclusive: SuiteTrait, TestScoping {
    private actor Gate {
        private var busy = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func acquire() async {
            guard busy else {
                busy = true
                return
            }
            await withCheckedContinuation { waiters.append($0) }
        }

        func release() {
            if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
        }
    }

    private static let gate = Gate()

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        await Self.gate.acquire()
        do {
            try await function()
            await Self.gate.release()
        } catch {
            await Self.gate.release()
            throw error
        }
    }
}

extension Trait where Self == VideoToolboxExclusive {
    /// See `VideoToolboxExclusive`.
    static var videoToolboxExclusive: Self { Self() }
}


enum VideoToolboxProbe {
    /// True when an H.264 compression session can be created here.
    static let canEncode: Bool = {
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(allocator: nil, width: 64, height: 64, codecType: kCMVideoCodecType_H264,
                                                encoderSpecification: nil, imageBufferAttributes: nil,
                                                compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
                                                compressionSessionOut: &session)
        guard status == noErr, let session else { return false }
        VTCompressionSessionInvalidate(session)
        return true
    }()
}

extension VideoToolboxProbe {
    /// True when a hardware-only HEVC compression session can be created here.
    static let hardwareHEVC: Bool = {
        var session: VTCompressionSession?
        let specification = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: kCFBooleanTrue] as CFDictionary
        let status = VTCompressionSessionCreate(allocator: nil, width: 320, height: 568, codecType: kCMVideoCodecType_HEVC,
                                                encoderSpecification: specification, imageBufferAttributes: nil,
                                                compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
                                                compressionSessionOut: &session)
        guard status == noErr, let session else { return false }
        VTCompressionSessionInvalidate(session)
        return true
    }()
}

enum Gradient {
    /// Points away from the gradient's 8-bit wrap lines (column/row/(column+row)/2 crossing a multiple of 256), so codec
    /// blur cannot straddle a discontinuity: far right column, bottom rows, interior.
    static let samplePoints: [(x: Int, y: Int)] = [(319, 20), (10, 567), (319, 567), (100, 200), (200, 400), (60, 330), (5, 5)]
    static let tolerance = 24

    static func expected(x: Int, y: Int, shift: Int) -> (b: Int, g: Int, r: Int) {
        (Int(UInt8(truncatingIfNeeded: x + shift * 4)), Int(UInt8(truncatingIfNeeded: y)),
         Int(UInt8(truncatingIfNeeded: (x + y) / 2)))
    }

    /// Records an issue for each sample whose decoded channel is further than `tolerance` from the gradient.
    static func expectMatches(_ decoded: RoundTrip.Decoded, shift: Int, sourceLocation: SourceLocation = #_sourceLocation) {
        for (x, y) in samplePoints {
            guard let actual = decoded.pixel(x: x, y: y) else {
                Issue.record("no pixel at \(x),\(y)", sourceLocation: sourceLocation)
                continue
            }
            let want = expected(x: x, y: y, shift: shift)
            let close = abs(actual.b - want.b) <= tolerance && abs(actual.g - want.g) <= tolerance
                && abs(actual.r - want.r) <= tolerance
            #expect(close, "pixel \(x),\(y): got \(actual), want \(want)", sourceLocation: sourceLocation)
        }
    }

    /// A BGRA gradient (`shift` moves it, so frames differ); rows padded to `bytesPerRow` with 0xEE.
    static func bgra(width: Int, height: Int, shift: Int, bytesPerRow: Int? = nil) -> Data {
        let stride = bytesPerRow ?? width * 4
        var data = Data(repeating: 0xEE, count: stride * height)
        data.withUnsafeMutableBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for row in 0..<height {
                for column in 0..<width {
                    let offset = row * stride + column * 4
                    bytes[offset] = UInt8(truncatingIfNeeded: column + shift * 4)
                    bytes[offset + 1] = UInt8(truncatingIfNeeded: row)
                    bytes[offset + 2] = UInt8(truncatingIfNeeded: (column + row) / 2)
                    bytes[offset + 3] = 0xFF
                }
            }
        }
        return data
    }
}

/// Decodes encoded frames with `VTDecompressionSession` from a format description rebuilt from the parameter sets.
enum RoundTrip {
    struct Decoded: Sendable {
        var width: Int
        var height: Int
        /// The sampled pixels differ (not black, not uniform).
        var isVaried: Bool
        /// Tightly packed BGRA rows.
        var pixels: Data

        func pixel(x: Int, y: Int) -> (b: Int, g: Int, r: Int)? {
            guard x >= 0, y >= 0, x < width, y < height else { return nil }
            let offset = (y * width + x) * 4
            guard offset + 2 < pixels.count else { return nil }
            return (Int(pixels[pixels.startIndex + offset]), Int(pixels[pixels.startIndex + offset + 1]),
                    Int(pixels[pixels.startIndex + offset + 2]))
        }
    }

    struct Failure: Error {
        var what: String
        var status: OSStatus
    }

    private final class Sink: @unchecked Sendable {
        let lock = NSLock()
        var decoded: [Decoded] = []
        var status: OSStatus = noErr

        func add(_ status: OSStatus, _ image: CVImageBuffer?) {
            let item = image.map(RoundTrip.inspect)
            lock.withLock {
                if status != noErr { self.status = status }
                if let item { decoded.append(item) }
            }
        }
    }

    /// One serial queue for every test decode: `decode` blocks (`VTDecompressionSessionWaitForAsynchronousFrames`), so
    /// it never runs on a cooperative-pool thread, and two test decodes never hold decoder sessions at once.
    private static let queue = DispatchQueue(label: "percolator.tests.roundtrip-decode")

    /// `decode` on `queue`; the caller waits at most `timeout` (the blocked queue is left to finish on its own).
    static func decodeOffPool(_ frames: [EncodedFrame], config: EncoderConfig,
                              timeout: Duration = .seconds(15)) async throws -> [Decoded] {
        let pending = Mutex<CheckedContinuation<[Decoded], any Error>?>(nil)
        return try await withCheckedThrowingContinuation { continuation in
            pending.withLock { $0 = continuation }
            queue.async {
                let result = Result { try decode(frames, config: config) }
                pending.withLock { $0.take() }?.resume(with: result)
            }
            // Whichever comes first resumes; the other finds nothing to resume (the deadline then holds nothing).
            let (seconds, attoseconds) = timeout.components
            let nanoseconds = Int(seconds) * 1_000_000_000 + Int(attoseconds / 1_000_000_000)
            DispatchQueue.global().asyncAfter(deadline: .now() + .nanoseconds(nanoseconds)) {
                pending.withLock { $0.take() }?.resume(throwing: Failure(what: "decode timed out", status: -1))
            }
        }
    }

    /// Blocking: call through `decodeOffPool` from async code.
    static func decode(_ frames: [EncodedFrame], config: EncoderConfig) throws -> [Decoded] {
        let format = try formatDescription(config)
        let attributes = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary
        var session: VTDecompressionSession?
        var status = VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
                                                  imageBufferAttributes: attributes, outputCallback: nil,
                                                  decompressionSessionOut: &session)
        guard status == noErr, let session else { throw Failure(what: "decoder", status: status) }
        defer { VTDecompressionSessionInvalidate(session) }
        let sink = Sink()
        for frame in frames {
            let sample = try sampleBuffer(frame.payload, format: format)
            status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
                sink.add(status, image)
            }
            guard status == noErr else { throw Failure(what: "decode", status: status) }
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        return try sink.lock.withLock {
            guard sink.status == noErr else { throw Failure(what: "decoded", status: sink.status) }
            return sink.decoded
        }
    }

    private static func formatDescription(_ config: EncoderConfig) throws -> CMFormatDescription {
        var format: CMFormatDescription?
        var status: OSStatus = noErr
        let sets = config.parameterSets.map { [UInt8]($0) }
        let buffers = sets.map { set in
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: set.count)
            buffer.initialize(from: set, count: set.count)
            return buffer
        }
        defer { buffers.forEach { $0.deallocate() } }
        let pointers = buffers.map { UnsafePointer($0) }
        let sizes = sets.map(\.count)
        switch config.codec {
        case .h264:
            status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
                allocator: nil, parameterSetCount: sets.count, parameterSetPointers: pointers, parameterSetSizes: sizes,
                nalUnitHeaderLength: 4, formatDescriptionOut: &format)
        case .hevc:
            status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                allocator: nil, parameterSetCount: sets.count, parameterSetPointers: pointers, parameterSetSizes: sizes,
                nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &format)
        }
        guard status == noErr, let format else { throw Failure(what: "format", status: status) }
        return format
    }

    private static func sampleBuffer(_ payload: Data, format: CMFormatDescription) throws -> CMSampleBuffer {
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: payload.count,
                                                        blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                                        dataLength: payload.count, flags: 0, blockBufferOut: &block)
        guard status == noErr, let block else { throw Failure(what: "block", status: status) }
        status = payload.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0,
                                          dataLength: payload.count)
        }
        guard status == noErr else { throw Failure(what: "copy", status: status) }
        var sample: CMSampleBuffer?
        var size = payload.count
        status = CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
                                           sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1,
                                           sampleSizeArray: &size, sampleBufferOut: &sample)
        guard status == noErr, let sample else { throw Failure(what: "sample", status: status) }
        return sample
    }

    fileprivate static func inspect(_ image: CVImageBuffer) -> Decoded {
        let width = CVPixelBufferGetWidth(image)
        let height = CVPixelBufferGetHeight(image)
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        var samples: Set<UInt32> = []
        var bright = false
        if let base = CVPixelBufferGetBaseAddress(image), CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA {
            let stride = CVPixelBufferGetBytesPerRow(image)
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            for (fx, fy) in [(0.1, 0.1), (0.5, 0.5), (0.9, 0.2), (0.3, 0.8), (0.8, 0.9)] {
                let offset = Int(Double(height - 1) * fy) * stride + Int(Double(width - 1) * fx) * 4
                let pixel = UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16
                samples.insert(pixel & 0xF0F0F0)
                if bytes[offset] > 16 || bytes[offset + 1] > 16 || bytes[offset + 2] > 16 { bright = true }
            }
        }
        var packed = Data()
        if let base = CVPixelBufferGetBaseAddress(image), CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA {
            let stride = CVPixelBufferGetBytesPerRow(image)
            for row in 0..<height { packed.append(Data(bytes: base + row * stride, count: width * 4)) }
        }
        return Decoded(width: width, height: height, isVaried: bright && samples.count > 1, pixels: packed)
    }
}
