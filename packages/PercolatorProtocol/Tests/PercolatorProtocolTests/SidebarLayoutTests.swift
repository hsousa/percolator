import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct SidebarLayoutTests {
    private static let host = HostID(rawValue: "h")

    private func pid(_ local: String) -> ProjectID { ProjectID(host: Self.host, local: local) }
    private func sid(_ local: String) -> SessionID { SessionID(host: Self.host, local: local) }
    private func gid(_ local: String) -> GroupID { GroupID(host: Self.host, local: local) }
    private func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }

    private func project(_ local: String, name: String? = nil, created: TimeInterval? = nil, home: String? = nil) -> Project {
        Project(
            id: pid(local), name: name ?? local, path: "/p/\(local)", isGitRepository: false,
            homeSessionID: home.map(sid), createdAt: created.map(date)
        )
    }

    private func session(_ local: String, in project: String, created: TimeInterval = 0, active: TimeInterval = 0) -> Session {
        Session(
            id: sid(local), projectID: pid(project), name: local, workspace: .root, status: .idle, agents: [],
            createdAt: date(created), lastActivityAt: date(active)
        )
    }

    private func roundTrip<T: Codable>(_ value: T) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: PercolatorJSON.encoder().encode(value))
    }

    // MARK: Project order

    @Test func emptyLayoutAppendsProjectsByCreatedAtNilFirst() {
        let projects = [project("c", created: 3), project("a", created: 1), project("n"), project("b", created: 2)]
        let result = SidebarLayout.empty.effective(projects: projects, sessions: [])
        #expect(result.projectIDs == [pid("n"), pid("a"), pid("b"), pid("c")])
        #expect(result.entries.allSatisfy { if case .project = $0 { true } else { false } })
    }

    @Test func sameCreatedAtTieBreaksOnID() {
        let projects = [project("b", created: 1), project("a", created: 1), project("y"), project("x")]
        #expect(SidebarLayout.empty.effective(projects: projects, sessions: []).projectIDs == [pid("x"), pid("y"), pid("a"), pid("b")])
    }

    @Test func unknownProjectsAreDropped() {
        let layout = SidebarLayout(entries: [
            .project(pid("ghost")), .project(pid("a")),
            .group(SidebarGroup(id: gid("g"), name: "G", projectIDs: [pid("ghost2"), pid("b")]))
        ])
        let result = layout.effective(projects: [project("a"), project("b")], sessions: [])
        #expect(result.entries == [.project(pid("a")), .group(SidebarGroup(id: gid("g"), name: "G", projectIDs: [pid("b")]))])
    }

    @Test func duplicateProjectKeepsFirstOccurrence() {
        let layout = SidebarLayout(entries: [
            .project(pid("a")),
            .group(SidebarGroup(id: gid("g"), name: "G", projectIDs: [pid("a"), pid("b"), pid("b")])),
            .project(pid("b"))
        ])
        let result = layout.effective(projects: [project("a"), project("b")], sessions: [])
        #expect(result.entries == [.project(pid("a")), .group(SidebarGroup(id: gid("g"), name: "G", projectIDs: [pid("b")]))])
    }

    @Test func duplicateGroupIDKeepsFirst() {
        let layout = SidebarLayout(entries: [
            .group(SidebarGroup(id: gid("g"), name: "First", projectIDs: [pid("a")])),
            .group(SidebarGroup(id: gid("g"), name: "Second", projectIDs: [pid("b")]))
        ])
        let result = layout.effective(projects: [project("a"), project("b")], sessions: [])
        #expect(result.entries == [
            .group(SidebarGroup(id: gid("g"), name: "First", projectIDs: [pid("a")])),
            .project(pid("b"))
        ])
    }

    @Test func emptyGroupIsKept() {
        let layout = SidebarLayout(entries: [.group(SidebarGroup(id: gid("g"), name: "Empty"))])
        #expect(layout.effective(projects: [], sessions: []).entries == layout.entries)
    }

    @Test func groupWhoseProjectsAllVanishedStays() {
        let layout = SidebarLayout(entries: [.group(SidebarGroup(id: gid("g"), name: "G", projectIDs: [pid("gone")]))])
        #expect(layout.effective(projects: [], sessions: []).entries == [.group(SidebarGroup(id: gid("g"), name: "G"))])
    }

    @Test func missingProjectsAppendAfterStoredEntries() {
        let layout = SidebarLayout(entries: [.project(pid("z"))])
        let result = layout.effective(projects: [project("z", created: 9), project("a", created: 1)], sessions: [])
        #expect(result.projectIDs == [pid("z"), pid("a")])
    }

    @Test func alphabeticalSortsTopLevelAndGroupMembersGroupsStay() {
        let layout = SidebarLayout(
            entries: [
                .project(pid("p3")),
                .group(SidebarGroup(id: gid("g"), name: "G", projectIDs: [pid("p5"), pid("p4")])),
                .project(pid("p1")),
                .project(pid("p2"))
            ],
            projectSort: .alphabetical
        )
        let projects = [
            project("p1", name: "Alpha"), project("p2", name: "Charlie"), project("p3", name: "Bravo"),
            project("p4", name: "delta"), project("p5", name: "Echo")
        ]
        let result = layout.effective(projects: projects, sessions: [])
        #expect(result.entries == [
            .project(pid("p1")),
            .group(SidebarGroup(id: gid("g"), name: "G", projectIDs: [pid("p4"), pid("p5")])),
            .project(pid("p3")),
            .project(pid("p2"))
        ])
        #expect(result.projectSort == .alphabetical)
    }

    @Test func alphabeticalTiesBreakOnID() {
        let layout = SidebarLayout(entries: [.project(pid("b")), .project(pid("a"))], projectSort: .alphabetical)
        let result = layout.effective(projects: [project("a", name: "Same"), project("b", name: "Same")], sessions: [])
        #expect(result.projectIDs == [pid("a"), pid("b")])
    }

    @Test func alphabeticalIncludesAppendedProjects() {
        let layout = SidebarLayout(entries: [.project(pid("a"))], projectSort: .alphabetical)
        let result = layout.effective(projects: [project("a", name: "Zulu"), project("b", name: "Alpha")], sessions: [])
        #expect(result.projectIDs == [pid("b"), pid("a")])
    }

    @Test func effectiveIsIdempotent() {
        let layout = SidebarLayout(entries: [.project(pid("ghost")), .project(pid("b"))], sessionOrder: [pid("b"): [sid("s2")]])
        let projects = [project("a", created: 1), project("b", created: 2)]
        let sessions = [session("s1", in: "b", created: 1), session("s2", in: "b", created: 2)]
        let once = layout.effective(projects: projects, sessions: sessions)
        #expect(once.effective(projects: projects, sessions: sessions) == once)
    }

    @Test func projectIDsFlattensGroupsInOrder() {
        let layout = SidebarLayout(entries: [
            .project(pid("a")),
            .group(SidebarGroup(id: gid("g"), name: "G", projectIDs: [pid("b"), pid("c")])),
            .group(SidebarGroup(id: gid("h"), name: "H")),
            .project(pid("d"))
        ])
        #expect(layout.projectIDs == [pid("a"), pid("b"), pid("c"), pid("d")])
    }

    // MARK: Session order

    @Test func storedSessionOrderIsKeptAndUnknownIDsDropped() {
        let layout = SidebarLayout(sessionOrder: [pid("a"): [sid("s2"), sid("ghost"), sid("s1"), sid("s2")]])
        let sessions = [session("s1", in: "a", created: 1), session("s2", in: "a", created: 2)]
        let result = layout.effective(projects: [project("a")], sessions: sessions)
        #expect(result.sessionOrder[pid("a")] == [sid("s2"), sid("s1")])
    }

    @Test func sessionOfAnotherProjectIsDropped() {
        let layout = SidebarLayout(sessionOrder: [pid("a"): [sid("other"), sid("s1")]])
        let sessions = [session("s1", in: "a"), session("other", in: "b")]
        let result = layout.effective(projects: [project("a"), project("b")], sessions: sessions)
        #expect(result.sessionOrder[pid("a")] == [sid("s1")])
        #expect(result.sessionOrder[pid("b")] == [sid("other")])
    }

    @Test func newSessionsAppendByCreatedAtThenID() {
        let layout = SidebarLayout(sessionOrder: [pid("a"): [sid("s9")]])
        let sessions = [
            session("s9", in: "a", created: 9), session("sb", in: "a", created: 2), session("sa", in: "a", created: 2),
            session("s1", in: "a", created: 1)
        ]
        let result = layout.effective(projects: [project("a")], sessions: sessions)
        #expect(result.sessionOrder[pid("a")] == [sid("s9"), sid("s1"), sid("sa"), sid("sb")])
    }

    @Test func homeSessionIsExcluded() {
        let layout = SidebarLayout(sessionOrder: [pid("a"): [sid("home"), sid("s1")]])
        let sessions = [session("home", in: "a"), session("s1", in: "a", created: 1)]
        let result = layout.effective(projects: [project("a", home: "home")], sessions: sessions)
        #expect(result.sessionOrder[pid("a")] == [sid("s1")])
    }

    @Test func sessionOrderOfUnknownProjectIsDropped() {
        let layout = SidebarLayout(sessionOrder: [pid("ghost"): [sid("s1")]])
        let result = layout.effective(projects: [project("a")], sessions: [session("s1", in: "ghost")])
        #expect(result.sessionOrder[pid("ghost")] == nil)
        #expect(result.sessionOrder[pid("a")] == [])
    }

    @Test func recentActivitySortsByLastActivityDescendingThenID() {
        let layout = SidebarLayout(sessionOrder: [pid("a"): [sid("s1"), sid("s2"), sid("s3"), sid("s4")]], sessionSort: .recentActivity)
        let sessions = [
            session("s1", in: "a", active: 10), session("s2", in: "a", active: 30),
            session("s3", in: "a", active: 20), session("s4", in: "a", active: 20)
        ]
        let result = layout.effective(projects: [project("a")], sessions: sessions)
        #expect(result.sessionOrder[pid("a")] == [sid("s2"), sid("s3"), sid("s4"), sid("s1")])
        #expect(result.sessionSort == .recentActivity)
        #expect(layout.sessionOrder[pid("a")] == [sid("s1"), sid("s2"), sid("s3"), sid("s4")])
    }

    // MARK: Codable

    @Test func layoutRoundTrips() throws {
        let layout = SidebarLayout(
            entries: [.project(pid("a")), .group(SidebarGroup(id: gid("g"), name: "G", projectIDs: [pid("b")]))],
            sessionOrder: [pid("a"): [sid("s1"), sid("s2")], pid("b"): []],
            projectSort: .alphabetical, sessionSort: .recentActivity
        )
        #expect(try roundTrip(layout) == layout)
        #expect(try roundTrip(SidebarLayout.empty) == .empty)
    }

    @Test func layoutWireShape() throws {
        let layout = SidebarLayout(
            entries: [.project(pid("a")), .group(SidebarGroup(id: gid("g"), name: "G", projectIDs: [pid("b")]))],
            sessionOrder: [pid("a"): [sid("s1")]]
        )
        let json = try #require(JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(layout)) as? [String: Any])
        let entries = try #require(json["entries"] as? [[String: Any]])
        #expect(entries[0]["kind"] as? String == "project")
        #expect(entries[0]["id"] as? String == "h:a")
        #expect(entries[1]["kind"] as? String == "group")
        #expect((json["sessionOrder"] as? [String: [String]]) == ["h:a": ["h:s1"]])
        #expect(json["projectSort"] as? String == "manual")
        #expect(json["sessionSort"] as? String == "manual")
    }

    @Test func everyOpRoundTrips() throws {
        let ops: [SidebarOp] = [
            .moveProject(pid("a"), group: gid("g"), index: 2), .moveProject(pid("a"), group: nil, index: 0),
            .moveGroup(gid("g"), index: 1), .createGroup(gid("g"), name: "G", index: 0, projectIDs: [pid("a"), pid("b")]),
            .renameGroup(gid("g"), name: "New"), .deleteGroup(gid("g")), .moveSession(pid("a"), sid("s"), index: 3),
            .setProjectSort(.alphabetical), .setSessionSort(.recentActivity)
        ]
        for op in ops { #expect(try roundTrip(op) == op) }
        let params = SidebarApplyParams(ops: ops)
        #expect(try roundTrip(params) == params)
        #expect(SidebarApplyParams.maxOps == 64)
    }

    @Test func opWireShapeIsPinned() throws {
        let goldens: [(SidebarOp, String)] = [
            (.moveProject(pid("a"), group: gid("g"), index: 2), #"{"moveProject":{"_0":"h:a","group":"h:g","index":2}}"#),
            (.moveProject(pid("a"), group: nil, index: 0), #"{"moveProject":{"_0":"h:a","index":0}}"#),
            (.moveGroup(gid("g"), index: 1), #"{"moveGroup":{"_0":"h:g","index":1}}"#),
            (
                .createGroup(gid("g"), name: "G", index: 0, projectIDs: [pid("a"), pid("b")]),
                #"{"createGroup":{"_0":"h:g","index":0,"name":"G","projectIDs":["h:a","h:b"]}}"#
            ),
            (.renameGroup(gid("g"), name: "New"), #"{"renameGroup":{"_0":"h:g","name":"New"}}"#),
            (.deleteGroup(gid("g")), #"{"deleteGroup":{"_0":"h:g"}}"#),
            (.moveSession(pid("a"), sid("s"), index: 3), #"{"moveSession":{"_0":"h:a","_1":"h:s","index":3}}"#),
            (.setProjectSort(.alphabetical), #"{"setProjectSort":{"_0":"alphabetical"}}"#),
            (.setSessionSort(.recentActivity), #"{"setSessionSort":{"_0":"recentActivity"}}"#)
        ]
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting.insert(.sortedKeys)
        for (op, golden) in goldens {
            #expect(try PercolatorJSON.decoder().decode(SidebarOp.self, from: Data(golden.utf8)) == op)
            #expect(String(decoding: try encoder.encode(op), as: UTF8.self) == golden)
        }
    }

    @Test func unknownOpRejectsTheWholeBatch() {
        let json = #"{"ops":[{"setProjectSort":{"_0":"manual"}},{"explode":{"_0":"h:a"}}]}"#
        #expect(throws: (any Error).self) { try PercolatorJSON.decoder().decode(SidebarApplyParams.self, from: Data(json.utf8)) }
    }

    @Test func nonArraySessionOrderValueDropsOnlyThatKey() throws {
        let json = #"{"sessionOrder":{"h:a":3,"h:b":["h:s1"],"h:c":{"x":1}}}"#
        let layout = try PercolatorJSON.decoder().decode(SidebarLayout.self, from: Data(json.utf8))
        #expect(layout.sessionOrder == [pid("b"): [sid("s1")]])
    }

    @Test func malformedGroupMemberDropsOnlyItself() throws {
        let json = #"""
        {"entries":[{"kind":"group","group":{"id":"h:g","name":"G","projectIDs":["h:b","bad",7,"h:c"]}},
        {"kind":"group","group":{"id":"h:n","projectIDs":["h:d"]}},
        {"kind":"group","group":{"id":"bad","name":"X","projectIDs":["h:e"]}},
        {"kind":"group","group":{"id":"h:m","name":"M","projectIDs":"oops"}}]}
        """#
        let layout = try PercolatorJSON.decoder().decode(SidebarLayout.self, from: Data(json.utf8))
        #expect(layout.entries == [
            .group(SidebarGroup(id: gid("g"), name: "G", projectIDs: [pid("b"), pid("c")])),
            .group(SidebarGroup(id: gid("m"), name: "M"))
        ])
    }

    @Test func duplicateProjectsArgumentDoesNotDuplicateAppendedEntries() {
        let projects = [project("a", created: 1), project("a", created: 1), project("b", created: 2)]
        #expect(SidebarLayout.empty.effective(projects: projects, sessions: []).projectIDs == [pid("a"), pid("b")])
    }

    @Test func entryRoundTripsBothKinds() throws {
        let entries: [SidebarEntry] = [.project(pid("a")), .group(SidebarGroup(id: gid("g"), name: "G", projectIDs: [pid("b")]))]
        for entry in entries { #expect(try roundTrip(entry) == entry) }
    }

    @Test func unknownEntryKindIsDroppedNotFatal() throws {
        let json = #"""
        {"entries":[{"kind":"project","id":"h:a"},{"kind":"banana","x":1},{"kind":"group"},"junk",
        {"kind":"group","group":{"id":"h:g","name":"G","projectIDs":["h:b"]}}],"sessionOrder":{},"projectSort":"manual","sessionSort":"manual"}
        """#
        let layout = try PercolatorJSON.decoder().decode(SidebarLayout.self, from: Data(json.utf8))
        #expect(layout.entries == [.project(pid("a")), .group(SidebarGroup(id: gid("g"), name: "G", projectIDs: [pid("b")]))])
    }

    @Test func layoutDecodeToleratesMissingKeysUnknownSortsAndBadSessionOrder() throws {
        let empty = try PercolatorJSON.decoder().decode(SidebarLayout.self, from: Data("{}".utf8))
        #expect(empty == .empty)
        let json = #"{"projectSort":"zigzag","sessionSort":7,"sessionOrder":{"h:a":["h:s1","bad",3],"nocolon":["h:s2"]}}"#
        let layout = try PercolatorJSON.decoder().decode(SidebarLayout.self, from: Data(json.utf8))
        #expect(layout.projectSort == .manual)
        #expect(layout.sessionSort == .manual)
        #expect(layout.sessionOrder == [pid("a"): [sid("s1")]])
    }

    @Test func snapshotWithoutSidebarDecodesNil() throws {
        let snapshot = try PercolatorJSON.decoder().decode(Snapshot.self, from: Data(#"{"projects":[],"sessions":[]}"#.utf8))
        #expect(snapshot.sidebar == nil)
    }

    @Test func snapshotSidebarRoundTrips() throws {
        let layout = SidebarLayout(entries: [.project(pid("a"))], projectSort: .alphabetical)
        let snapshot = Snapshot(projects: [], sessions: [], sidebar: layout)
        #expect(try roundTrip(snapshot).sidebar == layout)
    }

    @Test func projectWithoutCreatedAtDecodesNilAndOmitsIt() throws {
        let json = #"{"id":"h:p","name":"n","path":"/p","isGitRepository":false}"#
        let decoded = try PercolatorJSON.decoder().decode(Project.self, from: Data(json.utf8))
        #expect(decoded.createdAt == nil)
        let encoded = try #require(JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(decoded)) as? [String: Any])
        #expect(encoded["createdAt"] == nil)
    }

    @Test func projectCreatedAtRoundTrips() throws {
        let value = project("p", created: 1_000)
        #expect(try roundTrip(value).createdAt == date(1_000))
    }

    @Test func envelopesRoundTrip() throws {
        let layout = SidebarLayout(entries: [.project(pid("a"))])
        let envelopes: [Envelope] = [
            .request(id: 1, .sidebarApply(SidebarApplyParams(ops: [.setProjectSort(.alphabetical)]))),
            .response(id: 1, .sidebarLayout(layout)),
            .event(SequencedEvent(seq: 1, event: .sidebar(layout)))
        ]
        for envelope in envelopes { #expect(try roundTrip(envelope) == envelope) }
    }

    @Test func parentPathDropsTheLastComponent() {
        func parent(_ path: String) -> String { project("p").with(path: path).parentPath }
        #expect(parent("/Users/me/Code/app") == "/Users/me/Code")
        #expect(parent("/Users/me/Code/app///") == "/Users/me/Code")
        #expect(parent("/x") == "/")
        #expect(parent("") == "/")
        #expect(parent("a/b") == "/a")
    }
}

private extension Project {
    func with(path: String) -> Project {
        var copy = self
        copy.path = path
        return copy
    }
}
