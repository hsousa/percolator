import Foundation
import Observation
import PercolatorProtocol

/// What `TerminalSession` needs from a daemon connection. `DaemonClient` is the real one; tests script their own.
public protocol TerminalSource: Sendable {
    func attach(terminal: TerminalID) async throws -> (subscription: TerminalSubscription, events: AsyncStream<TerminalEvent>)
    func send(_ bytes: Data, to terminal: TerminalID) async throws
    func resize(terminal: TerminalID, cols: UInt16, rows: UInt16) async throws
    func detach(terminal: TerminalID) async throws
    /// False once the connection is gone: a stream that ended then needs a reconnect, not just a resubscribe.
    func isConnected() async -> Bool
}

extension DaemonClient: TerminalSource {
    public func attach(terminal: TerminalID) async throws -> (subscription: TerminalSubscription, events: AsyncStream<TerminalEvent>) {
        try await subscribe(terminal: terminal)
    }

    public func send(_ bytes: Data, to terminal: TerminalID) async throws {
        try sendInput(bytes, to: terminal)
    }

    public func resize(terminal: TerminalID, cols: UInt16, rows: UInt16) async throws {
        try await resizeTerminal(terminal, cols: cols, rows: rows)
    }

    public func detach(terminal: TerminalID) async throws {
        try await unsubscribe(terminal: terminal)
    }

    public func isConnected() async -> Bool {
        !isClosed
    }
}

/// Where a terminal's bytes go: a renderer. `reset` clears it before the daemon's replay repaints it.
@MainActor
public protocol TerminalOutputSink: AnyObject {
    func reset()
    /// Live output: the program is running now, so a renderer answers its queries (device attributes, mode reports).
    func feed(_ bytes: Data)
    /// Scrollback the daemon replays: history, painted only. A renderer must not answer the queries in it: whatever asked
    /// is long gone, and the answer would land at today's program (a shell prompt) as typed input.
    func feedReplay(_ bytes: Data)
    /// Returns once the renderer can take more: one that parses off main suspends here while its backlog is past its
    /// bound, so the session stops reading and a backlog waits (merged, bounded) in the client's stream buffer (#642).
    func waitForRoom() async
    /// True (a 198+ daemon, #1386): the daemon's mirror answers every terminal query, so the renderer answers none, live
    /// or replayed (mouse, focus and key input still go). False (an older daemon): it answers live queries itself.
    func setDaemonAnswersQueries(_ daemonAnswers: Bool)
}

extension TerminalOutputSink {
    public func feedReplay(_ bytes: Data) { feed(bytes) }
    public func waitForRoom() async {}
    public func setDaemonAnswersQueries(_ daemonAnswers: Bool) {}
}

/// One terminal's output and input as a view model: attaches to the daemon's stream (scrollback replay, then live bytes),
/// feeds every bound renderer, forwards keystrokes in order and the renderer's size, and resubscribes after an overflow or
/// a lost connection (a fresh replay repaints from scratch). A hidden view parks its renderer (`park`/`unpark`, #635): shown
/// again it takes only what it missed. Share one per terminal (`TerminalSessionRegistry`): a
/// connection holds one stream per terminal.
@MainActor @Observable
public final class TerminalSession: FollowingSession {
    public enum Phase: Equatable, Sendable {
        case connecting, live, reconnecting
        /// The shell exited or the terminal was closed: no more output. A restart makes it live again (`reattach()`).
        case ended(TerminalNoticeKind)
        /// The daemon doesn't know the terminal: no more retrying.
        case unavailable(String)
    }

    /// What goes to the daemon, in order: keystrokes and sizes share one queue so the latest size is the one that sticks.
    private enum Outgoing: Sendable {
        case input(Data)
        case resize(cols: UInt16, rows: UInt16)
    }

    private struct SinkBox {
        weak var sink: (any TerminalOutputSink)?
    }

    /// Output kept for a renderer that isn't bound yet, bounded so an unwatched terminal can't grow without limit.
    public static let maxPendingBytes = 16 * 1024 * 1024
    /// Output kept for a parked renderer (#635): the daemon's scrollback (2 MiB). Past it the replay costs less to parse.
    public static let maxParkedDeltaBytes = 2 * 1024 * 1024

    public let terminalID: TerminalID
    public private(set) var phase: Phase = .connecting
    public private(set) var failure: String?

    @ObservationIgnored private let provider: @MainActor () -> (any TerminalSource)?
    @ObservationIgnored private let backoff: Backoff
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let pendingLimit: Int
    @ObservationIgnored private let parkedDeltaLimit: Int
    @ObservationIgnored private var sinks: [SinkBox] = []
    /// Output since the last replay began that no renderer has taken yet, each chunk marked replay or live.
    @ObservationIgnored private var pending: [(data: Data, replay: Bool)] = []
    @ObservationIgnored private(set) var pendingBytes = 0
    /// True while `pending` holds the whole stream since the last replay began (nothing fed, nothing dropped): a renderer
    /// binding then can paint from it. Otherwise it needs a fresh replay.
    @ObservationIgnored private(set) var pendingIsComplete = false
    /// The renderer kept while no view shows the terminal (#635), handed back by `unpark()`. It keeps its screen, so
    /// coming back it needs only what arrived meanwhile, not a replay.
    @ObservationIgnored private var parked: (any TerminalOutputSink)?
    /// The renderer `pending` continues: it holds everything since that renderer's last byte (nothing dropped, no replay
    /// since), so that renderer binding again takes it without a reset. Weak: a freed renderer's address must not match.
    @ObservationIgnored private weak var deltaOwner: (any TerminalOutputSink)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var outgoingTask: Task<Void, Never>?
    @ObservationIgnored private let outgoingContinuation: AsyncStream<Outgoing>.Continuation
    @ObservationIgnored private let outgoingStream: AsyncStream<Outgoing>
    @ObservationIgnored private var lastSize: (cols: Int, rows: Int)?
    /// The size the current attach's snapshot was taken at, until the first resize after that attach (#1506).
    @ObservationIgnored private var snapshotSize: (cols: UInt16, rows: UInt16)?
    /// The last attach came from a mirror snapshot (#1386): the daemon answers queries, renderers answer none.
    @ObservationIgnored private(set) var daemonAnswersQueries = false
    /// The terminal's session topic, held from the first attach until `stop` (#226).
    @ObservationIgnored private let hold: TopicHold

    public init(
        terminal: TerminalID,
        source: @escaping @MainActor () -> (any TerminalSource)?,
        backoff: Backoff = .standard,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        pendingLimit: Int = TerminalSession.maxPendingBytes,
        parkedDeltaLimit: Int = TerminalSession.maxParkedDeltaBytes,
        topic: SessionTopic? = nil
    ) {
        hold = TopicHold(topic)
        terminalID = terminal
        provider = source
        self.backoff = backoff
        self.sleep = sleep
        self.pendingLimit = pendingLimit
        self.parkedDeltaLimit = parkedDeltaLimit
        (outgoingStream, outgoingContinuation) = AsyncStream.makeStream(of: Outgoing.self)
    }

    // MARK: Renderers

    /// Adds a renderer. While nothing of the current replay has been painted, it takes what was waiting for it; a parked
    /// renderer coming back takes only what it missed; otherwise (another renderer already follows, or one came and went
    /// unparked, or the wait buffer overflowed) the session attaches again and every renderer repaints from the fresh replay.
    public func bind(_ sink: any TerminalOutputSink) {
        let returning = deltaOwner === sink
        sink.setDaemonAnswersQueries(daemonAnswersQueries)
        // Another renderer taking the terminal: the parked one is never shown again.
        parked = nil
        sinks.removeAll { $0.sink == nil || $0.sink === sink }
        sinks.append(SinkBox(sink: sink))
        switch phase {
        case .live, .ended:
            if pendingIsComplete {
                flushPending(to: sink, reset: true)
            } else if returning {
                catchUp(sink)
            } else {
                reattach(cause: "bind")
            }
        case .connecting, .reconnecting, .unavailable:
            // The next attach (if any) repaints every bound renderer; a returning one paints what it missed meanwhile.
            if returning { catchUp(sink) }
        }
    }

    public func unbind(_ sink: any TerminalOutputSink) {
        sinks.removeAll { $0.sink == nil || $0.sink === sink }
    }

    /// Unbinds a renderer whose view goes away while the session stays warm, and keeps it (with its screen) for `unpark()`:
    /// meanwhile output waits in `pending` (bounded), so showing it again parses only that, never a replay (#635). Only the
    /// last renderer of a running session parks; otherwise this is `unbind`.
    public func park(_ sink: any TerminalOutputSink) {
        unbind(sink)
        guard task != nil, liveSinks.isEmpty else { return }
        parked = sink
        // A complete buffer (a replay no renderer took yet) paints any renderer, this one too.
        guard !pendingIsComplete else { return }
        clearPending(complete: false)
        deltaOwner = sink
    }

    /// The parked renderer, handed back once to show it again; bind it to take what it missed.
    public func unpark() -> (any TerminalOutputSink)? {
        defer { parked = nil }
        return parked
    }

    /// True while `pending` holds everything the parked (or just unparked) renderer missed (for tests).
    var pendingContinuesParked: Bool { deltaOwner != nil }

    private var liveSinks: [any TerminalOutputSink] { sinks.compactMap(\.sink) }

    /// A parked renderer back: what it missed, then its size again (no attach re-sends it; another client may have resized).
    private func catchUp(_ sink: any TerminalOutputSink) {
        flushPending(to: sink, reset: false)
        if let lastSize { outgoingContinuation.yield(.resize(cols: UInt16(lastSize.cols), rows: UInt16(lastSize.rows))) }
    }

    private func flushPending(to sink: any TerminalOutputSink, reset: Bool) {
        if reset { sink.reset() }
        for chunk in pending {
            if chunk.replay { sink.feedReplay(chunk.data) } else { sink.feed(chunk.data) }
        }
        clearPending(complete: false)
    }

    private func clearPending(complete: Bool) {
        pending.removeAll()
        pendingBytes = 0
        pendingIsComplete = complete
        deltaOwner = nil
    }

    /// Who answers queries from this attach on (#1386): the daemon after a snapshot, else the renderers.
    private func followAnswerRule(of subscription: TerminalSubscription) {
        daemonAnswersQueries = subscription.isSnapshot
        for sink in liveSinks { sink.setDaemonAnswersQueries(daemonAnswersQueries) }
        parked?.setDaemonAnswersQueries(daemonAnswersQueries)
    }

    /// A replay begins: renderers clear, and with none bound the wait buffer starts over.
    private func repaint() {
        let targets = liveSinks
        clearPending(complete: targets.isEmpty)
        for sink in targets { sink.reset() }
    }

    private func deliver(_ data: Data, replay: Bool) {
        let targets = liveSinks
        guard targets.isEmpty else {
            for sink in targets {
                if replay { sink.feedReplay(data) } else { sink.feed(data) }
            }
            return
        }
        guard pendingIsComplete || deltaOwner != nil else {
            // The buffer can paint no renderer any more: the next bind reattaches instead.
            return
        }
        // Missed by a parked renderer = history once it is shown: painted, its queries never answered (a program that
        // asked then is gone or done waiting; the answer would reach today's as typed input).
        pending.append((data, replay || deltaOwner != nil))
        pendingBytes += data.count
        if pendingBytes > (deltaOwner == nil ? pendingLimit : min(pendingLimit, parkedDeltaLimit)) { clearPending(complete: false) }
    }

    // MARK: Lifecycle

    public func start(after previous: Task<Void, Never>? = nil) {
        guard task == nil else { return }
        task = Task {
            await previous?.value
            await run()
        }
        outgoingTask = Task { [outgoingStream] in
            for await item in outgoingStream {
                guard let source = provider() else { continue }
                switch item {
                case .input(let bytes):
                    do {
                        try await source.send(bytes, to: terminalID)
                        failure = nil
                    } catch {
                        failure = (error as? ProtocolError)?.message ?? String(describing: error)
                    }
                case .resize(let cols, let rows):
                    let resized = (try? await source.resize(terminal: terminalID, cols: cols, rows: rows)) != nil
                    // A snapshot repaints the screen at the size it was taken at: fed to a renderer of another size, its
                    // blank rows scroll the top lines (a new shell's first output) out of view, and output that doesn't
                    // redraw on SIGWINCH never comes back (#1506). Once the daemon has the renderer's size, a fresh
                    // snapshot paints it right. Only the first resize after an attach: a drag never reattaches.
                    if let taken = snapshotSize {
                        snapshotSize = nil
                        if resized, taken.cols != cols || taken.rows != rows { reattach(cause: "snapshotSize") }
                    }
                }
            }
        }
    }

    /// Stops following and detaches, so the daemon stops sending this terminal's bytes to the connection.
    public func stop() async {
        let running = task
        running?.cancel()
        outgoingTask?.cancel()
        outgoingContinuation.finish()
        await running?.value
        task = nil
        outgoingTask = nil
        parked = nil
        clearPending(complete: false)
        guard running != nil else { return }
        if let source = provider() { try? await source.detach(terminal: terminalID) }
        await hold.leave()
    }

    /// Attaches again from a fresh replay: after a restart (the old streams ended with the shell) or when a renderer joins.
    public func reattach() {
        reattach(cause: "restart")
    }

    private func reattach(cause: String) {
        guard let running = task else { return }
        Self.signpostReattach(cause)
        running.cancel()
        phase = .connecting
        failure = nil
        snapshotSize = nil
        task = Task {
            // The old stream must stop feeding before the new replay repaints.
            await running.value
            await run()
        }
    }

    // MARK: Intents

    /// Queues keystrokes for the terminal; they reach the daemon in the order they were sent (sizes included).
    public func send(_ bytes: Data) {
        outgoingContinuation.yield(.input(bytes))
    }

    /// Tells the daemon the renderer's size (ignored when empty, too large or unchanged).
    public func resize(cols: Int, rows: Int) {
        guard (1 ... Int(UInt16.max)).contains(cols), (1 ... Int(UInt16.max)).contains(rows),
              lastSize?.cols != cols || lastSize?.rows != rows else { return }
        lastSize = (cols, rows)
        outgoingContinuation.yield(.resize(cols: UInt16(cols), rows: UInt16(rows)))
    }

    // MARK: Stream

    private func run() async {
        var attempt = 0
        while !Task.isCancelled {
            // Remote daemons admit the stream only once the session's topic is joined (#226).
            await hold.join()
            if Task.isCancelled { return }
            if let source = provider() {
                do {
                    let (subscription, events) = try await source.attach(terminal: terminalID)
                    if Task.isCancelled { return }
                    attempt = 0
                    phase = .live
                    failure = nil
                    // Before the repaint: the snapshot and every later byte parse under the new daemon's rule.
                    followAnswerRule(of: subscription)
                    snapshotSize = subscription.isSnapshot ? (subscription.cols, subscription.rows) : nil
                    repaint()
                    // The daemon may hold another client's size by now (or never got ours while disconnected).
                    if let lastSize { outgoingContinuation.yield(.resize(cols: UInt16(lastSize.cols), rows: UInt16(lastSize.rows))) }
                    // The first bytes are the daemon's scrollback replay; the rest is live.
                    var replayLeft = subscription.replayEnd > subscription.replayStart ? subscription.replayEnd - subscription.replayStart : 0
                    var resubscribe = false
                    var received = false
                    loop: for await event in events {
                        // A cancelled run (stop, reattach) must not paint over the next replay.
                        if Task.isCancelled { return }
                        received = true
                        switch event {
                        case .output(let data):
                            // One event = everything that arrived since the last read (merged by the client, #642).
                            let signpost = Perf.client.beginInterval(Perf.Name.terminalDeliver, id: Perf.client.makeSignpostID(), "\(data.count)")
                            let replayed = Int(min(UInt64(data.count), replayLeft))
                            replayLeft -= UInt64(replayed)
                            // Slices only when an event straddles the replay's end (a merged event may be MiBs).
                            if data.isEmpty {
                                // Nothing to paint.
                            } else if replayed == data.count {
                                deliver(data, replay: true)
                            } else if replayed == 0 {
                                deliver(data, replay: false)
                            } else {
                                deliver(Data(data.prefix(replayed)), replay: true)
                                deliver(Data(data.dropFirst(replayed)), replay: false)
                            }
                            Perf.client.endInterval(Perf.Name.terminalDeliver, signpost)
                            // A renderer behind on parsing holds the loop: the backlog stays merged in the stream buffer.
                            for sink in liveSinks { await sink.waitForRoom() }
                        case .ended(let kind):
                            switch kind {
                            case .exited, .closed:
                                phase = .ended(kind)
                                return
                            case .overflow, .inputDropped:
                                // The daemon cut this stream off (or stopped taking input): a fresh attach recovers both.
                                Self.signpostReattach(kind == .overflow ? "overflow" : "inputDropped")
                                resubscribe = true
                                break loop
                            }
                        }
                    }
                    if Task.isCancelled { return }
                    if resubscribe { continue }
                    // Ended without a notice. Still connected means the client dropped this stream (its reader fell
                    // behind, or the bytes had a gap): attach again at once. A stream that ended without delivering
                    // anything backs off, so a stream that keeps ending at once can't spin.
                    if received, await source.isConnected(), !Task.isCancelled {
                        Self.signpostReattach("streamEnded")
                        continue
                    }
                } catch is CancellationError {
                    return
                } catch let error as ProtocolError where error.code == .notSubscribed {
                    // The connection lost (or never got) the topic: join again, then retry after the backoff.
                    await hold.rejoin()
                } catch let error as ProtocolError where error.code == .notFound {
                    phase = .unavailable(error.message)
                    return
                } catch {
                    // Fall through to the backoff below.
                }
            }
            if Task.isCancelled { return }
            phase = .reconnecting
            attempt += 1
            do { try await sleep(backoff.delay(forAttempt: attempt)) } catch { return }
        }
    }
}

extension TerminalSession {
    /// `terminal.reattach` (#642): the count per cause in a trace is the acceptance number for stream overflows.
    fileprivate static func signpostReattach(_ cause: String) {
        Perf.client.emitEvent(Perf.Name.terminalReattach, "\(cause, privacy: .public)")
    }
}

public typealias TerminalSessionRegistry = RefCountedSessions<TerminalID, TerminalSession>

extension RefCountedSessions where Key == TerminalID, Session == TerminalSession {
    /// Sessions that follow `store`'s current connection, each holding its session's topic while it runs (#226).
    public convenience init(store: DaemonStore, warmCapacity: Int = 0) {
        self.init(warmCapacity: warmCapacity) { terminal in
            TerminalSession(
                terminal: terminal, source: { store.client },
                topic: SessionTopic(store, session: { store.sessionID(forTerminal: terminal) })
            )
        }
    }
}
