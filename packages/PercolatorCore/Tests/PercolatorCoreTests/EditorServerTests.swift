import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

private final class SentFrames: FrameTransport, Sendable {
    private let state = Mutex((count: 0, cancelled: false))
    let frames = AsyncThrowingStream<Frame, any Error> { _ in }
    var count: Int { state.withLock { $0.count } }
    var cancelled: Bool { state.withLock { $0.cancelled } }
    func start() async throws {}
    func send(_ frame: Frame) async throws { state.withLock { $0.count += 1 } }
    func cancel() { state.withLock { $0.cancelled = true } }
}

/// `editor.*` over the server (#1168, ADR 0038): holds per connection, pushes to every holder, release on disconnect.
@Suite(.timeLimit(.minutes(1))) struct EditorServerTests {
    struct Rig {
        let f: ManagerFixture
        let files: FileService
        let server: DaemonServer
        let session: Session
        let socket: URL

        static func make() async throws -> Rig {
            let f = try await ManagerFixture.make()
            let project = try await f.manager.addProject(path: f.repo.path)
            let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "s", workspace: .root)).session
            let files = FileService(
                store: f.store, clock: ManualClock(), hub: f.hub,
                followers: FileFollowers(watching: FakeWatching(), clock: ManualClock()),
                editors: EditorBuffers(clock: ManualClock(), followers: FileFollowers(watching: FakeWatching(), clock: ManualClock()))
            )
            let socket = f.temp.url.appending(path: "e.sock")
            let server = DaemonServer(socketPath: socket, handler: GatedHandler(), hub: EventHub(), files: files, streamStopTimeout: .milliseconds(200))
            try await server.start()
            return Rig(f: f, files: files, server: server, session: session, socket: socket)
        }

        func remove() async {
            await server.stop()
            f.temp.remove()
        }
    }

    /// Reads until the response to `id`, keeping the pushes seen on the way.
    private static func response(_ id: UInt64, from client: inout EnvelopeClient, pushes: inout [Envelope]) async throws -> Response? {
        while let envelope = try await client.next() {
            if case .response(id, let response) = envelope { return response }
            pushes.append(envelope)
        }
        return nil
    }

    private static func ops(_ envelopes: [Envelope]) -> [EditorOps] {
        envelopes.compactMap { if case .editorOps(let ops) = $0 { ops } else { nil } }
    }

    @Test func twoConnectionsEditingConcurrentlyConvergeAndEachSeesEveryRevision() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.remove() } }
        try Data("abc".utf8).write(to: rig.f.repo.appending(path: "n.txt"))
        var first = try await EnvelopeClient.connect(to: rig.socket)
        var second = try await EnvelopeClient.connect(to: rig.socket)
        defer { first.connection.cancel(); second.connection.cancel() }
        var firstPushes: [Envelope] = [], secondPushes: [Envelope] = []

        try await first.send(1, .editorOpen(EditorOpenParams(sessionID: rig.session.id, path: "n.txt")))
        guard case .editorOpened(let a)? = try await Self.response(1, from: &first, pushes: &firstPushes), let bufferA = a.buffer else {
            Issue.record("expected the first buffer"); return
        }
        try await second.send(1, .editorOpen(EditorOpenParams(sessionID: rig.session.id, path: "n.txt")))
        guard case .editorOpened(let b)? = try await Self.response(1, from: &second, pushes: &secondPushes), let bufferB = b.buffer else {
            Issue.record("expected the second buffer"); return
        }
        #expect(bufferA.bufferID == bufferB.bufferID)

        // Both send against revision 0 before reading anything.
        try await first.send(2, .editorEdit(EditorEditParams(
            sessionID: rig.session.id, bufferID: bufferA.bufferID, epoch: bufferA.epoch, baseRevision: 0, ops: [TextOp(offset: 0, length: 0, text: "X")]
        )))
        try await second.send(2, .editorEdit(EditorEditParams(
            sessionID: rig.session.id, bufferID: bufferB.bufferID, epoch: bufferB.epoch, baseRevision: 0, ops: [TextOp(offset: 3, length: 0, text: "Y")]
        )))
        guard case .editorEdited? = try await Self.response(2, from: &first, pushes: &firstPushes),
              case .editorEdited? = try await Self.response(2, from: &second, pushes: &secondPushes) else {
            Issue.record("expected both edits applied"); return
        }
        for (client, base) in [(0, bufferA.text), (1, bufferB.text)] {
            var connection = client == 0 ? first : second
            var pushes = client == 0 ? firstPushes : secondPushes
            while Self.ops(pushes).count < 2, let envelope = try await connection.next() { pushes.append(envelope) }
            let received = Self.ops(pushes)
            #expect(received.map(\.revision) == [1, 2])
            let text = try received.reduce(base) { try TextOT.apply($1.ops, to: $0) }
            #expect(text == "XabcY")
        }
        #expect(await rig.files.editors.text(of: bufferA.bufferID) == "XabcY")
    }

    @Test func anEditWithoutAHoldIsNotFoundAndADisconnectLetsGo() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.remove() } }
        let file = rig.f.repo.appending(path: "n.txt")
        try Data("a".utf8).write(to: file)
        var client = try await EnvelopeClient.connect(to: rig.socket)
        var pushes: [Envelope] = []

        try await client.send(1, .editorEdit(EditorEditParams(sessionID: rig.session.id, bufferID: "b", epoch: "e", baseRevision: 0, ops: [])))
        guard case .failure(let error)? = try await Self.response(1, from: &client, pushes: &pushes) else { Issue.record("expected a refusal"); return }
        #expect(error.code == .notFound)
        try await client.send(2, .editorClose(EditorBufferTarget(sessionID: rig.session.id, bufferID: "b")))
        guard case .accepted? = try await Self.response(2, from: &client, pushes: &pushes) else { Issue.record("expected accepted"); return }

        try await client.send(3, .editorOpen(EditorOpenParams(sessionID: rig.session.id, path: "n.txt")))
        guard case .editorOpened(let opened)? = try await Self.response(3, from: &client, pushes: &pushes), let buffer = opened.buffer else {
            Issue.record("expected a buffer"); return
        }
        try await client.send(4, .editorEdit(EditorEditParams(
            sessionID: rig.session.id, bufferID: buffer.bufferID, epoch: buffer.epoch, baseRevision: 0, ops: [TextOp(offset: 1, length: 0, text: "b")]
        )))
        guard case .editorEdited(let edited)? = try await Self.response(4, from: &client, pushes: &pushes) else { Issue.record("expected an edit"); return }
        #expect(edited.revision == 1)
        client.connection.cancel()
        #expect(await pollUntil { await rig.files.editors.bufferCount == 0 })
        #expect(try String(contentsOf: file, encoding: .utf8) == "ab")
    }

    @Test func closeAnswersAfterTheFlushAndNoPushFollowsIt() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.remove() } }
        let file = rig.f.repo.appending(path: "n.txt")
        try Data("a".utf8).write(to: file)
        var client = try await EnvelopeClient.connect(to: rig.socket)
        defer { client.connection.cancel() }
        var pushes: [Envelope] = []

        try await client.send(1, .editorOpen(EditorOpenParams(sessionID: rig.session.id, path: "n.txt")))
        guard case .editorOpened(let opened)? = try await Self.response(1, from: &client, pushes: &pushes), let buffer = opened.buffer else {
            Issue.record("expected a buffer"); return
        }
        try await client.send(2, .editorEdit(EditorEditParams(
            sessionID: rig.session.id, bufferID: buffer.bufferID, epoch: buffer.epoch, baseRevision: 0, ops: [TextOp(offset: 0, length: 1, text: "Q")]
        )))
        _ = try await Self.response(2, from: &client, pushes: &pushes)
        try await client.send(3, .editorClose(EditorBufferTarget(sessionID: rig.session.id, bufferID: buffer.bufferID)))
        guard case .accepted? = try await Self.response(3, from: &client, pushes: &pushes) else { Issue.record("expected accepted"); return }
        #expect(try String(contentsOf: file, encoding: .utf8) == "Q")
        try await client.send(4, .projectAdd(ProjectAddParams(path: "/p")))
        var after: [Envelope] = []
        _ = try await Self.response(4, from: &client, pushes: &after)
        #expect(after.isEmpty)
    }

    /// #1226: a closed (or replaced) hold's push task is cancelled; pushes already queued on its stream (an edit's ops, a
    /// save outcome) are never sent after the close's answer: a cancelled consumer still drains an `AsyncStream`'s buffer.
    @Test func aCancelledHoldSendsNoQueuedPush() async throws {
        let session = SessionID(host: HostID(rawValue: "h"), local: "s")
        let (pushes, continuation) = AsyncStream.makeStream(of: EditorPush.self)
        continuation.yield(.ops(EditorOps(sessionID: session, bufferID: "b", epoch: "e", revision: 1, ops: [], author: TextAuthor("c1"))))
        continuation.yield(.saved(EditorSaved(sessionID: session, bufferID: "b", epoch: "e", revision: 1, failure: nil)))
        let transport = SentFrames()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await DaemonServer.pushEditor(pushes, target: EditorBufferTarget(sessionID: session, bufferID: "b"), epoch: "e", on: transport)
        }
        await task.value
        #expect(transport.count == 0)
        #expect(!transport.cancelled)
    }

    @Test func aBinaryFileAnswersWithoutABufferAndStatesAndRefusalsReachTheClient() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.remove() } }
        try Data([0x61, 0x00]).write(to: rig.f.repo.appending(path: "b.bin"))
        let file = rig.f.repo.appending(path: "n.txt")
        try Data("a".utf8).write(to: file)
        var client = try await EnvelopeClient.connect(to: rig.socket)
        defer { client.connection.cancel() }
        var pushes: [Envelope] = []

        try await client.send(1, .editorOpen(EditorOpenParams(sessionID: rig.session.id, path: "b.bin")))
        guard case .editorOpened(let binary)? = try await Self.response(1, from: &client, pushes: &pushes) else { Issue.record("expected an answer"); return }
        #expect(binary == EditorOpened(editable: false, reason: .binary, buffer: nil))

        try await client.send(2, .editorOpen(EditorOpenParams(sessionID: rig.session.id, path: "n.txt")))
        guard case .editorOpened(let opened)? = try await Self.response(2, from: &client, pushes: &pushes), let buffer = opened.buffer else {
            Issue.record("expected a buffer"); return
        }
        try await client.send(3, .editorEdit(EditorEditParams(sessionID: rig.session.id, bufferID: buffer.bufferID, epoch: "old", baseRevision: 0, ops: [])))
        guard case .failure(let stale)? = try await Self.response(3, from: &client, pushes: &pushes) else { Issue.record("expected a refusal"); return }
        #expect(stale.code == .notFound)

        try FileManager.default.removeItem(at: file)
        await rig.files.editors.checkDisk(bufferID: buffer.bufferID)
        guard case .editorState(let deleted)? = try await client.next() else { Issue.record("expected a state push"); return }
        #expect(deleted.reason == .deleted)
        #expect(!deleted.editable)

        // The session ending closes the hold for the client.
        _ = try await rig.f.manager.archiveSession(SessionArchiveParams(sessionID: rig.session.id, removeWorktree: false, force: true))
        guard case .editorState(let closed)? = try await client.next() else { Issue.record("expected the closing state"); return }
        #expect(closed.closed == true, "\(closed)")
    }

    /// #1204: the save outcome reaches the holder as `editor.saved`, after the ops it covers.
    @Test func aSaveOutcomeIsPushedAsEditorSaved() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.remove() } }
        let file = rig.f.repo.appending(path: "n.txt")
        try Data("a".utf8).write(to: file)
        var client = try await EnvelopeClient.connect(to: rig.socket)
        defer { client.connection.cancel() }
        var pushes: [Envelope] = []
        try await client.send(1, .editorOpen(EditorOpenParams(sessionID: rig.session.id, path: "n.txt")))
        guard case .editorOpened(let opened)? = try await Self.response(1, from: &client, pushes: &pushes), let buffer = opened.buffer else {
            Issue.record("expected a buffer"); return
        }
        #expect(buffer.savedRevision == 0)

        try Data("b".utf8).write(to: file)
        await rig.files.editors.checkDisk(bufferID: buffer.bufferID)
        guard case .editorOps(let ops)? = try await client.next() else { Issue.record("expected the disk's ops"); return }
        #expect(ops.revision == 1)
        guard case .editorSaved(let saved)? = try await client.next() else { Issue.record("expected the save outcome"); return }
        #expect(saved == EditorSaved(sessionID: rig.session.id, bufferID: buffer.bufferID, epoch: buffer.epoch, revision: 1))
    }

    @Test func withoutFilesOrEditingEditorOpenIsRefused() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let bare = DaemonServer(socketPath: temp.url.appending(path: "a.sock"), handler: GatedHandler(), hub: EventHub())
        let held = DaemonServer(socketPath: temp.url.appending(path: "b.sock"), handler: GatedHandler(), hub: EventHub(), files: HeldFiles())
        try await bare.start()
        try await held.start()
        defer { Task { await bare.stop(); await held.stop() } }
        let session = SessionID(host: HostID(rawValue: "t"), local: "s")
        for socket in ["a.sock", "b.sock"] {
            var client = try await EnvelopeClient.connect(to: temp.url.appending(path: socket))
            defer { client.connection.cancel() }
            try await client.send(1, .editorOpen(EditorOpenParams(sessionID: session, path: "a")))
            guard case .response(1, .failure(let error))? = try await client.next() else { Issue.record("expected a refusal"); return }
            #expect(error.code == .invalidRequest)
        }
        // The protocol defaults of a service without editing.
        let files = HeldFiles()
        await #expect(throws: ProtocolError.self) {
            try await files.editorEdit(EditorEditParams(sessionID: session, bufferID: "b", epoch: "e", baseRevision: 0, ops: []), holder: 1)
        }
        await files.editorClose(EditorBufferTarget(sessionID: session, bufferID: "b"), holder: 1)
        await #expect(throws: ProtocolError.self) {
            try await files.editorSelect(EditorSelectParams(sessionID: session, bufferID: "b", epoch: "e", revision: 0, location: 0, length: 0), holder: 1)
        }
        #expect(try await files.editorSelections(session).selections.isEmpty)
    }

    /// #1174: a selection needs this connection's hold and a current epoch; one that lands reads back from the service.
    @Test func aSelectionGoesThroughTheConnectionsHold() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.remove() } }
        try Data("abc".utf8).write(to: rig.f.repo.appending(path: "n.txt"))
        var client = try await EnvelopeClient.connect(to: rig.socket)
        defer { client.connection.cancel() }
        var pushes: [Envelope] = []
        func select(_ id: UInt64, bufferID: String = "b", epoch: String = "e") async throws -> Response? {
            try await client.send(id, .editorSelect(EditorSelectParams(
                sessionID: rig.session.id, bufferID: bufferID, epoch: epoch, revision: 0, location: 1, length: 1
            )))
            return try await Self.response(id, from: &client, pushes: &pushes)
        }
        guard case .failure(let unheld)? = try await select(1) else { Issue.record("expected a refusal"); return }
        #expect(unheld.code == .notFound)

        try await client.send(2, .editorOpen(EditorOpenParams(sessionID: rig.session.id, path: "n.txt")))
        guard case .editorOpened(let opened)? = try await Self.response(2, from: &client, pushes: &pushes), let buffer = opened.buffer else {
            Issue.record("expected a buffer"); return
        }
        guard case .failure(let stale)? = try await select(3, bufferID: buffer.bufferID, epoch: "old") else { Issue.record("expected a refusal"); return }
        #expect(stale.code == .notFound)
        guard case .accepted? = try await select(4, bufferID: buffer.bufferID, epoch: buffer.epoch) else { Issue.record("expected accepted"); return }
        #expect(try await rig.files.editorSelections(rig.session.id).selections.map(\.text) == ["b"])
    }

    @Test func releasingASessionsHoldsLetsGoOfTheirBuffers() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.remove() } }
        try Data("a".utf8).write(to: rig.f.repo.appending(path: "n.txt"))
        let hold = try await rig.files.editorOpen(EditorOpenParams(sessionID: rig.session.id, path: "n.txt"))
        let holds = DaemonServer.EditorHolds()
        let bufferID = try #require(hold.opened.buffer?.bufferID)
        let key = DaemonServer.EditorHolds.Key(session: rig.session.id, bufferID: bufferID)
        guard case .inserted = holds.insert(key, holder: try #require(hold.holder), task: Task {}, generation: holds.generation(of: rig.session.id)) else { Issue.record("expected a hold"); return }
        #expect(DaemonServer.releaseEditors(of: SessionID(host: HostID(rawValue: "x"), local: "other"), holds: holds, files: rig.files) == nil)
        await DaemonServer.releaseEditors(of: rig.session.id, holds: holds, files: rig.files)?.value
        #expect(holds.holder(key) == nil)
        #expect(await rig.files.editors.bufferCount == 0)
    }

    @Test func anOpenStartedBeforeAnUnsubHoldsNothing() {
        let holds = DaemonServer.EditorHolds()
        let session = SessionID(host: HostID(rawValue: "t"), local: "s")
        let key = DaemonServer.EditorHolds.Key(session: session, bufferID: "b")
        let generation = holds.generation(of: session)
        _ = holds.remove(session: session)
        guard case .refused(let refusal) = holds.insert(key, holder: 1, task: Task {}, generation: generation) else {
            Issue.record("expected a refusal"); return
        }
        #expect(refusal.code == .notSubscribed)
        guard case .inserted = holds.insert(key, holder: 2, task: Task {}, generation: holds.generation(of: session)) else {
            Issue.record("expected a hold"); return
        }
        #expect(holds.holder(key) == 2)
    }

    @Test func aConnectionHoldsAtMostTheLimit() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.remove() } }
        var client = try await EnvelopeClient.connect(to: rig.socket)
        defer { client.connection.cancel() }
        var pushes: [Envelope] = []
        for index in 0 ... EditorLimits.maxPerConnection {
            try Data("\(index)".utf8).write(to: rig.f.repo.appending(path: "f\(index).txt"))
        }
        for index in 0 ..< EditorLimits.maxPerConnection {
            try await client.send(UInt64(index + 1), .editorOpen(EditorOpenParams(sessionID: rig.session.id, path: "f\(index).txt")))
            guard case .editorOpened? = try await Self.response(UInt64(index + 1), from: &client, pushes: &pushes) else {
                Issue.record("expected a buffer"); return
            }
        }
        try await client.send(100, .editorOpen(EditorOpenParams(sessionID: rig.session.id, path: "f\(EditorLimits.maxPerConnection).txt")))
        guard case .failure(let error)? = try await Self.response(100, from: &client, pushes: &pushes) else { Issue.record("expected a refusal"); return }
        #expect(error.code == .invalidRequest)
        // Reopening a held file replaces its hold: not over the limit.
        try await client.send(101, .editorOpen(EditorOpenParams(sessionID: rig.session.id, path: "f0.txt")))
        guard case .editorOpened? = try await Self.response(101, from: &client, pushes: &pushes) else { Issue.record("expected a buffer"); return }
        #expect(await pollUntil { await rig.files.editors.bufferCount == EditorLimits.maxPerConnection })
    }
}
