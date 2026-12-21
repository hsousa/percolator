import CoreGraphics
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// What the sink was asked, in order. While gated, `prepareStill` parks; while held, `decode` does.
private actor StillSink: SimulatorFrameSink {
    enum Call: Equatable { case configure, decode(UInt32), prepare(Data), show(Data), hide }
    private(set) var calls: [Call] = []
    private var gate: [CheckedContinuation<Void, Never>]?
    private var held: [CheckedContinuation<Void, Never>]?
    private let usable: Bool
    /// Decodes to fail from now on.
    private var failures = 0
    private var pictures: [ObjectIdentifier: Data] = [:]

    init(gated: Bool = false, usable: Bool = true) {
        gate = gated ? [] : nil
        self.usable = usable
    }

    func configure(_: SimulatorLaneConfig) async { calls.append(.configure) }
    func decode(_ frame: SimulatorEncodedFrame) async -> Bool {
        calls.append(.decode(frame.seq))
        if held != nil { await withCheckedContinuation { held?.append($0) } }
        guard failures > 0 else { return true }
        failures -= 1
        return false
    }

    func prepareStill(_ still: BrowserStill) async -> CGImage? {
        calls.append(.prepare(still.png))
        if gate != nil { await withCheckedContinuation { gate?.append($0) } }
        guard usable, let image = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage() else { return nil }
        pictures[ObjectIdentifier(image)] = still.png
        return image
    }

    func fail(_ count: Int) { failures = count }

    func showStill(_ image: CGImage) async { calls.append(.show(pictures[ObjectIdentifier(image)] ?? Data())) }
    func hideStill() async { calls.append(.hide) }

    func holdDecodes() { held = [] }
    func releaseDecodes() {
        held?.forEach { $0.resume() }
        held = nil
    }

    func open() {
        gate?.forEach { $0.resume() }
        gate = nil
    }

    var shown: Bool {
        guard let last = calls.last(where: { if case .show = $0 { true } else { $0 == .hide } }) else { return false }
        return last != .hide
    }
    var shows: Int { calls.count { if case .show = $0 { true } else { false } } }
    func has(_ call: Call) -> Bool { calls.contains(call) }
}

/// Lossless stills on the browser lane (#1521).
@Suite(.timeLimit(.minutes(1))) struct BrowserMediaLaneStillTests {
    private let config = SimulatorLaneMessage.config(codec: .h264, pixelWidth: 640, pixelHeight: 480, displayScale: 1, orientationDegrees: 0,
                                                     epoch: 1, parameterSets: [Data([1])])

    private func frame(_ seq: UInt32, _ content: UInt32?, key: Bool = false) -> SimulatorLaneMessage {
        .frame(seq: seq, keyframe: key, ptsUs: 0, payload: Data([1]), content: content)
    }

    private func piece(_ content: UInt32, _ index: UInt16 = 0, of count: UInt16 = 1, epoch: UInt32 = 1) -> SimulatorLaneMessage {
        .still(LaneStillChunk(epoch: epoch, content: content, index: index, count: count, width: 4, height: 4, bytes: Data([UInt8(index)])))
    }

    private func lane(_ sink: StillSink, _ sent: SentMessages = SentMessages()) async -> BrowserMediaLane {
        let lane = BrowserMediaLane(streamID: 0x4000_0001, epoch: 1, sink: sink, clock: ManualClock(), receiptClock: { 0 },
                                    send: { await sent.add($0) })
        await lane.start()
        lane.enqueue(config)
        return lane
    }

    @Test func aStillCoversItsOwnPageUntilAnotherOneDecodes() async {
        let sink = StillSink(), sent = SentMessages()
        let lane = await lane(sink, sent)
        lane.enqueue(frame(0, 5, key: true))
        for index: UInt16 in 0 ..< 3 { lane.enqueue(piece(5, index, of: 3)) }
        #expect(await pollUntil { await sink.shown })
        #expect(await sink.has(.prepare(Data([0, 1, 2]))))
        let acks = await sent.all.compactMap { if case .stillAck = $0 { $0 } else { nil } }
        #expect(acks == (0 ..< 3).map { .stillAck(epoch: 1, content: 5, index: $0) })
        lane.enqueue(frame(1, 5))
        #expect(await pollUntil { await sink.has(.decode(1)) })
        #expect(await sink.shown, "the same page")
        lane.enqueue(frame(2, 6))
        #expect(await pollUntil { await !sink.shown })
        // Hidden after the newer picture is in, not before.
        #expect(await sink.calls.suffix(2) == [.decode(2), .hide])
        lane.end(.detached)
    }

    /// The page changes while its still is being decoded: never shown over the newer video.
    @Test func aLateStillNeverCoversNewerVideo() async {
        let sink = StillSink(gated: true)
        let lane = await lane(sink)
        lane.enqueue(frame(0, 5, key: true))
        lane.enqueue(piece(5))
        #expect(await pollUntil { await sink.has(.prepare(Data([0]))) })
        lane.enqueue(frame(1, 6))
        #expect(await pollUntil { await sink.has(.decode(1)) })
        await sink.open()
        lane.enqueue(piece(6))  // a marker behind it
        #expect(await pollUntil { await sink.shown })
        #expect(await sink.shows == 1)
        lane.end(.detached)
    }

    /// A still may overtake its page's frame (one the daemon dropped for a slow viewer): it waits for it.
    @Test func aStillAheadOfItsFrameWaits() async {
        let sink = StillSink()
        let lane = await lane(sink)
        lane.enqueue(frame(0, 5, key: true))
        lane.enqueue(piece(6))
        #expect(await pollUntil { await sink.has(.prepare(Data([0]))) })
        lane.enqueue(frame(1, 5))
        #expect(await pollUntil { await sink.has(.decode(1)) })
        #expect(await !sink.shown)
        lane.enqueue(frame(2, 6))
        #expect(await pollUntil { await sink.shown })
        lane.end(.detached)
    }

    @Test func aNewConfigEndsItEvenWithTheSameContentId() async {
        let sink = StillSink()
        let lane = await lane(sink)
        lane.enqueue(frame(0, 5, key: true))
        lane.enqueue(piece(5))
        #expect(await pollUntil { await sink.shown })
        lane.enqueue(config)
        lane.enqueue(frame(1, 5, key: true))
        #expect(await pollUntil { await !sink.shown })
        lane.end(.detached)
    }

    /// A decoder that fails and is made again shows the same page: its still, sent once, stays.
    @Test func aRebuiltDecoderKeepsThePagesStill() async {
        let sink = StillSink()
        let lane = await lane(sink)
        lane.enqueue(frame(0, 5, key: true))
        lane.enqueue(piece(5))
        #expect(await pollUntil { await sink.shown })
        await sink.fail(BrowserMediaLane.failureLimit)
        for seq in 1 ... UInt32(BrowserMediaLane.failureLimit) {
            lane.enqueue(frame(seq, 5, key: true))
            #expect(await pollUntil { await sink.has(.decode(seq)) })
        }
        #expect(await pollUntil { await sink.calls.count { $0 == .configure } == 2 })
        lane.enqueue(frame(4, 5, key: true))
        #expect(await pollUntil { await sink.has(.decode(4)) })
        lane.enqueue(frame(5, 5))
        #expect(await pollUntil { await sink.has(.decode(5)) })
        #expect(await sink.shown)
        lane.enqueue(frame(6, 6))
        #expect(await pollUntil { await !sink.shown })
        lane.end(.detached)
    }

    /// The decoder falls behind with the still queued after its page's frame: dropped with the frames, it is offered again
    /// (the host sends it once) and shows with the keyframe.
    @Test func aStillDroppedWithItsFramesShowsAfterTheKeyframe() async {
        let sink = StillSink(), sent = SentMessages()
        let lane = await lane(sink, sent)
        lane.enqueue(frame(0, 5, key: true))
        lane.enqueue(piece(6))
        #expect(await pollUntil { await lane.hasReadyStill })
        await sink.holdDecodes()
        lane.enqueue(frame(1, 6))
        #expect(await pollUntil { await !lane.hasReadyStill }, "queued behind the parked frame")
        let last = UInt32(BrowserMediaLane.maxQueuedDecodes) + 2
        for seq in 2 ... last { lane.enqueue(frame(seq, 6)) }
        #expect(await pollUntil { await sent.all.contains(.keyframeRequest) })
        #expect(await sink.shows == 0)
        await sink.releaseDecodes()
        lane.enqueue(frame(last + 1, 6, key: true))
        #expect(await pollUntil { await sink.shown })
        #expect(await sink.shows == 1)
        lane.end(.detached)
    }

    /// A new lane on the same sink (a reconnect) covers its own page, and takes the old lane's still away with its first frame.
    @Test func aNewLaneStartsOver() async {
        let sink = StillSink()
        let old = await lane(sink)
        old.enqueue(frame(0, 9, key: true))
        old.enqueue(piece(9))
        #expect(await pollUntil { await sink.shown })
        old.end(.detached)
        let new = await lane(sink)
        new.enqueue(frame(0, 1, key: true))
        #expect(await pollUntil { await !sink.shown })
        new.enqueue(piece(1))
        #expect(await pollUntil { await sink.shown })
        new.end(.detached)
    }

    @Test func unusableAndForeignPiecesShowNothing() async {
        let sink = StillSink(usable: false), sent = SentMessages()
        let lane = await lane(sink, sent)
        lane.enqueue(frame(0, 5, key: true))
        lane.enqueue(piece(5, epoch: 2))
        lane.enqueue(piece(5, 1, of: 2))
        lane.enqueue(piece(5))
        #expect(await pollUntil { await sink.has(.prepare(Data([0]))) })
        lane.enqueue(frame(1, 5))
        #expect(await pollUntil { await sink.has(.decode(1)) })
        #expect(await sink.shows == 0)
        #expect(await sent.all.count { if case .stillAck = $0 { true } else { false } } == 2, "another epoch's is not acked")
        lane.end(.detached)
    }

    /// A session's sink stands between the lane and the app's: stills pass it, and a sink without them is asked nothing more.
    @MainActor @Test func aSessionHandsStillsToTheAppsSink() async throws {
        for sink in [StillSink(), RecordingFrameSink()] as [any SimulatorFrameSink] {
            let source = FakeBrowserMediaSource(), topics = FakeTopics(), key = BrowserMediaSessionTests.key
            let session = BrowserMediaSession(key: key, topic: SessionTopic(topics, session: key.session), source: { source }, sink: sink,
                                              maxPixels: 640 * 480, clock: ManualClock())
            session.start()
            #expect(await pollUntil { await !source.opened.isEmpty })
            let opened = try #require(source.opened.first)
            await opened.sent.waitFor(count: 1)
            for message in [config, frame(0, 5, key: true), piece(5), frame(1, 5)] { opened.lane.enqueue(message) }
            if let still = sink as? StillSink {
                #expect(await pollUntil { await still.shown })
                opened.lane.enqueue(frame(2, 6))
                #expect(await pollUntil { await !still.shown })
            } else {
                #expect(await sink.prepareStill(BrowserStill(width: 1, height: 1, png: Data())) == nil)
                await sink.hideStill()
                #expect(await pollUntil { await (sink as? RecordingFrameSink)?.decodes.count == 2 })
            }
            await session.stop()
        }
    }

    @Test func assemblyTakesOnlyOneWholePictureInOrder() {
        func chunk(_ index: UInt16, count: UInt16 = 3, content: UInt32 = 1, width: UInt16 = 4, bytes: Int = 1) -> LaneStillChunk {
            LaneStillChunk(epoch: 1, content: content, index: index, count: count, width: width, height: 4,
                           bytes: Data(repeating: UInt8(index), count: bytes))
        }
        var good = BrowserStillAssembly()
        #expect(good.add(chunk(0)) == nil && good.add(chunk(1)) == nil)
        #expect(good.add(chunk(2))?.png == Data([0, 1, 2]))
        #expect(good.add(chunk(2)) == nil)
        // Started again half way.
        #expect(good.add(chunk(0)) == nil && good.add(chunk(1)) == nil && good.add(chunk(0)) == nil && good.add(chunk(1)) == nil)
        #expect(good.add(chunk(2))?.png == Data([0, 1, 2]))
        for bad in [chunk(2), chunk(0, count: 3, content: 1).with(index: 1, count: 4), chunk(1, content: 2), chunk(1, width: 5)] {
            var broken = BrowserStillAssembly()
            _ = broken.add(chunk(0))
            #expect(broken.add(bad) == nil)
            #expect(broken.add(chunk(1)) == nil && broken.add(chunk(2)) == nil, "nothing left of it")
        }
        var large = BrowserStillAssembly()
        let half = SimulatorWire.maxStillBytes / 2
        #expect(large.add(chunk(0, count: 2, bytes: half)) == nil)
        #expect(large.add(chunk(1, count: 2, bytes: half))?.png.count == SimulatorWire.maxStillBytes)
        #expect(large.add(chunk(0, count: 2, bytes: half)) == nil)
        #expect(large.add(chunk(1, count: 2, bytes: half + 1)) == nil)
    }
}

private extension LaneStillChunk {
    func with(index: UInt16, count: UInt16) -> LaneStillChunk {
        var copy = self
        copy.index = index
        copy.count = count
        return copy
    }
}
