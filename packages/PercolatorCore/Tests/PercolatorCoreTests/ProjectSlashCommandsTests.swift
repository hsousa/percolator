import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Each project's slash-command list, from what its agents' launches report (#197): an `initialize` answer's `commands`
/// or the init line's `slash_commands`, stored on the project the session belongs to.
@Suite(.timeLimit(.minutes(1))) struct ProjectSlashCommandsTests {
    /// Prompts the session's agent and waits until the session is idle again, counting the `project.upserted` events
    /// published meanwhile (an update the turn reports is recorded before its end, so it is counted).
    static func runTurn(_ f: ManagerFixture, session: Session) async throws -> Int {
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "hi"))
        var upserts = 0
        var running = false
        while let event = await events.next() {
            switch event.event {
            case .projectUpserted:
                upserts += 1
            case .sessionUpserted(let stored) where stored.id == session.id:
                if stored.status != .idle { running = true } else if running { return upserts }
            default:
                break
            }
        }
        return upserts
    }

    /// Like `runTurn`, but returns every event published until the session is idle again. Each `release` lets go of a
    /// `#waitfile <file>` step in the scenario once a `project.upserted` stores `list` on the session's project, so the
    /// scenario's reports reach the runner in a fixed order. If a list never arrives, a deadline releases every file
    /// anyway after `deadline`, so the turn ends and the caller's expectations report the mismatch within seconds
    /// instead of the test dying on its time limit.
    static func turnEvents(
        _ f: ManagerFixture, session: Session, release: [(file: String, list: [String])] = [],
        deadline: Duration = .seconds(5)
    ) async throws -> [Event] {
        var events = f.hub.subscribe().makeAsyncIterator()
        let files = release.map(\.file)
        let fake = f.fake
        let watchdog = Task {
            try await ContinuousClock().sleep(for: deadline)
            for file in files { try? fake.touch(file) }
        }
        defer { watchdog.cancel() }
        try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "hi"))
        var collected: [Event] = []
        var running = false
        var pending = release
        while let event = await events.next() {
            collected.append(event.event)
            switch event.event {
            case .projectUpserted(let project) where project.id == session.projectID:
                if let index = pending.firstIndex(where: { $0.list == project.claudeSlashCommands }) {
                    try f.fake.touch(pending.remove(at: index).file)
                }
            case .sessionUpserted(let stored) where stored.id == session.id:
                if stored.status != .idle { running = true } else if running { return collected }
            default:
                break
            }
        }
        return collected
    }

    static func publishedLists(_ events: [Event], _ session: Session) -> [[String]] {
        events.compactMap { event -> [String]? in
            if case .projectUpserted(let project) = event, project.id == session.projectID { return project.claudeSlashCommands }
            return nil
        }
    }

    static func commands(_ f: ManagerFixture, _ session: Session) async -> [String]? {
        await f.store.project(session.projectID)?.claudeSlashCommands
    }

    @Test(.timeLimit(.minutes(1)))
    func anInitializeAnswersCommandsGoOnTheProjectAndArePublished() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try f.fake.enqueue([
            "#control " + FakeLine.initializeResponse(models: [], mode: "default", commands: ["compact", "ptr:issue"]),
            "#control-silent",
            "#waitfile release",
            "#await", FakeLine.initialize(slashCommands: []), FakeLine.result("ok"),
        ])
        let events = try await Self.turnEvents(f, session: session, release: [("release", ["compact", "ptr:issue"])])
        #expect(Self.publishedLists(events, session) == [["compact", "ptr:issue"]])
        // An agent launch never writes the host's list (that is the catalog probe's).
        #expect(!events.contains { if case .slashCommandsUpdated = $0 { true } else { false } })
        #expect(await f.store.slashCommands.isEmpty)
        #expect(await Self.commands(f, session) == ["compact", "ptr:issue"])
        await f.agents.stop([session.agents[0].id])
    }

    /// #269: the descriptions and hints an agent launch's answer carries go to the host's details (not persisted, not on
    /// the project), published once on `slashCommands` with the host's names.
    @Test(.timeLimit(.minutes(1)))
    func anInitializeAnswersDescriptionsAndHintsGoToTheHost() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let details: [SlashCommandDetail] = [
            .init(name: "context", description: "Show context"), .init(name: "ptr:issue", argumentHint: "<n>"),
        ]
        try f.fake.enqueue([
            "#control " + FakeLine.initializeResponse(models: [], mode: "default", commands: ["compact", "context", "ptr:issue"], details: details),
            "#control-silent",
            "#waitfile release",
            "#await", FakeLine.initialize(slashCommands: []), FakeLine.result("ok"),
        ])
        let events = try await Self.turnEvents(f, session: session, release: [("release", ["compact", "context", "ptr:issue"])])
        #expect(await f.store.slashCommandDetails[.claude] == details)
        let published = events.filter { if case .slashCommandsUpdated = $0 { true } else { false } }
        #expect(published == [.slashCommandsUpdated(provider: .claude, names: [], details: details)])
        // The project keeps names only; the host's names are the probe's, untouched by a launch.
        #expect(await Self.commands(f, session) == ["compact", "context", "ptr:issue"])
        #expect(await f.store.slashCommands.isEmpty)
        await f.agents.stop([session.agents[0].id])

        // Details are never persisted: a reloaded store has none.
        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        _ = try await reloaded.load()
        #expect(await reloaded.slashCommandDetails.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func anAnswerWithoutTextLeavesTheHostsDetailsAlone() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        await f.store.mergeSlashCommandDetails(provider: .claude, [.init(name: "review", description: "Kept")])
        // An older Claude: commands without description or hint keys at all.
        let bare = FakeLine.json(.object(["models": .array([]), "current_permission_mode": .string("default"), "commands": .array([
            .object(["name": .string("compact")]), .object(["name": .string("other")]),
        ])]))
        try f.fake.enqueue([
            "#control " + bare,
            "#control-silent",
            "#waitfile release",
            "#await", FakeLine.initialize(slashCommands: []), FakeLine.result("ok"),
        ])
        let events = try await Self.turnEvents(f, session: session, release: [("release", ["compact", "other"])])
        #expect(!events.contains { if case .slashCommandsUpdated = $0 { true } else { false } })
        #expect(await f.store.slashCommandDetails == [.claude: [.init(name: "review", description: "Kept")]])
        await f.agents.stop([session.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func anArchivedSessionsAgentStillReportsDetailsAndAnUnknownSessionsDoesNot() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
        await f.agents.recordForTesting(.commandDetails([.init(name: "a", description: "A")]), agent: session.agents[0].id, session: session.id)
        #expect(await f.store.slashCommandDetails[.claude] == [.init(name: "a", description: "A")])
        let seq = f.hub.lastSeq
        await f.agents.recordForTesting(.commandDetails([.init(name: "b", description: "B")]), agent: session.agents[0].id, session: SessionID(host: ManagerFixture.host))
        #expect(f.hub.lastSeq == seq)
    }

    @Test(.timeLimit(.minutes(1)))
    func anInitializeAnswerThenTheInitLineStoreTheirUnion() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        // The init line is held back until the initialize answer's list is stored.
        try f.fake.enqueue([
            "#control " + FakeLine.initializeResponse(models: [], mode: "default", commands: ["compact", "from-initialize"]),
            "#control-silent",
            "#waitfile release",
            "#await", FakeLine.initialize(slashCommands: ["from-init-line", "compact", "review"]), FakeLine.result("ok"),
        ])
        let events = try await Self.turnEvents(f, session: session, release: [("release", ["compact", "from-initialize"])])
        let union = ["compact", "from-initialize", "from-init-line", "review"]
        #expect(Self.publishedLists(events, session) == [["compact", "from-initialize"], union])
        #expect(await Self.commands(f, session) == union)
        await f.agents.stop([session.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func theInitLineThenAnInitializeAnswerStoreTheirUnion() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        // The init line comes first; the initialize answer is held back until the init line's list is stored, and the
        // turn's end until the union is (the answer is handled off the output stream, so it could land after the end).
        let union = ["from-init-line", "compact", "from-initialize"]
        try f.fake.enqueue([
            FakeLine.initialize(slashCommands: ["from-init-line", "compact"]),
            "#waitfile release",
            "#control " + FakeLine.initializeResponse(models: [], mode: "default", commands: ["compact", "from-initialize"]),
            "#control-silent",
            "#await",
            "#waitfile done",
            FakeLine.result("ok"),
        ])
        let events = try await Self.turnEvents(
            f, session: session, release: [("release", ["from-init-line", "compact"]), ("done", union)]
        )
        #expect(Self.publishedLists(events, session) == [["from-init-line", "compact"], union])
        #expect(await Self.commands(f, session) == union)
        await f.agents.stop([session.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func aLaterLaunchsUnionReplacesTheStoredList() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try f.fake.enqueue([
            "#control " + FakeLine.initializeResponse(models: [], mode: "default", commands: ["compact", "removed"]),
            "#control-silent",
            "#waitfile first",
            "#await", FakeLine.initialize(slashCommands: ["compact", "removed", "review"]), FakeLine.result("one"),
        ])
        _ = try await Self.turnEvents(f, session: session, release: [("first", ["compact", "removed"])])
        #expect(await Self.commands(f, session) == ["compact", "removed", "review"])
        await f.agents.stop([session.agents[0].id])

        // The next launch no longer lists "removed": its own union replaces the stored list.
        try f.fake.enqueue([
            "#control " + FakeLine.initializeResponse(models: [], mode: "default", commands: ["compact"]),
            "#control-silent",
            "#waitfile second",
            "#await", FakeLine.initialize(slashCommands: ["review"]), FakeLine.result("two"),
        ])
        _ = try await Self.turnEvents(f, session: session, release: [("second", ["compact"])])
        #expect(f.fake.launches().count == 2)
        #expect(await Self.commands(f, session) == ["compact", "review"])
        await f.agents.stop([session.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func theInitLinesListIsStoredAndSurvivesAReload() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try f.fake.enqueue([
            "#control " + FakeLine.initializeResponse(models: [], mode: "default"),
            "#control-silent",
            "#await", FakeLine.initialize(), FakeLine.result("ok"),
        ])
        #expect(try await Self.runTurn(f, session: session) == 1)
        #expect(await Self.commands(f, session) == ["compact"])
        await f.agents.stop([session.agents[0].id])

        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        _ = try await reloaded.load()
        #expect(await reloaded.project(session.projectID)?.claudeSlashCommands == ["compact"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aSecondTurnReportingTheSameListPublishesNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try f.fake.enqueue([
            "#control " + FakeLine.initializeResponse(models: [], mode: "default", commands: ["compact"]),
            "#control-silent",
            "#await", FakeLine.initialize(), FakeLine.result("one"),
            "#await", FakeLine.initialize(), FakeLine.result("two"),
        ])
        #expect(try await Self.runTurn(f, session: session) == 1)
        #expect(await Self.commands(f, session) == ["compact"])
        // The same process, so no new `initialize`; the init line lists the same commands.
        #expect(try await Self.runTurn(f, session: session) == 0)
        #expect(await Self.commands(f, session) == ["compact"])
        #expect(f.fake.launches().count == 1)
        await f.agents.stop([session.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func emptyListsLeaveTheStoredOneAlone() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await f.store.updateProject(session.projectID) { $0.slashCommands = [.claude: ["kept"]] }
        try f.fake.enqueue([
            "#control " + FakeLine.initializeResponse(models: [], mode: "default", commands: []),
            "#control-silent",
            "#await", FakeLine.initialize(slashCommands: []), FakeLine.result("ok"),
        ])
        #expect(try await Self.runTurn(f, session: session) == 0)
        #expect(await Self.commands(f, session) == ["kept"])
        await f.agents.stop([session.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func anArchivedSessionsAgentStillUpdatesItsProject() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
        // A report that lands after the archive: the list describes the folder, not the session.
        await f.agents.recordForTesting(.commands(["compact", "review"]), agent: session.agents[0].id, session: session.id)
        #expect(await Self.commands(f, session) == ["compact", "review"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aReportForAProjectThatCantBeWrittenOrAnUnknownSessionIsDropped() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        // The project's folder is gone, a file in its place: the write fails and is only logged.
        let directory = f.paths.projectDirectory(session.projectID)
        try FileManager.default.removeItem(at: directory)
        try Data("gone".utf8).write(to: directory)
        var events = f.hub.subscribe().makeAsyncIterator()
        await f.agents.recordForTesting(.commands(["compact"]), agent: session.agents[0].id, session: session.id)
        #expect(await Self.commands(f, session) == nil)
        // An unknown session: nothing to resolve a project from.
        let stranger = SessionID(host: ManagerFixture.host)
        await f.agents.recordForTesting(.commands(["compact"]), agent: session.agents[0].id, session: stranger)
        // Nothing was published before this marker.
        f.hub.publish(.slashCommandsUpdated(provider: .claude, names: ["marker"]))
        #expect(await events.next()?.event == .slashCommandsUpdated(provider: .claude, names: ["marker"]))
    }
}
