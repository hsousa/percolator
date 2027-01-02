import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// #1732 (ADR 0078): an agent asks for a project, the person answers, the agent hears it. Real git over local repositories.
@Suite(.timeLimit(.minutes(1))) struct ProjectRequestTests {
    private struct Rig {
        let f: ManagerFixture
        let project: Project
        let session: Session
        let cloner: ProjectCloner
        let creator: ProjectCreator
        /// Below home but outside what macOS guards, symlinks resolved.
        var code: URL { f.temp.url.canonicalized.appending(path: "Code") }

        func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: code.appending(path: name).path) }
        func makeFolder(_ name: String) throws -> String {
            let url = code.appending(path: name)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url.canonicalized.path
        }
        func ask(
            _ kind: ProjectRequest.Kind, path: String? = nil, url: String? = nil, name: String? = nil, space: String? = nil, parent: String? = nil,
            reason: String = "I need it", from session: SessionID? = nil
        ) async throws -> ProjectRequested {
            try await f.manager.requestProject(
                ProjectRequestParams(sessionID: session ?? self.session.id, kind: kind, path: path, url: url, name: name, space: space, parent: parent, reason: reason),
                agent: session == nil ? self.session.agents.first?.id : nil)
        }
        /// What the person is still asked; `stored`: also what its agent is still to hear.
        func requests(_ session: SessionID? = nil) async -> [ProjectRequest] { await stored(session).filter { $0.state != .answered } }
        func stored(_ session: SessionID? = nil) async -> [ProjectRequest] { await f.store.session(session ?? self.session.id)?.projectRequests ?? [] }
        func answer(
            _ request: ProjectRequest, _ answer: SpawnApprovalAnswer = .allow, path: String? = nil, name: String? = nil, space: SpaceID? = nil,
            parent: String? = nil, git: Bool? = nil
        ) async throws {
            try await f.manager.answerProjectRequest(ProjectRequestAnswerParams(
                sessionID: session.id, requestID: request.id, answer: answer, path: path ?? request.path, name: name, space: space, parent: parent, git: git))
        }
        func refusal(_ body: () async throws -> some Any) async -> ProtocolError? {
            do { _ = try await body() } catch { return error as? ProtocolError }
            return nil
        }
        /// What the agent was told, whichever turn said it.
        func heard(_ text: String) async throws -> String? { try await f.fake.waitForStdinLine(containing: text) }
        func addSpace(_ name: String) async throws -> SpaceID {
            let id = SpaceID(host: ManagerFixture.host, local: name.lowercased())
            _ = try await f.manager.applySidebar(SidebarApplyParams(ops: [.createSpace(id, name: name, icon: .letter, color: .gray, index: 1)]))
            return id
        }
        func stop() async {
            let agents = await f.allSessions().flatMap { $0.agents.map(\.id) }
            await f.agents.stop(agents)
            f.temp.remove()
        }
    }

    private static let address = "https://git.test/acme/widgets"

    /// `config`: after the identity; `$REPO` is the fixture's repository, which `address` reads from.
    private func rig(identity: Bool = true) async throws -> Rig {
        let f = try await ManagerFixture.make()
        await f.store.ensureSpace(host: ManagerFixture.host)
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.rootSession(in: project.id, named: "asks")
        let config = f.temp.url.appending(path: "gitconfig")
        let user = identity ? "[user]\n\tname = Ada\n\temail = ada@example.com\n" : ""
        try "\(user)[url \"file://\(f.repo.path)\"]\n\tinsteadOf = \(Self.address)\n".write(to: config, atomically: true, encoding: .utf8)
        let (cloner, creator) = await Daemon.makeProjectMakers(
            registry: f.registry, testConfig: config, base: { ["PATH": "/usr/bin:/bin", "HOME": f.temp.url.path] }, manager: f.manager, store: f.store,
            keepAwake: nil)
        await f.manager.setProjectRequestHost(ProjectRequestHost(home: f.temp.url, syncedHomeFolders: { ["documents"] }))
        for index in 0..<3 { try f.fake.enqueue(FakeLine.textTurn(reply: "ok \(index)")) }
        return Rig(f: f, project: project, session: session, cloner: cloner, creator: creator)
    }

    // MARK: Folder

    @Test func anAllowedFolderBecomesAProjectAndTheAgentHearsIt() async throws {
        let r = try await rig()
        let (path, work) = (try r.makeFolder("notes"), try await r.addSpace("Work"))
        let asked = try await r.ask(.folder, path: path, name: "My notes", space: "work", reason: "They hold\nthe spec")
        let request = try #require(await r.requests().first)
        #expect(asked.requestID == request.id && asked.project == nil)
        #expect(request.path == path && request.reason == "They hold the spec" && request.space == work && request.risk == nil && request.isPending)
        #expect(request.agentID == r.session.agents.first?.id)
        #expect(await r.f.store.projects.count == 1, "nothing happens before the answer")

        try await r.answer(request, name: "Their name", space: work)
        let added = try #require(await r.f.store.projects.first { $0.path == path })
        #expect(added.name == "Their name" && added.detected?.name == nil)
        #expect(await r.f.store.snapshot.sidebar?.space(containing: added.id) == work)
        #expect(await r.requests().isEmpty)
        let line = try #require(try await r.heard("The person allowed your project request"))
        #expect(line.contains(added.id.description) && line.contains("Their name") && line.contains("Work") && line.contains("notes"))
        #expect(line.contains(ChildEvent.marker) && !line.contains("child sessions"))
        await r.stop()
    }

    @Test func aDenyAddsNothingAndTheAgentHearsIt() async throws {
        let r = try await rig()
        let path = try r.makeFolder("notes")
        _ = try await r.ask(.folder, path: path)
        try await r.answer(try #require(await r.requests().first), .deny)
        #expect(await r.requests().isEmpty)
        #expect(await r.f.store.projects.count == 1)
        #expect(try await r.heard("The person denied your request to add")?.contains("notes") == true)
        await r.stop()
    }

    /// The repository around the folder is what gets added, so that is what the person is asked about; a project already: no card.
    @Test func aFolderInsideAProjectAnswersWithThatProject() async throws {
        let r = try await rig()
        let inside = r.f.repo.appending(path: "sub")
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        for path in [r.f.repo.path, inside.path] {
            let answer = try await r.ask(.folder, path: path, name: "Other name")
            #expect(answer.requestID == nil && answer.project?.id == r.project.id && answer.project?.name == r.project.name, "\(path)")
            #expect(answer.project?.space == "Main")
        }
        #expect(await r.requests().isEmpty)
        await r.stop()
    }

    @Test func theWorkTreesRootIsShownWithItsRisk() async throws {
        let r = try await rig()
        let root = try await GitFixture.makeRepository(in: r.f.temp.url, name: "outer")
        let sub = root.appending(path: "a/b")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        _ = try await r.ask(.folder, path: sub.path)
        _ = try await r.ask(.folder, path: "~")
        let requests = await r.requests()
        #expect(requests.map(\.path) == [root.canonicalized.path, r.f.temp.url.canonicalized.path])
        #expect(requests.map(\.risk) == [nil, .home])
        await r.stop()
    }

    /// The agent can change the folder while the card waits: the person allows what they saw or nothing.
    @Test func aFolderThatBecameAnotherIsShownAgain() async throws {
        let r = try await rig()
        let path = try r.makeFolder("outer/inner")
        _ = try await r.ask(.folder, path: path)
        let request = try #require(await r.requests().first)
        #expect(await r.refusal { try await r.answer(request, path: "/") }?.message.contains("changed") == true)
        try await Git().run(["init"], in: r.code.appending(path: "outer"))
        #expect(await r.refusal { try await r.answer(request) }?.message.contains("changed") == true)
        let now = try #require(await r.requests().first)
        #expect(now.isPending && now.id == request.id && now.path == r.code.appending(path: "outer").path)
        #expect(await r.f.store.projects.count == 1)
        try await r.answer(now)
        #expect(await r.f.store.projects.contains { $0.path == now.path })
        await r.stop()
    }

    /// Looking into it would raise a prompt on a Mac nobody may be at.
    @Test func aGuardedFolderIsAskedAboutUnopened() async throws {
        let r = try await rig()
        let missing = r.f.temp.url.appending(path: "Documents/gone").path
        _ = try await r.ask(.folder, path: missing)
        let request = try #require(await r.requests().first)
        #expect(request.path == missing && request.risk == .iCloud)
        #expect(await r.refusal { try await r.answer(request) }?.message.contains("Not a directory") == true)
        #expect(await r.requests().first?.isPending == true)
        await r.stop()
    }

    // MARK: Create

    @Test func anAllowActsOnThePersonsValues() async throws {
        let r = try await rig()
        let work = try await r.addSpace("Work")
        _ = try await r.ask(.create, name: "agents-name", parent: r.code.path)
        let request = try #require(await r.requests().first)
        #expect(request.name == "agents-name" && request.parent == r.code.path)
        try await r.answer(request, name: "mine", space: work, parent: r.code.appending(path: "deep/er").path)
        #expect(r.exists("deep/er/mine/.git") && !r.exists("agents-name"))
        let added = try #require(await r.f.store.projects.first { $0.name == "mine" })
        #expect(await r.f.store.snapshot.sidebar?.space(containing: added.id) == work)
        #expect(try await r.heard("The person allowed your project request")?.contains("“mine”") == true)
        await r.stop()
    }

    @Test func whatCantBeCreatedKeepsWaitingAndTheAgentHearsNothing() async throws {
        let r = try await rig(identity: false)
        _ = try await r.ask(.create, name: "app")
        let request = try #require(await r.requests().first)
        #expect(request.parent == nil)
        #expect(await r.refusal { try await r.answer(request, name: "app") }?.message == "Choose a location")
        #expect(await r.refusal { try await r.answer(request, name: " ", parent: r.code.path) }?.message == "Give the project a name")
        #expect(await r.refusal { try await r.answer(request, name: "app", parent: r.code.path) }?.code == .gitIdentityMissing)
        #expect(await r.requests().first?.isPending == true)
        #expect(!r.exists("app"))
        #expect(await r.f.manager.pendingChildEventCount(for: r.session.id) == 0)
        try await r.answer(request, name: "app", parent: r.code.path, git: false)
        #expect(r.exists("app") && !r.exists("app/.git"))
        await r.stop()
    }

    // MARK: Clone

    @Test func anAllowedCloneIsAddedUnderTheNameGiven() async throws {
        let r = try await rig()
        _ = try await r.ask(.clone, url: Self.address + "/", name: "Widgets!")
        let request = try #require(await r.requests().first)
        try await r.answer(request, name: request.name, parent: r.code.path)
        #expect(await waitFor { await r.requests().isEmpty })
        let added = try #require(await r.f.store.projects.first { $0.name == "Widgets!" })
        #expect(added.path == r.code.appending(path: "widgets").path && added.isGitRepository)
        #expect(try await r.heard("The person allowed your project request")?.contains(added.id.description) == true)
        await r.stop()
    }

    @Test func aCloneThatFailsWaitsAgainAndTheAgentHearsWhy() async throws {
        let r = try await rig()
        _ = try await r.ask(.clone, url: "https://git.test/acme/widgets-gone.git")
        // The mapped address: no such repository behind it.
        let request = try #require(await r.requests().first)
        try await r.answer(request, parent: r.code.path)
        #expect(await waitFor { await r.requests().first?.failure != nil })
        let failed = try #require(await r.requests().first)
        #expect(failed.isPending && failed.cloneID == nil && failed.parent == r.code.path)
        #expect(!r.exists("widgets-gone"))
        #expect(try await r.heard("but it failed")?.contains("clone https://git.test/acme/widgets-gone") == true)
        #expect(await waitFor { await r.f.store.projectClones.isEmpty }, "it would fail in Add Project too")
        #expect(await r.f.store.projects.count == 1)
        try await r.answer(failed, .deny)
        #expect(await r.requests().isEmpty)
        await r.stop()
    }

    // MARK: Hostile requests

    @Test func whatAnAgentSaysIsCleanedOrRefused() async throws {
        let r = try await rig()
        let path = try r.makeFolder("x")
        for url in ["ext::sh -c id", "--upload-pack=x", "file:///etc", "https://me:secret@git.test/a/b", "nonsense", ""] {
            #expect(await r.refusal { try await r.ask(.clone, url: url) }?.code == .invalidRequest, "\(url)")
        }
        for name in ["../up", "a/b", "..", " ", "\u{202E}"] {
            #expect(await r.refusal { try await r.ask(.create, name: name) }?.code == .invalidRequest, "\(name)")
        }
        for folder in ["relative", "/tmp/\u{202E}gpj", "/tmp/a\nb", path + "/missing", "/" + String(repeating: "a", count: 2000)] {
            #expect(await r.refusal { try await r.ask(.folder, path: folder) }?.code == .invalidRequest, "\(folder)")
        }
        #expect(await r.refusal { try await r.ask(.create, name: "x", parent: "/tmp/\u{200B}x") }?.code == .invalidRequest)
        #expect(await r.refusal { try await r.ask(.folder, path: path, reason: " \u{200B}\n") }?.code == .invalidRequest)
        #expect(await r.refusal { try await r.ask(.folder, path: path, space: "Nowhere") }?.message.contains("Main") == true)
        #expect(await r.requests().isEmpty)

        // A link whose target hides its name.
        let odd = try r.makeFolder("odd\u{202E}name")
        let link = r.code.appending(path: "link")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: odd)
        #expect(await r.refusal { try await r.ask(.folder, path: link.path) }?.code == .invalidRequest)

        _ = try await r.ask(.folder, path: path, name: "a\u{202E}b", reason: "Allow\u{2028}this\u{202E} " + String(repeating: "x", count: 999))
        let request = try #require(await r.requests().first)
        #expect(request.name == "ab" && request.reason.hasPrefix("Allow this x") && request.reason.count == ProjectRequest.maxReasonLength)
        await r.stop()
    }

    @Test func requestsAreCapped() async throws {
        let r = try await rig()
        let first = try await r.ask(.create, name: "a")
        #expect(try await r.ask(.create, name: "a", reason: "again").requestID == first.requestID)
        _ = try await r.ask(.create, name: "b")
        _ = try await r.ask(.create, name: "c")
        #expect(await r.refusal { try await r.ask(.create, name: "d") }?.code == .personDenied)
        for index in 0..<2 {
            let other = try await r.f.rootSession(in: r.project.id, named: "other \(index)")
            for name in ["a", "b", "c"].prefix(index == 0 ? 3 : 2) { _ = try await r.ask(.create, name: name, from: other.id) }
            guard index == 1 else { continue }
            #expect(await r.refusal { try await r.ask(.create, name: "c", from: other.id) }?.code == .personDenied, "the host holds 8")
        }
        await r.stop()
    }

    // MARK: Who may

    @Test func onlyAnAgentAsksAndOnlyThePersonAnswers() async throws {
        let r = try await rig()
        let handler = RequestHandler(manager: r.f.manager, store: r.f.store, agents: r.f.agents, terminals: r.f.terminals, hostID: ManagerFixture.host, gate: .test)
        let scope = ToolScope(sessionID: r.session.id, agentID: try #require(r.session.agents.first).id)
        let ask = Request.sessionRequestProject(ProjectRequestParams(sessionID: r.session.id, kind: .create, name: "a", reason: "r"))
        guard case let .projectRequested(asked) = await handler.handle(ask, connection: UUID(), isRemote: false, scope: scope) else {
            Issue.record("an agent couldn't ask")
            return
        }
        let allow = Request.sessionAnswerProjectRequest(ProjectRequestAnswerParams(
            sessionID: r.session.id, requestID: try #require(asked.requestID), answer: .allow, name: "a", parent: r.code.path))
        #expect(PersonOnly.candidate(allow) == .answer && PersonOnly.candidate(ask) == nil)
        let answeredItself = await handler.handle(allow, connection: UUID(), isRemote: false, scope: scope)
        #expect(answeredItself == .failure(ToolScope.denied(allow)), "an agent approved its own request")
        guard case let .failure(notAnAgent) = await handler.handle(ask) else { Issue.record("asked without an agent"); return }
        #expect(notAnAgent.code == .permissionDenied)
        #expect(await r.requests().first?.isPending == true && !r.exists("a"))
        #expect(await handler.handle(allow) == .accepted)
        #expect(r.exists("a"))
        // It is answered: a second device's answer finds nothing.
        guard case let .failure(error) = await handler.handle(allow) else { Issue.record("answered twice"); return }
        #expect(error.code == .notFound)
        await r.stop()
    }

    // MARK: Gone before the answer

    @Test func anArchivedSessionsRequestsEnd() async throws {
        let r = try await rig()
        _ = try await r.ask(.create, name: "a")
        let request = try #require(await r.requests().first)
        _ = try await r.f.manager.archiveSession(SessionArchiveParams(sessionID: r.session.id, removeWorktree: false, force: true, stopWork: true))
        #expect(await r.requests().isEmpty)
        #expect(await r.refusal { try await r.answer(request, name: "a", parent: r.code.path) }?.code == .notFound)
        #expect(await r.refusal { try await r.ask(.create, name: "b") }?.code == .invalidRequest)
        #expect(!r.exists("a"))
        await r.stop()
    }

    /// The agent's process is gone; the request isn't, and its conversation still hears the answer.
    @Test func aStoppedAgentHearsTheAnswerInItsNextTurn() async throws {
        let r = try await rig()
        _ = try await r.ask(.create, name: "a")
        await r.f.agents.stop(r.session.agents.map(\.id))
        try await r.answer(try #require(await r.requests().first), name: "a", parent: r.code.path)
        #expect(try await r.heard("The person allowed your project request") != nil)
        await r.stop()
    }

    /// What a daemon that went mid-way leaves: a waiting request waits on, one being added is there or waits again.
    @Test func aRestartSettlesWhatWasBeingAdded() async throws {
        let r = try await rig()
        let (host, now) = (ManagerFixture.host, ManagerFixture.now)
        let added = try await r.f.manager.addProject(path: try r.makeFolder("done"))
        _ = try await r.f.store.updateSession(r.session.id) {
            $0.projectRequests = [
                ProjectRequest(id: "waits", kind: .create, name: "w", reason: "r", requestedAt: now),
                ProjectRequest(id: "made", kind: .create, name: "done", parent: r.code.path, reason: "r", requestedAt: now, state: .working),
                ProjectRequest(id: "cut", kind: .clone, url: Self.address, parent: r.code.path, reason: "r", requestedAt: now, state: .working, cloneID: "c"),
            ]
        }
        await r.f.manager.settleProjectRequests()
        let left = await r.requests()
        #expect(left.map(\.id) == ["waits", "cut"] && left.allSatisfy { $0.isPending && $0.cloneID == nil })
        #expect(left.last?.failure?.kind == .interrupted && added.id.host == host)
        #expect(await r.f.manager.pendingChildEventCount(for: r.session.id) == 1, "told once it can take a turn")
        await r.f.manager.deliverAllChildEvents()
        #expect(try await r.heard("The person allowed your project request")?.contains(added.id.description) == true)
        await r.stop()
    }

    /// A daemon that restarts before the agent's turn: the answers stay with the session, and the next daemon tells them.
    @Test func anAnswerNobodyHeardOutlivesTheDaemon() async throws {
        let r = try await rig()
        _ = try await r.ask(.create, name: "a")
        _ = try await r.ask(.create, name: "b")
        let asked = await r.requests()
        await r.f.manager.setDraining(true)
        try await r.answer(try #require(asked.first), name: "a", parent: r.code.path)
        try await r.answer(try #require(asked.last), .deny)
        #expect(await r.requests().isEmpty)
        #expect(await r.stored().map(\.state) == [.answered, .answered])
        #expect(await r.refusal { try await r.answer(try #require(asked.first), name: "a", parent: r.code.path) }?.code == .notFound)
        // The next daemon: its events are empty, the session isn't.
        await r.f.manager.dropChildEvents(of: r.session.id)
        await r.f.manager.settleProjectRequests()
        #expect(await r.f.manager.pendingChildEventCount(for: r.session.id) == 2)
        await r.f.manager.setDraining(false)
        await r.f.manager.deliverAllChildEvents()
        let line = try #require(try await r.heard("The person allowed your project request"))
        #expect(line.contains("The person denied your request"))
        #expect(await waitFor { await r.stored().isEmpty }, "told once")
        await r.stop()
    }

    /// One being added takes no second answer; what was added and removed again before its agent heard is not told.
    @Test func whatIsUnderWayIsNotAnsweredAndARemovedProjectNotTold() async throws {
        let r = try await rig()
        let now = ManagerFixture.now
        let working = ProjectRequest(id: "w", kind: .create, name: "w", parent: r.code.path, reason: "r", requestedAt: now, state: .working)
        let gone = ProjectRequest(
            id: "g", kind: .create, name: "g", reason: "r", requestedAt: now, state: .answered, projectID: ProjectID(host: ManagerFixture.host, local: "gone"))
        _ = try await r.f.store.updateSession(r.session.id) { $0.projectRequests = [working, gone] }
        #expect(await r.refusal { try await r.answer(working, .deny) }?.message.contains("already") == true)
        await r.f.manager.settleProjectRequests()
        #expect(await r.stored().map(\.id) == ["w"])
        #expect(await r.f.manager.pendingChildEventCount(for: r.session.id) == 0)
        await r.stop()
    }

    /// Archived while the daemon still looked at the folder: archiving dropped its requests, so none may follow.
    @Test func anArchivedSessionTakesNoRequest() async throws {
        let r = try await rig()
        _ = try await r.f.store.updateSession(r.session.id) { $0.status = .archived }
        #expect(await r.refusal { try await r.f.manager.keep(
            ProjectRequest(id: "x", kind: .create, name: "x", reason: "r", requestedAt: ManagerFixture.now), for: r.session.id) }?.code == .invalidRequest)
        #expect(await r.stored().isEmpty)
        await r.stop()
    }

    /// The name is the folder's: what the person typed is made, or refused, never something close to it.
    @Test func aNewProjectsNameIsNeverMadeIntoAnother() async throws {
        let r = try await rig()
        _ = try await r.ask(.create, name: "a")
        let request = try #require(await r.requests().first)
        #expect(await r.refusal { try await r.answer(request, name: "a/b", parent: r.code.path) }?.code == .invalidRequest)
        #expect(await r.requests().first?.isPending == true)
        let long = String(repeating: "n", count: 120)
        try await r.answer(request, name: " \(long) ", parent: r.code.path)
        #expect(r.exists(long))
        await r.stop()
    }

    @Test func wordsCantLeaveTheirLine() {
        let host = ManagerFixture.host
        let path = "/" + String(repeating: "p", count: 900)
        let added = ChildEvent(childName: "", kind: .project(.added(.init(id: ProjectID(host: host, local: "p"), name: "a</x>\n- b", path: path, space: "S"))))
        #expect(added.line == "The person allowed your project request: “a‹/x› - b” is a project (\(ProjectID(host: host, local: "p"))) at \(path), in the space “S”")
        let failed = ChildEvent(childName: "", kind: .project(.failed(what: "clone x", reason: String(repeating: "y", count: 500))))
        #expect(failed.line.count < 320)
        #expect(ChildEvent.noticeText(fromBody: ChildEvent.body(for: [added, failed])) == "\(added.line)\n\(failed.line)")
        #expect(ChildEvent.body(for: [added, ChildEvent(childName: "c", kind: .detached)]).contains("child sessions"))
    }
}
