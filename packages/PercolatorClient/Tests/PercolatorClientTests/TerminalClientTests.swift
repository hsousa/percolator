import Foundation
import Network
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// Scripted daemon: answers hello, hands every other request to `handler`, and reports client data frames.
final class TerminalPeer: @unchecked Sendable {
    typealias Handler = @Sendable (FramedConnection, UInt64, Request) async throws -> Void

    private let lock = NSLock()
    private var connections: [FramedConnection] = []
    let inputs = AsyncStream.makeStream(of: TerminalData.self)
    let requests = AsyncStream.makeStream(of: Request.self)

    func cancelAll() {
        lock.withLock { connections }.forEach { $0.cancel() }
        inputs.continuation.finish()
        requests.continuation.finish()
    }

    static func reply(_ connection: FramedConnection, _ id: UInt64, _ response: Response) async throws {
        try await connection.send(Envelope.response(id: id, response).frame())
    }

    static func send(_ connection: FramedConnection, stream: UInt32, offset: UInt64, _ text: String) async throws {
        try await connection.send(TerminalData(streamID: stream, offset: offset, bytes: Data(text.utf8)).frame())
    }

    static func notice(_ connection: FramedConnection, _ terminal: TerminalID, stream: UInt32, _ kind: TerminalNoticeKind) async throws {
        try await connection.send(Envelope.terminalNotice(TerminalNotice(terminalID: terminal, streamID: stream, kind: kind)).frame())
    }

    static func info(_ id: TerminalID) -> TerminalInfo {
        TerminalInfo(id: id, name: "sh", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0))
    }

    static func subscription(_ params: TerminalSubscribeParams, start: UInt64, end: UInt64) -> TerminalSubscription {
        TerminalSubscription(terminalID: params.terminalID, streamID: params.streamID, replayStart: start, replayEnd: end, cols: 80, rows: 24, info: info(params.terminalID))
    }

    static func start(path: String, handler: @escaping Handler) async throws -> (NWListener, TerminalPeer) {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .unix(path: path)
        let listener = try NWListener(using: parameters)
        let peer = TerminalPeer()
        let queue = DispatchQueue(label: "percolator.terminal-peer")
        listener.newConnectionHandler = { connection in
            let framed = FramedConnection(connection)
            peer.lock.withLock { peer.connections.append(framed) }
            _ = Task {
                try await framed.start()
                for try await frame in framed.frames {
                    if let data = TerminalData(frame: frame) {
                        peer.inputs.continuation.yield(data)
                        continue
                    }
                    guard case let .request(id, request) = try Envelope(frame: frame) else { continue }
                    if case .hello = request {
                        let welcome = Welcome(protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: HostID(rawValue: "t"), snapshot: Snapshot(projects: [], sessions: []), seq: 0)
                        try await reply(framed, id, .welcome(welcome))
                        continue
                    }
                    peer.requests.continuation.yield(request)
                    try await handler(framed, id, request)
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
        return (listener, peer)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0
    func next() -> Int { lock.withLock { storage += 1; return storage } }
    func set(_ newValue: Int) { lock.withLock { storage = newValue } }
    var value: Int { lock.withLock { storage } }
}

@Suite(.timeLimit(.minutes(1))) struct TerminalClientTests {
    static let host = HostID(rawValue: "t")
    static let term = TerminalID(host: host, local: "t1")
    static let term2 = TerminalID(host: host, local: "t2")

    /// Subscribes are answered by `onSubscribe`; the other terminal requests get their normal answers.
    static func peer(
        onSubscribe: @escaping @Sendable (FramedConnection, UInt64, TerminalSubscribeParams) async throws -> Void
    ) async throws -> (client: DaemonClient, peer: TerminalPeer, cleanup: @Sendable () async -> Void) {
        let path = "/tmp/percolator-term-\(UUID().uuidString.prefix(6).lowercased()).sock"
        let (listener, peer) = try await TerminalPeer.start(path: path) { connection, id, request in
            switch request {
            case .terminalSubscribe(let params):
                try await onSubscribe(connection, id, params)
            case .terminalOpen(let params):
                let info = TerminalInfo(id: TerminalID(host: host, local: "new"), name: "sh", command: params.preset, cwd: "/", createdAt: Date(timeIntervalSince1970: 0))
                try await TerminalPeer.reply(connection, id, .terminal(info))
            default:
                try await TerminalPeer.reply(connection, id, .accepted)
            }
        }
        let (client, _) = try await DaemonClient.connect(socketPath: URL(fileURLWithPath: path), clientKind: .test)
        return (client, peer, {
            await client.close()
            listener.cancel()
            peer.cancelAll()
            try? FileManager.default.removeItem(atPath: path)
        })
    }

    static func collect(_ events: AsyncStream<TerminalEvent>) async -> [TerminalEvent] {
        var all: [TerminalEvent] = []
        for await event in events { all.append(event) }
        return all
    }

    static func out(_ text: String) -> TerminalEvent { .output(Data(text.utf8)) }

    @Test(.timeLimit(.minutes(1)))
    func replayThenLiveDeliversExactBytes() async throws {
        let (client, _, cleanup) = try await Self.peer { connection, id, params in
            try await TerminalPeer.reply(connection, id, .terminalStream(TerminalPeer.subscription(params, start: 0, end: 5)))
            try await TerminalPeer.send(connection, stream: params.streamID, offset: 0, "hello")
            try await TerminalPeer.send(connection, stream: params.streamID, offset: 5, " world")
            try await TerminalPeer.notice(connection, params.terminalID, stream: params.streamID, .closed)
        }
        let (subscription, events) = try await client.subscribe(terminal: Self.term)
        #expect(subscription.replayStart == 0 && subscription.replayEnd == 5)
        #expect(await Self.collect(events) == [Self.out("hello"), Self.out(" world"), .ended(.closed)])
        await cleanup()
    }

    @Test(.timeLimit(.minutes(1)))
    func overlappingChunkIsTrimmedAtTheWatermark() async throws {
        let (client, _, cleanup) = try await Self.peer { connection, id, params in
            try await TerminalPeer.reply(connection, id, .terminalStream(TerminalPeer.subscription(params, start: 3, end: 5)))
            try await TerminalPeer.send(connection, stream: params.streamID, offset: 0, "abcde")
            try await TerminalPeer.send(connection, stream: params.streamID, offset: 5, "f")
            try await TerminalPeer.notice(connection, params.terminalID, stream: params.streamID, .closed)
        }
        let (_, events) = try await client.subscribe(terminal: Self.term)
        #expect(await Self.collect(events) == [Self.out("de"), Self.out("f"), .ended(.closed)])
        await cleanup()
    }

    @Test(.timeLimit(.minutes(1)))
    func duplicateAndFullyCoveredChunksAreDropped() async throws {
        let (client, _, cleanup) = try await Self.peer { connection, id, params in
            try await TerminalPeer.reply(connection, id, .terminalStream(TerminalPeer.subscription(params, start: 10, end: 12)))
            try await TerminalPeer.send(connection, stream: params.streamID, offset: 4, "old")
            try await TerminalPeer.send(connection, stream: params.streamID, offset: 10, "ab")
            try await TerminalPeer.send(connection, stream: params.streamID, offset: 10, "ab")
            try await TerminalPeer.send(connection, stream: params.streamID, offset: 11, "b")
            try await TerminalPeer.send(connection, stream: params.streamID, offset: 12, "c")
            try await TerminalPeer.notice(connection, params.terminalID, stream: params.streamID, .closed)
        }
        let (_, events) = try await client.subscribe(terminal: Self.term)
        #expect(await Self.collect(events) == [Self.out("ab"), Self.out("c"), .ended(.closed)])
        await cleanup()
    }

    @Test(.timeLimit(.minutes(1)))
    func gapEndsTheStreamAndUnsubscribesTheDaemon() async throws {
        let (client, peer, cleanup) = try await Self.peer { connection, id, params in
            try await TerminalPeer.reply(connection, id, .terminalStream(TerminalPeer.subscription(params, start: 0, end: 1)))
            try await TerminalPeer.send(connection, stream: params.streamID, offset: 0, "a")
            try await TerminalPeer.send(connection, stream: params.streamID, offset: 5, "late")
            try await TerminalPeer.send(connection, stream: params.streamID, offset: 1, "b")
        }
        let (_, events) = try await client.subscribe(terminal: Self.term)
        #expect(await Self.collect(events) == [Self.out("a")])
        for await request in peer.requests.stream {
            if case .terminalUnsubscribe(let target) = request {
                #expect(target.terminalID == Self.term)
                break
            }
        }
        await cleanup()
    }

    @Test(.timeLimit(.minutes(1)))
    func chunksHeldBeforeTheResponseAreDeliveredInOrderAfterItAsOneEvent() async throws {
        let (client, _, cleanup) = try await Self.peer { connection, id, params in
            try await TerminalPeer.send(connection, stream: params.streamID, offset: 0, "one")
            try await TerminalPeer.send(connection, stream: params.streamID, offset: 3, "two")
            try await TerminalPeer.send(connection, stream: params.streamID, offset: 6, "three")
            try await TerminalPeer.reply(connection, id, .terminalStream(TerminalPeer.subscription(params, start: 0, end: 6)))
            try await TerminalPeer.notice(connection, params.terminalID, stream: params.streamID, .exited)
        }
        let (_, events) = try await client.subscribe(terminal: Self.term)
        #expect(await Self.collect(events) == [Self.out("onetwothree"), .ended(.exited)])
        await cleanup()
    }

    @Test(.timeLimit(.minutes(1)))
    func heldChunksAreCoalescedSoASmallCapacityStillHoldsThem() async throws {
        let (client, _, cleanup) = try await Self.peer { connection, id, params in
            for index in 0 ..< 5 { try await TerminalPeer.send(connection, stream: params.streamID, offset: UInt64(index), "x") }
            try await TerminalPeer.reply(connection, id, .terminalStream(TerminalPeer.subscription(params, start: 0, end: 5)))
            try await TerminalPeer.notice(connection, params.terminalID, stream: params.streamID, .closed)
        }
        let (_, events) = try await client.subscribe(terminal: Self.term, capacity: 2)
        #expect(await Self.collect(events) == [Self.out("xxxxx"), .ended(.closed)])
        await cleanup()
    }

    /// A client whose held bounds are tiny, against a peer that sends five 1-byte chunks before answering.
    static func heldBoundClient(frames: Int, bytes: Int) async throws -> (client: DaemonClient, peer: TerminalPeer, cleanup: @Sendable () async -> Void) {
        let path = "/tmp/percolator-term-\(UUID().uuidString.prefix(6).lowercased()).sock"
        let (listener, peer) = try await TerminalPeer.start(path: path) { connection, id, request in
            guard case .terminalSubscribe(let params) = request else {
                try await TerminalPeer.reply(connection, id, .accepted)
                return
            }
            for index in 0 ..< 5 { try await TerminalPeer.send(connection, stream: params.streamID, offset: UInt64(index), "x") }
            try await TerminalPeer.reply(connection, id, .terminalStream(TerminalPeer.subscription(params, start: 0, end: 5)))
        }
        let client = DaemonClient(connection: try await FramedConnection.connect(unixPath: path), heldFrameCapacity: frames, heldByteCapacity: bytes)
        await client.startReading()
        return (client, peer, {
            await client.close()
            listener.cancel()
            peer.cancelAll()
            try? FileManager.default.removeItem(atPath: path)
        })
    }

    @Test(.timeLimit(.minutes(1)))
    func heldFramesBeyondTheHeldBoundFinishTheStreamAndUnsubscribe() async throws {
        let (client, peer, cleanup) = try await Self.heldBoundClient(frames: 3, bytes: 1_000)
        let (_, events) = try await client.subscribe(terminal: Self.term)
        #expect(await Self.collect(events).isEmpty)
        for await request in peer.requests.stream {
            if case .terminalUnsubscribe(let target) = request {
                #expect(target.terminalID == Self.term)
                break
            }
        }
        await cleanup()
    }

    @Test(.timeLimit(.minutes(1)))
    func heldBytesBeyondTheHeldBoundFinishTheStream() async throws {
        let (client, _, cleanup) = try await Self.heldBoundClient(frames: 100, bytes: 4)
        let (_, events) = try await client.subscribe(terminal: Self.term)
        #expect(await Self.collect(events).isEmpty)
        await cleanup()
    }

    @Test(.timeLimit(.minutes(1)))
    func exitedDeliversEndedThenFinishes() async throws {
        let (client, _, cleanup) = try await Self.peer { connection, id, params in
            try await TerminalPeer.reply(connection, id, .terminalStream(TerminalPeer.subscription(params, start: 0, end: 0)))
            try await TerminalPeer.send(connection, stream: params.streamID, offset: 0, "bye")
            try await TerminalPeer.notice(connection, params.terminalID, stream: params.streamID, .exited)
            try await TerminalPeer.send(connection, stream: params.streamID, offset: 3, "ignored")
        }
        let (_, events) = try await client.subscribe(terminal: Self.term)
        #expect(await Self.collect(events) == [Self.out("bye"), .ended(.exited)])
        await cleanup()
    }

    @Test(.timeLimit(.minutes(1)))
    func inputDroppedIsDeliveredWithoutEnding() async throws {
        let (client, _, cleanup) = try await Self.peer { connection, id, params in
            try await TerminalPeer.reply(connection, id, .terminalStream(TerminalPeer.subscription(params, start: 0, end: 0)))
            try await TerminalPeer.notice(connection, params.terminalID, stream: params.streamID, .inputDropped)
            try await TerminalPeer.send(connection, stream: params.streamID, offset: 0, "still")
            try await TerminalPeer.notice(connection, params.terminalID, stream: params.streamID, .overflow)
        }
        let (_, events) = try await client.subscribe(terminal: Self.term)
        #expect(await Self.collect(events) == [.ended(.inputDropped), Self.out("still"), .ended(.overflow)])
        await cleanup()
    }

    @Test(.timeLimit(.minutes(1)))
    func consumerFallingBehindFinishesItsStream() async throws {
        let subscribed = AsyncStream.makeStream(of: Void.self)
        let marker = Counter()
        let (client, _, cleanup) = try await Self.peer { connection, id, params in
            try await TerminalPeer.reply(connection, id, .terminalStream(TerminalPeer.subscription(params, start: 0, end: 0)))
            if params.terminalID == Self.term2 {
                marker.set(Int(params.streamID))
                return
            }
            // Live output only starts once the client has the response, so none of it is held.
            for await _ in subscribed.stream { break }
            for index in 0 ..< 10 { try await TerminalPeer.send(connection, stream: params.streamID, offset: UInt64(index), "\(index)") }
            // The marker stream is fed after all of the above, so seeing it means the client has processed everything.
            try await TerminalPeer.send(connection, stream: UInt32(marker.value), offset: 0, "done")
        }
        let (_, markerEvents) = try await client.subscribe(terminal: Self.term2)
        let (_, events) = try await client.subscribe(terminal: Self.term, capacity: 2)
        subscribed.continuation.yield()
        var markerIterator = markerEvents.makeAsyncIterator()
        #expect(await markerIterator.next() == Self.out("done"))
        // Nothing of the stream was read until now; it was cut short after the two events that fit.
        #expect(await Self.collect(events) == [Self.out("0"), Self.out("1")])
        await cleanup()
    }

    @Test(.timeLimit(.minutes(1)))
    func unknownStreamAndMalformedDataFramesAreIgnored() async throws {
        let (client, _, cleanup) = try await Self.peer { connection, id, params in
            try await TerminalPeer.reply(connection, id, .terminalStream(TerminalPeer.subscription(params, start: 0, end: 0)))
            try await TerminalPeer.send(connection, stream: 999, offset: 0, "nobody")
            try await TerminalPeer.notice(connection, Self.term2, stream: 999, .exited)
            try await connection.send(Frame(kind: .data, payload: Data([1, 2, 3])))
            try await TerminalPeer.send(connection, stream: params.streamID, offset: 0, "ok")
            try await TerminalPeer.notice(connection, params.terminalID, stream: params.streamID, .closed)
        }
        let (_, events) = try await client.subscribe(terminal: Self.term)
        #expect(await Self.collect(events) == [Self.out("ok"), .ended(.closed)])
        await cleanup()
    }

    @Test(.timeLimit(.minutes(1)))
    func sendInputFramesArriveInOrderWithTheStreamID() async throws {
        let (client, peer, cleanup) = try await Self.peer { connection, id, params in
            try await TerminalPeer.reply(connection, id, .terminalStream(TerminalPeer.subscription(params, start: 0, end: 0)))
        }
        let (subscription, _) = try await client.subscribe(terminal: Self.term)
        for index in 0 ..< 50 { try await client.sendInput(Data("k\(index)".utf8), to: Self.term) }
        var received: [TerminalData] = []
        for await data in peer.inputs.stream {
            received.append(data)
            if received.count == 50 { break }
        }
        #expect(received.map(\.bytes) == (0 ..< 50).map { Data("k\($0)".utf8) })
        #expect(received.allSatisfy { $0.streamID == subscription.streamID && $0.offset == 0 })
        await cleanup()
    }

    @Test(.timeLimit(.minutes(1)))
    func sendInputWithoutASubscriptionThrowsNotSubscribed() async throws {
        let (client, _, cleanup) = try await Self.peer { _, _, _ in }
        await #expect(throws: ClientError.notSubscribed) {
            try await client.sendInput(Data("x".utf8), to: Self.term)
        }
        await cleanup()
    }

    @Test(.timeLimit(.minutes(1)))
    func sendInputBeyondTheBufferThrowsBackpressure() async throws {
        let path = "/tmp/percolator-term-\(UUID().uuidString.prefix(6).lowercased()).sock"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let (listener, peer) = try await TerminalPeer.start(path: path) { connection, id, request in
            guard case .terminalSubscribe(let params) = request else { return }
            try await TerminalPeer.reply(connection, id, .terminalStream(TerminalPeer.subscription(params, start: 0, end: 0)))
        }
        defer {
            listener.cancel()
            peer.cancelAll()
        }
        // A sender that never finishes its first frame: the buffer behind it can only fill.
        let client = DaemonClient(connection: try await FramedConnection.connect(unixPath: path), inputCapacity: 8) { _ in
            try await Task.sleep(for: .seconds(3600))
        }
        await client.startReading()
        _ = try await client.subscribe(terminal: Self.term)
        var thrown: ClientError?
        for _ in 0 ..< 100 {
            do { try await client.sendInput(Data("x".utf8), to: Self.term) } catch let error as ClientError {
                thrown = error
                break
            }
        }
        #expect(thrown == .inputBackpressure)
        await client.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func failedSecondSubscribeLeavesTheFirstStreamWorking() async throws {
        let calls = Counter()
        let first = AsyncStream.makeStream(of: UInt32.self)
        let (client, _, cleanup) = try await Self.peer { connection, id, params in
            if calls.next() == 1 {
                first.continuation.yield(params.streamID)
                try await TerminalPeer.reply(connection, id, .terminalStream(TerminalPeer.subscription(params, start: 0, end: 0)))
            } else {
                try await TerminalPeer.reply(connection, id, .failure(ProtocolError(code: .notFound, message: "No such terminal")))
                // Only after the failure is answered, the first stream keeps flowing.
                var iterator = first.stream.makeAsyncIterator()
                let firstID = await iterator.next() ?? 0
                try await TerminalPeer.send(connection, stream: firstID, offset: 0, "alive")
                try await TerminalPeer.notice(connection, params.terminalID, stream: firstID, .closed)
            }
        }
        let (_, events) = try await client.subscribe(terminal: Self.term)
        await #expect(throws: ProtocolError(code: .notFound, message: "No such terminal")) {
            _ = try await client.subscribe(terminal: Self.term)
        }
        #expect(await Self.collect(events) == [Self.out("alive"), .ended(.closed)])
        await cleanup()
    }

    @Test(.timeLimit(.minutes(1)))
    func successfulSecondSubscribeReplacesTheFirstStream() async throws {
        let (client, peer, cleanup) = try await Self.peer { connection, id, params in
            try await TerminalPeer.reply(connection, id, .terminalStream(TerminalPeer.subscription(params, start: 0, end: 0)))
        }
        let (first, firstEvents) = try await client.subscribe(terminal: Self.term)
        let (second, secondEvents) = try await client.subscribe(terminal: Self.term)
        #expect(first.streamID != second.streamID)
        #expect(await Self.collect(firstEvents).isEmpty)
        try await client.sendInput(Data("x".utf8), to: Self.term)
        for await data in peer.inputs.stream {
            #expect(data.streamID == second.streamID)
            break
        }
        await client.close()
        #expect(await Self.collect(secondEvents).isEmpty)
        await cleanup()
    }

    @Test(.timeLimit(.minutes(1)))
    func unsubscribeFinishesTheStreamAndDropsLateFrames() async throws {
        let (client, peer, cleanup) = try await Self.peer { connection, id, params in
            try await TerminalPeer.reply(connection, id, .terminalStream(TerminalPeer.subscription(params, start: 0, end: 0)))
        }
        let (_, events) = try await client.subscribe(terminal: Self.term)
        try await client.unsubscribe(terminal: Self.term)
        #expect(await Self.collect(events).isEmpty)
        await #expect(throws: ClientError.notSubscribed) {
            try await client.sendInput(Data("x".utf8), to: Self.term)
        }
        var seen: [String] = []
        for await request in peer.requests.stream {
            if case .terminalUnsubscribe(let target) = request { seen.append(target.terminalID.description) }
            if !seen.isEmpty { break }
        }
        #expect(seen == [Self.term.description])
        await cleanup()
    }

    @Test(.timeLimit(.minutes(1)))
    func closeFinishesEveryTerminalStream() async throws {
        let (client, _, cleanup) = try await Self.peer { connection, id, params in
            try await TerminalPeer.reply(connection, id, .terminalStream(TerminalPeer.subscription(params, start: 0, end: 0)))
        }
        let (_, one) = try await client.subscribe(terminal: Self.term)
        let (_, two) = try await client.subscribe(terminal: Self.term2)
        await client.close()
        #expect(await Self.collect(one).isEmpty)
        #expect(await Self.collect(two).isEmpty)
        await #expect(throws: ClientError.connectionClosed) {
            try await client.sendInput(Data("x".utf8), to: Self.term)
        }
        await cleanup()
    }

    @Test(.timeLimit(.minutes(1)))
    func sendInputIsAllOrNothingWhenTheFrameQueueCannotTakeEverything() async throws {
        let (client, received, cleanup) = try await Self.recordingClient(inputCapacity: 2)
        // Three chunks against room for two: nothing may be queued.
        await #expect(throws: ClientError.inputBackpressure) {
            try await client.sendInput(Data(count: TerminalData.maxChunk * 2 + 1), to: Self.term)
        }
        try await client.sendInput(Data("ok".utf8), to: Self.term)
        var iterator = received.makeAsyncIterator()
        #expect(await iterator.next()?.bytes == Data("ok".utf8))
        await cleanup()
    }

    @Test(.timeLimit(.minutes(1)))
    func sendInputIsBoundedByBytes() async throws {
        let (client, received, cleanup) = try await Self.recordingClient(inputByteCapacity: 100)
        await #expect(throws: ClientError.inputBackpressure) {
            try await client.sendInput(Data(count: 101), to: Self.term)
        }
        try await client.sendInput(Data(count: 100), to: Self.term)
        var iterator = received.makeAsyncIterator()
        #expect(await iterator.next()?.bytes.count == 100)
        await cleanup()
    }

    @Test(.timeLimit(.minutes(1)))
    func splitInputArrivesWholeAndInOrder() async throws {
        let (client, received, cleanup) = try await Self.recordingClient()
        let payload = Data((0 ..< TerminalData.maxChunk * 2 + 10).map { UInt8($0 % 251) })
        try await client.sendInput(payload, to: Self.term)
        var iterator = received.makeAsyncIterator()
        var joined = Data()
        for _ in 0 ..< 3 { joined.append(await iterator.next()?.bytes ?? Data()) }
        #expect(joined == payload)
        await cleanup()
    }

    @Test(.timeLimit(.minutes(1)))
    func concurrentSubscribesToOneTerminalReachTheDaemonOneAtATime() async throws {
        let calls = Counter()
        let release = AsyncStream.makeStream(of: Void.self)
        let (client, peer, cleanup) = try await Self.peer { connection, id, params in
            if calls.next() == 1 { for await _ in release.stream { break } }
            try await TerminalPeer.reply(connection, id, .terminalStream(TerminalPeer.subscription(params, start: 0, end: 0)))
        }
        let first = Task { try await client.subscribe(terminal: Self.term) }
        var requests = peer.requests.stream.makeAsyncIterator()
        _ = await requests.next()
        let second = Task { try await client.subscribe(terminal: Self.term) }
        try await Task.sleep(for: .milliseconds(200))
        // The second subscribe is still waiting behind the first.
        #expect(calls.value == 1)
        release.continuation.yield()
        let (firstSubscription, _) = try await first.value
        let (secondSubscription, _) = try await second.value
        #expect(secondSubscription.streamID > firstSubscription.streamID)
        try await client.sendInput(Data("x".utf8), to: Self.term)
        for await data in peer.inputs.stream {
            #expect(data.streamID == secondSubscription.streamID)
            break
        }
        await cleanup()
    }

    /// A client against a daemon that accepts any subscribe; input frames go to the returned stream instead of the wire.
    static func recordingClient(
        inputCapacity: Int = DaemonClient.defaultInputCapacity,
        inputByteCapacity: Int = DaemonClient.defaultInputByteCapacity
    ) async throws -> (client: DaemonClient, received: AsyncStream<TerminalData>, cleanup: @Sendable () async -> Void) {
        let path = "/tmp/percolator-term-\(UUID().uuidString.prefix(6).lowercased()).sock"
        let (listener, peer) = try await TerminalPeer.start(path: path) { connection, id, request in
            guard case .terminalSubscribe(let params) = request else { return }
            try await TerminalPeer.reply(connection, id, .terminalStream(TerminalPeer.subscription(params, start: 0, end: 0)))
        }
        let (received, continuation) = AsyncStream.makeStream(of: TerminalData.self)
        let client = DaemonClient(
            connection: try await FramedConnection.connect(unixPath: path), inputCapacity: inputCapacity, inputByteCapacity: inputByteCapacity
        ) { frame in
            if let data = TerminalData(frame: frame) { continuation.yield(data) }
        }
        await client.startReading()
        _ = try await client.subscribe(terminal: term)
        return (client, received, {
            continuation.finish()
            await client.close()
            listener.cancel()
            peer.cancelAll()
            try? FileManager.default.removeItem(atPath: path)
        })
    }

    @Test(.timeLimit(.minutes(1)))
    func restartRoundTripsAndReturnsTheUpdatedInfo() async throws {
        let path = "/tmp/percolator-term-\(UUID().uuidString.prefix(6).lowercased()).sock"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let (listener, peer) = try await TerminalPeer.start(path: path) { connection, id, request in
            guard case .terminalRestart(let params) = request else { return }
            var info = TerminalPeer.info(params.terminalID)
            info.state = .running
            try await TerminalPeer.reply(connection, id, .terminal(info))
        }
        defer {
            listener.cancel()
            peer.cancelAll()
        }
        let (client, _) = try await DaemonClient.connect(socketPath: URL(fileURLWithPath: path), clientKind: .test)
        defer { Task { await client.close() } }
        let info = try await client.restartTerminal(Self.term, cols: 90, rows: 20)
        #expect(info.id == Self.term && info.state == .running)
        var iterator = peer.requests.stream.makeAsyncIterator()
        guard case let .terminalRestart(params)? = await iterator.next() else { Issue.record("expected terminal.restart"); return }
        #expect(params == TerminalRestartParams(terminalID: Self.term, cols: 90, rows: 20))
    }

    @Test(.timeLimit(.minutes(1)))
    func projectTrustRoundTripsStatusAndApproval() async throws {
        let path = "/tmp/percolator-term-\(UUID().uuidString.prefix(6).lowercased()).sock"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let project = ProjectID(host: Self.host, local: "p")
        let (listener, peer) = try await TerminalPeer.start(path: path) { connection, id, request in
            switch request {
            case .projectTrust(let target):
                let item = TrustItem(file: ".percolator.json", key: "env.A", value: "1")
                try await TerminalPeer.reply(connection, id, .projectTrust(ProjectTrustStatus(projectID: target.projectID, state: .untrusted, hash: "h", items: [item])))
            case .projectSetTrust(let params):
                try await TerminalPeer.reply(connection, id, .project(Project(id: params.projectID, name: "p", path: "/", isGitRepository: true, trustedConfigHash: params.hash)))
            default:
                break
            }
        }
        defer {
            listener.cancel()
            peer.cancelAll()
        }
        let (client, _) = try await DaemonClient.connect(socketPath: URL(fileURLWithPath: path), clientKind: .test)
        defer { Task { await client.close() } }
        let status = try await client.projectTrust(project)
        #expect(status.state == .untrusted && status.hash == "h" && status.items.count == 1)
        #expect(try await client.setProjectTrust(project, hash: "h").trustedConfigHash == "h")
        #expect(try await client.setProjectTrust(project, hash: nil).trustedConfigHash == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func openCloseAndResizeRoundTrip() async throws {
        let (client, peer, cleanup) = try await Self.peer { _, _, _ in }
        let session = SessionID(host: Self.host, local: "s")
        let info = try await client.openTerminal(session: session, preset: "dev", cols: 100, rows: 30)
        #expect(info.command == "dev")
        try await client.resizeTerminal(info.id, cols: 90, rows: 20)
        try await client.closeTerminal(info.id)
        var methods: [String] = []
        for await request in peer.requests.stream {
            methods.append(request.method)
            if methods.count == 3 { break }
        }
        #expect(methods == ["terminal.open", "terminal.resize", "terminal.close"])
        await cleanup()
    }
}
