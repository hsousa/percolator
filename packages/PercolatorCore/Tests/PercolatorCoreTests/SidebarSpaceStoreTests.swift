import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #1579 (ADR 0060): the daemon's spaces: ops, placement of what an older app sends, and what a restart keeps.
@Suite(.timeLimit(.minutes(1))) struct SidebarSpaceStoreTests {
    static let host = HostID(rawValue: "test")

    struct Fixture {
        let temp: TempDir
        let paths: PercolatorPaths
        let hub: EventHub
        let store: StateStore

        func reloaded() async throws -> StateStore {
            let store = StateStore(paths: paths, hub: EventHub())
            try await store.load()
            await store.ensureSpace(host: SidebarSpaceStoreTests.host)
            return store
        }
    }

    func pid(_ local: String) -> ProjectID { ProjectID(host: Self.host, local: local) }
    func gid(_ local: String) -> GroupID { GroupID(host: Self.host, local: local) }
    func spid(_ local: String) -> SpaceID { SpaceID(host: Self.host, local: local) }

    func project(_ local: String, created: Double) -> Project {
        Project(
            id: pid(local), name: local, path: "/x/\(local)", isGitRepository: false, createdAt: Date(timeIntervalSince1970: created))
    }

    /// Projects a, b, c, d in the space the daemon made.
    func make(projects: [String] = ["a", "b", "c", "d"]) async throws -> Fixture {
        let temp = try TempDir()
        let paths = PercolatorPaths(root: temp.url)
        try paths.createDirectories()
        let hub = EventHub()
        let store = StateStore(paths: paths, hub: hub, upsertWindow: .zero)
        try await store.load()
        await store.ensureSpace(host: Self.host)
        for (index, local) in projects.enumerated() {
            let item = project(local, created: Double(index + 1))
            try await store.addProject(at: item.path) { item }
        }
        return Fixture(temp: temp, paths: paths, hub: hub, store: store)
    }

    /// `["Main: a G[b]", "Work: c"]`.
    func shape(_ layout: SidebarLayout) -> [String] {
        layout.spaces.map { space in
            let entries = layout.entries(in: space.id).map { entry in
                switch entry {
                case .project(let id): id.local
                case .group(let group): "\(group.name)[\(group.projectIDs.map(\.local).joined(separator: ","))]"
                }
            }
            return "\(space.name): \(entries.joined(separator: " "))"
        }
    }

    func create(_ local: String, _ name: String, index: Int = .max) -> SidebarOp {
        .createSpace(spid(local), name: name, icon: .letter, color: .blue, index: index)
    }

    func code(_ store: StateStore, _ ops: SidebarOp...) async -> ProtocolError.Code? {
        do {
            try await store.applySidebar(ops)
            return nil
        } catch {
            return (error as? ProtocolError)?.code
        }
    }

    // MARK: The first space

    @Test func aLayoutWithoutSpacesGetsOneThatOutlivesARestart() async throws {
        let f = try await make()
        defer { f.temp.remove() }
        let layout = await f.store.sidebar
        #expect(shape(layout) == ["Main: a b c d"])
        #expect(try StateRows.sidebar(f.paths)?.spaces == layout.spaces)
        let again = try await f.reloaded()
        #expect(await again.sidebar == layout)
    }

    /// An older daemon's row: groups and order stay, all in Main.
    @Test func anOlderRowKeepsItsOrderAndGroups() async throws {
        let f = try await make()
        defer { f.temp.remove() }
        try StateRows.seedRaw(f.paths, sidebar: """
        {"entries":[{"kind":"project","id":"test:d"},{"kind":"group","group":{"id":"test:g","name":"G","projectIDs":["test:b"]}}],
        "sessionOrder":{},"projectSort":"manual","sessionSort":"manual"}
        """)
        #expect(shape(await (try f.reloaded()).sidebar) == ["Main: d G[b] a c"])
    }

    @Test func aFailedWriteOfTheFirstSpaceStillLeavesOne() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        try paths.createDirectories()
        let store = StateStore(paths: paths, hub: EventHub())
        try await store.load()
        try StateRows.failWrites(paths, of: "sidebar")
        await store.ensureSpace(host: Self.host)
        #expect(shape(await store.sidebar) == ["Main: "])
    }

    /// Startup writes the row, so it must not lose what a normal start would keep: an unreadable row, or the places of
    /// projects that didn't load this time.
    @Test func makingTheFirstSpaceKeepsWhatCouldNotBeRead() async throws {
        let f = try await make()
        defer { f.temp.remove() }
        try StateRows.seedRaw(f.paths, sidebar: "not json")
        let unreadable = try await f.reloaded()
        #expect(shape(await unreadable.sidebar) == ["Main: a b c d"])
        #expect(throws: (any Error).self) { try StateRows.sidebar(f.paths) }
        try StateRows.seedRaw(f.paths, sidebar: """
        {"entries":[{"kind":"group","group":{"id":"test:g","name":"G","projectIDs":["test:lost","test:a"]}}],"sessionOrder":{}}
        """)
        #expect(shape(await (try f.reloaded()).sidebar) == ["Main: G[a] b c d"])
        let stored = try #require(try StateRows.sidebar(f.paths))
        #expect(stored.projectIDs == [pid("lost"), pid("a")])
        #expect(stored.spaces.map(\.name) == ["Main"])
    }

    // MARK: Ops

    @Test func createMoveAndEditASpace() async throws {
        let f = try await make()
        defer { f.temp.remove() }
        let layout = try await f.store.applySidebar([
            create("w", "  Work "), create("h", "Home", index: 0), .moveProject(pid("c"), group: nil, index: 0, space: spid("w"))
        ])
        #expect(shape(layout) == ["Home: ", "Main: a b d", "Work: c"])
        let edited = try await f.store.applySidebar([
            .editSpace(spid("w"), icon: .symbol("briefcase"), color: .green), .editSpace(spid("h"), name: "House"), .moveSpace(spid("w"), index: 0)
        ])
        #expect(shape(edited) == ["Work: c", "House: ", "Main: a b d"])
        #expect(edited.spaces.first == SidebarSpace(id: spid("w"), name: "Work", icon: .symbol("briefcase"), color: .green))
        #expect(edited.spaces.dropFirst().first?.color == .blue)
        #expect(await (try f.reloaded()).sidebar == edited)
    }

    /// The first space is only a reading fallback: moving another before it takes no project along.
    @Test func reorderingSpacesMovesNoProject() async throws {
        let f = try await make()
        defer { f.temp.remove() }
        try await f.store.applySidebar([create("w", "Work")])
        #expect(shape(try await f.store.applySidebar([.moveSpace(spid("w"), index: 0)])) == ["Work: ", "Main: a b c d"])
        #expect(shape(await (try f.reloaded()).sidebar) == ["Work: ", "Main: a b c d"])
    }

    @Test func anIndexWithASpaceCountsThatSpacesEntries() async throws {
        let f = try await make()
        defer { f.temp.remove() }
        try await f.store.applySidebar([
            create("w", "Work"), .moveProject(pid("a"), group: nil, index: 0, space: spid("w")),
            .moveProject(pid("c"), group: nil, index: 9, space: spid("w"))
        ])
        #expect(shape(await f.store.sidebar) == ["Main: b d", "Work: a c"])
        #expect(shape(try await f.store.applySidebar([.moveProject(pid("d"), group: nil, index: 1, space: spid("w"))])) == ["Main: b", "Work: a d c"])
        #expect(shape(try await f.store.applySidebar([.moveProject(pid("c"), group: nil, index: -1, space: spid("w"))])) == ["Main: b", "Work: c a d"])
    }

    @Test func aGroupMovesWithItsProjectsAndGivesThemItsSpace() async throws {
        let f = try await make()
        defer { f.temp.remove() }
        try await f.store.applySidebar([
            create("w", "Work"), .createGroup(gid("g"), name: "G", index: 0, projectIDs: [pid("a"), pid("b")]),
            .moveGroup(gid("g"), index: 0, space: spid("w"))
        ])
        #expect(shape(await f.store.sidebar) == ["Main: c d", "Work: G[a,b]"])
        // Into the group = into its space; out of it, or its deletion, stays there.
        #expect(shape(try await f.store.applySidebar([.moveProject(pid("c"), group: gid("g"), index: 0)])) == ["Main: d", "Work: G[c,a,b]"])
        #expect(shape(try await f.store.applySidebar([.moveProject(pid("a"), group: nil, index: 0)])) == ["Main: d", "Work: a G[c,b]"])
        #expect(shape(try await f.store.applySidebar([.deleteGroup(gid("g"))])) == ["Main: d", "Work: a c b"])
        let created = try await f.store.applySidebar([.createGroup(gid("h"), name: "H", index: 0, projectIDs: [pid("d")], space: spid("w"))])
        #expect(shape(created) == ["Main: ", "Work: H[d] a c b"])
    }

    @Test func deletingASpaceMovesItsEntriesInOrderToTheEndOfTheOther() async throws {
        let f = try await make()
        defer { f.temp.remove() }
        try await f.store.applySidebar([
            create("w", "Work"), .createGroup(gid("g"), name: "G", index: 0, projectIDs: [pid("a")]),
            .moveGroup(gid("g"), index: 0, space: spid("w")), .moveProject(pid("b"), group: nil, index: 1, space: spid("w"))
        ])
        let main = try #require(await f.store.sidebar.spaces.first?.id)
        #expect(shape(try await f.store.applySidebar([.deleteSpace(spid("w"), into: main)])) == ["Main: c d G[a] b"])
        #expect(await code(f.store, .deleteSpace(main, into: main)) == .invalidRequest)
        #expect(shape(await (try f.reloaded()).sidebar) == ["Main: c d G[a] b"])
    }

    @Test func deletingTheFirstSpaceIsFineWhileAnotherIsLeft() async throws {
        let f = try await make()
        defer { f.temp.remove() }
        try await f.store.applySidebar([create("w", "Work"), .moveProject(pid("a"), group: nil, index: 0, space: spid("w"))])
        let main = try #require(await f.store.sidebar.spaces.first?.id)
        #expect(shape(try await f.store.applySidebar([.deleteSpace(main, into: spid("w"))])) == ["Work: a b c d"])
        #expect(shape(await (try f.reloaded()).sidebar) == ["Work: a b c d"])
    }

    // MARK: Older apps

    /// An app before 231 indexes one list over every space and names none.
    @Test func anOlderAppsEditsKeepEachProjectsSpace() async throws {
        let f = try await make()
        defer { f.temp.remove() }
        try await f.store.applySidebar([create("w", "Work"), .moveProject(pid("b"), group: nil, index: 0, space: spid("w"))])
        #expect(shape(try await f.store.applySidebar([.moveProject(pid("b"), group: nil, index: 0)])) == ["Main: a c d", "Work: b"])
        #expect(shape(try await f.store.applySidebar([.moveProject(pid("d"), group: nil, index: 0)])) == ["Main: d a c", "Work: b"])
        let grouped = try await f.store.applySidebar([.createGroup(gid("g"), name: "G", index: 0, projectIDs: [pid("b"), pid("a")])])
        #expect(shape(grouped) == ["Main: d c", "Work: G[b,a]"])
        #expect(shape(try await f.store.applySidebar([.moveGroup(gid("g"), index: 9)])) == ["Main: d c", "Work: G[b,a]"])
        let empty = try await f.store.applySidebar([.createGroup(gid("e"), name: "E", index: 0, projectIDs: [])])
        #expect(shape(empty) == ["Main: E[] d c", "Work: G[b,a]"])
    }

    // MARK: Refusals

    @Test func badSpaceOpsAreRefusedAndChangeNothing() async throws {
        let f = try await make()
        defer { f.temp.remove() }
        try await f.store.applySidebar([create("w", "Work")])
        let before = await f.store.sidebar
        let main = try #require(before.spaces.first?.id)
        let ghost = spid("ghost")
        #expect(await code(f.store, create("w", "Other")) == .invalidRequest)
        #expect(await code(f.store, create("x", " \n")) == .invalidRequest)
        #expect(await code(f.store, create("x", " MAIN ")) == .invalidRequest)
        #expect(await code(f.store, .editSpace(spid("w"), name: "main")) == .invalidRequest)
        #expect(await code(f.store, .editSpace(spid("w"), icon: .unknown)) == .invalidRequest)
        #expect(await code(f.store, .editSpace(spid("w"), icon: .symbol(""))) == .invalidRequest)
        #expect(await code(f.store, .editSpace(spid("w"), icon: .emoji("🚀🏡"))) == .invalidRequest)
        #expect(await code(f.store, .createSpace(spid("x"), name: "X", icon: .emoji("x"), color: .blue, index: 0)) == .invalidRequest)
        #expect(await code(f.store, .createSpace(spid("x"), name: "X", icon: .symbol("a\u{7}"), color: .blue, index: 0)) == .invalidRequest)
        #expect(await code(f.store, .deleteSpace(main, into: main)) == .invalidRequest)
        #expect(await code(f.store, .editSpace(ghost, name: "G")) == .notFound)
        #expect(await code(f.store, .moveSpace(ghost, index: 0)) == .notFound)
        #expect(await code(f.store, .deleteSpace(ghost, into: main)) == .notFound)
        #expect(await code(f.store, .deleteSpace(main, into: ghost)) == .notFound)
        #expect(await code(f.store, .moveProject(pid("a"), group: nil, index: 0, space: ghost)) == .notFound)
        #expect(await code(f.store, .createGroup(gid("g"), name: "G", index: 0, projectIDs: [], space: ghost)) == .notFound)
        // One bad op undoes the good ones before it.
        #expect(await code(f.store, .deleteSpace(main, into: spid("w")), .moveSpace(ghost, index: 0)) == .notFound)
        #expect(await f.store.sidebar == before)
        // Its own name again, in another case, is no clash.
        #expect(await code(f.store, .editSpace(spid("w"), name: "WORK")) == nil)
    }

    // MARK: Adding and removing projects

    @Test func aNewProjectGoesToTheNamedSpaceElseTheFirst() async throws {
        let f = try await make(projects: ["a"])
        defer { f.temp.remove() }
        try await f.store.applySidebar([create("w", "Work")])
        let events = f.hub.subscribe()
        var iterator = events.makeAsyncIterator()
        let named = project("n", created: 5), gone = project("g", created: 6), plain = project("p", created: 7)
        try await f.store.addProject(at: named.path, space: spid("w")) { named }
        #expect(await iterator.next()?.event == .projectUpserted(named))
        // One event: the project never shows in another space first.
        guard case .sidebar(let layout)? = await iterator.next()?.event else { Issue.record("expected a sidebar event"); return }
        #expect(shape(layout) == ["Main: a", "Work: n"])
        try await f.store.addProject(at: gone.path, space: spid("ghost")) { gone }
        try await f.store.addProject(at: plain.path) { plain }
        // A folder already added stays where it is.
        try await f.store.addProject(at: "/x/a", space: spid("w")) { project("a2", created: 8) }
        #expect(shape(await f.store.sidebar) == ["Main: a g p", "Work: n"])
        #expect(shape(await (try f.reloaded()).sidebar) == ["Main: a g p", "Work: n"])
    }

    /// Adding writes the layout too: it must keep the places of projects that didn't load this time, and an unreadable row.
    @Test func addingToASpaceKeepsWhatDidNotLoad() async throws {
        let f = try await make(projects: ["a", "b"])
        defer { f.temp.remove() }
        try StateRows.seedRaw(f.paths, sidebar: """
        {"entries":[{"kind":"group","group":{"id":"test:g","name":"G","projectIDs":["test:lost","test:a"],"space":"test:w"}}],
        "sessionOrder":{},"spaces":[{"id":"test:m","name":"Main"},{"id":"test:w","name":"Work"}]}
        """)
        let store = try await f.reloaded()
        let named = project("n", created: 5)
        try await store.addProject(at: named.path, space: spid("w")) { named }
        #expect(shape(await store.sidebar) == ["Main: b", "Work: G[a] n"])
        #expect(try StateRows.sidebar(f.paths)?.projectIDs == [pid("lost"), pid("a"), pid("b"), pid("n")])
        #expect(shape(await (try f.reloaded()).sidebar) == ["Main: b", "Work: G[a] n"])

        try StateRows.seedRaw(f.paths, sidebar: "not json")
        let unreadable = try await f.reloaded()
        let main = try #require(await unreadable.sidebar.spaces.first?.id)
        let other = project("o", created: 6)
        try await unreadable.addProject(at: other.path, space: main) { other }
        #expect(await unreadable.sidebar.space(containing: other.id) == main)
        #expect(throws: (any Error).self) { try StateRows.sidebar(f.paths) }
    }

    @Test func aProjectWhoseWriteFailsIsNotPlacedEither() async throws {
        let f = try await make(projects: ["a"])
        defer { f.temp.remove() }
        try await f.store.applySidebar([create("w", "Work")])
        try StateRows.failWrites(f.paths, of: "sidebar")
        let named = project("n", created: 5)
        await #expect(throws: (any Error).self) { try await f.store.addProject(at: named.path, space: spid("w")) { named } }
        #expect(await f.store.project(named.id) == nil)
        try StateRows.allowWrites(f.paths, of: "sidebar")
        #expect(shape(await (try f.reloaded()).sidebar) == ["Main: a", "Work: "])
    }

    /// #1583
    @Test func anEmojiAndACustomColourSurviveARestart() async throws {
        let f = try await make()
        defer { f.temp.remove() }
        let custom = try #require(SpaceColor(hex: "#E8590C"))
        try await f.store.applySidebar([create("w", "Work"), .editSpace(spid("w"), icon: .emoji("🏡"), color: custom)])
        let saved = await (try f.reloaded()).sidebar.spaces.last
        #expect(saved == SidebarSpace(id: spid("w"), name: "Work", icon: .emoji("🏡"), color: custom))
    }

    @Test func removingAProjectForgetsItsSpace() async throws {
        let f = try await make()
        defer { f.temp.remove() }
        try await f.store.applySidebar([create("w", "Work"), .moveProject(pid("a"), group: nil, index: 0, space: spid("w"))])
        try await f.store.removeProject(pid("a"))
        #expect(shape(await f.store.sidebar) == ["Main: b c d", "Work: "])
        #expect(try StateRows.sidebar(f.paths)?.projectSpaces[pid("a")] == nil)
    }

    @Test func theAddRequestCarriesTheSpace() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let space = SpaceID(host: ManagerFixture.host, local: "w")
        await f.store.ensureSpace(host: ManagerFixture.host)
        try await f.store.applySidebar([.createSpace(space, name: "Work", icon: .letter, color: .blue, index: 1)])
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        guard case .project(let added) = await handler.handle(.projectAdd(ProjectAddParams(path: f.repo.path, space: space))) else {
            Issue.record("expected a project"); return
        }
        #expect(await f.store.sidebar.space(containing: added.id) == space)
    }
}
