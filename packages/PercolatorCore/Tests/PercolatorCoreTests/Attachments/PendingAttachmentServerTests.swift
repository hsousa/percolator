import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #907 (ADR 0021): uploads under a client-minted core agent id, `session.create` taking them, move and discard.
@Suite(.timeLimit(.minutes(1))) struct PendingAttachmentServerTests {
    struct Rig {
        let f: ManagerFixture
        let server: DaemonServer
        let socket: URL
        let project: Project

        static func make() async throws -> Rig {
            let f = try await ManagerFixture.make(recordTurns: true)
            let project = try await f.manager.addProject(path: f.repo.path)
            // The agents' own store, as the daemon wires it: one holds registry for uploads and for move/discard.
            let service = AttachmentService(store: f.attachmentStore, locate: { [store = f.store] agent in
                guard let session = await store.session(containingAgent: agent) else { return nil }
                return (session.projectID, session.id)
            })
            let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
            let socket = f.temp.url.appending(path: "d.sock")
            let server = DaemonServer(socketPath: socket, handler: handler, hub: f.hub, sessions: f.store, attachments: service)
            try await server.start()
            return Rig(f: f, server: server, socket: socket, project: project)
        }

        func client() async throws -> RawClient {
            let client = try await RawClient.connect(socket)
            _ = try await client.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test)))
            return client
        }

        func teardown() async {
            await server.stop()
            f.temp.remove()
        }

        func newID() -> AgentID { AgentID(host: ManagerFixture.host, local: UUID().uuidString.lowercased()) }

        func location(_ agent: AgentID, project: ProjectID? = nil) throws -> AttachmentLocation {
            try f.attachmentStore.location(project: project ?? self.project.id, agent: agent)
        }

        /// A whole upload (begin, one chunk, finish) under a pending id.
        func upload(_ client: RawClient, _ agent: AgentID, _ data: Data, name: String = "a.txt", project: ProjectID? = nil) async throws -> AttachmentInfo {
            let begin = AttachmentBeginParams(agentID: agent, name: name, mimeType: "text/plain", size: Int64(data.count), projectID: project ?? self.project.id)
            guard case .attachmentUpload(let upload) = try await client.request(.attachmentBegin(begin)).0 else {
                Issue.record("begin refused"); throw CancellationError()
            }
            try await client.sendRaw(UploadChunk(uploadID: upload.uploadID, offset: 0, bytes: data).frame())
            guard case .attachment(let info) = try await client.request(.attachmentFinish(AttachmentUploadTarget(uploadID: upload.uploadID))).0 else {
                Issue.record("finish refused"); throw CancellationError()
            }
            return info
        }

        func sessionCount() async -> Int { await f.store.listedSessions(in: project.id).count }
    }

    static func code(_ response: Response) -> ProtocolError.Code? {
        if case .failure(let error) = response { error.code } else { nil }
    }

    @Test func aPendingUploadThenCreateSendsTheImageWithTheFirstPrompt() async throws {
        let rig = try await Rig.make()
        let client = try await rig.client()
        defer { client.close() }
        let agent = rig.newID()
        let png = AttachmentFileTests.png()
        let info = try await rig.upload(client, agent, png, name: "shot.png")
        #expect(info.kind == .image)
        #expect(FileManager.default.fileExists(atPath: try rig.location(agent).directory.path), "stored under the final dir")
        try rig.f.fake.enqueue(FakeLine.textTurn(reply: "ok"))
        let created = try await rig.f.manager.createSession(SessionCreateParams(
            projectID: rig.project.id, name: "", workspace: .root, prompt: "look [Image #1]", agentID: agent,
            attachments: [PromptAttachment(number: 1, id: info.id)]))
        #expect(created.promptError == nil)
        #expect(created.session.agents.map(\.id) == [agent], "the core agent has the minted id")
        #expect(try await rig.f.fake.waitForStdinLine(containing: #""type":"image""#) != nil)
        let location = try rig.location(agent)
        let sent = AttachmentIndex.load(location.directory)
        guard case .entries(let entries) = sent else { Issue.record("no index"); return }
        #expect(entries[info.id]?.sentAt != nil, "delivery recorded: the sweep never takes it")
        await rig.teardown()
    }

    @Test func aRefusedCreateKeepsTheFilesAndARetryWithTheSameIDSucceeds() async throws {
        let rig = try await Rig.make()
        let client = try await rig.client()
        defer { client.close() }
        let agent = rig.newID()
        let info = try await rig.upload(client, agent, Data("hello".utf8))
        let before = await rig.sessionCount()
        let unknown = AttachmentID(hashing: Data("never uploaded".utf8))
        let error = await #expect(throws: ProtocolError.self) {
            try await rig.f.manager.createSession(SessionCreateParams(
                projectID: rig.project.id, name: "", workspace: .root, prompt: "p", agentID: agent,
                attachments: [PromptAttachment(number: 1, id: info.id), PromptAttachment(number: 2, id: unknown)]))
        }
        #expect(error?.code == .attachmentNotFound)
        #expect(await rig.sessionCount() == before, "refused before any session or checkout")
        #expect(await rig.f.attachmentStore.info(info.id, in: try rig.location(agent)) == info, "files kept")
        try rig.f.fake.enqueue(FakeLine.textTurn(reply: "ok"))
        let created = try await rig.f.manager.createSession(SessionCreateParams(
            projectID: rig.project.id, name: "", workspace: .root, prompt: "p [File #1]", agentID: agent,
            attachments: [PromptAttachment(number: 1, id: info.id)]))
        #expect(created.session.agents.map(\.id) == [agent])
        #expect(try await rig.f.fake.waitForStdinLine(containing: "[File #1: ") != nil, "the retry's first prompt carries the file")
        await rig.teardown()
    }

    /// One id, two creates in different projects at once: exactly one wins, the other is refused (no duplicate agent id).
    @Test func twoCreatesWithOneAgentIDInDifferentProjectsCannotBothWin() async throws {
        let rig = try await Rig.make()
        let other = try await rig.f.manager.addProject(path: try await GitFixture.makeRepository(in: rig.f.temp.url, name: "second").path)
        let agent = rig.newID()
        let outcomes = await withTaskGroup(of: Bool.self) { group in
            for project in [rig.project.id, other.id] {
                group.addTask {
                    (try? await rig.f.manager.createSession(SessionCreateParams(projectID: project, name: "n", workspace: .root, agentID: agent))) != nil
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        #expect(outcomes.filter { $0 }.count == 1)
        await rig.teardown()
    }

    /// A move/discard of an id a create is taking right now is refused, never racing it.
    @Test func movePendingAndDiscardPendingRefuseAnIDACreateHolds() async throws {
        let rig = try await Rig.make()
        let agent = rig.newID()
        #expect(rig.f.agents.pendingClaims.claim(agent))
        let other = ProjectID(host: ManagerFixture.host, local: "q")
        await #expect(throws: ProtocolError.self) {
            try await rig.f.agents.movePendingAttachments(AttachmentMovePendingParams(agentID: agent, fromProjectID: rig.project.id, toProjectID: other))
        }
        await #expect(throws: ProtocolError.self) {
            try await rig.f.agents.discardPendingAttachments(AttachmentDiscardPendingParams(projectID: rig.project.id, agentID: agent))
        }
        rig.f.agents.pendingClaims.release(agent)
        try await rig.f.agents.discardPendingAttachments(AttachmentDiscardPendingParams(projectID: rig.project.id, agentID: agent))
        await rig.teardown()
    }

    /// A named create with attachments and no text still sends them (nothing to name from, but the files are the message).
    @Test func aNamedCreateWithAttachmentsAndNoTextSendsThem() async throws {
        let rig = try await Rig.make()
        let client = try await rig.client()
        defer { client.close() }
        let agent = rig.newID()
        let info = try await rig.upload(client, agent, Data("only a file".utf8))
        try rig.f.fake.enqueue(FakeLine.textTurn(reply: "ok"))
        let created = try await rig.f.manager.createSession(SessionCreateParams(
            projectID: rig.project.id, name: "files", workspace: .root, agentID: agent, attachments: [PromptAttachment(number: 1, id: info.id)]))
        #expect(created.promptError == nil)
        #expect(try await rig.f.fake.waitForStdinLine(containing: "[File #1: ") != nil)
        await rig.teardown()
    }

    /// `begin` holds the directory before it checks anything else, so a move can't slip between the check and the hold.
    @Test func aRefusedPendingBeginLeavesNoHold() async throws {
        let rig = try await Rig.make()
        let client = try await rig.client()
        defer { client.close() }
        let session = try await rig.f.manager.createSession(SessionCreateParams(projectID: rig.project.id, name: "x", workspace: .root)).session
        _ = try await client.request(.attachmentBegin(AttachmentBeginParams(
            agentID: session.agents[0].id, name: "a", mimeType: "text/plain", size: 1, projectID: rig.project.id)))
        #expect(!rig.f.attachmentStore.holds.isHeld(try rig.location(session.agents[0].id).directory))
        await rig.teardown()
    }

    @Test func createRefusesBadPendingFieldsBeforeAnySession() async throws {
        let rig = try await Rig.make()
        let existing = try await rig.f.manager.createSession(SessionCreateParams(projectID: rig.project.id, name: "x", workspace: .root)).session
        let before = await rig.sessionCount()
        let file = PromptAttachment(number: 1, id: AttachmentID(hashing: Data("a".utf8)))
        let agent = rig.newID()
        let cases: [(String, SessionCreateParams)] = [
            ("an existing agent's id", SessionCreateParams(projectID: rig.project.id, name: "n", workspace: .root, agentID: existing.agents[0].id)),
            ("a non-UUID id", SessionCreateParams(projectID: rig.project.id, name: "n", workspace: .root, agentID: AgentID(host: ManagerFixture.host, local: "abc"))),
            ("an upper-case UUID", SessionCreateParams(projectID: rig.project.id, name: "n", workspace: .root,
                                                      agentID: AgentID(host: ManagerFixture.host, local: UUID().uuidString))),
            ("another host's id", SessionCreateParams(projectID: rig.project.id, name: "n", workspace: .root,
                                                      agentID: AgentID(host: HostID(rawValue: "elsewhere"), local: UUID().uuidString.lowercased()))),
            ("attachments without an id", SessionCreateParams(projectID: rig.project.id, name: "n", workspace: .root, prompt: "p", attachments: [file])),
            ("too many", SessionCreateParams(projectID: rig.project.id, name: "n", workspace: .root, prompt: "p", agentID: agent,
                                             attachments: (1...(AttachmentLimits.maxPerPrompt + 1)).map { PromptAttachment(number: $0, id: file.id) })),
            ("a repeated number", SessionCreateParams(projectID: rig.project.id, name: "n", workspace: .root, prompt: "p", agentID: agent,
                                                      attachments: [file, file])),
            ("number zero", SessionCreateParams(projectID: rig.project.id, name: "n", workspace: .root, prompt: "p", agentID: agent,
                                                attachments: [PromptAttachment(number: 0, id: file.id)])),
        ]
        for (label, params) in cases {
            let error = await #expect(throws: ProtocolError.self, "\(label)") { try await rig.f.manager.createSession(params) }
            #expect(error?.code == .invalidRequest, "\(label)")
        }
        #expect(await rig.sessionCount() == before)
        await rig.teardown()
    }

    @Test func beginRefusesIdsThatCannotBePendingAndMissingProjects() async throws {
        let rig = try await Rig.make()
        let client = try await rig.client()
        defer { client.close() }
        let session = try await rig.f.manager.createSession(SessionCreateParams(projectID: rig.project.id, name: "x", workspace: .root)).session
        func begin(_ agent: AgentID, project: ProjectID? = nil) async throws -> ProtocolError.Code? {
            Self.code(try await client.request(.attachmentBegin(AttachmentBeginParams(
                agentID: agent, name: "a", mimeType: "text/plain", size: 1, projectID: project ?? rig.project.id))).0)
        }
        #expect(try await begin(session.agents[0].id) == .invalidRequest, "an existing agent")
        #expect(try await begin(AgentID(host: ManagerFixture.host, local: "not-a-uuid")) == .invalidRequest)
        #expect(try await begin(AgentID(host: ManagerFixture.host, local: UUID().uuidString)) == .invalidRequest, "upper case")
        #expect(try await begin(AgentID(host: HostID(rawValue: "elsewhere"), local: UUID().uuidString.lowercased())) == .invalidRequest)
        #expect(try await begin(rig.newID(), project: ProjectID(host: ManagerFixture.host, local: "gone")) == .notFound)
        await rig.teardown()
    }

    @Test func movePendingAndDiscardPendingThroughTheWire() async throws {
        let rig = try await Rig.make()
        let client = try await rig.client()
        defer { client.close() }
        let agent = rig.newID()
        let info = try await rig.upload(client, agent, Data("a".utf8))
        let other = try await rig.f.manager.addProject(path: try await GitFixture.makeRepository(in: rig.f.temp.url, name: "second").path)
        let move = AttachmentMovePendingParams(agentID: agent, fromProjectID: rig.project.id, toProjectID: other.id)
        #expect(try await client.request(.attachmentMovePending(move)).0 == .accepted)
        #expect(await rig.f.attachmentStore.info(info.id, in: try rig.location(agent, project: other.id)) == info)
        #expect(!FileManager.default.fileExists(atPath: try rig.location(agent).directory.path))
        // Back again is refused only while something is in the way; now the way is free.
        #expect(try await client.request(.attachmentMovePending(
            AttachmentMovePendingParams(agentID: agent, fromProjectID: other.id, toProjectID: rig.project.id))).0 == .accepted)
        #expect(try await client.request(.attachmentDiscardPending(AttachmentDiscardPendingParams(projectID: rig.project.id, agentID: agent))).0 == .accepted)
        #expect(!FileManager.default.fileExists(atPath: try rig.location(agent).directory.path))
        #expect(try await client.request(.attachmentDiscardPending(AttachmentDiscardPendingParams(projectID: rig.project.id, agentID: agent))).0 == .accepted,
                "unknown is no error")
        await rig.teardown()
    }

    @Test func movePendingAndDiscardPendingRefuseAnOpenUploadAnExistingTargetAndARealAgent() async throws {
        let rig = try await Rig.make()
        let client = try await rig.client()
        defer { client.close() }
        let agent = rig.newID()
        _ = try await rig.upload(client, agent, Data("a".utf8))
        let other = try await rig.f.manager.addProject(path: try await GitFixture.makeRepository(in: rig.f.temp.url, name: "second").path)
        let move = AttachmentMovePendingParams(agentID: agent, fromProjectID: rig.project.id, toProjectID: other.id)
        let discard = AttachmentDiscardPendingParams(projectID: rig.project.id, agentID: agent)
        // An open upload into it.
        guard case .attachmentUpload(let open) = try await client.request(.attachmentBegin(
            AttachmentBeginParams(agentID: agent, name: "b", mimeType: "text/plain", size: 5, projectID: rig.project.id))).0 else {
            Issue.record("begin refused"); return
        }
        #expect(Self.code(try await client.request(.attachmentMovePending(move)).0) == .invalidRequest)
        #expect(Self.code(try await client.request(.attachmentDiscardPending(discard)).0) == .invalidRequest)
        #expect(try await client.request(.attachmentCancel(AttachmentUploadTarget(uploadID: open.uploadID))).0 == .accepted)
        // A target that already has the id.
        let blocker = try rig.location(agent, project: other.id)
        try FileManager.default.createDirectory(at: blocker.directory, withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: blocker.directory.appending(path: "index.json"))
        #expect(Self.code(try await client.request(.attachmentMovePending(move)).0) == .invalidRequest)
        try FileManager.default.removeItem(at: blocker.directory)
        // An id an agent has.
        let session = try await rig.f.manager.createSession(SessionCreateParams(projectID: rig.project.id, name: "x", workspace: .root)).session
        let real = session.agents[0].id
        #expect(Self.code(try await client.request(.attachmentDiscardPending(AttachmentDiscardPendingParams(projectID: rig.project.id, agentID: real))).0) == .invalidRequest)
        #expect(Self.code(try await client.request(.attachmentMovePending(
            AttachmentMovePendingParams(agentID: real, fromProjectID: rig.project.id, toProjectID: other.id))).0) == .invalidRequest)
        #expect(try await client.request(.attachmentMovePending(move)).0 == .accepted, "free once the upload is cancelled and the target gone")
        await rig.teardown()
    }

    @Test func aDisconnectKeepsFinishedFilesAndFreesAnOpenUpload() async throws {
        let rig = try await Rig.make()
        let agent = rig.newID()
        let location = try rig.location(agent)
        let first = try await rig.client()
        let info = try await rig.upload(first, agent, Data("kept".utf8))
        guard case .attachmentUpload = try await first.request(.attachmentBegin(
            AttachmentBeginParams(agentID: agent, name: "b", mimeType: "text/plain", size: 9, projectID: rig.project.id))).0 else {
            Issue.record("begin refused"); return
        }
        #expect(rig.f.attachmentStore.holds.isHeld(location.directory))
        first.close()
        try await poll { !rig.f.attachmentStore.holds.isHeld(location.directory) }
        #expect(await rig.f.attachmentStore.info(info.id, in: location) == info, "a disconnect keeps the files")
        let second = try await rig.client()
        defer { second.close() }
        #expect(try await second.request(.attachmentDiscardPending(AttachmentDiscardPendingParams(projectID: rig.project.id, agentID: agent))).0 == .accepted)
        await rig.teardown()
    }

    @Test func aFinishedUploadReleasesItsHold() async throws {
        let rig = try await Rig.make()
        let client = try await rig.client()
        defer { client.close() }
        let agent = rig.newID()
        _ = try await rig.upload(client, agent, Data("a".utf8))
        #expect(!rig.f.attachmentStore.holds.isHeld(try rig.location(agent).directory))
        await rig.teardown()
    }
}
