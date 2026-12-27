import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `context.workItems` (#1649): the host's live sessions on an issue in a panel's stdin, and the runs their changes cause,
/// told apart from other refreshes by `event.on`.
@Suite(.timeLimit(.minutes(1))) struct PanelWorkItemsTests {
    typealias Rig = PanelServiceRefreshTests.Rig

    private static let context = #","context":["workItems"]"#

    private static func seen(_ rig: Rig) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: rig.data.appending(path: "seen.json")))
    }

    private static func item(_ number: Int) throws -> WorkItem {
        try #require(WorkItemRecognizer.item(for: "https://github.com/Me/app/issues/\(number)"))
    }

    private static func start(_ rig: Rig, on number: Int, in project: ProjectID? = nil) async throws -> Session {
        let params = SessionCreateParams(projectID: project ?? rig.session.projectID, name: "on \(number)", workspace: .root, workItem: try item(number))
        return try await rig.f.manager.createSession(params).session
    }

    private static func otherProject(_ rig: Rig) async throws -> Project {
        try await rig.f.manager.addProject(path: GitFixture.makeRepository(in: rig.f.temp.url, name: "other").path)
    }

    @Test func onlyADeclaredFieldGivesTheHostsSessionsOnIssues() async throws {
        let bare = try await Rig.make()
        defer { bare.f.temp.remove() }
        _ = try await bare.open(refresh: "null")
        #expect(try Self.seen(bare)["context"]?["workItems"] == nil)

        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let made = try await Self.start(rig, on: 42, in: Self.otherProject(rig).id)
        _ = try await rig.open(refresh: "null", extra: Self.context)
        // The tab's own session has no item: only the other project's is there, with these fields and no more.
        #expect(try Self.seen(rig)["context"]?["workItems"] == .array([.object([
            "session": .string(made.id.description), "tracker": .string("github"), "reference": .string("#42"),
            "url": .string("https://github.com/Me/app/issues/42"),
        ])]))
        #expect(try Self.seen(rig)["context"]?["workItemsTruncated"] == nil)
    }

    @Test func anEntryAppearingOrGoingInAnyProjectRerunsAndSaysWhy() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        _ = try await rig.open(refresh: #"{"hidden":"always"}"#, extra: Self.context)
        // A session without an item, and an archived one never given, change nothing.
        await rig.panels.sessionChanged(rig.session)
        var made = try await Self.start(rig, on: 42, in: Self.otherProject(rig).id)
        var unseen = made
        unseen.status = .archived
        await rig.panels.sessionChanged(unseen)
        #expect(await staysFalse(for: .milliseconds(200)) { rig.runs > 1 })

        await rig.panels.sessionChanged(made)
        #expect(await waitFor { rig.runs == 2 })
        #expect(try Self.seen(rig)["event"] == .object(["kind": .string("refresh"), "on": .array([.string("workItems")])]))

        // Its name, activity or agents say nothing about the issue.
        made.name = "renamed"
        made.lastActivityAt = made.lastActivityAt.addingTimeInterval(60)
        await rig.panels.sessionChanged(made)
        #expect(await staysFalse(for: .milliseconds(200)) { rig.runs > 2 })

        made.status = .archived
        await rig.panels.sessionChanged(made)
        #expect(await waitFor { rig.runs == 3 })
    }

    @Test func aRemovedProjectsOrFailedSessionGoesToo() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let other = try await Self.otherProject(rig)
        _ = try await Self.start(rig, on: 42, in: other.id)
        let failed = try await Self.start(rig, on: 43)
        _ = try await rig.open(refresh: #"{"hidden":"always"}"#, extra: Self.context)
        await rig.panels.start(visibility: SessionVisibility(), hub: rig.f.hub)
        try await rig.f.store.removeProject(other.id)
        #expect(await waitFor { (try? Self.seen(rig))?["context"]?["workItems"]?.arrayValue?.count == 1 })
        try await rig.f.store.removeSession(failed.id)
        #expect(await waitFor { (try? Self.seen(rig))?["context"]?["workItems"]?.arrayValue?.isEmpty == true })
        await rig.panels.stop()
    }

    @Test func theyAreBoundedMostRecentlyActiveFirstWithoutArchivedOnes() throws {
        func session(_ index: Int, activity: Int, status: SessionStatus = .idle, item: WorkItem?) -> Session {
            Session(
                id: SessionID(host: ManagerFixture.host, local: "s\(index)"), projectID: ProjectID(host: ManagerFixture.host, local: "p\(index)"),
                name: "s", workspace: .root, status: status, agents: [], createdAt: Date(timeIntervalSince1970: 0),
                lastActivityAt: Date(timeIntervalSince1970: TimeInterval(activity)), workItem: item)
        }
        let item = try Self.item(1)
        let few = PanelContextState.workItems([
            session(3, activity: 5, item: item), session(2, activity: 9, item: item), session(1, activity: 5, item: item),
            session(4, activity: 20, status: .archived, item: item), session(5, activity: 20, item: nil),
        ])
        #expect(few.entries.compactMap { $0["session"]?.stringValue?.split(separator: ":").last.map(String.init) } == ["s2", "s1", "s3"])
        #expect(!few.truncated)
        let many = PanelContextState.workItems((0 ... PanelContextState.maxWorkItems).map { session($0, activity: $0, item: item) })
        #expect(many.truncated && many.entries.count == PanelContextState.maxWorkItems)
    }

    @Test func aChangeWhileARunReadsThemCounts() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let made = try await Self.start(rig, on: 42)
        var given = PanelWorkItemsGiven()
        let unread = [given.changed(made.id, to: made), given.removed(made.projectID)]
        given.record([made])
        let same = [given.changed(made.id, to: made), given.removed(ProjectID(host: ManagerFixture.host, local: "x"))]
        let gone = given.removed(made.projectID)
        let goneAlready = given.changed(made.id, to: nil)
        given.reset()
        let duringTheNextRead = given.changed(made.id, to: made)
        #expect(unread == [true, true] && same == [false, false])
        #expect(gone && !goneAlready && duringTheNextRead)
    }

    @Test func oneRunForSeveralWaitingTriggersKeepsTheStrongest() {
        typealias Trigger = PanelService.Trigger
        let items = Trigger.refresh(.events([.workItems]))
        #expect(items.replacing(nil) == items)
        #expect(items.replacing(.state) == .state && Trigger.state.replacing(items) == .state)
        #expect(items.replacing(.refresh(.other)) == .refresh(.other) && Trigger.refresh(.other).replacing(items) == .refresh(.other))
        #expect(items.replacing(.refresh(.events([.git]))) == .refresh(.events([.git, .workItems])))
    }

    /// Such a run may have fetched nothing: were the interval to start over, sessions coming and going would hold it off for good.
    @Test func aRunForWorkItemsAloneLeavesTheIntervalAsItWas() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let tab = try await rig.open(refresh: #"{"every":60,"hidden":"always"}"#, extra: Self.context)
        #expect(await waitFor { await rig.panels.armedGap(of: tab.id) == .seconds(60) })
        await rig.clock.waitForSleeper(dueWithin: .seconds(60))
        rig.clock.advance(by: .seconds(40))
        await rig.panels.sessionChanged(try await Self.start(rig, on: 42))
        #expect(await waitFor { rig.runs == 2 })
        _ = try await rig.view(tab) { !$0.running }
        await rig.clock.waitForSleeper(dueWithin: .seconds(20))
        rig.clock.advance(by: .seconds(20))
        #expect(await waitFor { rig.runs == 3 })
        #expect(try Self.seen(rig)["event"] == .object(["kind": .string("refresh")]))
    }

    @Test func theTimersRunNamesNoEvent() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let tab = try await rig.open(refresh: #"{"every":60,"hidden":"always"}"#, extra: Self.context)
        try await rig.fireTimer(tab, after: .seconds(60))
        #expect(await waitFor { rig.runs == 2 })
        #expect(try Self.seen(rig)["event"] == .object(["kind": .string("refresh")]))
    }
}
