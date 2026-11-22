import CryptoKit
import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// A remote connection's attachment requests are admitted only under the agent's session topic.
@Suite(.serialized, .timeLimit(.minutes(1))) struct RemoteAttachmentTests {
    struct Rig {
        static let host = HostID(rawValue: "t")
        static let session = SessionID(host: host, local: "s")
        static let project = ProjectID(host: host, local: "p")
        static let agent = AgentID(host: host, local: "agent")

        let f: RemoteFixture
        let temp: TempDir
        let service: AttachmentService
        let session = Self.session
        let agent = Self.agent

        /// Runs `body` over a fresh rig; the rig is torn down on every path, thrown errors included.
        static func run(_ body: (Rig) async throws -> Void) async throws {
            let temp = try TempDir()
            let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
            try paths.createDirectories()
            // The project's directory, as `StateStore` makes it (the store never creates it).
            try FileManager.default.createDirectory(at: paths.projectDirectory(project), withIntermediateDirectories: true)
            let service = AttachmentService(store: AttachmentStore(paths: paths, host: host), locate: { agent in
                agent == Self.agent ? (project, session) : nil
            })
            let f = try await RemoteFixture(sessions: FakeSessions(agents: [agent: session]), attachments: service)
            let rig = Rig(f: f, temp: temp, service: service)
            do { try await body(rig) } catch {
                await f.finish()
                temp.remove()
                throw error
            }
            await f.finish()
            temp.remove()
        }

        func pairedPeer(key: Curve25519.KeyAgreement.PrivateKey = .init()) async throws -> Peer {
            try await f.pair(key)
            let (peer, _, _) = try await f.remoteClient(key: key, source: "10.0.0.1")
            try await peer.hello()
            return peer
        }

        func uploads() throws -> URL { try service.store.location(project: Self.project, agent: agent).uploads }

        func uploadFiles() throws -> [String] {
            (try? FileManager.default.contentsOfDirectory(atPath: uploads().path)) ?? []
        }
    }

    private func expectRefused(_ peer: Peer, _ request: Request, code: ProtocolError.Code, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        guard case .failure(let error) = try await peer.request(request) else {
            Issue.record("expected failure", sourceLocation: sourceLocation); return
        }
        #expect(error.code == code, sourceLocation: sourceLocation)
    }

    @Test func remoteAttachmentRequestsNeedTheSessionTopic() async throws {
        try await Rig.run { rig in
            let peer = try await rig.pairedPeer()
            let begin = Request.attachmentBegin(AttachmentBeginParams(agentID: rig.agent, name: "a", mimeType: "x/y", size: 1))
            try await expectRefused(peer, begin, code: .notSubscribed)
            try await expectRefused(peer, .attachmentRead(AttachmentReadParams(agentID: rig.agent, id: AttachmentID(hashing: Data()))), code: .notSubscribed)
            let derive = Request.attachmentDerive(AttachmentDeriveParams(agentID: rig.agent, id: AttachmentID(hashing: Data()), imageSize: .small))
            try await expectRefused(peer, derive, code: .notSubscribed)
            // Nothing was created for a connection that hadn't joined.
            #expect(!FileManager.default.fileExists(atPath: try rig.uploads().path))
            // Joined: begin works; leaving the topic before finish refuses the finish and drops the upload.
            #expect(try await peer.request(.sub(.session(rig.session))) == .accepted)
            guard case .attachmentUpload(let upload) = try await peer.request(begin) else { Issue.record("begin refused"); return }
            try await peer.transport.send(UploadChunk(uploadID: upload.uploadID, offset: 0, bytes: Data([1])).frame())
            #expect(try await peer.request(.unsub(.session(rig.session))) == .accepted)
            try await expectRefused(peer, .attachmentFinish(AttachmentUploadTarget(uploadID: upload.uploadID)), code: .notSubscribed)
            #expect(try rig.uploadFiles().isEmpty)
            #expect(try await peer.request(.sub(.session(rig.session))) == .accepted)
            try await expectRefused(peer, .attachmentFinish(AttachmentUploadTarget(uploadID: upload.uploadID)), code: .invalidRequest)
        }
    }

    @Test func withTheTopicJoinedAnUploadFinishesAndReadsBack() async throws {
        try await Rig.run { rig in
            let peer = try await rig.pairedPeer()
            #expect(try await peer.request(.sub(.session(rig.session))) == .accepted)
            let data = Data("hello remote".utf8)
            guard case .attachmentUpload(let upload) = try await peer.request(
                .attachmentBegin(AttachmentBeginParams(agentID: rig.agent, name: "note.txt", mimeType: "text/plain", size: Int64(data.count)))
            ) else { Issue.record("begin refused"); return }
            try await peer.transport.send(UploadChunk(uploadID: upload.uploadID, offset: 0, bytes: data).frame())
            let info = AttachmentInfo(id: AttachmentID(hashing: data), name: "note.txt", kind: .file, mimeType: "text/plain", size: Int64(data.count))
            #expect(try await peer.request(.attachmentFinish(AttachmentUploadTarget(uploadID: upload.uploadID))) == .attachment(info))
            guard case .attachmentData(let read) = try await peer.request(.attachmentRead(AttachmentReadParams(agentID: rig.agent, id: info.id))) else {
                Issue.record("read refused"); return
            }
            #expect(read.data == data)
            #expect(read.info == info)
            // A file has nothing to resize: derive answers it as it is (#271).
            let derive = Request.attachmentDerive(AttachmentDeriveParams(agentID: rig.agent, id: info.id, imageSize: .small))
            #expect(try await peer.request(derive) == .attachment(info))
            let gone = Request.attachmentDerive(AttachmentDeriveParams(agentID: rig.agent, id: AttachmentID(hashing: Data("gone".utf8)), imageSize: .small))
            try await expectRefused(peer, gone, code: .attachmentNotFound)
        }
    }

    /// #907: a pending core agent has no session, so no topic gates its uploads: a remote connection stages files before
    /// `session.create` (the gate is the project-level one of `session.create`); a real agent's id still needs its topic.
    @Test func aRemotePendingUploadNeedsNoTopic() async throws {
        try await Rig.run { rig in
            let peer = try await rig.pairedPeer()
            let pending = AgentID(host: Rig.host, local: UUID().uuidString.lowercased())
            let data = Data("draft".utf8)
            let begin = AttachmentBeginParams(agentID: pending, name: "d.txt", mimeType: "text/plain", size: Int64(data.count), projectID: Rig.project)
            guard case .attachmentUpload(let upload) = try await peer.request(.attachmentBegin(begin)) else { Issue.record("begin refused"); return }
            try await peer.transport.send(UploadChunk(uploadID: upload.uploadID, offset: 0, bytes: data).frame())
            let info = AttachmentInfo(id: AttachmentID(hashing: data), name: "d.txt", kind: .file, mimeType: "text/plain", size: Int64(data.count))
            #expect(try await peer.request(.attachmentFinish(AttachmentUploadTarget(uploadID: upload.uploadID))) == .attachment(info))
            #expect(await rig.service.store.info(info.id, in: try rig.service.store.location(project: Rig.project, agent: pending)) == info)
            // The existing agent's id under a project is refused, never reaching its session's files without the topic.
            let existing = AttachmentBeginParams(agentID: rig.agent, name: "d.txt", mimeType: "text/plain", size: 1, projectID: Rig.project)
            try await expectRefused(peer, .attachmentBegin(existing), code: .invalidRequest)
        }
    }
}
