import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// A warm terminal's renderer parked while its tab is hidden (#635): re-shown, it takes only what arrived meanwhile.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TerminalSessionParkTests {
    private func make(_ source: FakeTerminalSource, pendingLimit: Int = TerminalSession.maxPendingBytes) -> TerminalSession {
        TerminalSession(
            terminal: FakeTerminalSource.terminal, source: { source }, sleep: { _ in try await Task.sleep(for: .milliseconds(5)) },
            pendingLimit: pendingLimit
        )
    }

    private func settle(_ condition: @MainActor () -> Bool) async {
        await settleTerminal(condition)
    }

    /// A live session with `sink` bound and "seen" painted; the stream's continuation stays open.
    private func liveSession(
        _ source: FakeTerminalSource, _ sink: RecordingSink, pendingLimit: Int = TerminalSession.maxPendingBytes
    ) async -> (TerminalSession, AsyncStream<TerminalEvent>.Continuation) {
        let (events, continuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.stream(events))
        let session = make(source, pendingLimit: pendingLimit)
        session.bind(sink)
        session.start()
        continuation.yield(.output(Data("seen".utf8)))
        await settle { sink.log.last == "seen" }
        return (session, continuation)
    }

    @Test func aParkedRendererComingBackTakesOnlyTheOutputItMissedWithoutAReattach() async {
        let source = FakeTerminalSource()
        let sink = RecordingSink()
        let (session, continuation) = await liveSession(source, sink)
        session.park(sink)
        continuation.yield(.output(Data("while".utf8)))
        continuation.yield(.output(Data("hidden".utf8)))
        await settle { session.pendingBytes == 11 }
        let back = session.unpark()
        #expect(back === sink)
        session.bind(sink)
        #expect(sink.log == ["<reset>", "seen", "while", "hidden"])
        #expect(source.attaches == 1)
        continuation.yield(.output(Data("live".utf8)))
        await settle { sink.log.last == "live" }
        #expect(session.pendingBytes == 0)
        // What arrived while hidden is history by now: painted, its queries unanswered. Then live again.
        #expect(sink.kinds == ["live:seen", "replay:while", "replay:hidden", "live:live"])
        continuation.finish()
        await session.stop()
    }

    /// No reattach re-sends the size: the returning renderer's is sent again (another client may have resized meanwhile).
    @Test func aReturningRendererSendsItsSizeAgain() async {
        let source = FakeTerminalSource()
        let sink = RecordingSink()
        let (session, continuation) = await liveSession(source, sink)
        session.resize(cols: 80, rows: 24)
        await settle { source.resizes == ["80x24"] }
        session.park(sink)
        session.bind(sink)
        await settle { source.resizes == ["80x24", "80x24"] }
        #expect(source.resizes == ["80x24", "80x24"])
        continuation.finish()
        await session.stop()
    }

    /// No attach follows on an unavailable terminal: a returning renderer takes what it missed at once.
    @Test func aRendererReturningToAnUnavailableTerminalTakesWhatItMissed() async {
        let source = FakeTerminalSource()
        let sink = RecordingSink()
        let (session, continuation) = await liveSession(source, sink)
        source.enqueue(.failure(ProtocolError(code: .notFound, message: "gone")))
        session.park(sink)
        continuation.yield(.output(Data("last".utf8)))
        continuation.yield(.ended(.overflow))
        await settle { session.phase == .unavailable("gone") }
        #expect(session.pendingBytes == 4)
        session.bind(sink)
        #expect(sink.log == ["<reset>", "seen", "last"])
        #expect(session.pendingBytes == 0)
        continuation.finish()
        await session.stop()
    }

    @Test func outputAfterAPlainUnbindIsNotKeptAndTheNextRendererReattaches() async {
        let source = FakeTerminalSource()
        let sink = RecordingSink()
        let (session, first) = await liveSession(source, sink)
        let (second, secondContinuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.stream(second))
        session.unbind(sink)
        first.yield(.output(Data("lost".utf8)))
        first.yield(.output(Data("x".utf8)))
        // The notice after them marks both outputs handled.
        first.yield(.ended(.exited))
        await settle { session.phase == .ended(.exited) }
        #expect(session.pendingBytes == 0)
        session.bind(sink)
        secondContinuation.yield(.output(Data("seenlostx".utf8)))
        await settle { sink.log.last == "seenlostx" }
        #expect(sink.log == ["<reset>", "seen", "<reset>", "seenlostx"])
        #expect(source.attaches == 2)
        first.finish()
        secondContinuation.finish()
        await session.stop()
    }

    @Test func aReplayWhileParkedRepaintsTheRendererFromItWhenItComesBack() async throws {
        let source = FakeTerminalSource()
        let sink = RecordingSink()
        let (session, first) = await liveSession(source, sink)
        let (second, secondContinuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.stream(second))
        session.park(sink)
        first.yield(.ended(.overflow))
        secondContinuation.yield(.output(Data("fresh".utf8)))
        await settle { source.attaches == 2 && session.pendingBytes == 5 }
        session.bind(try #require(session.unpark()))
        #expect(sink.log == ["<reset>", "seen", "<reset>", "fresh"])
        #expect(source.attaches == 2)
        first.finish()
        secondContinuation.finish()
        await session.stop()
    }

    @Test func aRestartWhileParkedRepaintsTheRendererFromTheNewReplay() async throws {
        let source = FakeTerminalSource()
        let sink = RecordingSink()
        let (session, first) = await liveSession(source, sink)
        let (second, secondContinuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.stream(second))
        session.park(sink)
        session.reattach()
        secondContinuation.yield(.output(Data("again".utf8)))
        await settle { session.phase == .live && session.pendingBytes == 5 }
        session.bind(try #require(session.unpark()))
        #expect(sink.log == ["<reset>", "seen", "<reset>", "again"])
        first.finish()
        secondContinuation.finish()
        await session.stop()
    }

    @Test func missedOutputPastTheLimitDropsTheDeltaAndTheReturningRendererReattaches() async throws {
        let source = FakeTerminalSource()
        let sink = RecordingSink()
        let (session, first) = await liveSession(source, sink, pendingLimit: 8)
        let (second, secondContinuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.stream(second))
        session.park(sink)
        first.yield(.output(Data("123456789".utf8)))
        await settle { session.phase == .live && session.pendingBytes == 0 && !session.pendingContinuesParked }
        session.bind(try #require(session.unpark()))
        secondContinuation.yield(.output(Data("seen123456789".utf8)))
        await settle { sink.log.last == "seen123456789" }
        #expect(sink.log == ["<reset>", "seen", "<reset>", "seen123456789"])
        #expect(source.attaches == 2)
        first.finish()
        secondContinuation.finish()
        await session.stop()
    }

    /// Past the daemon's scrollback a replay is cheaper than the delta: the wait buffer for a parked renderer is capped
    /// lower than the one for a first renderer.
    @Test func missedOutputPastTheParkedLimitReattachesEvenUnderTheWaitLimit() async throws {
        let source = FakeTerminalSource()
        let sink = RecordingSink()
        let (events, first) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.stream(events))
        let session = TerminalSession(
            terminal: FakeTerminalSource.terminal, source: { source }, sleep: { _ in try await Task.sleep(for: .milliseconds(5)) },
            pendingLimit: 100, parkedDeltaLimit: 4
        )
        session.bind(sink)
        session.start()
        await settle { session.phase == .live }
        let (second, secondContinuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.stream(second))
        session.park(sink)
        first.yield(.output(Data("12345".utf8)))
        await settle { !session.pendingContinuesParked }
        #expect(session.pendingBytes == 0)
        session.bind(try #require(session.unpark()))
        secondContinuation.yield(.output(Data("12345".utf8)))
        await settle { sink.log.last == "12345" }
        #expect(sink.log == ["<reset>", "<reset>", "12345"])
        #expect(source.attaches == 2)
        first.finish()
        secondContinuation.finish()
        await session.stop()
    }

    @Test func anotherRendererBindingWhileOneIsParkedReattachesAndDropsTheParkedOne() async {
        let source = FakeTerminalSource()
        let sink = RecordingSink()
        let (session, first) = await liveSession(source, sink)
        let (second, secondContinuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.stream(second))
        session.park(sink)
        let other = RecordingSink()
        session.bind(other)
        #expect(session.unpark() == nil)
        secondContinuation.yield(.output(Data("all".utf8)))
        await settle { other.log.last == "all" }
        #expect(other.log == ["<reset>", "all"])
        #expect(sink.log == ["<reset>", "seen"])
        #expect(source.attaches == 2)
        first.finish()
        secondContinuation.finish()
        await session.stop()
    }

    @Test func parkingWhileAnotherRendererStillFollowsOnlyUnbinds() async {
        let source = FakeTerminalSource()
        let sink = RecordingSink()
        let (session, first) = await liveSession(source, sink)
        let (second, secondContinuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.stream(second))
        let other = RecordingSink()
        session.bind(other)
        secondContinuation.yield(.output(Data("both".utf8)))
        await settle { other.log.last == "both" }
        session.park(sink)
        #expect(session.unpark() == nil)
        secondContinuation.yield(.output(Data("one".utf8)))
        await settle { other.log.last == "one" }
        #expect(sink.log.last == "both")
        first.finish()
        secondContinuation.finish()
        await session.stop()
    }

    @Test func aStoppedSessionHoldsNoParkedRenderer() async {
        let source = FakeTerminalSource()
        let sink = RecordingSink()
        let (session, continuation) = await liveSession(source, sink)
        session.park(sink)
        continuation.finish()
        await session.stop()
        #expect(session.unpark() == nil)
        session.park(sink)
        #expect(session.unpark() == nil)
        let never = TerminalSession(terminal: FakeTerminalSource.terminal, source: { source })
        never.park(sink)
        #expect(never.unpark() == nil)
    }

    /// The renderer's callbacks hold the session weakly: a parked renderer is held only by its session, and dropping both
    /// frees both.
    @Test func aRendererNotTakenBackIsReleasedWithItsSession() async {
        let source = FakeTerminalSource()
        weak var weakSink: RecordingSink?
        do {
            let sink = RecordingSink()
            weakSink = sink
            let (session, continuation) = await liveSession(source, sink)
            session.park(sink)
            continuation.finish()
            await session.stop()
        }
        #expect(weakSink == nil)
    }
}
