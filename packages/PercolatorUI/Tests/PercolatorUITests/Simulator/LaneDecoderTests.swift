#if os(macOS)
import AVFoundation
import CoreMedia
import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorUI

@MainActor @Suite(.timeLimit(.minutes(1)), .enabled(if: TestStream.canEncode(.h264), "no H.264 encoder on this machine"))
struct LaneDecoderTests {
    private func stream(_ codec: SimulatorCodec = .h264, width: Int = 64, height: Int = 64, count: Int = 3) throws -> TestStream {
        try #require(TestStream.make(codec, width: width, height: height, count: count))
    }

    private func notSync(_ sample: CMSampleBuffer) -> Bool {
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[String: Any]]
        return attachments?.first?[kCMSampleAttachmentKey_NotSync as String] as? Bool ?? false
    }

    private func displaysImmediately(_ sample: CMSampleBuffer) -> Bool {
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[String: Any]]
        return attachments?.first?[kCMSampleAttachmentKey_DisplayImmediately as String] as? Bool ?? false
    }

    @Test func aKeyframeThenDeltasDecode() async throws {
        let stream = try stream()
        let decoder = LaneDecoder()
        await decoder.configure(stream.config)
        #expect(stream.frames[0].keyframe)
        #expect(await decoder.decode(stream.frames[0]))
        #expect(decoder.enqueuedCount == 1, "a buffer was enqueued")
        #expect(decoder.lastOutcome == .enqueued)
        for delta in stream.frames.dropFirst() {
            #expect(!delta.keyframe)
            #expect(await decoder.decode(delta))
        }
        #expect(decoder.enqueuedCount == stream.frames.count)
        #expect(decoder.lastOutcome == .enqueued)
    }

    @Test(.enabled(if: TestStream.canEncode(.hevc), "no HEVC encoder on this machine"), arguments: [SimulatorCodec.hevc, .hevc444])
    func hevcDecodes(codec: SimulatorCodec) async throws {
        let stream = try stream(codec)
        let decoder = LaneDecoder()
        await decoder.configure(stream.config)
        #expect(CMFormatDescriptionGetMediaSubType(try #require(decoder.formatDescription)) == kCMVideoCodecType_HEVC)
        for frame in stream.frames { #expect(await decoder.decode(frame)) }
        #expect(decoder.enqueuedCount == stream.frames.count)
    }

    @Test func decodeBeforeConfigureIsRefused() async throws {
        let stream = try stream()
        let decoder = LaneDecoder()
        #expect(await decoder.decode(stream.frames[0]) == false)
        #expect(decoder.makeSampleBuffer(stream.frames[0]) == nil)
    }

    @Test func garbageAndShortPayloadsAreRefused() async throws {
        let stream = try stream()
        let decoder = LaneDecoder()
        await decoder.configure(stream.config)
        let garbage = SimulatorEncodedFrame(seq: 9, keyframe: true, ptsUs: 0, payload: Data(repeating: 0xFF, count: 64))
        #expect(await decoder.decode(garbage) == false)
        let short = SimulatorEncodedFrame(seq: 10, keyframe: true, ptsUs: 0, payload: Data([0, 0, 1]))
        #expect(await decoder.decode(short) == false)
        let empty = SimulatorEncodedFrame(seq: 11, keyframe: true, ptsUs: 0, payload: Data())
        #expect(await decoder.decode(empty) == false)
        // A length prefix pointing past the end, and a zero-length NAL.
        let overrun = SimulatorEncodedFrame(seq: 12, keyframe: true, ptsUs: 0, payload: Data([0, 0, 0, 9, 0x65, 1]))
        #expect(await decoder.decode(overrun) == false)
        let zero = SimulatorEncodedFrame(seq: 13, keyframe: true, ptsUs: 0, payload: Data([0, 0, 0, 0]))
        #expect(await decoder.decode(zero) == false)
        #expect(decoder.enqueuedCount == 0, "refused before reaching the renderer")
        // The stream still decodes after the refusals.
        #expect(await decoder.decode(stream.frames[0]))
    }

    @Test func unusableParameterSetsLeaveTheDecoderUnconfigured() async throws {
        let stream = try stream()
        let decoder = LaneDecoder()
        var config = stream.config
        config.parameterSets = [Data([1, 2, 3])]
        await decoder.configure(config)
        #expect(decoder.formatDescription == nil)
        #expect(await decoder.decode(stream.frames[0]) == false)
        config.parameterSets = []
        await decoder.configure(config)
        #expect(decoder.formatDescription == nil)
    }

    @Test func configuringTwiceReplacesTheFormatDescription() async throws {
        let first = try stream(width: 64, height: 64)
        let second = try stream(width: 32, height: 48)
        let decoder = LaneDecoder()
        await decoder.configure(first.config)
        let before = try #require(decoder.formatDescription)
        #expect(CMVideoFormatDescriptionGetDimensions(before).width == 64)
        #expect(await decoder.decode(first.frames[0]))
        await decoder.configure(second.config)
        let after = try #require(decoder.formatDescription)
        #expect(CMVideoFormatDescriptionGetDimensions(after).width == 32)
        #expect(CMVideoFormatDescriptionGetDimensions(after).height == 48)
        #expect(await decoder.decode(second.frames[0]))
        // A failed reconfigure drops the old description: old frames don't decode against a stale format.
        var broken = second.config
        broken.parameterSets = []
        await decoder.configure(broken)
        #expect(decoder.formatDescription == nil)
    }

    @Test func sampleAttachmentsFollowTheKeyframeFlag() async throws {
        let stream = try stream()
        let decoder = LaneDecoder()
        await decoder.configure(stream.config)
        let key = try #require(decoder.makeSampleBuffer(stream.frames[0]))
        #expect(!notSync(key))
        #expect(displaysImmediately(key))
        let delta = try #require(decoder.makeSampleBuffer(stream.frames[1]))
        #expect(notSync(delta))
        #expect(displaysImmediately(delta))
        #expect(CMSampleBufferGetPresentationTimeStamp(delta) == CMTime(value: CMTimeValue(stream.frames[1].ptsUs), timescale: 1_000_000))
        #expect(CMSampleBufferGetTotalSampleSize(delta) == stream.frames[1].payload.count)
    }

    // MARK: Decode failures of well-framed input (async AV path)

    /// Same framing, NAL header bytes kept, the rest of every NAL inverted: parses, doesn't decode.
    private func corrupted(_ frame: SimulatorEncodedFrame, codec: SimulatorCodec = .h264) -> SimulatorEncodedFrame {
        var payload = frame.payload
        let header = codec == .hevc ? 2 : 1
        var offset = 0
        while offset + 4 <= payload.count {
            let length = payload[offset ..< offset + 4].reduce(0) { $0 << 8 | Int($1) }
            let start = offset + 4 + header
            let end = min(payload.count, offset + 4 + length)
            if start < end { for index in start ..< end { payload[index] = ~payload[index] } }
            offset += 4 + length
        }
        return SimulatorEncodedFrame(seq: frame.seq, keyframe: frame.keyframe, ptsUs: frame.ptsUs, payload: payload)
    }

    /// Feeds a corrupted keyframe and deltas; cancels the test when this machine's decoder doesn't report it.
    private func failingFrames(_ stream: TestStream) async throws -> [SimulatorEncodedFrame] {
        stream.frames.map { corrupted($0) }
    }

    @Test func aLaterFrameReportsTheFailedKeyframe() async throws {
        let stream = try stream(count: 8)
        let decoder = LaneDecoder()
        await decoder.configure(stream.config)
        let bad = try await failingFrames(stream)
        // The keyframe itself is accepted (async decode); the failure surfaces on a later enqueue.
        #expect(await decoder.decode(bad[0]))
        var failed = false
        for delta in bad.dropFirst() where !failed {
            if await decoder.decode(delta) == false { failed = true }
        }
        guard failed else { try Test.cancel("this decoder doesn't report corrupt frames") }
        #expect(decoder.lastOutcome == .decodeFailures)
    }

    @Test func aPersistentlyFailingStreamYieldsThreeConsecutiveFalses() async throws {
        let stream = try stream(count: 8)
        let decoder = LaneDecoder()
        await decoder.configure(stream.config)
        let bad = try await failingFrames(stream)
        // What the lane feeds the sink: a keyframe, deltas until one fails, then a fresh keyframe (deltas awaiting one
        // are dropped by the lane), over and over.
        var results: [Bool] = []
        var keyframes: [Int] = []
        for _ in 0 ..< 4 {
            keyframes.append(results.count)
            results.append(await decoder.decode(bad[0]))
            for delta in bad.dropFirst() where results.last != false { results.append(await decoder.decode(delta)) }
            if results.last != false { break }
        }
        guard results.contains(false) else { try Test.cancel("this decoder doesn't report corrupt frames") }
        // A software decoder (the CI runner's, #1234) recovers on every keyframe after a corrupt delta: no failure
        // persists there, so nothing for the lane's count to catch.
        if keyframes.dropFirst().allSatisfy({ results[$0] }) {
            try Test.cancel("this decoder recovers on a keyframe: results \(results)")
        }
        var run = 0
        var longest = 0
        for result in results { run = result ? 0 : run + 1; longest = max(longest, run) }
        #expect(longest >= 3, "results: \(results)")
    }

    @Test func aCleanStreamAfterAFailureRecovers() async throws {
        let stream = try stream(count: 8)
        let decoder = LaneDecoder()
        await decoder.configure(stream.config)
        let bad = try await failingFrames(stream)
        _ = await decoder.decode(bad[0])
        var failed = false
        for delta in bad.dropFirst() where !failed { failed = await decoder.decode(delta) == false }
        guard failed else { try Test.cancel("this decoder doesn't report corrupt frames") }
        // Decoding is asynchronous: stale failures of the corrupt frames may surface on any clean frame, as late as a
        // busy runner delivers them (the CI runner's software decoder, #1234, #1275); no position is promised.
        try await expectRecovery(decoder, stream)
    }

    /// What the lane feeds after a failure: the clean stream from its keyframe; any false asks for a keyframe again
    /// (the deltas awaiting it are dropped), and at the strike limit the lane restarts, which reconfigures. Stale
    /// failures are finite, so a full clean pass comes within a bounded number of keyframe requests, ending decoded
    /// with the strikes cleared.
    private func expectRecovery(_ decoder: LaneDecoder, _ stream: TestStream,
                                sourceLocation: SourceLocation = #_sourceLocation) async throws {
        var attempts: [[Bool]] = []
        while attempts.count < 16, attempts.last?.allSatisfy({ $0 }) != true {
            if decoder.strikeCount >= LaneDecoder.maxStrikes { await decoder.configure(stream.config) }
            var results: [Bool] = []
            for frame in stream.frames where results.last != false { results.append(await decoder.decode(frame)) }
            attempts.append(results)
        }
        let last = try #require(attempts.last, sourceLocation: sourceLocation)
        #expect(last.count == stream.frames.count && last.allSatisfy { $0 }, "attempts: \(attempts)",
                sourceLocation: sourceLocation)
        #expect(decoder.lastOutcome == .enqueued, sourceLocation: sourceLocation)
        #expect(decoder.strikeCount == 0, sourceLocation: sourceLocation)
    }

    /// Receiver calls so far (scripted stale failures by position).
    private final class Calls: Sendable {
        let count = Mutex(0)
    }

    @Test func staleFailuresOnLateCleanDeltasStillRecover() async throws {
        // #1275: stale failures landing past the second clean delta (calls 5, 11), then one on the retried keyframe
        // (call 12: the second strike, so the lane restarts) before a clean pass (calls 13-20).
        let stream = try stream(count: 8)
        let decoder = LaneDecoder()
        let calls = Calls()
        decoder.setEnqueueHook { _ in
            calls.count.withLock { count in
                count += 1
                return [5, 11, 12].contains(count) ? .decodeFailures : .enqueued
            }
        }
        await decoder.configure(stream.config)
        try await expectRecovery(decoder, stream)
        #expect(calls.count.withLock { $0 } == 12 + stream.frames.count, "one clean pass after the last stale failure")
    }

    // MARK: Scripted receiver results (deterministic)

    /// Keyframes enqueue cleanly (as the async path does); deltas fail while `failing`.
    private final class Script: Sendable {
        let failing = Mutex(true)
    }

    private func scripted(_ decoder: LaneDecoder, _ script: Script) {
        decoder.setEnqueueHook { keyframe in
            !keyframe && script.failing.withLock { $0 } ? .decodeFailures : .enqueued
        }
    }

    @Test func keyframesAreRefusedAfterTwoUnconfirmedFailureCyclesUntilConfigure() async throws {
        let stream = try stream()
        let decoder = LaneDecoder()
        let script = Script()
        scripted(decoder, script)
        await decoder.configure(stream.config)
        #expect(await decoder.decode(stream.frames[0]))
        #expect(await decoder.decode(stream.frames[1]) == false)
        #expect(decoder.strikeCount == 1)
        #expect(await decoder.decode(stream.frames[0]), "first retry still accepted")
        #expect(await decoder.decode(stream.frames[1]) == false)
        #expect(decoder.strikeCount == 2)
        let before = decoder.enqueuedCount
        #expect(await decoder.decode(stream.frames[0]) == false, "refused, not enqueued")
        #expect(decoder.enqueuedCount == before)
        await decoder.configure(stream.config)
        #expect(decoder.strikeCount == 0)
        #expect(await decoder.decode(stream.frames[0]))
    }

    @Test func aCleanDeltaClearsTheStrikes() async throws {
        let stream = try stream()
        let decoder = LaneDecoder()
        let script = Script()
        scripted(decoder, script)
        await decoder.configure(stream.config)
        #expect(await decoder.decode(stream.frames[0]))
        #expect(await decoder.decode(stream.frames[1]) == false)
        script.failing.withLock { $0 = false }
        #expect(await decoder.decode(stream.frames[0]))
        #expect(decoder.strikeCount == 1, "a keyframe alone confirms nothing")
        #expect(await decoder.decode(stream.frames[1]))
        #expect(decoder.strikeCount == 0)
        script.failing.withLock { $0 = true }
        #expect(await decoder.decode(stream.frames[1]) == false)
        #expect(decoder.strikeCount == 1, "counting from scratch")
    }

    @Test func theLaneRestartsWhenKeyframesKeepEnqueuingCleanlyButDeltasFail() async throws {
        let stream = try stream()
        let decoder = LaneDecoder()
        scripted(decoder, Script())
        let sent = Mutex<[SimulatorLaneMessage]>([])
        let lane = SimulatorLane(streamID: 1, sink: decoder, maxLongSide: 0, codecPrefs: [.h264], clock: { 0 },
                                 send: { message in sent.withLock { $0.append(message) } })
        await lane.start()
        let config = stream.config
        await lane.receive(.config(codec: config.codec, pixelWidth: config.pixelWidth, pixelHeight: config.pixelHeight,
                                   displayScale: config.displayScale, orientationDegrees: config.orientationDegrees,
                                   epoch: 1, parameterSets: config.parameterSets))
        var seq: UInt32 = 0
        // The daemon answers a keyframe request with a keyframe, then deltas.
        for _ in 0 ..< 12 {
            for frame in stream.frames {
                await lane.receive(.frame(seq: seq, keyframe: frame.keyframe, ptsUs: frame.ptsUs, payload: frame.payload))
                seq += 1
            }
        }
        let starts = sent.withLock { $0.compactMap { message -> UInt32? in
            if case let .start(_, epoch, _, _, _) = message { epoch } else { nil }
        } }
        #expect(starts.prefix(2) == [1, 2], "restarted with epoch + 1: \(starts)")
    }

    @Test func theLaneRestartsWithANewEpochForAPersistentlyFailingStream() async throws {
        let stream = try stream(count: 8)
        let decoder = LaneDecoder()
        let sent = Mutex<[SimulatorLaneMessage]>([])
        let lane = SimulatorLane(streamID: 1, sink: decoder, maxLongSide: 0, codecPrefs: [.h264], clock: { 0 },
                                 send: { message in sent.withLock { $0.append(message) } })
        await lane.start()
        let config = stream.config
        await lane.receive(.config(codec: config.codec, pixelWidth: config.pixelWidth, pixelHeight: config.pixelHeight,
                                   displayScale: config.displayScale, orientationDegrees: config.orientationDegrees,
                                   epoch: 1, parameterSets: config.parameterSets))
        let bad = try await failingFrames(stream)
        func starts() -> [UInt32] {
            sent.withLock { $0.compactMap { if case let .start(_, epoch, _, _, _) = $0 { epoch } else { nil } } }
        }
        var seq: UInt32 = 0
        for _ in 0 ..< 40 where starts().count < 2 {
            for frame in bad {
                await lane.receive(.frame(seq: seq, keyframe: frame.keyframe, ptsUs: frame.ptsUs, payload: frame.payload))
                seq += 1
            }
        }
        let keyframeRequests = sent.withLock { $0.filter { $0 == .keyframeRequest }.count }
        guard keyframeRequests > 0 else { try Test.cancel("this decoder doesn't report corrupt frames") }
        #expect(starts() == [1, 2], "restarted once with epoch + 1")
    }

    // MARK: Mirror (#292)

    /// The mirror layer (a foldable's bent panel) gets every frame once mirroring is on, starting at a keyframe (a delta
    /// alone can't decode); off stops it. The main layer is unaffected either way.
    @Test func theMirrorFollowsFromTheNextKeyframeWhileOn() async throws {
        let stream = try stream(count: 4)
        let decoder = LaneDecoder()
        await decoder.configure(stream.config)
        #expect(await decoder.decode(stream.frames[0]))
        #expect(decoder.mirrorEnqueuedCount == 0, "off by default")
        decoder.setMirroring(true)
        #expect(await decoder.decode(stream.frames[1]))
        #expect(decoder.mirrorEnqueuedCount == 0, "a delta before any keyframe is skipped")
        await decoder.configure(stream.config)
        for frame in stream.frames { #expect(await decoder.decode(frame)) }
        #expect(decoder.mirrorEnqueuedCount == stream.frames.count, "from the keyframe on, every frame")
        decoder.setMirroring(false)
        #expect(await decoder.decode(stream.frames[0]))
        #expect(decoder.mirrorEnqueuedCount == stream.frames.count, "off: no more")
        #expect(decoder.enqueuedCount == stream.frames.count + 3)
    }

    /// A frame the main layer failed (or that was cancelled) never reached the mirror: its decode chain is broken too,
    /// so it waits for the next keyframe instead of taking deltas without their reference.
    @Test func aFailedFrameStopsTheMirrorUntilTheNextKeyframe() async throws {
        let stream = try stream()
        let decoder = LaneDecoder()
        let script = Script()
        scripted(decoder, script)
        decoder.setMirroring(true)
        await decoder.configure(stream.config)
        #expect(await decoder.decode(stream.frames[0]))
        #expect(decoder.mirrorEnqueuedCount == 1)
        #expect(await decoder.decode(stream.frames[1]) == false)
        script.failing.withLock { $0 = false }
        #expect(await decoder.decode(stream.frames[1]), "the main layer takes the delta")
        #expect(decoder.mirrorEnqueuedCount == 1, "the mirror skips it: its chain broke with the failed frame")
        #expect(await decoder.decode(stream.frames[0]))
        #expect(decoder.mirrorEnqueuedCount == 2, "a keyframe restarts it")
    }

    @Test func turningTheMirrorBackOnWaitsForAKeyframeAgain() async throws {
        let stream = try stream(count: 3)
        let decoder = LaneDecoder()
        decoder.setMirroring(true)
        await decoder.configure(stream.config)
        for frame in stream.frames { #expect(await decoder.decode(frame)) }
        decoder.setMirroring(false)
        decoder.setMirroring(true)
        #expect(await decoder.decode(stream.frames[2]))
        #expect(decoder.mirrorEnqueuedCount == stream.frames.count, "the delta after re-enabling is skipped")
    }
}
#endif
