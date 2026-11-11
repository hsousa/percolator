import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `ports.subscribe`/`ports.unsubscribe` over a server whose port discovery is `HeldPorts` (#257).
@Suite(.timeLimit(.minutes(1))) struct DaemonPortsServerTests {
    static let session = SessionID(host: HostID(rawValue: "t"), local: "s")
    static let target = SessionTarget(sessionID: session)

    private static func start(_ ports: HeldPorts) async throws -> (TempDir, DaemonServer) {
        let temp = try TempDir()
        let server = DaemonServer(
            socketPath: temp.url.appending(path: "d.sock"), handler: GatedHandler(), hub: EventHub(), ports: ports,
            streamStopTimeout: .milliseconds(200)
        )
        try await server.start()
        return (temp, server)
    }

    @Test(.timeLimit(.minutes(1)))
    func subscribeAnswersAcceptedPushesTheSnapshotThenChangesUntilUnsubscribed() async throws {
        let ports = HeldPorts()
        await ports.setInitial([HeldPorts.server(port: 3000)], for: Self.session)
        let (temp, server) = try await Self.start(ports)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }

        try await client.send(1, .portsSubscribe(Self.target))
        guard case .response(1, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        guard case .ports(let first)? = try await client.next() else { Issue.record("expected the initial snapshot"); return }
        #expect(first.sessionID == Self.session)
        #expect(first.servers.map(\.port) == [3000])

        await ports.push(PortsSnapshot(sessionID: Self.session, servers: [HeldPorts.server(port: 3000), HeldPorts.server(port: 5173)]))
        guard case .ports(let changed)? = try await client.next() else { Issue.record("expected a push"); return }
        #expect(changed.servers.map(\.port) == [3000, 5173])

        try await client.send(2, .portsUnsubscribe(Self.target))
        guard case .response(2, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        #expect(await portsEventually { await ports.allReleased })
        await ports.push(PortsSnapshot(sessionID: Self.session, servers: []))
        try await client.send(3, .projectAdd(ProjectAddParams(path: "/p")))
        guard case .response(3, .project(_))? = try await client.next() else { Issue.record("expected no push after the answer"); return }
    }

    /// A session with nothing listening still gets its (empty) snapshot, so the client knows the list is current.
    @Test(.timeLimit(.minutes(1)))
    func anEmptySessionStillGetsItsSnapshot() async throws {
        let ports = HeldPorts()
        let (temp, server) = try await Self.start(ports)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }

        try await client.send(1, .portsSubscribe(Self.target))
        guard case .response(1, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        guard case .ports(let snapshot)? = try await client.next() else { Issue.record("expected the initial snapshot"); return }
        #expect(snapshot.servers.isEmpty)
    }

    /// A second subscribe for the same session replaces the first: the old subscription is released, only the new one pushes.
    @Test(.timeLimit(.minutes(1)))
    func aSecondSubscribeReplacesTheFirst() async throws {
        let ports = HeldPorts()
        let (temp, server) = try await Self.start(ports)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }

        try await client.send(1, .portsSubscribe(Self.target))
        guard case .response(1, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        guard case .ports? = try await client.next() else { Issue.record("expected the initial snapshot"); return }
        try await client.send(2, .portsSubscribe(Self.target))
        guard case .response(2, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        guard case .ports? = try await client.next() else { Issue.record("expected the new initial snapshot"); return }
        let first = try #require(await ports.handedOut.first)
        #expect(await portsEventually { await ports.unsubscribed.contains(first) })
        #expect(await ports.calls == 2)

        await ports.push(PortsSnapshot(sessionID: Self.session, servers: [HeldPorts.server(port: 8080)]))
        guard case .ports(let change)? = try await client.next() else { Issue.record("expected one push"); return }
        #expect(change.servers.map(\.port) == [8080])
        try await client.send(3, .projectAdd(ProjectAddParams(path: "/p")))
        guard case .response(3, .project(_))? = try await client.next() else { Issue.record("expected no second push"); return }
    }

    /// A subscribe replaced while it waits on the first scan answers with a failure and gives its subscription back.
    @Test(.timeLimit(.minutes(1)))
    func aReplacedSubscribeFailsReleasesAndTheNewOneTakesOver() async throws {
        let ports = HeldPorts()
        await ports.hold()
        let (temp, server) = try await Self.start(ports)
        defer { temp.remove() }
        defer { await server.stop() }
        defer { await ports.release() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }

        try await client.send(1, .portsSubscribe(Self.target))
        await ports.waitForCalls(1)
        try await client.send(2, .portsSubscribe(Self.target))
        // The read loop is in order: once 3 is answered, 2 has cancelled 1.
        try await client.send(3, .projectAdd(ProjectAddParams(path: "/p")))
        guard case .response(3, .project(_))? = try await client.next() else { Issue.record("expected the next request's answer"); return }
        await ports.release()
        guard case .response(1, .failure(_))? = try await client.next() else { Issue.record("expected the replaced subscribe to fail"); return }
        guard case .response(2, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        guard case .ports? = try await client.next() else { Issue.record("expected the initial snapshot"); return }
        let first = try #require(await ports.handedOut.first)
        #expect(await portsEventually { await ports.unsubscribed.contains(first) })
    }

    /// Unsubscribing a session never subscribed on this connection is still answered, with nothing to stop.
    @Test(.timeLimit(.minutes(1)))
    func unsubscribeWithoutASubscribeIsAccepted() async throws {
        let ports = HeldPorts()
        let (temp, server) = try await Self.start(ports)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }

        try await client.send(1, .portsUnsubscribe(Self.target))
        guard case .response(1, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        #expect(await ports.calls == 0)
        #expect(await ports.unsubscribed.isEmpty)
    }

    /// The service ending the stream by itself gives the subscription back; nothing more is pushed.
    @Test(.timeLimit(.minutes(1)))
    func aStreamTheServiceEndsIsReleasedAndPushesNothingMore() async throws {
        let ports = HeldPorts()
        let (temp, server) = try await Self.start(ports)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }

        try await client.send(1, .portsSubscribe(Self.target))
        guard case .response(1, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        guard case .ports? = try await client.next() else { Issue.record("expected the initial snapshot"); return }
        let first = try #require(await ports.handedOut.first)

        await ports.finishStreams(of: Self.session)
        #expect(await portsEventually { await ports.unsubscribed.contains(first) })
        await ports.push(PortsSnapshot(sessionID: Self.session, servers: [HeldPorts.server(port: 8080)]))
        try await client.send(2, .projectAdd(ProjectAddParams(path: "/p")))
        guard case .response(2, .project(_))? = try await client.next() else { Issue.record("expected no push after the stream ended"); return }
    }

    @Test(.timeLimit(.minutes(1)))
    func closingTheConnectionReleasesTheSubscription() async throws {
        let ports = HeldPorts()
        let (temp, server) = try await Self.start(ports)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        try await client.send(1, .portsSubscribe(Self.target))
        guard case .response(1, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        client.connection.cancel()
        #expect(await portsEventually { await ports.allReleased })
    }

    @Test(.timeLimit(.minutes(1)))
    func withoutPortDiscoverySubscribeIsRefused() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let server = DaemonServer(socketPath: temp.url.appending(path: "d.sock"), handler: GatedHandler(), hub: EventHub())
        try await server.start()
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }
        try await client.send(1, .portsSubscribe(Self.target))
        guard case .response(1, .failure(let error))? = try await client.next() else { Issue.record("expected a failure"); return }
        #expect(error.code == .invalidRequest)
    }
}

private func portsEventually(timeout: Duration = .seconds(5), _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        do { try await Task.sleep(for: .milliseconds(20)) } catch { break }
    }
    return await condition()
}
