import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1428: the palette's Open… — the host's built-in tabs and the session's panels, the destination chip ⇥ cycles, a
/// panel's props asked on a form, refusals.
@MainActor @Suite(.timeLimit(.minutes(1))) struct OpenPalettePluginTests {
    static let session = SessionID(host: PaletteFixtures.localID, local: "s")
    static let issue = PanelInfo(name: "issue", title: "Issue", symbol: "number", source: .host, folder: "/p/issue", props: ["issue": .number(1), "repo": .string("a/b")])
    static let prs = PanelInfo(name: "prs", title: "PR queue", source: .project, folder: "/w/prs", needsApproval: true)
    static let myIssues = PanelInfo(name: "my-issues", title: "My issues", source: .host, folder: "/p/my-issues")
    static let broken = PanelInfo(name: "broken", source: .host, folder: "/p/broken", error: "bad json")

    let source = FakePaletteSource()
    let actions = FakePaletteActions()

    /// The kinds and panels; New Agent has its own tests.
    init() { actions.capabilities = .all.subtracting(.agents) }

    func model(session: SessionID? = OpenPalettePluginTests.session, destination: PaletteDestination = .auto, scope: String? = "open") -> PaletteModel {
        let plugin = OpenPalettePlugin(source: source, actions: actions)
        let context = PaletteContext(windowHost: .local, hosts: PaletteFixtures.hosts, session: session, destination: destination)
        return PaletteModel(plugins: [plugin], context: context, clock: ManualClock(), scope: scope)
    }

    func row(_ model: PaletteModel, _ suffix: String) -> PaletteItem? {
        model.rows.first { $0.id == "open:local:\(suffix)" }?.item
    }

    @Test func itListsTheHostsKindsThenTheSessionsPanelsLeavingOutABrokenOne() async {
        source.kinds = [.terminal, .diff, .tasks]
        source.panels = [Self.broken, Self.issue, Self.prs]
        let model = model()
        #expect(model.rows.map(\.item.title) == ["Terminal", "Diff", "Background Tasks"], "kinds show before panels load")
        #expect(await waitFor { model.rows.count == 5 })
        #expect(model.rows.map(\.item.title) == ["Terminal", "Diff", "Background Tasks", "Issue", "PR queue"])
        #expect(source.panelLists == ["\(Self.session) on local"])
        #expect(row(model, "panel:prs")?.subtitle == "Panel · Needs approval")
        #expect(row(model, "panel:issue")?.subtitle == "Panel")
        #expect(row(model, "panel:issue")?.symbol == "number")
        #expect(row(model, "panel:prs")?.symbol == "square.grid.2x2", "a panel without a symbol gets the panels' one")
    }

    /// #1454: first, so ⌘T ↵ adds one; its page is pushed in this palette with the chip's place.
    @Test func newAgentComesFirstAndOpensWhereTheChipSays() throws {
        actions.capabilities = .all
        source.kinds = [.terminal]
        let model = model()
        #expect(model.rows.map(\.item.title) == ["New Agent", "Terminal"])
        for region in [LayoutRegion?.none, .main, .side, .bottom] {
            guard case .pushPage(let make)? = try #require(row(model, "agent")).actions.first?.effect else { return #expect(Bool(false), "no page") }
            _ = make()
            #expect(actions.log.last == "new-agent \(region?.rawValue ?? "auto") \(Self.session) local")
            model.handle(.tab)
        }
    }

    /// #1383: the shown project's, a session's or its workspace's, last; also by a root query.
    @Test func setUpProjectComesLastForTheShownProject() async {
        source.kinds = [.terminal]
        actions.canSetUp = true
        #expect(model().rows.map(\.item.title) == ["Terminal"], "no project known")
        var project = PaletteFixtures.project("p", name: "App")
        source.projects[.local] = [project]
        source.sessions[.local] = [PaletteFixtures.session("s", name: "S", project: "p")]
        #expect(model().rows.map(\.item.title) == ["Terminal", "Set Up Project…"])
        source.sessions[.local] = []
        project.workspaceSessionID = Self.session
        source.projects[.local] = [project]
        let root = model(scope: nil)
        root.query = "set up"
        #expect(root.rows.first?.id == "open:local:set-up")
        #expect(root.handle(.enter))
        #expect(actions.log == ["set-up mac:p local"])
        actions.canSetUp = false
        #expect(model().rows.map(\.item.title) == ["Terminal"])
    }

    @Test func aFailedListOrNoSessionOffersNoPanels() async {
        source.kinds = [.terminal]
        source.panels = nil
        let failed = model()
        #expect(await waitFor { source.panelLists.count == 1 })
        await Task.yield()
        #expect(failed.rows.map(\.item.title) == ["Terminal"])
        let none = model(session: nil)
        #expect(none.rows.isEmpty)
        #expect(source.panelLists.count == 1, "no session: nothing asked")
    }

    @Test func theQueryFiltersByTitleAndPanelName() async {
        source.kinds = [.terminal, .files]
        source.panels = [Self.issue]
        let model = model()
        #expect(await waitFor { model.rows.count == 3 })
        model.query = "issue"
        #expect(model.rows.map(\.id) == ["open:local:panel:issue"])
        model.query = "fil"
        #expect(model.rows.map(\.id) == ["open:local:kind:files"])
    }

    @Test func tabCyclesTheDestinationChipAndTheRowOpensThere() {
        source.kinds = [.terminal]
        let model = model()
        #expect(model.destinationTitle == "Auto")
        #expect(model.destinationSymbol == "rectangle.split.2x1")
        let selected = model.selectedID
        let expected: [(String, String)] = [
            ("Main", "rectangle.inset.filled"), ("Side", "sidebar.right"), ("Bottom", "rectangle.bottomthird.inset.filled"),
            ("Main", "rectangle.inset.filled"),
        ]
        for (title, symbol) in expected {
            #expect(model.handle(.tab))
            #expect(model.destinationTitle == title)
            #expect(model.destinationSymbol == symbol, "the chip's symbol follows ⇥")
        }
        #expect(model.selectedID == selected, "cycling keeps the selection")
        #expect(model.scope?.id == "open", "⇥ never leaves the scope")
        #expect(model.handle(.enter))
        #expect(actions.log == ["open-kind terminal main \(Self.session) local"])
    }

    @Test func autoOpensWithoutARegionAndAPresetDestinationIsKept() {
        source.kinds = [.diff]
        let auto = model()
        auto.handle(.enter)
        let bottom = model(destination: .bottom)
        #expect(bottom.destinationTitle == "Bottom")
        bottom.handle(.enter)
        #expect(actions.log == ["open-kind diff auto \(Self.session) local", "open-kind diff bottom \(Self.session) local"])
    }

    /// A region's + (#1509) aims Open… at that region: its destination round-trips through `region`.
    @Test func aRegionsDestinationIsTheChipThatOpensThere() {
        #expect(PaletteDestination(region: .main) == .main)
        #expect(PaletteDestination(region: .side) == .side)
        #expect(PaletteDestination(region: .bottom) == .bottom)
        for region in LayoutRegion.allCases {
            #expect(PaletteDestination(region: region).region == region)
        }
    }

    @Test func theRootsOpenRowEntersTheScopeWithTheChip() async {
        source.kinds = [.terminal, .diff]
        source.panels = [Self.prs]
        let model = model(scope: nil)
        #expect(await waitFor { source.panelLists.count == 1 })
        await Task.yield()
        #expect(model.rows.isEmpty, "nothing in the empty state")
        model.query = "open…"
        #expect(model.rows.first?.id == "open:scope")
        #expect(model.destinationTitle == nil && model.destinationSymbol == nil)
        #expect(!model.cycleDestination())
        #expect(model.handle(.enter))
        #expect(model.scope?.id == "open")
        #expect(model.destinationTitle == "Auto", "the chip shows")
        #expect(model.rows.map(\.item.title) == ["Terminal", "Diff", "PR queue"])
        #expect(model.handle(.escape))
        #expect(model.scope == nil && model.destinationTitle == nil)
    }

    /// #1484: a root query finds the tabs and panels too, opening in Auto; the empty root still lists none of them.
    @Test func aRootQueryFindsTabsAndPanelsOpeningInAuto() async {
        source.kinds = [.terminal, .diff]
        source.panels = [Self.myIssues, Self.prs]
        let model = model(scope: nil)
        #expect(await waitFor { source.panelLists.count == 1 })
        await Task.yield()
        #expect(model.rows.isEmpty, "the empty root lists no tab or panel")
        model.query = "my issues"
        #expect(model.rows.first?.id == "open:local:panel:my-issues")
        model.query = "diff"
        #expect(model.rows.first?.id == "open:local:kind:diff")
        #expect(Set(model.rows.map(\.id)).count == model.rows.count, "no duplicate rows")
        #expect(model.destinationTitle == nil, "no chip at the root")
        #expect(model.handle(.enter))
        #expect(actions.log == ["open-kind diff auto \(Self.session) local"])
    }

    @Test func aRootMatchOnAPanelWithPropsAsksForThem() async {
        source.panels = [Self.issue]
        let model = model(scope: nil)
        #expect(await waitFor { source.panelLists.count == 1 })
        await Task.yield()
        model.query = "issue"
        #expect(model.rows.first?.id == "open:local:panel:issue")
        model.handle(.enter)
        #expect(model.form?.fields.map(\.id) == ["issue", "repo"])
        #expect(model.handle(.enter))
        #expect(await waitFor { actions.openedProps.count == 1 })
        #expect(actions.log == ["open-panel issue auto \(Self.session) local"])
    }

    @Test func leavingTheScopeResetsTheDestination() {
        source.kinds = [.diff]
        let model = model()
        model.handle(.tab)
        model.handle(.tab)
        #expect(model.destinationTitle == "Side")
        #expect(model.handle(.backspaceOnEmpty))
        #expect(model.scope == nil && model.destinationTitle == nil)
        model.query = "open"
        #expect(model.handle(.enter), "the root's Open… row")
        #expect(model.destinationTitle == "Auto")
        model.handle(.enter)
        #expect(actions.log == ["open-kind diff auto \(Self.session) local"])
    }

    @Test func eachRowListsEveryPlaceWithTheChipsFirst() {
        source.kinds = [.files]
        let auto = model()
        #expect(row(auto, "kind:files")?.actions.map(\.title) == ["Open", "Open in Main", "Open in Side", "Open in Bottom"])
        let side = model(destination: .side)
        let item = row(side, "kind:files")
        #expect(item?.actions.map(\.id) == ["open", "open-main", "open-bottom"])
        #expect(item?.actions.map(\.title) == ["Open in Side", "Open in Main", "Open in Bottom"])
        guard let item, let bottom = item.actions.last else { return }
        side.perform(bottom, of: item)
        #expect(actions.log == ["open-kind files bottom \(Self.session) local"], "⌘K's place wins over the chip")
    }

    @Test func aPanelWithoutPropsOpensAndARefusalShowsAsTheAppsError() async {
        source.panels = [Self.prs]
        actions.panelRefusal = "Too many panel tabs"
        let model = model(destination: .side)
        #expect(await waitFor { model.rows.count == 1 })
        #expect(model.handle(.enter))
        #expect(await waitFor { actions.log.count == 2 })
        #expect(actions.log == ["open-panel prs side \(Self.session) local", "error Too many panel tabs"])
        #expect(actions.openedProps == [nil])
    }

    @Test func aPanelWithPropsAsksForThemPrefilledAndSendsThemTyped() async {
        source.panels = [Self.issue]
        let model = model(destination: .main)
        #expect(await waitFor { model.rows.count == 1 })
        model.handle(.enter)
        #expect(model.form?.fields.map(\.id) == ["issue", "repo"])
        #expect(model.formValues == ["issue": "1", "repo": "a/b"])
        #expect(model.breadcrumb == ["Open…", "Issue"])
        #expect(model.destinationTitle == nil, "no chip on the form")
        model.formValues["issue"] = "42"
        #expect(model.handle(.enter))
        #expect(await waitFor { actions.openedProps.count == 1 })
        #expect(actions.openedProps == [["issue": .number(42), "repo": .string("a/b")]])
        #expect(actions.log == ["open-panel issue main \(Self.session) local"])
    }

    @Test func aRefusedFormStaysWithTheErrorInline() async {
        source.panels = [Self.issue]
        actions.panelRefusal = "No panel issue"
        var closed = false
        let model = model()
        model.onClose = { closed = true }
        #expect(await waitFor { model.rows.count == 1 })
        model.handle(.enter)
        model.handle(.enter)
        #expect(await waitFor { model.formError == "No panel issue" })
        #expect(!closed)
        #expect(!actions.log.contains { $0.hasPrefix("error") }, "a form's refusal shows inline only")
    }

    @Test func panelsLoadedAfterCloseDontRebuild() async {
        source.kinds = [.terminal]
        source.panels = [Self.prs]
        let model = model()
        model.close()
        await Task.yield()
        #expect(model.rows.map(\.item.title) == ["Terminal"])
    }

    // MARK: Landing

    func show(_ layout: SessionLayout, panelTabs: [PanelTab]? = nil) {
        var session = PaletteFixtures.session("s", name: "S", project: "p")
        session.layout = layout
        session.panelTabs = panelTabs
        source.sessions[.local] = [session]
    }

    @Test func theLandingFollowsTheSelectedRowAndTab() {
        source.kinds = [.terminal, .diff, .browser]
        show(SessionLayout(main: [.browser(BrowserTabID(host: PaletteFixtures.localID))]))
        let model = model()
        #expect(model.landing == PaletteLanding(region: .bottom, isPicked: false), "Auto: a terminal's usual place")
        model.handle(.down)
        #expect(model.landing == PaletteLanding(region: .side, isPicked: false))
        model.handle(.down)
        #expect(model.landing == PaletteLanding(region: .main, isPicked: false), "beside its siblings")
        for region in [LayoutRegion.main, .side, .bottom] {
            model.handle(.tab)
            #expect(model.landing == PaletteLanding(region: region, isPicked: true))
        }
    }

    /// An open tab is shown where it is, so that is what the preview marks.
    @Test func anOpenTabsLandingIsItsOwnRegionWhateverTheChipSays() {
        let agent = AgentID(host: PaletteFixtures.localID, local: "a-s")
        source.kinds = [.diff, .tasks]
        source.tasksAgent = agent
        show(SessionLayout(bottom: [.tasks(agent)], side: [.diff]))
        let model = model(destination: .main)
        #expect(model.landing?.region == .side)
        model.handle(.down)
        #expect(model.landing?.region == .bottom)
    }

    @Test func theLandingFollowsALayoutChangedWhileThePaletteIsUp() {
        source.kinds = [.diff]
        show(SessionLayout())
        let model = model(destination: .bottom)
        #expect(model.landing?.region == .bottom)
        show(SessionLayout(side: [.diff]))
        #expect(model.landing?.region == .side, "opened there meanwhile")
    }

    @Test func aPanelsLandingIsItsOpenTabElseItsSiblingsPlace() async {
        source.panels = [Self.prs, Self.issue]
        let tab = PanelTab(id: PanelTabID(host: PaletteFixtures.localID), panel: "prs", props: nil)
        show(SessionLayout(side: [.panel(tab.id)]), panelTabs: [tab])
        let model = model(destination: .bottom)
        #expect(await waitFor { model.rows.count == 2 })
        #expect(model.landing?.region == .side, "already open")
        model.handle(.down)
        #expect(model.landing?.region == .bottom, "one asking for props opens a new tab")
        #expect(model.handle(.enter))
        #expect(model.form != nil && model.landing == nil, "no preview on a page")
    }

    @Test func theActionListPreviewsItsSelectedPlace() {
        source.kinds = [.files]
        show(SessionLayout())
        let model = model()
        model.handle(.commandK)
        #expect(model.landing?.region == .side)
        model.handle(.down)
        #expect(model.landing?.region == .main, "Open in Main")
    }

    @Test func thereIsNoLandingOutsideOpenNorForAnUnknownSession() {
        source.kinds = [.diff]
        #expect(model().landing == nil, "no layout to read")
        show(SessionLayout())
        let root = model(scope: nil)
        root.query = "diff"
        #expect(root.selectedRow != nil && root.landing == nil)
    }

    // MARK: Props

    /// #1486: only asked props are on the form, edited as their kinds, prefilled with the values in force; the tab keeps those.
    @Test func onlyAskedPropsAreOnTheFormWithTheValuesInForce() async {
        var panel = PanelInfo(name: "prs", title: "PRs", source: .host, folder: "/p/prs")
        panel.propFields = [
            PanelProp(name: "drafts", defaultValue: .bool(false), kind: .toggle, ask: true),
            PanelProp(name: "limit", defaultValue: .number(10), ask: true, label: "Limit", help: "How many"),
            PanelProp(name: "note", defaultValue: .string("n"), kind: .textarea, ask: true),
            PanelProp(name: "silent", defaultValue: .string("s")),
            PanelProp(
                name: "state", defaultValue: .string("open"), kind: .picker, ask: true,
                options: [PanelOption(value: "open", title: "Open"), PanelOption(value: "all", title: "All")]),
        ]
        panel.props = ["drafts": .bool(true), "limit": .number(5), "note": .string("n"), "state": .string("all")]
        source.panels = [panel]
        let model = model()
        #expect(await waitFor { model.rows.count == 1 })
        model.handle(.enter)
        let fields = model.form?.fields ?? []
        #expect(fields.map(\.id) == ["drafts", "limit", "note", "state"])
        #expect(fields.map(\.kind) == [
            .toggle, .text, .textarea, .menu([.init(id: "open", title: "Open"), .init(id: "all", title: "All")]),
        ])
        #expect(fields.map(\.label) == ["drafts", "Limit", "note", "state"] && fields.map(\.help) == [nil, "How many", nil, nil])
        #expect(model.formValues == ["drafts": "true", "limit": "5", "note": "n", "state": "all"])
        #expect(model.formFocus == "limit", "a switch or menu takes no focus")

        model.formValues["limit"] = "many"
        #expect(model.formValidation.problems == ["limit": "Enter a number."] && !model.formValidation.canSubmit)
        model.handle(.enter)
        #expect(actions.log.isEmpty, "a value of the wrong type isn't sent")
        model.formValues["limit"] = "7"
        model.handle(.enter)
        #expect(await waitFor { actions.openedProps.count == 1 })
        #expect(actions.openedProps == [["drafts": .bool(true), "limit": .number(7), "note": .string("n"), "state": .string("all")]])
    }

    @Test func anUntouchedFieldKeepsItsExactValue() {
        let any = PanelProp(name: "x", defaultValue: .null, ask: true)
        #expect(OpenPanelProps.values(["x": "null"], of: [any], shown: [:]) == ["x": .null])
        #expect(OpenPanelProps.values(["x": "123"], of: [any], shown: ["x": .string("123")]) == ["x": .string("123")])
        #expect(OpenPanelProps.values(["x": "124"], of: [any], shown: ["x": .string("123")]) == ["x": .number(124)])
        #expect(OpenPanelProps.values([:], of: [any], shown: ["x": .bool(true)]) == ["x": .bool(true)])
    }

    @Test func aPanelWithOnlySilentPropsOpensAtOnce() async {
        var panel = PanelInfo(name: "prs", source: .host, folder: "/p/prs")
        panel.propFields = [PanelProp(name: "note", defaultValue: .string("n"), kind: .textarea)]
        source.panels = [panel]
        let model = model()
        #expect(await waitFor { model.rows.count == 1 })
        model.handle(.enter)
        #expect(await waitFor { actions.openedProps.count == 1 })
        #expect(actions.openedProps == [nil] && model.form == nil)
    }

    @Test func destinationsMapToRegions() {
        #expect(PaletteDestination.allCases.map(\.region) == [nil, .main, .side, .bottom])
        #expect(PaletteDestination.allCases.map(\.next) == [.main, .side, .bottom, .main], "⇥ never goes back to Auto")
        #expect(Set(PaletteDestination.allCases.map(\.symbol)).count == PaletteDestination.allCases.count, "each place its own symbol")
    }

    @Test func theMenusOpenTabPaletteRunsItsHostsOpener() {
        var opened: [PaletteDestination] = []
        let open = OpenTabPalette { opened.append($0) }
        open()
        open(.side)
        #expect(opened == [.auto, .side], "the toolbar's + aims at Auto, a region's at its region")
    }

    @Test func paletteProjectIconsAnswerPerHostAndNoneKnowsNoCache() {
        let studio = HostRef.remote("h-1"), other = HostRef.remote("h-2")
        let cache = ProjectIconCache { _, _ in ProjectIconImage(data: Data(), type: "png", token: "t") }
        let icons = PaletteProjectIcons { $0 == studio ? cache : nil }
        #expect(icons(studio) === cache)
        #expect(icons(other) == nil)
        #expect(PaletteProjectIcons.none(studio) == nil)
    }

    @Test func kindsMapToIOSNewTabKinds() {
        #expect(PaletteOpenKind.tasks.newTabKind == nil)
        #expect(PaletteOpenKind.allCases.compactMap(\.newTabKind) == [.terminal, .diff, .files, .browser, .simulator])
    }
}
