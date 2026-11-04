import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct PortsSessionTests {
    nonisolated static let host = HostID(rawValue: "h")
    static let session = SessionID(host: host, local: "s")
    static let other = SessionID(host: host, local: "other")
    static let notSubscribed = ProtocolError(code: .notSubscribed, message: "Subscribe to session:h:s first")
    private static let quick: @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .milliseconds(5)) }

    nonisolated static func server(_ port: Int) -> DiscoveredServer {
        DiscoveredServer(
            port: port, url: "http://localhost:\(port)", processName: "node", pid: Int32(port),
            source: .terminal(TerminalID(host: host, local: "t"))
        )
    }

    static func snapshot(_ ports: Int..., session: SessionID = session) -> PortsSnapshot {
        PortsSnapshot(sessionID: session, servers: ports.map(server))
    }

    private func make(_ source: FakePortsSource, topics: FakeTopics? = nil) -> PortsSession {
        PortsSession(
            session: Self.session, source: { source }, backoff: .standard, sleep: Self.quick,
            topic: topics.map { SessionTopic($0, session: Self.session) }
        )
    }

    /// Polls until `condition` holds; no deadline of its own (a loaded lane can be slow): the suite's time limit bounds it.
    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        while !condition(), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func deliversSnapshotsInOrderAndAnEmptyOneClears() async {
        let source = FakePortsSource()
        let (events, feed) = AsyncStream.makeStream(of: PortsSnapshot.self)
        source.enqueue(.stream(events))
        let session = make(source)
        #expect(session.phase == .loading)
        session.start()
        feed.yield(Self.snapshot(3000))
        await waitUntil { session.servers.map(\.port) == [3000] }
        #expect(session.phase == .live)
        feed.yield(Self.snapshot(3000, 5173))
        await waitUntil { session.servers.count == 2 }
        #expect(session.servers.map(\.port) == [3000, 5173])
        feed.yield(Self.snapshot())
        await waitUntil { session.servers.isEmpty }
        #expect(session.servers.isEmpty)
        #expect(session.phase == .live)
        feed.finish()
        await session.stop()
        #expect(source.unsubscribes == 1)
    }

    @Test func aPushForAnotherSessionIsNotDelivered() async {
        let source = FakePortsSource()
        let (events, feed) = AsyncStream.makeStream(of: PortsSnapshot.self)
        source.enqueue(.stream(events))
        let session = make(source)
        session.start()
        feed.yield(Self.snapshot(9999, session: Self.other))
        feed.yield(Self.snapshot(3000))
        await waitUntil { !session.servers.isEmpty }
        #expect(session.servers.map(\.port) == [3000])
        feed.finish()
        await session.stop()
    }

    @Test func reconnectResubscribesAndResumes() async {
        let source = FakePortsSource()
        let (first, firstFeed) = AsyncStream.makeStream(of: PortsSnapshot.self)
        let (second, secondFeed) = AsyncStream.makeStream(of: PortsSnapshot.self)
        source.enqueue(.stream(first))
        source.enqueue(.stream(second))
        let session = make(source)
        session.start()
        firstFeed.yield(Self.snapshot(3000))
        await waitUntil { session.servers.count == 1 }
        firstFeed.finish()
        secondFeed.yield(Self.snapshot(4000))
        await waitUntil { session.servers.map(\.port) == [4000] }
        #expect(source.followCalls == 2)
        #expect(session.phase == .live)
        secondFeed.finish()
        await session.stop()
    }

    @Test func aNetworkFailureBacksOffAndRetries() async {
        let source = FakePortsSource()
        source.enqueue(.networkFailure)
        let (events, feed) = AsyncStream.makeStream(of: PortsSnapshot.self)
        source.enqueue(.stream(events))
        let session = make(source)
        session.start()
        feed.yield(Self.snapshot(3000))
        await waitUntil { session.phase == .live }
        #expect(source.followCalls == 2)
        feed.finish()
        await session.stop()
    }

    @Test func aRefusedFollowMakesItUnavailableWithoutRetrying() async {
        let source = FakePortsSource()
        source.enqueue(.failure(ProtocolError(code: .invalidRequest, message: "No port discovery")))
        let session = make(source)
        session.start()
        await waitUntil { session.phase != .loading }
        #expect(session.phase == .unavailable("No port discovery"))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(source.followCalls == 1)
        await session.stop()
    }

    @Test func holdsTheTopicWhileRunningAndLeavesOnStop() async {
        let source = FakePortsSource()
        let (events, feed) = AsyncStream.makeStream(of: PortsSnapshot.self)
        source.enqueue(.stream(events))
        let topics = FakeTopics()
        topics.probe = { source.followCalls }
        let session = make(source, topics: topics)
        session.start()
        feed.yield(Self.snapshot(3000))
        await waitUntil { session.phase == .live }
        #expect(topics.calls == [.follow(Self.session)])
        #expect(topics.probed == [0])
        feed.finish()
        await session.stop()
        #expect(source.unsubscribes == 1)
        #expect(session.servers.isEmpty)
        #expect(topics.calls == [.follow(Self.session), .unfollow(Self.session)])
    }

    @Test func notSubscribedRejoinsThenRetries() async {
        let source = FakePortsSource()
        source.enqueue(.failure(Self.notSubscribed))
        let (events, feed) = AsyncStream.makeStream(of: PortsSnapshot.self)
        source.enqueue(.stream(events))
        let topics = FakeTopics()
        let session = make(source, topics: topics)
        session.start()
        feed.yield(Self.snapshot(3000))
        await waitUntil { session.phase == .live }
        #expect(source.followCalls == 2)
        #expect(topics.calls == [.follow(Self.session), .rejoin(Self.session)])
        feed.finish()
        await session.stop()
    }

    @Test func registrySharesOneSessionAndStopsOnLastRelease() async {
        let source = FakePortsSource()
        let (events, feed) = AsyncStream.makeStream(of: PortsSnapshot.self)
        source.enqueue(.stream(events))
        let registry = PortsSessionRegistry { PortsSession(session: $0, source: { source }, sleep: Self.quick) }
        let first = registry.acquire(Self.session)
        let second = registry.acquire(Self.session)
        #expect(first === second)
        feed.yield(Self.snapshot(3000))
        await waitUntil { first.phase == .live }
        #expect(source.followCalls == 1)
        registry.release(Self.session)
        await registry.settle()
        #expect(registry.useCount(of: Self.session) == 1)
        #expect(source.unsubscribes == 0)
        registry.release(Self.session)
        await registry.settle()
        #expect(registry.useCount(of: Self.session) == 0)
        #expect(source.unsubscribes == 1)
        feed.finish()
    }

    // MARK: Edge paths (#257)

    /// Records each backoff wait, then pauses briefly.
    private final class SleepLog: Sendable {
        private let delays = Mutex<[Duration]>([])
        var recorded: [Duration] { delays.withLock { $0 } }
        var sleep: @Sendable (Duration) async throws -> Void {
            { [self] delay in
                delays.withLock { $0.append(delay) }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
    }

    @MainActor private final class SourceBox {
        var source: FakePortsSource?
    }

    @Test func reconnectingKeepsThePreviousServersUntilTheNextSnapshot() async {
        let source = FakePortsSource()
        let (first, firstFeed) = AsyncStream.makeStream(of: PortsSnapshot.self)
        let (second, secondFeed) = AsyncStream.makeStream(of: PortsSnapshot.self)
        source.enqueue(.stream(first))
        source.enqueue(.stream(second))
        // The backoff wait never ends by itself, so `.reconnecting` stays observable.
        let session = PortsSession(session: Self.session, source: { source }, sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        session.start()
        firstFeed.yield(Self.snapshot(3000))
        await waitUntil { session.phase == .live }
        firstFeed.finish()
        await waitUntil { session.phase == .reconnecting }
        #expect(session.phase == .reconnecting)
        #expect(session.servers.map(\.port) == [3000])
        secondFeed.finish()
        await session.stop()
    }

    @Test(arguments: [ProtocolError.Code.notFound, .invalidRequest])
    func aRefusedResubscribeClearsTheServers(code: ProtocolError.Code) async {
        let source = FakePortsSource()
        let (first, firstFeed) = AsyncStream.makeStream(of: PortsSnapshot.self)
        source.enqueue(.stream(first))
        source.enqueue(.failure(ProtocolError(code: code, message: "gone")))
        let session = make(source)
        session.start()
        firstFeed.yield(Self.snapshot(3000))
        await waitUntil { session.phase == .live }
        #expect(session.servers.map(\.port) == [3000])
        firstFeed.finish()
        await waitUntil { session.phase != .live && session.phase != .reconnecting }
        #expect(session.phase == .unavailable("gone"))
        #expect(session.servers.isEmpty)
        await session.stop()
    }

    @Test func streamsEndingWithNoSnapshotStopResettingTheBackoffAfterTheCap() async {
        let source = FakePortsSource()
        for _ in 0 ..< 5 {
            let (events, feed) = AsyncStream.makeStream(of: PortsSnapshot.self)
            feed.finish()
            source.enqueue(.stream(events))
        }
        let log = SleepLog()
        let session = PortsSession(session: Self.session, source: { source }, sleep: log.sleep)
        session.start()
        await waitUntil { log.recorded.count >= 5 }
        await session.stop()
        // The first `maxQuietResubscribes` accepted-but-quiet streams reset the attempt; later ones keep growing it.
        #expect(Array(log.recorded.prefix(5)) == [.milliseconds(500), .milliseconds(500), .milliseconds(500), .seconds(1), .seconds(2)])
    }

    @Test func stopBeforeStartDoesNothing() async {
        let source = FakePortsSource()
        let topics = FakeTopics()
        let session = make(source, topics: topics)
        await session.stop()
        #expect(source.unsubscribes == 0)
        #expect(source.followCalls == 0)
        #expect(topics.calls.isEmpty)
        #expect(session.phase == .loading)
    }

    @Test func noConnectionBacksOffThenFollowsOnceASourceAppears() async {
        let source = FakePortsSource()
        let (events, feed) = AsyncStream.makeStream(of: PortsSnapshot.self)
        source.enqueue(.stream(events))
        let box = SourceBox()
        let log = SleepLog()
        let session = PortsSession(session: Self.session, source: { box.source }, sleep: log.sleep)
        session.start()
        await waitUntil { session.phase == .reconnecting }
        #expect(session.phase == .reconnecting)
        #expect(source.followCalls == 0)
        // The phase flips before the back-off sleep is requested: wait for the log instead of racing it under load.
        await waitUntil { !log.recorded.isEmpty }
        #expect(log.recorded.first == .milliseconds(500))
        box.source = source
        feed.yield(Self.snapshot(3000))
        await waitUntil { session.phase == .live }
        #expect(session.servers.map(\.port) == [3000])
        #expect(source.followCalls == 1)
        feed.finish()
        await session.stop()
    }

}
