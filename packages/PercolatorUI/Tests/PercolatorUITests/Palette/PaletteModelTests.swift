import PercolatorClient
import Testing
@testable import PercolatorUI

/// What a stub's actions and forms did, in order.
@MainActor final class PaletteLog {
    var entries: [String] = []
}

/// A plugin whose items, scopes and daemon results a test sets; `asyncItems` sleeps on `clock` per host (`delays`).
@MainActor final class StubPalettePlugin: PalettePlugin {
    let id: String
    var sections: [PaletteSection]
    var scopes: [PaletteScope] = []
    var instant: [PaletteItem] = []
    var empty: [PaletteItem] = []
    var results: [HostRef: [PaletteItem]] = [:]
    var delays: [HostRef: Duration] = [:]
    var clock: ManualClock?
    private(set) var asked: [String] = []
    private(set) var askedScopes: [String?] = []

    init(id: String = "stub", sections: [PaletteSection]) {
        self.id = id
        self.sections = sections
    }

    func items(in context: PaletteContext) -> [PaletteItem] { instant }
    func emptyStateItems(in context: PaletteContext) -> [PaletteItem] { empty }

    func asyncItems(matching query: String, on host: HostRef, in context: PaletteContext) async -> [PaletteItem] {
        asked.append("\(query)@\(host.rawValue)")
        askedScopes.append(context.scope)
        if let delay = delays[host], let clock { try? await clock.sleep(for: delay) }
        return results[host] ?? []
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct PaletteModelTests {
    static let commands = PaletteSection(id: "commands", title: "Commands", order: 2)
    static let sessions = PaletteSection(id: "sessions", title: "Sessions", order: 1)
    static let transcripts = PaletteSection(id: "transcripts", title: "In transcripts", order: 0, isAsync: true)
    static let studio = HostRef.remote("h-1")
    static let context = PaletteContext(
        windowHost: .local, hosts: [PaletteHost(ref: .local, name: "This Mac"), PaletteHost(ref: studio, name: "Studio")])

    let log = PaletteLog()
    let clock = ManualClock()

    func item(_ id: String, _ title: String, in section: PaletteSection = commands, actions: [String] = ["open"],
              keywords: [String] = []) -> PaletteItem {
        let log = log
        return PaletteItem(id: id, title: title, section: section.id, keywords: keywords, actions: actions.map { name in
            PaletteAction(id: name, title: name.capitalized) { log.entries.append("\(name) \(id)") }
        })
    }

    func plugin() -> StubPalettePlugin {
        let plugin = StubPalettePlugin(sections: [Self.commands, Self.sessions, Self.transcripts])
        plugin.clock = clock
        return plugin
    }

    func model(_ plugins: [StubPalettePlugin], usage: [String: Double] = [:], context: PaletteContext = context) -> PaletteModel {
        let model = PaletteModel(plugins: plugins, context: context, usage: usage, clock: clock, debounce: .milliseconds(150))
        let log = log
        model.onClose = { log.entries.append("close") }
        model.onUsed = { log.entries.append("used \($0)") }
        return model
    }

    func titles(_ model: PaletteModel) -> [String] { model.rows.map(\.item.title) }

    // MARK: Root and sections

    @Test func theEmptyStateShowsEmptyStateItemsInSectionOrder() {
        let stub = plugin()
        stub.empty = [item("c", "Show Diff"), item("s", "Fix login", in: Self.sessions)]
        stub.instant = [item("x", "Never in the empty state")]
        let model = model([stub])
        #expect(model.sections.map(\.section.id) == ["sessions", "commands"])
        #expect(titles(model) == ["Fix login", "Show Diff"])
        #expect(model.selectedID == "s")
    }

    @Test func typingRanksWithinFixedSectionsAndHidesEmptyOnes() {
        let stub = plugin()
        stub.instant = [
            item("diff", "Show Diff"), item("files", "Show Files"), item("dig", "Dig", in: Self.sessions),
            item("other", "Rename", in: Self.sessions), item("kw", "Open Changes", keywords: ["diff"]),
        ]
        let model = model([stub], usage: ["files": 3])
        model.query = "di"
        // Sessions come first whatever matches best: sections never reorder.
        #expect(model.sections.map(\.section.id) == ["sessions", "commands"])
        #expect(titles(model) == ["Dig", "Open Changes", "Show Diff"], "a keyword prefix beats a title boundary")
        #expect(model.rows.first { $0.id == "diff" }?.match.offsets == [5, 6])
        model.query = "show"
        #expect(titles(model) == ["Show Files", "Show Diff"], "usage orders a tier")
        model.query = "zzz"
        #expect(model.sections.isEmpty)
        #expect(model.selectedID == nil)
    }

    @Test func pluginsShareSectionsAndDuplicateIDsShowOnce() {
        let first = plugin(), second = StubPalettePlugin(id: "two", sections: [Self.commands])
        first.instant = [item("a", "Alpha")]
        second.instant = [item("a", "Alpha again"), item("b", "Beta")]
        let model = model([first, second])
        model.query = "a"
        #expect(titles(model) == ["Alpha", "Beta"])
    }

    @Test func sectionsOfEqualOrderKeepTheirDeclarationOrder() {
        let stub = StubPalettePlugin(sections: [
            PaletteSection(id: "b", title: "B", order: 1), PaletteSection(id: "a", title: "A", order: 1),
        ])
        stub.instant = [item("1", "one", in: PaletteSection(id: "a", title: "A", order: 1)),
                        item("2", "one more", in: PaletteSection(id: "b", title: "B", order: 1))]
        let model = model([stub])
        model.query = "one"
        #expect(model.sections.map(\.id) == ["b", "a"])
    }

    @Test func aPluginWithOnlySectionsContributesNothing() async {
        final class Bare: PalettePlugin {
            let id = "bare"
            let sections = [PaletteModelTests.transcripts]
        }
        let model = PaletteModel(plugins: [Bare()], context: Self.context, clock: clock, debounce: .milliseconds(150))
        let log = log
        model.onUsed = { log.entries.append("used \($0)") }
        model.query = "x"
        model.perform(PaletteAction(id: "go", title: "Go", effect: .enterScope("missing")), of: item("i", "Item"))
        #expect(model.scope == nil, "no scopes")
        #expect(log.entries.isEmpty, "an unknown scope is no use")
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(150))
        #expect(await waitFor { !model.isSearching })
        #expect(model.rows.isEmpty)
    }

    @Test func anItemOfAnUnknownSectionIsDropped() {
        let stub = plugin()
        stub.instant = [item("a", "Alpha", in: PaletteSection(id: "nowhere", title: "?", order: 0))]
        let model = model([stub])
        model.query = "a"
        #expect(model.rows.isEmpty)
    }

    // MARK: Async sections

    @Test func asyncResultsFillInBelowAfterTheDebounce() async {
        let stub = plugin()
        stub.instant = [item("diff", "Show Diff")]
        stub.results[.local] = [item("hit", "diff in a reply", in: Self.transcripts)]
        let model = model([stub])
        model.query = "diff"
        #expect(model.isSearching)
        await clock.waitForSleepers(1)
        #expect(stub.asked.isEmpty, "nothing is asked before the debounce")
        clock.advance(by: .milliseconds(150))
        #expect(await waitFor { model.rows.count == 2 })
        #expect(model.sections.map(\.section.id) == ["commands", "transcripts"], "async sections go below, whatever their order")
        #expect(stub.asked == ["diff@local"], "only the window's host by default")
        #expect(await waitFor { !model.isSearching }, "searching ends once every host answered")
    }

    @Test func aKeystrokeCancelsThePendingSearch() async {
        let stub = plugin()
        let model = model([stub])
        model.query = "d"
        await clock.waitForSleepers(1)
        model.query = "di"
        #expect(await waitFor { clock.sleeperCount == 1 }, "the first debounce was cancelled")
        clock.advance(by: .milliseconds(150))
        #expect(await waitFor { !model.isSearching })
        #expect(stub.asked == ["di@local"])
    }

    @Test func anEmptyQueryAsksNothing() async {
        let stub = plugin()
        let model = model([stub])
        model.query = "d"
        await clock.waitForSleepers(1)
        model.query = ""
        #expect(await waitFor { clock.sleeperCount == 0 })
        #expect(!model.isSearching)
        #expect(stub.asked.isEmpty)
    }

    @Test func aResultArrivingAfterTheNextKeystrokeIsDropped() async {
        let stub = plugin()
        stub.delays[.local] = .milliseconds(50)
        stub.results[.local] = [item("old", "stale hit", in: Self.transcripts)]
        let model = model([stub])
        model.query = "stale"
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(150))
        #expect(await waitFor { stub.asked.count == 1 })
        await clock.waitForSleepers(1)
        model.query = "stal"
        stub.results[.local] = []
        clock.advance(by: .milliseconds(50))
        #expect(await staysFalse(for: .milliseconds(100)) { model.rows.contains { $0.id == "old" } })
        // The new debounce is asleep before the clock moves past it (#1143: on a loaded runner it slept after, forever).
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(150))
        #expect(await waitFor { stub.asked.count == 2 })
    }

    @Test func mergingKeepsTheSelectionAndAppendsLateRows() async {
        let stub = plugin()
        stub.instant = [item("a", "rename a"), item("b", "rename b")]
        stub.results[.local] = [item("l1", "rename in local", in: Self.transcripts)]
        stub.results[Self.studio] = [item("s1", "rename on studio", in: Self.transcripts)]
        stub.delays = [.local: .milliseconds(20), Self.studio: .milliseconds(10)]
        let model = model([stub])
        #expect(model.handle(.optionTab))
        #expect(model.handle(.optionTab))
        #expect(model.hostScope == .all)
        model.query = "rename"
        #expect(model.handle(.down))
        #expect(model.selectedID == "b")
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(150))
        await clock.waitForSleepers(2)
        clock.advance(by: .milliseconds(10))
        #expect(await waitFor { model.rows.count == 3 })
        #expect(model.selectedID == "b")
        clock.advance(by: .milliseconds(10))
        #expect(await waitFor { model.rows.count == 4 })
        #expect(model.rows.map(\.id) == ["a", "b", "s1", "l1"], "a later host's rows go after the shown ones")
        #expect(model.selectedID == "b")
        #expect(Set(stub.asked) == ["rename@local", "rename@remote:h-1"])
    }

    @Test func asyncRowsArriveSelectedWhenNothingWas() async {
        let stub = plugin()
        stub.results[.local] = [item("hit", "a hit", in: Self.transcripts)]
        let model = model([stub])
        model.query = "hit"
        #expect(model.selectedID == nil)
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(150))
        #expect(await waitFor { model.selectedID == "hit" })
    }

    @Test func closingCancelsThePendingSearch() async {
        let stub = plugin()
        let model = model([stub])
        model.query = "d"
        await clock.waitForSleepers(1)
        model.close()
        #expect(await waitFor { clock.sleeperCount == 0 })
        #expect(stub.asked.isEmpty)
        #expect(log.entries == ["close"])
    }

    // MARK: Host scope

    @Test func optionTabCyclesTheWindowsHostOtherHostsThenAll() {
        let model = model([plugin()])
        #expect(model.hostScope == .host(.local))
        #expect(model.handle(.optionTab))
        #expect(model.hostScope == .host(Self.studio))
        #expect(model.hostScopeTitle == "Studio")
        #expect(model.handle(.optionTab))
        #expect(model.hostScope == .all)
        #expect(model.handle(.optionTab))
        #expect(model.hostScope == .host(.local))
    }

    @Test func oneHostHasNoOtherScope() {
        let single = PaletteContext(windowHost: .local, hosts: [PaletteHost(ref: .local, name: "This Mac")])
        let model = model([plugin()], context: single)
        #expect(!model.handle(.optionTab))
        #expect(model.hostScope == .host(.local))
    }

    @Test func pluginsSeeTheHostScope() {
        final class Recorder: PalettePlugin {
            let id = "recorder"
            let sections = [PaletteModelTests.commands]
            var seen: [PaletteHostScope] = []
            func items(in context: PaletteContext) -> [PaletteItem] {
                seen.append(context.hostScope)
                return []
            }
        }
        let recorder = Recorder()
        let model = PaletteModel(plugins: [recorder], context: Self.context, clock: clock)
        model.query = "x"
        _ = model.handle(.optionTab)
        #expect(recorder.seen.last == .host(Self.studio))
        #expect(Set(model.context.targetHosts) == [Self.studio])
    }

    // MARK: Scopes

    @Test func tabNarrowsToTheSelectedRowsScopeAndBackspaceLeavesIt() {
        let stub = plugin()
        stub.scopes = [PaletteScope(id: "sessions", title: "Sessions", sections: ["sessions"])]
        stub.instant = [item("s1", "Fix login", in: Self.sessions), item("s2", "Fix logout", in: Self.sessions), item("c", "Fix it")]
        let model = model([stub])
        model.query = "fix"
        #expect(model.handle(.tab))
        #expect(model.scope?.id == "sessions")
        #expect(model.query == "fix", "narrowing keeps the typed text")
        #expect(titles(model) == ["Fix login", "Fix logout"])
        model.query = ""
        #expect(titles(model) == ["Fix login", "Fix logout"], "an empty query in a scope lists the scope, not the empty state")
        #expect(model.breadcrumb == ["Sessions"])
        #expect(model.handle(.backspaceOnEmpty))
        #expect(model.scope == nil)
        #expect(!model.handle(.backspaceOnEmpty), "nothing left to leave")
    }

    @Test func tabOnARowWithoutAScopeDoesNothing() {
        let stub = plugin()
        stub.instant = [item("c", "Fix it")]
        let model = model([stub])
        model.query = "fix"
        #expect(!model.handle(.tab))
        #expect(model.scope == nil)
    }

    @Test func anEnterScopeActionNarrowsAndClearsTheQuery() {
        let stub = plugin()
        stub.scopes = [PaletteScope(id: "sessions", title: "Sessions", sections: ["sessions"])]
        stub.instant = [
            PaletteItem(id: "go", title: "Search Sessions", section: Self.commands.id,
                        actions: [PaletteAction(id: "go", title: "Search", effect: .enterScope("sessions"))]),
            item("s1", "Fix login", in: Self.sessions),
        ]
        let model = model([stub])
        model.query = "search"
        #expect(model.handle(.enter))
        #expect(model.scope?.id == "sessions")
        #expect(model.query == "")
        #expect(titles(model) == ["Fix login"])
        #expect(!log.entries.contains("close"))
    }

    @Test func aScopeWithoutAsyncSectionsAsksNothing() async {
        let stub = plugin()
        stub.scopes = [PaletteScope(id: "sessions", title: "Sessions", sections: ["sessions"])]
        stub.instant = [item("s1", "Fix login", in: Self.sessions)]
        stub.results[.local] = [item("hit", "fix in reply", in: Self.transcripts)]
        let model = model([stub])
        model.query = "fix"
        #expect(model.handle(.tab))
        #expect(!model.isSearching)
        #expect(await waitFor { clock.sleeperCount == 0 }, "the root's debounce was cancelled")
        #expect(titles(model) == ["Fix login"])
        #expect(stub.asked.isEmpty)
    }

    @Test func aScopeKeepsOnlyItsOwnAsyncRows() async {
        let stub = plugin()
        stub.scopes = [PaletteScope(id: "found", title: "Found", sections: ["transcripts"])]
        stub.instant = [item("s1", "Fix login", in: Self.sessions)]
        stub.results[.local] = [item("hit", "fix in reply", in: Self.transcripts), item("odd", "fix odd", in: Self.sessions)]
        let model = model([stub])
        model.query = "fix"
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(150))
        #expect(await waitFor { model.rows.count == 2 })
        #expect(model.rows.map(\.id) == ["s1", "hit"], "an async row of an instant section is dropped")
        model.selectedID = "hit"
        #expect(model.handle(.tab))
        #expect(model.scope?.id == "found")
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(150))
        #expect(await waitFor { model.rows.map(\.id) == ["hit"] })
    }

    // MARK: Actions

    @Test func enterRunsThePrimaryActionRecordsUsageAndCloses() {
        let stub = plugin()
        stub.instant = [item("diff", "Show Diff", actions: ["open", "copy", "pin"])]
        let model = model([stub])
        model.query = "diff"
        #expect(model.footer.primary?.title == "Open")
        #expect(model.footer.secondary?.title == "Copy")
        #expect(model.handle(.enter))
        #expect(log.entries == ["used diff", "open diff", "close"])
    }

    @Test func commandEnterRunsTheSecondaryActionOnlyWhenThereIsOne() {
        let stub = plugin()
        stub.instant = [item("diff", "Show Diff", actions: ["open", "copy"]), item("dig", "Dig")]
        let model = model([stub])
        model.query = "di"
        #expect(model.rows.map(\.id) == ["dig", "diff"])
        #expect(model.footer.secondary == nil)
        #expect(!model.handle(.commandEnter))
        #expect(log.entries.isEmpty)
        #expect(model.handle(.down))
        #expect(model.handle(.commandEnter))
        #expect(log.entries == ["used diff", "copy diff", "close"])
    }

    @Test func commandKListsTheRowsActionsFilteredByTheField() {
        let stub = plugin()
        stub.instant = [item("diff", "Show Diff", actions: ["open", "copy", "pin"])]
        let model = model([stub])
        model.query = "diff"
        #expect(model.handle(.commandK))
        #expect(model.actionList?.actions.map(\.id) == ["open", "copy", "pin"])
        model.fieldText = "p"
        #expect(model.actionList?.actions.map(\.id) == ["pin", "open", "copy"])
        #expect(model.query == "diff", "the field edits the action list's query")
        #expect(model.handle(.down))
        #expect(model.actionList?.selected == 1)
        model.fieldText = "co"
        #expect(model.actionList?.actions.map(\.id) == ["copy"])
        #expect(model.actionList?.selected == 0, "a new filter selects its first action")
        #expect(model.handle(.enter))
        #expect(log.entries == ["used diff", "copy diff", "close"])
    }

    @Test func escapeAndCommandKCloseTheActionListNotThePalette() {
        let stub = plugin()
        stub.instant = [item("diff", "Show Diff")]
        let model = model([stub])
        model.query = "diff"
        #expect(model.handle(.commandK))
        for key in [PaletteKey.commandEnter, .tab, .optionTab] {
            #expect(model.handle(key), "the action list swallows \(key)")
            #expect(model.actionList != nil && model.scope == nil && model.hostScope == .host(.local))
        }
        #expect(model.handle(.escape))
        #expect(model.actionList == nil)
        #expect(model.fieldText == "diff")
        #expect(model.handle(.commandK))
        #expect(model.handle(.commandK))
        #expect(model.actionList == nil)
        #expect(log.entries.isEmpty)
    }

    @Test func aClickedActionRuns() {
        let stub = plugin()
        stub.instant = [item("diff", "Show Diff", actions: ["open", "copy"])]
        let model = model([stub])
        model.query = "diff"
        #expect(!model.performAction(at: 0), "no action list shows")
        #expect(model.handle(.commandK))
        #expect(!model.performAction(at: 5))
        #expect(model.performAction(at: 1))
        #expect(model.actionList == nil)
        #expect(log.entries == ["used diff", "copy diff", "close"])
    }

    @Test func commandKWithoutARowDoesNothing() {
        let model = model([plugin()])
        model.query = "nothing"
        #expect(!model.handle(.commandK))
        #expect(model.actionList == nil)
        #expect(!model.handle(.enter))
    }

    // MARK: Pushed views

    @Test func aPushedListHasABreadcrumbFiltersAndPopsBackToTheQuery() {
        let stub = plugin()
        let page = PalettePage(id: "models", title: "Choose Model", content: .list([item("opus", "Opus"), item("haiku", "Haiku")]))
        stub.instant = [PaletteItem(id: "model", title: "Model", section: Self.commands.id,
                                    actions: [PaletteAction(id: "choose", title: "Choose", effect: .push(page))])]
        let model = model([stub])
        model.query = "mod"
        #expect(model.handle(.enter))
        #expect(model.breadcrumb == ["Choose Model"])
        #expect(model.query == "")
        #expect(titles(model) == ["Opus", "Haiku"])
        model.query = "ha"
        #expect(titles(model) == ["Haiku"])
        model.query = ""
        #expect(model.handle(.backspaceOnEmpty))
        #expect(model.page == nil)
        #expect(model.query == "mod", "popping restores the query it was pushed from")
        #expect(model.handle(.enter))
        #expect(model.handle(.escape))
        #expect(model.page == nil)
        #expect(log.entries.isEmpty, "a push backed out of is no pick")
    }

    @Test func aPushedListRunsItsRowsActions() {
        let stub = plugin()
        let page = PalettePage(id: "models", title: "Choose Model", content: .list([item("opus", "Opus")]))
        stub.instant = [PaletteItem(id: "model", title: "Model", section: Self.commands.id,
                                    actions: [PaletteAction(id: "choose", title: "Choose", effect: .push(page))])]
        let model = model([stub])
        model.query = "mod"
        _ = model.handle(.enter)
        #expect(model.handle(.enter))
        #expect(log.entries == ["used model", "open opus", "close"], "the pick is the row that pushed, not the page's")
    }

    @Test func aFormSubmitsItsValuesKeepsAnErrorAndClosesOnSuccess() async {
        let stub = plugin()
        let log = log
        let form = PaletteForm(
            fields: [PaletteFormField(id: "name", label: "Name", initial: "old")], submitTitle: "Rename"
        ) { values in
            log.entries.append("submit \(values["name"] ?? "-")")
            return values["name"] == "" ? "A name is needed" : nil
        }
        stub.instant = [PaletteItem(id: "rename", title: "Rename", section: Self.commands.id,
                                    actions: [PaletteAction(id: "rename", title: "Rename…", effect: .push(
                                        PalettePage(id: "rename-form", title: "Rename", content: .form(form))))])]
        let model = model([stub])
        model.query = "ren"
        _ = model.handle(.enter)
        #expect(model.formValues == ["name": "old"])
        #expect(model.rows.isEmpty)
        model.formValues["name"] = ""
        #expect(model.handle(.enter))
        #expect(await waitFor { model.formError == "A name is needed" })
        #expect(!model.isSubmitting)
        model.formValues["name"] = "new"
        #expect(model.handle(.enter))
        #expect(!model.handle(.enter), "a second Return while submitting is refused")
        #expect(await waitFor { log.entries.last == "close" })
        #expect(log.entries == ["submit ", "submit new", "used rename", "close"], "a form counts once it submitted")
    }

    private func formModel(submitting log: PaletteLog) -> PaletteModel {
        let stub = plugin()
        let form = PaletteForm(
            fields: [PaletteFormField(id: "name", label: "Name", initial: "old")], submitTitle: "Rename",
            validate: { values in
                let name = values["name"] ?? ""
                return PaletteFormValidation(
                    problems: name.contains(" ") ? ["name": "No spaces"] : [:], canSubmit: !name.isEmpty && !name.contains(" "))
            }
        ) { values in
            log.entries.append("submit \(values["name"] ?? "-")")
            return values["name"] == "taken" ? "Already taken" : nil
        }
        stub.instant = [PaletteItem(id: "rename", title: "Rename", section: Self.commands.id,
                                    actions: [PaletteAction(id: "rename", title: "Rename…", effect: .push(
                                        PalettePage(id: "rename-form", title: "Rename", content: .form(form))))])]
        let model = model([stub])
        model.query = "ren"
        _ = model.handle(.enter)
        return model
    }

    @Test func aFormRevalidatesOnEveryEdit() {
        let model = formModel(submitting: log)
        #expect(model.formValidation == PaletteFormValidation(problems: [:], canSubmit: true))
        model.formValues["name"] = "a b"
        #expect(model.formValidation == PaletteFormValidation(problems: ["name": "No spaces"], canSubmit: false))
        model.formValues["name"] = "ab"
        #expect(model.formValidation.problems.isEmpty)
        #expect(model.formValidation.canSubmit)
    }

    private func twoFieldFormModel() -> PaletteModel {
        let stub = plugin()
        let form = PaletteForm(
            fields: [PaletteFormField(id: "name", label: "Name"), PaletteFormField(id: "branch", label: "Branch")], submitTitle: "Go"
        ) { _ in nil }
        stub.instant = [PaletteItem(id: "f", title: "Form", section: Self.commands.id,
                                    actions: [PaletteAction(id: "f", title: "Form…", effect: .push(
                                        PalettePage(id: "f", title: "F", content: .form(form))))])]
        let model = model([stub])
        model.query = "for"
        _ = model.handle(.enter)
        return model
    }

    @Test func aFormOpensOnItsFirstField() {
        #expect(twoFieldFormModel().formFocus == "name")
    }

    @Test func tabMovesThroughTheFieldsAndWraps() {
        let model = twoFieldFormModel()
        #expect(model.handle(.tab))
        #expect(model.formFocus == "branch")
        #expect(model.handle(.tab))
        #expect(model.formFocus == "name")
    }

    @Test func shiftTabMovesBackAndWraps() {
        let model = twoFieldFormModel()
        #expect(model.handle(.shiftTab))
        #expect(model.formFocus == "branch")
        #expect(model.handle(.shiftTab))
        #expect(model.formFocus == "name")
    }

    @Test func tabOnASingleFieldFormStaysPut() {
        let model = formModel(submitting: log)
        #expect(model.formFocus == "name")
        #expect(model.handle(.tab))
        #expect(model.formFocus == "name")
    }

    @Test func shiftTabOutsideAFormDoesNothing() {
        let stub = plugin()
        stub.instant = [item("a", "ab")]
        #expect(!model([stub]).handle(.shiftTab))
    }

    @Test func aFormThatCannotSubmitRefusesReturn() {
        let model = formModel(submitting: log)
        model.formValues["name"] = "a b"
        #expect(!model.handle(.enter))
        #expect(!model.isSubmitting)
        #expect(log.entries.isEmpty, "nothing was submitted")
    }

    @Test func editingAFormClearsTheSubmitError() async {
        let model = formModel(submitting: log)
        model.formValues["name"] = "taken"
        #expect(model.handle(.enter))
        #expect(await waitFor { model.formError == "Already taken" })
        model.formValues["name"] = "taken2"
        #expect(model.formError == nil)
    }

    // MARK: Keys

    @Test func arrowsWrapAndSelectionFallsBackToTheFirstRow() {
        let stub = plugin()
        stub.instant = [item("a", "ab"), item("b", "abc"), item("c", "abcd")]
        let model = model([stub])
        model.query = "ab"
        #expect(model.handle(.up))
        #expect(model.selectedID == "c")
        #expect(model.handle(.down))
        #expect(model.selectedID == "a")
        model.query = "abc"
        #expect(model.selectedID == "b", "the selected row went: the first one is selected")
        _ = model.handle(.down)
        model.query = "abcd"
        #expect(model.selectedID == "c", "typing selects the best match")
    }

    @Test func escapeAtTheRootCloses() {
        let model = model([plugin()])
        #expect(model.handle(.escape))
        #expect(log.entries == ["close"])
    }

    @Test func escapeInAScopeLeavesItFirst() {
        let stub = plugin()
        stub.scopes = [PaletteScope(id: "sessions", title: "Sessions", sections: ["sessions"])]
        stub.instant = [item("s1", "Fix login", in: Self.sessions)]
        let model = model([stub])
        model.query = "fix"
        _ = model.handle(.tab)
        #expect(model.handle(.escape))
        #expect(model.scope == nil)
        #expect(log.entries.isEmpty)
    }

    /// ⌘T, ⌘F: there is no root to go back to, but ⌫ still widens to it; a scope entered from there is left first.
    @Test func escapeClosesAPaletteOpenedInAScope() {
        let stub = plugin()
        stub.scopes = [PaletteScope(id: "sessions", title: "Sessions", sections: ["sessions"])]
        stub.instant = [item("s1", "Fix login", in: Self.sessions)]
        let opened = { () -> PaletteModel in
            let model = PaletteModel(plugins: [stub], context: Self.context, clock: clock, scope: "sessions")
            model.onClose = { [log] in log.entries.append("close") }
            return model
        }
        let direct = opened()
        #expect(direct.handle(.escape))
        #expect(log.entries == ["close"])

        log.entries = []
        let widened = opened()
        #expect(widened.handle(.backspaceOnEmpty))
        #expect(widened.scope == nil)
        widened.query = "fix"
        #expect(widened.handle(.tab))
        #expect(widened.handle(.escape))
        #expect(widened.scope == nil && log.entries.isEmpty)
    }

    // MARK: Opening on a page, apply (#866)

    @Test func openedOnAPageEscapeClosesAndAPushedStepComesBack() {
        let source = FakeNewSessionSource()
        source.projects = [PaletteFixtures.project("p1", name: "App"), PaletteFixtures.project("p2", name: "Site")]
        let draft = NewSessionDraft(host: .local, project: source.projects[0].id, source: source)
        let model = PaletteModel(plugins: [plugin()], context: Self.context, clock: clock, page: draft.page)
        let log = log
        model.onClose = { log.entries.append("close") }
        model.onUsed = { log.entries.append("used \($0)") }
        #expect(model.newSession === draft)
        #expect(model.breadcrumb == ["New Session"])
        // A touch host roots its navigation stack at that page (#1083); a palette opened on its list doesn't.
        #expect(model.opensOnPage)
        #expect(!PaletteModel(plugins: [plugin()], context: Self.context, clock: clock).opensOnPage)
        #expect(model.handle(.enter) == false, "the composer's own Return creates")
        // The project step: picking a row applies it and comes back to New Session.
        model.pushPage(draft.projectPage)
        #expect(model.newSession == nil)
        #expect(titles(model) == ["App", "Site"])
        model.selectedID = model.rows[1].id
        #expect(model.handle(.enter))
        #expect(model.newSession === draft)
        #expect(draft.projectID == source.projects[1].id)
        // Esc from a pushed step goes back; on the page it opened on, it closes.
        model.pushPage(draft.workspacePage)
        #expect(model.handle(.escape))
        #expect(model.newSession === draft)
        #expect(log.entries.isEmpty, "an apply is no pick and closes nothing")
        #expect(model.handle(.escape))
        #expect(log.entries == ["close"])
    }

    /// ⌘K on New Session lists its options (#866): each opens a list step driven by the keys; a pick goes back to New
    /// Session with the draft changed. Esc closes the list first.
    @Test func commandKOnNewSessionListsItsOptionsByKeyboard() {
        let source = FakeNewSessionSource()
        source.projects = [PaletteFixtures.project("p1", name: "App")]
        let draft = NewSessionDraft(host: .local, project: source.projects[0].id, source: source)
        let model = PaletteModel(plugins: [plugin()], context: Self.context, clock: clock, page: draft.page)
        let log = log
        model.onClose = { log.entries.append("close") }
        #expect(model.handle(.commandK))
        #expect(model.actionList?.title == "New Session")
        #expect(model.actionList?.actions.map(\.id) == ["project", "workspace", "model", "effort", "mode"])
        #expect(model.handle(.escape))
        #expect(model.actionList == nil && model.newSession === draft && log.entries.isEmpty)

        _ = model.handle(.commandK)
        model.fieldText = "effort"
        #expect(model.actionList?.actions.map(\.id) == ["effort"])
        #expect(model.handle(.enter))
        // The step stays in the menu (#904): the palette's page is untouched, the menu shows the step's rows.
        #expect(model.page?.id == NewSessionDraft.pageID)
        #expect(model.actionList?.title == "Effort" && model.fieldText.isEmpty)
        #expect(model.handle(.escape), "Esc steps back to the options")
        #expect(model.actionList?.title == "New Session")
        #expect(model.handle(.down) && model.handle(.up))
        model.fieldText = "effort"
        #expect(model.handle(.enter))
        model.fieldText = "high"
        #expect(model.actionList?.actions.first?.title == "High", "the best match first: \(model.actionList?.actions.map(\.title) ?? [])")
        #expect(model.handle(.enter))
        #expect(model.actionList == nil && model.newSession === draft)
        #expect(draft.picks.effort == "high")
        #expect(model.query.isEmpty && log.entries.isEmpty)
    }

    /// A built list page (`.pushPage`) opens as a step in the menu too; a row without actions isn't offered.
    @Test func anActionListBuiltListStepOpensInTheMenu() {
        let stub = plugin()
        let page = PalettePage(id: "made", title: "Made", content: .list([
            PaletteItem(id: "a", title: "A", section: "made", actions: [PaletteAction(id: "choose", title: "Choose", effect: .apply {})]),
            PaletteItem(id: "b", title: "B", section: "made", actions: []),
        ]))
        stub.empty = [
            PaletteItem(id: "row", title: "Row", section: Self.commands.id, actions: [
                PaletteAction(id: "go", title: "Go", effect: .pushPage { page }),
            ]),
        ]
        let model = model([stub])
        model.selectedID = "row"
        _ = model.handle(.commandK)
        #expect(model.handle(.enter))
        #expect(model.page == nil && model.actionList?.title == "Made" && model.actionList?.actions.map(\.id) == ["a"])
    }

    /// A step that isn't a list (a form) can't show in the menu: it pushes onto the palette as before.
    @Test func anActionListFormStepPushesOntoThePalette() {
        let stub = plugin()
        let form = PalettePage(id: "f", title: "F", content: .form(PaletteForm(fields: [], submitTitle: "Go") { _ in nil }))
        stub.empty = [
            PaletteItem(id: "row", title: "Row", section: Self.commands.id, actions: [
                PaletteAction(id: "open", title: "Open", effect: .push(form)),
            ]),
        ]
        let model = model([stub])
        model.selectedID = "row"
        _ = model.handle(.commandK)
        #expect(model.handle(.enter))
        #expect(model.actionList == nil && model.page?.id == "f")
    }

    /// `.pushPage` builds its page when chosen: pushed (Esc comes back), or none: the palette closes as after a run.
    @Test func aPushPageEffectPushesWhatItBuildsOrCloses() {
        let stub = plugin()
        let page = PalettePage(id: "made", title: "Made", content: .list([item("x", "Inside")]))
        stub.empty = [
            PaletteItem(id: "page", title: "Page", section: Self.commands.id, actions: [
                PaletteAction(id: "go", title: "Go", effect: .pushPage { page }),
            ]),
            PaletteItem(id: "none", title: "None", section: Self.commands.id, actions: [
                PaletteAction(id: "go", title: "Go", effect: .pushPage { nil }),
            ]),
        ]
        let model = model([stub])
        model.selectedID = "page"
        #expect(model.handle(.enter))
        #expect(model.page?.id == "made" && titles(model) == ["Inside"])
        #expect(log.entries.isEmpty)
        #expect(model.handle(.escape))
        #expect(model.page == nil)
        model.selectedID = "none"
        #expect(model.handle(.enter))
        #expect(log.entries == ["used none", "close"])
    }
}
