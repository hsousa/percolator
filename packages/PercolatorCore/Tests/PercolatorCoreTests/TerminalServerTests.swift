import Foundation
import Network
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// A raw protocol client: reads frames itself so the server is tested independently of `DaemonClient`.
final class RawClient: @unchecked Sendable {
    enum Item: Equatable {
        case response(id: UInt64, Response)
        case data(TerminalData)
        case notice(TerminalNotice)
    }

    private let connection: SocketTransport
    private var iterator: AsyncThrowingStream<Frame, any Error>.Iterator
    private var nextID: UInt64 = 1

    static func connect(_ socket: URL, protocolVersion: Int = ProtocolVersion.current) async throws -> RawClient {
        let connection = try await SocketTransport.connect(unixPath: socket.path)
        let client = RawClient(connection)
        let (response, _) = try await client.request(.hello(Hello(protocolVersion: protocolVersion, clientKind: .test, minimumPeer: ProtocolVersion.minimumPeer)))
        guard case .welcome = response else { throw ProtocolError(code: .internalError, message: "no welcome: \(response)") }
        return client
    }

    private init(_ connection: SocketTransport) {
        self.connection = connection
        iterator = connection.frames.makeAsyncIterator()
    }

    func close() { connection.cancel() }

    /// The next response, data frame or notice (events are skipped); nil when the connection ends.
    func next() async -> Item? {
        while let frame = try? await iterator.next() {
            if frame.kind == .data {
                if let data = TerminalData(frame: frame) { return .data(data) }
                continue
            }
            switch try? Envelope(frame: frame) {
            case let .response(id, response): return .response(id: id, response)
            case let .terminalNotice(notice): return .notice(notice)
            default: continue
            }
        }
        return nil
    }

    /// Sends a request without waiting for its response (it arrives through `next()`/`collect`).
    @discardableResult
    func sendRequest(_ request: Request) async throws -> UInt64 {
        let id = nextID
        nextID += 1
        try await connection.send(Envelope.request(id: id, request).frame())
        return id
    }

    /// Sends a request and returns its response plus every item that arrived before it.
    func request(_ request: Request) async throws -> (Response, before: [Item]) {
        let id = try await sendRequest(request)
        var before: [Item] = []
        while let item = await next() {
            if case let .response(responseID, response) = item, responseID == id { return (response, before) }
            before.append(item)
        }
        throw ProtocolError(code: .internalError, message: "connection ended before the response")
    }

    func subscribe(_ terminal: TerminalID, stream: UInt32) async throws -> TerminalSubscription {
        let (response, _) = try await request(.terminalSubscribe(TerminalSubscribeParams(terminalID: terminal, streamID: stream)))
        guard case let .terminalStream(subscription) = response else { throw ProtocolError(code: .internalError, message: "no stream: \(response)") }
        return subscription
    }

    func input(_ text: String, stream: UInt32) async throws {
        try await connection.send(TerminalData(streamID: stream, offset: 0, bytes: Data(text.utf8)).frame())
    }

    /// Waits for the shell's READY line, which comes after it turns echo off, so later input isn't echoed back.
    func waitUntilReady(stream: UInt32) async { _ = await collect(stream: stream, until: "READY") }

    func sendRaw(_ frame: Frame) async throws { try await connection.send(frame) }

    /// Reads until the accumulated bytes of `stream` contain `text`; returns the data frames seen and any notice that ended the wait.
    func collect(stream: UInt32, until text: String? = nil, untilNotice: Bool = false) async -> (frames: [TerminalData], notices: [TerminalNotice], text: String) {
        var frames: [TerminalData] = [], notices: [TerminalNotice] = [], bytes = Data()
        while let item = await next() {
            switch item {
            case let .data(data) where data.streamID == stream:
                frames.append(data)
                bytes.append(data.bytes)
                // Only the newest bytes can complete a match; searching everything per frame would starve the reader.
                if let text, String(decoding: bytes.suffix(data.bytes.count + text.utf8.count), as: UTF8.self).contains(text) {
                    return (frames, notices, String(decoding: bytes, as: UTF8.self))
                }
            case let .notice(notice) where notice.streamID == stream:
                notices.append(notice)
                // A notice ends the stream (overflow, closed): waiting on for `text` would only hang until the time limit.
                if untilNotice || text != nil { return (frames, notices, String(decoding: bytes, as: UTF8.self)) }
            default: continue
            }
        }
        return (frames, notices, String(decoding: bytes, as: UTF8.self))
    }

    /// `collect` that gives up at `limit` and returns what arrived so far, instead of waiting for the test's time limit.
    /// Giving up cancels the read, which ends this client's frames for good: only for a wait whose timeout fails the test.
    func collect(stream: UInt32, until text: String, within limit: Duration) async -> (seen: (frames: [TerminalData], notices: [TerminalNotice], text: String), timedOut: Bool) {
        typealias Seen = (frames: [TerminalData], notices: [TerminalNotice], text: String)
        enum Outcome: Sendable {
            case seen(Seen)
            case expired
        }
        return await withTaskGroup(of: Outcome.self) { group in
            group.addTask { .seen(await self.collect(stream: stream, until: text)) }
            group.addTask {
                try? await Task.sleep(for: limit)
                return .expired
            }
            var timedOut = false
            while let outcome = await group.next() {
                switch outcome {
                case let .seen(seen):
                    group.cancelAll()
                    return (seen, timedOut)
                case .expired:
                    // The read returns what it has once cancelled.
                    timedOut = true
                    group.cancelAll()
                }
            }
            return (([], [], ""), timedOut)
        }
    }
}

/// A client that sends requests but reads nothing until told to, so the daemon's sends to it back up.
/// (`FramedConnection` always reads eagerly, which would hide the backpressure.)
final class StalledClient: @unchecked Sendable {
    private let connection: NWConnection

    init(socket: URL) async throws {
        connection = NWConnection(to: .unix(path: socket.path), using: .tcp)
        let ready = ResumeOnce()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.stateUpdateHandler = { [connection] state in
                switch state {
                case .ready: if ready.claim() { continuation.resume() }
                case let .failed(error), let .waiting(error):
                    if ready.claim() { continuation.resume(throwing: error) }
                    connection.cancel()
                default: break
                }
            }
            connection.start(queue: DispatchQueue(label: "stalled-client"))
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

    /// Starts reading and returns the notices and response ids seen, once at least one notice and every id in `responses` has arrived.
    func readUntilNotice(responses: Set<UInt64>) async throws -> (notices: [TerminalNotice], responses: Set<UInt64>) {
        var decoder = FrameDecoder()
        var notices: [TerminalNotice] = [], seen: Set<UInt64> = []
        while notices.isEmpty || !responses.isSubset(of: seen) {
            let chunk: Data = try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, _, error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: data ?? Data()) }
                }
            }
            if chunk.isEmpty { break }
            for frame in try decoder.append(chunk) where frame.kind == .control {
                switch try? Envelope(frame: frame) {
                case let .terminalNotice(notice): notices.append(notice)
                case let .response(id, _): seen.insert(id)
                default: break
                }
            }
        }
        return (notices, seen)
    }

    func close() { connection.cancel() }
}

/// A transport whose terminal data sends, once armed, are counted and wait for `release()` and ignore cancellation, like
/// `FramedConnection.send`. Only data frames: a welcomed connection also forwards hub events, and a parked event frame
/// would stand in for the stream's blocked send (#1507).
private final class GatedTransport: FrameTransport, @unchecked Sendable {
    let frames: AsyncThrowingStream<Frame, any Error>
    private let feed: AsyncThrowingStream<Frame, any Error>.Continuation
    private struct State {
        var cancelled = false
        var armed = false
        var counting = false
        var armedSends = 0
        var waiters: [CheckedContinuation<Void, Never>] = []
        var log: [String] = []
    }
    private let state = Mutex(State())

    init() { (frames, feed) = AsyncThrowingStream.makeStream(of: Frame.self) }

    func start() async throws {}
    /// Like `NWConnection.cancel`, ends the sends parked on the peer (else a server stop awaits them forever: a test
    /// cut short before its `release()`, by a time limit on a loaded lane, never finished).
    func cancel() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.cancelled = true
            state.armed = false
            defer { state.waiters = [] }
            return state.waiters
        }
        feed.finish()
        for waiter in waiters { waiter.resume() }
    }

    var isCancelled: Bool { state.withLock { $0.cancelled } }

    /// A request as if the client had sent it.
    func receive(_ id: UInt64, _ request: Request) throws { feed.yield(try Envelope.request(id: id, request).frame()) }

    var armedSends: Int { state.withLock { $0.armedSends } }

    func arm() { state.withLock { $0.armed = true; $0.counting = true } }

    func release() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.armed = false
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume() }
    }

    /// Every send in order as `enter:<tag>` (called) and `exit:<tag>` (returned); tags: `data<stream>`, `stream<stream>` (a subscribe response).
    var log: [String] { state.withLock { $0.log } }

    private static func tag(_ frame: Frame) -> String? {
        if frame.kind == .data { return TerminalData(frame: frame).map { "data\($0.streamID)" } }
        guard case let .response(_, .terminalStream(subscription))? = try? Envelope(frame: frame) else { return nil }
        return "stream\(subscription.streamID)"
    }

    func send(_ frame: Frame) async throws {
        let tag = Self.tag(frame)
        if let tag { state.withLock { $0.log.append("enter:\(tag)") } }
        defer { if let tag { state.withLock { $0.log.append("exit:\(tag)") } } }
        guard frame.kind == .data, state.withLock({ state in
            if state.counting { state.armedSends += 1 }
            return state.armed
        }) else { return }
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            let parked = state.withLock { state in
                if state.armed { state.waiters.append(waiter) }
                return state.armed
            }
            if !parked { waiter.resume() }
        }
        if isCancelled { throw CancellationError() }
    }
}

struct TerminalRig {
    let f: ManagerFixture
    let server: DaemonServer
    let socket: URL
    let terminal: TerminalInfo

    static func make(pendingLimit: Int = TerminalOutputHub.defaultPendingLimit, streamStopTimeout: Duration = DaemonServer.streamStopTimeout) async throws -> TerminalRig {
        let f = try await ManagerFixture.make(subscriberPendingLimit: pendingLimit)
        let session = try await f.rootSession()
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        let socket = f.temp.url.appending(path: "d.sock")
        let server = DaemonServer(socketPath: socket, handler: handler, hub: f.hub, terminals: f.terminals, streamStopTimeout: streamStopTimeout)
        try await server.start()
        let info = try await f.manager.openTerminal(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))
        return TerminalRig(f: f, server: server, socket: socket, terminal: info)
    }

    /// Runs `body`, then tears the rig down however it ends.
    static func with(streamStopTimeout: Duration = DaemonServer.streamStopTimeout, _ body: (TerminalRig) async throws -> Void) async throws {
        let rig = try await make(streamStopTimeout: streamStopTimeout)
        do { try await body(rig) } catch {
            await rig.teardown()
            throw error
        }
        await rig.teardown()
    }

    func teardown() async {
        await server.stop()
        await f.terminals.shutdown()
        f.temp.remove()
    }
}

@Suite(.timeLimit(.minutes(2))) struct TerminalServerTests {
    @Test(.timeLimit(.minutes(1)))
    func subscribeReplaysContiguouslyAndLiveContinuesAtReplayEnd() async throws {
        let rig = try await TerminalRig.make()
        let id = rig.terminal.id
        let first = try await RawClient.connect(rig.socket)
        _ = try await first.subscribe(id, stream: 1)
        await first.waitUntilReady(stream: 1)
        try await first.input("spew 8000\necho MARK1\n", stream: 1)
        _ = await first.collect(stream: 1, until: "MARK1")

        // An older client: the byte replay (a current one gets the mirror's snapshot, `TerminalSnapshotServerTests`).
        let second = try await RawClient.connect(rig.socket, protocolVersion: ProtocolVersion.terminalSnapshot - 1)
        let subscription = try await second.subscribe(id, stream: 7)
        #expect(subscription.terminalID == id)
        #expect(subscription.streamID == 7)
        try await second.input("spew 4000\necho MARK2\n", stream: 7)
        let seen = await second.collect(stream: 7, until: "MARK2")

        var expected = subscription.replayStart
        var replayBytes = 0
        for frame in seen.frames {
            #expect(frame.offset == expected)
            #expect(frame.bytes.count <= TerminalData.maxChunk)
            expected += UInt64(frame.bytes.count)
            if frame.offset < subscription.replayEnd { replayBytes += frame.bytes.count }
        }
        #expect(UInt64(replayBytes) == subscription.replayEnd - subscription.replayStart)
        #expect(subscription.replayEnd - subscription.replayStart > UInt64(2 * TerminalData.maxChunk))
        #expect(seen.frames.contains { $0.offset == subscription.replayEnd })
        first.close(); second.close()
        await rig.teardown()
    }

    @Test(.timeLimit(.minutes(1)))
    func inputFramesReachTheShellInOrder() async throws {
        let rig = try await TerminalRig.make()
        let client = try await RawClient.connect(rig.socket)
        _ = try await client.subscribe(rig.terminal.id, stream: 3)
        await client.waitUntilReady(stream: 3)
        for n in 0 ..< 500 { try await client.input("echo n\(n)\n", stream: 3) }
        let seen = await client.collect(stream: 3, until: "n499\r\n")
        let lines = seen.text.split(whereSeparator: \.isNewline).map(String.init).filter { $0.hasPrefix("n") }
        #expect(lines == (0 ..< 500).map { "n\($0)" })
        client.close()
        await rig.teardown()
    }

    @Test(.timeLimit(.minutes(2)))
    func aSlowSubscriberLosesOnlyItsOwnStream() async throws {
        let rig = try await TerminalRig.make(pendingLimit: 64 * 1024)
        let id = rig.terminal.id
        let hub = rig.f.terminals.hub
        let healthy = try await RawClient.connect(rig.socket)
        _ = try await healthy.subscribe(id, stream: 2)
        await healthy.waitUntilReady(stream: 2)

        let slow = try await StalledClient(socket: rig.socket)
        try await slow.send(1, .hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test)))
        try await slow.send(2, .terminalSubscribe(TerminalSubscribeParams(terminalID: id, streamID: 1)))
        #expect(await TerminalProbe.eventually { hub.subscriberCount(id) == 2 })

        // `slow` reads nothing while the terminal floods. The test appends the output to the hub itself (#653): no shell,
        // PTY or input round trip per chunk (the other tests here cover those), and the hub ends an overflowing
        // subscriber inside `append`, so the loop stops exactly when `slow` is dropped (by chunk 2-3 against its 64 KiB limit).
        // Chunks (~26 KB) wait for the healthy client to read each out, so neither its hub backlog nor its connection's frame
        // queue (`FramedConnection.defaultFrameCapacity`, past which the client is dropped) can fill however loaded the machine is.
        let flood = String(repeating: String(repeating: "0123456789abcdef", count: 4) + "\r\n", count: 400)
        var chunk = 0
        while hub.subscriberCount(id) == 2 {
            chunk += 1
            // `slow` absorbs at most its socket buffers plus one frame in flight: far less than this. Without its overflow
            // the wait for its notice below would only hit the time limit.
            guard chunk <= 40 else {
                Issue.record("the stalled subscriber was never dropped after \(chunk - 1) chunks")
                healthy.close(); slow.close()
                await rig.teardown()
                return
            }
            let marker = "MARK\(chunk)\r\n"
            let payload = flood + marker
            hub.append(Data(payload.utf8), to: id)
            // A bound for failing, not timing: a chunk takes ~0.1 s on a loaded machine. Past it the failure says how far
            // delivery got, instead of the whole time limit passing with no detail.
            let (seen, timedOut) = await healthy.collect(stream: 2, until: marker, within: .seconds(30))
            let complete = !timedOut && seen.text.hasSuffix(payload) && seen.notices.isEmpty
            let delivered = seen.frames.last.map { $0.offset + UInt64($0.bytes.count) }
            #expect(complete, """
                chunk \(chunk): timed out \(timedOut), \(seen.frames.count) frames, delivered to offset \(String(describing: delivered)) \
                of \(String(describing: hub.snapshot(id)?.endOffset)), subscribers \(hub.subscriberCount(id)), notices \(seen.notices)
                """)
            // The healthy stream is gone; nothing below can work, and waiting on it would only hit the time limit.
            guard complete else {
                healthy.close(); slow.close()
                await rig.teardown()
                return
            }
        }
        // The append that overflowed `slow` still reached the healthy client in full (checked above): only `slow` was dropped.
        #expect(hub.subscriberCount(id) == 1)

        // The stalled stream ends with an overflow notice; its connection still answers requests.
        try await slow.send(3, .terminalResize(TerminalResizeParams(terminalID: id, cols: 90, rows: 30)))
        let slowSeen = try await slow.readUntilNotice(responses: [1, 2, 3])
        #expect(slowSeen.notices == [TerminalNotice(terminalID: id, streamID: 1, kind: .overflow)])
        #expect(slowSeen.responses == [1, 2, 3])
        slow.close()
        healthy.close()
        await rig.teardown()
    }

    @Test(.timeLimit(.minutes(1)))
    func exitSendsDataThenExitedAndLaterSubscribersReplayThenExited() async throws {
        let rig = try await TerminalRig.make()
        let id = rig.terminal.id
        let client = try await RawClient.connect(rig.socket)
        _ = try await client.subscribe(id, stream: 1)
        await client.waitUntilReady(stream: 1)
        try await client.input("echo bye\nexit 3\n", stream: 1)
        let seen = await client.collect(stream: 1, untilNotice: true)
        #expect(seen.text.contains("bye"))
        #expect(seen.notices == [TerminalNotice(terminalID: id, streamID: 1, kind: .exited)])

        let late = try await RawClient.connect(rig.socket)
        let subscription = try await late.subscribe(id, stream: 2)
        #expect(subscription.info.state == .exited)
        let replayed = await late.collect(stream: 2, untilNotice: true)
        #expect(replayed.text.contains("bye"))
        #expect(replayed.notices.map(\.kind) == [.exited])
        client.close(); late.close()
        await rig.teardown()
    }

    @Test(.timeLimit(.minutes(1)))
    func closingFromAnotherConnectionNotifiesSubscribers() async throws {
        let rig = try await TerminalRig.make()
        let id = rig.terminal.id
        let watcher = try await RawClient.connect(rig.socket)
        _ = try await watcher.subscribe(id, stream: 4)
        let closer = try await RawClient.connect(rig.socket)
        let (response, _) = try await closer.request(.terminalClose(TerminalTarget(terminalID: id)))
        #expect(response == .accepted)
        let seen = await watcher.collect(stream: 4, untilNotice: true)
        #expect(seen.notices == [TerminalNotice(terminalID: id, streamID: 4, kind: .closed)])
        watcher.close(); closer.close()
        await rig.teardown()
    }

    @Test(.timeLimit(.minutes(1)))
    func resubscribingReplacesTheStreamWithoutStaleFrames() async throws {
        // Only `release()` may end the blocked stream-1 send: the resubscribe's stop timeout must outlast a loaded lane.
        try await TerminalRig.with(streamStopTimeout: .seconds(120)) { rig in
            let id = rig.terminal.id
            let transport = GatedTransport()
            rig.server.adopt(transport)
            try transport.receive(1, .hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test)))
            try transport.receive(2, .terminalSubscribe(TerminalSubscribeParams(terminalID: id, streamID: 1)))
            #expect(await TerminalProbe.eventually { transport.log.contains("exit:stream1") })
            // The peer stops reading: stream 1's forwarder is blocked inside a send, with more output queued behind it.
            transport.arm()
            _ = await rig.f.terminals.write(Data("echo OLD1\n".utf8), to: id)
            #expect(await TerminalProbe.eventually { transport.armedSends >= 1 })
            _ = await rig.f.terminals.write(Data("echo OLD2\n".utf8), to: id)
            try transport.receive(3, .terminalSubscribe(TerminalSubscribeParams(terminalID: id, streamID: 2)))
            // The response must wait for the blocked stream-1 send: it cannot go out while that send is in flight.
            #expect(await staysFalse(for: .milliseconds(300)) { transport.log.contains("enter:stream2") })
            transport.release()
            #expect(await TerminalProbe.eventually { transport.log.contains("exit:stream2") })
            _ = await rig.f.terminals.write(Data("echo END\n".utf8), to: id)
            #expect(await TerminalProbe.eventually { transport.log.drop { $0 != "exit:stream2" }.contains("exit:data2") })

            // No stream-1 send was in flight or began once the response went out.
            let log = transport.log
            let response = try #require(log.firstIndex(of: "enter:stream2"))
            #expect(!log[response...].contains("enter:data1"))
            #expect(!log[response...].contains("exit:data1"))
            #expect(await TerminalProbe.eventually { rig.f.terminals.hub.subscriberCount(id) == 1 })
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aStreamIDBoundToAnotherTerminalIsRejected() async throws {
        let rig = try await TerminalRig.make()
        let other = try await rig.f.manager.openTerminal(TerminalOpenParams(
            sessionID: rig.f.store.welcomeState().snapshot.sessions[0].id, preset: nil, cols: 80, rows: 24
        ))
        let client = try await RawClient.connect(rig.socket)
        _ = try await client.subscribe(rig.terminal.id, stream: 1)
        let (response, _) = try await client.request(.terminalSubscribe(TerminalSubscribeParams(terminalID: other.id, streamID: 1)))
        if case let .failure(error) = response {
            #expect(error.code == .invalidRequest)
            #expect(rig.f.terminals.hub.subscriberCount(other.id) == 0)
        } else {
            Issue.record("expected failure, got \(response)")
        }
        client.close()
        await rig.teardown()
    }

    @Test(.timeLimit(.minutes(1)))
    func unsubscribeStopsTheStreamAndDetaches() async throws {
        let rig = try await TerminalRig.make()
        let id = rig.terminal.id
        let client = try await RawClient.connect(rig.socket)
        _ = try await client.subscribe(id, stream: 1)
        let (response, _) = try await client.request(.terminalUnsubscribe(TerminalTarget(terminalID: id)))
        #expect(response == .accepted)
        #expect(rig.f.terminals.hub.subscriberCount(id) == 0)
        let (unknown, _) = try await client.request(.terminalUnsubscribe(TerminalTarget(terminalID: TerminalID(host: ManagerFixture.host))))
        #expect(unknown == .accepted)
        client.close()
        await rig.teardown()
    }

    @Test(.timeLimit(.minutes(1)))
    func unknownStreamsAndShortFramesAreIgnored() async throws {
        let rig = try await TerminalRig.make()
        let client = try await RawClient.connect(rig.socket)
        _ = try await client.subscribe(rig.terminal.id, stream: 1)
        await client.waitUntilReady(stream: 1)
        try await client.input("echo ghost\n", stream: 99)
        try await client.sendRaw(Frame(kind: .data, payload: Data([1, 2, 3])))
        let (response, _) = try await client.request(.terminalResize(TerminalResizeParams(terminalID: rig.terminal.id, cols: 90, rows: 30)))
        #expect(response == .accepted)
        try await client.input("echo real\n", stream: 1)
        let seen = await client.collect(stream: 1, until: "real\r\n")
        #expect(!seen.text.contains("ghost"))
        #expect(seen.text.contains("real"))
        client.close()
        await rig.teardown()
    }

    @Test(.timeLimit(.minutes(1)))
    func inputToAnEndedTerminalSendsInputDropped() async throws {
        let rig = try await TerminalRig.make()
        let id = rig.terminal.id
        let client = try await RawClient.connect(rig.socket)
        _ = try await client.subscribe(id, stream: 1)
        await client.waitUntilReady(stream: 1)
        try await client.input("exit 0\n", stream: 1)
        _ = await client.collect(stream: 1, untilNotice: true)
        try await client.input("echo late\n", stream: 1)
        let seen = await client.collect(stream: 1, untilNotice: true)
        #expect(seen.notices == [TerminalNotice(terminalID: id, streamID: 1, kind: .inputDropped)])
        client.close()
        await rig.teardown()
    }

    @Test(.timeLimit(.minutes(1)))
    func closingTheConnectionDetaches() async throws {
        let rig = try await TerminalRig.make()
        let id = rig.terminal.id
        let client = try await RawClient.connect(rig.socket)
        _ = try await client.subscribe(id, stream: 1)
        #expect(rig.f.terminals.hub.subscriberCount(id) == 1)
        client.close()
        let hub = rig.f.terminals.hub
        #expect(await TerminalProbe.eventually { hub.subscriberCount(id) == 0 })
        await rig.teardown()
    }

    @Test(.timeLimit(.minutes(1)))
    func inputQueuedOnAReplacedStreamStillReachesTheShell() async throws {
        let rig = try await TerminalRig.make()
        let id = rig.terminal.id
        let client = try await RawClient.connect(rig.socket)
        _ = try await client.subscribe(id, stream: 1)
        await client.waitUntilReady(stream: 1)
        // The client keeps typing on stream 1 until the response to its resubscribe arrives: the input follows the request.
        try await client.sendRequest(.terminalSubscribe(TerminalSubscribeParams(terminalID: id, streamID: 2)))
        try await client.input("echo VIAOLD\n", stream: 1)
        let seen = await client.collect(stream: 2, until: "VIAOLD\r\n")
        #expect(seen.text.hasSuffix("VIAOLD\r\n"))
        #expect(seen.notices.isEmpty)
        client.close()
        await rig.teardown()
    }

    @Test(.timeLimit(.minutes(1)))
    func refusedInputOnAReplacedStreamIsReportedOnTheNewStream() async throws {
        let rig = try await TerminalRig.make()
        let id = rig.terminal.id
        let client = try await RawClient.connect(rig.socket)
        _ = try await client.subscribe(id, stream: 1)
        await client.waitUntilReady(stream: 1)
        _ = try await client.subscribe(id, stream: 2)
        await rig.f.terminals.setWriterPausedForTesting(id, true)
        try await client.input(String(repeating: "\n", count: 200 * 1024), stream: 1)
        try await client.input(String(repeating: "\n", count: 100 * 1024), stream: 1)
        let seen = await client.collect(stream: 2, untilNotice: true)
        #expect(seen.notices == [TerminalNotice(terminalID: id, streamID: 2, kind: .inputDropped)])
        client.close()
        await rig.teardown()
    }

    @Test(.timeLimit(.minutes(1)))
    func unsubscribingForgetsReplacedStreams() async throws {
        let rig = try await TerminalRig.make()
        let id = rig.terminal.id
        let client = try await RawClient.connect(rig.socket)
        _ = try await client.subscribe(id, stream: 1)
        await client.waitUntilReady(stream: 1)
        _ = try await client.subscribe(id, stream: 2)
        let (response, _) = try await client.request(.terminalUnsubscribe(TerminalTarget(terminalID: id)))
        #expect(response == .accepted)
        try await client.input("echo GHOST\n", stream: 1)
        _ = try await client.subscribe(id, stream: 5)
        try await client.input("echo real\n", stream: 5)
        let seen = await client.collect(stream: 5, until: "real\r\n")
        #expect(!seen.text.contains("GHOST"))
        client.close()
        await rig.teardown()
    }

    @Test(.timeLimit(.minutes(1)))
    func resubscribingTheSameStreamKeepsInputFlowingWithOneSubscriber() async throws {
        let rig = try await TerminalRig.make()
        let id = rig.terminal.id
        let client = try await RawClient.connect(rig.socket)
        _ = try await client.subscribe(id, stream: 1)
        await client.waitUntilReady(stream: 1)
        let again = try await client.subscribe(id, stream: 1)
        #expect(again.streamID == 1)
        try await client.input("echo SAME\n", stream: 1)
        let seen = await client.collect(stream: 1, until: "SAME\r\n")
        #expect(seen.text.hasSuffix("SAME\r\n"))
        #expect(await TerminalProbe.eventually { rig.f.terminals.hub.subscriberCount(id) == 1 })
        client.close()
        await rig.teardown()
    }

    @Test(.timeLimit(.minutes(1)))
    func subscribingToAnUnknownTerminalIsNotFoundAndLeavesTheConnectionUsable() async throws {
        let rig = try await TerminalRig.make()
        let client = try await RawClient.connect(rig.socket)
        _ = try await client.subscribe(rig.terminal.id, stream: 1)
        await client.waitUntilReady(stream: 1)
        let (response, _) = try await client.request(.terminalSubscribe(TerminalSubscribeParams(terminalID: TerminalID(host: ManagerFixture.host), streamID: 2)))
        guard case let .failure(error) = response else { Issue.record("expected failure, got \(response)"); return }
        #expect(error.code == .notFound)
        // The existing stream is untouched.
        try await client.input("echo still\n", stream: 1)
        let seen = await client.collect(stream: 1, until: "still\r\n")
        #expect(seen.text.hasSuffix("still\r\n"))
        client.close()
        await rig.teardown()
    }

    @Test(.timeLimit(.minutes(1)))
    func afterARefusedFrameLaterInputIsDroppedUntilResubscribe() async throws {
        let rig = try await TerminalRig.make()
        let id = rig.terminal.id
        let client = try await RawClient.connect(rig.socket)
        _ = try await client.subscribe(id, stream: 1)
        await client.waitUntilReady(stream: 1)
        // The writer is paused, so nothing drains between frames: the first frame fits, the second doesn't, and the third
        // would fit again unless the refusal cuts the stream off.
        await rig.f.terminals.setWriterPausedForTesting(id, true)
        try await client.input(String(repeating: "\n", count: 200 * 1024), stream: 1)
        try await client.input(String(repeating: "\n", count: 100 * 1024), stream: 1)
        let first = await client.collect(stream: 1, untilNotice: true)
        #expect(first.notices == [TerminalNotice(terminalID: id, streamID: 1, kind: .inputDropped)])
        try await client.input("echo TAILMARK\n", stream: 1)
        try await client.input("echo TAILMARK2\n", stream: 1)

        // A resubscribe lifts the latch (the queue's `echo`s were never sent).
        _ = try await client.subscribe(id, stream: 2)
        await rig.f.terminals.setWriterPausedForTesting(id, false)
        try await client.input("echo AFTER\n", stream: 2)
        let seen = await client.collect(stream: 2, until: "AFTER\r\n")
        #expect(!seen.text.contains("TAILMARK"))
        #expect(seen.notices.isEmpty, "one notice per latch, not per frame")
        client.close()
        await rig.teardown()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusedPastesQueuedChunksOnTheOldStreamStayDroppedAfterAResubscribe() async throws {
        let rig = try await TerminalRig.make()
        let id = rig.terminal.id
        let client = try await RawClient.connect(rig.socket)
        _ = try await client.subscribe(id, stream: 1)
        await client.waitUntilReady(stream: 1)
        await rig.f.terminals.setWriterPausedForTesting(id, true)
        try await client.input(String(repeating: "\n", count: 200 * 1024), stream: 1)
        try await client.input(String(repeating: "\n", count: 100 * 1024), stream: 1)
        let first = await client.collect(stream: 1, untilNotice: true)
        #expect(first.notices == [TerminalNotice(terminalID: id, streamID: 1, kind: .inputDropped)])

        // The client resubscribes; chunks of the refused paste are still queued carrying the old stream ID.
        _ = try await client.subscribe(id, stream: 2)
        try await client.input("echo OLDCHUNK\n", stream: 1)
        // The new stream is unlatched: this one is written.
        await rig.f.terminals.setWriterPausedForTesting(id, false)
        try await client.input("echo NEWCHUNK\n", stream: 2)
        let seen = await client.collect(stream: 2, until: "NEWCHUNK\r\n")
        #expect(!seen.text.contains("OLDCHUNK"))
        #expect(seen.text.contains("NEWCHUNK"))
        client.close()
        await rig.teardown()
    }

    @Test(.timeLimit(.minutes(1)))
    func aCancelledForwarderStopsSendingWhatIsStillQueued() async throws {
        let rig = try await TerminalRig.make()
        let id = rig.terminal.id
        let attachment = try await rig.f.terminals.attach(id)
        let transport = GatedTransport()
        let forwarder = Task {
            await DaemonServer.forward(attachment, terminal: id, streamID: 1, on: transport)
        }
        // Past the replay (not gated); the next live delivery blocks inside `send`.
        transport.arm()
        _ = await rig.f.terminals.write(Data("echo FIRST\n".utf8), to: id)
        #expect(await TerminalProbe.eventually { transport.armedSends == 1 })
        // More output queues behind the blocked send, then the forwarder is cancelled and the peer wakes up.
        _ = await rig.f.terminals.write(Data("echo SECOND\n".utf8), to: id)
        try await Task.sleep(for: .milliseconds(300))
        forwarder.cancel()
        transport.release()
        await forwarder.value
        #expect(transport.armedSends == 1)
        await rig.teardown()
    }

    @Test(.timeLimit(.minutes(1)))
    func aClosedTerminalsStreamIsForgottenByTheConnection() async throws {
        let rig = try await TerminalRig.make()
        let id = rig.terminal.id
        let client = try await RawClient.connect(rig.socket)
        _ = try await client.subscribe(id, stream: 1)
        await client.waitUntilReady(stream: 1)
        try await rig.f.manager.closeTerminal(id)
        let closing = await client.collect(stream: 1, untilNotice: true)
        #expect(closing.notices == [TerminalNotice(terminalID: id, streamID: 1, kind: .closed)])
        // The stream is gone with its terminal: input is ignored, not answered with `inputDropped`.
        try await client.input("echo late\n", stream: 1)
        let (_, before) = try await client.request(.terminalResize(TerminalResizeParams(terminalID: id, cols: 90, rows: 30)))
        #expect(before.isEmpty)
        client.close()
        await rig.teardown()
    }

    @Test(.timeLimit(.minutes(1)))
    func anInputFrameLargerThanAnyClientSendsDropsTheConnection() async throws {
        let rig = try await TerminalRig.make()
        let client = try await RawClient.connect(rig.socket)
        _ = try await client.subscribe(rig.terminal.id, stream: 1)
        let oversized = TerminalData(streamID: 1, offset: 0, bytes: Data(count: TerminalData.maxChunk + 1)).frame()
        try await client.sendRaw(oversized)
        // The shell's startup output may still be in flight ahead of the close: read through it to the end of the link.
        while await client.next() != nil {}
        await rig.teardown()
    }

    /// Edge: a terminal.subscribe with a top-bit stream id is refused for the id (not for a missing terminals service).
    @Test(.timeLimit(.minutes(1)))
    func subscribeRefusesATopBitStreamID() async throws {
        try await TerminalRig.with { rig in
            let client = try await RawClient.connect(rig.socket)
            let (answer, _) = try await client.request(.terminalSubscribe(TerminalSubscribeParams(terminalID: rig.terminal.id, streamID: TerminalData.reservedStreamFlag | 5)))
            guard case .failure(let error) = answer else { Issue.record("expected a refusal"); return }
            #expect(error.code == .invalidRequest)
            #expect(error.message == DaemonServer.reservedStreamID.message)
            client.close()
        }
    }

    /// Edge: a top-bit data frame after the welcome is dropped: the connection lives and no terminal receives it.
    @Test(.timeLimit(.minutes(1)))
    func aTopBitDataFrameIsDroppedWithoutEndingTheConnection() async throws {
        try await TerminalRig.with { rig in
            let client = try await RawClient.connect(rig.socket)
            _ = try await client.subscribe(rig.terminal.id, stream: 1)
            await client.waitUntilReady(stream: 1)
            try await client.input("echo LEAK\n", stream: TerminalData.reservedStreamFlag | 1)
            try await client.input("echo LEAK\n", stream: TerminalData.reservedStreamFlag)
            // Input is serial per connection: a MARK sent after the flagged frames shows whether any of them ran.
            try await client.input("echo MARK\n", stream: 1)
            let seen = await client.collect(stream: 1, until: "MARK\r\n")
            #expect(seen.text.contains("MARK"))
            #expect(!seen.text.contains("LEAK"))
            let (answer, _) = try await client.request(.terminalUnsubscribe(TerminalTarget(terminalID: rig.terminal.id)))
            if case .failure(let error) = answer { Issue.record("connection did not answer cleanly: \(error.message)") }
            client.close()
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnsubscribeStuckBehindAPeerThatStoppedReadingDropsTheConnection() async throws {
        let rig = try await TerminalRig.make(streamStopTimeout: .milliseconds(200))
        let id = rig.terminal.id
        let transport = GatedTransport()
        rig.server.adopt(transport)
        try transport.receive(1, .hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test)))
        try transport.receive(2, .terminalSubscribe(TerminalSubscribeParams(terminalID: id, streamID: 1)))
        // Arm only once the subscribe response is out (#831): the subscriber counts from the attach, before that send, and
        // arming in between parks the read loop itself, which then never reads the unsubscribe.
        #expect(await TerminalProbe.eventually { transport.log.contains("exit:stream1") })
        // The peer stops reading: the forwarder's next send blocks.
        transport.arm()
        _ = await rig.f.terminals.write(Data("echo STUCK\n".utf8), to: id)
        #expect(await TerminalProbe.eventually { transport.armedSends >= 1 })
        try transport.receive(3, .terminalUnsubscribe(TerminalTarget(terminalID: id)))
        #expect(await TerminalProbe.eventually { transport.isCancelled })
        transport.release()
        await rig.teardown()
    }
}
