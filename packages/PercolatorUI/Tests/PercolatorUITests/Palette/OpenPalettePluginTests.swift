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
            ("Tab", "rectangle.inset.filled"), ("Side", "sidebar.right"), ("Bottom", "rectangle.bottomthird.inset.filled"),
            ("Auto", "rectangle.split.2x1"), ("Tab", "rectangle.inset.filled"),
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

    @Test func theRootsOpenRowEntersTheScopeWithTheChip() async {
        source.kinds = [.terminal, .diff]
        source.panels = [Self.prs]
        let model = model(scope: nil)
        #expect(await waitFor { source.panelLists.count == 1 })
        await Task.yield()
        #expect(model.rows.isEmpty, "nothing in the empty state")
        model.query = "open…"
        #expect(model.rows.first?.id == "open:scope")
        #expect(model.destinationTitle == nil && model.destinationSymbol == nil && !model.footer.cyclesDestination)
        #expect(!model.cycleDestination())
        #expect(model.handle(.enter))
        #expect(model.scope?.id == "open")
        #expect(model.destinationTitle == "Auto" && model.footer.cyclesDestination, "the footer shows ⇥ changes the place")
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
        #expect(row(auto, "kind:files")?.actions.map(\.title) == ["Open", "Open in Tab", "Open in Side", "Open in Bottom"])
        let side = model(destination: .side)
        let item = row(side, "kind:files")
        #expect(item?.actions.map(\.id) == ["open", "open-tab", "open-bottom"])
        #expect(item?.actions.map(\.title) == ["Open in Side", "Open in Tab", "Open in Bottom"])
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
        let model = model(destination: .tab)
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

    // MARK: Props

    @Test func aDefaultShowsAsItsTextAndTypedValuesKeepTheirKinds() {
        #expect(OpenPanelProps.text(of: .string("a/b")) == "a/b")
        #expect(OpenPanelProps.text(of: .number(1)) == "1")
        #expect(OpenPanelProps.text(of: .bool(true)) == "true")
        #expect(OpenPanelProps.text(of: .array([.number(1)])) == "[1]")
        #expect(OpenPanelProps.text(of: .null) == "null")
        let defaults: [String: JSONValue] = ["n": .number(1), "s": .string("x"), "b": .bool(false), "o": .null]
        let typed = OpenPanelProps.values(["n": "7", "s": "123", "b": "true", "o": "not json"], defaults: defaults)
        #expect(typed == ["n": .number(7), "s": .string("123"), "b": .bool(true), "o": .string("not json")])
        #expect(OpenPanelProps.values([:], defaults: defaults) == defaults, "an untouched form sends the defaults")
    }

    @Test func destinationsMapToRegions() {
        #expect(PaletteDestination.allCases.map(\.region) == [nil, .main, .side, .bottom])
        #expect(PaletteDestination.bottom.next == .auto)
        #expect(Set(PaletteDestination.allCases.map(\.symbol)).count == PaletteDestination.allCases.count, "each place its own symbol")
    }

    @Test func theMenusOpenTabPaletteRunsItsHostsOpener() {
        var opened = 0
        let open = OpenTabPalette { opened += 1 }
        open()
        #expect(opened == 1)
    }

    @Test func kindsMapToIOSNewTabKinds() {
        #expect(PaletteOpenKind.tasks.newTabKind == nil)
        #expect(PaletteOpenKind.allCases.compactMap(\.newTabKind) == [.terminal, .diff, .files, .browser, .simulator])
    }
}
