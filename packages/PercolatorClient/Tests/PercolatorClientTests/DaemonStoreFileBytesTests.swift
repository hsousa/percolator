import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// #477: `DaemonStore.readImageBytes` (transcript thumbnails and the image viewer): one `files.read`, or `files.readRange`
/// chunks for an oversized file, under the session's topic; anything not an image or PDF is refused.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreFileBytesTests {
    private func store(_ link: ScriptedLink, joinsTopics: Bool) async -> DaemonStore {
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper, joinsTopics: joinsTopics)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return store
    }

    private func link(session: Session, project: Project, read: @escaping @Sendable (Request) -> Response) -> ScriptedLink {
        ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [session]), responder: { request in
            switch request {
            case .filesRead, .filesReadRange: read(request)
            default: .accepted
            }
        })
    }

    @Test func aSmallImageIsOneReadUnderTheTopic() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
        let link = link(session: session, project: project) { _ in .fileContent(.image(png, type: "image/png", size: 7)) }
        let store = await store(link, joinsTopics: true)
        #expect(try await store.readImageBytes(session: session.id, path: "shots/a.png") == png)
        let read = Request.filesRead(FilePathParams(sessionID: session.id, path: "shots/a.png"))
        #expect(link.intents == [.sub(.session(session.id)), read, .unsub(.session(session.id))])
        #expect(store.topicHolds.isEmpty)
        await store.stop()
    }

    @Test func anOversizedImageIsAssembledFromChunks() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let whole = Data((0..<10).map { UInt8($0) })
        let link = link(session: session, project: project) { request in
            switch request {
            case .filesRead: return .fileContent(.oversized(type: "image/png", size: 10))
            case .filesReadRange(let params):
                let end = min(params.offset + 6, whole.count)
                return .fileChunk(FileChunk(data: Data(whole[params.offset..<end]), total: 10, version: "v1"))
            default: return .accepted
            }
        }
        let store = await store(link, joinsTopics: false)
        #expect(try await store.readImageBytes(session: session.id, path: "/tmp/big.png") == whole)
        #expect(store.topicHolds.isEmpty)
        await store.stop()
    }

    @Test func textBinaryTooLargeAndRefusalsThrowAndReleaseTheTopic() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let refusal = ProtocolError(code: .notFound, message: "No such file.")
        let link = link(session: session, project: project) { request in
            guard case .filesRead(let params) = request else { return .accepted }
            switch params.path {
            case "a.txt": return .fileContent(.text("hi", truncated: false, size: 2))
            case "a.bin": return .fileContent(.binary(size: 4))
            case "a.mp4": return .fileContent(.media(type: "video/mp4", size: 4, version: "v"))
            case "gone.png": return .failure(refusal)
            default: return .accepted
            }
        }
        let store = await store(link, joinsTopics: true)
        await #expect(throws: ProtocolError.self) { _ = try await store.readImageBytes(session: session.id, path: "a.txt") }
        await #expect(throws: ProtocolError.self) { _ = try await store.readImageBytes(session: session.id, path: "a.bin") }
        await #expect(throws: ProtocolError.self) { _ = try await store.readImageBytes(session: session.id, path: "a.mp4") }
        await #expect(throws: refusal) { _ = try await store.readImageBytes(session: session.id, path: "gone.png") }
        await #expect(throws: ClientError.unexpectedResponse) { _ = try await store.readImageBytes(session: session.id, path: "odd.png") }
        #expect(store.topicHolds.isEmpty)
        await store.stop()
    }
}
