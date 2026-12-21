import Foundation
import Testing
import PercolatorProtocol
import PercolatorStore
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
        #expect(try StateRows.sessions(paths).map(\.name).sorted() == ["a", "b"])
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

    /// `Session.git` is derived: it goes out to clients but never reaches its row.
    @Test(.timeLimit(.minutes(1))) func setGitPublishesButDoesNotPersist() async throws {
        let (temp, paths, hub, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let session = makeSession("a", project: project.id, at: 1)
        try await store.insert(session)
        let before = try StateRows.sessionJSON(paths, session.id)
        let events = hub.subscribe()

        let summary = GitSummary(branch: "main", additions: 3, deletions: 1, dirtyFiles: 2)
        let published = try await store.setGit(session.id, summary)
        #expect(published?.git == summary)
        #expect(await store.session(session.id)?.git == summary)
        #expect(try await store.setGit(session.id, summary) == nil) // unchanged: nothing published
        await store.flush()
        #expect(try StateRows.sessionJSON(paths, session.id) == before)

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
        let text = try #require(try StateRows.sessionJSON(paths, session.id))
        #expect(text.contains("renamed"))
        for stored in [text, try #require(try StateRows.sessionJSON(paths, other.id))] {
            #expect(!stored.contains("\"git\""))
            #expect(!stored.contains("additions"))
        }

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

    /// Payloads with whole-second timestamps (older encoders, #36) load unchanged.
    @Test func loadsSessionsWrittenWithWholeSecondDates() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let sessions = [makeSession("a", project: project.id, at: 100), makeSession("b", project: project.id, at: 200)]
        for session in sessions { try await store.insert(session) }
        for session in sessions {
            #expect(try StateRows.sessionJSON(paths, session.id)?.contains(".000Z") == true)
            try StateRows.editSessionText(paths, session.id) { $0.replacingOccurrences(of: ".000Z", with: "Z") }
        }

        let reloaded = StateStore(paths: paths, hub: EventHub())
        let issues = try await reloaded.load()
        #expect(issues.isEmpty)
        #expect(await reloaded.sessions(in: project.id) == sessions)
    }

    /// Sessions created in the same instant come back in id order from `sessions(in:)`, `snapshot` and after a reload.
    @Test func sessionsCreatedAtTheSameInstantAreOrderedByID() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        for local in ["z", "m", "a", "q"] { try await store.insert(makeSession(local, project: project.id, at: 5)) }
        let expected = ["a", "m", "q", "z"]
        #expect(await store.sessions(in: project.id).map(\.id.local) == expected)
        #expect(await store.snapshot.sessions.map(\.id.local) == expected)

        let reloaded = StateStore(paths: paths, hub: EventHub())
        try await reloaded.load()
        #expect(await reloaded.sessions(in: project.id).map(\.id.local) == expected)
        #expect(await reloaded.snapshot.sessions.map(\.id.local) == expected)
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

    /// What no project row owns goes at load (#1001): a pre-database `removed-projects/` leftover, `sidebar.json`, and a
    /// `projects/<id>/` folder of an older daemon's project or of a removal cut short after its commit. An owned
    /// folder (scrollback, logs) stays.
    @Test func loadSweepsWhatNoProjectRowOwns() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        try paths.createDirectories()
        let project = Project(id: ProjectID(host: Self.host, local: "p1"), name: "snout", path: "/x/snout", isGitRepository: true)
        let store = StateStore(paths: paths, hub: EventHub())
        try await store.addProject(at: project.path) { project }
        let owned = paths.projectDirectory(project.id).appending(path: "scrollback")
        try FileManager.default.createDirectory(at: owned, withIntermediateDirectories: true)
        let leftover = paths.root.appending(path: "removed-projects/p0-abcdef12", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
        let legacy = paths.projectsRoot.appending(path: "old", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: legacy.appending(path: "sessions.json"))
        try Data("{}".utf8).write(to: paths.root.appending(path: "sidebar.json"))

        let reloaded = StateStore(paths: paths, hub: EventHub())
        try await reloaded.load()
        #expect(await reloaded.projects == [project])
        #expect(FileManager.default.fileExists(atPath: owned.path))
        for gone in [paths.root.appending(path: "removed-projects"), legacy, paths.root.appending(path: "sidebar.json")] {
            #expect(!FileManager.default.fileExists(atPath: gone.path))
        }
    }

    /// The stores below a project's folder (attachments, scrollback, logs) never create it: an added project has one,
    /// and a load brings back one deleted by hand.
    @Test func aStoredProjectAlwaysHasItsFolder() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let folder = paths.projectDirectory(project.id)
        #expect(FileManager.default.fileExists(atPath: folder.path))
        try FileManager.default.removeItem(at: folder)

        let reloaded = StateStore(paths: paths, hub: EventHub())
        try await reloaded.load()
        #expect(FileManager.default.fileExists(atPath: folder.path))
    }

    /// After a recovery (a restored backup, an empty start) missing rows say nothing about a folder: none is swept.
    @Test func aRecoveredDatabaseSweepsNoFolder() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let newer = paths.projectsRoot.appending(path: "added-after-the-backup", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: newer, withIntermediateDirectories: true)

        let recovered = StateStore(paths: paths, hub: EventHub(), database: store.database, recovered: true)
        try await recovered.load()
        #expect(await recovered.projects == [project])
        #expect(FileManager.default.fileExists(atPath: newer.path))
    }

    /// A row that doesn't decode keeps the folder it names: it is skipped, never "unowned".
    @Test func anUnreadableProjectRowKeepsItsFolder() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let folder = paths.projectDirectory(project.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try StateRows.seedRaw(paths, project: (project.id.description, "garbage"))

        let reloaded = StateStore(paths: paths, hub: EventHub())
        try await reloaded.load()
        #expect(await reloaded.projects.isEmpty)
        #expect(FileManager.default.fileExists(atPath: folder.path))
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

    @Test func legacyConversationKeysLoadAndPersistRewritesNeutralKeys() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        var session = makeSession("a", project: project.id, at: 1)
        let agentID = AgentID(host: Self.host, local: "ag")
        session.agents = [Agent(id: agentID, conversationID: "c1", previousConversationIDs: ["c0"])]
        try await store.insert(session)
        // Rename the agent's keys in the parsed payload (never a text replace, which could touch any value that matches).
        try StateRows.editSession(paths, session.id) { stored in
            var agents = try #require(stored["agents"] as? [[String: Any]])
            let current = try #require(agents[0]["conversationID"])
            let previous = try #require(agents[0]["previousConversationIDs"])
            agents[0]["conversationID"] = nil
            agents[0]["previousConversationIDs"] = nil
            agents[0]["claudeSessionID"] = current
            agents[0]["previousClaudeSessionIDs"] = previous
            stored["agents"] = agents
        }

        let reloaded = StateStore(paths: paths, hub: EventHub())
        try await reloaded.load()
        let loaded = try #require(await reloaded.sessions(in: project.id).first?.agents.first)
        #expect(loaded.conversationID == "c1")
        #expect(loaded.previousConversationIDs == ["c0"])

        _ = try await reloaded.updateSession(session.id) { $0.name = "renamed" }
        await reloaded.flush()
        let rewritten = try #require(try StateRows.sessionJSON(paths, session.id))
        #expect(rewritten.contains("\"conversationID\""))
        #expect(rewritten.contains("\"previousConversationIDs\""))
        #expect(!rewritten.contains("claudeSessionID"))
        #expect(!rewritten.contains("previousClaudeSessionIDs"))
    }

    /// A payload from a build with the withdrawn automatic icon (`{"automatic": true}` plus the `iconAutomatic` marker)
    /// loads: the icon reads as unset, the rest of `userSettings` stays (#133).
    @Test func theWithdrawnAutomaticIconLoadsAsNoIcon() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        var configured = makeProject("p1")
        configured.userSettings = ProjectUserSettings(tint: "#112233")
        let project = configured
        try await store.addProject(at: project.path) { project }
        try StateRows.editProject(paths, project.id) { body in
            var settings = try #require(body["userSettings"] as? [String: Any])
            settings["icon"] = ["automatic": true]
            settings["iconAutomatic"] = true
            body["userSettings"] = settings
        }

        let reloaded = StateStore(paths: paths, hub: EventHub())
        let issues = try await reloaded.load()
        #expect(issues.isEmpty)
        let loaded = try #require(await reloaded.project(project.id))
        #expect(loaded.userSettings?.icon == nil)
        #expect(loaded.userSettings?.tint == "#112233")
    }

    /// A project row that doesn't decode is skipped with its sessions and left in place; the rest loads.
    @Test func anUnreadableProjectRowIsSkippedAndTheRestLoads() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let good = makeProject("good")
        let bad = makeProject("bad")
        try await store.addProject(at: good.path) { good }
        try await store.addProject(at: bad.path) { bad }
        try await store.insert(makeSession("a", project: bad.id, at: 1))
        try StateRows.seedRaw(paths, project: (bad.id.description, "garbage"))

        let reloaded = StateStore(paths: paths, hub: EventHub())
        let issues = try await reloaded.load()
        #expect(await reloaded.projects == [good])
        #expect(await reloaded.snapshot.sessions.isEmpty)
        let session = SessionID(host: Self.host, local: "a")
        #expect(issues.map(\.file) == ["project \(bad.id)", "session \(session)"])
        #expect(issues.last?.message.contains("project didn't load") == true)
        // Left in place: nothing a load does destroys it.
        #expect(try StateRows.sessions(paths).count == 1)
    }

    @Test func anUnreadableSessionRowKeepsTheProject() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let broken = makeSession("a", project: project.id, at: 1)
        try await store.insert(broken)
        try await store.insert(makeSession("b", project: project.id, at: 2))
        try StateRows.editSessionText(paths, broken.id) { _ in "{" }

        let reloaded = StateStore(paths: paths, hub: EventHub())
        let issues = try await reloaded.load()
        #expect(await reloaded.projects == [project])
        #expect(await reloaded.sessions(in: project.id).map(\.id.local) == ["b"])
        #expect(issues.map(\.file) == ["session \(broken.id)"])
    }

    @Test func anUnreadableSidebarRowLoadsTheDefaultLayout() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        try StateRows.seedRaw(paths, sidebar: "[")

        let reloaded = StateStore(paths: paths, hub: EventHub())
        let issues = try await reloaded.load()
        #expect(await reloaded.projects == [project])
        #expect(issues.map(\.file) == ["sidebar"])
    }

    /// ADR 0026: a database a newer daemon wrote is never used: the store runs in memory and writes nothing.
    @Test func aNewerSchemaDatabaseRunsMemoryOnlyAndIsLeftAlone() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        try paths.createDirectories()
        try ConversationStoreFixtures.writeNewerSchema(at: paths.databaseFile)
        let opened = DaemonDatabaseOpening.open(paths: paths, now: Date())
        #expect(opened.database == nil)
        #expect(opened.failure == .newerSchema(["999-from-the-future"]))
        let legacy = paths.projectsRoot.appending(path: "old", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)

        let store = StateStore(paths: paths, hub: EventHub(), database: opened.database)
        #expect(try await store.load().map(\.file) == ["database"], "memory only is reported")
        #expect(store.database == nil)
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        try await store.insert(makeSession("a", project: project.id, at: 1))
        #expect(await store.sessions(in: project.id).count == 1)
        await store.flush()
        // Memory only sweeps nothing, and the newer file keeps its schema.
        #expect(FileManager.default.fileExists(atPath: legacy.path))
        #expect(ConversationStoreFixtures.isNewerSchema(at: paths.databaseFile))
    }

    /// #1515: a load that fails is reported in the snapshot, never only as an empty project list.
    @Test func aDatabaseThatCannotOpenIsReportedToClients() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        try FileManager.default.createDirectory(at: paths.databaseFile, withIntermediateDirectories: true)
        let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        let snapshot = await daemon.manager.store.snapshot
        await daemon.stop()
        #expect(snapshot.projects.isEmpty)
        #expect(snapshot.databaseProblem?.reason == .openFailed)
        #expect(snapshot.databaseProblem?.detail?.contains("unable to open database file") == true)
    }

    @Test func theOpeningSaysWhyProjectsAreMissing() {
        let file = URL(filePath: "/b/corrupt.sqlite")
        #expect(DaemonDatabaseOpening().problem == nil)
        #expect(DaemonDatabaseOpening(failure: .newerSchema(["9"])).problem == DatabaseProblem(reason: .newerSchema))
        #expect(DaemonDatabaseOpening(startedEmpty: file.path).problem == DatabaseProblem(reason: .startedEmpty, detail: file.path))
        #expect(DaemonDatabaseOpening(recovery: .restored(backup: file, damaged: file)).problem == nil)
    }

    /// The loss is still said after restarts, until a project is there again.
    @Test func anEmptyStartIsReportedAcrossRestartsUntilAProjectIsAdded() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        try Data(repeating: 0x41, count: 8192).write(to: paths.databaseFile)
        let first = DaemonDatabaseOpening.open(paths: paths, now: Date())
        let problem = try #require(first.problem)
        #expect(problem.reason == .startedEmpty)
        #expect(FileManager.default.fileExists(atPath: try #require(problem.detail)))
        try first.database?.close()

        let second = DaemonDatabaseOpening.open(paths: paths, now: Date())
        #expect(second.recovery == nil)
        #expect(second.problem == problem)
        let store = StateStore(paths: paths, hub: EventHub(), database: second.database)
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        try second.database?.close()

        let third = DaemonDatabaseOpening.open(paths: paths, now: Date())
        #expect(third.problem == nil)
        try #require(third.database).write { try $0.deleteProject(id: project.id.description) }
        try third.database?.close()
        #expect(DaemonDatabaseOpening.open(paths: paths, now: Date()).problem == nil, "projects removed later aren't lost ones")
    }

    @Test func storedProjectsNoneOfWhichLoadAreReported() async throws {
        let (temp, paths, _, _) = try makeStore()
        defer { temp.remove() }
        try StateRows.seedRaw(paths, project: ("\(Self.host):broken", "{}"))
        let store = StateStore(paths: paths, hub: EventHub())
        _ = try await store.load()
        #expect(await store.snapshot.databaseProblem == DatabaseProblem(reason: .unreadable))

        try StateRows.seedRaw(paths, project: ("\(Self.host):good", String(decoding: try PercolatorJSON.encoder().encode(makeProject("good")), as: UTF8.self)))
        let partly = StateStore(paths: paths, hub: EventHub())
        _ = try await partly.load()
        #expect(await partly.snapshot.databaseProblem == nil, "one readable project: the list isn't empty")
    }

    /// The daemon's opening shares one database: a project the store commits is in the file a log on it reads.
    @Test func theDaemonOpeningSharesOneDatabase() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        let opened = DaemonDatabaseOpening.open(paths: paths, now: Date())
        let database = try #require(opened.database)
        #expect(opened.failure == nil && opened.recovery == nil)
        let store = StateStore(paths: paths, hub: EventHub(), database: database)
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        #expect(try StateRows.projects(paths) == [project])
    }

    @Test(arguments: ["../evil", "a/b", ".hidden", "with space", "nul\u{0}byte"])
    func aProjectWithAnUnsafeIDIsSkippedWithAnIssue(unsafe: String) async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let good = makeProject("good")
        try await store.addProject(at: good.path) { good }
        let encoded = try PercolatorJSON.encoder().encode(makeProject("edited"))
        var edited = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        edited["id"] = "\(Self.host):\(unsafe)"
        let json = String(decoding: try JSONSerialization.data(withJSONObject: edited), as: UTF8.self)
        try StateRows.seedRaw(paths, project: ("\(Self.host):\(unsafe)", json))

        let reloaded = StateStore(paths: paths, hub: EventHub())
        let issues = try await reloaded.load()
        #expect(await reloaded.projects == [good])
        #expect(issues.count == 1)
        #expect(issues.first?.message.contains("not a safe file name") == true)
    }

    /// A payload naming another id than its row (a hand edit) is skipped: the row's keys are what writes and cascades use.
    @Test func aPayloadThatNamesAnotherRowIsSkipped() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        let other = makeProject("p2")
        try await store.addProject(at: project.path) { project }
        try await store.addProject(at: other.path) { other }
        let session = makeSession("a", project: other.id, at: 1)
        try await store.insert(session)
        let payload = try #require(try StateRows.sessionJSON(paths, session.id))
        // p2's session payload filed under p1, and p2's project payload under a third id.
        try StateRows.seedRaw(paths, session: ("\(Self.host):planted", project.id.description, payload))
        let otherJSON = String(decoding: try PercolatorJSON.encoder().encode(other), as: UTF8.self)
        try StateRows.seedRaw(paths, project: ("\(Self.host):p3", otherJSON))

        let reloaded = StateStore(paths: paths, hub: EventHub())
        let issues = try await reloaded.load()
        #expect(await reloaded.sessions(in: project.id).isEmpty)
        #expect(await reloaded.sessions(in: other.id).count == 1)
        #expect(Set(await reloaded.projects.map(\.id)) == [project.id, other.id])
        #expect(Set(issues.map(\.file)) == ["session \(Self.host):planted", "project \(Self.host):p3"])
    }

    /// #1001 acceptance: a session's change and its layout change are one row, so they commit together (a crash before
    /// the write keeps both old, never a tab without its layout place), and a restart restores the same session.
    @Test func aSessionChangeAndItsLayoutChangeCommitTogetherAndRestoreAfterARestart() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        let session = makeSession("a", project: project.id, at: 1)
        try await store.insert(session)
        let tab = try await store.openBrowserTab(url: "https://a.test/", region: .side, in: session.id, newID: BrowserTabID(host: Self.host, local: "b"))
        await store.flush()
        let opened = try #require(await store.session(session.id))

        // Closing the tab's surface drops the tab record and changes the layout in one change.
        try await store.applyLayout(.closeTab(.browser(tab)), to: session.id)
        let crashed = StateStore(paths: paths, hub: EventHub())
        try await crashed.load()
        let before = try #require(await crashed.session(session.id))
        #expect(before.browserTabs?.map(\.id) == [tab])
        #expect(before.effectiveLayout.region(of: .browser(tab)) != nil, "the old row is whole: tab and its place")

        await store.flush()
        let restarted = StateStore(paths: paths, hub: EventHub())
        try await restarted.load()
        let after = try #require(await restarted.session(session.id))
        #expect(after == (await store.session(session.id)))
        #expect(after != opened)
        #expect(after.browserTabs?.contains { $0.id == tab } != true)
        #expect(after.effectiveLayout.region(of: .browser(tab)) == nil)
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
        try StateRows.failWrites(paths, of: "session")
        let session = makeSession("a", project: project.id, at: 1)
        await #expect(throws: (any Error).self) { try await store.insert(session) }
        #expect(await store.session(session.id) == nil)
        #expect(hub.lastSeq == seqBefore)
        let renamed = try? await store.updateProject(project.id) { $0.name = "still writable" }
        #expect(renamed?.name == "still writable")
    }

    @Test func aFailedProjectWriteLeavesMemoryUnchanged() async throws {
        let (temp, paths, hub, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        try StateRows.failWrites(paths, of: "project")
        let seqBefore = hub.lastSeq
        await #expect(throws: (any Error).self) { try await store.updateProject(project.id) { $0.name = "renamed" } }
        await #expect(throws: (any Error).self) { try await store.addProject(at: "/x/new") { makeProject("new") } }
        #expect(await store.projects == [project])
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

    /// Rewrites the stored project payload with `slashCommands` set to `names` (removed when nil), as a hand edit would.
    func writeSlashCommands(_ names: [String]?, of project: Project, paths: PercolatorPaths) throws {
        try StateRows.editProject(paths, project.id) { $0["slashCommands"] = names }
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
        try StateRows.editProject(paths, project.id) { $0["slashCommands"] = ["claude": ["/deploy"], "codex": ["/", ""]] }

        let reloaded = StateStore(paths: paths, hub: EventHub())
        try await reloaded.load()
        #expect(await reloaded.projects.first?.slashCommands == [.claude: ["deploy"]])
    }

    @Test func aStoredPerProviderListKeepsAtMostTheProviderCapClaudeFirst() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let project = makeProject("p1")
        try await store.addProject(at: project.path) { project }
        var lists: [String: [String]] = ["claude": ["/deploy"]]
        for index in 0..<(StateStore.maxSlashCommandProviders + 3) { lists["p\(index)"] = ["c\(index)"] }
        try StateRows.editProject(paths, project.id) { $0["slashCommands"] = lists }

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
