import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `files.subscribe`/`files.unsubscribe` over a server whose files are `HeldFiles`.
@Suite(.timeLimit(.minutes(1))) struct FilesStreamServerTests {
    static let session = SessionID(host: HostID(rawValue: "t"), local: "s")
    static let target = SessionTarget(sessionID: session)

    private static func start(_ files: HeldFiles) async throws -> (TempDir, DaemonServer) {
        let temp = try TempDir()
        let server = DaemonServer(
            socketPath: temp.url.appending(path: "d.sock"), handler: GatedHandler(), hub: EventHub(), files: files,
            streamStopTimeout: .milliseconds(200)
        )
        try await server.start()
        return (temp, server)
    }

    @Test(.timeLimit(.minutes(1)))
    func subscribeAnswersAcceptedThenPushesUntilUnsubscribed() async throws {
        let files = HeldFiles()
        let (temp, server) = try await Self.start(files)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }

        try await client.send(1, .filesSubscribe(Self.target))
        guard case .response(1, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        await files.push(FilesChanged(sessionID: Self.session, dirs: ["Sources"]))
        guard case .filesChanged(let change)? = try await client.next() else { Issue.record("expected a push"); return }
        #expect(change.dirs == ["Sources"])
        await files.push(FilesChanged(sessionID: Self.session, dirs: [], overflow: true))
        guard case .filesChanged(let overflow)? = try await client.next() else { Issue.record("expected a push"); return }
        #expect(overflow.overflow == true)

        try await client.send(2, .filesUnsubscribe(Self.target))
        guard case .response(2, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        #expect(await filesEventually { await files.ended == 1 })
        await files.push(FilesChanged(sessionID: Self.session, dirs: [""]))
        try await client.send(3, .projectAdd(ProjectAddParams(path: "/p")))
        guard case .response(3, .project(_))? = try await client.next() else { Issue.record("expected no push after the answer"); return }
    }

    /// A second subscribe for the same session replaces the first (decision: replaced, not idempotent): the old stream
    /// ends, only the new one pushes.
    @Test(.timeLimit(.minutes(1)))
    func aSecondSubscribeReplacesTheFirstStream() async throws {
        let files = HeldFiles()
        let (temp, server) = try await Self.start(files)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }

        try await client.send(1, .filesSubscribe(Self.target))
        guard case .response(1, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        try await client.send(2, .filesSubscribe(Self.target))
        guard case .response(2, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        #expect(await filesEventually { await files.ended == 1 })
        await files.push(FilesChanged(sessionID: Self.session, dirs: ["a"]))
        guard case .filesChanged(let change)? = try await client.next() else { Issue.record("expected one push"); return }
        #expect(change.dirs == ["a"])
        try await client.send(3, .projectAdd(ProjectAddParams(path: "/p")))
        guard case .response(3, .project(_))? = try await client.next() else { Issue.record("expected no second push"); return }
    }

    @Test(.timeLimit(.minutes(1)))
    func aReplacedSubscribeFailsAndTheNewOneTakesOver() async throws {
        let files = HeldFiles()
        await files.hold()
        let (temp, server) = try await Self.start(files)
        defer { temp.remove() }
        defer { await server.stop() }
        defer { await files.release() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }

        try await client.send(1, .filesSubscribe(Self.target))
        await files.waitForCalls(1)
        try await client.send(2, .filesSubscribe(Self.target))
        // The read loop is in order: once 3 is answered, 2 has cancelled 1.
        try await client.send(3, .projectAdd(ProjectAddParams(path: "/p")))
        guard case .response(3, .project(_))? = try await client.next() else { Issue.record("expected the next request's answer"); return }
        await files.release()
        guard case .response(1, .failure(_))? = try await client.next() else { Issue.record("expected the replaced subscribe to fail"); return }
        guard case .response(2, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        #expect(await filesEventually { await files.ended == 1 })
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusedSubscribeIsAnsweredAndTheConnectionStays() async throws {
        let files = HeldFiles()
        await files.fail(with: ProtocolError(code: .notFound, message: "No such session"))
        let (temp, server) = try await Self.start(files)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }

        try await client.send(1, .filesSubscribe(Self.target))
        guard case .response(1, .failure(let error))? = try await client.next() else { Issue.record("expected a failure"); return }
        #expect(error.code == .notFound)
        try await client.send(2, .projectAdd(ProjectAddParams(path: "/p")))
        guard case .response(2, .project(_))? = try await client.next() else { Issue.record("expected the connection to stay"); return }
    }

    /// The service ending the stream (archive, shutdown) stops pushes without dropping the connection.
    @Test(.timeLimit(.minutes(1)))
    func aStreamTheServiceEndsKeepsTheConnection() async throws {
        let files = HeldFiles()
        let (temp, server) = try await Self.start(files)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }

        try await client.send(1, .filesSubscribe(Self.target))
        guard case .response(1, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        await files.finishAll()
        #expect(await filesEventually { await files.ended == 1 })
        try await client.send(2, .projectAdd(ProjectAddParams(path: "/p")))
        guard case .response(2, .project(_))? = try await client.next() else { Issue.record("expected the connection to stay"); return }
    }

    @Test(.timeLimit(.minutes(1)))
    func closingTheConnectionEndsItsStreams() async throws {
        let files = HeldFiles()
        let (temp, server) = try await Self.start(files)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        try await client.send(1, .filesSubscribe(Self.target))
        guard case .response(1, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        client.connection.cancel()
        #expect(await filesEventually { await files.ended == 1 })
    }

    @Test(.timeLimit(.minutes(1)))
    func withoutAFileServiceSubscribeIsRefused() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let server = DaemonServer(socketPath: temp.url.appending(path: "d.sock"), handler: GatedHandler(), hub: EventHub())
        try await server.start()
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }
        try await client.send(1, .filesSubscribe(Self.target))
        guard case .response(1, .failure(let error))? = try await client.next() else { Issue.record("expected a failure"); return }
        #expect(error.code == .invalidRequest)
    }
}

private func filesEventually(timeout: Duration = .seconds(5), _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        do { try await Task.sleep(for: .milliseconds(20)) } catch { break }
    }
    return await condition()
}
