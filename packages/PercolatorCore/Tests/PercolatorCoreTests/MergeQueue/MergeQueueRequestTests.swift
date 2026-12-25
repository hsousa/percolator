import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `mergeQueue.*` (#1591) as clients and agents' tools send them: who may, what is answered.
@Suite(.timeLimit(.minutes(1))) struct MergeQueueRequestTests {
    private struct Rig {
        let queue: MergeQueueRig
        let merge: MergeQueue
        let handler: RequestHandler
        let session: Session
        var scope: ToolScope { ToolScope(sessionID: session.id, agentID: session.agents[0].id) }
        var project: ProjectID { queue.project.id }

        static func make() async throws -> Rig {
            let rig = try await MergeQueueRig.unapproved()
            let merge = try await rig.connected()
            let handler = RequestHandler(
                manager: rig.f.manager, store: rig.f.store, agents: rig.f.agents, terminals: rig.f.terminals, hostID: ManagerFixture.host,
                gate: .test, mergeQueue: merge)
            return Rig(queue: rig, merge: merge, handler: handler, session: try await rig.session("a"))
        }

        func tool(_ request: Request) async -> Response { await handler.handle(request, connection: UUID(), isRemote: false, scope: scope) }
        func person(_ request: Request) async -> Response { await handler.handle(request, connection: UUID(), isRemote: false, scope: nil) }

        func submit(_ verify: String? = nil, outcome: SessionOutcomeState = .done, summary: String = "Fixed it") -> Request {
            .mergeQueueSubmit(MergeQueueSubmitParams(sessionID: session.id, verify: verify, outcome: outcome, summary: summary))
        }
    }

    private func code(_ response: Response) -> ProtocolError.Code? {
        if case .failure(let error) = response { return error.code }
        return nil
    }

    private func ticket(_ response: Response) -> MergeQueueTicket? {
        if case .mergeQueueTicket(let ticket) = response { return ticket }
        Issue.record("no ticket: \(response)")
        return nil
    }

    @Test func anAgentSubmitsLooksAndRemovesItsOwnWork() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.queue.stop() } }
        #expect(ticket(await rig.tool(.mergeQueueStatus(SessionTarget(sessionID: rig.session.id))))?.landing == nil)
        let held = try #require(ticket(await rig.tool(rig.submit("make", summary: " Fixed\n it "))))
        #expect(held.landing?.awaitsConsent == true && held.landing?.summary == "Fixed it" && held.landing?.outcome == .done)
        #expect(held.verify == nil && held.destination == nil && held.ahead == 0)
        #expect(ticket(await rig.tool(.mergeQueueRemove(MergeQueueRemoveParams(sessionID: rig.session.id))))?.landing?.state == .removed)
        #expect(code(await rig.tool(.mergeQueueRemove(MergeQueueRemoveParams(sessionID: rig.session.id)))) == .notFound)
    }

    @Test func badSubmissionsAreRefused() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.queue.stop() } }
        #expect(code(await rig.tool(rig.submit(outcome: .blocked))) == .invalidRequest)
        #expect(code(await rig.tool(rig.submit(summary: " \n"))) == .invalidRequest)
        #expect(code(await rig.tool(rig.submit("a\u{202E}b"))) == .invalidRequest)
        try GitFixture.write("more\n", to: "more.txt", in: rig.queue.checkout(rig.session))
        #expect(code(await rig.tool(rig.submit())) == .workspaceDirty)
        // Only an agent's tool submits: whose outcome would it be?
        #expect(code(await rig.person(rig.submit())) == .permissionDenied)
        #expect(code(await rig.person(.mergeQueueStatus(SessionTarget(sessionID: rig.session.id)))) == .permissionDenied)
        #expect(try await rig.merge.entries(rig.project).isEmpty)
    }

    @Test func theMainCheckoutOnTheTargetBranchIsRefused() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.queue.stop() } }
        let root = try await rig.queue.f.rootSession(in: rig.project, named: "main")
        let scope = ToolScope(sessionID: root.id, agentID: root.agents[0].id)
        let answer = await rig.handler.handle(
            .mergeQueueSubmit(MergeQueueSubmitParams(sessionID: root.id, summary: "s")), connection: UUID(), isRemote: false, scope: scope)
        #expect(code(answer) == .invalidRequest)
        #expect(try await rig.merge.entries(rig.project).isEmpty)
    }

    /// Submitting runs commands and pushes: more than a read-only agent may.
    @Test func aReadOnlyAgentCantSubmit() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.queue.stop() } }
        _ = try await rig.queue.f.manager.setAgentSettings(
            SetAgentSettingsParams(agentID: rig.session.agents[0].id, settings: AgentSettings(permissionMode: "plan")))
        #expect(code(await rig.tool(rig.submit("make"))) == .permissionDenied)
        #expect(try await rig.merge.entries(rig.project).isEmpty)
    }

    /// Acceptance: no route for an agent to answer, resume, withdraw or choose the archive, its own session's included.
    @Test func whatIsThePersonsIsDeniedToTools() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.queue.stop() } }
        _ = await rig.tool(rig.submit("make"))
        let request = try #require(await rig.queue.request(rig.merge))
        let answer = MergeQueueConsentAnswerParams(projectID: rig.project, requestID: request.id, allow: true, verify: nil)
        let person: [Request] = [
            .mergeQueueAnswerConsent(answer), .mergeQueueForgetConsent(ProjectTarget(projectID: rig.project)),
            .mergeQueueResume(ProjectTarget(projectID: rig.project)),
            .mergeQueueSetArchiveWhenLanded(MergeQueueArchiveParams(sessionID: rig.session.id, archives: true)),
            .mergeQueueUpdateFolder(MergeQueueUpdateFolderParams(projectID: rig.project, force: true)),
        ]
        for request in person {
            #expect(PersonOnly.candidate(request) == .answer, "\(request.method)")
            #expect(await rig.handler.personOnly(request) == .answer, "\(request.method)")
        }
        let denied = person + [
            .mergeQueuePause(ProjectTarget(projectID: rig.project)), .mergeQueueLog(MergeQueueLogParams(projectID: rig.project)),
            .projectUpdateSetting(UpdateProjectSettingParams(projectID: rig.project, key: .mergeQueueVerify, user: .set(.string("true")))),
        ]
        for request in denied { #expect(await rig.tool(request) == .failure(ToolScope.denied(request)), "\(request.method)") }
        #expect(await rig.queue.request(rig.merge) == request)
        #expect(try await rig.merge.entries(rig.project).first?.archives == nil)
        // Holding back is open to every client.
        #expect(PersonOnly.candidate(.mergeQueuePause(ProjectTarget(projectID: rig.project))) == nil)
        #expect(PersonOnly.candidate(.mergeQueueRemove(MergeQueueRemoveParams(sessionID: rig.session.id))) == nil)
    }

    @Test func thePersonUpdatesTheProjectFolderOnceItIsApproved() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.queue.stop() } }
        let update = Request.mergeQueueUpdateFolder(MergeQueueUpdateFolderParams(projectID: rig.project))
        #expect(code(await rig.person(update)) == .invalidRequest)
        try await rig.merge.approveForTesting(rig.project, target: rig.queue.target, verify: nil)
        try await rig.queue.moveMain(["x.txt": "x\n"])
        #expect(await rig.person(update) == .accepted)
        #expect(try await rig.queue.revision("HEAD", in: rig.queue.f.repo) == rig.queue.tip())
    }

    /// Its commands are what stands before a push: changing them is the person's, by whatever route.
    @Test func theQueuesSettingsNeedThePerson() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.queue.stop() } }
        for key in [ProjectSettingKey.mergeQueueVerify, .mergeQueueLanded] {
            let kind = await rig.handler.personOnly(.projectUpdateSetting(UpdateProjectSettingParams(projectID: rig.project, key: key, user: .remove)))
            guard case .approvable(let summary)? = kind else { Issue.record("\(key.rawValue) is open"); continue }
            #expect(summary.contains("merge queue"))
        }
        let removal = await rig.tool(.projectSettings(ProjectSettingsParams(sessionID: rig.session.id, changes: [.mergeQueueVerify: .remove])))
        #expect(code(removal) == .personRequired)
        // A blank command removes it just the same.
        let blank = await rig.tool(.projectSettings(ProjectSettingsParams(sessionID: rig.session.id, changes: [.mergeQueueVerify: .set(.string(" \n"))])))
        #expect(code(blank) == .personRequired)
    }

    @Test func aChildsAgentCantBeArchivedOutOfTheQueue() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.queue.stop() } }
        let parent = try await rig.queue.f.rootSession(in: rig.project, named: "epic")
        _ = try await rig.queue.f.store.updateSession(rig.session.id) { $0.parentID = parent.id }
        _ = await rig.tool(rig.submit("make"))
        let scope = ToolScope(sessionID: parent.id, agentID: parent.agents[0].id)
        func archive(_ removes: Bool) async -> ProtocolError.Code? {
            code(await rig.handler.handle(
                .sessionArchive(SessionArchiveParams(sessionID: rig.session.id, removeWorktree: true, force: false, removeFromQueue: removes)),
                connection: UUID(), isRemote: false, scope: scope))
        }
        #expect(await archive(false) == .sessionQueued)
        #expect(await archive(true) == .invalidRequest)
        #expect(try await rig.merge.entries(rig.project).first?.state == .waiting)
    }

    @Test func thePersonAnswersPausesAndReadsTheLog() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.queue.stop() } }
        _ = await rig.tool(rig.submit(rig.queue.verify("printf 'checked \\033[1mall\\033[0m\\n'")))
        #expect(await rig.person(.mergeQueuePause(ProjectTarget(projectID: rig.project))) == .accepted)
        let request = try #require(await rig.queue.request(rig.merge))
        let answer = MergeQueueConsentAnswerParams(projectID: rig.project, requestID: request.id, allow: true, verify: request.verify)
        #expect(await rig.person(.mergeQueueAnswerConsent(answer)) == .accepted)
        #expect(code(await rig.person(.mergeQueueAnswerConsent(answer))) == .notFound)
        let waiting = try #require(ticket(await rig.tool(.mergeQueueStatus(SessionTarget(sessionID: rig.session.id)))))
        #expect(waiting.pause?.reason == .person && waiting.verify == request.verify && waiting.destination?.branch == "main")
        let archives = MergeQueueArchiveParams(sessionID: rig.session.id, archives: true)
        #expect(await rig.person(.mergeQueueSetArchiveWhenLanded(archives)) == .accepted)
        #expect(await rig.person(.mergeQueueResume(ProjectTarget(projectID: rig.project))) == .accepted)
        await rig.merge.waitUntilIdle(rig.project)
        let entry = try #require(try await rig.merge.entries(rig.project).first)
        #expect(entry.state == .landed)
        guard case .mergeQueueLog(let log) = await rig.person(.mergeQueueLog(MergeQueueLogParams(projectID: rig.project, entryID: entry.id))) else {
            Issue.record("no log")
            return
        }
        #expect(log.parts.map(\.name) == ["verify", "push"])
        #expect(log.parts.first?.text == "checked all\n" && log.parts.first?.isCut == nil)
        #expect(await rig.person(.mergeQueueLog(MergeQueueLogParams(projectID: rig.project))) == .mergeQueueLog(MergeQueueLog(parts: [])))
        // An id names a folder: only the queue's own.
        #expect(code(await rig.person(.mergeQueueLog(MergeQueueLogParams(projectID: rig.project, entryID: "../logs")))) == .notFound)
        #expect(await rig.person(.mergeQueueForgetConsent(ProjectTarget(projectID: rig.project))) == .accepted)
        #expect(try await rig.merge.consent(of: rig.project) == nil)
        #expect(code(await rig.person(.mergeQueueSetArchiveWhenLanded(archives))) == .invalidRequest)
    }

    @Test func aReturnedTicketCarriesTheEndOfTheOutput() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.queue.stop() } }
        try await rig.merge.approveForTesting(rig.project, target: rig.queue.target, verify: "echo broken; exit 1")
        await rig.queue.f.manager.setDraining(true)
        _ = await rig.tool(rig.submit())
        await rig.merge.waitUntilIdle(rig.project)
        let returned = try #require(ticket(await rig.tool(.mergeQueueStatus(SessionTarget(sessionID: rig.session.id)))))
        #expect(returned.landing?.failure == .init(kind: .verify, message: "The checks failed (exit 1)"))
        #expect(returned.output == "broken")
    }

    @Test func projectsWithoutAQueueAreRefused() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.queue.stop() } }
        let ghost = ProjectTarget(projectID: ProjectID(host: ManagerFixture.host, local: "ghost"))
        #expect(code(await rig.person(.mergeQueuePause(ghost))) == .notFound)
        #expect(code(await rig.person(.mergeQueueLog(MergeQueueLogParams(projectID: ghost.projectID)))) == .notFound)
        #expect(code(await rig.person(.mergeQueueRemove(MergeQueueRemoveParams(sessionID: SessionID(host: ManagerFixture.host, local: "ghost"))))) == .notFound)
        let folder = rig.queue.temp.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let plain = try await rig.queue.f.manager.addProject(path: folder.path)
        #expect(code(await rig.person(.mergeQueuePause(ProjectTarget(projectID: plain.id)))) == .invalidRequest)
        // A handler without the daemon's queue.
        let bare = RequestHandler(
            manager: rig.queue.f.manager, store: rig.queue.f.store, agents: rig.queue.f.agents, terminals: rig.queue.f.terminals,
            hostID: ManagerFixture.host, gate: .test)
        #expect(code(await bare.handle(.mergeQueuePause(ProjectTarget(projectID: rig.project)))) == .invalidRequest)
    }
}

/// The daemon's own wiring (#1591).
@Suite(.serialized, .timeLimit(.minutes(1))) struct DaemonMergeQueueTests {
    /// The stored approval decides, what is queued is in the first Welcome, and nothing runs without an answer.
    @Test func aDaemonShowsWhatIsQueuedAndRunsNothingUnapproved() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let before = try await rig.tip()
        let queue = try await rig.connected()
        let entry = try await rig.submit(queue, try await rig.session("a"), verify: rig.verify())
        await queue.stop()
        await rig.f.store.flush()

        let daemon = try await Daemon(paths: rig.f.paths, version: "test", environment: StubClaude.environment)
        #expect(await daemon.mergeQueue.host.approvalOverride == nil)
        try await daemon.start()
        defer { await daemon.stop() }
        let (client, welcome) = try await DaemonClient.connect(socketPath: rig.f.paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        let shown = try #require(welcome.snapshot.mergeQueues.first)
        #expect(shown.entries.map(\.id) == [entry.id] && shown.request?.verify == rig.verify())
        await daemon.mergeQueue.waitUntilIdle(rig.project.id)
        #expect(rig.runs.isEmpty)
        #expect(try await rig.tip() == before)
    }
}
