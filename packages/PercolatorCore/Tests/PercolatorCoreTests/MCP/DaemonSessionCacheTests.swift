import Foundation
import Synchronization
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorMCPKit

/// `DaemonSession` against a scripted daemon end (#67): answers and events race (an event may arrive before or after
/// the answer to the request that caused it), so the session cache follows the ordered event stream only and a call
/// waits for its own change to arrive there; and which refusals of a resent `terminal.close` count as success.
@Suite(.timeLimit(.minutes(1))) struct DaemonSessionCacheTests {
    static let host = HostID(rawValue: "mac")
    static let agent = AgentID(host: host, local: "a1")
    static let terminal = TerminalInfo(
        id: TerminalID(host: host, local: "t1"), name: "zsh", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0)
    )
    static let base = Session(
        id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "s", workspace: .root, status: .idle,
        agents: [Agent(id: agent, conversationID: nil, previousConversationIDs: [])],
        createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
    )

    /// The daemon end of one connection: answers hello with a welcome holding `welcome`, then each request with
    /// `answer`; events go out with increasing seq.
    final class ScriptedDaemon: Sendable {
        typealias Answer = @Sendable (Request, ScriptedDaemon) async -> Response
        let end: LoopbackTransport
        private let welcome: Session
        private let seq = Mutex<UInt64>(1)
        private let answer: Answer

        init(end: LoopbackTransport, welcome: Session, answer: @escaping Answer) {
            self.end = end
            self.welcome = welcome
            self.answer = answer
        }

        func run() async {
            do {
                for try await frame in end.frames {
                    guard case .request(let id, let request) = try Envelope(frame: frame) else { continue }
                    let response: Response
                    if case .hello = request {
                        response = .welcome(Welcome(
                            protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: DaemonSessionCacheTests.host,
                            snapshot: Snapshot(projects: [], sessions: [welcome]), seq: 1
                        ))
                    } else {
                        response = await answer(request, self)
                    }
                    try await end.send(Envelope.response(id: id, response).frame())
                }
            } catch {}
        }

        /// Sends `session.upserted` after `delay`, from its own task (so the answer goes out first).
        func push(_ session: Session, after delay: Duration) {
            Task {
                try? await Task.sleep(for: delay)
                let next = seq.withLock { value -> UInt64 in
                    value += 1
                    return value
                }
                try? await end.send(Envelope.event(SequencedEvent(seq: next, event: .sessionUpserted(session))).frame())
            }
        }
    }

    private static func session(
        welcome: Session = base, tabWait: Duration = .seconds(5), _ answer: @escaping ScriptedDaemon.Answer
    ) -> DaemonSession {
        DaemonSession(sessionID: base.id, agentID: agent, tabWait: tabWait) {
            let (client, server) = LoopbackTransport.pair()
            let daemon = ScriptedDaemon(end: server, welcome: welcome, answer: answer)
            Task { await daemon.run() }
            return try await DaemonClient.connect(transport: client, clientKind: .tool, token: "t")
        }
    }

    private static let unexpected = Response.failure(ProtocolError(code: .invalidRequest, message: "unexpected"))

    /// `terminal.open` answers no session: the next call must still find the new tab (`workspace_close` parses it).
    @Test func aNewTerminalIsInTheCacheWhenOpenTerminalReturns() async throws {
        var opened = Self.base
        opened.terminals = [Self.terminal]
        opened.layout = SessionLayout.default(for: opened)
        let session = Self.session { [opened] request, daemon in
            guard case .terminalOpen = request else { return Self.unexpected }
            daemon.push(opened, after: .milliseconds(300))
            return .terminal(Self.terminal)
        }
        _ = try await session.openTerminal(preset: nil)
        #expect(try await session.session().effectiveLayout.region(of: .terminal(Self.terminal.id)) == .bottom)
    }

    /// An older `session.upserted` arriving after the answer never rolls back the newer state the answer reported.
    @Test func aStaleUpsertAfterTheAnswerDoesNotRollTheCacheBack() async throws {
        var stale = Self.base
        stale.name = "renamed" // an older change, published before the layout change
        var applied = stale
        applied.layout = SessionLayout(main: [.agent(Self.agent), .diff])
        let session = Self.session { [stale, applied] request, daemon in
            guard case .layoutApply = request else { return Self.unexpected }
            daemon.push(stale, after: .milliseconds(20))
            daemon.push(applied, after: .milliseconds(300))
            return .session(applied)
        }
        let answered = try await session.applyLayout([.openTab(.diff, in: .main, at: nil)])
        #expect(answered.effectiveLayout.region(of: .diff) == .main)
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await session.session().effectiveLayout.region(of: .diff) == .main)
    }

    /// Counts `terminal.close` requests across connections.
    final class Counter: Sendable {
        private let value = Mutex(0)
        func next() -> Int { value.withLock { $0 += 1; return $0 } }
        var count: Int { value.withLock { $0 } }
    }

    /// The first `terminal.close` loses its connection (no answer); the resend is refused with `refusal`. The terminal
    /// stays in the cached session throughout.
    private static func closing(_ counter: Counter, refusal: ProtocolError) -> DaemonSession {
        var withTerminal = base
        withTerminal.terminals = [terminal]
        return session(welcome: withTerminal, tabWait: .milliseconds(200)) { request, daemon in
            guard case .terminalClose = request else { return unexpected }
            guard counter.next() > 1 else {
                daemon.end.cancel() // the answer is lost with the connection
                return .accepted
            }
            return .failure(refusal)
        }
    }

    /// A resent `terminal.close` refused as `notFound` (the first close is still tearing it down) is success.
    @Test func aResentTerminalCloseRefusedAsNotFoundIsSuccess() async throws {
        let counter = Counter()
        try await Self.closing(counter, refusal: ProtocolError(code: .notFound, message: "No such terminal")).closeTerminal(Self.terminal.id)
        #expect(counter.count == 2)
    }

    /// Any other refusal of the resend (the daemon stopping, a terminal it won't let the tool close) is the tool's error.
    @Test(arguments: [
        ProtocolError(code: .internalError, message: "percolatord is shutting down"),
        ProtocolError(code: .invalidRequest, message: "terminal.close is not allowed for this tool"),
    ])
    func aResentTerminalCloseRefusedOtherwiseIsAnError(refusal: ProtocolError) async throws {
        let counter = Counter()
        let session = Self.closing(counter, refusal: refusal)
        await #expect {
            try await session.closeTerminal(Self.terminal.id)
        } throws: { error in
            (error as? ToolError)?.message == refusal.message
        }
        #expect(counter.count == 2)
    }

    /// #1591: whether a submission or a removal got through is unknown once its answer is lost, so neither is sent again.
    @Test(arguments: [true, false]) func aLostMergeQueueChangeIsNeverSentAgain(_ submits: Bool) async throws {
        let counter = Counter()
        let session = Self.session { request, daemon in
            switch request {
            case .mergeQueueSubmit, .mergeQueueRemove:
                _ = counter.next()
                daemon.end.cancel()
                return .accepted
            case .mergeQueueStatus: return .mergeQueueTicket(MergeQueueTicket(landing: nil))
            default: return Self.unexpected
            }
        }
        await #expect {
            _ = submits
                ? try await session.submitToMergeQueue(verify: nil, verified: false, outcome: .done, summary: "s") : try await session.removeFromMergeQueue()
        } throws: { ($0 as? ToolError)?.message.contains("merge_queue_status") == true }
        #expect(counter.count == 1)
        #expect(try await session.mergeQueueStatus().landing == nil)
    }
}
