import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Re-checks `condition` every 10 ms until true; the suite's time limit bounds it.
func poll(_ condition: () throws -> Bool) async throws {
    while try !condition() { try await Task.sleep(for: .milliseconds(10)) }
}

@Suite(.timeLimit(.minutes(1))) struct AttachmentUploadServerTests {
    struct Rig {
        let f: ManagerFixture
        let server: DaemonServer
        let socket: URL
        let agent: AgentID
        let project: ProjectID
        let service: AttachmentService

        static func make(availableCapacity: (@Sendable (URL) -> Int64?)? = nil) async throws -> Rig {
            let f = try await ManagerFixture.make(recordTurns: true)
            let session = try await f.rootSession()
            let store = AttachmentStore(paths: f.paths, host: ManagerFixture.host)
            var service = AttachmentService(store: store, locate: { [store = f.store] agent in
                guard let session = await store.session(containingAgent: agent) else { return nil }
                return (session.projectID, session.id)
            })
            if let availableCapacity { service.availableCapacity = availableCapacity }
            let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
            let socket = f.temp.url.appending(path: "d.sock")
            let server = DaemonServer(socketPath: socket, handler: handler, hub: f.hub, sessions: f.store, attachments: service)
            try await server.start()
            return Rig(f: f, server: server, socket: socket, agent: session.agents[0].id, project: session.projectID, service: service)
        }

        func client() async throws -> RawClient {
            let client = try await RawClient.connect(socket)
            _ = try await client.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test)))
            return client
        }

        func uploadsDirectory() throws -> URL {
            try service.store.location(project: project, agent: agent).uploads
        }

        func teardown() async {
            await server.stop()
            f.temp.remove()
        }
    }

    static func begin(_ client: RawClient, _ agent: AgentID, size: Int64, name: String = "a.txt") async throws -> UInt32 {
        guard case .attachmentUpload(let upload) = try await client.request(.attachmentBegin(AttachmentBeginParams(agentID: agent, name: name, mimeType: "text/plain", size: size))).0 else {
            Issue.record("begin refused"); return 0
        }
        return upload.uploadID
    }

    static func failure(_ response: Response) -> ProtocolError.Code? {
        if case .failure(let error) = response { error.code } else { nil }
    }

    @Test func aChunkedUploadFinishesIntoTheStore() async throws {
        let rig = try await Rig.make()
        let client = try await rig.client()
        defer { client.close() }
        let data = Data((0..<(AttachmentLimits.chunkBytes + 10)).map { UInt8(truncatingIfNeeded: $0) })
        let id = try await Self.begin(client, rig.agent, size: Int64(data.count))
        #expect(id == 1)
        try await client.sendRaw(UploadChunk(uploadID: id, offset: 0, bytes: data.prefix(AttachmentLimits.chunkBytes)).frame())
        try await client.sendRaw(UploadChunk(uploadID: id, offset: UInt64(AttachmentLimits.chunkBytes), bytes: data.suffix(10)).frame())
        let (response, _) = try await client.request(.attachmentFinish(AttachmentUploadTarget(uploadID: id)))
        #expect(response == .attachment(AttachmentInfo(id: AttachmentID(hashing: data), name: "a.txt", kind: .file, mimeType: "text/plain", size: Int64(data.count))))
        // Readable back; the id is never reused on this connection.
        guard case .attachmentData(let read) = try await client.request(.attachmentRead(AttachmentReadParams(agentID: rig.agent, id: AttachmentID(hashing: data)))).0 else {
            Issue.record("read failed"); return
        }
        #expect(read.data == data)
        #expect(try await Self.begin(client, rig.agent, size: 1) == 2)
        await rig.teardown()
    }

    @Test func aChunkAtTheWrongOffsetFailsTheUpload() async throws {
        let rig = try await Rig.make()
        let client = try await rig.client()
        defer { client.close() }
        let id = try await Self.begin(client, rig.agent, size: 4)
        try await client.sendRaw(UploadChunk(uploadID: id, offset: 2, bytes: Data([1, 2])).frame())
        try await client.sendRaw(UploadChunk(uploadID: id, offset: 0, bytes: Data([1, 2, 3, 4])).frame())
        #expect(Self.failure(try await client.request(.attachmentFinish(AttachmentUploadTarget(uploadID: id))).0) == .invalidRequest)
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.uploadsDirectory().path).isEmpty)
        await rig.teardown()
    }

    @Test func aChunkPastSizeFailsTheUpload() async throws {
        let rig = try await Rig.make()
        let client = try await rig.client()
        defer { client.close() }
        let id = try await Self.begin(client, rig.agent, size: 2)
        try await client.sendRaw(UploadChunk(uploadID: id, offset: 0, bytes: Data([1, 2, 3])).frame())
        #expect(Self.failure(try await client.request(.attachmentFinish(AttachmentUploadTarget(uploadID: id))).0) == .invalidRequest)
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.uploadsDirectory().path).isEmpty)
        await rig.teardown()
    }

    @Test func aFailingHashAnswersAnErrorAndRemovesTheTemp() async throws {
        let rig = try await Rig.make()
        let client = try await rig.client()
        defer { client.close() }
        let id = try await Self.begin(client, rig.agent, size: 1)
        try await client.sendRaw(UploadChunk(uploadID: id, offset: 0, bytes: Data([1])).frame())
        _ = try await client.request(.attachmentCancel(AttachmentUploadTarget(uploadID: 999))) // the chunk landed
        // The upload file can no longer be read back, so hashing it fails.
        let uploads = try rig.uploadsDirectory()
        let files = try FileManager.default.contentsOfDirectory(atPath: uploads.path)
        #expect(files.count == 1)
        for file in files { try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: uploads.appending(path: file).path) }
        #expect(Self.failure(try await client.request(.attachmentFinish(AttachmentUploadTarget(uploadID: id))).0) == .internalError)
        #expect(try FileManager.default.contentsOfDirectory(atPath: uploads.path).isEmpty)
        await rig.teardown()
    }

    @Test func finishingShortIsRefusedAndTheTempIsDeleted() async throws {
        let rig = try await Rig.make()
        let client = try await rig.client()
        defer { client.close() }
        let id = try await Self.begin(client, rig.agent, size: 10)
        try await client.sendRaw(UploadChunk(uploadID: id, offset: 0, bytes: Data([1])).frame())
        #expect(Self.failure(try await client.request(.attachmentFinish(AttachmentUploadTarget(uploadID: id))).0) == .invalidRequest)
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.uploadsDirectory().path).isEmpty)
        // Finished (failed) ids are gone: a second finish is refused too, a late chunk is ignored.
        try await client.sendRaw(UploadChunk(uploadID: id, offset: 1, bytes: Data([2])).frame())
        #expect(Self.failure(try await client.request(.attachmentFinish(AttachmentUploadTarget(uploadID: id))).0) == .invalidRequest)
        await rig.teardown()
    }

    @Test func cancelDeletesThePartialAndUnknownCancelsAreAccepted() async throws {
        let rig = try await Rig.make()
        let client = try await rig.client()
        defer { client.close() }
        let id = try await Self.begin(client, rig.agent, size: 10)
        try await client.sendRaw(UploadChunk(uploadID: id, offset: 0, bytes: Data([1])).frame())
        #expect(try await client.request(.attachmentCancel(AttachmentUploadTarget(uploadID: id))).0 == .accepted)
        #expect(try await client.request(.attachmentCancel(AttachmentUploadTarget(uploadID: 999))).0 == .accepted)
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.uploadsDirectory().path).isEmpty)
        #expect(Self.failure(try await client.request(.attachmentFinish(AttachmentUploadTarget(uploadID: id))).0) == .invalidRequest)
        await rig.teardown()
    }

    @Test func closingTheConnectionDeletesItsPartialUploads() async throws {
        let rig = try await Rig.make()
        let client = try await rig.client()
        let id = try await Self.begin(client, rig.agent, size: 10)
        try await client.sendRaw(UploadChunk(uploadID: id, offset: 0, bytes: Data([1])).frame())
        _ = try await client.request(.attachmentCancel(AttachmentUploadTarget(uploadID: 999))) // a round trip: the chunk landed
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.uploadsDirectory().path).count == 1)
        client.close()
        try await poll { (try? FileManager.default.contentsOfDirectory(atPath: rig.uploadsDirectory().path).isEmpty) == true }
        await rig.teardown()
    }

    @Test func beginRefusesOverLimitNegativeUnknownAndTooMany() async throws {
        let rig = try await Rig.make()
        let client = try await rig.client()
        defer { client.close() }
        func begin(_ agent: AgentID, _ size: Int64) async throws -> Response {
            try await client.request(.attachmentBegin(AttachmentBeginParams(agentID: agent, name: "n", mimeType: "x/y", size: size))).0
        }
        #expect(Self.failure(try await begin(rig.agent, AttachmentLimits.maxFileBytes + 1)) == .attachmentTooLarge)
        #expect(Self.failure(try await begin(rig.agent, -1)) == .invalidRequest)
        #expect(Self.failure(try await begin(AgentID(host: ManagerFixture.host, local: "nobody"), 1)) == .notFound)
        for _ in 0..<ConnectionUploads.maxOpen { _ = try await Self.begin(client, rig.agent, size: 1) }
        #expect(Self.failure(try await begin(rig.agent, 1)) == .invalidRequest)
        await rig.teardown()
    }

    /// Begin keeps `diskMargin` free beyond the upload: below it `attachmentTooLarge` naming the disk, nothing staged; at it
    /// the upload starts. The probe is asked about the agent's store.
    @Test func beginRefusesWhenTheDiskWouldFillUp() async throws {
        let free: Int64 = AttachmentService.diskMargin + 1000
        let probed = Mutex<[URL]>([])
        let rig = try await Rig.make(availableCapacity: { url in probed.withLock { $0.append(url) }; return free })
        let client = try await rig.client()
        defer { client.close() }
        let refused = try await client.request(.attachmentBegin(AttachmentBeginParams(agentID: rig.agent, name: "big.bin", mimeType: "x/y", size: 1001))).0
        guard case .failure(let error) = refused else { Issue.record("begin wasn't refused"); return }
        #expect(error.code == .attachmentTooLarge)
        #expect(error.message.contains("disk space"))
        #expect(!FileManager.default.fileExists(atPath: try rig.uploadsDirectory().path))
        _ = try await Self.begin(client, rig.agent, size: 1000)
        #expect(probed.withLock { $0 }.allSatisfy { $0 == (try? rig.service.store.location(project: rig.project, agent: rig.agent).directory) })
        await rig.teardown()
    }

    @Test func anUnreadableCapacityLetsTheUploadStart() async throws {
        let rig = try await Rig.make(availableCapacity: { _ in nil })
        let client = try await rig.client()
        defer { client.close() }
        _ = try await Self.begin(client, rig.agent, size: 10)
        #expect(FileManager.default.fileExists(atPath: try rig.uploadsDirectory().path))
        await rig.teardown()
    }

    @Test func readRefusesUnknownAndTooLarge() async throws {
        let rig = try await Rig.make()
        let client = try await rig.client()
        defer { client.close() }
        let unknown = AttachmentID(hashing: Data("u".utf8))
        #expect(Self.failure(try await client.request(.attachmentRead(AttachmentReadParams(agentID: rig.agent, id: unknown))).0) == .attachmentNotFound)
        let big = Data(count: Int(AttachmentLimits.maxReadBytes) + 1)
        let location = try rig.service.store.location(project: rig.project, agent: rig.agent)
        let upload = try rig.service.store.makeUploadFile(in: location)
        try big.write(to: upload)
        let info = try await rig.service.store.commit(upload: upload, in: location, id: AttachmentID(hashing: big), name: "big", mimeType: "x/y", kind: .file, size: Int64(big.count))
        #expect(Self.failure(try await client.request(.attachmentRead(AttachmentReadParams(agentID: rig.agent, id: info.id))).0) == .attachmentTooLarge)
        await rig.teardown()
    }

    @Test func anOversizedUploadFrameDropsTheConnection() async throws {
        let rig = try await Rig.make()
        let client = try await rig.client()
        try await client.sendRaw(Frame(kind: .upload, payload: Data(count: UploadChunk.headerLength + AttachmentLimits.chunkBytes + 1)))
        #expect(await client.next() == nil)
        await rig.teardown()
    }

    @Test func uploadsFromTwoConnectionsHaveTheirOwnIds() async throws {
        let rig = try await Rig.make()
        let a = try await rig.client()
        let b = try await rig.client()
        defer { a.close(); b.close() }
        let idA = try await Self.begin(a, rig.agent, size: 1)
        let idB = try await Self.begin(b, rig.agent, size: 1)
        #expect(idA == 1 && idB == 1)
        try await a.sendRaw(UploadChunk(uploadID: idA, offset: 0, bytes: Data([7])).frame())
        try await b.sendRaw(UploadChunk(uploadID: idB, offset: 0, bytes: Data([7])).frame())
        let ra = try await a.request(.attachmentFinish(AttachmentUploadTarget(uploadID: idA))).0
        let rb = try await b.request(.attachmentFinish(AttachmentUploadTarget(uploadID: idB))).0
        #expect(ra == rb) // same bytes, one stored copy
        await rig.teardown()
    }
}
