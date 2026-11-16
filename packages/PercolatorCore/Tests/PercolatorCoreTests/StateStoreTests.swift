import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct StateStoreTests {
    static let host = HostID(rawValue: "test")

    func makeSession(_ local: String, project: ProjectID, at seconds: TimeInterval) -> Session {
        let date = Date(timeIntervalSince1970: seconds)
        return Session(
            id: SessionID(host: Self.host, local: local), projectID: project, name: local, workspace: .root,
            status: .idle, agents: [], createdAt: date, lastActivityAt: date
        )
    }

    @Test func persistsAndReloadsProjectsAndSessions() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        try paths.createDirectories()

        let project = Project(id: ProjectID(host: Self.host, local: "p1"), name: "snout", path: "/x/snout", isGitRepository: true)
        let store = StateStore(paths: paths, hub: EventHub())
        try await store.addProject(at: project.path) { project }
        try await store.insert(makeSession("b", project: project.id, at: 2))
        try await store.insert(makeSession("a", project: project.id, at: 1))

        let reloaded = StateStore(paths: paths, hub: EventHub())
        try await reloaded.load()
        #expect(await reloaded.projects == [project])
        #expect(await reloaded.sessions(in: project.id).map(\.name) == ["a", "b"])
        #expect(await reloaded.snapshot.sessions.count == 2)
        #expect(FileManager.default.fileExists(atPath: paths.projectDirectory(project.id).appending(path: "sessions.json").path))
    }

    @Test func projectsWithTheSameNameAreOrderedByID() async throws {
        let (temp, _, _, store) = try makeStore()
        defer { temp.remove() }
        for local in ["z", "m", "a", "q"] {
            let project = Project(id: ProjectID(host: Self.host, local: local), name: "same", path: "/x/\(local)", isGitRepository: true)
            try await store.addProject(at: project.path) { project }
        }
        #expect(await store.projects.map(\.id.local) == ["a", "m", "q", "z"])
    }

    @Test func updatingASessionReplacesItAndPublishes() async throws {
        let (temp, _, hub, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        let events = hub.subscribe()
        try await store.addProject(at: project.path) { project }
        let session = makeSession("a", project: project.id, at: 1)
        try await store.insert(session)
        let updated = try await store.updateSession(session.id) { $0.status = .archived }
        #expect(updated.status == .archived)
        #expect(await store.sessions(in: project.id).count == 1)
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == SequencedEvent(seq: 1, event: .projectUpserted(project)))
        let added = await iterator.next()
        #expect(added?.seq == 2)
        guard case let .sidebar(layout)? = added?.event else { Issue.record("expected a sidebar event"); return }
        #expect(layout.entries == [.project(project.id)])
        #expect(await iterator.next() == SequencedEvent(seq: 3, event: .sessionUpserted(session)))
        // The new session joins the project's session order.
        #expect(await iterator.next()?.event.name == "sidebar")
        #expect(await iterator.next() == SequencedEvent(seq: 5, event: .sessionUpserted(updated)))
        let state = await store.welcomeState()
        #expect(state.seq == 5)
        #expect(state.epoch == hub.epoch)
        #expect(state.snapshot.sessions == [updated])
    }

    @Test func aStoredLayoutIsReconciledWhenTheSessionChanges() async throws {
        let (temp, _, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let t1 = TerminalID(host: Self.host, local: "t1")
        let t2 = TerminalID(host: Self.host, local: "t2")
        let info1 = TerminalInfo(id: t1, name: "zsh", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0))
        let info2 = TerminalInfo(id: t2, name: "zsh", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0))
        var session = makeSession("a", project: project.id, at: 1)
        session.terminals = [info1]
        session.layout = SessionLayout(bottom: [.terminal(t1)])
        try await store.insert(session)
        let updated = try await store.updateSession(session.id) { $0.terminals = [info2] }
        #expect(updated.layout?.bottom == [.terminal(t2)])
    }

    @Test func aSessionWithoutALayoutStaysWithoutOne() async throws {
        let (temp, _, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let session = makeSession("a", project: project.id, at: 1)
        try await store.insert(session)
        let updated = try await store.updateSession(session.id) { $0.status = .archived }
        #expect(updated.layout == nil)
    }

    @Test func applyLayoutStartsFromTheDefaultPersistsAndPublishes() async throws {
        let (temp, paths, hub, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let agent = AgentID(host: Self.host, local: "ag")
        var session = makeSession("a", project: project.id, at: 1)
        session.agents = [Agent(id: agent, conversationID: nil, previousConversationIDs: [])]
        try await store.insert(session)
        let events = hub.subscribe()
        let updated = try await store.applyLayout(.openTab(.diff, in: .main, at: nil), to: session.id)
        #expect(updated.layout?.main == [.agent(agent), .diff])
        await store.flush()

        let reloaded = StateStore(paths: paths, hub: EventHub())
        try await reloaded.load()
        #expect(await reloaded.session(session.id)?.layout == updated.layout)

        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next()?.event == .sessionUpserted(updated))
        #expect(hub.lastSeq == 5)
    }

    @Test func applyLayoutPropagatesEngineErrors() async throws {
        let (temp, _, hub, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let session = makeSession("a", project: project.id, at: 1)
        try await store.insert(session)
        let seq = hub.lastSeq
        let ghost = TerminalID(host: Self.host, local: "ghost")
        await #expect(throws: ProtocolError.self) {
            try await store.applyLayout(.openTab(.terminal(ghost), in: .bottom, at: nil), to: session.id)
        }
        #expect(hub.lastSeq == seq)
        #expect(await store.session(session.id)?.layout == nil)
    }

    @Test func applyLayoutBatchAppliesInOrderAndPublishesOnce() async throws {
        let (temp, _, hub, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let terminals = ["t1", "t2", "t3"].map { TerminalID(host: Self.host, local: $0) }
        var session = makeSession("a", project: project.id, at: 1)
        session.terminals = terminals.map { TerminalInfo(id: $0, name: "zsh", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0)) }
        try await store.insert(session)
        let seq = hub.lastSeq
        let updated = try await store.applyLayout([
            .moveTab(.terminal(terminals[2]), to: .bottom, at: 0), .moveTab(.terminal(terminals[0]), to: .bottom, at: 2),
        ], to: session.id)
        #expect(updated.layout?.bottom == [.terminal(terminals[2]), .terminal(terminals[1]), .terminal(terminals[0])])
        #expect(hub.lastSeq == seq + 1)
    }

    @Test func applyLayoutBatchIsAllOrNothing() async throws {
        let (temp, _, hub, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let session = makeSession("a", project: project.id, at: 1)
        try await store.insert(session)
        let seq = hub.lastSeq
        let ghost = TerminalID(host: Self.host, local: "ghost")
        await #expect(throws: ProtocolError.self) {
            try await store.applyLayout([.openTab(.diff, in: .main, at: nil), .openTab(.terminal(ghost), in: .bottom, at: nil)], to: session.id)
        }
        #expect(hub.lastSeq == seq)
        #expect(await store.session(session.id)?.layout == nil)
    }

    @Test func addingAKnownPathReturnsTheExistingProject() async throws {
        let (temp, _, hub, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let again = try await store.addProject(at: project.path) { makeProject("p2") }
        #expect(again == project)
        #expect(hub.lastSeq == 2)  // the project, then its place in the order; the repeat adds nothing
    }

    @Test func updatingAnUnknownSessionThrows() async throws {
        let (temp, _, _, store) = try makeStore()
        defer { temp.remove() }
        let id = SessionID(host: Self.host, local: "nope")
        await #expect(throws: StateError.unknownSession(id)) { try await store.updateSession(id) { $0.status = .idle } }
    }

    /// #728: +/− from the Diff watch are set in the store's own turn, from what the writer reads there: two writers (a
    /// refresh and a Diff publish) can't put back an older value they read before suspending.
    @Test(.timeLimit(.minutes(1))) func gitPlusMinusIsAdjustedInTheStoresTurn() async throws {
        let (temp, _, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let session = makeSession("a", project: project.id, at: 1)
        try await store.insert(session)

        // Nothing to adjust before a summary exists.
        #expect(await store.updateGit(session.id) { $0.additions = 9 } == nil)
        #expect(await store.session(session.id)?.git == nil)

        let published = try await store.setGit(session.id, GitSummary(branch: "main", additions: 1)) { $0.additions = 7 }
        #expect(published?.git == GitSummary(branch: "main", additions: 7))
        #expect(await store.updateGit(session.id) { $0.deletions = 2 }?.git == GitSummary(branch: "main", additions: 7, deletions: 2))
        #expect(await store.updateGit(session.id) { $0.deletions = 2 } == nil) // unchanged: nothing published
        #expect(await store.updateGit(SessionID(host: session.id.host, local: "gone")) { $0.additions = 1 } == nil)
    }

    /// `Session.git` is derived: it goes out to clients but never reaches sessions.json.
    @Test(.timeLimit(.minutes(1))) func setGitPublishesButDoesNotPersist() async throws {
        let (temp, paths, hub, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let session = makeSession("a", project: project.id, at: 1)
        try await store.insert(session)
        let sessionsFile = paths.projectDirectory(project.id).appending(path: "sessions.json")
        let before = try Data(contentsOf: sessionsFile)
        let events = hub.subscribe()

        let summary = GitSummary(branch: "main", additions: 3, deletions: 1, dirtyFiles: 2)
        let published = try await store.setGit(session.id, summary)
        #expect(published?.git == summary)
        #expect(await store.session(session.id)?.git == summary)
        #expect(try await store.setGit(session.id, summary) == nil) // unchanged: nothing published
        #expect(try Data(contentsOf: sessionsFile) == before)

        var iterator = events.makeAsyncIterator()
        var expected = session
        expected.git = summary
        #expect(await iterator.next()?.event == .sessionUpserted(expected))
        #expect(hub.lastSeq == 5) // project, sidebar, insert, sidebar, setGit

        let reloaded = StateStore(paths: paths, hub: EventHub())
        try await reloaded.load()
        #expect(await reloaded.session(session.id)?.git == nil)
    }

    @Test func savingAnotherChangeDoesNotWriteGit() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let session = makeSession("a", project: project.id, at: 1)
        try await store.insert(session)
        let other = makeSession("b", project: project.id, at: 2)
        try await store.insert(other)
        try await store.setGit(session.id, GitSummary(branch: "main", additions: 1))
        try await store.setGit(other.id, GitSummary(branch: "wt", deletions: 4))

        let updated = try await store.updateSession(session.id) { $0.name = "renamed" }
        #expect(updated.git?.additions == 1) // memory keeps it
        await store.flush()
        let text = try String(contentsOf: paths.projectDirectory(project.id).appending(path: "sessions.json"), encoding: .utf8)
        #expect(text.contains("renamed"))
        #expect(!text.contains("\"git\""))
        #expect(!text.contains("additions"))

        let reloaded = StateStore(paths: paths, hub: EventHub())
        try await reloaded.load()
        #expect(await reloaded.sessions(in: project.id).allSatisfy { $0.git == nil })
    }

    /// A late `refresh` result must not bring `git` back onto a session archived or gone missing in between.
    @Test(arguments: [SessionStatus.archived, .missing])
    func settingGitOnANonLiveSessionChangesNothing(status: SessionStatus) async throws {
        let (temp, _, hub, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        var session = makeSession("a", project: project.id, at: 1)
        session.status = status
        try await store.insert(session)
        let seq = hub.lastSeq

        let published = try await store.setGit(session.id, GitSummary(branch: "main", additions: 3))
        #expect(published == nil)
        #expect(await store.session(session.id)?.git == nil)
        #expect(hub.lastSeq == seq)
    }

    @Test func settingGitOfAnUnknownSessionThrows() async throws {
        let (temp, _, _, store) = try makeStore()
        defer { temp.remove() }
        let id = SessionID(host: Self.host, local: "nope")
        await #expect(throws: StateError.unknownSession(id)) { try await store.setGit(id, nil) }
    }

    /// Files written before fractional-second dates (#36) carry whole-second timestamps; they load unchanged.
    @Test func loadsSessionsWrittenWithWholeSecondDates() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let sessions = [makeSession("a", project: project.id, at: 100), makeSession("b", project: project.id, at: 200)]
        for session in sessions { try await store.insert(session) }
        let file = paths.projectDirectory(project.id).appending(path: "sessions.json")
        let written = try String(contentsOf: file, encoding: .utf8)
        #expect(written.contains(".000Z"))
        try Data(written.replacingOccurrences(of: ".000Z", with: "Z").utf8).write(to: file)

        let reloaded = StateStore(paths: paths, hub: EventHub())
        let issues = try await reloaded.load()
        #expect(issues.isEmpty)
        #expect(await reloaded.sessions(in: project.id) == sessions)
    }

    /// Sessions created in the same instant come back in id order from `sessions(in:)`, `snapshot` and the persisted file.
    @Test func sessionsCreatedAtTheSameInstantAreOrderedByID() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        for local in ["z", "m", "a", "q"] { try await store.insert(makeSession(local, project: project.id, at: 5)) }
        let expected = ["a", "m", "q", "z"]
        #expect(await store.sessions(in: project.id).map(\.id.local) == expected)
        #expect(await store.snapshot.sessions.map(\.id.local) == expected)

        let file = paths.projectDirectory(project.id).appending(path: "sessions.json")
        struct File: Decodable { var sessions: [Session] }
        let stored = try PercolatorJSON.decoder().decode(File.self, from: Data(contentsOf: file))
        #expect(stored.sessions.map(\.id.local) == expected)
    }

    /// An inserted session's `createdAt` keeps only what the files and wire carry (ms), so sessions created within one
    /// millisecond order the same live, after a reload and on a client: by id.
    @Test(.timeLimit(.minutes(1))) func insertedSessionsKeepWirePrecisionSoOrderSurvivesAReload() async throws {
        let (temp, paths, hub, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let events = hub.subscribe()
        // Same millisecond (rounds to .123); "z" is the earlier instant, "a" sorts first by id.
        try await store.insert(makeSession("z", project: project.id, at: 1_800_000_000.1231))
        try await store.insert(makeSession("a", project: project.id, at: 1_800_000_000.1233))
        let live = await store.sessions(in: project.id)
        #expect(live.map(\.id.local) == ["a", "z"])
        #expect(await store.snapshot.sessions.map(\.id.local) == ["a", "z"])
        for session in live {
            let decoded = try PercolatorJSON.decoder().decode(Session.self, from: PercolatorJSON.encoder().encode(session))
            #expect(decoded.createdAt == session.createdAt)
        }
        // The published copy is the stored one.
        var iterator = events.makeAsyncIterator()
        var published: [Session] = []
        while published.count < 2, let item = await iterator.next() {
            if case .sessionUpserted(let session) = item.event { published.append(session) }
        }
        #expect(published.sorted { $0.id.description < $1.id.description }.map(\.createdAt) == live.map(\.createdAt))

        let reloaded = StateStore(paths: paths, hub: EventHub())
        try await reloaded.load()
        // (Only `createdAt` is cut: `lastActivityAt` keeps sub-ms precision in memory.)
        let back = await reloaded.sessions(in: project.id)
        #expect(back.map(\.id) == live.map(\.id))
        #expect(back.map(\.createdAt) == live.map(\.createdAt))
    }

    @Test func loadingAnEmptyRootIsFine() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let store = StateStore(paths: PercolatorPaths(root: temp.url.appending(path: "nothing-here")), hub: EventHub())
        try await store.load()
        #expect(await store.projects.isEmpty)
    }

    /// A removal that crashed between moving a project's folder aside and deleting it leaves it under `removed-projects/`:
    /// the next load deletes it and loads the rest.
    @Test func loadSweepsWhatARemovalLeftBehind() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        try paths.createDirectories()
        let project = Project(id: ProjectID(host: Self.host, local: "p1"), name: "snout", path: "/x/snout", isGitRepository: true)
        let store = StateStore(paths: paths, hub: EventHub())
        try await store.addProject(at: project.path) { project }
        let leftover = paths.root.appending(path: "removed-projects/p0-abcdef12", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: leftover.appending(path: "project.json"))

        let reloaded = StateStore(paths: paths, hub: EventHub())
        try await reloaded.load()
        #expect(await reloaded.projects == [project])
        #expect(!FileManager.default.fileExists(atPath: paths.root.appending(path: "removed-projects").path))
    }

    func makeStore() throws -> (TempDir, PercolatorPaths, EventHub, StateStore) {
        let temp = try TempDir()
        let paths = PercolatorPaths(root: temp.url)
        try paths.createDirectories()
        let hub = EventHub()
        // These suites count publishes per change; coalescing has its own (`StateStoreUpsertTests`, #630).
        return (temp, paths, hub, StateStore(paths: paths, hub: hub, upsertWindow: .zero))
    }

    func makeProject(_ local: String) -> Project {
        Project(id: ProjectID(host: Self.host, local: local), name: local, path: "/x/\(local)", isGitRepository: false)
    }

    @Test func filesAreVersioned() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        try await store.insert(makeSession("a", project: project.id, at: 1))
        for name in ["project.json", "sessions.json"] {
            let data = try Data(contentsOf: paths.projectDirectory(project.id).appending(path: name))
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            #expect(object?["version"] as? Int == StateStore.schemaVersion)
        }
    }

    @Test func legacyConversationKeysLoadAndPersistRewritesNeutralKeys() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        var session = makeSession("a", project: project.id, at: 1)
        let agentID = AgentID(host: Self.host, local: "ag")
        session.agents = [Agent(id: agentID, conversationID: "c1", previousConversationIDs: ["c0"])]
        try await store.insert(session)
        let file = paths.projectDirectory(project.id).appending(path: "sessions.json")
        // Rename the agent's keys in the parsed file (never a text replace, which could touch any value that matches).
        var stored = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var sessions = try #require(stored["sessions"] as? [[String: Any]])
        var agents = try #require(sessions[0]["agents"] as? [[String: Any]])
        let current = try #require(agents[0]["conversationID"])
        let previous = try #require(agents[0]["previousConversationIDs"])
        agents[0]["conversationID"] = nil
        agents[0]["previousConversationIDs"] = nil
        agents[0]["claudeSessionID"] = current
        agents[0]["previousClaudeSessionIDs"] = previous
        sessions[0]["agents"] = agents
        stored["sessions"] = sessions
        try JSONSerialization.data(withJSONObject: stored).write(to: file)

        let reloaded = StateStore(paths: paths, hub: EventHub())
        try await reloaded.load()
        let loaded = try #require(await reloaded.sessions(in: project.id).first?.agents.first)
        #expect(loaded.conversationID == "c1")
        #expect(loaded.previousConversationIDs == ["c0"])

        _ = try await reloaded.updateSession(session.id) { $0.name = "renamed" }
        await reloaded.flush()
        let rewritten = try String(contentsOf: file, encoding: .utf8)
        #expect(rewritten.contains("\"conversationID\""))
        #expect(rewritten.contains("\"previousConversationIDs\""))
        #expect(!rewritten.contains("claudeSessionID"))
        #expect(!rewritten.contains("previousClaudeSessionIDs"))
    }

    /// A `project.json` from a build with the withdrawn automatic icon (`{"automatic": true}` plus the `iconAutomatic`
    /// marker) loads: the icon reads as unset, the rest of `userSettings` stays (#133).
    @Test func theWithdrawnAutomaticIconLoadsAsNoIcon() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        var configured = makeProject("p1")
        configured.userSettings = ProjectUserSettings(tint: "#112233")
        let project = configured
        try await store.addProject(at: project.path) { project }
        let file = paths.projectDirectory(project.id).appending(path: "project.json")
        var stored = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var body = try #require(stored["project"] as? [String: Any])
        var settings = try #require(body["userSettings"] as? [String: Any])
        settings["icon"] = ["automatic": true]
        settings["iconAutomatic"] = true
        body["userSettings"] = settings
        stored["project"] = body
        try JSONSerialization.data(withJSONObject: stored).write(to: file)

        let reloaded = StateStore(paths: paths, hub: EventHub())
        let issues = try await reloaded.load()
        #expect(issues.isEmpty)
        let loaded = try #require(await reloaded.project(project.id))
        #expect(loaded.userSettings?.icon == nil)
        #expect(loaded.userSettings?.tint == "#112233")
    }

    @Test func corruptProjectFileIsQuarantinedAndTheRestLoads() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let good = makeProject("good")
        let bad = makeProject("bad")
        try await store.addProject(at: good.path) { good }
        try await store.addProject(at: bad.path) { bad }
        let badDirectory = paths.projectDirectory(bad.id)
        try Data("garbage".utf8).write(to: badDirectory.appending(path: "project.json"))

        let reloaded = StateStore(paths: paths, hub: EventHub())
        let issues = try await reloaded.load()
        #expect(await reloaded.projects == [good])
        #expect(issues.count == 1)
        let names = try FileManager.default.contentsOfDirectory(atPath: badDirectory.path)
        #expect(!names.contains("project.json"))
        #expect(names.contains { $0.hasPrefix("project.json.corrupt-") })
    }

    @Test func corruptSessionsFileKeepsTheProject() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        try await store.insert(makeSession("a", project: project.id, at: 1))
        try Data("{".utf8).write(to: paths.projectDirectory(project.id).appending(path: "sessions.json"))

        let reloaded = StateStore(paths: paths, hub: EventHub())
        let issues = try await reloaded.load()
        #expect(await reloaded.projects == [project])
        #expect(await reloaded.sessions(in: project.id).isEmpty)
        #expect(issues.count == 1)
    }

    @Test func corruptFileThatCannotBeMovedKeepsItsProjectUnloaded() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let directory = paths.projectDirectory(project.id)
        let file = directory.appending(path: "sessions.json")
        let corrupt = Data("{".utf8)
        try corrupt.write(to: file)
        #expect(chmod(directory.path, 0o500) == 0)
        defer { chmod(directory.path, 0o700) }

        let reloaded = StateStore(paths: paths, hub: EventHub())
        let issues = try await reloaded.load()
        #expect(await reloaded.projects.isEmpty)
        #expect(!issues.isEmpty)
        #expect(try Data(contentsOf: file) == corrupt)
    }

    @Test func newerSessionsFileSkipsItsProject() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let file = paths.projectDirectory(project.id).appending(path: "sessions.json")
        let newer = #"{"version": 99, "sessions": []}"#
        try Data(newer.utf8).write(to: file)

        let reloaded = StateStore(paths: paths, hub: EventHub())
        let issues = try await reloaded.load()
        // Not loading the project means no later save can overwrite the newer file.
        #expect(await reloaded.projects.isEmpty)
        #expect(issues.count == 2)
        #expect(try String(contentsOf: file, encoding: .utf8) == newer)
    }

    @Test(arguments: ["../evil", "a/b", ".hidden", "with space", "nul\u{0}byte"])
    func aProjectWithAnUnsafeIDIsSkippedWithAnIssue(unsafe: String) async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let good = makeProject("good")
        let edited = makeProject("edited")
        try await store.addProject(at: good.path) { good }
        try await store.addProject(at: edited.path) { edited }
        let file = paths.projectDirectory(edited.id).appending(path: "project.json")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var project = try #require(object["project"] as? [String: Any])
        project["id"] = "\(Self.host):\(unsafe)"
        try JSONSerialization.data(withJSONObject: ["version": 1, "project": project]).write(to: file)

        let reloaded = StateStore(paths: paths, hub: EventHub())
        let issues = try await reloaded.load()
        #expect(await reloaded.projects == [good])
        #expect(issues.count == 1)
        #expect(issues.first?.message.contains("not a safe file name") == true)
    }

    @Test func newerSchemaIsSkippedAndLeftAlone() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let file = paths.projectDirectory(project.id).appending(path: "project.json")
        let newer = #"{"version": 99, "project": {"future": true}}"#
        try Data(newer.utf8).write(to: file)

        let reloaded = StateStore(paths: paths, hub: EventHub())
        let issues = try await reloaded.load()
        #expect(await reloaded.projects.isEmpty)
        #expect(issues.count == 1)
        #expect(try String(contentsOf: file, encoding: .utf8) == newer)
    }

    @Test func sessionsOfAnotherProjectAreSkipped() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        let other = makeProject("p2")
        try await store.addProject(at: project.path) { project }
        try await store.addProject(at: other.path) { other }
        try await store.insert(makeSession("a", project: other.id, at: 1))
        // Plant p2's sessions file in p1's directory.
        try FileManager.default.copyItem(
            at: paths.projectDirectory(other.id).appending(path: "sessions.json"),
            to: paths.projectDirectory(project.id).appending(path: "sessions.json")
        )
        let reloaded = StateStore(paths: paths, hub: EventHub())
        let issues = try await reloaded.load()
        #expect(await reloaded.sessions(in: project.id).isEmpty)
        #expect(await reloaded.sessions(in: other.id).count == 1)
        #expect(issues.count == 1)
    }

    @Test func savingASessionOfAnUnknownProjectThrows() async throws {
        let (temp, _, _, store) = try makeStore()
        defer { temp.remove() }
        let session = makeSession("a", project: ProjectID(host: Self.host, local: "nope"), at: 1)
        await #expect(throws: StateError.unknownProject(session.projectID)) { try await store.insert(session) }
        #expect(await store.session(session.id) == nil)
    }

    @Test func failedWriteLeavesMemoryUnchanged() async throws {
        let (temp, paths, hub, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let seqBefore = hub.lastSeq
        let directory = paths.projectDirectory(project.id)
        #expect(chmod(directory.path, 0o500) == 0)
        defer { chmod(directory.path, 0o700) }
        let session = makeSession("a", project: project.id, at: 1)
        await #expect(throws: (any Error).self) { try await store.insert(session) }
        #expect(await store.session(session.id) == nil)
        #expect(hub.lastSeq == seqBefore)
    }
    @Test(.timeLimit(.minutes(1))) func settingAccountsPublishesThemAndTheWelcomeSnapshotIncludesThem() async throws {
        let (temp, _, hub, store) = try makeStore()
        defer { temp.remove() }
        let events = hub.subscribe()
        let accounts = [Account(id: "work", label: "Work", createdAt: Date(timeIntervalSince1970: 1))]
        await store.setAccounts(accounts, defaultAccountIDs: [:], revision: 1)
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == SequencedEvent(seq: 1, event: .accountsUpdated(accounts)))
        let state = await store.welcomeState()
        #expect(state.seq == 1)
        #expect(state.snapshot.accounts == accounts)
        // The same list again changes nothing and publishes nothing.
        await store.setAccounts(accounts, defaultAccountIDs: [:], revision: 1)
        #expect(hub.lastSeq == 1)
    }

    /// Publishers read the list on one actor and apply it on this one, so an older list can arrive after a newer one:
    /// it must not revert the mirror.
    @Test(.timeLimit(.minutes(1))) func aStaleAccountListNeverRevertsANewerOne() async throws {
        let (temp, _, hub, store) = try makeStore()
        defer { temp.remove() }
        let older = [Account(id: "work", label: "Work", createdAt: Date(timeIntervalSince1970: 1))]
        var newer = older
        newer[0].needsReauth = true
        await store.setAccounts(newer, defaultAccountIDs: [:], revision: 5)
        let seq = hub.lastSeq
        await store.setAccounts(older, defaultAccountIDs: [:], revision: 4)
        #expect(await store.welcomeState().snapshot.accounts == newer)
        #expect(hub.lastSeq == seq)
        // A later revision still applies.
        await store.setAccounts(older, defaultAccountIDs: [:], revision: 6)
        #expect(await store.welcomeState().snapshot.accounts == older)
    }

    /// Rewrites the stored project.json with `slashCommands` set to `names` (removed when nil), as a hand edit would.
    func writeSlashCommands(_ names: [String]?, of project: Project, paths: PercolatorPaths) throws {
        let url = paths.projectDirectory(project.id).appending(path: "project.json")
        var file = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        var stored = file["project"] as! [String: Any]
        stored["slashCommands"] = names
        file["project"] = stored
        try JSONSerialization.data(withJSONObject: file).write(to: url)
    }

    @Test func aHandEditedSlashCommandListLoadsSanitized() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let filler = (0..<600).map { "cmd\($0)" }
        try writeSlashCommands(["/deploy", "deploy", "bad\u{07}name", "review", "/review"] + filler, of: project, paths: paths)

        let reloaded = StateStore(paths: paths, hub: EventHub())
        try await reloaded.load()
        let names = try #require(await reloaded.projects.first?.claudeSlashCommands)
        #expect(names.count == SlashCommandList.maxCount)
        #expect(Array(names.prefix(3)) == ["deploy", "review", "cmd0"])
        #expect(!names.contains { $0.hasPrefix("/") || $0.contains("\u{07}") })
        #expect(Set(names).count == names.count)
    }

    @Test func aStoredPerProviderListDropsAProviderWithNothingValid() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let url = paths.projectDirectory(project.id).appending(path: "project.json")
        var file = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var stored = try #require(file["project"] as? [String: Any])
        stored["slashCommands"] = ["claude": ["/deploy"], "codex": ["/", ""]]
        file["project"] = stored
        try JSONSerialization.data(withJSONObject: file).write(to: url)

        let reloaded = StateStore(paths: paths, hub: EventHub())
        try await reloaded.load()
        #expect(await reloaded.projects.first?.slashCommands == [.claude: ["deploy"]])
    }

    @Test func aStoredPerProviderListKeepsAtMostTheProviderCapClaudeFirst() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let url = paths.projectDirectory(project.id).appending(path: "project.json")
        var file = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var stored = try #require(file["project"] as? [String: Any])
        var lists: [String: [String]] = ["claude": ["/deploy"]]
        for index in 0..<(StateStore.maxSlashCommandProviders + 3) { lists["p\(index)"] = ["c\(index)"] }
        stored["slashCommands"] = lists
        file["project"] = stored
        try JSONSerialization.data(withJSONObject: file).write(to: url)

        let reloaded = StateStore(paths: paths, hub: EventHub())
        try await reloaded.load()
        let loaded = try #require(await reloaded.projects.first?.slashCommands)
        #expect(loaded.count == StateStore.maxSlashCommandProviders)
        #expect(loaded[.claude] == ["deploy"])
        #expect(loaded["p0"] == ["c0"])
    }

    @Test func aStoredListWithNothingValidLoadsAsNoList() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        try writeSlashCommands(["/", "", "a\u{202E}b"], of: project, paths: paths)

        let reloaded = StateStore(paths: paths, hub: EventHub())
        try await reloaded.load()
        #expect(await reloaded.projects.first?.slashCommands == nil)
    }

    @Test func aProjectFileWithoutASlashCommandListLoadsWithNone() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        try writeSlashCommands(nil, of: project, paths: paths)

        let reloaded = StateStore(paths: paths, hub: EventHub())
        try await reloaded.load()
        #expect(await reloaded.projects == [project])
        #expect(await reloaded.projects.first?.slashCommands == nil)
    }
}
