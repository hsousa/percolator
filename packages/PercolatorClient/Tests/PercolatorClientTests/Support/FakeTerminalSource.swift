import Foundation
import PercolatorProtocol
@testable import PercolatorClient

/// A `TerminalSource` the test drives. Each `attach` takes the next queued answer; input and resizes are recorded in order.
final class FakeTerminalSource: TerminalSource, @unchecked Sendable {
    enum Answer {
        case stream(AsyncStream<TerminalEvent>)
        /// A stream whose first `replayBytes` bytes are the daemon's scrollback replay.
        case replay(UInt64, AsyncStream<TerminalEvent>)
        /// A 198+ daemon's attach (#1386): the first `bytes` are the mirror's VT snapshot, and the daemon answers queries.
        case snapshot(UInt64, AsyncStream<TerminalEvent>, cols: UInt16 = 80, rows: UInt16 = 24)
        case failure(ProtocolError)
        case networkFailure
    }

    static let host = HostID(rawValue: "h")
    static let terminal = TerminalID(host: host, local: "t")
    static let info = TerminalInfo(id: terminal, name: "zsh", command: nil, cwd: "/w", createdAt: Date(timeIntervalSince1970: 0))

    private let lock = NSLock()
    private var answers: [Answer] = []
    private var _attaches = 0
    private var _sent: [Data] = []
    private var _resizes: [String] = []
    private var _detaches = 0
    private var _connected = true
    private var _failSends = false

    func enqueue(_ answer: Answer) { lock.withLock { answers.append(answer) } }
    var attaches: Int { lock.withLock { _attaches } }
    var sent: [String] { lock.withLock { _sent.map { String(decoding: $0, as: UTF8.self) } } }
    var resizes: [String] { lock.withLock { _resizes } }
    var detaches: Int { lock.withLock { _detaches } }
    /// What `isConnected()` answers: false makes a stream that ends count as a lost connection.
    var connected: Bool {
        get { lock.withLock { _connected } }
        set { lock.withLock { _connected = newValue } }
    }
    /// While true, `send` throws `ClientError.notSubscribed`.
    var failSends: Bool {
        get { lock.withLock { _failSends } }
        set { lock.withLock { _failSends = newValue } }
    }

    func attach(terminal: TerminalID) async throws -> (subscription: TerminalSubscription, events: AsyncStream<TerminalEvent>) {
        let answer: Answer? = lock.withLock {
            _attaches += 1
            return answers.isEmpty ? nil : answers.removeFirst()
        }
        switch answer {
        case .stream(let events)?:
            return (TerminalSubscription(terminalID: terminal, streamID: 1, replayStart: 0, replayEnd: 0, cols: 80, rows: 24, info: Self.info), events)
        case .replay(let bytes, let events)?:
            return (TerminalSubscription(terminalID: terminal, streamID: 1, replayStart: 100, replayEnd: 100 + bytes, cols: 80, rows: 24, info: Self.info), events)
        case .snapshot(let bytes, let events, let cols, let rows)?:
            return (TerminalSubscription(terminalID: terminal, streamID: 1, replayStart: 0, replayEnd: bytes, cols: cols, rows: rows, info: Self.info, snapshot: true), events)
        case .failure(let error)?: throw error
        case .networkFailure?, nil: throw ClientError.connectionClosed
        }
    }

    func send(_ bytes: Data, to terminal: TerminalID) async throws {
        try lock.withLock {
            if _failSends { throw ClientError.notSubscribed }
            _sent.append(bytes)
        }
    }
    func resize(terminal: TerminalID, cols: UInt16, rows: UInt16) async throws { lock.withLock { _resizes.append("\(cols)x\(rows)") } }
    func detach(terminal: TerminalID) async throws { lock.withLock { _detaches += 1 } }
    func isConnected() async -> Bool { connected }
}

/// Records what a session feeds its renderer: `reset` shows as `<reset>`. `kinds` marks each fed chunk `replay` or `live`.
@MainActor
final class RecordingSink: TerminalOutputSink {
    private(set) var log: [String] = []
    private(set) var kinds: [String] = []
    /// Each `setDaemonAnswersQueries` call, in order.
    private(set) var daemonAnswers: [Bool] = []
    func reset() { log.append("<reset>") }
    func setDaemonAnswersQueries(_ daemonAnswers: Bool) { self.daemonAnswers.append(daemonAnswers) }
    func feed(_ bytes: Data) {
        log.append(String(decoding: bytes, as: UTF8.self))
        kinds.append("live:" + String(decoding: bytes, as: UTF8.self))
    }
    func feedReplay(_ bytes: Data) {
        log.append(String(decoding: bytes, as: UTF8.self))
        kinds.append("replay:" + String(decoding: bytes, as: UTF8.self))
    }
}
