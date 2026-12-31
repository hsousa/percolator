import Foundation
import Synchronization
import Testing
import PercolatorProtocol
import PercolatorClient
@testable import PercolatorCore

/// Answers hello, holds `session.archive` until released, and answers everything else immediately.
actor GatedHandler: RequestHandling {
    private var entered: CheckedContinuation<Void, Never>?
    private var release: CheckedContinuation<Void, Never>?
    private var isInside = false

    nonisolated func handle(_ request: Request) async -> Response {
        let project = Project(id: ProjectID(host: HostID(rawValue: "t"), local: "p"), name: "p", path: "/p", isGitRepository: false)
        switch request {
        case .hello:
            return .welcome(Welcome(protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: HostID(rawValue: "t"), snapshot: Snapshot(projects: [], sessions: []), seq: 0))
        case .sessionArchive:
            await hold()
            return .failure(ProtocolError(code: .notFound, message: "released"))
        default:
            return .project(project)
        }
    }

    private var isOpen = false

    private func hold() async {
        isInside = true
        entered?.resume()
        entered = nil
        if isOpen { return }
        await withCheckedContinuation { release = $0 }
    }

    /// Returns once a request is held, or once the caller is cancelled (#496).
    func waitUntilInside() async {
        if isInside { return }
        await withTaskCancellationHandler {
            await withCheckedContinuation { entered = $0 }
        } onCancel: {
            Task { await self.wakeEntered() }
        }
    }

    private func wakeEntered() {
        entered?.resume()
        entered = nil
    }

    /// Releases the held request and lets any later one through. Tests open it in a `defer` too: `DaemonServer.stop`
    /// waits for in-flight requests, so a test cancelled before its own `open()` would wait in `stop` forever (#618).
    func open() {
        isOpen = true
        release?.resume()
        release = nil
    }
}

/// Publishes an event during hello, as a real handler's snapshot-taking might race with one.
struct PublishingHelloHandler: RequestHandling {
    let hub: EventHub

    func handle(_ request: Request) async -> Response {
        let host = HostID(rawValue: "t")
        let project = Project(id: ProjectID(host: host, local: "p"), name: "p", path: "/p", isGitRepository: false)
        guard case .hello = request else { return .project(project) }
        // Published after the server subscribed, and reflected in the snapshot's watermark.
        hub.publish(.projectUpserted(project))
        return .welcome(Welcome(protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: host, snapshot: Snapshot(projects: [project], sessions: []), seq: hub.lastSeq))
    }
}

/// Records which connection each request came from, and which connections ended.
actor ConnectionRecorder: RequestHandling {
    private(set) var requests: [UUID] = []
    private(set) var ended: [UUID] = []

    nonisolated func handle(_ request: Request) async -> Response {
        guard case .hello = request else { return .accepted }
        return .welcome(Welcome(protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: HostID(rawValue: "t"), snapshot: Snapshot(projects: [], sessions: []), seq: 0))
    }

    func handle(_ request: Request, connection: UUID) async -> Response {
        requests.append(connection)
        return await handle(request)
    }

    func connectionEnded(_ connection: UUID) {
        ended.append(connection)
    }
}

@Suite(.timeLimit(.minutes(1))) struct DaemonServerTests {

    @Test(.timeLimit(.minutes(1)))
    func requestsCarryTheirConnectionAndItsEndIsReported() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let socket = temp.url.appending(path: "d.sock")
        let recorder = ConnectionRecorder()
        let server = DaemonServer(socketPath: socket, handler: recorder, hub: EventHub())
        try await server.start()
        defer { await server.stop() }

        let (first, _) = try await DaemonClient.connect(socketPath: socket, clientKind: .test)
        let (second, _) = try await DaemonClient.connect(socketPath: socket, clientKind: .test)
        defer { Task { await second.close() } }
        _ = try await first.request(.accountList)
        _ = try await first.request(.accountList)
        _ = try await second.request(.accountList)
        let requests = await recorder.requests
        try #require(requests.count == 3)
        #expect(requests[0] == requests[1])
        #expect(requests[0] != requests[2])
        #expect(await recorder.ended.isEmpty)

        await first.close()
        _ = await waitFor { await !recorder.ended.isEmpty }
        #expect(await recorder.ended == [requests[0]])
    }
    /// #1707: whose click it was, and nobody else.
    @Test func anEventForOneConnectionReachesItAlone() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let socket = temp.url.appending(path: "d.sock")
        let (recorder, hub) = (ConnectionRecorder(), EventHub())
        let server = DaemonServer(socketPath: socket, handler: recorder, hub: hub)
        try await server.start()
        defer { await server.stop() }
        let (first, _) = try await DaemonClient.connect(socketPath: socket, clientKind: .test)
        let (second, _) = try await DaemonClient.connect(socketPath: socket, clientKind: .test)
        defer { Task { await first.close(); await second.close() } }
        _ = try await second.request(.accountList)
        let connection = try #require(await recorder.requests.first)

        let project = Project(id: ProjectID(host: HostID(rawValue: "t"), local: "q"), name: "q", path: "/q", isGitRepository: false)
        hub.publish(.projectUpserted(project), only: connection)
        hub.publish(.daemonStopping(DaemonStopping(restart: false)))
        var (toFirst, toSecond) = (first.events.makeAsyncIterator(), second.events.makeAsyncIterator())
        #expect(await toFirst.next()?.event == .daemonStopping(DaemonStopping(restart: false)))
        #expect(await toSecond.next()?.event == .projectUpserted(project))
        #expect(await toSecond.next()?.event == .daemonStopping(DaemonStopping(restart: false)))
    }

    @Test(.timeLimit(.minutes(1)))
    func eventsAtOrBelowTheWelcomeWatermarkAreNotForwarded() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let socket = temp.url.appending(path: "d.sock")
        let hub = EventHub()
        let server = DaemonServer(socketPath: socket, handler: PublishingHelloHandler(hub: hub), hub: hub)
        try await server.start()
        defer { await server.stop() }

        let (client, welcome) = try await DaemonClient.connect(socketPath: socket, clientKind: .test)
        defer { Task { await client.close() } }
        #expect(welcome.seq == 1)
        let project = Project(id: ProjectID(host: HostID(rawValue: "t"), local: "q"), name: "q", path: "/q", isGitRepository: false)
        hub.publish(.projectUpserted(project))

        var iterator = client.events.makeAsyncIterator()
        let first = await iterator.next()
        #expect(first?.seq == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func slowRequestDoesNotBlockOthers() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let socket = temp.url.appending(path: "d.sock")
        let handler = GatedHandler()
        let server = DaemonServer(socketPath: socket, handler: handler, hub: EventHub())
        try await server.start()
        defer { await server.stop() }
        defer { await handler.open() }

        let (client, _) = try await DaemonClient.connect(socketPath: socket, clientKind: .test)
        defer { Task { await client.close() } }
        let archive = SessionArchiveParams(sessionID: SessionID(host: HostID(rawValue: "t"), local: "s"), removeWorktree: false, force: false)
        let slow = Task { try await client.request(.sessionArchive(archive)) }
        await handler.waitUntilInside()

        guard case .project = try await client.request(.projectAdd(ProjectAddParams(path: "/p"))) else {
            Issue.record("expected project"); return
        }
        await handler.open()
        guard case .failure(let error)? = try await untilCancelled(slow) else {
            Issue.record("expected failure"); return
        }
        #expect(error.message == "released")
    }

    @Test(.timeLimit(.minutes(1)))
    func stopWaitsForInFlightRequests() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let socket = temp.url.appending(path: "d.sock")
        let handler = GatedHandler()
        let server = DaemonServer(socketPath: socket, handler: handler, hub: EventHub())
        try await server.start()
        defer { await handler.open() }

        let (client, _) = try await DaemonClient.connect(socketPath: socket, clientKind: .test)
        defer { Task { await client.close() } }
        let archive = SessionArchiveParams(sessionID: SessionID(host: HostID(rawValue: "t"), local: "s"), removeWorktree: false, force: false)
        let slow = Task { try? await client.request(.sessionArchive(archive)) }
        await handler.waitUntilInside()

        let stopped = Mutex(false)
        let stopping = Task {
            await server.stop()
            stopped.withLock { $0 = true }
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(!stopped.withLock { $0 })
        await handler.open()
        _ = await untilCancelled(stopping)
        #expect(stopped.withLock { $0 })
        _ = await untilCancelled(slow)
    }

    /// Another daemon may own the path by the time a never-started or already-stopped server stops.
    @Test(.timeLimit(.minutes(1)))
    func stopLeavesASocketPathItNeverBoundAlone() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let socket = temp.url.appending(path: "d.sock")
        try Data("foreign".utf8).write(to: socket)

        let unstarted = DaemonServer(socketPath: socket, handler: ConnectionRecorder(), hub: EventHub())
        await unstarted.stop()
        #expect(FileManager.default.fileExists(atPath: socket.path))

        let other = temp.url.appending(path: "e.sock")
        let started = DaemonServer(socketPath: other, handler: ConnectionRecorder(), hub: EventHub())
        try await started.start()
        await started.stop()
        #expect(!FileManager.default.fileExists(atPath: other.path))
        try Data("foreign".utf8).write(to: other)
        await started.stop()
        #expect(FileManager.default.fileExists(atPath: other.path))
    }
}
