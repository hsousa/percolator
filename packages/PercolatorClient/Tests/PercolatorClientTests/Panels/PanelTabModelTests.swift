import Foundation
import Observation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `PanelTabModel` (#1419, ADR 0050): one panel tab as a client shows it: its view (first answer, then events), and what
/// only this client keeps (selection, collapsed sections, busy actions, flipped checks, lazy details, toolbar edits).
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelTabModelTests {
    static let session = SessionID(host: Fixtures.host, local: "s")
    static let tabID = PanelTabID(host: Fixtures.host, local: "pn")
    static let key = PanelTabKey(session: session, tab: tabID)

    @MainActor @Observable final class FakeSource: PanelTabSource {
        var sessions: [SessionID: Session] = [:]
        var projects: [Project] = []
        var answer: Result<PanelView, ProtocolError> = .success(PanelView(sessionID: PanelTabModelTests.session, tabID: PanelTabModelTests.tabID))
        var actResult: Result<PanelActed, ProtocolError> = .success(PanelActed())
        /// Held acts: each waits until the test resumes it.
        var holdsActs = false
        var heldActs: [CheckedContinuation<Void, Never>] = []
        var acts: [PanelUserInput] = []
        var actKeys: [String?] = []
        var states: [[String: JSONValue]] = []
        var stateResult: Result<Void, ProtocolError> = .success(())
        var trusts: [(String, String)] = []
        var refreshes = 0
        var viewRequests = 0
        var linkGeneration = 0
        var refusedMethods: Set<String> = []
        @ObservationIgnored private var continuations: [AsyncStream<PanelView>.Continuation] = []

        func session(_ id: SessionID) -> Session? { sessions[id] }

        func panelViews() -> AsyncStream<PanelView> {
            let (stream, continuation) = AsyncStream<PanelView>.makeStream(bufferingPolicy: .bufferingNewest(64))
            continuations.append(continuation)
            return stream
        }

        var streams: Int { continuations.count }

        func emit(_ view: PanelView) { for continuation in continuations { continuation.yield(view) } }

        func panelView(session: SessionID, tab: PanelTabID) async throws -> PanelView {
            viewRequests += 1
            return try answer.get()
        }

        /// Stores the state as the daemon would (the upsert arrives with the answer here).
        func setPanelState(session: SessionID, tab: PanelTabID, state: [String: JSONValue]) async throws {
            states.append(state)
            try stateResult.get()
            if var stored = sessions[session], let index = stored.panelTabs?.firstIndex(where: { $0.id == tab }) {
                stored.panelTabs?[index].state = state
                sessions[session] = stored
            }
        }

        var columns: [(table: String, columns: PanelTableColumns?)] = []
        var columnsResult: Result<Void, ProtocolError> = .success(())
        /// Whether the upsert arrives with the answer.
        var storesColumns = true

        func setPanelColumns(session: SessionID, tab: PanelTabID, table: String, columns: PanelTableColumns?) async throws {
            self.columns.append((table, columns))
            try columnsResult.get()
            if storesColumns { store(columns, of: table) }
        }

        func store(_ columns: PanelTableColumns?, of table: String) {
            guard var stored = sessions[PanelTabModelTests.session], stored.panelTabs?.isEmpty == false else { return }
            stored.panelTabs?[0].tables = columns.map { [table: $0] }
            sessions[PanelTabModelTests.session] = stored
        }

        func actInPanel(session: SessionID, tab: PanelTabID, input: PanelUserInput, key: String?) async throws -> PanelActed {
            acts.append(input)
            actKeys.append(key)
            if holdsActs { await withCheckedContinuation { heldActs.append($0) } }
            return try actResult.get()
        }

        func resumeActs() {
            let held = heldActs
            heldActs = []
            for continuation in held { continuation.resume() }
        }

        var trustResult: Result<Void, ProtocolError> = .success(())

        func trustPanel(session: SessionID, panel: String, hash: String) async throws {
            trusts.append((panel, hash))
            try trustResult.get()
        }

        var refreshResult: Result<Void, ProtocolError> = .success(())

        func refreshPanel(session: SessionID, tab: PanelTabID) async throws {
            refreshes += 1
            try refreshResult.get()
        }

        var imageAnswers: [String: Result<PanelImage, any Error>] = [:]
        var imageRequests: [String] = []
        var holdsImages = false
        var heldImages: [CheckedContinuation<Void, Never>] = []
        var imageHostChanges: [(host: String, allowed: Bool)] = []
        var imageHostResult: Result<Void, ProtocolError> = .success(())

        func panelImage(session: SessionID, tab: PanelTabID, url: String) async throws -> PanelImage {
            imageRequests.append(url)
            if holdsImages { await withCheckedContinuation { heldImages.append($0) } }
            return try (imageAnswers[url] ?? .success(PanelImage(state: .loaded, data: Data(url.utf8)))).get()
        }

        func resumeImages() {
            let held = heldImages
            heldImages = []
            for continuation in held { continuation.resume() }
        }

        func setPanelImageHost(session: SessionID, tab: PanelTabID, host: String, allowed: Bool) async throws {
            imageHostChanges.append((host, allowed))
            try imageHostResult.get()
        }

        var reloadsPanelDetails = true

        func supports(method: String) -> Bool { !refusedMethods.contains(method) }
    }

    static func tree(_ json: String) throws -> PanelTree {
        try PercolatorJSON.decoder().decode(PanelTree.self, from: Data(json.utf8))
    }

    static func view(_ tree: PanelTree?, at seconds: TimeInterval = 1, running: Bool = false) -> PanelView {
        PanelView(sessionID: session, tabID: tabID, tree: tree, running: running, updatedAt: Date(timeIntervalSince1970: seconds))
    }

    /// A list with rows a (check off, lazy detail), b (an action), c; section s1 collapsed, s2 open.
    static func listTree(rows: String = #"{"id":"a","title":"A","lazyDetail":true,"check":{"value":false,"action":{"verb":"callback","id":"c"}}},{"id":"b","title":"B","actions":[{"title":"Go","action":{"verb":"callback","id":"go"}}]}"#,
                         lazyDetailOnA: String? = nil) throws -> PanelTree {
        var rows = rows
        if let lazyDetailOnA {
            rows = #"{"id":"a","title":"A","lazyDetail":true,"detail":\#(lazyDetailOnA),"check":{"value":true,"action":{"verb":"callback","id":"c"}}}"#
        }
        return try tree(#"""
        {"panelAPI":1,"toolbar":[{"kind":"search","id":"q","value":"tree"},{"kind":"toggle","id":"mine","title":"Mine","value":false}],
         "body":{"kind":"list","selection":"multi","sections":[
           {"id":"s1","title":"One","collapsible":true,"collapsed":true,"rows":[\#(rows)]},
           {"id":"s2","title":"Two","collapsible":true,"rows":[{"id":"c","title":"C"}]}]}}
        """#)
    }

    private func started(_ source: FakeSource, clock: ManualClock = ManualClock()) async -> PanelTabModel {
        let model = PanelTabModel(key: Self.key, source: source, clock: clock)
        model.start()
        await waitUntil { model.phase != .loading }
        return model
    }

    @Test func startShowsTheAnswerThenFollowsOnlyThisTabsEvents() async throws {
        let source = FakeSource()
        source.answer = .success(Self.view(try Self.tree(#"{"panelAPI":1,"body":{"kind":"loading"}}"#)))
        let model = await started(source)
        #expect(model.phase == .live && source.viewRequests == 1)
        #expect(model.view?.tree?.body.kind == "loading")
        let other = PanelView(sessionID: Self.session, tabID: PanelTabID(host: Fixtures.host, local: "other"), running: true)
        source.emit(other)
        let next = Self.view(try Self.tree(#"{"panelAPI":1,"body":{"kind":"empty","title":"E"}}"#), at: 2)
        source.emit(next)
        await waitUntil { model.view == next }
        #expect(model.view?.running == false)
        await model.stop()
    }

    /// #1430: the tab's menu follows how the panel stands to the bundled one.
    @Test func customizationFollowsTheView() async throws {
        let source = FakeSource()
        var view = Self.view(try Self.listTree())
        view.customization = .bundled
        source.answer = .success(view)
        let model = await started(source)
        #expect(model.customization == .bundled)
        view.customization = .outdated
        source.emit(view)
        await waitUntil { model.customization == .outdated }
        view.customization = nil
        source.emit(view)
        await waitUntil { model.customization == nil }
        await model.stop()
    }

    @Test func anEventBeforeTheAnswerWinsOverIt() async throws {
        let source = FakeSource()
        let newer = Self.view(try Self.tree(#"{"panelAPI":1,"body":{"kind":"empty","title":"New"}}"#), at: 5)
        let model = PanelTabModel(key: Self.key, source: source, clock: ManualClock())
        source.answer = .success(Self.view(nil, at: 1, running: true))
        model.start()
        source.emit(newer)
        await waitUntil { model.phase == .live }
        await waitUntil { model.view == newer }
        #expect(model.view == newer)
        await model.stop()
    }

    @Test func aTabTheDaemonDoesntKnowIsUnavailable() async throws {
        let source = FakeSource()
        source.answer = .failure(ProtocolError(code: .notFound, message: "No such panel"))
        let model = await started(source)
        #expect(model.phase == .unavailable("No such panel"))
        await model.stop()
    }

    @Test func aPassingFailureRetriesWithBackoffInsteadOfGivingUp() async throws {
        let source = FakeSource()
        source.answer = .failure(ProtocolError(code: .internalError, message: "busy"))
        let clock = ManualClock()
        let model = PanelTabModel(key: Self.key, source: source, clock: clock)
        model.start()
        await waitUntil { source.viewRequests == 1 }
        await clock.waitForSleepers()
        #expect(model.phase == .loading)
        let view = Self.view(try Self.tree(#"{"panelAPI":1,"body":{"kind":"empty","title":"Back"}}"#))
        source.answer = .success(view)
        clock.advance(by: Backoff.standard.delay(forAttempt: 1))
        await waitUntil { model.phase == .live }
        #expect(model.view == view && source.viewRequests == 2)
        await model.stop()
    }

    @Test func aNewLinkAsksForTheViewAgainAndTheAnswerReplacesTheOldOne() async throws {
        let source = FakeSource()
        source.answer = .success(Self.view(nil, at: 1, running: true))
        let model = await started(source)
        let fresh = Self.view(try Self.tree(#"{"panelAPI":1,"body":{"kind":"empty","title":"Fresh"}}"#), at: 2)
        source.answer = .success(fresh)
        source.linkGeneration += 1
        await waitUntil { model.view == fresh }
        #expect(source.viewRequests == 2)
        source.answer = .failure(ProtocolError(code: .notFound, message: "No such panel"))
        source.linkGeneration += 1
        await waitUntil { model.phase == .unavailable("No such panel") }
        await model.stop()
    }

    @Test func commandFAsksTheSearchFieldForFocusOnlyWhenTheToolbarHasOne() async throws {
        let source = FakeSource()
        source.answer = .success(Self.view(try Self.tree(#"{"panelAPI":1,"body":{"kind":"loading"}}"#)))
        let model = await started(source)
        #expect(!model.hasSearch)
        model.focusSearch()
        #expect(model.searchFocusRequests == 0)
        source.emit(Self.view(try Self.listTree(), at: 2))
        await waitUntil { model.hasSearch }
        model.focusSearch()
        #expect(model.searchFocusRequests == 1)
        await model.stop()
    }

    @Test func refreshIsOfferedOnlyWhenTheDaemonKnowsIt() async throws {
        let source = FakeSource()
        let model = await started(source)
        #expect(model.canRefresh)
        source.refusedMethods = ["panel.refresh"]
        #expect(!model.canRefresh)
        await model.stop()
    }

    @Test func aFailedRunAfterAnActResolvesTheDetailAndTheCheck() async throws {
        let source = FakeSource()
        let shown = Self.view(try Self.listTree())
        source.answer = .success(shown)
        let model = await started(source)
        let row = try #require(model.row("a"))
        model.select(["a"])
        await waitUntil { !model.hasActInFlight && source.acts.count == 1 }
        model.flipCheck(row)
        await waitUntil { !model.hasActInFlight && source.acts.count == 2 }
        #expect(model.checkValue(row) == true)
        var running = shown
        running.running = true
        source.emit(running)
        await waitUntil { model.view?.running == true }
        var failed = shown
        failed.error = PanelRunError(message: "exit 1", exitCode: 1, at: Date(timeIntervalSince1970: 3))
        source.emit(failed)
        await waitUntil { model.view?.error != nil }
        #expect(model.detailLoad(row: "a") == .failed(PanelTabModel.missingDetailMessage))
        #expect(model.checkValue(row) == false)
        await model.stop()
    }

    @Test func anActionIsBusyUntilItAnswersAndIgnoresClicksMeanwhile() async throws {
        let source = FakeSource()
        source.answer = .success(Self.view(try Self.listTree()))
        let model = await started(source)
        let action = try #require(model.row("b")?.actions?.first)
        source.holdsActs = true
        model.run(action, id: "panel-action-b-0", rows: ["b"])
        await waitUntil { source.acts.count == 1 }
        #expect(model.isBusy("panel-action-b-0"))
        model.run(action, id: "panel-action-b-0", rows: ["b"])
        #expect(source.acts.count == 1)
        source.actResult = .failure(ProtocolError(code: .unsupported, message: "Can't yet"))
        source.resumeActs()
        await waitUntil { !model.isBusy("panel-action-b-0") }
        #expect(source.acts == [.action(try #require(action.action), rows: ["b"])])
        #expect(model.actionError == "Can't yet")
        model.dismissActionError()
        #expect(model.actionError == nil)
        await model.stop()
    }

    @Test func aDisabledActionNeverRuns() async throws {
        let source = FakeSource()
        source.answer = .success(Self.view(try Self.listTree(
            rows: #"{"id":"b","title":"B","actions":[{"title":"Go","disabled":true,"action":{"verb":"callback","id":"go"}}]}"#)))
        let model = await started(source)
        model.run(try #require(model.row("b")?.actions?.first), id: "x", rows: ["b"])
        #expect(await staysFalse(for: .milliseconds(100)) { !source.acts.isEmpty })
        await model.stop()
    }

    @Test func aCheckFlipsAtOnceSnapsBackOnFailureAndTheNextTreeDecidesAfterSuccess() async throws {
        let source = FakeSource()
        source.answer = .success(Self.view(try Self.listTree()))
        let model = await started(source)
        let row = try #require(model.row("a"))
        source.holdsActs = true
        source.actResult = .failure(ProtocolError(code: .internalError, message: "boom"))
        model.flipCheck(row)
        #expect(model.checkValue(row) == true)
        await waitUntil { source.acts.count == 1 }
        source.resumeActs()
        await waitUntil { model.checkValue(row) == false }
        #expect(model.actionError == "boom")

        source.actResult = .success(PanelActed())
        model.flipCheck(row)
        await waitUntil { source.heldActs.count == 1 }
        source.resumeActs()
        await waitUntil { !model.hasActInFlight }
        #expect(model.checkValue(row) == true)
        source.emit(Self.view(try Self.listTree(), at: 2))
        await waitUntil { model.view?.updatedAt == Date(timeIntervalSince1970: 2) }
        #expect(model.checkValue(try #require(model.row("a"))) == false)
        #expect(source.acts.last == .check(row: "a", value: true, action: PanelVerb(verb: "callback", arguments: ["id": .string("c")])))
        await model.stop()
    }

    @Test func selectingALazyRowAsksForItsDetailOnceAndAFailureOffersRetry() async throws {
        let source = FakeSource()
        source.answer = .success(Self.view(try Self.listTree()))
        let model = await started(source)
        source.actResult = .failure(ProtocolError(code: .unsupported, message: "No details yet"))
        model.select(["a"])
        await waitUntil { model.detailLoad(row: "a") == .failed("No details yet") }
        #expect(source.acts == [.detail(row: "a")])
        model.select(["a", "b"])
        model.select(["a"])
        #expect(source.acts.count == 1)

        source.actResult = .success(PanelActed())
        model.retryDetail(row: "a")
        await waitUntil { source.acts.count == 2 }
        #expect(model.detailLoad(row: "a") == .loading)
        source.emit(Self.view(try Self.listTree(lazyDetailOnA: #"{"kind":"detail","title":"Here"}"#), at: 2))
        await waitUntil { model.detailLoad(row: "a") == nil }
        #expect(model.row("a")?.detail != nil)
        await model.stop()
    }

    @Test func aNewTreeWithoutTheLazyDetailFailsIt() async throws {
        let source = FakeSource()
        source.answer = .success(Self.view(try Self.listTree()))
        let model = await started(source)
        model.select(["a"])
        await waitUntil { source.acts.count == 1 }
        await waitUntil { !model.hasActInFlight }
        source.emit(Self.view(try Self.listTree(), at: 3))
        await waitUntil { model.detailLoad(row: "a") != .loading }
        #expect(model.detailLoad(row: "a") == .failed(PanelTabModel.missingDetailMessage))
        await model.stop()
    }

    @Test func selectionDropsRowsThatLeaveTheTree() async throws {
        let source = FakeSource()
        source.answer = .success(Self.view(try Self.listTree()))
        let model = await started(source)
        model.select(["b", "c"])
        source.emit(Self.view(try Self.listTree(rows: #"{"id":"a","title":"A"}"#), at: 2))
        await waitUntil { model.selection == ["c"] }
        await model.stop()
    }

    @Test func collapsedStartsFromTheTreeAndTheClientsChoiceSurvivesRedraws() async throws {
        let source = FakeSource()
        source.answer = .success(Self.view(try Self.listTree()))
        let model = await started(source)
        let sections = try #require(model.sections)
        #expect(model.isCollapsed(sections[0]) && !model.isCollapsed(sections[1]))
        model.toggleCollapsed(sections[0])
        model.toggleCollapsed(sections[1])
        source.emit(Self.view(try Self.listTree(), at: 2))
        await waitUntil { model.view?.updatedAt == Date(timeIntervalSince1970: 2) }
        let redrawn = try #require(model.sections)
        #expect(!model.isCollapsed(redrawn[0]) && model.isCollapsed(redrawn[1]))
        await model.stop()
    }

    @Test func searchIsDebouncedOtherValuesGoAtOnceAndBothKeepTheStoredState() async throws {
        let source = FakeSource()
        var session = Fixtures.session("main", in: Fixtures.project())
        session.id = Self.session
        session.panelTabs = [PanelTab(id: Self.tabID, panel: "prs", state: ["kept": .string("k")])]
        source.sessions[Self.session] = session
        source.answer = .success(Self.view(try Self.listTree()))
        let clock = ManualClock()
        let model = await started(source, clock: clock)
        #expect(model.value(of: "q") == .string("tree"))
        model.setValue(.string("b"), for: "q", debounced: true)
        model.setValue(.string("bu"), for: "q", debounced: true)
        #expect(model.value(of: "q") == .string("bu"))
        await clock.waitForSleepers()
        model.setValue(.string("bug"), for: "q", debounced: true)
        await clock.waitForSleepers()
        clock.advance(by: PanelTabModel.searchDebounce)
        await waitUntil { source.states.count == 1 }
        #expect(source.states == [["kept": .string("k"), "q": .string("bug")]])

        model.setValue(.bool(true), for: "mine", debounced: false)
        await waitUntil { source.states.count == 2 }
        #expect(source.states[1] == ["kept": .string("k"), "q": .string("bug"), "mine": .bool(true)])
        await model.stop()
    }

    /// #1656: a menu counts the controls away from the default they state, at once, and clearing them is one change.
    @Test func aMenusActiveFiltersCountAtOnceAndClearTogether() async throws {
        let source = FakeSource()
        var session = Fixtures.session("main", in: Fixtures.project())
        session.id = Self.session
        session.panelTabs = [PanelTab(id: Self.tabID, panel: "prs", state: ["label": .string("bug"), "kept": .string("k")])]
        source.sessions[Self.session] = session
        let tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: Data(#"""
        {"panelAPI":1,"body":{"kind":"loading"},"toolbar":[{"kind":"menu","id":"m","title":"Filter","items":[
          {"kind":"picker","id":"state","value":"open","default":"open","options":[{"value":"open","title":"Open"},{"value":"closed","title":"Closed"}]},
          {"kind":"picker","id":"label","value":"bug","default":"","options":[{"value":"","title":"All"},{"value":"bug","title":"Bug"}]},
          {"kind":"toggle","id":"mine","title":"Mine","value":false,"default":false},
          {"kind":"picker","id":"sort","value":"new","options":[{"value":"new","title":"New"},{"value":"old","title":"Old"}]},
          {"kind":"toggle","id":"wide","title":"Wide"},{"kind":"button","title":"B","action":{"verb":"refresh"}},{"kind":"search","id":"q"}]}]}
        """#.utf8))
        source.answer = .success(Self.view(tree))
        let model = await started(source)
        guard case .menu(let menu)? = tree.toolbar?.first else { Issue.record("no menu"); return }
        #expect(model.value(of: "state") == .string("open"), "a control in a menu has its tree value")
        #expect(model.activeFilters(in: menu) == 1)
        model.setValue(.string("closed"), for: "state", debounced: false)
        model.setValue(.bool(true), for: "mine", debounced: false)
        model.setValue(.string("old"), for: "sort", debounced: false)
        model.setValue(.bool(true), for: "wide", debounced: false)
        #expect(model.activeFilters(in: menu) == 3, "without a default a control never counts")
        await waitUntil { source.states.count == 4 }

        model.clearFilters(in: menu)
        #expect(model.activeFilters(in: menu) == 0)
        await waitUntil { source.states.count == 5 }
        #expect(source.states.last == [
            "kept": .string("k"), "state": .string("open"), "label": .string(""), "mine": .bool(false), "sort": .string("old"), "wide": .bool(true),
        ])
        model.clearFilters(in: menu)
        model.setValue(.string("new"), for: "sort", debounced: false)
        await waitUntil { source.states.count == 6 }
        #expect(source.states.last?["sort"] == .string("new"), "clearing nothing sends nothing")
        await model.stop()
    }

    /// A stored value a picker no longer offers (a view since deleted, an older panel's) shows the tree's choice.
    @Test func aStoredValueAPickerDoesntOfferGivesWayToTheTrees() async throws {
        let source = FakeSource()
        var session = Fixtures.session("main", in: Fixtures.project())
        session.id = Self.session
        session.panelTabs = [PanelTab(id: Self.tabID, panel: "prs", state: ["p": .string("gone")])]
        source.sessions[Self.session] = session
        let model = await started(source)
        func picker(_ value: String) throws -> PanelChoice {
            try PercolatorJSON.decoder().decode(PanelChoice.self, from: Data(#"{"id":"p",\#(value)"options":[{"value":"a","title":"A"}]}"#.utf8))
        }
        #expect(try model.shownValue(of: picker(#""value":"a","#)) == "a")
        #expect(try model.shownValue(of: picker("")) == "gone")
        #expect(try model.shownValue(of: picker(#""default":"a","#)) == "a", "without a value it shows its default, so it counts as no filter")

        // Picking what the tree shows on its own still stores it: another run may show something else.
        let shown = try picker(#""value":"a","#)
        model.pick("a", for: shown)
        await waitUntil { source.states == [["p": .string("a")]] }
        model.pick("a", for: shown)
        model.pick("b", for: shown)
        await waitUntil { source.states.count == 2 }
        #expect(source.states.last == ["p": .string("b")], "a stored pick is sent once")
        await model.stop()
    }

    @Test func aRefusedStateDropsTheEditAndSaysWhy() async throws {
        let source = FakeSource()
        source.answer = .success(Self.view(try Self.listTree()))
        source.stateResult = .failure(ProtocolError(code: .invalidRequest, message: "Too big"))
        let model = await started(source)
        model.setValue(.bool(true), for: "mine", debounced: false)
        await waitUntil { model.actionError == "Too big" }
        #expect(model.value(of: "mine") == .bool(false))
        await model.stop()
    }

    @Test func refreshAndApproveSendTheirRequestsAndApproveNeedsAnApproval() async throws {
        let source = FakeSource()
        let model = await started(source)
        model.approve()
        model.refresh()
        await waitUntil { source.refreshes == 1 }
        #expect(source.trusts.isEmpty)
        var waiting = Self.view(nil, at: 2)
        waiting.approval = PanelApproval(panel: "prs", path: "/p", hash: "ab")
        source.emit(waiting)
        await waitUntil { model.view?.approval != nil }
        model.approve()
        await waitUntil { source.trusts.count == 1 }
        #expect(source.trusts.first?.0 == "prs" && source.trusts.first?.1 == "ab")
        source.trustResult = .failure(ProtocolError(code: .panelUntrusted, message: "It changed"))
        model.approve()
        await waitUntil { model.actionError == "It changed" }
        await model.stop()
    }

    @Test func stopEndsFollowing() async throws {
        let source = FakeSource()
        let model = await started(source)
        await model.stop()
        let late = Self.view(nil, at: 9)
        source.emit(late)
        #expect(await staysFalse(for: .milliseconds(100)) { model.view == late })
    }
}
