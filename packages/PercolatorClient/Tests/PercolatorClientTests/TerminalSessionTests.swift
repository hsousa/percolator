import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor
@Suite(.timeLimit(.minutes(1))) struct TerminalSessionTests {
    private func make(_ source: FakeTerminalSource) -> TerminalSession {
        TerminalSession(terminal: FakeTerminalSource.terminal, source: { source }, sleep: { _ in try await Task.sleep(for: .milliseconds(5)) })
    }

    private func settle(_ condition: @MainActor () -> Bool) async {
        for _ in 0 ..< 500 where !condition() { do { try await Task.sleep(for: .milliseconds(10)) } catch { break } }
    }

    @Test func resetsThenFeedsTheReplayAndLiveOutputInOrder() async {
        let source = FakeTerminalSource()
        let (events, continuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.stream(events))
        let session = make(source)
        let sink = RecordingSink()
        session.bind(sink)
        session.start()
        continuation.yield(.output(Data("hello".utf8)))
        continuation.yield(.output(Data(" world".utf8)))
        await settle { sink.log.count == 3 }
        #expect(sink.log == ["<reset>", "hello", " world"])
        #expect(session.phase == .live)
        continuation.finish()
        await session.stop()
        #expect(source.detaches == 1)
    }

    /// The daemon's replay is history: the renderer gets it as replay (it must not answer the queries in it), even when a
    /// data frame straddles the end of the replay.
    @Test func marksTheReplayedBytesAsReplayAndTheRestAsLive() async {
        let source = FakeTerminalSource()
        let (events, continuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.replay(6, events))
        let session = make(source)
        let sink = RecordingSink()
        session.bind(sink)
        session.start()
        continuation.yield(.output(Data("old".utf8)))
        continuation.yield(.output(Data("\u{1B}[cnew".utf8)))
        continuation.yield(.output(Data("live".utf8)))
        await settle { sink.kinds.count == 4 }
        #expect(sink.kinds == ["replay:old", "replay:\u{1B}[c", "live:new", "live:live"])
        continuation.finish()
        await session.stop()
    }

    @Test func pendingOutputKeepsItsReplayMarkWhenARendererBindsLater() async {
        let source = FakeTerminalSource()
        let (events, continuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.replay(3, events))
        let session = make(source)
        session.start()
        continuation.yield(.output(Data("oldnew".utf8)))
        // The session has taken the output into its wait buffer before the renderer binds.
        await settle { session.phase == .live && session.pendingBytes == 6 }
        let sink = RecordingSink()
        session.bind(sink)
        #expect(sink.kinds == ["replay:old", "live:new"])
        continuation.finish()
        await session.stop()
    }

    @Test func outputThatArrivesBeforeARendererBindsIsDeliveredWhenItDoes() async {
        let source = FakeTerminalSource()
        let (events, continuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.stream(events))
        let session = make(source)
        session.start()
        continuation.yield(.output(Data("early".utf8)))
        await settle { session.phase == .live && session.pendingBytes == 5 }
        let sink = RecordingSink()
        session.bind(sink)
        #expect(sink.log == ["<reset>", "early"])
        continuation.finish()
        await session.stop()
    }

    @Test func anOverflowNoticeResubscribesAndRepaintsFromAFreshReplay() async {
        let source = FakeTerminalSource()
        let (first, firstContinuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        let (second, secondContinuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.stream(first))
        source.enqueue(.stream(second))
        let session = make(source)
        let sink = RecordingSink()
        session.bind(sink)
        session.start()
        firstContinuation.yield(.output(Data("one".utf8)))
        firstContinuation.yield(.ended(.overflow))
        secondContinuation.yield(.output(Data("replay".utf8)))
        await settle { sink.log.last == "replay" }
        #expect(sink.log == ["<reset>", "one", "<reset>", "replay"])
        #expect(source.attaches == 2)
        firstContinuation.finish()
        secondContinuation.finish()
        await session.stop()
    }

    @Test func anExitedOrClosedTerminalEndsTheSessionWithoutRetrying() async {
        let source = FakeTerminalSource()
        let (events, continuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.stream(events))
        let session = make(source)
        session.start()
        continuation.yield(.ended(.exited))
        await settle { session.phase == .ended(.exited) }
        #expect(session.phase == .ended(.exited))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(source.attaches == 1)
        continuation.finish()
        await session.stop()
    }

    @Test func aLostConnectionBacksOffAndAttachesAgain() async {
        let source = FakeTerminalSource()
        source.enqueue(.networkFailure)
        let (events, continuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.stream(events))
        let session = make(source)
        session.start()
        await settle { session.phase == .live }
        #expect(session.phase == .live)
        #expect(source.attaches == 2)
        continuation.finish()
        await session.stop()
    }

    @Test func anUnknownTerminalMakesTheSessionUnavailable() async {
        let source = FakeTerminalSource()
        source.enqueue(.failure(ProtocolError(code: .notFound, message: "No such terminal")))
        let session = make(source)
        session.start()
        await settle { session.phase != .connecting }
        #expect(session.phase == .unavailable("No such terminal"))
        #expect(source.attaches == 1)
        await session.stop()
    }

    @Test func inputGoesToTheDaemonInOrderAndResizesAreDeduplicated() async {
        let source = FakeTerminalSource()
        let (events, continuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.stream(events))
        let session = make(source)
        session.start()
        await settle { session.phase == .live }
        for text in ["a", "b", "c"] { session.send(Data(text.utf8)) }
        session.resize(cols: 100, rows: 30)
        session.resize(cols: 100, rows: 30)
        session.resize(cols: 120, rows: 30)
        session.resize(cols: 0, rows: 30)
        await settle { source.sent.count == 3 && source.resizes.count == 2 }
        #expect(source.sent == ["a", "b", "c"])
        #expect(source.resizes == ["100x30", "120x30"])
        continuation.finish()
        await session.stop()
    }

    @Test func aSecondRendererBindingWhileLiveRepaintsEveryRendererFromAFreshReplay() async {
        let source = FakeTerminalSource()
        let (first, firstContinuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        let (second, secondContinuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.stream(first))
        source.enqueue(.stream(second))
        let session = make(source)
        let one = RecordingSink()
        session.bind(one)
        session.start()
        await settle { session.phase == .live }
        let two = RecordingSink()
        session.bind(two)
        secondContinuation.yield(.output(Data("all".utf8)))
        await settle { two.log.last == "all" }
        #expect(one.log.suffix(2) == ["<reset>", "all"])
        #expect(two.log == ["<reset>", "all"])
        firstContinuation.finish()
        secondContinuation.finish()
        await session.stop()
    }

    @Test func theRegistrySharesOneSessionPerTerminal() async {
        let source = FakeTerminalSource()
        let registry = TerminalSessionRegistry { id in TerminalSession(terminal: id, source: { source }, sleep: { _ in }) }
        let first = registry.acquire(FakeTerminalSource.terminal)
        let second = registry.acquire(FakeTerminalSource.terminal)
        #expect(first === second)
        registry.release(FakeTerminalSource.terminal)
        registry.release(FakeTerminalSource.terminal)
        #expect(registry.useCount(of: FakeTerminalSource.terminal) == 0)
    }

    @Test func aRendererThatComesBackAfterTheOutputMovedOnRepaintsFromAFreshReplay() async {
        let source = FakeTerminalSource()
        let (first, firstContinuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        let (second, secondContinuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.stream(first))
        source.enqueue(.stream(second))
        let session = make(source)
        let one = RecordingSink()
        session.bind(one)
        session.start()
        firstContinuation.yield(.output(Data("seen".utf8)))
        await settle { one.log.last == "seen" }
        session.unbind(one)
        firstContinuation.yield(.output(Data("unseen".utf8)))
        // Nothing awaits between the yield and the bind (the suite is @MainActor), so "unseen" is not processed before the
        // bind; what this guards is that a bind after a renderer took the replay reattaches.
        let two = RecordingSink()
        session.bind(two)
        secondContinuation.yield(.output(Data("seenunseen".utf8)))
        await settle { two.log.last == "seenunseen" }
        #expect(two.log == ["<reset>", "seenunseen"])
        #expect(one.log == ["<reset>", "seen"])
        #expect(source.attaches == 2)
        firstContinuation.finish()
        secondContinuation.finish()
        await session.stop()
    }

    @Test func outputPastTheWaitLimitIsDroppedAndTheFirstRendererGetsAFreshReplay() async {
        let source = FakeTerminalSource()
        let (first, firstContinuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        let (second, secondContinuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.stream(first))
        source.enqueue(.stream(second))
        let session = TerminalSession(
            terminal: FakeTerminalSource.terminal, source: { source }, sleep: { _ in try await Task.sleep(for: .milliseconds(5)) }, pendingLimit: 8
        )
        session.start()
        firstContinuation.yield(.output(Data("12345".utf8)))
        firstContinuation.yield(.output(Data("67890".utf8)))
        firstContinuation.yield(.output(Data("x".utf8)))
        // The overflow clears the wait buffer as incomplete: the renderer binding then needs a fresh replay.
        await settle { session.phase == .live && !session.pendingIsComplete }
        let sink = RecordingSink()
        session.bind(sink)
        secondContinuation.yield(.output(Data("1234567890x".utf8)))
        await settle { sink.log.last == "1234567890x" }
        #expect(sink.log == ["<reset>", "1234567890x"])
        #expect(source.attaches == 2)
        firstContinuation.finish()
        secondContinuation.finish()
        await session.stop()
    }

    @Test func aRendererBindingToAnEndedTerminalItAlreadyShowedGetsTheScrollbackAgain() async {
        let source = FakeTerminalSource()
        let (first, firstContinuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        let (second, secondContinuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.stream(first))
        source.enqueue(.stream(second))
        let session = make(source)
        let one = RecordingSink()
        session.bind(one)
        session.start()
        firstContinuation.yield(.output(Data("bye".utf8)))
        firstContinuation.yield(.ended(.exited))
        await settle { session.phase == .ended(.exited) }
        session.unbind(one)
        let two = RecordingSink()
        // The daemon replays an ended terminal's scrollback, then ends the stream at once.
        secondContinuation.yield(.output(Data("bye".utf8)))
        secondContinuation.yield(.ended(.exited))
        session.bind(two)
        await settle { two.log.count == 2 && session.phase == .ended(.exited) }
        #expect(two.log == ["<reset>", "bye"])
        #expect(session.phase == .ended(.exited))
        #expect(source.attaches == 2)
        firstContinuation.finish()
        secondContinuation.finish()
        await session.stop()
    }

    @Test func reattachAfterARestartMakesTheSessionLiveAgain() async {
        let source = FakeTerminalSource()
        let (first, firstContinuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        let (second, secondContinuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.stream(first))
        source.enqueue(.stream(second))
        let session = make(source)
        let sink = RecordingSink()
        session.bind(sink)
        session.start()
        firstContinuation.yield(.ended(.exited))
        await settle { session.phase == .ended(.exited) }
        session.reattach()
        secondContinuation.yield(.output(Data("again".utf8)))
        await settle { sink.log.last == "again" }
        #expect(session.phase == .live)
        #expect(sink.log == ["<reset>", "<reset>", "again"])
        firstContinuation.finish()
        secondContinuation.finish()
        await session.stop()
    }

    @Test func stopDetachesOnlyWhenStarted() async {
        let source = FakeTerminalSource()
        let session = make(source)
        await session.stop()
        #expect(source.detaches == 0)
        #expect(source.attaches == 0)
    }

    @Test func aStreamTheClientDroppedWhileConnectedResubscribesWithoutWaiting() async {
        let source = FakeTerminalSource()
        let (first, firstContinuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        let (second, secondContinuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.stream(first))
        source.enqueue(.stream(second))
        let sleeps = Counter()
        let session = TerminalSession(terminal: FakeTerminalSource.terminal, source: { source }, sleep: { _ in
            _ = sleeps.next()
            try await Task.sleep(for: .seconds(60))
        })
        let sink = RecordingSink()
        session.bind(sink)
        session.start()
        firstContinuation.yield(.output(Data("one".utf8)))
        // The client ends a stream whose consumer fell behind: no notice, the connection stays up.
        firstContinuation.finish()
        secondContinuation.yield(.output(Data("replay".utf8)))
        await settle { sink.log.last == "replay" }
        #expect(sink.log == ["<reset>", "one", "<reset>", "replay"])
        #expect(source.attaches == 2)
        #expect(sleeps.value == 0)
        #expect(session.phase == .live)
        secondContinuation.finish()
        await session.stop()
    }

    @Test func aStreamThatEndsWithTheConnectionBacksOff() async {
        let source = FakeTerminalSource()
        let (first, firstContinuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.stream(first))
        let sleeps = Counter()
        let session = TerminalSession(terminal: FakeTerminalSource.terminal, source: { source }, sleep: { _ in
            _ = sleeps.next()
            try await Task.sleep(for: .seconds(60))
        })
        session.start()
        firstContinuation.yield(.output(Data("one".utf8)))
        await settle { session.phase == .live }
        source.connected = false
        firstContinuation.finish()
        // The phase changes before the backoff's sleep is called.
        await settle { session.phase == .reconnecting && sleeps.value == 1 }
        #expect(session.phase == .reconnecting)
        #expect(sleeps.value == 1)
        #expect(source.attaches == 1)
        await session.stop()
    }

    @Test func aFailedSendIsClearedByTheNextOneThatGoesThrough() async {
        let source = FakeTerminalSource()
        let (events, continuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.stream(events))
        let session = make(source)
        session.start()
        await settle { session.phase == .live }
        source.failSends = true
        session.send(Data("lost".utf8))
        await settle { session.failure != nil }
        #expect(session.failure != nil)
        source.failSends = false
        session.send(Data("kept".utf8))
        await settle { session.failure == nil }
        #expect(session.failure == nil)
        #expect(source.sent == ["kept"])
        continuation.finish()
        await session.stop()
    }

    @Test func theLastSizeIsSentAgainAfterEveryAttach() async {
        let source = FakeTerminalSource()
        source.enqueue(.networkFailure)
        let (first, firstContinuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        let (second, secondContinuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.stream(first))
        source.enqueue(.stream(second))
        let session = make(source)
        // Set while the first attach fails: it must still reach the daemon once attached.
        session.resize(cols: 100, rows: 30)
        session.start()
        await settle { session.phase == .live }
        firstContinuation.yield(.ended(.overflow))
        await settle { source.attaches == 3 && source.resizes.count == 3 }
        // Sent on resize, then again after each attach (another client may have resized the terminal meanwhile).
        #expect(source.resizes == ["100x30", "100x30", "100x30"])
        firstContinuation.finish()
        secondContinuation.finish()
        await session.stop()
    }
}
