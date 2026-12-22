import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Percolator's own state in a panel's stdin `context` (#1479): `panel.json`'s `context` declares `sessions` and `tabs`,
/// only declared fields go in, they stay bounded, and each reruns the tab on its own session event.
@Suite(.timeLimit(.minutes(1))) struct PanelContextStateTests {
    typealias Rig = PanelServiceRefreshTests.Rig

    private static func seenContext(_ rig: Rig) throws -> JSONValue? {
        try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: rig.data.appending(path: "seen.json")))["context"]
    }

    @Test func theManifestParsesContextAndImpliesItsEvents() throws {
        func parse(_ extra: String) throws(PanelManifestError) -> PanelManifest {
            try PanelManifest.parse(Data(#"{"panelAPI":1,"capabilities":[],"title":"T","run":"./run"\#(extra)}"#.utf8))
        }
        let plain = try parse("")
        #expect(plain.context.isEmpty && plain.refresh == .none)
        let declared = try parse(#","context":["sessions"," tabs","sessions","later"],"refresh":{"on":["git"]}"#)
        #expect(declared.context == ["sessions", "tabs", "later"])
        #expect(declared.contextFields == [.sessions, .tabs])
        #expect(declared.unknownContext == ["later"])
        #expect(declared.refresh.on == [.git, .sessions, .tabs])
        #expect(declared.refresh.every == nil)
        #expect(throws: PanelManifestError.self) { try parse(#","context":"sessions""#) }
        #expect(throws: PanelManifestError.self) { try parse(#","context":[1]"#) }
        let tree = try JSONDecoder().decode(PanelTree.self, from: Data(PanelFake.tree("x").utf8))
        #expect(PanelTreeCheck.capabilityWarnings(tree, manifest: declared) == [
            "panel.json's context names later, which this Percolator doesn't provide",
        ])
    }

    @Test func contextFieldsGoInOnlyWhenDeclared() async throws {
        let bare = try await Rig.make()
        defer { bare.f.temp.remove() }
        _ = try await bare.open(refresh: "null")
        let plain = try #require(try Self.seenContext(bare))
        #expect(plain["sessions"] == nil && plain["tabs"] == nil && plain["host"] != nil)

        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let other = try await rig.f.rootSession(in: rig.session.projectID, named: "other")
        let tab = try await rig.open(refresh: "null", extra: #","context":["sessions","tabs"]"#)
        let context = try #require(try Self.seenContext(rig))
        guard case .array(let sessions)? = context["sessions"] else { Issue.record("no sessions"); return }
        let byName = Dictionary(uniqueKeysWithValues: sessions.compactMap { entry in entry["name"]?.stringValue.map { ($0, entry) } })
        let mine = try #require(byName["mine"])
        #expect(mine["id"] == .string(rig.session.id.description))
        #expect(mine["current"] == .bool(true))
        #expect(mine["status"] != nil && mine["path"] != nil && mine["lastActivity"] != nil)
        guard case .array(let agents)? = mine["agents"], let agent = agents.first else { Issue.record("no agents"); return }
        #expect(agent["provider"] == .string("claude") && agent["status"] == .string("idle"))
        #expect(byName["other"]?["current"] == .bool(false))
        #expect(byName["other"]?["id"] == .string(other.id.description))
        #expect(context["sessionsTruncated"] == nil)
        guard case .array(let tabs)? = context["tabs"] else { Issue.record("no tabs"); return }
        let panelTab = tabs.first { $0["id"] == .string("panel:\(tab.id)") }
        #expect(panelTab?["kind"] == .string("panel") && panelTab?["title"] == .string("prs") && panelTab?["region"] != nil)
    }

    @Test func sessionsAreBoundedNewestFirstWithoutArchivedOnes() throws {
        let host = HostID(rawValue: "h")
        let project = Project(id: ProjectID(host: host, local: "p"), name: "p", path: "/tmp/p", isGitRepository: true)
        let start = Date(timeIntervalSince1970: 1_000_000)
        func session(_ index: Int, status: SessionStatus = .idle) -> Session {
            Session(
                id: SessionID(host: host, local: "s\(index)"), projectID: project.id, name: "s\(index)", workspace: .root, status: status,
                agents: [], createdAt: start, lastActivityAt: start.addingTimeInterval(Double(index)))
        }
        let all = (0 ... PanelContextState.maxSessions).map { session($0) } + [session(9_999, status: .archived)]
        let listed = PanelContextState.sessions(all, current: all[0].id, in: project)
        #expect(listed.truncated)
        #expect(listed.entries.count == PanelContextState.maxSessions)
        #expect(listed.entries.first?["name"] == .string("s\(PanelContextState.maxSessions)"))
        #expect(!listed.entries.contains { $0["name"] == .string("s9999") || $0["name"] == .string("s0") })
        let few = PanelContextState.sessions(Array(all.prefix(3)), current: all[0].id, in: project)
        #expect(!few.truncated && few.entries.count == 3)
    }

    @Test func aSessionOfTheProjectChangingRerunsSessionsPanelsOnly() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let made = try await rig.f.rootSession(in: rig.session.projectID, named: "other")
        _ = try await rig.open(refresh: #"{"hidden":"always"}"#, extra: #","context":["sessions"]"#)
        var other = try #require(await rig.f.store.session(made.id))
        await rig.panels.sessionChanged(other) // as the run was given it
        #expect(await staysFalse(for: .milliseconds(200)) { rig.runs > 1 })

        // Another project's session and an activity-only change are no change.
        var stranger = other
        stranger.projectID = ProjectID(host: ManagerFixture.host, local: "elsewhere")
        stranger.name = "renamed"
        await rig.panels.sessionChanged(stranger)
        other.lastActivityAt = other.lastActivityAt.addingTimeInterval(60)
        await rig.panels.sessionChanged(other)
        #expect(await staysFalse(for: .milliseconds(200)) { rig.runs > 1 })

        other.name = "renamed"
        await rig.panels.sessionChanged(other)
        #expect(await waitFor { rig.runs == 2 })

        other.status = .archived
        await rig.panels.sessionChanged(other)
        #expect(await waitFor { rig.runs == 3 })

        // A session made after the run is a change.
        await rig.panels.sessionChanged(try await rig.f.rootSession(in: rig.session.projectID, named: "third"))
        #expect(await waitFor { rig.runs == 4 })
        // A session the panel was never given, archived: nothing it shows changed.
        var unseen = other
        unseen.id = SessionID(host: ManagerFixture.host, local: "unseen")
        await rig.panels.sessionChanged(unseen)
        #expect(await staysFalse(for: .milliseconds(200)) { rig.runs > 4 })
    }

    @Test func aPanelNotReadingSessionsIgnoresOtherSessions() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        _ = try await rig.open(refresh: #"{"hidden":"always","on":["git","agent"]}"#)
        var other = try await rig.f.rootSession(in: rig.session.projectID, named: "other")
        other.name = "renamed"
        await rig.panels.sessionChanged(other)
        #expect(await staysFalse(for: .milliseconds(200)) { rig.runs > 1 })
    }

    @Test func theSessionsTabsChangingRerunsTabsPanels() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        _ = try await rig.open(refresh: #"{"hidden":"always"}"#, extra: #","context":["tabs"]"#)
        var session = try #require(await rig.f.store.session(rig.session.id))
        await rig.panels.sessionChanged(session)
        session.git = GitSummary(branch: "other")
        await rig.panels.sessionChanged(session)
        #expect(await staysFalse(for: .milliseconds(200)) { rig.runs > 1 })

        var layout = session.effectiveLayout
        layout.setSurfaces(layout.surfaces(in: .bottom) + [.diff], in: .bottom)
        session.layout = layout
        await rig.panels.sessionChanged(session)
        #expect(await waitFor { rig.runs == 2 })
    }

    @Test func eachTabIsComparedWithWhatItsOwnRunWasGiven() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let other = try await rig.f.rootSession(in: rig.session.projectID, named: "other")
        _ = try await rig.open(refresh: #"{"hidden":"always"}"#, extra: #","context":["sessions"]"#)
        // Renamed, its event not here yet: a second tab's first run already reads the new name.
        let renamed = try await rig.f.store.updateSession(other.id) { $0.name = "renamed" }
        _ = await rig.handler.handle(.panelOpen(PanelOpenParams(sessionID: other.id, panel: "prs")))
        #expect(await waitFor { rig.runs == 2 })
        await rig.panels.sessionChanged(renamed)
        #expect(await waitFor { rig.runs == 3 })
        #expect(await staysFalse(for: .milliseconds(200)) { rig.runs > 3 })
    }

    @Test func theSessionsEventWorksWithoutTheContextField() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let other = try await rig.f.rootSession(in: rig.session.projectID, named: "other")
        _ = try await rig.open(refresh: #"{"hidden":"always","on":["sessions"]}"#)
        #expect(try Self.seenContext(rig)?["sessions"] == nil)
        var changed = try #require(await rig.f.store.session(other.id))
        await rig.panels.sessionChanged(changed)
        #expect(await staysFalse(for: .milliseconds(200)) { rig.runs > 1 })
        changed.name = "renamed"
        await rig.panels.sessionChanged(changed)
        #expect(await waitFor { rig.runs == 2 })
    }

    @Test func aSessionWhoseCreationFailedRerunsSessionsPanels() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let other = try await rig.f.rootSession(in: rig.session.projectID, named: "other")
        _ = try await rig.open(refresh: #"{"hidden":"always"}"#, extra: #","context":["sessions"]"#)
        // After the open, which expects one run: a late event of the other session's creation may cause another.
        await rig.panels.start(visibility: SessionVisibility(), hub: rig.f.hub)
        try await rig.f.store.removeSession(other.id)
        #expect(await waitFor {
            guard case .array(let sessions)? = (try? Self.seenContext(rig))?["sessions"] else { return false }
            return sessions.count == 1
        })
        await rig.panels.stop()
    }

    @Test func aChangeWhileARunReadsTheSessionsCounts() throws {
        let host = HostID(rawValue: "h")
        let project = Project(id: ProjectID(host: host, local: "p"), name: "p", path: "/tmp/p", isGitRepository: true)
        let session = Session(
            id: SessionID(host: host, local: "s"), projectID: project.id, name: "s", workspace: .root, status: .idle, agents: [],
            createdAt: Date(), lastActivityAt: Date())
        var given = PanelSessionsGiven()
        let atFirst = given.changed(session.id, to: session)
        given.record([session], in: project)
        let same = given.changed(session.id, to: session)
        given.reset()
        let duringTheNextRead = given.changed(session.id, to: session)
        #expect(atFirst && !same && duringTheNextRead)
    }

    @Test func tabsAreReadWhenTheRunStartsNotWhenItWasAskedFor() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let before = try #require(await rig.f.store.session(rig.session.id))
        let project = try #require(await rig.f.store.project(before.projectID))
        try await rig.f.store.updateSession(before.id) { session in
            var layout = session.effectiveLayout
            layout.setSurfaces(LayoutRegion.allCases.contains { layout.surfaces(in: $0).contains(.files) } ? [] : [.files], in: .bottom)
            session.layout = layout
        }
        let after = try #require(await rig.f.store.session(before.id))
        try #require(PanelContextState.tabs(of: before).entries != PanelContextState.tabs(of: after).entries)
        var manifest = PanelManifest(panelAPI: 1, title: "T", run: ["./run"], timeout: .seconds(1))
        manifest.context = ["tabs"]
        let context = await rig.panels.context(manifest: manifest, session: before, project: project, checkout: rig.f.repo)
        #expect(context.json["tabs"] == .array(PanelContextState.tabs(of: after).entries))
    }
}
