import Foundation
import Network
import Synchronization
import Testing
import PercolatorProtocol
import PercolatorClient
@testable import PercolatorCore

/// A server over `ScriptedConversations` (or none) with `GatedHandler` for everything else.
struct StreamServerRig {
    let temp: TempDir
    let server: DaemonServer
    var socket: URL { temp.url.appending(path: "d.sock") }

    static func start(
        conversations: ScriptedConversations?, streamStopTimeout: Duration = DaemonServer.streamStopTimeout,
        clock: any Clock<Duration> = ContinuousClock()
    ) async throws -> StreamServerRig {
        let temp = try TempDir()
        let server = DaemonServer(
            socketPath: temp.url.appending(path: "d.sock"), handler: GatedHandler(), hub: EventHub(),
            conversations: conversations, streamStopTimeout: streamStopTimeout, clock: clock
        )
        try await server.start()
        return StreamServerRig(temp: temp, server: server)
    }
}

/// A bare framed connection: says hello, then sends requests and reads envelopes one by one, so a test sees exactly
/// what the server sends.
struct EnvelopeClient {
    let connection: FramedConnection
    private var frames: AsyncThrowingStream<Frame, any Error>.AsyncIterator

    static func connect(to socket: URL) async throws -> EnvelopeClient {
        let connection = try await FramedConnection.connect(unixPath: socket.path)
        var client = EnvelopeClient(connection: connection, frames: connection.frames.makeAsyncIterator())
        try await client.send(0, .hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test)))
        guard case .response(0, .welcome(_))? = try await client.next() else { throw ClientError.unexpectedResponse }
        return client
    }

    func send(_ id: UInt64, _ request: Request) async throws {
        try await connection.send(Envelope.request(id: id, request).frame())
    }

    /// The next envelope, or nil once the connection ends. A daemon's `nonce` envelope (#515, first on the connection) is
    /// skipped.
    mutating func next() async throws -> Envelope? {
        while true {
            guard let frame = try await frames.next() else { return nil }
            let envelope = try Envelope(frame: frame)
            if case .connectionNonce = envelope { continue }
            return envelope
        }
    }
}

/// A peer that sends requests but never reads until `drain`, so the server's sends to it back up.
final class StalledPeer: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "percolator.stalled-peer")

    init(socket: URL) {
        connection = NWConnection(to: .unix(path: socket.path), using: .tcp)
    }

    func start() async throws {
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, any Error>) in
            let once = ResumeOnce()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: if once.claim() { ready.resume() }
                case .waiting(let error), .failed(let error): if once.claim() { ready.resume(throwing: error) }
                case .cancelled: if once.claim() { ready.resume(throwing: CancellationError()) }
                default: break
                }
            }
            connection.start(queue: queue)
        }
    }

    func send(_ id: UInt64, _ request: Request) async throws {
        let data = try FrameCodec.encode(Envelope.request(id: id, request).frame())
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            })
        }
    }

    /// Reads until the connection ends or the response to `stop` arrives: the response ids seen, and whether the server
    /// ended it. Gives up after `deadline` (cancelling the connection, reported as not ended), so a server that neither
    /// answers nor disconnects fails the test instead of hanging it.
    func drain(until stop: UInt64, deadline: Duration = .seconds(20)) async -> (responses: [UInt64], ended: Bool) {
        // Whoever claims first ended the connection: the watchdog, or the server (seen below).
        let ender = ResumeOnce()
        let watchdog = Task { [connection] in
            guard (try? await Task.sleep(for: deadline)) != nil else { return }
            guard ender.claim() else { return }
            connection.cancel()
        }
        defer { watchdog.cancel() }
        var decoder = FrameDecoder()
        var responses: [UInt64] = []
        while true {
            let (data, done) = await withCheckedContinuation { (next: CheckedContinuation<(Data?, Bool), Never>) in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, isComplete, error in
                    next.resume(returning: (data, isComplete || error != nil))
                }
            }
            if let data, let frames = try? decoder.append(data) {
                for frame in frames {
                    guard let header = EnvelopeHeader(frame: frame), header.type == "res", let id = header.id else { continue }
                    responses.append(id)
                    if id == stop { return (responses, false) }
                }
            }
            if done { return (responses, ender.claim()) }
        }
    }

    func cancel() { connection.cancel() }
}

@Suite(.timeLimit(.minutes(1))) struct AgentStreamServerTests {
    static let agent = AgentID(host: HostID(rawValue: "t"), local: "a")
    static let target = AgentTarget(agentID: agent)

    static func snapshot(seq: UInt64 = 0, items: [ConversationItem] = []) -> ConversationSnapshot {
        ConversationSnapshot(agentID: agent, conversation: Conversation(items: items), seq: seq)
    }

    static func event(_ seq: UInt64, _ event: AgentEvent = .userMessage(UserMessage(id: "u", text: "x", parentToolUseID: nil))) -> AgentStreamEvent {
        AgentStreamEvent(agentID: agent, seq: seq, event: event)
    }

    static let huge = String(repeating: "x", count: 17 * 1024 * 1024)

    /// Waits (up to `timeout`) until `count` is above zero and hasn't changed for `quiet`.
    static func settlesAboveZero(
        quiet: Duration = .milliseconds(500), timeout: Duration = .seconds(20), _ count: () -> Int
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        var last = count()
        var since = clock.now
        while clock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(20)) } catch { break }
            let now = count()
            if now != last {
                last = now
                since = clock.now
            } else if now > 0, clock.now - since >= quiet {
                return true
            }
        }
        return false
    }

    @Test(.timeLimit(.minutes(1)))
    func withoutConversationsASubscribeFails() async throws {
        let rig = try await StreamServerRig.start(conversations: nil)
        defer { rig.temp.remove() }
        defer { await rig.server.stop() }
        let (client, _) = try await DaemonClient.connect(socketPath: rig.socket, clientKind: .test)
        defer { Task { await client.close() } }

        let error = await #expect(throws: ProtocolError.self) { _ = try await client.subscribe(agent: Self.agent) }
        #expect(error?.code == .invalidRequest)
        guard case .project = try await client.request(.projectAdd(ProjectAddParams(path: "/p"))) else {
            Issue.record("expected the connection to keep working"); return
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func anOversizedSnapshotIsSwappedForAnErrorAndNotFollowed() async throws {
        let conversations = ScriptedConversations()
        let (events, feed) = AsyncStream.makeStream(of: AgentStreamEvent.self)
        await conversations.enqueue(.stream(Self.snapshot(items: [.user(UserMessage(id: "u", text: Self.huge, parentToolUseID: nil))]), events))
        let rig = try await StreamServerRig.start(conversations: conversations)
        defer { rig.temp.remove() }
        defer { await rig.server.stop() }
        var client = try await EnvelopeClient.connect(to: rig.socket)
        defer { client.connection.cancel() }

        try await client.send(1, .agentSubscribe(Self.target))
        guard case let .response(1, .failure(error))? = try await client.next() else { Issue.record("expected a failure"); return }
        #expect(error.code == .internalError)
        feed.yield(Self.event(1))
        try await client.send(2, .projectAdd(ProjectAddParams(path: "/p")))
        // No stream event: the swapped subscribe never started forwarding.
        guard case .response(2, .project(_))? = try await client.next() else { Issue.record("expected the next response"); return }
    }

    @Test(.timeLimit(.minutes(1)))
    func aRespondIsAnsweredWhileASubscribeIsStillRebuilding() async throws {
        let conversations = ScriptedConversations()
        let (events, feed) = AsyncStream.makeStream(of: AgentStreamEvent.self)
        await conversations.enqueue(.stream(Self.snapshot(seq: 4), events))
        await conversations.hold()
        let rig = try await StreamServerRig.start(conversations: conversations)
        defer { rig.temp.remove() }
        defer { await rig.server.stop() }
        let (client, _) = try await DaemonClient.connect(socketPath: rig.socket, clientKind: .test)
        defer { Task { await client.close() } }

        let subscribing = Task { try await client.subscribe(agent: Self.agent) }
        await conversations.waitForCalls(1)
        let respond = AgentRespondParams(agentID: Self.agent, requestID: "r", decision: .allow)
        guard case .project = try await client.request(.agentRespond(respond)) else {
            Issue.record("expected GatedHandler's answer"); return
        }
        await conversations.release()
        let (snapshot, _) = try await subscribing.value
        #expect(snapshot.seq == 4)
        feed.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func aStreamTheHubEndsIsDroppedAloneAndTheConnectionStays() async throws {
        let conversations = ScriptedConversations()
        let (events, feed) = AsyncStream.makeStream(of: AgentStreamEvent.self)
        await conversations.enqueue(.stream(Self.snapshot(), events))
        let rig = try await StreamServerRig.start(conversations: conversations)
        defer { rig.temp.remove() }
        defer { await rig.server.stop() }
        var client = try await EnvelopeClient.connect(to: rig.socket)
        defer { client.connection.cancel() }

        try await client.send(1, .agentSubscribe(Self.target))
        guard case .response(1, .conversation(_))? = try await client.next() else { Issue.record("expected the snapshot"); return }
        feed.yield(Self.event(1))
        guard case let .stream(first)? = try await client.next() else { Issue.record("expected an event"); return }
        #expect(first.seq == 1)
        feed.finish()
        guard case let .stream(dropped)? = try await client.next(), case .streamDropped = dropped.event else {
            Issue.record("expected streamDropped"); return
        }
        #expect(dropped.seq == 1)
        try await client.send(2, .projectAdd(ProjectAddParams(path: "/p")))
        guard case .response(2, .project(_))? = try await client.next() else { Issue.record("expected the connection to stay"); return }
    }

    /// #647: deltas queued while the forwarder is busy go out merged; the client folds them to the hub's text.
    @Test(.timeLimit(.minutes(1)))
    func queuedDeltasGoOutMergedAndFoldToTheSameText() async throws {
        let hub = ConversationHub()
        let (snapshot, events) = hub.subscribe(Self.agent)
        let published = ConversationDeltaMergeTests.publishLongReply(to: hub)
        let expected = hub.conversation(Self.agent)
        hub.remove(Self.agent)
        let conversations = ScriptedConversations()
        await conversations.enqueue(.stream(snapshot, events))
        let rig = try await StreamServerRig.start(conversations: conversations)
        defer { rig.temp.remove() }
        defer { await rig.server.stop() }
        var client = try await EnvelopeClient.connect(to: rig.socket)
        defer { client.connection.cancel() }

        try await client.send(1, .agentSubscribe(Self.target))
        guard case .response(1, .conversation(let answer))? = try await client.next() else { Issue.record("expected the snapshot"); return }
        var conversation = answer.conversation
        var frames = 0
        while case let .stream(event)? = try await client.next() {
            if case .streamDropped = event.event { break }
            conversation.apply(event.event)
            frames += 1
        }
        #expect(conversation == expected)
        #expect(published > 3000)
        #expect(frames == 5)
    }

    @Test(.timeLimit(.minutes(1)))
    func anOversizedEventIsReplacedByTruncated() async throws {
        let conversations = ScriptedConversations()
        let (events, feed) = AsyncStream.makeStream(of: AgentStreamEvent.self)
        await conversations.enqueue(.stream(Self.snapshot(), events))
        let rig = try await StreamServerRig.start(conversations: conversations)
        defer { rig.temp.remove() }
        defer { await rig.server.stop() }
        var client = try await EnvelopeClient.connect(to: rig.socket)
        defer { client.connection.cancel() }

        try await client.send(1, .agentSubscribe(Self.target))
        guard case .response(1, .conversation(_))? = try await client.next() else { Issue.record("expected the snapshot"); return }
        feed.yield(Self.event(1, .unrecognized(.string(Self.huge))))
        feed.yield(Self.event(2))
        guard case let .stream(stand)? = try await client.next(), case let .truncated(notice) = stand.event else {
            Issue.record("expected truncated"); return
        }
        #expect(stand.seq == 1)
        #expect(notice.kind == "unrecognized")
        #expect(notice.size > FrameCodec.maxFrameLength)
        guard case let .stream(next)? = try await client.next() else { Issue.record("expected the next event"); return }
        #expect(next.seq == 2)
        feed.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedResubscribeKeepsTheFirstStreamAndAnUnsubscribeStillEndsIt() async throws {
        let conversations = ScriptedConversations()
        let (events, feed) = AsyncStream.makeStream(of: AgentStreamEvent.self)
        await conversations.enqueue(.stream(Self.snapshot(), events))
        await conversations.enqueue(.failure(ProtocolError(code: .notFound, message: "gone")))
        let rig = try await StreamServerRig.start(conversations: conversations)
        defer { rig.temp.remove() }
        defer { await rig.server.stop() }
        var client = try await EnvelopeClient.connect(to: rig.socket)
        defer { client.connection.cancel() }

        try await client.send(1, .agentSubscribe(Self.target))
        guard case .response(1, .conversation(_))? = try await client.next() else { Issue.record("expected the snapshot"); return }
        try await client.send(2, .agentSubscribe(Self.target))
        guard case let .response(2, .failure(error))? = try await client.next() else { Issue.record("expected a failure"); return }
        #expect(error.code == .notFound)
        feed.yield(Self.event(1))
        guard case let .stream(kept)? = try await client.next() else { Issue.record("expected the first stream to continue"); return }
        #expect(kept.seq == 1)

        try await client.send(3, .agentUnsubscribe(Self.target))
        guard case .response(3, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        feed.yield(Self.event(2))
        try await client.send(4, .projectAdd(ProjectAddParams(path: "/p")))
        guard case .response(4, .project(_))? = try await client.next() else { Issue.record("expected no more stream events"); return }
    }

    @Test(.timeLimit(.minutes(1)))
    func settleGivesUpOnAStuckTaskAndRunsTheTimeoutAction() async {
        let (unstick, unstickFeed) = AsyncStream.makeStream(of: Void.self)
        let stuck = Task { for await _ in unstick { return } }
        let fired = Mutex(0)
        let clock = ManualClock()
        async let settled = DaemonServer.settle(stuck, within: .milliseconds(50), clock: clock) {
            fired.withLock { $0 += 1 }
            unstickFeed.yield()
        }
        await clock.waitForSleepers(1)
        #expect(fired.withLock { $0 } == 0)
        clock.advance(by: .milliseconds(50))
        let finished = await settled
        #expect(!finished)
        #expect(fired.withLock { $0 } == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func settleReturnsOnceATaskEnds() async {
        let done = Task {}
        #expect(await DaemonServer.settle(done, within: .seconds(5), clock: ManualClock()) { Issue.record("timed out") })
        #expect(await DaemonServer.settle(nil, within: .seconds(5), clock: ManualClock()) { Issue.record("timed out") })
    }

    @Test(.timeLimit(.minutes(1)))
    func aCancelledSettleAbandonsTheTimeoutAndDoesNotClaimTheTaskStopped() async throws {
        let (unstick, unstickFeed) = AsyncStream.makeStream(of: Void.self)
        let stuck = Task { for await _ in unstick { return } }
        let fired = Mutex(0)
        let waiter = Task {
            await DaemonServer.settle(stuck, within: .seconds(30), clock: ManualClock()) { fired.withLock { $0 += 1 } }
        }
        waiter.cancel()
        try await Task.sleep(for: .milliseconds(100))
        unstickFeed.yield()
        #expect(await waiter.value == false)
        #expect(fired.withLock { $0 } == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnsubscribeDuringASlowSubscribeOutlastsTheStopTimeoutWithoutDroppingTheConnection() async throws {
        let conversations = ScriptedConversations()
        let (events, feed) = AsyncStream.makeStream(of: AgentStreamEvent.self)
        await conversations.enqueue(.stream(Self.snapshot(seq: 2), events))
        await conversations.hold()
        // The stop timeout runs on a `ManualClock` (#405): the test moves it past the timeout while the subscribe is still
        // rebuilding, and never again, so the cancelled stream's wind-down can't time out however loaded the machine.
        let clock = ManualClock()
        let rig = try await StreamServerRig.start(conversations: conversations, streamStopTimeout: .seconds(3), clock: clock)
        defer { rig.temp.remove() }
        defer { await rig.server.stop() }
        var client = try await EnvelopeClient.connect(to: rig.socket)
        defer { client.connection.cancel() }

        try await client.send(1, .agentSubscribe(Self.target))
        await conversations.waitForCalls(1)
        try await client.send(2, .agentUnsubscribe(Self.target))
        // The read loop has handled the unsubscribe once a later request is answered.
        try await client.send(3, .projectAdd(ProjectAddParams(path: "/p")))
        guard case .response(3, .project(_))? = try await client.next() else { Issue.record("expected the project"); return }
        // Past the stop timeout while the subscribe is still rebuilding: a timeout already running would fire now.
        #expect(clock.sleeperCount == 0)
        clock.advance(by: .seconds(4))
        await conversations.release()

        // The superseded subscribe still answers, then the unsubscribe; nothing is forwarded.
        guard case .response(1, .conversation(_))? = try await client.next() else { Issue.record("expected the snapshot"); return }
        let second = try await client.next()
        guard case .response(2, .accepted)? = second else { Issue.record("expected accepted, got \(String(describing: second))"); return }
        feed.yield(Self.event(3))
        try await client.send(4, .projectAdd(ProjectAddParams(path: "/p")))
        guard case .response(4, .project(_))? = try await client.next() else { Issue.record("expected no stream events"); return }
        feed.finish()
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnsubscribeStuckBehindAPeerThatStoppedReadingDropsTheConnection() async throws {
        let conversations = ScriptedConversations()
        // Far more than the socket buffers hold, counted as the forwarder pulls them.
        let big = String(repeating: "x", count: 512 * 1024)
        let pulled = Mutex(0)
        let events = AsyncStream<AgentStreamEvent> {
            let seq = pulled.withLock { count -> Int? in
                guard count < 128 else { return nil }
                count += 1
                return count
            }
            return seq.map { Self.event(UInt64($0), .unrecognized(.string(big))) }
        }
        await conversations.enqueue(.stream(Self.snapshot(), events))
        let rig = try await StreamServerRig.start(conversations: conversations, streamStopTimeout: .milliseconds(200))
        defer { rig.temp.remove() }
        defer { await rig.server.stop() }
        let peer = StalledPeer(socket: rig.socket)
        try await peer.start()
        defer { peer.cancel() }

        try await peer.send(1, .hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test)))
        try await peer.send(2, .agentSubscribe(Self.target))
        // The forwarder has pulled events and stopped pulling: it is blocked in a send.
        #expect(await Self.settlesAboveZero { pulled.withLock { $0 } })
        try await peer.send(3, .agentUnsubscribe(Self.target))
        // The stop timeout drops the connection; draining before that would unblock the forwarder and let it settle. Not
        // asserted here: the drain below decides (a connection that never drops answers 3 and doesn't end).
        _ = await TerminalProbe.eventually { rig.server.connectionCount == 0 }

        let (responses, ended) = await peer.drain(until: 3)
        #expect(!responses.contains(3))
        #expect(ended)
    }
}
