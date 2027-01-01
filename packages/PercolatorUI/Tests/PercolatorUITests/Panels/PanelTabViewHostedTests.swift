#if os(macOS)
import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// `PanelTabView` hosted in a window (#1419): every gallery page and every body state lays out and draws, wide (detail
/// beside) and narrow (stacked rows, detail below), with a row, tile or card selected, a card moving, sections toggled and
/// toolbar edits made. Ids and
/// structure need the app UI test (`PanelTabUITests`): in-process hosting builds no accessibility tree.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelTabViewHostedTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    static let tab = PanelTabID(host: HostID(rawValue: "h"), local: "pn")

    @MainActor final class Source: PanelTabSource {
        var view: PanelView
        init(_ view: PanelView) { self.view = view }
        var linkGeneration: Int { 0 }
        func supports(method: String) -> Bool { true }
        var reloadsPanelDetails: Bool { true }
        func session(_ id: SessionID) -> Session? { nil }
        var projects: [Project] { [] }
        func panelViews() -> AsyncStream<PanelView> { AsyncStream { _ in } }
        func panelView(session: SessionID, tab: PanelTabID) async throws -> PanelView { view }
        func setPanelState(session: SessionID, tab: PanelTabID, state: [String: JSONValue]) async throws {}
        func setPanelColumns(session: SessionID, tab: PanelTabID, table: String, columns: PanelTableColumns?) async throws {}
        func actInPanel(session: SessionID, tab: PanelTabID, input: PanelUserInput, key: String?) async throws -> PanelActed {
            throw ProtocolError(code: .unsupported, message: "Not yet")
        }
        func trustPanel(session: SessionID, panel: String, hash: String) async throws {}
        func refreshPanel(session: SessionID, tab: PanelTabID) async throws {}
        func panelImage(session: SessionID, tab: PanelTabID, url: String) async throws -> PanelImage { PanelImage(state: .failed) }
        func setPanelImageHost(session: SessionID, tab: PanelTabID, host: String, allowed: Bool) async throws {}
    }

    private func host(
        _ view: PanelView, width: CGFloat, poke: (PanelTabModel) -> Void = { _ in }, until: @escaping @MainActor (PanelTabModel) -> Bool = { _ in true }
    ) async {
        let model = PanelTabModel(key: PanelTabKey(session: Self.session, tab: Self.tab), source: Source(view))
        model.start()
        let window = TestWindow(width: width, height: 600)
        window.contentView = NSHostingView(rootView: PanelTabView(model: model, onRemove: {}).environment(\.panelGeometry, .mac))
        window.show()
        #expect(await waitUntil { model.phase != .loading })
        await runMainLoop(for: 0.1)
        poke(model)
        #expect(await waitUntil { until(model) })
        await runMainLoop(for: 0.1)
        #expect(window.contentView?.fittingSize != nil)
        window.close()
        await model.stop()
    }

    private func view(_ change: (inout PanelView) -> Void) -> PanelView {
        var view = PanelView(sessionID: Self.session, tabID: Self.tab, updatedAt: Date(timeIntervalSince1970: 1))
        change(&view)
        return view
    }

    @Observable @MainActor final class FocusRequests { var count = 0 }

    private struct Requested: View {
        let requests: FocusRequests
        let model: PanelTabModel
        var body: some View {
            PanelTabView(model: model, onRemove: {}).environment(\.panelGeometry, .mac).environment(\.surfaceFocusRequest, requests.count)
        }
    }

    /// #1502: a host's focus request gives the keys to a grid, a board, a form's first typed field; showing the panel alone doesn't.
    @Test func aFocusRequestFocusesAGridABoardAndAForm() async throws {
        var kinds: Set<String> = []
        for page in try PanelGallery.pages() {
            let tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: page.tree)
            let kind: String
            switch tree.body {
            case .grid: kind = "grid"
            case .board: kind = "board"
            case .form(let form) where PanelFormRules.firstTypedField(form) != nil: kind = "form"
            default: continue
            }
            guard kinds.insert(kind).inserted else { continue }
            let model = PanelTabModel(key: PanelTabKey(session: Self.session, tab: Self.tab), source: Source(view { $0.tree = tree }))
            model.start()
            let requests = FocusRequests()
            let window = TestWindow(width: 900, height: 600)
            window.contentView = NSHostingView(rootView: Requested(requests: requests, model: model))
            window.showKey()
            // Until the tree is in, and drawn.
            #expect(await waitUntil { model.tree != nil }, "\(kind)")
            await runMainLoop(for: 0.1)
            window.makeFirstResponder(nil)
            // Asked again until it takes them, like the host (`RegionFocusView`): SwiftUI may still think a field it focused
            // itself has them. It applies a request on the main run loop, which `waitFor` doesn't turn.
            while window.firstResponder === window, !Task.isCancelled {
                requests.count += 1
                await runMainLoop(for: 0.25)
            }
            #expect(window.firstResponder !== window, "\(kind)")
            window.close()
            await model.stop()
        }
        #expect(kinds == ["grid", "board", "form"])
    }

    /// The search field's clear button empties it and keeps the keys; Esc empties it, then leaves it; ⌘F takes the keys.
    @Test func theSearchFieldClears() async throws {
        let tree = try PanelPresentationTests.decode(
            PanelTree.self, #"{"panelAPI":1,"toolbar":[{"kind":"search","id":"q","placeholder":"Filter"}],"body":{"kind":"list","sections":[]}}"#)
        let model = PanelTabModel(key: PanelTabKey(session: Self.session, tab: Self.tab), source: Source(view { $0.tree = tree }))
        model.start()
        let window = TestWindow(width: 900, height: 600)
        window.contentView = NSHostingView(rootView: PanelTabView(model: model, onRemove: {}).environment(\.panelGeometry, .mac))
        window.showKey()
        #expect(await waitUntil { model.tree != nil })
        await runMainLoop(for: 0.1)
        func search(in view: NSView?) -> NSSearchField? {
            (view as? NSSearchField) ?? view?.subviews.lazy.compactMap { search(in: $0) }.first
        }
        let field = try #require(search(in: window.contentView))
        #expect(field.placeholderString == "Filter")
        #expect(field.frame.width >= PanelGeometry.mac.searchMinWidth && field.frame.width <= PanelGeometry.mac.searchMaxWidth)

        model.focusSearch()
        #expect(await waitUntil { field.currentEditor() != nil })
        func type() async throws {
            let editor = try #require(field.currentEditor() as? NSTextView)
            editor.insertText("test", replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(model.value(of: "q") == .string("test"))
            await runMainLoop(for: 0.1)
            #expect(field.stringValue == "test")
        }

        try await type()
        let cell = try #require(field.cell as? NSSearchFieldCell)
        let button = field.convert(cell.cancelButtonRect(forBounds: field.bounds), to: nil)
        func event(_ type: NSEvent.EventType, after: TimeInterval) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: button.midX, y: button.midY), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime + after, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
        }
        sendTrackedClick(down: try event(.leftMouseDown, after: 0), up: try event(.leftMouseUp, after: 0.05), to: window)
        await runMainLoop(for: 0.3)
        #expect(model.value(of: "q") == .string(""))
        #expect(field.stringValue.isEmpty)
        #expect(field.currentEditor() != nil, "the clear button took the keys")

        try await type()
        func escape() { field.currentEditor()?.doCommand(by: #selector(NSResponder.cancelOperation(_:))) }
        escape()
        #expect(model.value(of: "q") == .string("") && field.stringValue.isEmpty)
        #expect(field.currentEditor() != nil)
        escape()
        #expect(field.currentEditor() == nil)
        window.close()
        await model.stop()
    }

    @Test(arguments: [900.0, 360.0]) func everyGalleryPageDraws(width: Double) async throws {
        let failure = PanelRunError(message: "boom", stderr: "trace", exitCode: 2, at: Date(timeIntervalSince1970: 0))
        for page in try PanelGallery.pages() {
            let tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: page.tree)
            await host(view { $0.tree = tree; $0.error = failure }, width: width) { model in
                if let tile = model.grid?.tiles.first { model.select([tile.id]) }
                if let card = model.board?.columns.flatMap(\.cards).first(where: { model.canMove(card: $0.id) }) {
                    model.select([card.id])
                    model.moveCard(card.id, .next)
                    if let lazy = model.board?.columns.flatMap(\.cards).first(where: { $0.lazyDetail == true }) { model.select([lazy.id]) }
                }
                guard let sections = model.sections else { return }
                if let row = sections.flatMap(\.rows).first(where: { $0.detail != nil || $0.lazyDetail == true }) {
                    model.select([row.id])
                }
                for section in sections where section.collapsible == true { model.toggleCollapsed(section) }
                if let row = sections.flatMap(\.rows).first(where: { $0.check != nil }) { model.flipCheck(row) }
                model.setValue(.string("q"), for: "q", debounced: false)
            }
        }
    }

    static func markdownTree(_ text: String) throws -> PanelTree {
        let body: JSONValue = .object(["kind": .string("detail"), "title": .string("T"), "text": .string(text), "markdown": .bool(true)])
        let tree: JSONValue = .object(["panelAPI": .number(1), "body": body])
        return try PercolatorJSON.decoder().decode(PanelTree.self, from: PercolatorJSON.encoder().encode(tree))
    }

    /// #1659: a body cut at the panel's length limit still draws: an open code block, half a table, an open link.
    @Test(arguments: [
        ("Intro\n\n```swift\nlet a = 1 // cu…", "code"), ("Intro\n\n| A | B |\n| --- | --- |\n| 1 | hal…", "table"),
        ("Intro\n\n| A | B |\n| --…", "prose"), ("Intro\n\nSee [the rep…", "prose"), ("Intro\n\n<details><summary>Lo…", "prose"),
    ])
    func aCutMarkdownDetailDraws(text: String, last: String) async throws {
        let kind = switch AgentMarkdown.parse(text, imageScheme: nil).last {
        case .prose?: "prose"
        case .code?: "code"
        case .table?: "table"
        default: "other"
        }
        #expect(kind == last)
        let tree = try Self.markdownTree(text)
        await host(view { $0.tree = tree }, width: 360)
    }

    /// #1659: a link goes through the panel's daemon (this source refuses), never the system's open.
    @Test func aMarkdownLinkIsAskedOfTheDaemon() async throws {
        let tree = try Self.markdownTree("[a](https://a.example)")
        let model = PanelTabModel(key: PanelTabKey(session: Self.session, tab: Self.tab), source: Source(view { $0.tree = tree }))
        let runner = PanelActionRunner(model: model)
        runner.openLink(try #require(URL(string: "mailto:a@b.c")))
        runner.openLink(try #require(URL(string: "https://a.example")))
        #expect(await waitUntil { model.actionError == "Not yet" })
    }

    /// #1661: a few entries (My issues shows at most 30 comments) are all built at once, many as they scroll into view.
    @Test(arguments: [(30, false), (31, true)]) func aSectionOfManyEntriesIsBuiltLazily(count: Int, lazy: Bool) async throws {
        #expect(PanelListRules.buildsLazily(entries: count) == lazy)
        let entries = (0 ..< count).map { #"{"id":"e\#($0)","title":"Step \#($0)"}"# }.joined(separator: ",")
        let tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: Data(
            #"{"panelAPI":1,"body":{"kind":"detail","sections":[{"id":"s","entries":[\#(entries)]}]}}"#.utf8))
        await host(view { $0.tree = tree }, width: 360)
    }

    /// #1566: a card's detail that didn't load (Retry) and one that is an empty state with a button, beside and below.
    @Test(arguments: [900.0, 360.0]) func aCardsFailedAndEmptyDetailsDraw(width: Double) async throws {
        let tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: Data(#"""
        {"panelAPI":1,"body":{"kind":"board","columns":[{"id":"todo","title":"To do","cards":[
          {"id":"lazy","title":"Lazy","lazyDetail":true},
          {"id":"none","title":"None","detail":{"kind":"empty","title":"Nothing","action":{"title":"Clear","action":{"verb":"refresh"}}}}]}]}}
        """#.utf8))
        await host(view { $0.tree = tree }, width: width) { $0.select(["none"]) }
        await host(view { $0.tree = tree }, width: width, poke: { $0.select(["lazy"]) }, until: { $0.shownDetail(of: "lazy") == .failed("Not yet") })
    }

    /// Every control of every page marked failed (#1424): buttons, checks, tiles, cards and submits draw their mark.
    @Test func everyGalleryPageDrawsWithEveryClickFailed() async throws {
        for page in try PanelGallery.pages() {
            let tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: page.tree)
            let ids = Self.ids(in: try JSONSerialization.jsonObject(with: page.tree)) + ["empty", "detail", "header"]
            var acts: [String: PanelActState] = [:]
            for id in ids {
                let owners = ["empty", "detail"].contains(id) ? ids : []
                for key in [PanelIDs.check(id), PanelIDs.card(id), PanelIDs.form(id)] + (0..<6).map({ PanelIDs.action(id, $0) }) {
                    acts[key] = .failed("No network")
                    for owner in owners { acts[PanelIDs.actKey(key, owner: owner)] = .failed("No network") }
                }
            }
            for index in 0..<8 { acts[PanelIDs.toolbarButton(index)] = .failed("No network") }
            await host(view { $0.tree = tree; $0.acts = acts }, width: 900)
        }
    }

    private static func ids(in json: Any) -> [String] {
        switch json {
        case let object as [String: Any]:
            let own = (object["id"] as? String).map { [$0] } ?? []
            return own + object.values.flatMap { ids(in: $0) }
        case let array as [Any]:
            return array.flatMap { ids(in: $0) }
        default:
            return []
        }
    }

    /// Grid tiles (#1421) share one height whatever they hold: icon, badges, a long title and a subtitle, or none of them.
    @Test func gridTilesShareOneHeightWhateverTheyHold() async throws {
        let tiles = try PercolatorJSON.decoder().decode([PanelTile].self, from: Data(#"""
        [{"id":"full","title":"A title long enough to wrap onto a second line in a narrow tile","subtitle":"Sub",
          "icon":{"symbol":"folder","tint":"#B3122E"},"badges":[{"text":"3 waiting","role":"attention"}]},
         {"id":"bare","title":"Bare"},
         {"id":"badge","title":"Badge only","badges":[{"text":"new"}]}]
        """#.utf8))
        let model = PanelTabModel(key: PanelTabKey(session: Self.session, tab: Self.tab), source: Source(view { _ in }))
        let runner = PanelActionRunner(model: model)
        var heights: [CGFloat] = []
        for tile in tiles {
            let hosting = NSHostingView(rootView: PanelTileView(tile: tile, style: .tile, selected: false, runner: runner)
                .frame(width: 180).environment(\.panelGeometry, .mac))
            heights.append(hosting.fittingSize.height)
        }
        #expect(Set(heights).count == 1, "tile heights differ: \(heights)")
    }

    /// A toolbar picker (#1493) draws its value only: its title takes no width in the bar.
    @Test func aToolbarPickersTitleTakesNoRoom() throws {
        let model = PanelTabModel(key: PanelTabKey(session: Self.session, tab: Self.tab), source: Source(view { _ in }))
        let runner = PanelActionRunner(model: model)
        let widths = try [#""title":"State","#, #""title":"A much longer picker title","#, ""].map { title in
            let items = try PanelPresentationTests.decode([PanelToolbarItem].self, #"""
            [{"kind":"picker","id":"state",\#(title)"value":"open","options":[{"value":"open","title":"Open"}]}]
            """#)
            return NSHostingView(rootView: PanelToolbarView(items: items, runner: runner, selectedRows: nil)
                .environment(\.panelGeometry, .mac)).fittingSize.width
        }
        #expect(Set(widths).count == 1, "the title takes room: \(widths)")
    }

    /// A spacer (#1494) moves what follows it to the trailing edge and takes no room of its own; a toolbar with one draws
    /// wide and narrow.
    @Test func aSpacerPushesWhatFollowsToTheTrailingEdge() async throws {
        let model = PanelTabModel(key: PanelTabKey(session: Self.session, tab: Self.tab), source: Source(view { _ in }))
        let runner = PanelActionRunner(model: model)
        let toggle = #"{"kind":"toggle","id":"t","title":"Mine","symbol":"person","value":true}"#
        func bar(_ json: String) throws -> NSHostingView<some View> {
            let items = try PanelPresentationTests.decode([PanelToolbarItem].self, json)
            return NSHostingView(rootView: PanelToolbarView(items: items, runner: runner, selectedRows: nil)
                .environment(\.panelGeometry, .mac))
        }
        #expect(try bar("[\(toggle)]").fittingSize == bar(#"[{"kind":"spacer"},\#(toggle),{"kind":"spacer"}]"#).fittingSize)
        let plain = try await inkStart(bar("[\(toggle)]"), width: 600)
        let pushed = try await inkStart(bar(#"[{"kind":"spacer"},\#(toggle)]"#), width: 600)
        #expect(plain < 100 && pushed > 400, "ink starts at \(plain) and \(pushed)")
        let tree = try PanelPresentationTests.decode(PanelTree.self, #"""
        {"panelAPI":1,"toolbar":[{"kind":"segmented","id":"s","options":[{"value":"a","title":"A"},{"value":"b","title":"B"}]},
          {"kind":"spacer"},\#(toggle),{"kind":"search","id":"q"},
          {"kind":"button","title":"New","style":"primary","action":{"verb":"callback","id":"n"}}],"body":{"kind":"loading"}}
        """#)
        for width in [900.0, 220.0] { await host(view { $0.tree = tree }, width: width) }
    }

    /// The leftmost x where `view`, hosted `width` wide, draws anything.
    private func inkStart(_ view: NSView, width: CGFloat) async throws -> Int { try await ink(view, width: width).start }

    /// The leftmost and rightmost x where `view`, hosted `width` wide, draws anything.
    private func ink(_ view: NSView, width: CGFloat) async throws -> (start: Int, end: Int) {
        let window = TestWindow(width: width, height: 60)
        view.frame = NSRect(x: 0, y: 0, width: width, height: 60)
        window.contentView = view
        window.show()
        await runMainLoop(for: 0.1)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        window.close()
        let drawn = (0..<rep.pixelsWide).filter { x in
            (0..<rep.pixelsHigh).contains { y in (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.1 }
        }
        let first = try #require(drawn.first), last = try #require(drawn.last)
        return (first * Int(width) / rep.pixelsWide, (last + 1) * Int(width) / rep.pixelsWide)
    }

    /// #1656: the source and filter menus draw at every width, and a long source title is cut rather than pushed out of the bar.
    @Test func sourceAndFilterMenusDrawWideAndNarrow() async throws {
        let model = PanelTabModel(key: PanelTabKey(session: Self.session, tab: Self.tab), source: Source(view { _ in }))
        let runner = PanelActionRunner(model: model)
        let title = String(repeating: "Roadmap ", count: 12)
        let items = try PanelPresentationTests.decode([PanelToolbarItem].self, #"""
        [{"kind":"picker","id":"source","title":"Show","value":"v","prominent":true,"options":[{"value":"v","title":"\#(title)","section":"S","shortTitle":"N"}]},
         {"kind":"spacer"},
         {"kind":"menu","id":"f","title":"Filter","symbol":"line.3.horizontal.decrease.circle","items":[
           {"kind":"toggle","id":"t","title":"T","value":true,"default":false},{"kind":"button","title":"B","action":{"verb":"refresh"}}]},
         {"kind":"menu","id":"g","title":"Tools","items":[]},{"kind":"search","id":"q"}]
        """#)
        for geometry in [PanelGeometry.mac, .touch] {
            for width in [1200.0, 420, 300] {
                let bar = NSHostingView(rootView: PanelToolbarView(items: items, runner: runner, selectedRows: nil).environment(\.panelGeometry, geometry))
                let ink = try await ink(bar, width: width)
                #expect(ink.start < 40 && ink.end <= Int(width) && ink.end > Int(width) / 2, "\(width): \(ink)")
            }
        }
        for index in [0, 2] {
            let entry = NSHostingView(rootView: PanelToolbarMenuEntry(item: items[index], index: index, selectedRows: nil, runner: runner))
            #expect(entry.fittingSize.height > 0)
        }
    }

    /// What the menus list, drawn outside a menu (which builds its content only when open): headings add to a picker's options, and
    /// Clear Filters shows only for a menu with a default; the iPhone's button widens by its count.
    @Test func menuContentsDrawHeadingsAndClearFiltersOnlyWithADefault() throws {
        let model = PanelTabModel(key: PanelTabKey(session: Self.session, tab: Self.tab), source: Source(view { _ in }))
        let runner = PanelActionRunner(model: model)
        func height(_ view: some View) -> CGFloat { NSHostingView(rootView: VStack { view }.frame(width: 300)).fittingSize.height }
        func options(_ section: String) throws -> CGFloat {
            let choice = try PanelPresentationTests.decode(PanelChoice.self, #"""
            {"id":"p","value":"a","options":[{"value":"a","title":"A"\#(section)},{"value":"b","title":"B","symbol":"star"\#(section)}]}
            """#)
            return height(PanelOptionList(choice: choice, model: model))
        }
        #expect(try options(#","section":"S","shortTitle":"s""#) > options(""))
        // Listed in a menu without a title, its options show in place, never under a nameless submenu.
        let entries = try [#""title":"P","#, "", #""title":"","#].map { title in
            let item = try PanelPresentationTests.decode(PanelToolbarItem.self, #"""
            {"kind":"picker","id":"p",\#(title)"options":[{"value":"a","title":"A","section":"S"},{"value":"b","title":"B","section":"S"},{"value":"c","title":"C","section":"S"}]}
            """#)
            return height(PanelToolbarMenuEntry(item: item, index: 0, selectedRows: nil, runner: runner))
        }
        #expect(entries[1] == entries[2] && entries[1] > entries[0], "heights: \(entries)")
        func menu(_ state: String) throws -> PanelToolbarMenu {
            try PanelPresentationTests.decode(PanelToolbarMenu.self, #"""
            {"id":"m","title":"M","symbol":"star","items":[{"kind":"toggle","id":"t","title":"T"\#(state)},{"kind":"button","title":"B","action":{"verb":"refresh"}}]}
            """#)
        }
        func content(_ menu: PanelToolbarMenu) -> CGFloat { height(PanelToolbarMenuContent(menu: menu, selectedRows: nil, runner: runner)) }
        let on = try menu(#","value":true,"default":false"#), off = try menu(#","value":false,"default":false"#)
        #expect(try content(on) > content(menu("")))
        func width(_ menu: PanelToolbarMenu) -> CGFloat {
            NSHostingView(rootView: PanelPaneBarMenuButton(menu: menu, selectedRows: nil, runner: runner)).fittingSize.width
        }
        #expect(width(on) > width(off) && width(off) >= PaneBarMetrics.control)
    }

    /// In a `…` menu (#1493) a titled picker is one submenu; an untitled one (a submenu without a name) lists its options.
    @Test func aMenuEntryPickerIsASubmenuOnlyWithATitle() throws {
        let model = PanelTabModel(key: PanelTabKey(session: Self.session, tab: Self.tab), source: Source(view { _ in }))
        let runner = PanelActionRunner(model: model)
        let heights = try [#""title":"State","#, #""title":"","#, ""].map { title in
            let items = try PanelPresentationTests.decode([PanelToolbarItem].self, #"""
            [{"kind":"picker","id":"state",\#(title)"value":"open","options":[{"value":"open","title":"Open","symbol":"circle"},
              {"value":"closed","title":"Closed"},{"value":"all","title":"All"},{"value":"mine","title":"Mine"}]}]
            """#)
            return NSHostingView(rootView: PanelToolbarMenuEntry(item: items[0], index: 0, selectedRows: nil, runner: runner)
                .frame(width: 300)).fittingSize.height
        }
        #expect(heights[1] == heights[2] && heights[1] > heights[0] * 2, "heights: \(heights)")
    }

    /// A form (#1420) with symbols, an unknown field and set dates draws submitting, and a button's form draws in a sheet.
    @Test func aFormDrawsSubmittingAndInASheet() async throws {
        let tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: Data(#"""
        {"panelAPI":1,"toolbar":[{"kind":"button","id":"new","title":"New",
           "form":{"id":"s","fields":[{"kind":"text","id":"t","label":"T"}],"submit":{"title":"Go","action":{"verb":"refresh"}}}}],
         "body":{"kind":"form","id":"f","fields":[
           {"kind":"segmented","id":"k","label":"K","value":"a","options":[{"value":"a","title":"A","symbol":"star"}]},
           {"kind":"date","id":"d","label":"D","value":"2026-12-16"},
           {"kind":"date","id":"w","label":"W","value":"2026-12-16T09:30:00Z","time":true,"required":true},
           {"kind":"slider","id":"x","label":"X"}],
          "submit":{"title":"Save","symbol":"checkmark","action":{"verb":"refresh"}}}}
        """#.utf8))
        await host(view { $0.tree = tree }, width: 700) { model in
            guard case .form(let form)? = model.tree?.body, case .button(let button)? = model.tree?.toolbar?.first else { return }
            model.submit(form)
            model.run(button, id: "panel-toolbar-new", rows: nil)
        }
    }

    /// #1422: with touch sizes and the navigation-bar chrome (iOS), every gallery page draws narrow (a selected row's
    /// detail pushed in the list's place, then Back) and wide (beside), and the pane bar it publishes draws too.
    @Test(arguments: [402.0, 900.0]) func everyGalleryPageDrawsWithTouchChrome(width: Double) async throws {
        for page in try PanelGallery.pages() {
            let tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: page.tree)
            let model = PanelTabModel(key: PanelTabKey(session: Self.session, tab: Self.tab), source: Source(view { $0.tree = tree }))
            model.start()
            var bar: PaneBarContent?
            let window = TestWindow(width: width, height: 600)
            window.contentView = NSHostingView(rootView: PanelTabView(model: model, onRemove: {}, chrome: .navigationBar)
                .environment(\.panelGeometry, .touch)
                .onPreferenceChange(PaneBarKey.self) { bar = $0 })
            window.show()
            await runMainLoop(for: 0.1)
            if let row = model.sections?.flatMap(\.rows).first(where: { PanelListRules.hasDetail($0) }) { model.select([row.id]) }
            if let card = model.board?.columns.flatMap(\.cards).first(where: { PanelBoardRules.hasDetail(card: $0) }) { model.select([card.id]) }
            await runMainLoop(for: 0.1)
            #expect(bar != nil, "\(page.id): no pane bar published")
            if let bar {
                let barWindow = TestWindow(width: 200, height: 60)
                barWindow.contentView = NSHostingView(rootView: bar.view)
                barWindow.show()
                await runMainLoop(for: 0.05)
                barWindow.close()
            }
            model.select([])
            await runMainLoop(for: 0.05)
            window.close()
            await model.stop()
        }
    }

    /// #1422: Select starts edit mode from an empty selection; Done (or acting on the selection) ends it and clears it.
    @Test func selectingStartsEmptyAndEndsCleared() {
        let model = PanelTabModel(key: PanelTabKey(session: Self.session, tab: Self.tab), source: Source(view { _ in }))
        let runner = PanelActionRunner(model: model)
        model.select(["a"])
        runner.startSelecting()
        #expect(runner.selecting && model.selection.isEmpty)
        model.select(["a", "b"])
        runner.endSelecting()
        #expect(!runner.selecting && model.selection.isEmpty)
    }

    @Test func everyBodyStateDraws() async throws {
        let failure = PanelRunError(message: "boom", stderr: "trace", exitCode: 2, at: Date(timeIntervalSince1970: 0))
        await host(view { $0.updatedAt = nil }, width: 600)
        await host(view { $0.approval = PanelApproval(panel: "prs", path: "/p", hash: "h", changed: true) }, width: 600)
        await host(view { $0.approval = PanelApproval(panel: "prs", path: "/p", hash: "h") }, width: 600)
        await host(view { $0.approval = PanelApproval(panel: "prs", path: "/p", hash: "h", capabilities: ["terminal.run", "teleport"]) }, width: 600)
        await host(view { $0.approval = PanelApproval(panel: "prs", path: "/p", hash: "h", capabilities: []) }, width: 600)
        await host(view { $0.problem = .notFound; $0.error = failure }, width: 600)
        await host(view { $0.problem = .needsNewer; $0.error = failure }, width: 600)
        await host(view { $0.error = failure }, width: 600)
    }

    /// An idle toolbar reserves nothing at its trailing edge (#1539): a lone primary button has no more room after it than
    /// before it, and as little in a wide bar and a narrow one.
    @Test func thePrimaryButtonEndsAtTheTrailingPadding() async throws {
        let model = PanelTabModel(key: PanelTabKey(session: Self.session, tab: Self.tab), source: Source(view { _ in }))
        let primary = #"{"kind":"button","title":"New","style":"primary","action":{"verb":"callback","id":"n"}}"#
        func bar(_ json: String) throws -> NSHostingView<some View> {
            let items = try PanelPresentationTests.decode([PanelToolbarItem].self, json)
            return NSHostingView(rootView: PanelToolbarView(items: items, runner: PanelActionRunner(model: model), selectedRows: nil)
                .environment(\.panelGeometry, .mac))
        }
        let alone = try bar("[\(primary)]")
        let width = alone.fittingSize.width.rounded(.up)
        let drawn = try await ink(alone, width: width)
        let gap = Int(width) - drawn.end
        #expect(gap <= drawn.start + 1, "\(gap) pt after the button, \(drawn.start) before it")
        for width in [600, 160] {
            let end = try await ink(bar(#"[{"kind":"toggle","id":"t","title":"Mine","symbol":"person"},\#(primary)]"#), width: CGFloat(width)).end
            #expect(abs(width - end - gap) <= 1, "\(width - end) pt free at \(width), \(gap) alone")
        }
    }

    /// The icon and the spinner in its place (#1539) take the same room, and both draw.
    @Test(arguments: ["rectangle.stack", "doc", "arrow.triangle.pull"]) func theSpinnerTakesTheIconsRoom(symbol: String) async throws {
        func icon(_ loading: Bool) -> NSHostingView<some View> {
            NSHostingView(rootView: TabLoadingIcon(isLoading: loading, color: .red) { Image(systemName: symbol) })
        }
        #expect(icon(true).fittingSize == icon(false).fittingSize)
        let view = icon(true)
        let window = TestWindow(width: 40, height: 40)
        window.contentView = view
        window.show()
        await runMainLoop(for: 0.1)
        func spins(_ view: NSView) -> Bool { view is GlyphSpinnerNSView || view.subviews.contains(where: spins) }
        #expect(spins(view))
        #expect(!spins(icon(false)))
        window.close()
    }
}
#endif
