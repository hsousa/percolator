import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `diff.subscribe`/`diff.unsubscribe` over a server whose diffs are `HeldDiffs`, so the first `git diff` can be slow.
@Suite(.timeLimit(.minutes(1))) struct DiffStreamServerTests {
    static let session = SessionID(host: HostID(rawValue: "t"), local: "s")
    static let target = SessionTarget(sessionID: session)

    private static func start(_ diffs: HeldDiffs, streamStopTimeout: Duration = .milliseconds(200)) async throws -> (TempDir, DaemonServer) {
        let temp = try TempDir()
        let server = DaemonServer(
            socketPath: temp.url.appending(path: "d.sock"), handler: GatedHandler(), hub: EventHub(),
            conversations: nil, diffs: diffs, streamStopTimeout: streamStopTimeout
        )
        try await server.start()
        return (temp, server)
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnsubscribeDuringASlowFirstDiffNeitherStallsNorDropsTheConnection() async throws {
        let diffs = HeldDiffs()
        await diffs.hold()
        let (temp, server) = try await Self.start(diffs)
        defer { temp.remove() }
        defer { await server.stop() }
        defer { await diffs.release() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }

        try await client.send(1, .diffSubscribe(Self.target))
        await diffs.waitForCalls(1)
        try await client.send(2, .diffUnsubscribe(Self.target))
        try await client.send(3, .projectAdd(ProjectAddParams(path: "/p")))
        // The read loop keeps going while git runs: the next request is answered before the unsubscribe.
        guard case .response(3, .project(_))? = try await client.next() else { Issue.record("expected the next request's answer"); return }
        // Well past the stop timeout while git still runs: the connection stays.
        try await Task.sleep(for: .milliseconds(600))
        await diffs.release()

        // The cancelled subscribe answers without a summary and lets go of its stream; then the unsubscribe answers.
        guard case .response(1, .failure(_))? = try await client.next() else { Issue.record("expected the subscribe to fail"); return }
        guard case .response(2, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        #expect(await eventually { await diffs.ended == 1 })
        try await client.send(4, .projectAdd(ProjectAddParams(path: "/p")))
        guard case .response(4, .project(_))? = try await client.next() else { Issue.record("expected the connection to stay"); return }
    }

    @Test(.timeLimit(.minutes(1)))
    func aSubscribeReplacedDuringItsFirstDiffNeverAnswersWithASummary() async throws {
        let diffs = HeldDiffs()
        await diffs.hold()
        let (temp, server) = try await Self.start(diffs)
        defer { temp.remove() }
        defer { await server.stop() }
        defer { await diffs.release() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }

        try await client.send(1, .diffSubscribe(Self.target))
        await diffs.waitForCalls(1)
        try await client.send(2, .diffSubscribe(Self.target))
        try await Task.sleep(for: .milliseconds(600))
        await diffs.release()

        guard case .response(1, .failure(_))? = try await client.next() else { Issue.record("expected the replaced subscribe to fail"); return }
        guard case .response(2, .diffSummary(let summary))? = try await client.next() else { Issue.record("expected the summary"); return }
        #expect(summary.sessionID == Self.session)
        #expect(await eventually { await diffs.ended == 1 })
        // Only the live subscription pushes.
        await diffs.push(HeldDiffs.summary(Self.session, revision: 2))
        guard case .diff(let pushed)? = try await client.next() else { Issue.record("expected one push"); return }
        #expect(pushed.revision == 2)
        try await client.send(3, .projectAdd(ProjectAddParams(path: "/p")))
        guard case .response(3, .project(_))? = try await client.next() else { Issue.record("expected no second push"); return }
    }
}

private func eventually(timeout: Duration = .seconds(60), _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        do { try await Task.sleep(for: .milliseconds(20)) } catch { break }
    }
    return await condition()
}
