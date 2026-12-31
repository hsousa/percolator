import Foundation
import Network
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct AgentSubscriptionTests {
    static let host = HostID(rawValue: "t")
    static let alpha = AgentID(host: host, local: "alpha")
    static let beta = AgentID(host: host, local: "beta")

    @Test(.timeLimit(.minutes(1)))
    func subscriptionGetsSnapshotThenOnlyItsAgentsEvents() async throws {
        let path = "/tmp/percolator-stream-\(UUID().uuidString.prefix(6).lowercased()).sock"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let (listener, server) = try await StreamingServer.start(path: path)
        defer {
            listener.cancel()
            server.cancelAll()
        }
        let (client, _) = try await DaemonClient.connect(socketPath: URL(fileURLWithPath: path), clientKind: .test)

        let (snapshot, events) = try await client.subscribe(agent: Self.alpha)
        #expect(snapshot.agentID == Self.alpha)
        #expect(snapshot.seq == 1)
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next()?.seq == 2)
        #expect(await iterator.next()?.seq == 3)

        await client.close()
        #expect(await iterator.next() == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func failedSubscriptionThrowsTheServersError() async throws {
        let path = "/tmp/percolator-stream-\(UUID().uuidString.prefix(6).lowercased()).sock"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let (listener, server) = try await StreamingServer.start(path: path)
        defer {
            listener.cancel()
            server.cancelAll()
        }
        let (client, _) = try await DaemonClient.connect(socketPath: URL(fileURLWithPath: path), clientKind: .test)
        defer { Task { await client.close() } }
        await #expect(throws: ProtocolError(code: .notFound, message: "No such agent")) {
            _ = try await client.subscribe(agent: Self.beta)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func failedSecondSubscribeLeavesTheFirstStreamRunning() async throws {
        let path = "/tmp/percolator-stream-\(UUID().uuidString.prefix(6).lowercased()).sock"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let (listener, server) = try await StreamingServer.start(path: path, failAlphaSubscribesAfterFirst: true)
        defer {
            listener.cancel()
            server.cancelAll()
        }
        let (client, _) = try await DaemonClient.connect(socketPath: URL(fileURLWithPath: path), clientKind: .test)
        defer { Task { await client.close() } }

        let (_, events) = try await client.subscribe(agent: Self.alpha)
        await #expect(throws: ProtocolError(code: .notFound, message: "No such agent")) {
            _ = try await client.subscribe(agent: Self.alpha)
        }
        // The server forwarded seq 4 to the first subscription just before refusing the second.
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next()?.seq == 2)
        #expect(await iterator.next()?.seq == 3)
        #expect(await iterator.next()?.seq == 4)
    }

    @Test(.timeLimit(.minutes(1)))
    func supersededSubscribeReturnsAFinishedStream() async throws {
        let path = "/tmp/percolator-stream-\(UUID().uuidString.prefix(6).lowercased()).sock"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let (listener, server) = try await StreamingServer.start(path: path)
        defer {
            listener.cancel()
            server.cancelAll()
        }
        let (client, _) = try await DaemonClient.connect(socketPath: URL(fileURLWithPath: path), clientKind: .test)
        defer { Task { await client.close() } }

        async let first = client.subscribe(agent: Self.alpha)
        async let second = client.subscribe(agent: Self.alpha)
        let (firstResult, secondResult) = try await (first, second)
        // Whichever subscribe the client registered last owns the stream; the other returns its snapshot with a finished one.
        var finished = 0
        for events in [firstResult.events, secondResult.events] {
            var iterator = events.makeAsyncIterator()
            if await iterator.next() == nil { finished += 1 }
        }
        #expect(finished <= 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func eventsAtOrBelowTheWatermarkAreDroppedAndAStreamDropEndsTheStream() async throws {
        let path = "/tmp/percolator-stream-\(UUID().uuidString.prefix(6).lowercased()).sock"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let (listener, server) = try await StreamingServer.start(path: path, duplicatesThenDrop: true)
        defer {
            listener.cancel()
            server.cancelAll()
        }
        let (client, _) = try await DaemonClient.connect(socketPath: URL(fileURLWithPath: path), clientKind: .test)
        defer { Task { await client.close() } }

        let (_, events) = try await client.subscribe(agent: Self.alpha)
        #expect(await Self.seqsUntilTheEnd(of: events) == [2, 3])
        // The connection is still up.
        await #expect(throws: ProtocolError(code: .notFound, message: "No such agent")) {
            _ = try await client.subscribe(agent: Self.beta)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aResubscribeTakesTheNewSnapshotsSeqAsItsWatermark() async throws {
        let path = "/tmp/percolator-stream-\(UUID().uuidString.prefix(6).lowercased()).sock"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let (listener, server) = try await StreamingServer.start(path: path, seqResetOnResubscribe: true)
        defer {
            listener.cancel()
            server.cancelAll()
        }
        let (client, _) = try await DaemonClient.connect(socketPath: URL(fileURLWithPath: path), clientKind: .test)
        defer { Task { await client.close() } }

        let (first, firstEvents) = try await client.subscribe(agent: Self.alpha)
        #expect(first.seq == 4)
        var iterator = firstEvents.makeAsyncIterator()
        #expect(await iterator.next()?.seq == 5)

        // The daemon evicted and rebuilt the conversation: its seq starts again below the old stream's last event.
        let (second, secondEvents) = try await client.subscribe(agent: Self.alpha)
        #expect(second.seq == 1)
        #expect(await Self.seqsUntilTheEnd(of: secondEvents) == [2])
    }

    /// The reader may process every frame behind the response before `subscribe` resumes (#1136).
    @Test(.timeLimit(.minutes(1)))
    func aDropRightBehindTheResponseEndsTheNewStream() async throws {
        let path = "/tmp/percolator-stream-\(UUID().uuidString.prefix(6).lowercased()).sock"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let (listener, server) = try await StreamingServer.start(path: path, silentSubscribes: true)
        defer {
            listener.cancel()
            server.cancelAll()
        }
        let (client, _) = try await DaemonClient.connect(socketPath: URL(fileURLWithPath: path), clientKind: .test)
        defer { Task { await client.close() } }

        let subscribing = Task { try await client.subscribe(agent: Self.alpha) }
        defer { subscribing.cancel() }
        try #require(await waitFor { server.silentSubscribes.count == 1 })
        await client.receiveInOneTurn([
            Self.accept(server.silentSubscribes[0], seq: 1),
            Self.message(seq: 2),
            .stream(AgentStreamEvent(agentID: Self.alpha, seq: 2, event: .streamDropped(StreamDrop(reason: "test")))),
        ])

        let (_, events) = try await subscribing.value
        #expect(await Self.seqsUntilTheEnd(of: events) == [2])
    }

    /// A response that loses to its request's cancellation must not replace the confirmed stream.
    @Test(.timeLimit(.minutes(1)))
    func aResponseBehindACancelledSubscribeLeavesTheConfirmedStream() async throws {
        let path = "/tmp/percolator-stream-\(UUID().uuidString.prefix(6).lowercased()).sock"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let (listener, server) = try await StreamingServer.start(path: path, silentSubscribes: true)
        defer {
            listener.cancel()
            server.cancelAll()
        }
        let (client, _) = try await DaemonClient.connect(socketPath: URL(fileURLWithPath: path), clientKind: .test)
        defer { Task { await client.close() } }

        let first = Task { try await client.subscribe(agent: Self.alpha) }
        defer { first.cancel() }
        try #require(await waitFor { server.silentSubscribes.count == 1 })
        await client.receiveInOneTurn([Self.accept(server.silentSubscribes[0], seq: 1)])
        let (_, events) = try await first.value

        let second = Task { try await client.subscribe(agent: Self.alpha) }
        defer { second.cancel() }
        try #require(await waitFor { server.silentSubscribes.count == 2 })
        await client.cancelThenReceive(server.silentSubscribes[1], Self.accept(server.silentSubscribes[1], seq: 9))
        await #expect(throws: CancellationError.self) { _ = try await second.value }

        await client.receiveInOneTurn([
            Self.message(seq: 2),
            .stream(AgentStreamEvent(agentID: Self.alpha, seq: 2, event: .streamDropped(StreamDrop(reason: "test")))),
        ])
        #expect(await Self.seqsUntilTheEnd(of: events) == [2])
    }

    private static func accept(_ id: UInt64, seq: UInt64) -> Envelope {
        .response(id: id, .conversation(ConversationSnapshot(agentID: alpha, conversation: Conversation(), seq: seq)))
    }

    private static func message(seq: UInt64) -> Envelope {
        .stream(AgentStreamEvent(agentID: alpha, seq: seq, event: .userMessage(UserMessage(id: "u", text: "x", parentToolUseID: nil))))
    }

    /// Every seq `events` yields before it ends, or nil when it doesn't end promptly.
    private static func seqsUntilTheEnd(of events: AsyncStream<AgentStreamEvent>) async -> [UInt64]? {
        await withTaskGroup(of: [UInt64]?.self) { group in
            group.addTask {
                var seqs: [UInt64] = []
                for await event in events { seqs.append(event.seq) }
                return Task.isCancelled ? nil : seqs
            }
            group.addTask {
                try? await Task.sleep(for: TestTiming.prompt)
                return nil
            }
            let winner = await group.next() ?? nil
            group.cancelAll()
            return winner
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func historyReturnsTheDaemonsPage() async throws {
        let path = "/tmp/percolator-stream-\(UUID().uuidString.prefix(6).lowercased()).sock"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let (listener, server) = try await StreamingServer.start(path: path)
        defer {
            listener.cancel()
            server.cancelAll()
        }
        let (client, _) = try await DaemonClient.connect(socketPath: URL(fileURLWithPath: path), clientKind: .test)
        defer { Task { await client.close() } }

        let page = try await client.history(agent: Self.alpha, before: 5, limit: 2)
        #expect(page.firstIndex == 3)
        #expect(page.items.count == 2)
        #expect(page.hasMore)
        await #expect(throws: ProtocolError(code: .notFound, message: "No such agent")) {
            _ = try await client.history(agent: Self.beta, before: 1)
        }
        let answer = try await client.toolResults(agent: Self.alpha, ids: ["t", "u"])
        #expect(answer.results.map(\.content) == ["whole"] && answer.remaining == ["u"])
        await #expect(throws: ProtocolError(code: .notFound, message: "No such agent")) {
            _ = try await client.toolResults(agent: Self.beta, ids: ["t"])
        }
    }
}

/// Answers hello; answers `agent.subscribe` for `alpha` with a snapshot at seq 1, then streams alpha's
/// seq 2 and 3 with a beta event in between; fails any other subscription with `notFound`. With
/// `failAlphaSubscribesAfterFirst`, later alpha subscribes send alpha seq 4, then fail. With `duplicatesThenDrop`, a
/// successful alpha subscribe streams seq 1, 2, 2, 3 (repeats at or below the watermark) and then `streamDropped`.
/// With `seqResetOnResubscribe`, the first alpha subscribe answers a snapshot at seq 4 and streams seq 5; later ones (as
/// after the daemon evicted and rebuilt the conversation) answer a snapshot at seq 1, stream seq 2, then `streamDropped`.
/// With `silentSubscribes`, alpha subscribes go unanswered and their request ids are recorded: the test answers them.
/// `agent.history` for alpha answers with the `limit` (default 2) items before `before`.
final class StreamingServer: @unchecked Sendable {
    private let lock = NSLock()
    private var connections: [FramedConnection] = []
    private var alphaSubscribes = 0
    private var unanswered: [UInt64] = []
    var silentSubscribes: [UInt64] { lock.withLock { unanswered } }

    func cancelAll() {
        lock.withLock { connections }.forEach { $0.cancel() }
    }

    static func start(
        path: String, failAlphaSubscribesAfterFirst: Bool = false, duplicatesThenDrop: Bool = false, seqResetOnResubscribe: Bool = false,
        silentSubscribes: Bool = false
    ) async throws -> (NWListener, StreamingServer) {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .unix(path: path)
        let listener = try NWListener(using: parameters)
        let server = StreamingServer()
        let queue = DispatchQueue(label: "percolator.streaming-server")
        let alpha = AgentSubscriptionTests.alpha
        let beta = AgentSubscriptionTests.beta
        listener.newConnectionHandler = { connection in
            let framed = FramedConnection(connection)
            server.lock.withLock { server.connections.append(framed) }
            _ = Task {
                try await framed.start()
                for try await frame in framed.frames {
                    guard case let .request(id, request) = try Envelope(frame: frame) else { continue }
                    switch request {
                    case .hello:
                        let welcome = Welcome(protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: AgentSubscriptionTests.host, snapshot: Snapshot(projects: [], sessions: []), seq: 0)
                        try await framed.send(Envelope.response(id: id, .welcome(welcome)).frame())
                    case .agentSubscribe(let target) where target.agentID == alpha:
                        if silentSubscribes {
                            server.lock.withLock { server.unanswered.append(id) }
                            continue
                        }
                        let count = server.lock.withLock { server.alphaSubscribes += 1; return server.alphaSubscribes }
                        if failAlphaSubscribesAfterFirst, count > 1 {
                            let text = AgentEvent.userMessage(UserMessage(id: "u", text: "x", parentToolUseID: nil))
                            try await framed.send(Envelope.stream(AgentStreamEvent(agentID: alpha, seq: 4, event: text)).frame())
                            let failure = ProtocolError(code: .notFound, message: "No such agent")
                            try await framed.send(Envelope.response(id: id, .failure(failure)).frame())
                            continue
                        }
                        if seqResetOnResubscribe {
                            let (snapshotSeq, eventSeq): (UInt64, UInt64) = count == 1 ? (4, 5) : (1, 2)
                            let snapshot = ConversationSnapshot(agentID: alpha, conversation: Conversation(), seq: snapshotSeq)
                            try await framed.send(Envelope.response(id: id, .conversation(snapshot)).frame())
                            let text = AgentEvent.userMessage(UserMessage(id: "u", text: "x", parentToolUseID: nil))
                            try await framed.send(Envelope.stream(AgentStreamEvent(agentID: alpha, seq: eventSeq, event: text)).frame())
                            if count > 1 {
                                let dropped = AgentEvent.streamDropped(StreamDrop(reason: "test"))
                                try await framed.send(Envelope.stream(AgentStreamEvent(agentID: alpha, seq: eventSeq, event: dropped)).frame())
                            }
                            continue
                        }
                        let snapshot = ConversationSnapshot(agentID: alpha, conversation: Conversation(), seq: 1)
                        try await framed.send(Envelope.response(id: id, .conversation(snapshot)).frame())
                        if duplicatesThenDrop {
                            let text = AgentEvent.userMessage(UserMessage(id: "u", text: "x", parentToolUseID: nil))
                            for seq: UInt64 in [1, 2, 2, 3] {
                                try await framed.send(Envelope.stream(AgentStreamEvent(agentID: alpha, seq: seq, event: text)).frame())
                            }
                            let dropped = AgentEvent.streamDropped(StreamDrop(reason: "test"))
                            try await framed.send(Envelope.stream(AgentStreamEvent(agentID: alpha, seq: 3, event: dropped)).frame())
                            continue
                        }
                        let text = AgentEvent.userMessage(UserMessage(id: "u", text: "x", parentToolUseID: nil))
                        try await framed.send(Envelope.stream(AgentStreamEvent(agentID: alpha, seq: 2, event: text)).frame())
                        try await framed.send(Envelope.stream(AgentStreamEvent(agentID: beta, seq: 9, event: text)).frame())
                        try await framed.send(Envelope.stream(AgentStreamEvent(agentID: alpha, seq: 3, event: text)).frame())
                    case .agentToolResults(let params) where params.agentID == alpha:
                        let result = ToolResult(toolUseID: params.toolUseIDs[0], content: "whole", isError: false, truncated: false)
                        let answer = AgentToolResults(results: [result], remaining: Array(params.toolUseIDs.dropFirst()))
                        try await framed.send(Envelope.response(id: id, .toolResults(answer)).frame())
                    case .agentHistory(let params) where params.agentID == alpha:
                        let start = max(0, params.before - (params.limit ?? 2))
                        let items = (start ..< params.before).map { ConversationItem.user(UserMessage(id: "u\($0)", text: "old", parentToolUseID: nil)) }
                        let page = AgentHistoryPage(agentID: alpha, firstIndex: start, items: items, toolResults: [:], hasMore: start > 0)
                        try await framed.send(Envelope.response(id: id, .history(page)).frame())
                    default:
                        let failure = ProtocolError(code: .notFound, message: "No such agent")
                        try await framed.send(Envelope.response(id: id, .failure(failure)).frame())
                    }
                }
            }
        }
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, any Error>) in
            let once = ResumeOnce()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.claim() { ready.resume() }
                case .waiting(let error), .failed(let error):
                    if once.claim() { ready.resume(throwing: error) }
                    listener.cancel()
                case .cancelled:
                    if once.claim() { ready.resume(throwing: CancellationError()) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        return (listener, server)
    }
}

extension DaemonClient {
    /// Handles `envelopes` as the reader would, with nothing else running on the client in between.
    func receiveInOneTurn(_ envelopes: [Envelope]) {
        for envelope in envelopes { receive(envelope) }
    }

    /// Request `id` is cancelled and its response arrives before the cancelled caller resumes.
    func cancelThenReceive(_ id: UInt64, _ response: Envelope) {
        fail(id, with: CancellationError())
        receive(response)
    }
}
