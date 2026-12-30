import AVFoundation
import CoreMedia
import Foundation
import PercolatorClient
import PercolatorProtocol

/// The app's `SimulatorFrameSink` (#289): compressed lane frames go straight to an `AVSampleBufferDisplayLayer`
/// (hardware decode + display). `configure` builds the `CMVideoFormatDescription` from the config's parameter sets
/// (H.264 SPS/PPS or HEVC VPS/SPS/PPS, 4-byte NAL lengths: the daemon encoder's output) and flushes the renderer
/// (last image kept); unusable sets leave it unconfigured. `decode` checks the AVCC/HVCC framing (each 4-byte length
/// in bounds, non-empty, forbidden bit clear, ending exactly at the payload's end), wraps it in a `CMSampleBuffer`
/// (pts from `ptsUs`, `DisplayImmediately`, `NotSync` on non-keyframes) and enqueues it through the macOS/iOS 27 receiver
/// API (layer's `sampleBufferRenderer` added to an `AVSampleBufferRenderSynchronizer`, `enqueueImmediately`; the
/// renderer's `enqueue`/`status`/`flush` are deprecated in 27; shared by both apps, #294). False (the lane asks for a keyframe) before configure,
/// for a payload that fails the framing check or can't be wrapped, and for any result but `.enqueued`
/// (`enqueuedWithDecodeFailures`, cancelled): the receiver is flushed so the next keyframe starts clean. Decoding is
/// asynchronous: a well-framed frame that doesn't decode is reported by a later `decode`'s result (a keyframe enqueues
/// `.enqueued` at once), so the failure of the last frame before a static screen shows only with the next frame (the
/// daemon's heartbeat/new frames deliver it). Each failure result is a strike (+ flush, false); a delta that enqueues
/// cleanly clears them. A keyframe, accepted normally while < `maxStrikes` strikes stand, is refused (false, not
/// enqueued) at `maxStrikes`: without it the lane's consecutive-failure counter would be reset by every keyframe's
/// synchronous `.enqueued` and its restart (epoch + 1, which `configure` answers by clearing the strikes) would never
/// fire for a decoder that keeps failing.
/// iOS 26 (no receiver API) feeds each layer through `LegacyRendererFeed` (the renderer's own enqueue/status/flush).
/// `init` is main-actor (`AVSampleBufferDisplayLayer` is UI-actor); configure/decode run anywhere, one at a time (the
/// lane serialises them).
public final class LaneDecoder: SimulatorFrameSink, @unchecked Sendable {
    public var displayLayer: AVSampleBufferDisplayLayer { stillHost }
    let stillHost: StillHostLayer
    /// The layers' renderers attached to one synchronizer; each layer is fed through its `LaneFeed`.
    private let synchronizer = AVSampleBufferRenderSynchronizer()
    private let receiver: any LaneFeed
    private let lock = NSLock()
    // Guarded by `lock`.
    private var format: CMVideoFormatDescription?
    private var codec: SimulatorCodec = .h264
    private var timebaseStarted = false
    private var enqueued = 0
    private var lastResult: Outcome?
    /// Decode failures reported since the last delta that enqueued cleanly (see `decode`).
    private var strikes = 0
    private var enqueueHook: (@Sendable (_ keyframe: Bool) -> Outcome)?
    private var mirror = MirrorState()

    /// A second layer showing the same frames (#292: a foldable's bent panel draws the picture twice). Fed only while
    /// `setMirroring(true)`, from the next keyframe on (a delta alone can't decode); its failures never touch the main
    /// layer's strikes (it just waits for the next keyframe).
    public let mirrorLayer: AVSampleBufferDisplayLayer
    private let mirrorReceiver: any LaneFeed

    private struct MirrorState {
        var on = false
        /// A keyframe went in since it was turned on (or configured / failed).
        var started = false
        /// Turned off (or failed) since the last decode: drop its image on the decode queue.
        var flushPending = false
        var enqueued = 0
    }

    /// NAL length prefix the daemon encoder emits (and `configure` declares).
    static let nalLengthSize = 4
    /// Failure strikes after which keyframes are refused until `configure`.
    static let maxStrikes = 2

    /// What the last `decode` got from the receiver (test seam).
    enum Outcome: Equatable {
        case enqueued, decodeFailures, cancelled
    }

    @MainActor public init() {
        stillHost = StillHostLayer()
        stillHost.addStill()
        stillHost.videoGravity = .resizeAspect
        mirrorLayer = AVSampleBufferDisplayLayer()
        mirrorLayer.videoGravity = .resizeAspect
        receiver = Self.feed(stillHost.sampleBufferRenderer, synchronizer)
        mirrorReceiver = Self.feed(mirrorLayer.sampleBufferRenderer, synchronizer)
    }

    private static func feed(_ renderer: AVSampleBufferVideoRenderer,
                             _ synchronizer: AVSampleBufferRenderSynchronizer) -> any LaneFeed {
        #if os(iOS)
        guard #available(iOS 27, *) else {
            synchronizer.addRenderer(renderer)
            return LegacyRendererFeed(renderer: renderer)
        }
        #endif
        return ReceiverFeed(receiver: synchronizer.sampleBufferReceiver(adding: renderer))
    }

    /// Feeds `mirrorLayer` (from the next keyframe) or stops (its image is dropped with the next decode). Any thread.
    public func setMirroring(_ on: Bool) {
        lock.withLock {
            guard mirror.on != on else { return }
            mirror.on = on
            mirror.started = false
            if !on { mirror.flushPending = true }
        }
    }

    /// After the main layer took `frame` cleanly: the mirror's own copy (a sample buffer is sent to one receiver only),
    /// when on and started (a keyframe starts it).
    private func feedMirror(_ frame: SimulatorEncodedFrame) {
        let (feeds, flush, hooked) = lock.withLock { () -> (Bool, Bool, Bool) in
            let flush = mirror.flushPending
            mirror.flushPending = false
            if mirror.on, frame.keyframe { mirror.started = true }
            return (mirror.on && mirror.started, flush, enqueueHook != nil)
        }
        if flush { mirrorReceiver.flush() }
        guard feeds else { return }
        let outcome: Outcome
        if hooked {
            outcome = .enqueued
        } else if let sample = makeSampleBuffer(frame) {
            outcome = mirrorReceiver.enqueue(sample)
        } else {
            outcome = .cancelled
        }
        lock.withLock {
            if outcome != .cancelled { mirror.enqueued += 1 }
            if outcome != .enqueued { mirror.started = false }
        }
        if outcome != .enqueued { mirrorReceiver.flush() }
    }

    public func configure(_ config: SimulatorLaneConfig) async {
        let made = Self.formatDescription(codec: config.codec, parameterSets: config.parameterSets)
        lock.withLock {
            format = made
            codec = config.codec
            timebaseStarted = false
            strikes = 0
            mirror.started = false
        }
        // The lane awaits each call before the next: the receiver is never used concurrently.
        await receiver.flushKeepingImage()
        await mirrorReceiver.flushKeepingImage()
    }

    public func decode(_ frame: SimulatorEncodedFrame) async -> Bool {
        guard let sample = makeSampleBuffer(frame) else { return false }
        if frame.keyframe, lock.withLock({ strikes >= Self.maxStrikes }) { return false }
        let startTimebase = lock.withLock {
            defer { timebaseStarted = true }
            return !timebaseStarted
        }
        // `DisplayImmediately` shows each frame on arrival; the running timebase only keeps the renderer from holding
        // frames whose pts lie ahead of a stopped clock.
        if startTimebase { synchronizer.setRate(1, time: CMSampleBufferGetPresentationTimeStamp(sample)) }
        let outcome: Outcome
        if let hook = lock.withLock({ enqueueHook }) {
            outcome = hook(frame.keyframe)
        } else {
            outcome = receiver.enqueue(sample)
        }
        lock.withLock {
            lastResult = outcome
            if outcome != .cancelled { enqueued += 1 }
            switch outcome {
            case .enqueued: if !frame.keyframe { strikes = 0 }
            case .decodeFailures: strikes += 1
            case .cancelled: break
            }
        }
        guard outcome == .enqueued else {
            // A broken stream: start clean, the lane asks for a keyframe. The mirror never got this frame: its chain is
            // broken as well, so it waits for that keyframe too.
            lock.withLock {
                mirror.started = false
                if mirror.on { mirror.flushPending = true }
            }
            receiver.flush()
            return false
        }
        feedMirror(frame)
        return true
    }

    // MARK: Stills (#1521)

    public func prepareStill(_ still: BrowserStill) async -> CGImage? { StillImage.decode(still) }

    public func showStill(_ image: CGImage) async { setStill(image) }

    public func hideStill() async { setStill(nil) }

    /// In call order, never waiting for the main thread: a busy one must not hold up the frames.
    private func setStill(_ image: CGImage?) {
        DispatchQueue.main.async { [stillHost] in
            MainActor.assumeIsolated { stillHost.show(image) }
        }
    }

    // MARK: Test seams

    /// Replaces the receiver's answer (scripted outcomes).
    func setEnqueueHook(_ hook: (@Sendable (_ keyframe: Bool) -> Outcome)?) { lock.withLock { enqueueHook = hook } }

    var strikeCount: Int { lock.withLock { strikes } }

    var formatDescription: CMVideoFormatDescription? { lock.withLock { format } }

    var enqueuedCount: Int { lock.withLock { enqueued } }

    var mirrorEnqueuedCount: Int { lock.withLock { mirror.enqueued } }

    var lastOutcome: Outcome? { lock.withLock { lastResult } }

    /// The sample `decode` would enqueue; nil before configure or when the payload is refused.
    func makeSampleBuffer(_ frame: SimulatorEncodedFrame) -> CMSampleBuffer? {
        let (format, codec) = lock.withLock { (self.format, self.codec) }
        guard let format, Self.isWellFramed(frame.payload, codec: codec) else { return nil }
        let length = frame.payload.count
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: length,
                                                 blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: length, flags: kCMBlockBufferAssureMemoryNowFlag,
                                                 blockBufferOut: &block) == kCMBlockBufferNoErr, let block else { return nil }
        let copied = frame.payload.withUnsafeBytes { raw -> OSStatus in
            guard let source = raw.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
            return CMBlockBufferReplaceDataBytes(with: source, blockBuffer: block, offsetIntoDestination: 0, dataLength: length)
        }
        guard copied == kCMBlockBufferNoErr else { return nil }
        let pts = CMTime(value: CMTimeValue(clamping: frame.ptsUs), timescale: 1_000_000)
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var size = length
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
                                        sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                        sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr,
              let sample,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
              CFArrayGetCount(attachments) > 0 else { return nil }
        let entry = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
        Self.set(entry, kCMSampleAttachmentKey_DisplayImmediately, true)
        Self.set(entry, kCMSampleAttachmentKey_NotSync, !frame.keyframe)
        return sample
    }

    // MARK: Helpers

    private static func set(_ dictionary: CFMutableDictionary, _ key: CFString, _ value: Bool) {
        CFDictionarySetValue(dictionary, Unmanaged.passUnretained(key).toOpaque(),
                             Unmanaged.passUnretained(value ? kCFBooleanTrue : kCFBooleanFalse).toOpaque())
    }

    /// Length-prefixed NAL units covering the payload exactly; each non-empty, header forbidden bit clear (HEVC's
    /// header is 2 bytes).
    static func isWellFramed(_ payload: Data, codec: SimulatorCodec) -> Bool {
        let minimumNAL = codec == .h264 ? 1 : 2
        return payload.withUnsafeBytes { raw -> Bool in
            var offset = 0
            let count = raw.count
            guard count > nalLengthSize else { return false }
            while offset < count {
                guard count - offset > nalLengthSize else { return false }
                var length = 0
                for index in 0..<nalLengthSize { length = length << 8 | Int(raw[offset + index]) }
                offset += nalLengthSize
                guard length >= minimumNAL, length <= count - offset, raw[offset] & 0x80 == 0 else { return false }
                offset += length
            }
            return true
        }
    }

    private static func formatDescription(codec: SimulatorCodec, parameterSets: [Data]) -> CMVideoFormatDescription? {
        guard !parameterSets.isEmpty, parameterSets.allSatisfy({ !$0.isEmpty }) else { return nil }
        let buffers = parameterSets.map { set -> UnsafeMutableBufferPointer<UInt8> in
            let buffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: set.count)
            _ = buffer.initialize(from: set)
            return buffer
        }
        defer { buffers.forEach { $0.deallocate() } }
        let pointers = buffers.map { UnsafePointer($0.baseAddress!) }
        let sizes = buffers.map(\.count)
        var made: CMFormatDescription?
        let status: OSStatus = switch codec {
        case .h264:
            CMVideoFormatDescriptionCreateFromH264ParameterSets(
                allocator: kCFAllocatorDefault, parameterSetCount: pointers.count, parameterSetPointers: pointers,
                parameterSetSizes: sizes, nalUnitHeaderLength: Int32(nalLengthSize), formatDescriptionOut: &made)
        case .hevc, .hevc444:
            CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                allocator: kCFAllocatorDefault, parameterSetCount: pointers.count, parameterSetPointers: pointers,
                parameterSetSizes: sizes, nalUnitHeaderLength: Int32(nalLengthSize), extensions: nil,
                formatDescriptionOut: &made)
        }
        return status == noErr ? made : nil
    }
}

/// One layer's enqueue path (used by one `LaneDecoder` call at a time).
private protocol LaneFeed {
    func enqueue(_ sample: sending CMSampleBuffer) -> LaneDecoder.Outcome
    func flush()
    func flushKeepingImage() async
}

/// macOS/iOS 27: the synchronizer's receiver (the renderer's own enqueue/status/flush are deprecated in 27).
@available(macOS 27, iOS 27, *)
private struct ReceiverFeed: LaneFeed {
    let receiver: AVSampleBufferVideoRenderer.Receiver

    func enqueue(_ sample: sending CMSampleBuffer) -> LaneDecoder.Outcome {
        switch receiver.enqueueImmediately(CMReadySampleBuffer<CMSampleBuffer.DynamicContent>(unsafeBuffer: sample)) {
        case .enqueued: .enqueued
        case .enqueuedWithDecodeFailures: .decodeFailures
        case .cancelledDueToFlush, .cancelledDueToFlushRequiredToResume, .cancelledDueToError: .cancelled
        @unknown default: .cancelled
        }
    }

    func flush() { receiver.flush() }

    func flushKeepingImage() async { await receiver.flush(removingDisplayedImage: false) }
}

#if os(iOS)
/// iOS 26: the renderer's own API. Decoding failures surface as `.failed` status (asynchronously, like the receiver's
/// `enqueuedWithDecodeFailures`, on a later enqueue).
private struct LegacyRendererFeed: LaneFeed {
    let renderer: AVSampleBufferVideoRenderer

    func enqueue(_ sample: sending CMSampleBuffer) -> LaneDecoder.Outcome {
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding { return .decodeFailures }
        renderer.enqueue(sample)
        return renderer.status == .failed ? .decodeFailures : .enqueued
    }

    func flush() { renderer.flush() }

    func flushKeepingImage() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            renderer.flush(removingDisplayedImage: false) { done.resume() }
        }
    }
}
#endif
