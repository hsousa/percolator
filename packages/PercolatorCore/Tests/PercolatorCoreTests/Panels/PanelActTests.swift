import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// A person's clicks in a panel (#1424, ADR 0050) through `RequestHandler`: only what the tab's last good tree carries
/// runs; a callback runs the program with the click and its tree redraws; a callback's `then` runs under the same click;
/// callbacks run one at a time and other runs wait for them; every client sees each click's progress in `acts`.
@Suite(.timeLimit(.minutes(1))) struct PanelActTests {
    typealias Rig = PanelServiceTests.Rig

    static func verb(_ name: String, _ fields: [String: JSONValue] = [:]) -> PanelVerb {
        PanelVerb(verb: name, arguments: fields)
    }

    static let close = verb("callback", ["id": .string("close"), "n": .number(1)])
    static let tick = verb("callback", ["id": .string("tick")])
    static let send = verb("callback", ["id": .string("send")])

    /// A list whose row `r1` carries one action per verb, a check and a reply form; `r2` has a lazy detail.
    static let tree = #"""
    {"panelAPI":1,
     "toolbar":[{"kind":"button","id":"new","title":"New","action":{"verb":"callback","id":"new"}}],
     "body":{"kind":"list","sections":[{"id":"s","rows":[
       {"id":"r1","title":"One","actions":[
         {"title":"Close","action":{"verb":"callback","id":"close","n":1}},
         {"title":"Copy","action":{"verb":"copy","text":"one"}},
         {"title":"Web","action":{"verb":"open.url","url":"https://example.com/1"}},
         {"title":"File","action":{"verb":"open.file","path":"README.md","line":1,"column":2}},
         {"title":"Other","action":{"verb":"panel.open","panel":"prs","props":{"n":2}}},
         {"title":"Again","action":{"verb":"refresh"}},
         {"title":"Start","action":{"verb":"session.create","branch":"feature-x"}},
         {"title":"Fork","action":{"verb":"session.create","remote":"https://example.com/a/repo.git"}},
         {"title":"Here","action":{"verb":"session.create","remote":"https://example.com/a/repo.git","worktree":false}},
         {"title":"Open","action":{"verb":"session.open","branch":"feature-x"}},
         {"title":"Lonely","action":{"verb":"session.open","branch":"lonely"}},
         {"title":"Nope","disabled":true,"action":{"verb":"callback","id":"disabled"}},
         {"title":"Beam","action":{"verb":"teleport","to":"mars"}}],
        "check":{"value":false,"action":{"verb":"callback","id":"tick"}},
        "detail":{"kind":"form","id":"reply","fields":[{"kind":"text","id":"t","label":"T"}],
                  "submit":{"title":"Send","action":{"verb":"callback","id":"send"}}}},
       {"id":"r2","title":"Two","lazyDetail":true}]}]}}
    """#

    static let board = #"""
    {"panelAPI":1,"body":{"kind":"board","move":"mv","columns":[
      {"id":"todo","title":"To do","cards":[{"id":"c1","title":"Card"}]},
      {"id":"done","title":"Done","droppable":false,"cards":[]},
      {"id":"doing","title":"Doing","cards":[]}]}}
    """#

    /// A host panel `prs` showing `tree`, run once.
    static func opened(_ tree: String = tree) async throws -> (Rig, PanelTab) {
        let rig = try await Rig.make()
        try PanelFake.install(at: rig.hostFolder)
        try rig.write(tree, "out.json")
        let tab = try await rig.open()
        _ = try await rig.view(tab) { $0.tree != nil && !$0.running }
        return (rig, tab)
    }

    private func act(_ rig: Rig, _ tab: PanelTab, _ input: PanelUserInput, key: String? = "k") async -> Response {
        await rig.handler.handle(.panelAct(PanelActParams(sessionID: rig.session.id, tabID: tab.id, input: input, key: key)))
    }

    private func click(_ rig: Rig, _ tab: PanelTab, _ verb: PanelVerb, rows: [String]? = nil) async -> Response {
        await act(rig, tab, .action(verb, rows: rows))
    }

    private func code(_ response: Response) -> ProtocolError.Code? {
        guard case .failure(let error) = response else { return nil }
        return error.code
    }

    private func effect(_ response: Response) throws -> PanelClientEffect? {
        guard case .panelActed(let acted) = response else { throw PanelServiceTests.Unexpected(response: response) }
        return acted.effect
    }

    // MARK: - What a click may run

    @Test func aNestedRowsActionCheckAndLazyDetailAreCarried() async throws {
        let (rig, tab) = try await Self.opened(#"""
        {"panelAPI":1,"body":{"kind":"list","sections":[{"id":"s","rows":[{"id":"run","title":"Run","collapsed":true,"children":[
          {"id":"job","title":"Job","lazyDetail":true,"check":{"value":false,"action":{"verb":"callback","id":"tick"}},
           "actions":[{"title":"Copy","action":{"verb":"copy","text":"job"}}]}]}]}]}}
        """#)
        defer { rig.f.temp.remove() }
        #expect(try effect(await click(rig, tab, Self.verb("copy", ["text": .string("job")]))) == .copy("job"))
        #expect(code(await act(rig, tab, .check(row: "job", value: true, action: Self.tick))) == nil)
        #expect(code(await act(rig, tab, .detail(row: "job"))) == nil)
        #expect(code(await act(rig, tab, .detail(row: "run"))) == .panelActionGone)
    }

    @Test func aVerbTheTreeDoesntCarryOrADisabledOneIsRefusedAndRunsNothing() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        let runs = PanelFake.runs(in: rig.data)
        #expect(code(await click(rig, tab, Self.verb("callback", ["id": .string("forged")]))) == .panelActionGone)
        #expect(code(await click(rig, tab, Self.verb("callback", ["id": .string("disabled")]))) == .panelActionGone)
        #expect(code(await click(rig, tab, Self.verb("copy", ["text": .string("other")]))) == .panelActionGone)
        #expect(code(await act(rig, tab, .check(row: "r2", value: true, action: Self.tick))) == .panelActionGone)
        #expect(code(await act(rig, tab, .submit(form: "elsewhere", action: Self.send, values: [:]))) == .panelActionGone)
        #expect(code(await act(rig, tab, .detail(row: "r1"))) == .panelActionGone)
        #expect(code(await act(rig, tab, .pick(token: "t", project: ProjectID(host: ManagerFixture.host, local: "p")))) == .panelActionGone)
        #expect(PanelFake.runs(in: rig.data) == runs)
        let view = try await rig.view(tab)
        guard case .failed(let message)? = view.acts?["k"] else { Issue.record("no failed act: \(String(describing: view.acts))"); return }
        #expect(message.contains("isn't there anymore") || message.contains("no longer open"))
    }

    @Test func aVerbThisDaemonDoesntRunIsInvalid() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        let refused = await click(rig, tab, Self.verb("teleport", ["to": .string("mars")]))
        #expect(code(refused) == .invalidRequest)
    }

    @Test func aTabWithoutATreeYetOrAnotherSessionsTabRefusesClicks() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder)
        try rig.write("1", "status")
        let tab = try await rig.open()
        _ = try await rig.view(tab) { $0.error != nil }
        #expect(code(await click(rig, tab, Self.close)) == .panelActionGone)
        let elsewhere = PanelTabID(host: ManagerFixture.host, local: "nope")
        let response = await rig.handler.handle(.panelAct(PanelActParams(sessionID: rig.session.id, tabID: elsewhere, input: .detail(row: "r"))))
        #expect(code(response) == .notFound)
    }

    // MARK: - Callbacks

    @Test func aCallbackRunsWithTheClickAndItsTreeRedraws() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        try rig.write(PanelFake.tree("Closed"), "callback.json")
        #expect(try effect(await click(rig, tab, Self.close, rows: ["r1"])) == nil)
        let view = try await rig.view(tab)
        #expect(PanelFake.title(view.tree) == "Closed" && view.acts == nil && !view.running)
        #expect(PanelFake.events(in: rig.data).last == .object([
            "kind": .string("callback"), "id": .string("close"), "args": .object(["n": .number(1)]), "rows": .array([.string("r1")]),
        ]))
    }

    @Test func aSubmitACheckADetailAndACardMoveCarryTheirFields() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        #expect(try effect(await act(rig, tab, .submit(form: "reply", action: Self.send, values: ["t": .string("hi")]))) == nil)
        #expect(try effect(await act(rig, tab, .check(row: "r1", value: true, action: Self.tick))) == nil)
        #expect(try effect(await act(rig, tab, .detail(row: "r2"))) == nil)
        #expect(Array(PanelFake.events(in: rig.data).suffix(3)) == [
            .object(["kind": .string("callback"), "id": .string("send"), "form": .string("reply"), "values": .object(["t": .string("hi")])]),
            .object(["kind": .string("callback"), "id": .string("tick"), "row": .string("r1"), "value": .bool(true)]),
            .object(["kind": .string("detail"), "row": .string("r2")]),
        ])

        try rig.write(Self.board, "out.json")
        await rig.panels.rerun(PanelTabTarget(sessionID: rig.session.id, tabID: tab.id), trigger: .reload)
        _ = try await rig.view(tab) { if case .board? = $0.tree?.body { true } else { false } }
        let move = PanelMove(callback: "mv", card: "c1", from: "todo", to: "doing", index: 0)
        #expect(try effect(await act(rig, tab, .move(move))) == nil)
        #expect(PanelFake.events(in: rig.data).last == .object([
            "kind": .string("callback"), "id": .string("mv"),
            "move": .object(["card": .string("c1"), "from": .string("todo"), "to": .string("doing"), "index": .number(0)]),
        ]))
        var locked = move
        locked.to = "done"
        #expect(code(await act(rig, tab, .move(locked))) == .panelActionGone)
        var stranger = move
        stranger.card = "c9"
        #expect(code(await act(rig, tab, .move(stranger))) == .panelActionGone)
        var other = move
        other.callback = "other"
        #expect(code(await act(rig, tab, .move(other))) == .panelActionGone)
    }

    /// `tree` with `then` added: the redraw keeps every action.
    static func tree(then: String) -> String {
        tree.replacingOccurrences(of: #"{"panelAPI":1,"#, with: #"{"panelAPI":1,"then":\#(then),"#)
    }

    @Test func aCallbacksThenRunsUnderTheSameClickAndIsNeverShown() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        try rig.write(Self.tree(then: #"{"verb":"copy","text":"abc"}"#), "callback.json")
        #expect(try effect(await click(rig, tab, Self.close)) == .copy("abc"))
        let view = try await rig.view(tab)
        #expect(view.tree != nil && view.tree?.then == nil)

        for chained in [#"{"verb":"callback","id":"again"}"#, #"{"verb":"refresh"}"#, #"{"verb":"open.url","url":"ftp://x"}"#] {
            try rig.write(Self.tree(then: chained), "callback.json")
            let refused = await click(rig, tab, Self.verb("callback", ["id": .string("new")]))
            #expect(code(refused) == .invalidRequest, "\(chained)")
            guard case .failed(let message)? = try await rig.view(tab).acts?["k"] else { Issue.record("no failed act"); return }
            #expect(message.hasPrefix("The panel's then"), "\(message)")
        }
        #expect(PanelFake.callbacks(in: rig.data) == 4)
    }

    @Test func aFailedCallbackFailsTheClickKeepsTheTreeAndANewerTreeSettlesIt() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        try rig.write("3", "callback-status")
        #expect(code(await click(rig, tab, Self.close)) == .launchFailed)
        let failed = try await rig.view(tab)
        #expect(failed.error?.exitCode == 3 && failed.tree != nil)
        guard case .failed? = failed.acts?["k"] else { Issue.record("no failed act"); return }
        await rig.panels.rerun(PanelTabTarget(sessionID: rig.session.id, tabID: tab.id), trigger: .reload)
        let settled = try await rig.view(tab) { $0.error == nil && !$0.running }
        #expect(settled.acts == nil)
    }

    @Test func callbacksRunOneAtATimeAndOtherRunsWaitForThem() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        try rig.write("", "gate")
        let first = Task { await act(rig, tab, .action(Self.close, rows: nil), key: "a") }
        _ = await waitFor { PanelFake.callbacks(in: rig.data) == 1 }
        #expect(try await rig.view(tab).acts == ["a": .running])
        let second = Task { await act(rig, tab, .check(row: "r1", value: true, action: Self.tick), key: "b") }
        _ = try await rig.view(tab) { $0.acts?["b"] == .running }
        let state = PanelSetStateParams(sessionID: rig.session.id, tabID: tab.id, state: ["q": .string("x")])
        #expect(await rig.handler.handle(.panelSetState(state)) == .accepted)
        #expect(await staysFalse(for: .milliseconds(300)) { PanelFake.events(in: rig.data).count > 2 })

        try FileManager.default.removeItem(at: rig.data.appending(path: "gate"))
        #expect(try effect(await first.value) == nil)
        #expect(try effect(await second.value) == nil)
        _ = await waitFor { PanelFake.events(in: rig.data).count == 4 }
        let kinds = PanelFake.events(in: rig.data).map { $0["kind"] }
        #expect(kinds == [.string("open"), .string("callback"), .string("callback"), .string("state")])
        #expect(await staysFalse(for: .milliseconds(300)) { PanelFake.events(in: rig.data).count > 4 })
        #expect(try await rig.view(tab).acts == nil)
    }

    @Test func closingTheTabStopsItsCallback() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        try rig.write("", "gate")
        let clicked = Task { await click(rig, tab, Self.close) }
        _ = await waitFor { PanelFake.callbacks(in: rig.data) == 1 }
        let close = LayoutApplyParams(sessionID: rig.session.id, ops: [.closeTab(.panel(tab.id))])
        guard case .session = await rig.handler.handle(.layoutApply(close)) else { Issue.record("close failed"); return }
        #expect(code(await clicked.value) == .notFound)
        try FileManager.default.removeItem(at: rig.data.appending(path: "gate"))
    }

    // MARK: - Daemon verbs

    @Test func copyAnswersTheTextAndTheDaemonOpensUrlsFilesAndPanels() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        #expect(try effect(await click(rig, tab, Self.verb("copy", ["text": .string("one")]))) == .copy("one"))

        #expect(try effect(await click(rig, tab, Self.verb("open.url", ["url": .string("https://example.com/1")]))) == nil)
        let file = Self.verb("open.file", ["path": .string("README.md"), "line": .number(1), "column": .number(2)])
        #expect(try effect(await click(rig, tab, file)) == nil)
        #expect(try effect(await click(rig, tab, Self.verb("panel.open", ["panel": .string("prs"), "props": .object(["n": .number(2)])]))) == nil)
        let session = try #require(await rig.f.store.session(rig.session.id))
        #expect(session.browserTabs?.map(\.url) == ["https://example.com/1"])
        #expect(session.previewTabs?.count == 1)
        #expect(session.panelTabs?.map(\.props) == [nil, ["n": .number(2)]])

        let runs = PanelFake.runs(in: rig.data)
        #expect(try effect(await click(rig, tab, Self.verb("refresh"))) == nil)
        _ = await waitFor { PanelFake.runs(in: rig.data) > runs }
        #expect(try await rig.view(tab).acts == nil)
    }

    private func opened(_ response: Response) throws -> Surface? {
        guard case .panelActed(let acted) = response else { throw PanelServiceTests.Unexpected(response: response) }
        return acted.openedTab
    }

    /// #1695: the answer names the tab, whether the click's own verb, a callback's `then` (a button's, a submit's) or a link
    /// opened it; anything else names none.
    @Test func theAnswerNamesTheTabTheClickOpened() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        func session() async throws -> Session { try #require(await rig.f.store.session(rig.session.id)) }
        let web = try opened(await click(rig, tab, Self.verb("open.url", ["url": .string("https://example.com/1")])))
        #expect(try await web == session().browserTabs?.first.map { .browser($0.id) } && web != nil)
        let file = Self.verb("open.file", ["path": .string("README.md"), "line": .number(1), "column": .number(2)])
        let preview = try opened(await click(rig, tab, file))
        #expect(try await preview == session().previewTabs?.first.map { .preview($0.id) } && preview != nil)
        #expect(try opened(await click(rig, tab, file)) == preview, "shown again")
        let panel = try opened(await click(rig, tab, Self.verb("panel.open", ["panel": .string("prs"), "props": .object(["n": .number(2)])])))
        #expect(try await panel == session().panelTabs?.last.map { .panel($0.id) } && panel != .panel(tab.id))

        #expect(try opened(await click(rig, tab, Self.verb("copy", ["text": .string("one")]))) == nil)
        #expect(try opened(await click(rig, tab, Self.close)) == nil, "a callback without a then")
        try rig.write(Self.tree(then: #"{"verb":"copy","text":"abc"}"#), "callback.json")
        #expect(try opened(await click(rig, tab, Self.close)) == nil)
        try rig.write(Self.tree(then: #"{"verb":"open.url","url":"https://example.com/2"}"#), "callback.json")
        let then = try opened(await click(rig, tab, Self.close))
        #expect(try await then == session().browserTabs?.first { $0.url.hasSuffix("/2") }.map { .browser($0.id) } && then != nil)
        let submitted = try opened(await act(rig, tab, .submit(form: "reply", action: Self.send, values: ["t": .string("x")])))
        guard case .browser? = submitted else { Issue.record("a submit's then: \(String(describing: submitted))"); return }
    }

    @Test func sessionCreateMakesAWorktreeSessionAndSessionOpenFindsOrMakesOne() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        guard case .show(let created)? = try effect(await click(rig, tab, Self.verb("session.create", ["branch": .string("feature-x")]))) else {
            Issue.record("no session shown"); return
        }
        let made = try #require(await rig.f.store.session(created))
        #expect(made.projectID == rig.session.projectID && PanelService.branch(of: made) == "feature-x" && made.name == "feature-x")

        let open = Self.verb("session.open", ["branch": .string("feature-x")])
        #expect(try effect(await click(rig, tab, open)) == .show(created))

        _ = try await GitFixture.git(["branch", "lonely"], in: rig.f.repo)
        guard case .show(let lonely)? = try effect(await click(rig, tab, Self.verb("session.open", ["branch": .string("lonely")]))) else {
            Issue.record("no session shown"); return
        }
        #expect(lonely != created)
        #expect(try PanelService.branch(of: #require(await rig.f.store.session(lonely))) == "lonely")
    }

    @Test func sessionCreateWithARemoteMatchingSeveralProjectsAsksThePersonToPick() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        let remote = GitRemote(name: "origin", url: "https://example.com/a/repo.git")
        _ = await rig.f.store.setRemotes(rig.session.projectID, [remote])
        let otherRepo = try await GitFixture.makeRepository(in: rig.f.temp.url, name: "other")
        let other = try await rig.f.manager.addProject(path: otherRepo.path)
        _ = await rig.f.store.setRemotes(other.id, [remote])
        let fork = Self.verb("session.create", ["remote": .string(remote.url)])

        guard case .pickProject(let token, let asked, let projects)? = try effect(await click(rig, tab, fork)) else {
            Issue.record("no pick"); return
        }
        #expect(asked == remote.url && Set(projects) == [rig.session.projectID, other.id])
        let stranger = ProjectID(host: ManagerFixture.host, local: "nope")
        #expect(code(await act(rig, tab, .pick(token: "wrong", project: other.id))) == .panelActionGone)
        #expect(code(await act(rig, tab, .pick(token: token, project: stranger))) == .invalidRequest)
        let before = await rig.f.allSessions().count
        guard case .show(let made)? = try effect(await act(rig, tab, .pick(token: token, project: other.id))) else {
            Issue.record("no session shown"); return
        }
        #expect(await rig.f.store.session(made)?.projectID == other.id)
        #expect(await rig.f.allSessions().count == before + 1)
        // A pick is answered once.
        #expect(code(await act(rig, tab, .pick(token: token, project: other.id))) == .panelActionGone)
    }

    @Test func aRemoteMatchingNoProjectAcceptsAnyProjectOfTheHostPicked() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        let fork = Self.verb("session.create", ["remote": .string("https://example.com/a/repo.git")])
        guard case .pickProject(let token, _, let projects)? = try effect(await click(rig, tab, fork)) else { Issue.record("no pick"); return }
        #expect(projects.isEmpty)
        let stranger = ProjectID(host: ManagerFixture.host, local: "nope")
        #expect(code(await act(rig, tab, .pick(token: token, project: stranger))) == .notFound)
        // The person added the project meanwhile (#1411's flow): it is picked.
        let added = try await rig.f.manager.addProject(path: GitFixture.makeRepository(in: rig.f.temp.url, name: "added").path)
        guard case .show(let made)? = try effect(await act(rig, tab, .pick(token: token, project: added.id))) else {
            Issue.record("no session shown"); return
        }
        #expect(await rig.f.store.session(made)?.projectID == added.id)
    }

    @Test func sessionCreateWithARemoteMatchingOneProjectCreatesThere() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        _ = await rig.f.store.setRemotes(rig.session.projectID, [GitRemote(name: "origin", url: "git@example.com:a/repo.git")])
        let fork = Self.verb("session.create", ["remote": .string("https://example.com/a/repo.git"), "worktree": .bool(false)])
        guard case .show(let made)? = try effect(await click(rig, tab, fork)) else { Issue.record("no session shown"); return }
        #expect(await rig.f.store.session(made)?.projectID == rig.session.projectID)
    }

    /// #1649: the item comes from `issue`, whatever the prompt says, and through a pick too.
    @Test func sessionCreatesIssueIsTheSessionsWorkItem() async throws {
        let remote = "https://example.com/a/repo.git"
        let (rig, tab) = try await opened { _ in
            #"""
            {"panelAPI":1,"body":{"kind":"detail","fields":[],"actions":[
              {"title":"Here","action":{"verb":"session.create","worktree":false,"prompt":"See https://github.com/me/app/issues/7",
                "issue":"https://github.com/me/app/issues/42#top"}},
              {"title":"Pick","action":{"verb":"session.create","worktree":false,"name":"P","remote":"\#(remote)","issue":"https://github.com/me/app/issues/9"}},
              {"title":"Page","action":{"verb":"session.create","worktree":false,"remote":"\#(remote)","issue":"https://github.com/me/app/pull/42"}}]}}
            """#
        }
        defer { rig.f.temp.remove() }
        let here = Self.verb("session.create", [
            "worktree": .bool(false), "prompt": .string("See https://github.com/me/app/issues/7"),
            "issue": .string("https://github.com/me/app/issues/42#top"),
        ])
        guard case .show(let made)? = try effect(await click(rig, tab, here)) else { Issue.record("no session shown"); return }
        #expect(await rig.f.store.session(made)?.workItem?.url == "https://github.com/me/app/issues/42")

        let pick = Self.verb("session.create", [
            "worktree": .bool(false), "name": .string("P"), "remote": .string(remote), "issue": .string("https://github.com/me/app/issues/9"),
        ])
        guard case .pickProject(let token, _, _)? = try effect(await click(rig, tab, pick)) else { Issue.record("no pick"); return }
        guard case .show(let picked)? = try effect(await act(rig, tab, .pick(token: token, project: rig.session.projectID))) else {
            Issue.record("no session shown"); return
        }
        #expect(await rig.f.store.session(picked)?.workItem?.reference == "#9")

        // Refused before the person is asked to pick a project.
        let page = Self.verb("session.create", [
            "worktree": .bool(false), "remote": .string(remote), "issue": .string("https://github.com/me/app/pull/42"),
        ])
        let before = await rig.f.allSessions().count
        #expect(code(await click(rig, tab, page)) == .invalidRequest)
        #expect(await rig.f.allSessions().count == before)
    }

    /// A prompt without a name goes to the namer, with the issue's reference: a name sent along would turn naming off.
    @Test func sessionCreateWithAPromptAloneIsAutoNamed() async throws {
        let prompt = "Work on #42: Login fails\nhttps://github.com/me/app/issues/42"
        let (rig, tab) = try await opened { _ in
            #"""
            {"panelAPI":1,"body":{"kind":"detail","fields":[],"actions":[
              {"title":"Start","action":{"verb":"session.create","worktree":false,"prompt":"Work on #42: Login fails\nhttps://github.com/me/app/issues/42"}}]}}
            """#
        }
        defer { rig.f.temp.remove() }
        let namer = RecordingNamer()
        await rig.f.manager.setNamer(namer)
        guard case .show(let made)? = try effect(await click(rig, tab, Self.verb("session.create", ["worktree": .bool(false), "prompt": .string(prompt)]))) else {
            Issue.record("no session shown"); return
        }
        let start = try #require(await namer.starts.first)
        #expect(start.session == made && start.prompt == prompt && start.label == "#42")
        #expect(await rig.f.store.session(made)?.namePending == true)
    }

    private actor RecordingNamer: SessionNaming {
        private(set) var starts: [(session: SessionID, prompt: String, label: String?)] = []
        func start(session: SessionID, prompt: String, match: ReferenceMatch?, renameBranch: Bool) {
            starts.append((session, prompt, match?.label))
        }
        func start(agent: AgentID, prompt: String) {}
    }

    /// A host panel showing `tree(rig)`: for trees naming the rig's own ids.
    private func opened(_ tree: (Rig) -> String) async throws -> (Rig, PanelTab) {
        let rig = try await Rig.make()
        try PanelFake.install(at: rig.hostFolder)
        try rig.write(tree(rig), "out.json")
        let tab = try await rig.open()
        _ = try await rig.view(tab) { $0.tree != nil && !$0.running }
        return (rig, tab)
    }

    @Test func tileDetailAndEmptyStateActionsAreClickable() async throws {
        let copy = #"{"title":"Copy","action":{"verb":"copy","text":"x"}}"#
        let bodies = [
            #"{"kind":"grid","tiles":[{"id":"t","title":"T","actions":[\#(copy)]}]}"#,
            #"{"kind":"detail","fields":[],"actions":[\#(copy)]}"#,
            #"{"kind":"empty","title":"None","action":\#(copy)}"#,
        ]
        // A loading body carries nothing; its toolbar still does.
        let toolbar = #"[{"kind":"button","id":"b","title":"Copy","action":{"verb":"copy","text":"x"}}]"#
        let menu = #"[{"kind":"menu","id":"m","title":"M","items":\#(toolbar)}]"#
        for (body, bar) in bodies.map({ ($0, "[]") }) + [(#"{"kind":"loading"}"#, toolbar), (#"{"kind":"loading"}"#, menu)] {
            let (rig, tab) = try await opened { _ in #"{"panelAPI":1,"toolbar":\#(bar),"body":\#(body)}"# }
            defer { rig.f.temp.remove() }
            #expect(try effect(await click(rig, tab, Self.verb("copy", ["text": .string("x")]))) == .copy("x"), "\(body)")
        }
        // A disabled tile's actions aren't.
        let (rig, tab) = try await opened { _ in
            #"{"panelAPI":1,"body":{"kind":"grid","tiles":[{"id":"t","title":"T","disabled":true,"actions":[\#(copy)]}]}}"#
        }
        defer { rig.f.temp.remove() }
        #expect(code(await click(rig, tab, Self.verb("copy", ["text": .string("x")]))) == .panelActionGone)
    }

    @Test func sessionOpenByIdShowsALiveSessionAndRefusesAnUnknownOne() async throws {
        let (rig, tab) = try await opened { rig in
            #"""
            {"panelAPI":1,"body":{"kind":"detail","fields":[],"actions":[
              {"title":"Mine","action":{"verb":"session.open","session":"\#(rig.session.id)"}},
              {"title":"Gone","action":{"verb":"session.open","session":"\#(rig.session.id.host.rawValue):nope"}}]}}
            """#
        }
        defer { rig.f.temp.remove() }
        #expect(try effect(await click(rig, tab, Self.verb("session.open", ["session": .string(rig.session.id.description)]))) == .show(rig.session.id))
        let gone = Self.verb("session.open", ["session": .string("\(rig.session.id.host.rawValue):nope")])
        #expect(code(await click(rig, tab, gone)) == .notFound)
    }

    @Test func sessionCreateOnABranchThatExistsChecksItOutAndABadRemoteIsInvalid() async throws {
        let (rig, tab) = try await opened { _ in
            #"""
            {"panelAPI":1,"body":{"kind":"detail","fields":[],"actions":[
              {"title":"Old","action":{"verb":"session.create","branch":"made-before"}},
              {"title":"Bad","action":{"verb":"session.create","remote":"nope"}}]}}
            """#
        }
        defer { rig.f.temp.remove() }
        _ = try await GitFixture.git(["branch", "made-before"], in: rig.f.repo)
        guard case .show(let made)? = try effect(await click(rig, tab, Self.verb("session.create", ["branch": .string("made-before")]))) else {
            Issue.record("no session shown"); return
        }
        let madeBefore = try #require(await rig.f.store.session(made))
        #expect(PanelService.branch(of: madeBefore) == "made-before")
        #expect(code(await click(rig, tab, Self.verb("session.create", ["remote": .string("nope")]))) == .invalidRequest)
    }

    @Test func aMoveAndALazyDetailRunTheirThenToo() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        try rig.write(Self.tree(then: #"{"verb":"copy","text":"detail"}"#), "callback.json")
        #expect(try effect(await act(rig, tab, .detail(row: "r2"))) == .copy("detail"))

        try rig.write(Self.board, "out.json")
        await rig.panels.rerun(PanelTabTarget(sessionID: rig.session.id, tabID: tab.id), trigger: .reload)
        _ = try await rig.view(tab) { if case .board? = $0.tree?.body { true } else { false } }
        let moved = Self.board.replacingOccurrences(of: #"{"panelAPI":1,"#, with: #"{"panelAPI":1,"then":{"verb":"copy","text":"moved"},"#)
        try rig.write(moved, "callback.json")
        let move = PanelMove(callback: "mv", card: "c1", from: "todo", to: "doing", index: 0)
        #expect(try effect(await act(rig, tab, .move(move))) == .copy("moved"))
    }

    /// #1566: a client reloading a detail by itself is no click: the program draws it, its `then` never runs (ADR 0050).
    @Test func aReloadedDetailIsDrawnButRunsNoThen() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        try rig.write(Self.tree(then: #"{"verb":"copy","text":"detail"}"#), "callback.json")
        #expect(try effect(await act(rig, tab, .reloadDetail(row: "r2"), key: nil)) == nil)
        #expect(PanelFake.events(in: rig.data).last == .object(["kind": .string("detail"), "row": .string("r2")]))
        #expect(code(await act(rig, tab, .reloadDetail(row: "r1"), key: nil)) == .panelActionGone, "r1's detail is here already")
    }

    /// `row`'s detail with `fields` added, in a list.
    private static func detailTree(_ fields: String) -> String {
        #"{"panelAPI":1,"body":{"kind":"list","sections":[{"id":"s","rows":[{"id":"r","title":"R","detail":{"kind":"detail"\#(fields)}}]}]}}"#
    }

    /// #1659: a link in a detail's Markdown opens as `open.url`: a browser tab of the session, web addresses only.
    @Test func aMarkdownLinkOpensABrowserTabAndOnlyForAWebAddress() async throws {
        let (rig, tab) = try await Self.opened(Self.detailTree(#","text":"[docs](https://example.com/docs)","markdown":true"#))
        defer { rig.f.temp.remove() }
        for bad in ["file:///etc/passwd", "javascript:alert(1)", "mailto:a@b.c", "docs/x.md", "#top", ""] {
            #expect(code(await act(rig, tab, .link(url: bad))) == .invalidRequest, "\(bad)")
        }
        #expect(await rig.f.store.session(rig.session.id)?.browserTabs?.isEmpty != false)
        let page = try opened(await act(rig, tab, .link(url: "https://example.com/docs")))
        let tabs = await rig.f.store.session(rig.session.id)?.browserTabs
        #expect(tabs?.map(\.url) == ["https://example.com/docs"] && page == tabs?.first.map { .browser($0.id) })
    }

    /// #1661: an entry's Markdown has links too, whatever the detail's own text is.
    @Test func aLinkInASectionsEntryOpensABrowserTab() async throws {
        let entry = #"{"id":"e","title":"kim","text":"[docs](https://example.com/docs)","markdown":true}"#
        let (rig, tab) = try await Self.opened(Self.detailTree(#","text":"plain","sections":[{"id":"s","entries":[\#(entry)]}]"#))
        defer { rig.f.temp.remove() }
        #expect(try effect(await act(rig, tab, .link(url: "https://example.com/docs"))) == nil)
        #expect(await rig.f.store.session(rig.session.id)?.browserTabs?.map(\.url) == ["https://example.com/docs"])
    }

    @Test(arguments: [
        #","text":"[docs](https://example.com/docs)""#, #","markdown":true"#, #","text":"","markdown":true"#,
        #","sections":[{"id":"s","entries":[{"id":"e","title":"E","text":"[docs](https://example.com/docs)"},{"id":"f","title":"F","markdown":true}]}]"#,
    ])
    func aLinkWithoutMarkdownTextInTheTreeIsRefused(fields: String) async throws {
        let (rig, tab) = try await Self.opened(Self.detailTree(fields))
        defer { rig.f.temp.remove() }
        #expect(code(await act(rig, tab, .link(url: "https://example.com/docs"))) == .panelActionGone)
        #expect(await rig.f.store.session(rig.session.id)?.browserTabs?.isEmpty != false)
    }

    @Test func aDisabledRowsLazyDetailStillLoads() async throws {
        let (rig, tab) = try await opened { _ in
            #"{"panelAPI":1,"body":{"kind":"list","sections":[{"id":"s","rows":[{"id":"r","title":"R","disabled":true,"lazyDetail":true}]}]}}"#
        }
        defer { rig.f.temp.remove() }
        #expect(try effect(await act(rig, tab, .detail(row: "r"))) == nil)
        #expect(PanelFake.events(in: rig.data).last == .object(["kind": .string("detail"), "row": .string("r")]))
    }

    /// #1566: a card's lazy detail loads by its id (a disabled card's too), and what its own detail offers can be clicked.
    @Test func aCardsLazyDetailAndItsDetailsActionsAreCarried() async throws {
        let (rig, tab) = try await Self.opened(#"""
        {"panelAPI":1,"body":{"kind":"board","columns":[{"id":"todo","title":"To do","cards":[
          {"id":"lazy","title":"Lazy","lazyDetail":true},{"id":"off","title":"Off","disabled":true,"lazyDetail":true},
          {"id":"open","title":"Open","detail":{"kind":"detail","actions":[{"title":"Copy","action":{"verb":"copy","text":"card"}}]}},
          {"id":"reply","title":"Reply","detail":{"kind":"form","id":"f","fields":[],
            "submit":{"title":"Send","action":{"verb":"callback","id":"send"}}}}]}]}}
        """#)
        defer { rig.f.temp.remove() }
        #expect(code(await act(rig, tab, .detail(row: "open"))) == .panelActionGone, "its detail is here already")
        #expect(code(await act(rig, tab, .detail(row: "gone"))) == .panelActionGone)
        #expect(try effect(await click(rig, tab, Self.verb("copy", ["text": .string("card")]), rows: ["open"])) == .copy("card"))
        #expect(code(await act(rig, tab, .submit(form: "f", action: Self.send, values: [:]))) == nil)
        #expect(code(await act(rig, tab, .detail(row: "off"))) == nil)
        #expect(code(await act(rig, tab, .detail(row: "lazy"))) == nil)
        #expect(PanelFake.events(in: rig.data).last == .object(["kind": .string("detail"), "row": .string("lazy")]))
    }

    /// #1566: only cards have details: a grid tile's is never asked for.
    @Test func aGridTilesLazyDetailIsRefused() async throws {
        let (rig, tab) = try await Self.opened(#"{"panelAPI":1,"body":{"kind":"grid","tiles":[{"id":"t","title":"T","lazyDetail":true}]}}"#)
        defer { rig.f.temp.remove() }
        #expect(code(await act(rig, tab, .detail(row: "t"))) == .panelActionGone)
    }

    @Test func aBranchsLiveSessionIsReusedAndSessionOpenMakesAMissingBranch() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        let create = Self.verb("session.create", ["branch": .string("feature-x")])
        guard case .show(let first)? = try effect(await click(rig, tab, create)) else { Issue.record("no session shown"); return }
        let before = await rig.f.allSessions().count
        #expect(try effect(await click(rig, tab, create)) == .show(first))
        #expect(await rig.f.allSessions().count == before)

        let (fresh, freshTab) = try await opened { _ in
            #"{"panelAPI":1,"body":{"kind":"detail","fields":[],"actions":[{"title":"Go","action":{"verb":"session.open","branch":"brand-new"}}]}}"#
        }
        defer { fresh.f.temp.remove() }
        guard case .show(let made)? = try effect(await click(fresh, freshTab, Self.verb("session.open", ["branch": .string("brand-new")]))) else {
            Issue.record("no session shown"); return
        }
        let brandNew = try #require(await fresh.f.store.session(made))
        #expect(PanelService.branch(of: brandNew) == "brand-new")
    }
}

