import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorUI

/// The pure rules a panel renderer draws from (#1419; spec `docs/internals/panels.md`).
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelPresentationTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    static let tab = PanelTabID(host: HostID(rawValue: "h"), local: "pn")

    static func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    static func tree() throws -> PanelTree { try decode(PanelTree.self, #"{"panelAPI":1,"body":{"kind":"loading"}}"#) }

    @Test func theBodyStateFollowsPhaseApprovalProblemTreeAndError() throws {
        let error = PanelRunError(message: "boom", at: Date(timeIntervalSince1970: 0))
        let tree = try Self.tree()
        func view(_ change: (inout PanelView) -> Void) -> PanelView {
            var view = PanelView(sessionID: Self.session, tabID: Self.tab)
            change(&view)
            return view
        }
        #expect(PanelBodyState.of(phase: .loading, view: nil) == .loading)
        #expect(PanelBodyState.of(phase: .unavailable("gone"), view: view { $0.tree = tree }) == .unavailable("gone"))
        let approval = PanelApproval(panel: "p", path: "/p", hash: "h")
        #expect(PanelBodyState.of(phase: .live, view: view { $0.approval = approval; $0.tree = tree }) == .approval(approval))
        #expect(PanelBodyState.of(phase: .live, view: view { $0.problem = .notFound; $0.error = error; $0.tree = tree })
            == .problem(.notFound, message: "boom"))
        #expect(PanelBodyState.of(phase: .live, view: view { $0.tree = tree; $0.error = error }) == .tree(tree, banner: error))
        #expect(PanelBodyState.of(phase: .live, view: view { $0.error = error }) == .failed(error))
        #expect(PanelBodyState.of(phase: .live, view: view { $0.running = true }) == .loading)
    }

    @Test func shortRelativeDatesStepThroughUnits() {
        let now = Date(timeIntervalSince1970: 400 * 86_400)
        func ago(_ seconds: TimeInterval) -> String? {
            PanelText.shortRelative(now.addingTimeInterval(-seconds).formatted(.iso8601), now: now)
        }
        #expect(ago(10) == "now")
        #expect(ago(5 * 60) == "5 m")
        #expect(ago(2 * 3600) == "2 h")
        #expect(ago(3 * 86_400) == "3 d")
        #expect(ago(15 * 86_400) == "2 w")
        #expect(ago(100 * 86_400) == "3 mo")
        #expect(ago(399 * 86_400) == "1 y")
        #expect(PanelText.shortRelative("yesterday", now: now) == nil)
        #expect(PanelText.shortRelative(now.addingTimeInterval(3600).formatted(.iso8601), now: now) == "now")
    }

    @Test func aRowReadsAsOneLabelInDrawnOrder() throws {
        let row = try Self.decode(PanelRow.self, #"""
        {"id":"r","title":"Fix crash","subtitle":"#12","badges":[{"text":"bug"},{"text":"p1","role":"error"}],
         "accessories":[{"kind":"count","value":3,"symbol":"bubble.left"},{"kind":"symbol","symbol":"lock","label":"Locked"},
         {"kind":"progress","value":0.5},{"kind":"progress"},{"kind":"wobble"}]}
        """#)
        let label = PanelText.rowLabel(row, now: Date())
        #expect(label.hasPrefix("Fix crash, #12, bug, p1, 3, Locked, 50"))
        #expect(label.hasSuffix(", In progress"))
    }

    @Test func toolbarFoldsFromTheEndKeepingSearchAndPrimaryLast() throws {
        let items = try Self.decode([PanelToolbarItem].self, #"""
        [{"kind":"search","id":"q"},{"kind":"segmented","id":"s","options":[{"value":"a","title":"A"}]},
         {"kind":"button","title":"New","style":"primary","action":{"verb":"refresh"}},
         {"kind":"toggle","id":"t","title":"T"},{"kind":"button","title":"Other","action":{"verb":"refresh"}}]
        """#)
        #expect(PanelToolbarFold.foldOrder(items) == [4, 3, 1, 2, 0])
        let split = PanelToolbarFold.split(items, folding: 3)
        #expect(split.shown == [0, 2] && split.menu == [1, 3, 4])
        #expect(PanelToolbarFold.split(items, folding: 0).menu.isEmpty)
        // It draws in the panel unless empty or (iPhone) all in the navigation bar.
        #expect(PanelToolbarFold.draws(items: items, compactInline: nil) && PanelToolbarFold.draws(items: items, compactInline: [0]))
        #expect(!PanelToolbarFold.draws(items: items, compactInline: []))
        #expect(!PanelToolbarFold.draws(items: [], compactInline: nil) && !PanelToolbarFold.draws(items: nil, compactInline: nil))
        #expect(PanelToolbarFold.split(items, folding: 99).shown.isEmpty)
        #expect(PanelToolbarFold.isPrimary(items[2]) && !PanelToolbarFold.isPrimary(items[4]))
    }

    /// A spacer (#1494) sends what follows it to the trailing edge; only the first counts; it never folds.
    @Test func aSpacerSplitsTheBarAndNeverFolds() throws {
        let items = try Self.decode([PanelToolbarItem].self, #"""
        [{"kind":"segmented","id":"s","options":[{"value":"a","title":"A"}]},
         {"kind":"spacer"},
         {"kind":"picker","id":"p","options":[{"value":"a","title":"A"}]},
         {"kind":"spacer"},
         {"kind":"search","id":"q"},
         {"kind":"button","title":"New","style":"primary","action":{"verb":"refresh"}}]
        """#)
        #expect(PanelToolbarFold.foldOrder(items) == [2, 0, 5, 4])
        let wide = PanelToolbarFold.layout(items, folding: 0)
        #expect(wide == PanelToolbarLayout(leading: [0], trailing: [2, 4], menu: [], primary: [5]))
        let narrow = PanelToolbarFold.layout(items, folding: 2)
        #expect(narrow == PanelToolbarLayout(leading: [], trailing: [4], menu: [0, 2], primary: [5]))
        let folded = PanelToolbarFold.layout(items, folding: 99)
        #expect(folded == PanelToolbarLayout(leading: [], trailing: [], menu: [0, 2, 4, 5], primary: []))
        // A primary button before the spacer still draws last; no spacer = everything leading.
        let plain = try Self.decode([PanelToolbarItem].self, #"""
        [{"kind":"button","title":"New","style":"primary","action":{"verb":"refresh"}},{"kind":"search","id":"q"}]
        """#)
        #expect(PanelToolbarFold.layout(plain, folding: 0) == PanelToolbarLayout(leading: [1], trailing: [], menu: [], primary: [0]))
        #expect(PanelToolbarFold.layout([.spacer], folding: 0) == PanelToolbarLayout(leading: [], trailing: [], menu: [], primary: []))
        // iPhone ignores it.
        #expect(PanelToolbarFold.compact(items) == PanelCompactToolbar(inline: [0], search: 4, primary: 5, menu: [2]))
    }

    private static let sourceBar = #"""
        [{"kind":"picker","id":"source","prominent":true,"options":[{"value":"a","title":"A"}]},
         {"kind":"spacer"},
         {"kind":"menu","id":"m","title":"Filter","symbol":"star","items":[]},
         {"kind":"toggle","id":"t","title":"T"},
         {"kind":"search","id":"q"}]
        """#

    /// #1656: menus and toggles fold first, then a prominent picker cuts its title, and only then search and it fold.
    @Test func aProminentPickerTruncatesBeforeItOrTheSearchFolds() throws {
        let items = try Self.decode([PanelToolbarItem].self, Self.sourceBar)
        #expect(PanelToolbarFold.foldOrder(items) == [3, 2, 4, 0])
        let steps = PanelToolbarFold.steps(items)
        #expect(steps.map(\.folded) == [0, 1, 2, 2, 3, 4])
        #expect(steps.map(\.isTight) == [false, false, false, true, true, true])
        #expect(PanelToolbarFold.layout(items, folding: 2) == PanelToolbarLayout(leading: [0], trailing: [4], menu: [2, 3], primary: []))
        // Without one every fold is as before.
        let plain = Array(items.dropFirst())
        #expect(PanelToolbarFold.steps(plain) == (0...3).map { PanelToolbarFold.Step(folded: $0, isTight: false) })
        #expect(PanelToolbarFold.steps([]).count == 1)
    }

    /// On iPhone a prominent picker stays in the panel and the first menu with a symbol has the bar's button beside ⋯.
    @Test func aCompactToolbarKeepsTheSourceInThePanelAndTheFilterInTheBar() throws {
        let items = try Self.decode([PanelToolbarItem].self, Self.sourceBar)
        #expect(PanelToolbarFold.compact(items) == PanelCompactToolbar(inline: [0], search: 4, primary: nil, filter: 2, menu: [3]))
        let menus = try Self.decode([PanelToolbarItem].self, #"""
        [{"kind":"menu","id":"a","title":"A","items":[]},{"kind":"menu","id":"b","title":"B","symbol":"star","items":[]},
         {"kind":"menu","id":"c","title":"C","symbol":"star","items":[]}]
        """#)
        #expect(PanelToolbarFold.compact(menus) == PanelCompactToolbar(inline: [], search: nil, primary: nil, filter: 1, menu: [0, 2]))
    }

    @Test func optionsGroupByHeadingAndAMenuSplitsItsFiltersFromTheRest() throws {
        let options = [PanelOption(value: "a", title: "A", section: "X"), PanelOption(value: "b", title: "B", section: "X"),
                       PanelOption(value: "c", title: "C"), PanelOption(value: "d", title: "D", section: "X")]
        let sections = PanelToolbarFold.optionSections(options)
        #expect(sections.map(\.title) == ["X", nil, "X"] && sections.map { $0.options.map(\.value) } == [["a", "b"], ["c"], ["d"]])
        #expect(Set(sections.map(\.id)).count == 3 && PanelToolbarFold.optionSections([]).isEmpty)
        let menu = try Self.decode(PanelToolbarMenu.self, #"""
        {"id":"m","title":"M","items":[{"kind":"picker","id":"p","default":"a","options":[]},{"kind":"search","id":"q"},
         {"kind":"toggle","id":"t","title":"T","default":false},{"kind":"picker","id":"s","options":[]},{"kind":"button","title":"B","action":{"verb":"refresh"}}]}
        """#)
        #expect(PanelToolbarFold.menuSections(menu) == [[0, 2], [3, 4]])
        #expect(PanelText.menuTitle("Filter", active: 0) == "Filter" && PanelText.menuTitle("Filter", active: 2) == "Filter (2)")
        #expect([0, 1, 2].map(PanelText.activeFilters) == ["", "1 filter active", "2 filters active"])
    }

    @Test func idsComeFromNodeIdsAndToolbarButtonsWithoutOneByPosition() throws {
        let buttons = try Self.decode([PanelAction].self, #"[{"id":"new","title":"N","action":{"verb":"refresh"}},{"title":"R","action":{"verb":"refresh"}}]"#)
        #expect(PanelIDs.toolbarItem(buttons[0], at: 0) == "panel-toolbar-new")
        #expect(PanelIDs.toolbarItem(buttons[1], at: 3) == "panel-toolbar-button-3")
        #expect(PanelIDs.toolbarItem(buttons[0], at: 0, menu: "m") == "panel-toolbar-new")
        #expect(PanelIDs.toolbarItem(buttons[1], at: 3, menu: "m") == "panel-toolbar-m-button-3")
        #expect(PanelIDs.action("r1", 2) == "panel-action-r1-2")
        #expect(PanelIDs.detailAction(0) == "panel-action-detail-0")
        #expect(PanelIDs.detailAction(0, summary: true) == "panel-action-header-0")
    }

    @Test func aDetailsActionsActOnItsOneRowAndAHeadersOnNone() {
        #expect(PanelListRules.detailActionRows(selection: ["r1"], summary: false) == ["r1"])
        #expect(PanelListRules.detailActionRows(selection: ["r1", "r2"], summary: false) == nil)
        #expect(PanelListRules.detailActionRows(selection: ["r1"], summary: true) == nil)
    }

    @Test func listRulesPickTheDetailRowFirstActionAndDestructiveOne() throws {
        let sections = try Self.decode([PanelSection].self, #"""
        [{"id":"a","collapsible":true,"collapsed":true,"rows":[{"id":"1","title":"One"}]},
         {"id":"b","rows":[{"id":"2","title":"Two","actions":[{"title":"Off","disabled":true,"action":{"verb":"refresh"}},
           {"title":"Open","action":{"verb":"refresh"}},{"title":"Delete","style":"destructive","action":{"verb":"refresh"}}]},
           {"id":"3","title":"Three","disabled":true,"actions":[{"title":"Open","action":{"verb":"refresh"}}]}]}]
        """#)
        let rows = PanelListRules.visibleRows(sections) { $0.collapsed == true }
        #expect(rows.map(\.id) == ["2", "3"])
        #expect(PanelListRules.detailRow(selection: ["2"], in: rows)?.id == "2")
        #expect(PanelListRules.detailRow(selection: ["2", "3"], in: rows) == nil)
        #expect(PanelListRules.primaryAction(of: rows[0])?.index == 1)
        #expect(PanelListRules.destructiveAction(of: rows[0])?.index == 2)
        #expect(PanelListRules.primaryAction(of: rows[1]) == nil)
    }

    /// #1488: a multi-selection's context menu still reaches each row's actions, in drawn order.
    @Test func theContextMenuOffersEverySelectedRowThatHasActions() throws {
        let rows = try Self.decode([PanelRow].self, #"""
            [{"id":"a","title":"A","actions":[{"title":"Open","action":{"verb":"refresh"}}]},
             {"id":"b","title":"B"},
             {"id":"c","title":"C","disabled":true,"actions":[{"title":"Open","action":{"verb":"refresh"}}]},
             {"id":"d","title":"D","actions":[{"title":"Open","action":{"verb":"refresh"}}]}]
            """#)
        #expect(PanelListRules.menuRows(["d", "c", "b", "a"], in: rows).map(\.id) == ["a", "d"])
        #expect(PanelListRules.menuRows(["d"], in: rows).map(\.id) == ["d"])
        #expect(PanelListRules.menuRows(["c", "gone"], in: rows).isEmpty)
        #expect(PanelListRules.menuRows([], in: rows).isEmpty)
        // Nested rows (#1436) too, while drawn.
        let nested = try Self.decode([PanelSection].self, #"""
            [{"id":"s","rows":[{"id":"run","title":"Run","children":[
              {"id":"job","title":"Job","actions":[{"title":"Open","action":{"verb":"refresh"}}]}]}]}]
            """#)
        let open = PanelListRules.visibleRows(nested, isCollapsed: { _ in false }, isRowCollapsed: { _ in false })
        #expect(PanelListRules.menuRows(["run", "job"], in: open).map(\.id) == ["job"])
        let shut = PanelListRules.visibleRows(nested, isCollapsed: { _ in false }, isRowCollapsed: { _ in true })
        #expect(PanelListRules.menuRows(["job"], in: shut).isEmpty)
    }

    @Test func rowsStackWhenNarrowOrWithABodyAndTheDateLeadsTheFirstLine() throws {
        let plain = try Self.decode(PanelRow.self, #"{"id":"r","title":"T"}"#)
        let withBody = try Self.decode(PanelRow.self, #"{"id":"r","title":"T","body":"text"}"#)
        #expect(PanelRowRoom(width: 800, geometry: .mac).layout(of: plain, depth: 0) == .inline)
        #expect(PanelRowRoom(width: 300, geometry: .mac).layout(of: plain, depth: 0) == .stacked)
        #expect(PanelRowRoom(width: 800, geometry: .mac).layout(of: withBody, depth: 0) == .stacked)
        let split = PanelListRules.stackedAccessories([.text("a"), .date("2026-01-01T00:00:00Z"), .count(1, symbol: nil)])
        #expect(split.date == .date("2026-01-01T00:00:00Z") && split.rest == [.text("a"), .count(1, symbol: nil)])
        #expect(PanelListRules.stackedAccessories([.text("a")]).date == nil)
    }

    /// #1587: wide, beside a list and over a board; narrow, a covering card on the Mac and a sheet on touch.
    @Test func theDetailsPlaceFollowsWidthContentAndPlatform() {
        func placement(_ width: CGFloat, board: Bool, expanded: Bool = false, _ geometry: PanelGeometry) -> PanelDetailPlacement {
            PanelListRules.detailPlacement(
                wide: PanelListRules.isWide(width, board: board, geometry: geometry), board: board, expanded: expanded, geometry: geometry)
        }
        #expect(placement(900, board: false, .mac) == .split)
        #expect(placement(899, board: false, .mac) == .covering)
        #expect(placement(720, board: true, .mac) == .trailing)
        #expect(placement(720, board: true, expanded: true, .mac) == .covering)
        #expect(placement(900, board: false, expanded: true, .mac) == .split)
        #expect(placement(700, board: false, .touch) == .split)
        #expect(placement(700, board: true, .touch) == .trailing)
        #expect(placement(719, board: true, .mac) == .covering)
        #expect(placement(699, board: false, .touch) == .sheet)
        for board in [false, true] {
            #expect(placement(402, board: board, .touch) == .sheet)
            #expect(placement(402, board: board, expanded: true, .touch) == .sheet)
        }
        // An iPhone on its side: wide, but its board still pages.
        #expect(PanelListRules.detailPlacement(wide: true, board: true, pages: true, geometry: .touch) == .sheet)
    }

    /// #1587: 40% of the width, within what a row reads well at.
    @Test func aSplitListTakesFortyPercentWithinItsLimits() {
        #expect(PanelGeometry.mac.splitListWidth(in: 1000) == 400)
        #expect(PanelGeometry.mac.splitListWidth(in: 900) == 360)
        #expect(PanelGeometry.touch.splitListWidth(in: 700) == 320)
        #expect(PanelGeometry.mac.splitListWidth(in: 2000) == 480)
    }

    /// #1587: a list none of whose rows has a detail keeps its full width.
    @Test func onlyAListWithADetailKeepsRoomForOne() throws {
        func keeps(_ rows: String) throws -> Bool {
            PanelListRules.keepsDetailRoom(try Self.decode(PanelList.self, #"{"sections":[{"id":"e","rows":[]},{"id":"s","rows":[\#(rows)]}]}"#))
        }
        #expect(try !keeps(#"{"id":"a","title":"A"},{"id":"b","title":"B","lazyDetail":false}"#))
        #expect(try keeps(#"{"id":"a","title":"A"},{"id":"b","title":"B","lazyDetail":true}"#))
        #expect(try keeps(#"{"id":"a","title":"A","children":[{"id":"b","title":"B","detail":{"kind":"loading"}}]}"#))
    }

    /// #1422 (spec "Click and tap"): a tap on a row with a detail (inline or lazy) shows it; one
    /// without runs its first enabled action (touch has no double-click), else beside it only selects. A disabled row
    /// does nothing.
    @Test func aTouchTapPushesADetailRunsTheFirstActionOrSelects() throws {
        let open = #"{"title":"Open","action":{"verb":"refresh"}}"#
        let off = #"{"title":"Off","disabled":true,"action":{"verb":"refresh"}}"#
        let withDetail = try Self.decode(PanelRow.self, #"{"id":"a","title":"A","actions":[\#(open)],"detail":{"kind":"loading"}}"#)
        let lazy = try Self.decode(PanelRow.self, #"{"id":"b","title":"B","lazyDetail":true}"#)
        let actionOnly = try Self.decode(PanelRow.self, #"{"id":"c","title":"C","actions":[\#(off),\#(open)]}"#)
        let bare = try Self.decode(PanelRow.self, #"{"id":"d","title":"D"}"#)
        let disabled = try Self.decode(PanelRow.self, #"{"id":"e","title":"E","disabled":true,"detail":{"kind":"loading"}}"#)
        #expect(PanelListRules.tap(on: withDetail, placement: .sheet) == .select)
        #expect(PanelListRules.tap(on: lazy, placement: .sheet) == .select)
        #expect(PanelListRules.tap(on: actionOnly, placement: .sheet) == .run(index: 1))
        #expect(PanelListRules.tap(on: bare, placement: .sheet) == .none)
        #expect(PanelListRules.tap(on: disabled, placement: .sheet) == .none)
        #expect(PanelListRules.tap(on: withDetail, placement: .split) == .select)
        #expect(PanelListRules.tap(on: actionOnly, placement: .split) == .run(index: 1))
        #expect(PanelListRules.tap(on: bare, placement: .split) == .select)
        #expect(PanelListRules.tap(on: disabled, placement: .split) == .none)
    }

    /// #1422 (spec "Toolbar", iPhone): segmented stays in the panel, the first search is the navigation bar's, the first
    /// primary button the bar's trailing button, everything else (a second search or primary too) the ⋯ menu; an
    /// unknown item stays in the panel as its placeholder.
    @Test func aCompactToolbarSplitsIntoPanelSearchPrimaryAndMenu() throws {
        let items = try Self.decode([PanelToolbarItem].self, #"""
            [{"kind":"segmented","id":"state","options":[{"value":"open","title":"Open"}]},
             {"kind":"button","title":"New","style":"primary","action":{"verb":"refresh"}},
             {"kind":"search","id":"q"},
             {"kind":"picker","id":"sort","title":"Sort","options":[{"value":"new","title":"Newest"}]},
             {"kind":"toggle","id":"mine","title":"Mine"},
             {"kind":"button","title":"Sync","action":{"verb":"refresh"}},
             {"kind":"search","id":"q2"},
             {"kind":"button","title":"Other","style":"primary","action":{"verb":"refresh"}},
             {"kind":"sparkline","id":"s"}]
            """#)
        let compact = PanelToolbarFold.compact(items)
        #expect(compact.inline == [0, 8])
        #expect(compact.search == 2)
        #expect(compact.primary == 1)
        #expect(compact.menu == [3, 4, 5, 6, 7])
        #expect(PanelToolbarFold.compact([]) == PanelCompactToolbar(inline: [], search: nil, primary: nil, menu: []))
    }

    @Test func multiSelectionCountsInToolbarTitlesAndTheTabBadgeCapsAt99() {
        #expect(PanelText.toolbarTitle("Close", selected: 3, multi: true) == "Close 3")
        #expect(PanelText.toolbarTitle("Close", selected: 0, multi: true) == "Close")
        #expect(PanelText.toolbarTitle("Close", selected: 3, multi: false) == "Close")
        #expect(PanelTabBadge.text(PanelBadge(text: "150")) == "99+")
        #expect(PanelTabBadge.text(PanelBadge(text: "99")) == "99")
        #expect(PanelTabBadge.text(PanelBadge(text: "new")) == "new")
        #expect(PanelText.overflowHelp([PanelBadge(text: "a"), PanelBadge(text: "b"), PanelBadge(text: "c")], shown: 1) == "b, c")
    }

    /// Every gallery page draws as a tree; every row reads its title first; every toolbar folds each item exactly once.
    @Test func everyGalleryPageDrawsThroughThePresentationRules() throws {
        for page in try PanelGallery.pages() {
            let tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: page.tree)
            var view = PanelView(sessionID: Self.session, tabID: Self.tab)
            view.tree = tree
            #expect(PanelBodyState.of(phase: .live, view: view) == .tree(tree, banner: nil), "\(page.id)")
            if let items = tree.toolbar {
                #expect(PanelToolbarFold.foldOrder(items).sorted() == items.indices.filter { items[$0] != .spacer }, "\(page.id)")
            }
            guard case .list(let list) = tree.body else { continue }
            for row in list.sections.flatMap(\.rows) {
                #expect(PanelText.rowLabel(row, now: Date()).hasPrefix(row.title), "\(page.id) \(row.id)")
            }
        }
    }
}
