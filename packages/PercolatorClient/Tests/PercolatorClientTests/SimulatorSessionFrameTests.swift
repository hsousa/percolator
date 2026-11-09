import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct SimulatorSessionFrameTests {
    static let session = SimulatorSessionTests.session
    static let udid = SimulatorSessionTests.udid
    static let method = "simulator.frameImage"

    static func frame(_ id: String) -> SimulatorFrame {
        SimulatorFrame(id: id, screen: .main, imageWidth: 100, imageHeight: 200,
                       screenRect: SimulatorFrameRect(x: 5, y: 5, width: 90, height: 190), screenCornerRadius: 10)
    }

    static func state(frames: [SimulatorFrame]?) -> SimulatorState {
        SimulatorState(sessionID: session,
                       devices: [SimulatorDevice(udid: udid, name: "iPhone", runtime: "iOS 27.0", state: .booted, isAvailable: true)],
                       attached: [SimulatorDeviceState(udid: udid, status: .running, frames: frames)])
    }

    struct Harness {
        let source: FakeSimulatorSource
        let feed: AsyncStream<SimulatorState>.Continuation
        let model: SimulatorSession
    }

    private func make(udid: String? = SimulatorSessionFrameTests.udid, frames: [SimulatorFrame]? = [SimulatorSessionFrameTests.frame("a")]) async -> Harness {
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        let model = SimulatorSession(key: SimulatorKey(session: Self.session, udid: udid), source: { source },
                                     backoff: .standard, sleep: { _ in try await Task.sleep(for: .milliseconds(5)) })
        model.start()
        feed.yield(Self.state(frames: frames))
        if udid != nil { while model.deviceState?.frames != frames, !Task.isCancelled { await Task.yield() } } else {
            while model.phase != .live, !Task.isCancelled { await Task.yield() }
        }
        return Harness(source: source, feed: feed, model: model)
    }

    private func frameRequests(_ source: FakeSimulatorSource) -> Int { source.methods.filter { $0 == Self.method }.count }

    @Test func aSecondCallIsServedFromTheCache() async {
        let h = await make()
        h.source.answer(Self.method, with: .simulatorFrameImage(SimulatorFrameImage(png: Data([1, 2, 3]))))
        let first = await h.model.frameImage(for: Self.frame("a"))
        let second = await h.model.frameImage(for: Self.frame("a"))
        #expect(first == Data([1, 2, 3]))
        #expect(second == Data([1, 2, 3]))
        #expect(frameRequests(h.source) == 1)
        guard case .simulatorFrameImage(let params)? = h.source.requests.first(where: { $0.method == Self.method }) else {
            Issue.record("no frameImage request"); return
        }
        #expect(params == SimulatorFrameImageParams(sessionID: Self.session, udid: Self.udid, frameID: "a"))
        h.feed.finish()
        await h.model.stop()
    }

    @Test func concurrentCallsShareOneRequest() async {
        let h = await make()
        h.source.answer(Self.method, with: .simulatorFrameImage(SimulatorFrameImage(png: Data([9]))))
        h.source.gate(Self.method)
        async let one = h.model.frameImage(for: Self.frame("a"))
        async let two = h.model.frameImage(for: Self.frame("a"))
        while frameRequests(h.source) == 0 { await Task.yield() }
        for _ in 0..<50 { await Task.yield() }
        h.source.open(Self.method)
        let results = await [one, two]
        #expect(results == [Data([9]), Data([9])])
        #expect(frameRequests(h.source) == 1)
        h.feed.finish()
        await h.model.stop()
    }

    @Test func aChangedFrameIdRefetchesAndEvictsTheOldEntry() async {
        let h = await make()
        h.source.answerNext(Self.method, with: .simulatorFrameImage(SimulatorFrameImage(png: Data([1]))))
        h.source.answerNext(Self.method, with: .simulatorFrameImage(SimulatorFrameImage(png: Data([2]))))
        h.source.answerNext(Self.method, with: .simulatorFrameImage(SimulatorFrameImage(png: Data([3]))))
        #expect(await h.model.frameImage(for: Self.frame("a")) == Data([1]))
        h.feed.yield(Self.state(frames: [Self.frame("b")]))
        while h.model.deviceState?.frames?.first?.id != "b" { await Task.yield() }
        #expect(await h.model.frameImage(for: Self.frame("b")) == Data([2]))
        // "a" was evicted: back to it refetches.
        h.feed.yield(Self.state(frames: [Self.frame("a")]))
        while h.model.deviceState?.frames?.first?.id != "a" { await Task.yield() }
        #expect(await h.model.frameImage(for: Self.frame("a")) == Data([3]))
        #expect(frameRequests(h.source) == 3)
        h.feed.finish()
        await h.model.stop()
    }

    @Test func aRequestErrorIsNilAndNotCached() async {
        let h = await make()
        h.source.answerNext(Self.method, with: .failure(ProtocolError(code: .notFound, message: "gone")))
        h.source.answerNext(Self.method, with: .simulatorFrameImage(SimulatorFrameImage(png: Data([7]))))
        #expect(await h.model.frameImage(for: Self.frame("a")) == nil)
        #expect(await h.model.frameImage(for: Self.frame("a")) == Data([7]))
        #expect(await h.model.frameImage(for: Self.frame("a")) == Data([7]))
        #expect(frameRequests(h.source) == 2)
        h.feed.finish()
        await h.model.stop()
    }

    @Test func anUnexpectedAnswerIsNilAndNotCached() async {
        let h = await make()
        h.source.answerNext(Self.method, with: .accepted)
        #expect(await h.model.frameImage(for: Self.frame("a")) == nil)
        h.source.answerNext(Self.method, with: .simulatorFrameImage(SimulatorFrameImage(png: Data([4]))))
        #expect(await h.model.frameImage(for: Self.frame("a")) == Data([4]))
        h.feed.finish()
        await h.model.stop()
    }

    @Test func cancellingOneWaiterDoesNotPoisonTheSharedRequest() async {
        let h = await make()
        h.source.answer(Self.method, with: .simulatorFrameImage(SimulatorFrameImage(png: Data([5]))))
        h.source.gate(Self.method)
        let model = h.model
        let frame = Self.frame("a")
        let cancelled = Task { await model.frameImage(for: frame) }
        let survivor = Task { await model.frameImage(for: frame) }
        while frameRequests(h.source) == 0 { await Task.yield() }
        for _ in 0..<50 { await Task.yield() }
        cancelled.cancel()
        h.source.open(Self.method)
        #expect(await survivor.value == Data([5]))
        _ = await cancelled.value
        #expect(await h.model.frameImage(for: frame) == Data([5]))   // cached by the shared request
        #expect(frameRequests(h.source) == 1)
        h.feed.finish()
        await h.model.stop()
    }

    private func show(_ h: Harness, _ id: String) async {
        h.feed.yield(Self.state(frames: [Self.frame(id)]))
        while h.model.deviceState?.frames?.first?.id != id { await Task.yield() }
    }

    @Test func aBackAndForthSequenceKeepsTheNewestFetchRegistered() async {
        let h = await make()
        h.source.ignoreCancellation(Self.method)
        h.source.holdNext(Self.method)
        h.source.holdNext(Self.method)
        h.source.answerNext(Self.method, with: .failure(ProtocolError(code: .notFound, message: "gone")))
        h.source.answerNext(Self.method, with: .simulatorFrameImage(SimulatorFrameImage(png: Data([2]))))
        let model = h.model
        let frame = Self.frame("a")
        let first = Task { await model.frameImage(for: frame) }          // F1, evicted below
        while frameRequests(h.source) < 1, !Task.isCancelled { await Task.yield() }
        await show(h, "b")
        await show(h, "a")
        let second = Task { await model.frameImage(for: frame) }         // F2
        // RED: F2 never starts (the evicted F1 is still registered), so the wait is bounded by the suite limit.
        for _ in 0..<500 where frameRequests(h.source) < 2 { await Task.yield() }
        #expect(frameRequests(h.source) == 2)
        h.source.releaseOldestHeld()                                      // F1 ends while F2 is in flight
        _ = await first.value
        let third = Task { await model.frameImage(for: frame) }
        for _ in 0..<50 { await Task.yield() }
        h.source.releaseHeld()
        #expect(await second.value == Data([2]))
        #expect(await third.value == Data([2]))
        #expect(frameRequests(h.source) == 2)
        h.feed.finish()
        await h.model.stop()
    }

    @Test func aFrameDroppedMidFlightLeavesNoOrphanEntry() async {
        let h = await make()
        h.source.ignoreCancellation(Self.method)
        h.source.holdNext(Self.method)
        h.source.answerNext(Self.method, with: .simulatorFrameImage(SimulatorFrameImage(png: Data([1]))))
        h.source.answerNext(Self.method, with: .simulatorFrameImage(SimulatorFrameImage(png: Data([2]))))
        let model = h.model
        let frame = Self.frame("a")
        let inFlight = Task { await model.frameImage(for: frame) }
        while frameRequests(h.source) < 1, !Task.isCancelled { await Task.yield() }
        h.feed.yield(Self.state(frames: nil))
        while h.model.deviceState?.frames != nil { await Task.yield() }
        h.source.releaseHeld()
        _ = await inFlight.value
        await show(h, "a")
        #expect(await h.model.frameImage(for: frame) == Data([2]))   // refetched, not served from an orphan
        #expect(frameRequests(h.source) == 2)
        h.feed.finish()
        await h.model.stop()
    }

    @Test func aTabWithoutADeviceReturnsNilAndSendsNothing() async {
        let h = await make(udid: nil)
        #expect(await h.model.frameImage(for: Self.frame("a")) == nil)
        #expect(h.source.methods.isEmpty)
        h.feed.finish()
        await h.model.stop()
    }

    @Test func invalidPNGBytesAreReturnedAsIsForTheUIToDecode() async {
        let h = await make()
        h.source.answerNext(Self.method, with: .simulatorFrameImage(SimulatorFrameImage(png: Data())))
        #expect(await h.model.frameImage(for: Self.frame("a")) == Data())
        let junk = Data([0xde, 0xad, 0xbe, 0xef])
        h.feed.yield(Self.state(frames: [Self.frame("b")]))
        while h.model.deviceState?.frames?.first?.id != "b" { await Task.yield() }
        h.source.answerNext(Self.method, with: .simulatorFrameImage(SimulatorFrameImage(png: junk)))
        #expect(await h.model.frameImage(for: Self.frame("b")) == junk)
        h.feed.finish()
        await h.model.stop()
    }
}
