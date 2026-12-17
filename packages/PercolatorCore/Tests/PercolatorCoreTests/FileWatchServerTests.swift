import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `files.watch`/`files.unwatch` (#474) over a server whose files are `HeldFiles`.
@Suite(.timeLimit(.minutes(1))) struct FileWatchServerTests {
    static let session = SessionID(host: HostID(rawValue: "t"), local: "s")

    private static func params(_ path: String) -> FilePathParams { FilePathParams(sessionID: session, path: path) }

    private static func start(_ files: HeldFiles) async throws -> (TempDir, DaemonServer) {
        let temp = try TempDir()
        let server = DaemonServer(
            socketPath: temp.url.appending(path: "d.sock"), handler: GatedHandler(), hub: EventHub(), files: files,
            streamStopTimeout: .milliseconds(200)
        )
        try await server.start()
        return (temp, server)
    }

    @Test func aWatchPushesItsPathsChangesUntilUnwatched() async throws {
        let files = HeldFiles()
        let (temp, server) = try await Self.start(files)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }

        try await client.send(1, .filesWatch(Self.params("/tmp/a.md")))
        guard case .response(1, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        await files.change("/tmp/a.md", .modified)
        guard case .fileChanged(let change)? = try await client.next() else { Issue.record("expected a push"); return }
        #expect(change == FileChanged(sessionID: Self.session, path: "/tmp/a.md", change: .modified))

        try await client.send(2, .filesUnwatch(Self.params("/tmp/a.md")))
        guard case .response(2, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        #expect(await pollUntil { await files.watchesEnded == 1 })
        await files.change("/tmp/a.md", .deleted)
        try await client.send(3, .projectAdd(ProjectAddParams(path: "/p")))
        guard case .response(3, .project(_))? = try await client.next() else { Issue.record("expected no push after the answer"); return }
    }

    @Test func aSecondWatchOfThePathReplacesTheFirst() async throws {
        let files = HeldFiles()
        let (temp, server) = try await Self.start(files)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }

        try await client.send(1, .filesWatch(Self.params("a.md")))
        guard case .response(1, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        try await client.send(2, .filesWatch(Self.params("a.md")))
        guard case .response(2, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        #expect(await pollUntil { await files.watchesEnded == 1 })
        await files.change("a.md", .created)
        guard case .fileChanged(let change)? = try await client.next() else { Issue.record("expected one push"); return }
        #expect(change.change == .created)
        try await client.send(3, .projectAdd(ProjectAddParams(path: "/p")))
        guard case .response(3, .project(_))? = try await client.next() else { Issue.record("expected no second push"); return }
    }

    @Test func aConnectionFollowsAtMostTheLimitAndAnUnwatchFreesASlot() async throws {
        let files = HeldFiles()
        let (temp, server) = try await Self.start(files)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }

        for index in 0 ..< FileWatchLimits.maxPerConnection {
            try await client.send(UInt64(index), .filesWatch(Self.params("f\(index)")))
            guard case .response(_, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        }
        try await client.send(100, .filesWatch(Self.params("one-too-many")))
        guard case .response(100, .failure(let error))? = try await client.next() else { Issue.record("expected a refusal"); return }
        #expect(error.code == .invalidRequest)
        // Re-watching a followed path replaces, so it isn't over the limit.
        try await client.send(101, .filesWatch(Self.params("f0")))
        guard case .response(101, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        try await client.send(102, .filesUnwatch(Self.params("f1")))
        guard case .response(102, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        try await client.send(103, .filesWatch(Self.params("one-more")))
        guard case .response(103, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
    }

    /// A refused (or ended) watch follows nothing, so it never counts toward the limit, unwatched or not.
    @Test func refusedWatchesDontCountTowardTheLimit() async throws {
        let files = HeldFiles()
        await files.fail(with: ProtocolError(code: .outsideWorkspace, message: "x"))
        let (temp, server) = try await Self.start(files)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }
        for index in 0 ... FileWatchLimits.maxPerConnection {
            try await client.send(UInt64(index), .filesWatch(Self.params("refused\(index)")))
            guard case .response(_, .failure(let error))? = try await client.next(), error.code == .outsideWorkspace else {
                Issue.record("expected the service's refusal, not the limit")
                return
            }
        }
        await files.fail(with: nil)
        try await client.send(100, .filesWatch(Self.params("a.md")))
        guard case .response(100, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
    }

    @Test func aRefusedWatchAnswersTheServicesError() async throws {
        let files = HeldFiles()
        await files.fail(with: ProtocolError(code: .outsideWorkspace, message: "x"))
        let (temp, server) = try await Self.start(files)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }
        try await client.send(1, .filesWatch(Self.params("/etc/passwd")))
        guard case .response(1, .failure(let error))? = try await client.next() else { Issue.record("expected a refusal"); return }
        #expect(error.code == .outsideWorkspace)
    }

    /// Each watch of a key cancels the one before: the first is cancelled inside the service's `watch`, the second while it
    /// still waits for the first; both answer a failure, only the last is accepted.
    @Test func watchesReplacedBeforeTheyAnswerFailAndTheLastTakesOver() async throws {
        let files = HeldFiles()
        await files.hold()
        let (temp, server) = try await Self.start(files)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }

        try await client.send(1, .filesWatch(Self.params("a.md")))
        await files.waitForWatches(1)
        try await client.send(2, .filesWatch(Self.params("a.md")))
        try await client.send(3, .filesWatch(Self.params("a.md")))
        // A request after the three: once answered, the read loop has started all three watches.
        try await client.send(4, .projectAdd(ProjectAddParams(path: "/p")))
        var answers: [UInt64: Response] = [:]
        while answers[4] == nil {
            guard case .response(let id, let response)? = try await client.next() else { Issue.record("expected answers"); return }
            answers[id] = response
        }
        await files.release()
        while answers.count < 4 {
            guard case .response(let id, let response)? = try await client.next() else { Issue.record("expected answers"); return }
            answers[id] = response
        }
        guard case .failure? = answers[1], case .failure? = answers[2] else { Issue.record("expected the replaced watches to fail"); return }
        #expect(answers[3] == .accepted)
        await files.change("a.md", .modified)
        guard case .fileChanged(let change)? = try await client.next() else { Issue.record("expected one push"); return }
        #expect(change.change == .modified)
    }

    @Test func aServerWithoutFilesRefusesAWatch() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let server = DaemonServer(socketPath: temp.url.appending(path: "d.sock"), handler: GatedHandler(), hub: EventHub())
        try await server.start()
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }
        try await client.send(1, .filesWatch(Self.params("a.md")))
        guard case .response(1, .failure(let error))? = try await client.next() else { Issue.record("expected a refusal"); return }
        #expect(error.code == .invalidRequest)
    }

    /// A `FilesServing` with only the #226 requests: ranged reads and watches are refused.
    private struct BareFiles: FilesServing {
        func list(_ session: SessionID, path: String) async throws -> FileListing { FileListing(entries: []) }
        func read(_ session: SessionID, path: String) async throws -> FileContent { .binary(size: 0) }
        func search(_ session: SessionID, query: String) async throws -> FileSearchResult { FileSearchResult(paths: [], truncated: false) }
        func subscribe(_ session: SessionID) async throws -> AsyncStream<FilesChanged> { AsyncStream { $0.finish() } }
    }

    @Test func aServiceWithoutRangesOrWatchesRefusesThem() async {
        let files = BareFiles()
        await #expect(throws: ProtocolError.self) { try await files.readRange(Self.session, path: "a", offset: 0, length: 1) }
        await #expect(throws: ProtocolError.self) { _ = try await files.watch(Self.session, path: "a") }
        await #expect(throws: ProtocolError.self) { _ = try await files.previewPath(Self.session, path: "a", touchedByCaller: true) }
        await #expect(throws: ProtocolError.self) { _ = try await files.readableURL(Self.session, path: "a") }
    }

    @Test func closingTheConnectionEndsItsWatches() async throws {
        let files = HeldFiles()
        let (temp, server) = try await Self.start(files)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        try await client.send(1, .filesWatch(Self.params("a.md")))
        guard case .response(1, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        client.connection.cancel()
        #expect(await pollUntil { await files.watchesEnded == 1 })
    }
}
