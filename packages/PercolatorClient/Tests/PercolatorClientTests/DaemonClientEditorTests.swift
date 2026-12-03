import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `DaemonClient`'s editor requests and push routing (#1169).
@Suite(.timeLimit(.minutes(1))) struct DaemonClientEditorTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    /// What the fake daemon received, and the gate a `slow.txt` open waits on.
    private final class Peer: Sendable {
        let methods = Mutex<[String]>([])
        let slow = AsyncStream.makeStream(of: Void.self)
    }

    private static func buffer(_ id: String) -> EditorBuffer {
        EditorBuffer(bufferID: id, epoch: "e1", revision: 0, text: "abc", author: TextAuthor("c1"), lineEnding: .lf)
    }

    private static func ops(_ buffer: String, revision: Int) -> EditorOps {
        EditorOps(sessionID: session, bufferID: buffer, epoch: "e1", revision: revision, ops: [TextOp(offset: 0, length: 0, text: "x")], author: TextAuthor("c2"))
    }

    /// `a.txt`: buffer `b1`, answered, then a push for another buffer and one for `b1` right behind the answer.
    /// `closing.txt`: buffer `b2`, then a `closed` state and a push after it. `plain.bin`: no buffer. `refused.txt`:
    /// `notFound`. `slow.txt`: buffer `b3` once `peer.slow` yields. Edits answer revision 7, closes `.accepted`.
    private static func serve(_ server: LoopbackTransport, peer: Peer) -> Task<Void, Never> {
        Task {
            do {
                for try await frame in server.frames {
                    guard case let .request(id, request)? = try? Envelope(frame: frame) else { continue }
                    peer.methods.withLock { $0.append(request.method) }
                    func reply(_ response: Response) async throws { try await server.send(Envelope.response(id: id, response).frame()) }
                    func push(_ envelope: Envelope) async throws { try await server.send(envelope.frame()) }
                    switch request {
                    case .hello: try await reply(.welcome(FakeRemoteDaemon.welcome()))
                    case .editorOpen(let params) where params.path == "a.txt":
                        try await reply(.editorOpened(EditorOpened(editable: true, buffer: buffer("b1"))))
                        try await push(.editorOps(ops("other", revision: 1)))
                        try await push(.editorOps(ops("b1", revision: 1)))
                        try await push(.editorSaved(EditorSaved(sessionID: session, bufferID: "other", epoch: "e1", revision: 1)))
                        try await push(.editorSaved(EditorSaved(sessionID: session, bufferID: "b1", epoch: "e1", revision: 1)))
                    case .editorOpen(let params) where params.path == "closing.txt":
                        try await reply(.editorOpened(EditorOpened(editable: true, buffer: buffer("b2"))))
                        try await push(.editorState(EditorState(sessionID: session, bufferID: "b2", epoch: "e1", editable: true, closed: true)))
                        try await push(.editorOps(ops("b2", revision: 1)))
                    case .editorOpen(let params) where params.path == "plain.bin":
                        try await reply(.editorOpened(EditorOpened(editable: false, reason: .binary, buffer: nil)))
                    case .editorOpen(let params) where params.path == "slow.txt":
                        for await _ in peer.slow.stream { break }
                        try await reply(.editorOpened(EditorOpened(editable: true, buffer: buffer("b3"))))
                    case .editorOpen:
                        try await reply(.failure(ProtocolError(code: .notFound, message: "No such file")))
                    case .editorEdit: try await reply(.editorEdited(EditorEdited(revision: 7)))
                    case .editorSaveCopy(let params) where params.path == "taken.txt" && params.replace == nil:
                        try await reply(.failure(ProtocolError(code: .fileExists, message: "taken.txt already exists")))
                    default: try await reply(.accepted)
                    }
                }
            } catch {}
        }
    }

    private static func connect() async throws -> (DaemonClient, Peer, Task<Void, Never>) {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let peer = Peer()
        let server = serve(serverEnd, peer: peer)
        let (client, _) = try await DaemonClient.connect(transport: clientEnd, clientKind: .test)
        return (client, peer, server)
    }

    @Test func aPushRightBehindTheAnswerReachesTheStreamAndOtherBuffersAreDropped() async throws {
        let (client, peer, server) = try await Self.connect()
        defer { server.cancel() }
        let opening = try await client.openEditor(session: Self.session, path: "a.txt", unlock: false)
        #expect(opening.opened.buffer?.bufferID == "b1")
        let events = try #require(opening.events)
        #expect(await firstElements(2, of: events) == [
            .ops(Self.ops("b1", revision: 1)), .saved(EditorSaved(sessionID: Self.session, bufferID: "b1", epoch: "e1", revision: 1)),
        ])
        try await client.closeEditor(session: Self.session, bufferID: "b1")
        #expect(await client.editorStreams.isEmpty)
        #expect(peer.methods.withLock { $0 } == ["hello", "editor.open", "editor.close"])
        await client.close()
    }

    @Test func closingEndsTheStream() async throws {
        let (client, _, server) = try await Self.connect()
        defer { server.cancel() }
        let opening = try await client.openEditor(session: Self.session, path: "a.txt", unlock: false)
        try await client.closeEditor(session: Self.session, bufferID: "b1")
        var iterator = try #require(opening.events).makeAsyncIterator()
        // Whatever arrived before the close, then the end.
        while await iterator.next() != nil {}
        await client.close()
    }

    @Test func aClosedStateIsDeliveredAndEndsTheStream() async throws {
        let (client, _, server) = try await Self.connect()
        defer { server.cancel() }
        let opening = try await client.openEditor(session: Self.session, path: "closing.txt", unlock: false)
        var received: [EditorEvent] = []
        for await event in try #require(opening.events) { received.append(event) }
        #expect(received == [.state(EditorState(sessionID: Self.session, bufferID: "b2", epoch: "e1", editable: true, closed: true))])
        #expect(await client.editorStreams.isEmpty)
        await client.close()
    }

    @Test func anOpenWithNoBufferOrARefusalRegistersNothing() async throws {
        let (client, _, server) = try await Self.connect()
        defer { server.cancel() }
        let preview = try await client.openEditor(session: Self.session, path: "plain.bin", unlock: false)
        #expect(preview.events == nil)
        #expect(preview.opened.reason == .binary)
        await #expect(throws: ProtocolError(code: .notFound, message: "No such file")) {
            _ = try await client.openEditor(session: Self.session, path: "refused.txt", unlock: false)
        }
        #expect(await client.editorStreams.isEmpty)
        #expect(await client.pendingEditorOpens.isEmpty)
        await client.close()
    }

    @Test func aReopenOfTheSameBufferEndsTheOlderStream() async throws {
        let (client, _, server) = try await Self.connect()
        defer { server.cancel() }
        let first = try await client.openEditor(session: Self.session, path: "a.txt", unlock: false)
        _ = try await client.openEditor(session: Self.session, path: "a.txt", unlock: true)
        var iterator = try #require(first.events).makeAsyncIterator()
        while await iterator.next() != nil {}
        #expect(await client.editorStreams.count == 1)
        await client.close()
    }

    @Test func aConsumerTooFarBehindLosesItsStream() async throws {
        let (client, _, server) = try await Self.connect()
        defer { server.cancel() }
        let opening = try await client.openEditor(session: Self.session, path: "a.txt", unlock: false)
        for revision in 0...DaemonClient.maxBufferedEditorEvents { await client.deliverEditor(.ops(Self.ops("b1", revision: revision + 2))) }
        #expect(await client.editorStreams.isEmpty)
        var count = 0
        for await _ in try #require(opening.events) { count += 1 }
        #expect(count == DaemonClient.maxBufferedEditorEvents)
        await client.close()
    }

    @Test func aCopyIsSentAndAnExistingPathIsRefused() async throws {
        let (client, peer, server) = try await Self.connect()
        defer { server.cancel() }
        try await client.saveEditorCopy(EditorSaveCopyParams(sessionID: Self.session, bufferID: "b1", path: "copy.txt"))
        await #expect(throws: ProtocolError(code: .fileExists, message: "taken.txt already exists")) {
            try await client.saveEditorCopy(EditorSaveCopyParams(sessionID: Self.session, bufferID: "b1", path: "taken.txt"))
        }
        try await client.saveEditorCopy(EditorSaveCopyParams(sessionID: Self.session, bufferID: "b1", path: "taken.txt", replace: true))
        #expect(peer.methods.withLock { $0.filter { $0 == "editor.saveCopy" }.count } == 3)
        await client.close()
    }

    @Test func anEditAnswersItsRevision() async throws {
        let (client, _, server) = try await Self.connect()
        defer { server.cancel() }
        let params = EditorEditParams(sessionID: Self.session, bufferID: "b1", epoch: "e1", baseRevision: 0, ops: [TextOp(offset: 0, length: 0, text: "y")])
        #expect(try await client.editEditor(params) == 7)
        await client.close()
    }

    /// #1174: `editor.select` is a plain request answered `.accepted`.
    @Test func aSelectionIsSentAsEditorSelect() async throws {
        let (client, peer, server) = try await Self.connect()
        defer { server.cancel() }
        try await client.selectEditor(EditorSelectParams(sessionID: Self.session, bufferID: "b1", epoch: "e1", revision: 0, location: 1, length: 2))
        #expect(peer.methods.withLock { $0.last } == "editor.select")
        await client.close()
    }

    @Test func theConnectionClosingEndsEveryStream() async throws {
        let (client, _, server) = try await Self.connect()
        defer { server.cancel() }
        let opening = try await client.openEditor(session: Self.session, path: "a.txt", unlock: false)
        await client.close()
        var iterator = try #require(opening.events).makeAsyncIterator()
        while await iterator.next() != nil {}
        #expect(await client.editorStreams.isEmpty)
    }

    @Test func aCancelledOpenLetsGoOfTheHoldItsLateAnswerBrings() async throws {
        let (client, peer, server) = try await Self.connect()
        defer { server.cancel() }
        let opening = Task { try await client.openEditor(session: Self.session, path: "slow.txt", unlock: false) }
        _ = await waitFor { peer.methods.withLock { $0.contains("editor.open") } }
        opening.cancel()
        await #expect(throws: CancellationError.self) { _ = try await opening.value }
        peer.slow.continuation.yield()
        #expect(await waitFor { peer.methods.withLock { $0.last == "editor.close" } })
        #expect(await client.editorStreams.isEmpty)
        #expect(await client.pendingEditorOpens.isEmpty)
        await client.close()
    }

    @Test func aCancelledOpensLateAnswerClosesNothingANewerOpenOfTheSessionMayHold() async throws {
        let (client, peer, server) = try await Self.connect()
        defer { server.cancel() }
        let cancelled = Task { try await client.openEditor(session: Self.session, path: "slow.txt", unlock: false) }
        _ = await waitFor { peer.methods.withLock { $0.contains("editor.open") } }
        cancelled.cancel()
        _ = try? await cancelled.value
        // The newer open of the same file is behind it on the wire.
        let newer = Task { try await client.openEditor(session: Self.session, path: "slow.txt", unlock: false) }
        _ = await waitFor { await client.pendingEditorOpens.count == 2 }
        peer.slow.continuation.yield()
        peer.slow.continuation.yield()
        let opening = try await newer.value
        #expect(opening.events != nil)
        #expect(await staysFalse(for: .milliseconds(50)) { peer.methods.withLock { $0.contains("editor.close") } })
        #expect(await client.editorStreams.count == 1)
        #expect(await client.pendingEditorOpens.isEmpty)
        await client.close()
    }

    @Test func anOpenCancelledBeforeItIsSentLeavesNothingPending() async throws {
        let (client, _, server) = try await Self.connect()
        defer { server.cancel() }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await client.openEditor(session: Self.session, path: "a.txt", unlock: false)
        }
        _ = try? await task.value
        #expect(await waitFor { await client.pendingEditorOpens.isEmpty })
        await client.close()
    }

    @Test func anOlderDaemonIsRefusedLocally() async throws {
        let (client, peer, server) = try await Self.connect()
        defer { server.cancel() }
        await client.gate(on: [ProtocolFeature(method: "editor.open", since: ProtocolVersion.current + 1)])
        await #expect(throws: ProtocolError.self) {
            _ = try await client.openEditor(session: Self.session, path: "a.txt", unlock: false)
        }
        #expect(peer.methods.withLock { $0 } == ["hello"])
        #expect(await client.pendingEditorOpens.isEmpty)
        await client.close()
    }
}
