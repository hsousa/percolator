import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct SidebarStoreTests {
    static let host = HostID(rawValue: "test")

    func makeStore() throws -> (TempDir, PercolatorPaths, EventHub, StateStore) {
        let temp = try TempDir()
        let paths = PercolatorPaths(root: temp.url)
        try paths.createDirectories()
        let hub = EventHub()
        // Counts publishes per change; coalescing has its own suite (`StateStoreUpsertTests`, #630).
        return (temp, paths, hub, StateStore(paths: paths, hub: hub, upsertWindow: .zero))
    }

    func project(_ local: String, name: String? = nil, created: Double? = nil) -> Project {
        Project(
            id: ProjectID(host: Self.host, local: local), name: name ?? local, path: "/x/\(local)", isGitRepository: false,
            createdAt: created.map { Date(timeIntervalSince1970: $0) }
        )
    }

    func session(_ local: String, in project: Project, at time: Double = 1) -> Session {
        Session(
            id: SessionID(host: Self.host, local: local), projectID: project.id, name: local, workspace: .root,
            status: .idle, agents: [], createdAt: Date(timeIntervalSince1970: time), lastActivityAt: Date(timeIntervalSince1970: time)
        )
    }

    func pid(_ local: String) -> ProjectID { ProjectID(host: Self.host, local: local) }
    func sid(_ local: String) -> SessionID { SessionID(host: Self.host, local: local) }
    func gid(_ local: String) -> GroupID { GroupID(host: Self.host, local: local) }

    /// Projects a, b, c, d (created in that order, named after their ids), all top level.
    @discardableResult
    func seed(_ store: StateStore) async throws -> [Project] {
        let items = [project("a", created: 1), project("b", created: 2), project("c", created: 3), project("d", created: 4)]
        for item in items { try await store.addProject(at: item.path) { item } }
        return items
    }

    /// `a b [G: c d]`-style reading of a layout: top-level projects by local id, groups as `name[members]`.
    func shape(_ layout: SidebarLayout) -> [String] {
        layout.entries.map { entry in
            switch entry {
            case .project(let id): id.local
            case .group(let group): "\(group.name)[\(group.projectIDs.map(\.local).joined(separator: ","))]"
            }
        }
    }

    func apply(_ store: StateStore, _ ops: SidebarOp...) async throws -> SidebarLayout {
        try await store.applySidebar(ops)
    }

    func code(_ operation: () async throws -> some Any) async -> ProtocolError.Code? {
        do {
            _ = try await operation()
            return nil
        } catch let error as ProtocolError {
            return error.code
        } catch {
            return nil
        }
    }

    // MARK: Ops

    @Test func theUntouchedLayoutIsTheProjectsByCreationTime() async throws {
        let (temp, _, _, store) = try makeStore()
        defer { temp.remove() }
        try await seed(store)
        #expect(shape(await store.sidebar) == ["a", "b", "c", "d"])
        #expect(await store.projects.map(\.id.local) == ["a", "b", "c", "d"])
    }

    @Test func moveProjectReordersTopLevelAndTopLevelIndexCountsGroups() async throws {
        let (temp, _, _, store) = try makeStore()
        defer { temp.remove() }
        try await seed(store)
        #expect(shape(try await apply(store, .moveProject(pid("d"), group: nil, index: 0))) == ["d", "a", "b", "c"])
        _ = try await apply(store, .createGroup(gid("g"), name: "G", index: 1, projectIDs: [pid("b")]))
        #expect(shape(await store.sidebar) == ["d", "G[b]", "a", "c"])
        // Index 3 among [d, G, a, c] after removing a: [d, G, c] -> inserted at 3 = the end.
        #expect(shape(try await apply(store, .moveProject(pid("a"), group: nil, index: 3))) == ["d", "G[b]", "c", "a"])
        #expect(shape(try await apply(store, .moveProject(pid("a"), group: nil, index: 1))) == ["d", "a", "G[b]", "c"])
    }

    @Test func moveProjectBetweenGroupsAndToTopLevel() async throws {
        let (temp, _, _, store) = try makeStore()
        defer { temp.remove() }
        try await seed(store)
        _ = try await apply(store, .createGroup(gid("g1"), name: "One", index: 0, projectIDs: [pid("a"), pid("b")]))
        _ = try await apply(store, .createGroup(gid("g2"), name: "Two", index: 9, projectIDs: [pid("c")]))
        #expect(shape(await store.sidebar) == ["One[a,b]", "d", "Two[c]"])
        #expect(shape(try await apply(store, .moveProject(pid("a"), group: gid("g2"), index: 0))) == ["One[b]", "d", "Two[a,c]"])
        #expect(shape(try await apply(store, .moveProject(pid("d"), group: gid("g1"), index: 1))) == ["One[b,d]", "Two[a,c]"])
        #expect(shape(try await apply(store, .moveProject(pid("c"), group: nil, index: 0))) == ["c", "One[b,d]", "Two[a]"])
        // Moving within the same group.
        #expect(shape(try await apply(store, .moveProject(pid("d"), group: gid("g1"), index: 0))) == ["c", "One[d,b]", "Two[a]"])
    }

    @Test func createGroupMovesMembersInGivenOrderAndDedupes() async throws {
        let (temp, _, _, store) = try makeStore()
        defer { temp.remove() }
        try await seed(store)
        let layout = try await apply(store, .createGroup(gid("g"), name: "  Work  ", index: 1, projectIDs: [pid("c"), pid("a"), pid("c")]))
        #expect(shape(layout) == ["b", "Work[c,a]", "d"])
    }

    @Test func createGroupMovesMembersOutOfOtherGroups() async throws {
        let (temp, _, _, store) = try makeStore()
        defer { temp.remove() }
        try await seed(store)
        _ = try await apply(store, .createGroup(gid("g1"), name: "One", index: 0, projectIDs: [pid("a"), pid("b")]))
        let layout = try await apply(store, .createGroup(gid("g2"), name: "Two", index: 0, projectIDs: [pid("b")]))
        #expect(shape(layout) == ["Two[b]", "One[a]", "c", "d"])
    }

    @Test func moveGroupAndRenameAndDeleteInPlace() async throws {
        let (temp, _, _, store) = try makeStore()
        defer { temp.remove() }
        try await seed(store)
        _ = try await apply(store, .createGroup(gid("g"), name: "G", index: 0, projectIDs: [pid("b"), pid("c")]))
        #expect(shape(await store.sidebar) == ["G[b,c]", "a", "d"])
        #expect(shape(try await apply(store, .moveGroup(gid("g"), index: 1))) == ["a", "G[b,c]", "d"])
        #expect(shape(try await apply(store, .renameGroup(gid("g"), name: " Renamed "))) == ["a", "Renamed[b,c]", "d"])
        // A group may be "renamed" to its own name (also with another case).
        #expect(shape(try await apply(store, .renameGroup(gid("g"), name: "renamed"))) == ["a", "renamed[b,c]", "d"])
        #expect(shape(try await apply(store, .deleteGroup(gid("g")))) == ["a", "b", "c", "d"])
    }

    @Test func deleteGroupUngroupsAtTheGroupsPosition() async throws {
        let (temp, _, _, store) = try makeStore()
        defer { temp.remove() }
        try await seed(store)
        _ = try await apply(store, .createGroup(gid("g"), name: "G", index: 2, projectIDs: [pid("d"), pid("a")]))
        #expect(shape(await store.sidebar) == ["b", "c", "G[d,a]"])
        _ = try await apply(store, .moveGroup(gid("g"), index: 1))
        #expect(shape(try await apply(store, .deleteGroup(gid("g")))) == ["b", "d", "a", "c"])
    }

    @Test func moveSessionReordersTheProjectsSessions() async throws {
        let (temp, _, _, store) = try makeStore()
        defer { temp.remove() }
        let items = try await seed(store)
        for (index, local) in ["s1", "s2", "s3"].enumerated() { try await store.insert(session(local, in: items[0], at: Double(index + 1))) }
        #expect(await store.sidebar.sessionOrder[pid("a")] == [sid("s1"), sid("s2"), sid("s3")])
        let layout = try await apply(store, .moveSession(pid("a"), sid("s3"), index: 0))
        #expect(layout.sessionOrder[pid("a")] == [sid("s3"), sid("s1"), sid("s2")])
        #expect(try await apply(store, .moveSession(pid("a"), sid("s3"), index: 99)).sessionOrder[pid("a")] == [sid("s1"), sid("s2"), sid("s3")])
        #expect(try await apply(store, .moveSession(pid("a"), sid("s1"), index: -4)).sessionOrder[pid("a")] == [sid("s1"), sid("s2"), sid("s3")])
        #expect(try await apply(store, .moveSession(pid("a"), sid("s2"), index: 0)).sessionOrder[pid("a")] == [sid("s2"), sid("s1"), sid("s3")])
    }

    @Test func sortsAreSetAndLeaveTheManualOrderUnderneath() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        for item in [project("z", name: "Zed", created: 1), project("y", name: "Alpha", created: 2)] {
            try await store.addProject(at: item.path) { item }
        }
        #expect(shape(await store.sidebar) == ["z", "y"])
        let sorted = try await apply(store, .setProjectSort(.alphabetical), .setSessionSort(.recentActivity))
        #expect(shape(sorted) == ["y", "z"])
        #expect(sorted.projectSort == .alphabetical && sorted.sessionSort == .recentActivity)
        // A later op indexes the manual order and the sort is never baked into the stored one.
        _ = try await apply(store, .moveProject(pid("y"), group: nil, index: 1))
        let file = try PercolatorJSON.decoder().decode(SidebarFileProbe.self, from: Data(contentsOf: paths.sidebarFile))
        #expect(shape(file.layout) == ["z", "y"])
        #expect(file.layout.projectSort == .alphabetical)
        let manual = try await apply(store, .setProjectSort(.manual), .setSessionSort(.manual))
        #expect(shape(manual) == ["z", "y"])
    }

    @Test func movingASessionUnderRecentActivityStillEditsTheStoredManualOrder() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let items = try await seed(store)
        for (index, name) in ["s1", "s2", "s3"].enumerated() { try await store.insert(session(name, in: items[0], at: Double(index + 1))) }
        _ = try await apply(store, .setSessionSort(.recentActivity))
        _ = try await apply(store, .moveSession(pid("a"), sid("s3"), index: 0))
        let file = try PercolatorJSON.decoder().decode(SidebarFileProbe.self, from: Data(contentsOf: paths.sidebarFile))
        #expect(file.layout.sessionSort == .recentActivity)
        #expect(file.layout.sessionOrder[pid("a")] == [sid("s3"), sid("s1"), sid("s2")])
    }

    @Test func activityTicksUnderRecentActivityPublishNoSidebarEvent() async throws {
        let (temp, paths, hub, store) = try makeStore()
        defer { temp.remove() }
        let items = try await seed(store)
        try await store.insert(session("s1", in: items[0], at: 1))
        try await store.insert(session("s2", in: items[0], at: 2))
        _ = try await apply(store, .setSessionSort(.recentActivity))
        let seq = hub.lastSeq
        let events = hub.subscribe()
        var iterator = events.makeAsyncIterator()
        try await store.updateSession(sid("s1")) { $0.lastActivityAt = Date(timeIntervalSince1970: 10) }
        #expect(hub.lastSeq == seq + 1)
        #expect(await iterator.next()?.event.name == "session.upserted")
        // Clients re-sort from the mirrored sessions; the stored manual order is untouched.
        let file = try PercolatorJSON.decoder().decode(SidebarFileProbe.self, from: Data(contentsOf: paths.sidebarFile))
        #expect(file.layout.sessionOrder[pid("a")] == [sid("s1"), sid("s2")])
    }

    struct SidebarFileProbe: Decodable {
        var version: Int
        var layout: SidebarLayout
    }

    // MARK: Errors

    @Test func unknownIDsAreNotFound() async throws {
        let (temp, _, _, store) = try makeStore()
        defer { temp.remove() }
        let items = try await seed(store)
        try await store.insert(session("s1", in: items[0]))
        _ = try await apply(store, .createGroup(gid("g"), name: "G", index: 0, projectIDs: []))
        let ghost = pid("ghost")
        #expect(await code { try await apply(store, .moveProject(ghost, group: nil, index: 0)) } == .notFound)
        #expect(await code { try await apply(store, .moveProject(pid("a"), group: gid("nope"), index: 0)) } == .notFound)
        #expect(await code { try await apply(store, .moveGroup(gid("nope"), index: 0)) } == .notFound)
        #expect(await code { try await apply(store, .createGroup(gid("h"), name: "H", index: 0, projectIDs: [ghost])) } == .notFound)
        #expect(await code { try await apply(store, .renameGroup(gid("nope"), name: "X")) } == .notFound)
        #expect(await code { try await apply(store, .deleteGroup(gid("nope"))) } == .notFound)
        #expect(await code { try await apply(store, .moveSession(ghost, sid("s1"), index: 0)) } == .notFound)
    }

    @Test func invalidNamesIdsAndSessionsAreInvalidRequests() async throws {
        let (temp, _, _, store) = try makeStore()
        defer { temp.remove() }
        let items = try await seed(store)
        try await store.insert(session("s1", in: items[0]))
        try await store.insert(session("s2", in: items[1]))
        let home = session("home", in: items[0])
        try await store.insert(home)
        try await store.updateProject(pid("a")) { $0.homeSessionID = home.id }
        _ = try await apply(store, .createGroup(gid("g"), name: "Work", index: 0, projectIDs: []))
        _ = try await apply(store, .createGroup(gid("g2"), name: "Play", index: 0, projectIDs: []))
        #expect(await code { try await apply(store, .createGroup(gid("x"), name: " \n ", index: 0, projectIDs: [])) } == .invalidRequest)
        #expect(await code { try await apply(store, .createGroup(gid("x"), name: " work ", index: 0, projectIDs: [])) } == .invalidRequest)
        #expect(await code { try await apply(store, .createGroup(gid("g"), name: "Other", index: 0, projectIDs: [])) } == .invalidRequest)
        #expect(await code { try await apply(store, .renameGroup(gid("g2"), name: "WORK")) } == .invalidRequest)
        #expect(await code { try await apply(store, .renameGroup(gid("g2"), name: "")) } == .invalidRequest)
        // s2 belongs to b; the home has no place in the order; an unknown session is invalid, not not-found.
        #expect(await code { try await apply(store, .moveSession(pid("a"), sid("s2"), index: 0)) } == .invalidRequest)
        #expect(await code { try await apply(store, .moveSession(pid("a"), home.id, index: 0)) } == .invalidRequest)
        #expect(await code { try await apply(store, .moveSession(pid("a"), sid("ghost"), index: 0)) } == .invalidRequest)
    }

    @Test func moreThanTheMaximumOpsIsInvalid() async throws {
        let (temp, _, _, store) = try makeStore()
        defer { temp.remove() }
        try await seed(store)
        let ops = Array(repeating: SidebarOp.setProjectSort(.alphabetical), count: SidebarApplyParams.maxOps + 1)
        #expect(await code { try await store.applySidebar(ops) } == .invalidRequest)
        #expect(await store.sidebar.projectSort == .manual)
        #expect(await code { try await store.applySidebar(Array(ops.dropLast())) } == nil)
    }

    @Test func aBatchWithAnInvalidOpChangesNothingAndPublishesNothing() async throws {
        let (temp, paths, hub, store) = try makeStore()
        defer { temp.remove() }
        try await seed(store)
        let before = await store.sidebar
        let events = hub.subscribe()
        var iterator = events.makeAsyncIterator()
        #expect(await code {
            try await store.applySidebar([.moveProject(pid("d"), group: nil, index: 0), .moveGroup(gid("nope"), index: 0)])
        } == .notFound)
        #expect(await store.sidebar == before)
        #expect(!FileManager.default.fileExists(atPath: paths.sidebarFile.path))
        // The next event is the one a later, valid batch publishes.
        _ = try await apply(store, .setProjectSort(.alphabetical))
        guard case let .sidebar(layout)? = await iterator.next()?.event else { Issue.record("expected a sidebar event"); return }
        #expect(layout.projectSort == .alphabetical)
    }

    @Test func aFailedWriteLeavesMemoryAndEventsUntouched() async throws {
        let (temp, paths, hub, store) = try makeStore()
        defer { temp.remove() }
        try await seed(store)
        // A directory where the file goes makes the atomic write fail.
        try FileManager.default.createDirectory(at: paths.sidebarFile, withIntermediateDirectories: true)
        let before = await store.sidebar
        let events = hub.subscribe()
        var iterator = events.makeAsyncIterator()
        await #expect(throws: (any Error).self) { try await store.applySidebar([.setProjectSort(.alphabetical)]) }
        #expect(await store.sidebar == before)
        try FileManager.default.removeItem(at: paths.sidebarFile)
        _ = try await apply(store, .setSessionSort(.recentActivity))
        guard case let .sidebar(layout)? = await iterator.next()?.event else { Issue.record("expected a sidebar event"); return }
        #expect(layout.projectSort == .manual)
        #expect(layout.sessionSort == .recentActivity)
    }

    @Test func indicesAreClamped() async throws {
        let (temp, _, _, store) = try makeStore()
        defer { temp.remove() }
        try await seed(store)
        #expect(shape(try await apply(store, .moveProject(pid("c"), group: nil, index: -5))) == ["c", "a", "b", "d"])
        #expect(shape(try await apply(store, .moveProject(pid("c"), group: nil, index: 99))) == ["a", "b", "d", "c"])
        _ = try await apply(store, .createGroup(gid("g"), name: "G", index: -3, projectIDs: [pid("a")]))
        #expect(shape(await store.sidebar) == ["G[a]", "b", "d", "c"])
        #expect(shape(try await apply(store, .moveProject(pid("b"), group: gid("g"), index: 99))) == ["G[a,b]", "d", "c"])
        #expect(shape(try await apply(store, .moveProject(pid("c"), group: gid("g"), index: -1))) == ["G[c,a,b]", "d"])
        #expect(shape(try await apply(store, .moveGroup(gid("g"), index: 99))) == ["d", "G[c,a,b]"])
        #expect(shape(try await apply(store, .moveGroup(gid("g"), index: -2))) == ["G[c,a,b]", "d"])
    }

    // MARK: Persistence

    @Test func theLayoutSurvivesARestart() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let items = try await seed(store)
        try await store.insert(session("s1", in: items[0], at: 1))
        try await store.insert(session("s2", in: items[0], at: 2))
        _ = try await apply(
            store, .createGroup(gid("g"), name: "G", index: 0, projectIDs: [pid("c"), pid("a")]),
            .moveSession(pid("a"), sid("s2"), index: 0), .setProjectSort(.manual), .setSessionSort(.recentActivity)
        )
        let expected = await store.sidebar
        let reloaded = StateStore(paths: paths, hub: EventHub())
        try await reloaded.load()
        #expect(await reloaded.sidebar == expected)
        #expect(await reloaded.snapshot.sidebar == expected)
        #expect(shape(expected) == ["G[c,a]", "b", "d"])
    }

    @Test func theLayoutLoadsWithoutAProjectsDirectory() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        _ = try await apply(store, .setProjectSort(.alphabetical))
        try FileManager.default.removeItem(at: paths.projectsRoot)
        let reloaded = StateStore(paths: paths, hub: EventHub())
        #expect(try await reloaded.load().isEmpty)
        #expect(await reloaded.sidebar.projectSort == .alphabetical)
    }

    @Test func aMissingFileIsTheEmptyLayout() async throws {
        let (temp, _, _, store) = try makeStore()
        defer { temp.remove() }
        #expect(try await store.load().isEmpty)
        #expect(await store.sidebar == SidebarLayout.empty)
        #expect(await store.snapshot.sidebar == SidebarLayout.empty)
    }

    @Test func aCorruptFileIsQuarantinedAndStartupSucceeds() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        try Data("not json".utf8).write(to: paths.sidebarFile)
        let issues = try await store.load()
        #expect(issues.map(\.file) == [paths.sidebarFile.path])
        #expect(await store.sidebar == SidebarLayout.empty)
        #expect(!FileManager.default.fileExists(atPath: paths.sidebarFile.path))
        _ = try await apply(store, .setProjectSort(.alphabetical))
        #expect(FileManager.default.fileExists(atPath: paths.sidebarFile.path))
    }

    @Test func aHostileFileOfTheWrongShapeNeverThrows() async throws {
        for text in ["[]", #"{"version":1}"#, #"{"version":1,"layout":null}"#, #"{"version":1,"layout":{"entries":"x","sessionOrder":[]}}"#] {
            let (temp, paths, _, store) = try makeStore()
            defer { temp.remove() }
            try Data(text.utf8).write(to: paths.sidebarFile)
            _ = try await store.load()
            #expect(shape(await store.sidebar).isEmpty)
        }
    }

    @Test func aNewerFileIsIgnoredAndLeftInPlace() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        let text = #"{"version":2,"layout":{"entries":[],"projectSort":"alphabetical"}}"#
        try Data(text.utf8).write(to: paths.sidebarFile)
        _ = try await store.load()
        #expect(await store.sidebar.projectSort == .manual)
        #expect(try String(contentsOf: paths.sidebarFile, encoding: .utf8) == text)
    }

    @Test func aHostileLayoutIsNormalisedFirstOccurrenceWinsAndUnknownIDsDropped() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        try await seed(store)
        let text = """
        {"version":1,"layout":{"entries":[
        {"kind":"project","id":"test:a"},
        {"kind":"group","group":{"id":"test:g","name":"G","projectIDs":["test:a","test:b","test:ghost"]}},
        {"kind":"group","group":{"id":"test:g","name":"Dup","projectIDs":["test:c"]}},
        {"kind":"project","id":"test:ghost"},
        {"kind":"mystery"}],
        "sessionOrder":{"test:a":["test:nope"],"test:ghost":[]}}}
        """
        try Data(text.utf8).write(to: paths.sidebarFile)
        let reloaded = StateStore(paths: paths, hub: EventHub())
        try await reloaded.load()
        // a stays where it came first; b is the group's; the duplicate group is dropped, so c is missing and appended with d.
        #expect(shape(await reloaded.sidebar) == ["a", "G[b]", "c", "d"])
        #expect(await reloaded.sidebar.sessionOrder[pid("a")] == [])
        #expect(await reloaded.sidebar.sessionOrder[pid("ghost")] == nil)
    }

    // MARK: Events

    @Test func applyPublishesTheEffectiveLayoutOnlyWhenItChanged() async throws {
        let (temp, _, hub, store) = try makeStore()
        defer { temp.remove() }
        try await seed(store)
        let events = hub.subscribe()
        var iterator = events.makeAsyncIterator()
        _ = try await apply(store, .moveProject(pid("d"), group: nil, index: 0))
        guard case let .sidebar(layout)? = await iterator.next()?.event else { Issue.record("expected a sidebar event"); return }
        #expect(shape(layout) == ["d", "a", "b", "c"])
        // Same result again, an empty batch and a sort set to its current value publish nothing.
        _ = try await apply(store, .moveProject(pid("d"), group: nil, index: 0))
        _ = try await store.applySidebar([])
        _ = try await apply(store, .setProjectSort(.manual))
        _ = try await apply(store, .setProjectSort(.alphabetical))
        guard case let .sidebar(next)? = await iterator.next()?.event else { Issue.record("expected a sidebar event"); return }
        #expect(next.projectSort == .alphabetical)
    }

    @Test func aNoOpApplyDoesNotWriteAFile() async throws {
        let (temp, paths, _, store) = try makeStore()
        defer { temp.remove() }
        try await seed(store)
        _ = try await store.applySidebar([])
        #expect(!FileManager.default.fileExists(atPath: paths.sidebarFile.path))
    }

    @Test func addingAProjectAppendsItAndPublishes() async throws {
        let (temp, _, hub, store) = try makeStore()
        defer { temp.remove() }
        try await seed(store)
        let events = hub.subscribe()
        var iterator = events.makeAsyncIterator()
        let added = project("e", created: 5)
        try await store.addProject(at: added.path) { added }
        #expect(await iterator.next()?.event == .projectUpserted(added))
        guard case let .sidebar(layout)? = await iterator.next()?.event else { Issue.record("expected a sidebar event"); return }
        #expect(shape(layout) == ["a", "b", "c", "d", "e"])
        // Re-adding the same path changes nothing.
        try await store.addProject(at: added.path) { added }
        _ = try await apply(store, .setSessionSort(.recentActivity))
        guard case let .sidebar(next)? = await iterator.next()?.event else { Issue.record("expected a sidebar event"); return }
        #expect(next.sessionSort == .recentActivity)
    }

    @Test func creatingASessionAppendsItToTheOrderAndPublishes() async throws {
        let (temp, _, hub, store) = try makeStore()
        defer { temp.remove() }
        let items = try await seed(store)
        let events = hub.subscribe()
        var iterator = events.makeAsyncIterator()
        let created = session("s1", in: items[1])
        try await store.insert(created)
        #expect(await iterator.next()?.event == .sessionUpserted(created))
        guard case let .sidebar(layout)? = await iterator.next()?.event else { Issue.record("expected a sidebar event"); return }
        #expect(layout.sessionOrder[pid("b")] == [created.id])
    }

    @Test func renamingAProjectReordersOnlyUnderAlphabetical() async throws {
        let (temp, _, hub, store) = try makeStore()
        defer { temp.remove() }
        try await seed(store)
        let events = hub.subscribe()
        var iterator = events.makeAsyncIterator()
        try await store.updateProject(pid("a")) { $0.name = "zzz" }
        #expect(await iterator.next()?.event.name == "project.upserted")
        #expect(shape(await store.sidebar) == ["a", "b", "c", "d"])
        _ = try await apply(store, .setProjectSort(.alphabetical))
        #expect(shape(await store.sidebar) == ["b", "c", "d", "a"])
        guard case .sidebar? = await iterator.next()?.event else { Issue.record("expected a sidebar event"); return }
        try await store.updateProject(pid("a")) { $0.name = "aaa" }
        #expect(await iterator.next()?.event.name == "project.upserted")
        guard case let .sidebar(layout)? = await iterator.next()?.event else { Issue.record("expected a sidebar event"); return }
        #expect(shape(layout) == ["a", "b", "c", "d"])
    }

    @Test func removingAProjectPrunesItFromGroupsAndSessionOrderPersistsAndPublishes() async throws {
        let (temp, paths, hub, store) = try makeStore()
        defer { temp.remove() }
        let items = try await seed(store)
        try await store.insert(session("s1", in: items[1]))
        _ = try await apply(
            store, .createGroup(gid("g"), name: "G", index: 0, projectIDs: [pid("b"), pid("c")]),
            .moveSession(pid("b"), sid("s1"), index: 0)
        )
        let events = hub.subscribe()
        var iterator = events.makeAsyncIterator()
        try await store.removeProject(pid("b"))
        #expect(await iterator.next()?.event == .projectRemoved(ProjectRemoved(projectID: pid("b"))))
        guard case let .sidebar(layout)? = await iterator.next()?.event else { Issue.record("expected a sidebar event"); return }
        #expect(shape(layout) == ["G[c]", "a", "d"])
        #expect(layout.sessionOrder[pid("b")] == nil)
        let file = try PercolatorJSON.decoder().decode(SidebarFileProbe.self, from: Data(contentsOf: paths.sidebarFile))
        #expect(shape(file.layout) == ["G[c]", "a", "d"])
        #expect(file.layout.sessionOrder[pid("b")] == nil)
        #expect(file.layout.sessionOrder.values.flatMap { $0 }.isEmpty)
    }

    // MARK: Manager and handler

    func handler(_ f: ManagerFixture) -> RequestHandler {
        RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
    }

    @Test func sidebarApplyAnswersWithTheEffectiveLayoutAndPublishesIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let events = f.hub.subscribe()
        var iterator = events.makeAsyncIterator()
        let response = await handler(f).handle(.sidebarApply(SidebarApplyParams(ops: [.setProjectSort(.alphabetical)])))
        guard case let .sidebarLayout(layout) = response else { Issue.record("expected sidebarLayout, got \(response)"); return }
        #expect(layout.projectSort == .alphabetical)
        #expect(layout.projectIDs == [project.id])
        #expect(await iterator.next()?.event == .sidebar(layout))
    }

    @Test func aRemoteConnectionMayApplyTheSidebar() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let response = await handler(f).handle(
            .sidebarApply(SidebarApplyParams(ops: [.setSessionSort(.recentActivity)])), connection: UUID(), isRemote: true
        )
        guard case let .sidebarLayout(layout) = response else { Issue.record("expected sidebarLayout, got \(response)"); return }
        #expect(layout.sessionSort == .recentActivity)
    }

    @Test func invalidOpsComeBackAsFailures() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let response = await handler(f).handle(.sidebarApply(SidebarApplyParams(ops: [.deleteGroup(gid("nope"))])))
        guard case let .failure(error) = response else { Issue.record("expected failure, got \(response)"); return }
        #expect(error.code == .notFound)
    }

    @Test func theWelcomeSnapshotCarriesTheEffectiveSidebar() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let response = await handler(f).handle(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test)))
        guard case let .welcome(welcome) = response else { Issue.record("expected welcome, got \(response)"); return }
        #expect(welcome.snapshot.sidebar == (await f.store.sidebar))
        #expect(welcome.snapshot.sidebar?.projectIDs == [project.id])
    }
}
