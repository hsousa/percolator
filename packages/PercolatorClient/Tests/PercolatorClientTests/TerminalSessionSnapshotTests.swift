import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// A 198+ daemon's attach (#1386): the snapshot paints like a replay (reset first), and every renderer leaves queries to
/// the daemon, until an attach to an older daemon hands them back.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TerminalSessionSnapshotTests {
    private func make(_ source: FakeTerminalSource) -> TerminalSession {
        TerminalSession(terminal: FakeTerminalSource.terminal, source: { source }, sleep: { _ in try await Task.sleep(for: .milliseconds(5)) })
    }

    @Test func aSnapshotResetsPaintsAndHandsQueriesToTheDaemon() async {
        let source = FakeTerminalSource()
        let (events, continuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.snapshot(4, events))
        let session = make(source)
        let sink = RecordingSink()
        session.bind(sink)
        session.start()
        continuation.yield(.output(Data("snapLIVE".utf8)))
        await settleTerminal { sink.kinds.count == 2 }
        #expect(sink.log == ["<reset>", "snap", "LIVE"])
        #expect(sink.kinds == ["replay:snap", "live:LIVE"])
        #expect(sink.daemonAnswers.last == true)
        #expect(session.daemonAnswersQueries)
        continuation.finish()
        await session.stop()
    }

    /// The flag is set before the repaint, so no byte of the snapshot parses under the old rule.
    @Test func theFlagIsSetBeforeTheReset() async {
        let source = FakeTerminalSource()
        let (events, continuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.snapshot(0, events))
        let session = make(source)
        let sink = OrderSink()
        session.bind(sink)
        session.start()
        await settleTerminal { sink.log.contains("<reset>") }
        #expect(sink.log == ["daemon:false", "daemon:true", "<reset>"])
        continuation.finish()
        await session.stop()
    }

    @Test func anOlderDaemonHandsQueriesBack() async {
        let source = FakeTerminalSource()
        let (first, firstContinuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        let (second, secondContinuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.snapshot(0, first))
        source.enqueue(.replay(0, second))
        let session = make(source)
        let sink = RecordingSink()
        session.bind(sink)
        session.start()
        await settleTerminal { session.daemonAnswersQueries }
        // The connection drops; the daemon it comes back to is older.
        firstContinuation.yield(.ended(.overflow))
        await settleTerminal { source.attaches == 2 && !session.daemonAnswersQueries }
        #expect(sink.daemonAnswers.last == false)
        firstContinuation.finish()
        secondContinuation.finish()
        await session.stop()
    }

    /// A renderer bound later (a second window, an unparked one) follows the current daemon's rule.
    @Test func aLaterRendererGetsTheCurrentRule() async {
        let source = FakeTerminalSource()
        let (events, continuation) = AsyncStream.makeStream(of: TerminalEvent.self)
        source.enqueue(.snapshot(0, events))
        source.enqueue(.snapshot(0, AsyncStream { _ in }))
        let session = make(source)
        session.start()
        await settleTerminal { session.daemonAnswersQueries }
        let sink = RecordingSink()
        session.bind(sink)
        #expect(sink.daemonAnswers.first == true)
        continuation.finish()
        await session.stop()
    }
}

/// Records resets and rule changes in one order.
@MainActor
private final class OrderSink: TerminalOutputSink {
    private(set) var log: [String] = []
    func reset() { log.append("<reset>") }
    func feed(_ bytes: Data) { log.append("live") }
    func setDaemonAnswersQueries(_ daemonAnswers: Bool) { log.append("daemon:\(daemonAnswers)") }
}
