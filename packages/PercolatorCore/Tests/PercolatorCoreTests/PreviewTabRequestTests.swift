import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `preview.open` end to end through `RequestHandler` with a real `FileService` (#475, ADR 0004): the read scope decides,
/// the tab is stored in `Session.previewTabs`, closed through `layout.apply`, kept over a restart.
@Suite(.timeLimit(.minutes(1))) struct PreviewTabRequestTests {
    struct Rig {
        let f: ManagerFixture
        let handler: RequestHandler
        let session: Session
        let other: Session
        let agent: AgentID
        /// Outside every workspace: only touched paths in it are readable.
        let outside: TempDir

        static func make() async throws -> Rig {
            let f = try await ManagerFixture.make()
            let outside = try TempDir()
            let session = try await f.rootSession(named: "mine")
            let other = try await f.rootSession(named: "other")
            let agents = f.agents
            let files = FileService(
                store: f.store, clock: ManualClock(), hub: f.hub, touched: { await agents.touchedPaths(in: $0) }, home: outside.url.path,
                followers: FileFollowers(watching: FakeWatching(), clock: ManualClock())
            )
            let handler = RequestHandler(
                manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, files: files, hostID: ManagerFixture.host, gate: .test
            )
            return Rig(f: f, handler: handler, session: session, other: other, agent: try #require(session.agents.first?.id), outside: outside)
        }

        func say(_ text: String) {
            f.agents.hub.publish(
                .assistantBlocks(AssistantBlocks(messageID: UUID().uuidString, parentToolUseID: nil, startIndex: 0, blocks: [.text(text)])), for: agent
            )
        }

        func open(_ path: String, region: LayoutRegion? = nil, in session: SessionID? = nil, scope: ToolScope? = nil) async -> Response {
            let request = Request.previewOpen(PreviewOpenParams(sessionID: session ?? self.session.id, path: path, region: region))
            return await handler.handle(request, connection: UUID(), isRemote: false, scope: scope)
        }

        func stored() async throws -> Session { try #require(await f.store.session(session.id)) }

        func remove() {
            outside.remove()
            f.temp.remove()
        }
    }

    private struct Unexpected: Error { let response: Response }

    private func tab(_ response: Response) throws -> PreviewTab {
        guard case .previewTab(let tab) = response else { throw Unexpected(response: response) }
        return tab
    }

    private func code(_ response: Response) -> ProtocolError.Code? {
        guard case .failure(let error) = response else { return nil }
        return error.code
    }

    @Test func aWorkspaceFileOpensOnceHoweverItIsSpelled() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        try FileManager.default.createDirectory(at: rig.f.repo.appending(path: "docs"), withIntermediateDirectories: true)
        try Data("# a".utf8).write(to: rig.f.repo.appending(path: "docs/a.md"))
        let first = try tab(await rig.open("docs/a.md"))
        #expect(first.path == "docs/a.md")
        #expect(first.id.host == ManagerFixture.host)
        for spelling in ["./docs/a.md", "docs//a.md", rig.f.repo.appending(path: "docs/a.md").path] {
            #expect(try tab(await rig.open(spelling, region: .main)) == first, "\(spelling)")
        }
        let stored = try await rig.stored()
        #expect(stored.previewTabs == [first])
        #expect(stored.effectiveLayout.region(of: .preview(first.id)) == .side)
        // A file that doesn't exist yet is still the session's to preview (the tab says it is missing).
        #expect(try tab(await rig.open("later.md")).path == "later.md")
    }

    @Test func aTouchedFileOutsideOpensOnceInEitherSpellingAndAnUntouchedOneIsRefused() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        let file = rig.outside.url.appending(path: "cv.pdf")
        try Data("%PDF".utf8).write(to: file)
        let before = try await rig.stored()
        #expect(code(await rig.open(file.path)) == .outsideWorkspace)
        #expect(code(await rig.open("../cv.pdf")) == .outsideWorkspace)
        #expect(try await rig.stored() == before)

        // TempDir is canonical (`/private/tmp/…`): the agent names it `/tmp/…`.
        let short = file.path.replacing("/private/tmp/", with: "/tmp/", maxReplacements: 1)
        rig.say("Wrote [the CV](\(short)).")
        let opened = try tab(await rig.open(short))
        #expect(opened.path == file.path)
        #expect(try tab(await rig.open(file.path)) == opened)
        #expect(try await rig.stored().previewTabs == [opened])
    }

    @Test func theWorkspaceRootIsNoFile() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        #expect(code(await rig.open("")) == .invalidRequest)
        #expect(code(await rig.open(".")) == .invalidRequest)
        #expect(code(await rig.open(rig.f.repo.path)) == .invalidRequest)
        #expect(try await rig.stored().previewTabs == nil)
    }

    @Test func openingInACollapsedSideShowsItAndClosingDropsTheEntry() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        _ = try await rig.f.manager.applyLayout(LayoutApplyParams(sessionID: rig.session.id, op: .setCollapsed(.side, true)))
        let opened = try tab(await rig.open("a.md"))
        #expect(try await rig.stored().effectiveLayout.sideCollapsed == false)
        _ = try await rig.f.manager.applyLayout(LayoutApplyParams(sessionID: rig.session.id, op: .setCollapsed(.side, true)))
        #expect(try tab(await rig.open("a.md")) == opened)
        #expect(try await rig.stored().effectiveLayout.sideCollapsed == false)

        guard case .session = await rig.handler.handle(.layoutApply(LayoutApplyParams(sessionID: rig.session.id, op: .closeTab(.preview(opened.id))))) else {
            Issue.record("expected the layout"); return
        }
        let stored = try await rig.stored()
        #expect(stored.previewTabs == nil)
        #expect(stored.effectiveLayout.region(of: .preview(opened.id)) == nil)
        // A closed tab's id can't be opened back through the layout: it no longer exists.
        let reopen = await rig.handler.handle(.layoutApply(LayoutApplyParams(sessionID: rig.session.id, op: .openTab(.preview(opened.id), in: .side, at: nil))))
        #expect(code(reopen) == .notFound)
    }

    @Test func withoutAFileServiceNothingOpens() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        let bare = RequestHandler(manager: rig.f.manager, store: rig.f.store, agents: rig.f.agents, terminals: rig.f.terminals, hostID: ManagerFixture.host, gate: .test)
        #expect(code(await bare.handle(.previewOpen(PreviewOpenParams(sessionID: rig.session.id, path: "a.md")), connection: UUID())) == .invalidRequest)
        #expect(try await rig.stored().previewTabs == nil)
    }

    @Test func unknownAndArchivedSessionsAreRefused() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        #expect(code(await rig.open("a.md", in: SessionID(host: ManagerFixture.host, local: "nope"))) == .notFound)
        _ = try await rig.f.manager.archiveSession(SessionArchiveParams(sessionID: rig.session.id, removeWorktree: false, force: true))
        #expect(code(await rig.open("a.md")) == .invalidRequest)
        #expect(try await rig.stored().previewTabs == nil)
    }

    @Test func aToolMayOpenMoveAndClosePreviewsOnlyInItsOwnSession() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        let scope = ToolScope(sessionID: rig.session.id, agentID: rig.agent)
        let opened = try tab(await rig.open("a.md", scope: scope))
        guard case .failure(let denied) = await rig.open("a.md", in: rig.other.id, scope: scope) else { Issue.record("expected denial"); return }
        #expect(denied.message.contains("not allowed for this tool"))
        #expect(await rig.f.store.session(rig.other.id)?.previewTabs == nil)

        let theirs = try tab(await rig.open("b.md", in: rig.other.id))
        let ops: [LayoutOp] = [.moveTab(.preview(opened.id), to: .main, at: nil), .closeTab(.preview(opened.id))]
        guard case .session(let updated) = await rig.handler.handle(.layoutApply(LayoutApplyParams(sessionID: rig.session.id, ops: ops)), connection: UUID(), isRemote: false, scope: scope) else {
            Issue.record("expected the layout"); return
        }
        #expect(updated.previewTabs == nil)
        for op: LayoutOp in [.closeTab(.preview(theirs.id)), .openTab(.preview(theirs.id), in: .side, at: nil), .moveTab(.preview(theirs.id), to: .main, at: nil)] {
            let response = await rig.handler.handle(.layoutApply(LayoutApplyParams(sessionID: rig.session.id, op: op)), connection: UUID(), isRemote: false, scope: scope)
            guard case .failure(let error) = response else { Issue.record("expected denial of \(op)"); continue }
            #expect(error.message.contains("not allowed for this tool"))
        }
        #expect(await rig.f.store.session(rig.other.id)?.previewTabs == [theirs])
    }

    /// #478 (ADR 0004): an agent's own `preview.open` (its `workspace_open kind:file` call) touches the path it names, so
    /// the open never races the transcript line carrying that call. Only for the calling tool: a local or remote client
    /// naming the same untouched path is refused, and the call reaches no other session nor an archived one.
    @Test func aToolsOwnOpenTouchesThePathItNames() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        let file = rig.outside.url.appending(path: "report.pdf")
        try Data("%PDF".utf8).write(to: file)
        let short = file.path.replacing("/private/tmp/", with: "/tmp/", maxReplacements: 1)
        let scope = ToolScope(sessionID: rig.session.id, agentID: rig.agent)
        #expect(code(await rig.open(short)) == .outsideWorkspace)
        let remote = await rig.handler.handle(
            .previewOpen(PreviewOpenParams(sessionID: rig.session.id, path: short)), connection: UUID(), isRemote: true, scope: nil
        )
        #expect(code(remote) == .outsideWorkspace)
        #expect(try await rig.stored().previewTabs == nil)

        let opened = try tab(await rig.open(short, scope: scope))
        #expect(opened.path == file.path)
        #expect(try await rig.stored().previewTabs == [opened])
        // Touched for that call only: the path isn't in the session's set until the transcript says so.
        #expect(await rig.f.agents.touchedPaths(in: rig.session.id).isEmpty)
        // A `..` path is never touched, whoever names it.
        #expect(code(await rig.open(rig.outside.url.path + "/x/../report.pdf", scope: scope)) == .outsideWorkspace)

        _ = try await rig.f.manager.archiveSession(SessionArchiveParams(sessionID: rig.session.id, removeWorktree: false, force: true))
        #expect(code(await rig.open(short, scope: scope)) == .invalidRequest)
    }

    @Test func previewTabsSurviveARestart() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        let opened = try tab(await rig.open("a.md"))
        await rig.f.store.flush()
        let reloaded = StateStore(paths: rig.f.paths, hub: EventHub())
        _ = try await reloaded.load()
        let back = try #require(await reloaded.session(rig.session.id))
        #expect(back.previewTabs == [opened])
        #expect(back.effectiveLayout.region(of: .preview(opened.id)) == .side)
    }

    @Test func anOlderOrHostileSessionsFileLoads() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        let opened = try tab(await rig.open("a.md"))
        await rig.f.store.flush()
        let file = rig.f.paths.projectDirectory(rig.session.projectID).appending(path: "sessions.json")
        let original = try Data(contentsOf: file)

        // Older daemon: no field at all.
        try rewrite(file, from: original) { entry in entry.removeValue(forKey: "previewTabs") }
        let older = StateStore(paths: rig.f.paths, hub: EventHub())
        _ = try await older.load()
        let loaded = try #require(await older.session(rig.session.id))
        #expect(loaded.previewTabs == nil)
        #expect(loaded.effectiveLayout.region(of: .preview(opened.id)) == nil)

        // Hostile: a repeated id, an entry without a path, a tab the layout doesn't place, a placed surface with no tab.
        let ghost = "\(ManagerFixture.host):ghost"
        let stray = "\(ManagerFixture.host):stray"
        try rewrite(file, from: original) { entry in
            entry["previewTabs"] = [
                ["id": opened.id.description, "path": "a.md"], ["id": opened.id.description, "path": "other.md"],
                ["id": "\(ManagerFixture.host):nopath"], ["id": stray, "path": "s.md"],
            ]
            if var layout = entry["layout"] as? [String: Any], var side = layout["side"] as? [Any] {
                side.append(["kind": "preview", "id": ghost])
                layout["side"] = side
                entry["layout"] = layout
            }
        }
        let hostile = StateStore(paths: rig.f.paths, hub: EventHub())
        _ = try await hostile.load()
        let survived = try #require(await hostile.session(rig.session.id))
        #expect(survived.previewTabs == [opened])
        let surfaces = LayoutRegion.allCases.flatMap { survived.effectiveLayout.surfaces(in: $0) }
        #expect(surfaces.filter { if case .preview = $0 { true } else { false } } == [.preview(opened.id)])
    }

    private func rewrite(_ file: URL, from original: Data, _ edit: (inout [String: Any]) -> Void) throws {
        var object = try #require(try JSONSerialization.jsonObject(with: original) as? [String: Any])
        object["sessions"] = try #require(object["sessions"] as? [[String: Any]]).map { entry -> [String: Any] in
            var copy = entry
            edit(&copy)
            return copy
        }
        try JSONSerialization.data(withJSONObject: object).write(to: file)
    }
}
