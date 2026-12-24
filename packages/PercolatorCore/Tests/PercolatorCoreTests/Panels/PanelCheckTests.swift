import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// The agents' panel requests (#1426): `panel.list` and `panel.check` through `RequestHandler`, and what a tool connection
/// may send. A check runs the program once without a tab and never a verb; an unapproved project panel never runs.
@Suite(.timeLimit(.minutes(1))) struct PanelCheckTests {
    typealias Rig = PanelServiceTests.Rig

    private func check(_ rig: Rig, _ panel: String = "prs", props: [String: JSONValue]? = nil, state: [String: JSONValue]? = nil, event: JSONValue? = nil)
        async throws -> PanelCheckResult {
        let response = await rig.handler.handle(
            .panelCheck(PanelCheckParams(sessionID: rig.session.id, panel: panel, props: props, state: state, event: event)))
        guard case .panelChecked(let check) = response else { throw PanelServiceTests.Unexpected(response: response) }
        return check
    }

    private func list(_ rig: Rig) async throws -> [PanelInfo] {
        let response = await rig.handler.handle(.panelList(PanelListParams(sessionID: rig.session.id)))
        guard case .panels(let panels) = response else { throw PanelServiceTests.Unexpected(response: response) }
        return panels
    }

    private func seen(_ rig: Rig) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: rig.data.appending(path: "seen.json")))
    }

    private func code(_ response: Response) -> ProtocolError.Code? {
        guard case .failure(let error) = response else { return nil }
        return error.code
    }

    @Test func aCheckRunsTheProgramWithItsInputsWithoutATabAndNeverRunsTheThen() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder)
        try rig.write(#"{"panelAPI":1,"body":{"kind":"empty","title":"One"},"then":{"verb":"session.create","project":"x"}}"#, "out.json")
        try rig.write("warming up", "stderr")
        let sessions = await rig.f.store.snapshot.sessions.count
        let event: JSONValue = .object(["kind": .string("callback"), "id": .string("merge")])
        let result = try await check(rig, props: ["limit": .number(3)], state: ["q": .string("bug")], event: event)
        #expect(PanelFake.title(result.tree) == "One" && result.tree?.then?.verb == "session.create")
        #expect(result.error == nil && result.approval == nil && result.stderr == "warming up" && result.milliseconds != nil)
        let input = try seen(rig)
        #expect(input["event"] == event && input["state"] == .object(["q": .string("bug")]))
        #expect(input["props"] == .object(["limit": .number(3), "repo": .string("x")]))
        #expect(input["context"]?["path"] == .string(rig.f.repo.path))
        #expect(await rig.f.store.session(rig.session.id)?.panelTabs == nil)
        #expect(await rig.f.store.snapshot.sessions.count == sessions)
    }

    @Test func aCheckWithoutAnEventIsAnOpenRunAndANonObjectEventIsRefused() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder)
        try rig.write(PanelFake.tree("One"), "out.json")
        _ = try await check(rig)
        #expect(try seen(rig)["event"] == .object(["kind": .string("open")]))
        let bad = await rig.handler.handle(.panelCheck(PanelCheckParams(sessionID: rig.session.id, panel: "prs", event: .string("open"))))
        #expect(code(bad) == .invalidRequest)
        #expect(PanelFake.runs(in: rig.data) == 1)
    }

    @Test func aFailingRunReportsItsStatusStderrAndValidationErrors() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder)
        try rig.write("boom", "stderr")
        try rig.write("2", "status")
        let failed = try await check(rig)
        #expect(failed.tree == nil && failed.error?.exitCode == 2 && failed.error?.stderr == "boom" && failed.stderr == "boom")
        try FileManager.default.removeItem(at: rig.data.appending(path: "status"))
        try rig.write(#"{"panelAPI":1,"body":{"kind":"sparkles"}}"#, "out.json")
        let invalid = try await check(rig)
        #expect(invalid.tree == nil && invalid.error?.message.contains("sparkles") == true)
    }

    @Test func aBadOrNewerManifestReportsWithoutRunning() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder, manifest: #"{"panelAPI":9,"title":"T","run":"./run"}"#)
        let newer = try await check(rig)
        #expect(newer.problem == .needsNewer && newer.error != nil && newer.tree == nil && newer.milliseconds == nil)
        #expect(PanelFake.runs(in: rig.data) == 0)
    }

    @Test func aCancelledCheckKillsTheProgramAndThrowsCancellation() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder)
        try rig.write("", "hang")
        let panels = rig.panels
        let params = PanelCheckParams(sessionID: rig.session.id, panel: "prs")
        let checking = Task { try await panels.check(params) }
        #expect(await waitFor { PanelFake.runs(in: rig.data) == 1 })
        checking.cancel()
        await #expect(throws: CancellationError.self) { try await checking.value }
    }

    /// A stop ends a check's program before it returns, and a check after it never runs one.
    @Test func stoppingEndsACheckInFlightAndRefusesNewOnes() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder)
        try rig.write("", "hang")
        let panels = rig.panels
        let params = PanelCheckParams(sessionID: rig.session.id, panel: "prs")
        let checking = Task { try await panels.check(params) }
        #expect(await waitFor { PanelFake.runs(in: rig.data) == 1 })
        await panels.stop()
        await #expect(throws: CancellationError.self) { try await checking.value }
        #expect(code(await rig.handler.handle(.panelCheck(params))) == .unsupported)
        #expect(PanelFake.runs(in: rig.data) == 1)
    }

    @Test func anUnknownPanelIsNotFound() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let response = await rig.handler.handle(.panelCheck(PanelCheckParams(sessionID: rig.session.id, panel: "nope")))
        #expect(code(response) == .panelNotFound)
    }

    @Test func anUnapprovedProjectPanelNeverRunsAndRunsOnceApproved() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.projectFolder)
        try rig.write(PanelFake.tree("Mine"), "out.json")
        let waiting = try await check(rig)
        let approval = try #require(waiting.approval)
        #expect(approval.panel == "prs" && !approval.changed && waiting.tree == nil && waiting.error == nil && waiting.milliseconds == nil)
        #expect(PanelFake.runs(in: rig.data) == 0)
        #expect(await rig.trust(approval.hash) == .accepted)
        #expect(PanelFake.title(try await check(rig).tree) == "Mine")
        // Any change to the folder needs a new approval.
        try Data("x".utf8).write(to: rig.projectFolder.appending(path: "extra"))
        #expect(try await check(rig).approval?.changed == true)
        #expect(PanelFake.runs(in: rig.data) == 1)
    }

    @Test func aProjectPanelWhoseFolderCantBeReadNeitherRunsNorListsAsApproved() async throws {
        let rig = try await Rig.make()
        let locked = rig.projectFolder.appending(path: "locked", directoryHint: .isDirectory)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            rig.f.temp.remove()
        }
        try PanelFake.install(at: rig.projectFolder)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        let result = try await check(rig)
        #expect(result.error?.message == "Couldn't read the panel's folder" && result.tree == nil && result.approval == nil)
        #expect(PanelFake.runs(in: rig.data) == 0)
        #expect(try await list(rig).first?.needsApproval == true)
    }

    @Test func aCheckLeavesAnOpenTabOfThePanelAsItWas() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder)
        try rig.write(PanelFake.tree("Tab"), "out.json")
        let tab = try await rig.open()
        let before = try await rig.view(tab) { $0.tree != nil && !$0.running }
        try rig.write(PanelFake.tree("Checked"), "out.json")
        #expect(PanelFake.title(try await check(rig).tree) == "Checked")
        #expect(try await rig.view(tab) == before)
    }

    @Test func theListHasEveryPanelInScopeByName() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        #expect(try await list(rig).isEmpty)
        try PanelFake.install(at: rig.f.paths.panels.appending(path: "zeta", directoryHint: .isDirectory))
        try PanelFake.install(at: rig.f.paths.panels.appending(path: "broken", directoryHint: .isDirectory), manifest: "{")
        try PanelFake.install(at: rig.hostFolder)
        try PanelFake.install(
            at: rig.projectPanels.appending(path: "prs", directoryHint: .isDirectory),
            manifest: #"{"panelAPI":1,"capabilities":[],"title":"Mine","symbol":"star","run":"./run"}"#)
        let panels = try await list(rig)
        #expect(panels.map(\.name) == ["broken", "prs", "zeta"])
        let broken = try #require(panels.first)
        #expect(broken.source == .host && broken.title == nil && broken.error != nil && !broken.needsApproval)
        // The project's panel shadows the host's of the same name, and waits for approval.
        let prs = panels[1]
        #expect(prs.source == .project && prs.title == "Mine" && prs.symbol == "star" && prs.needsApproval && prs.error == nil)
        #expect(prs.folder == rig.projectFolder.path)
        #expect(panels[2].title == "Fake" && panels[2].source == .host && !panels[2].needsApproval)
        // Declared props come with the fake's manifest; none for one without them or one that doesn't parse.
        #expect(panels[2].props == nil && panels[2].propValues == ["limit": .number(10), "repo": .string("x")])
        #expect(broken.propValues == nil && prs.propValues == nil)
    }

    /// #1568: the settings sheet reads the session's own list, so it has each manifest's refresh, a worktree-only panel's too.
    @Test func theListCarriesEachPanelsRefreshAlsoOfOneOnlyInTheWorktree() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder, manifest: #"{"panelAPI":1,"capabilities":[],"title":"P","run":"./run","refresh":{"every":120,"hidden":"always"}}"#)
        try PanelFake.install(
            at: rig.f.paths.panels.appending(path: "still", directoryHint: .isDirectory), manifest: #"{"panelAPI":1,"capabilities":[],"title":"S","run":"./run"}"#)
        let worktree = try await rig.f.manager.createSession(SessionCreateParams(
            projectID: rig.session.projectID, name: "wt", workspace: .newWorktree(branch: "wt", baseRef: nil))).session
        #expect(await waitFor { await rig.f.store.session(worktree.id)?.status != .creating })
        let project = try #require(await rig.f.store.project(rig.session.projectID))
        let live = try #require(await rig.f.store.session(worktree.id))
        let own = PanelCatalog.projectPanels(in: live.workspace(in: project)).appending(path: "own", directoryHint: .isDirectory)
        try PanelFake.install(at: own, manifest: #"{"panelAPI":1,"capabilities":[],"title":"O","run":"./run","refresh":60}"#)
        guard case .panels(let panels) = await rig.handler.handle(.panelList(PanelListParams(sessionID: worktree.id))) else {
            Issue.record("expected panels")
            return
        }
        #expect(panels.map(\.name) == ["own", "prs", "still"])
        #expect(panels.map(\.refresh) == [PanelRefreshInfo(every: 60, hidden: .backoff), PanelRefreshInfo(every: 120, hidden: .always), PanelRefreshInfo(every: nil, hidden: .backoff)])
        #expect(try await !list(rig).map(\.name).contains("own"))
    }

    @Test func theListCarriesEachManifestsDeclaredPropsAndNoneForAnEmptyObject() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(
            at: rig.f.paths.panels.appending(path: "issue", directoryHint: .isDirectory),
            manifest: #"{"panelAPI":1,"capabilities":[],"title":"Issue","run":"./run","props":{"issue":1,"repo":"a/b"}}"#)
        try PanelFake.install(
            at: rig.f.paths.panels.appending(path: "empty", directoryHint: .isDirectory),
            manifest: #"{"panelAPI":1,"capabilities":[],"title":"Empty","run":"./run","props":{}}"#)
        let panels = try await list(rig)
        #expect(panels.first { $0.name == "issue" }?.propValues == ["issue": .number(1), "repo": .string("a/b")])
        #expect(panels.first { $0.name == "empty" }?.propValues == nil)
    }

    @Test func aBareHandlerListsNothingAndRefusesChecks() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession(named: "mine")
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        #expect(await handler.handle(.panelList(PanelListParams(sessionID: session.id))) == .panels([]))
        let gone = await handler.handle(.panelList(PanelListParams(sessionID: SessionID(host: session.id.host, local: "gone"))))
        #expect(code(gone) == .notFound)
        let check = await handler.handle(.panelCheck(PanelCheckParams(sessionID: session.id, panel: "prs")))
        #expect(code(check) == .unsupported)
    }

    /// A callback event runs a button's code: an agent whose mode only reads may check open and state events only.
    @Test func aReadOnlyAgentChecksOpenAndStateEventsButNoCallback() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder)
        try rig.write(PanelFake.tree("One"), "out.json")
        let scope = ToolScope(sessionID: rig.session.id, agentID: try #require(rig.session.agents.first?.id))
        func scoped(_ event: JSONValue?) async -> Response {
            await rig.handler.handle(
                .panelCheck(PanelCheckParams(sessionID: rig.session.id, panel: "prs", event: event)), connection: UUID(), isRemote: false, scope: scope)
        }
        let callback: JSONValue = .object(["kind": .string("callback"), "id": .string("merge")])
        guard case .panelChecked = await scoped(callback) else {
            Issue.record("a callback check from an agent that may write was refused")
            return
        }
        _ = try await rig.f.manager.updateProjectSetting(
            UpdateProjectSettingParams(projectID: rig.session.projectID, key: .permissionMode, user: .set(.string("plan"))))
        let refused = await scoped(callback)
        #expect(code(refused) == .permissionDenied, "\(refused)")
        #expect(PanelFake.runs(in: rig.data) == 1)
        for event: JSONValue? in [nil, .object(["kind": .string("open")]), .object(["kind": .string("state")])] {
            guard case .panelChecked = await scoped(event) else {
                Issue.record("a read-only agent's \(String(describing: event)) check was refused")
                return
            }
        }
        #expect(PanelFake.runs(in: rig.data) == 4)
    }

    @Test func aToolMayListCheckOpenAndReadItsOwnSessionsPanelsOnly() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder)
        try rig.write(PanelFake.tree("One"), "out.json")
        let other = try await rig.f.rootSession(named: "other")
        let agent = try #require(rig.session.agents.first?.id)
        let scope = ToolScope(sessionID: rig.session.id, agentID: agent)
        func scoped(_ request: Request) async -> Response {
            await rig.handler.handle(request, connection: UUID(), isRemote: false, scope: scope)
        }
        guard case .panels(let panels) = await scoped(.panelList(PanelListParams(sessionID: rig.session.id))) else {
            Issue.record("expected panels")
            return
        }
        #expect(panels.map(\.name) == ["prs"])
        guard case .panelChecked = await scoped(.panelCheck(PanelCheckParams(sessionID: rig.session.id, panel: "prs"))) else {
            Issue.record("expected panelChecked")
            return
        }
        guard case .panelTab(let tab) = await scoped(.panelOpen(PanelOpenParams(sessionID: rig.session.id, panel: "prs", region: .side))) else {
            Issue.record("expected panelTab")
            return
        }
        guard case .panelView(let view) = await scoped(.panelView(PanelTabTarget(sessionID: rig.session.id, tabID: tab.id))) else {
            Issue.record("expected panelView")
            return
        }
        #expect(view.tabID == tab.id)
        // Its session's panel tab moves and closes like a preview; one it doesn't hold doesn't.
        let ghost = PanelTabID(host: tab.id.host, local: "ghost")
        guard case .failure = await scoped(.layoutApply(LayoutApplyParams(sessionID: rig.session.id, ops: [.closeTab(.panel(ghost))]))) else {
            Issue.record("closing a panel tab the session doesn't hold wasn't denied")
            return
        }
        guard case .session = await scoped(.layoutApply(LayoutApplyParams(sessionID: rig.session.id, ops: [.moveTab(.panel(tab.id), to: .main, at: nil)])))
        else {
            Issue.record("moving its own panel tab was refused")
            return
        }
        guard case .session(let closed) = await scoped(.layoutApply(LayoutApplyParams(sessionID: rig.session.id, ops: [.closeTab(.panel(tab.id))]))) else {
            Issue.record("closing its own panel tab was refused")
            return
        }
        #expect(closed.panelTabs == nil)
        // Another session's panels, and the person's own requests, never.
        let denied: [Request] = [
            .panelList(PanelListParams(sessionID: other.id)),
            .panelCheck(PanelCheckParams(sessionID: other.id, panel: "prs")),
            .panelOpen(PanelOpenParams(sessionID: other.id, panel: "prs")),
            .panelView(PanelTabTarget(sessionID: other.id, tabID: tab.id)),
            .panelSetState(PanelSetStateParams(sessionID: rig.session.id, tabID: tab.id, state: ["q": .string("x")])),
            .panelRefresh(PanelTabTarget(sessionID: rig.session.id, tabID: tab.id)),
            .panelTrust(PanelTrustParams(sessionID: rig.session.id, panel: "prs", hash: "h")),
            .panelAct(PanelActParams(sessionID: rig.session.id, tabID: tab.id, input: .action(PanelVerb(verb: "refresh"), rows: nil))),
        ]
        for request in denied {
            guard case .failure(let error) = await scoped(request) else {
                Issue.record("\(request.method) wasn't denied")
                continue
            }
            #expect(error.message.contains("not allowed for this tool"), "\(request.method)")
        }
        #expect(await rig.f.store.session(other.id)?.panelTabs == nil)
    }
}
