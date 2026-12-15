import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Panel tabs end to end through `RequestHandler` (#1416, ADR 0050): `panel.open` stores the tab in `Session.panelTabs`,
/// `panel.setState` its toolbar values, `layout.apply` closes it, a restart keeps it; `panel.view`/`panel.act` answer for a
/// tab the session holds until the runner (#1417) and verbs (#1424) arrive.
@Suite(.timeLimit(.minutes(1))) struct PanelTabRequestTests {
    struct Rig {
        let f: ManagerFixture
        let handler: RequestHandler
        let session: Session
        let other: Session

        static func make() async throws -> Rig {
            let f = try await ManagerFixture.make()
            let session = try await f.rootSession(named: "mine")
            let other = try await f.rootSession(named: "other")
            let handler = RequestHandler(
                manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test
            )
            return Rig(f: f, handler: handler, session: session, other: other)
        }

        func open(
            _ panel: String, props: [String: JSONValue]? = nil, region: LayoutRegion? = nil, in session: SessionID? = nil
        ) async -> Response {
            await handler.handle(.panelOpen(PanelOpenParams(sessionID: session ?? self.session.id, panel: panel, props: props, region: region)))
        }

        func setState(_ state: [String: JSONValue], of tab: PanelTabID, in session: SessionID? = nil) async -> Response {
            await handler.handle(.panelSetState(PanelSetStateParams(sessionID: session ?? self.session.id, tabID: tab, state: state)))
        }

        func layout(_ op: LayoutOp) async -> Response {
            await handler.handle(.layoutApply(LayoutApplyParams(sessionID: session.id, op: op)))
        }

        func stored() async throws -> Session { try #require(await f.store.session(session.id)) }
    }

    private struct Unexpected: Error { let response: Response }

    private func tab(_ response: Response) throws -> PanelTab {
        guard case .panelTab(let tab) = response else { throw Unexpected(response: response) }
        return tab
    }

    private func code(_ response: Response) -> ProtocolError.Code? {
        guard case .failure(let error) = response else { return nil }
        return error.code
    }

    @Test func aPanelOpensInMainOncePerPropsAndSiblingsJoinIt() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let first = try tab(await rig.open("prs"))
        #expect(first.id.host == ManagerFixture.host)
        #expect(first == PanelTab(id: first.id, panel: "prs"))
        #expect(try tab(await rig.open("prs", props: [:])) == first)
        #expect(try tab(await rig.open("prs", region: .bottom)) == first)
        let scoped = try tab(await rig.open("prs", props: ["repo": .string("a")]))
        #expect(scoped.id != first.id && scoped.props == ["repo": .string("a")])
        var stored = try await rig.stored()
        #expect(stored.panelTabs == [first, scoped])
        #expect(stored.effectiveLayout.region(of: .panel(first.id)) == .main)
        #expect(stored.effectiveLayout.region(of: .panel(scoped.id)) == .main)

        _ = await rig.layout(.moveTab(.panel(first.id), to: .side, at: nil))
        let joined = try tab(await rig.open("issues"))
        stored = try await rig.stored()
        #expect(stored.effectiveLayout.region(of: .panel(joined.id)) == .main)
        #expect(try tab(await rig.open("board", region: .bottom)).panel == "board")
        #expect(try await rig.stored().effectiveLayout.bottomCollapsed == false)
    }

    @Test func badNamesPropsAndTooManyTabsAreRefused() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        for name in ["", ".", "..", "a/b", "../x", "tab\tname", String(repeating: "x", count: 129)] {
            #expect(code(await rig.open(name)) == .invalidRequest, "\(name)")
        }
        let huge: [String: JSONValue] = ["x": .string(String(repeating: "x", count: PanelTab.maxJSONBytes))]
        #expect(code(await rig.open("prs", props: huge)) == .invalidRequest)
        #expect(try await rig.stored().panelTabs == nil)
        for index in 0..<PanelTab.maxTabs { _ = try tab(await rig.open("p\(index)")) }
        #expect(code(await rig.open("one-more")) == .invalidRequest)
        #expect(try tab(await rig.open("p0")).panel == "p0")
    }

    @Test func toolbarStateIsStoredClearedAndCapped() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let opened = try tab(await rig.open("prs"))
        #expect(await rig.setState(["scope": .string("mine"), "drafts": .bool(true)], of: opened.id) == .accepted)
        #expect(try await rig.stored().panelTabs?.first?.state == ["scope": .string("mine"), "drafts": .bool(true)])
        let huge: [String: JSONValue] = ["q": .string(String(repeating: "x", count: PanelTab.maxJSONBytes))]
        #expect(code(await rig.setState(huge, of: opened.id)) == .invalidRequest)
        #expect(await rig.setState([:], of: opened.id) == .accepted)
        #expect(try await rig.stored().panelTabs == [opened])
        // The same props reuse the tab, keeping its state.
        _ = await rig.setState(["scope": .string("all")], of: opened.id)
        #expect(try tab(await rig.open("prs")).state == ["scope": .string("all")])

        let stranger = PanelTabID(host: ManagerFixture.host, local: "nope")
        #expect(code(await rig.setState([:], of: stranger)) == .notFound)
        #expect(code(await rig.setState([:], of: opened.id, in: rig.other.id)) == .notFound)
    }

    @Test func viewAndActNeedATabTheSessionHolds() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let opened = try tab(await rig.open("prs"))
        let view = await rig.handler.handle(.panelView(PanelTabTarget(sessionID: rig.session.id, tabID: opened.id)))
        #expect(view == .panelView(PanelView(sessionID: rig.session.id, tabID: opened.id)))
        let act = PanelActParams(sessionID: rig.session.id, tabID: opened.id, input: .detail(row: "r"))
        #expect(code(await rig.handler.handle(.panelAct(act))) == .unsupported)

        #expect(code(await rig.handler.handle(.panelView(PanelTabTarget(sessionID: rig.other.id, tabID: opened.id)))) == .notFound)
        let elsewhere = PanelActParams(sessionID: rig.other.id, tabID: opened.id, input: .detail(row: "r"))
        #expect(code(await rig.handler.handle(.panelAct(elsewhere))) == .notFound)
        let unknown = PanelTabTarget(sessionID: SessionID(host: ManagerFixture.host, local: "nope"), tabID: opened.id)
        #expect(code(await rig.handler.handle(.panelView(unknown))) == .notFound)
    }

    @Test func closingTheTabDropsItsEntryAndItsIDCantComeBack() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let opened = try tab(await rig.open("prs"))
        // Closed and reopened in one batch: the tab stays.
        let batch = await rig.handler.handle(.layoutApply(LayoutApplyParams(
            sessionID: rig.session.id, ops: [.closeTab(.panel(opened.id)), .openTab(.panel(opened.id), in: .side, at: nil)])))
        guard case .session(let kept) = batch else { Issue.record("expected the layout"); return }
        #expect(kept.panelTabs == [opened])

        guard case .session = await rig.layout(.closeTab(.panel(opened.id))) else { Issue.record("expected the layout"); return }
        let stored = try await rig.stored()
        #expect(stored.panelTabs == nil)
        #expect(stored.effectiveLayout.region(of: .panel(opened.id)) == nil)
        #expect(code(await rig.layout(.openTab(.panel(opened.id), in: .main, at: nil))) == .notFound)
        #expect(code(await rig.setState([:], of: opened.id)) == .notFound)
    }

    @Test func unknownAndArchivedSessionsAreRefused() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let opened = try tab(await rig.open("prs"))
        #expect(code(await rig.open("prs", in: SessionID(host: ManagerFixture.host, local: "nope"))) == .notFound)
        #expect(code(await rig.setState([:], of: opened.id, in: SessionID(host: ManagerFixture.host, local: "nope"))) == .notFound)
        _ = try await rig.f.manager.archiveSession(SessionArchiveParams(sessionID: rig.session.id, removeWorktree: false, force: true))
        #expect(code(await rig.open("other")) == .invalidRequest)
        #expect(code(await rig.setState(["a": .null], of: opened.id)) == .invalidRequest)
        #expect(try await rig.stored().panelTabs == [opened])
    }

    @Test func panelTabsAndTheirStateSurviveARestart() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let opened = try tab(await rig.open("prs", props: ["repo": .string("a")], region: .side))
        _ = await rig.setState(["scope": .string("mine")], of: opened.id)
        await rig.f.store.flush()
        let reloaded = StateStore(paths: rig.f.paths, hub: EventHub())
        _ = try await reloaded.load()
        let back = try #require(await reloaded.session(rig.session.id))
        #expect(back.panelTabs == [PanelTab(id: opened.id, panel: "prs", props: ["repo": .string("a")], state: ["scope": .string("mine")])])
        #expect(back.effectiveLayout.region(of: .panel(opened.id)) == .side)
    }

    @Test func anOlderOrHostileSessionRowLoads() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let opened = try tab(await rig.open("prs"))
        await rig.f.store.flush()
        let original = try #require(try StateRows.sessionJSON(rig.f.paths, rig.session.id))

        // Older daemon: no field at all; its surface goes with it.
        try rewrite(rig, from: original) { entry in entry.removeValue(forKey: "panelTabs") }
        let older = StateStore(paths: rig.f.paths, hub: EventHub())
        _ = try await older.load()
        let loaded = try #require(await older.session(rig.session.id))
        #expect(loaded.panelTabs == nil)
        #expect(loaded.effectiveLayout.region(of: .panel(opened.id)) == nil)

        // Hostile: a repeated id, an entry without a panel, garbled props, a tab the layout doesn't place, a placed surface
        // with no tab.
        let ghost = "\(ManagerFixture.host):ghost"
        try rewrite(rig, from: original) { entry in
            entry["panelTabs"] = [
                ["id": opened.id.description, "panel": "prs", "props": 7], ["id": opened.id.description, "panel": "other"],
                ["id": "\(ManagerFixture.host):nopanel"], ["id": "\(ManagerFixture.host):stray", "panel": "s"],
            ]
            if var layout = entry["layout"] as? [String: Any], var main = layout["main"] as? [Any] {
                main.append(["kind": "panel", "id": ghost])
                layout["main"] = main
                entry["layout"] = layout
            }
        }
        let hostile = StateStore(paths: rig.f.paths, hub: EventHub())
        _ = try await hostile.load()
        let survived = try #require(await hostile.session(rig.session.id))
        #expect(survived.panelTabs == [opened])
        let surfaces = LayoutRegion.allCases.flatMap { survived.effectiveLayout.surfaces(in: $0) }
        #expect(surfaces.filter { if case .panel = $0 { true } else { false } } == [.panel(opened.id)])
    }

    private func rewrite(_ rig: Rig, from original: String, _ edit: (inout [String: Any]) -> Void) throws {
        var entry = try #require(try JSONSerialization.jsonObject(with: Data(original.utf8)) as? [String: Any])
        edit(&entry)
        let json = try #require(String(data: try JSONSerialization.data(withJSONObject: entry), encoding: .utf8))
        try StateRows.seedRaw(
            rig.f.paths, session: (id: rig.session.id.description, projectID: rig.session.projectID.description, json: json)
        )
    }
}
