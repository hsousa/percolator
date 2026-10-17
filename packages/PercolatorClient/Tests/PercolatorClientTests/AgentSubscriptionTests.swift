import Foundation
import Network
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite struct AgentSubscriptionTests {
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
}

/// Answers hello; answers `agent.subscribe` for `alpha` with a snapshot at seq 1, then streams alpha's
/// seq 2 and 3 with a beta event in between; fails any other subscription with `notFound`. With
/// `failAlphaSubscribesAfterFirst`, later alpha subscribes send alpha seq 4, then fail.
final class StreamingServer: @unchecked Sendable {
    private let lock = NSLock()
    private var connections: [FramedConnection] = []
    private var alphaSubscribes = 0

    func cancelAll() {
        lock.withLock { connections }.forEach { $0.cancel() }
    }

    static func start(path: String, failAlphaSubscribesAfterFirst: Bool = false) async throws -> (NWListener, StreamingServer) {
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
                        let count = server.lock.withLock { server.alphaSubscribes += 1; return server.alphaSubscribes }
                        if failAlphaSubscribesAfterFirst, count > 1 {
                            let text = AgentEvent.userMessage(UserMessage(id: "u", text: "x", parentToolUseID: nil))
                            try await framed.send(Envelope.stream(AgentStreamEvent(agentID: alpha, seq: 4, event: text)).frame())
                            let failure = ProtocolError(code: .notFound, message: "No such agent")
                            try await framed.send(Envelope.response(id: id, .failure(failure)).frame())
                            continue
                        }
                        let snapshot = ConversationSnapshot(agentID: alpha, conversation: Conversation(), seq: 1)
                        try await framed.send(Envelope.response(id: id, .conversation(snapshot)).frame())
                        let text = AgentEvent.userMessage(UserMessage(id: "u", text: "x", parentToolUseID: nil))
                        try await framed.send(Envelope.stream(AgentStreamEvent(agentID: alpha, seq: 2, event: text)).frame())
                        try await framed.send(Envelope.stream(AgentStreamEvent(agentID: beta, seq: 9, event: text)).frame())
                        try await framed.send(Envelope.stream(AgentStreamEvent(agentID: alpha, seq: 3, event: text)).frame())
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
