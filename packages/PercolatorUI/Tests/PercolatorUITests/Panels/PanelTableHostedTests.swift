#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// A table in a window (#1567): the columns scroll sideways as one while the title stays, and the rows' scroller stays in the pane.
@MainActor @Suite(.serialized, .timeLimit(.minutes(2))) struct PanelTableHostedTests {
    private typealias Marks = PanelActMarksTests

    private struct Rig {
        let model: PanelTabModel
        let window: TestWindow
        let host: NSView
        /// The rows' scroll view, and the columns' around it.
        let rows: NSScrollView
        let columns: NSScrollView
    }

    private static func scrollViews(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews) }

    static func gallery(_ id: String) throws -> PanelTree {
        try PercolatorJSON.decoder().decode(PanelTree.self, from: #require(try PanelGallery.pages().first { $0.id == id }).tree)
    }

    private func rig(_ tree: PanelTree, width: CGFloat, height: CGFloat = 320, scheme: ColorScheme = .light) async throws -> Rig {
        var view = PanelView(sessionID: Marks.session, tabID: Marks.tab)
        view.tree = tree
        let model = PanelTabModel(key: PanelTabKey(session: Marks.session, tab: Marks.tab), source: Marks.Source(view))
        model.start()
        #expect(await waitUntil { model.view != nil })
        let window = TestWindow(width: width, height: height)
        let host = NSHostingView(rootView: PanelTabView(model: model, onRemove: nil).environment(\.panelGeometry, .mac)
            .background(.background)
            .environment(\.panelNow, Date(timeIntervalSince1970: 1_800_000_000)))
        host.sizingOptions = []
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = host
        window.show()
        var rows: NSScrollView?
        #expect(await waitUntil {
            rows = Self.scrollViews(host).first { $0.documentView is NSTableView }
            return (rows?.documentView as? NSTableView)?.numberOfRows ?? 0 > 0
        })
        await runMainLoop(for: 0.5)
        let found = try #require(rows)
        return Rig(model: model, window: window, host: host, rows: found, columns: try #require(found.enclosingScrollView))
    }

    private func close(_ rig: Rig) async {
        rig.window.close()
        await rig.model.stop()
    }

    private func save(_ rig: Rig, _ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["PERCOLATOR_TABLE_SHOTS"] else { return }
        let image = try #require(rig.host.bitmapImageRepForCachingDisplay(in: rig.host.bounds))
        rig.host.cacheDisplay(in: rig.host.bounds, to: image)
        try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
    }

    private func scroll(_ rig: Rig, to x: CGFloat) async {
        rig.columns.contentView.scroll(to: NSPoint(x: x, y: 0))
        rig.columns.reflectScrolledClipView(rig.columns.contentView)
        await runMainLoop(for: 0.3)
    }

    @Test func aWidePaneShowsEveryColumnAndANarrowOneScrollsThem() async throws {
        let wide = try await rig(Self.gallery("table"), width: 1100)
        #expect(wide.columns.documentView?.frame.width == 1100, "the title takes what is left")
        try save(wide, "wide")
        await close(wide)
        let narrow = try await rig(Self.gallery("table"), width: 520)
        let whole = try #require(narrow.columns.documentView?.frame.width)
        #expect(whole > 800)
        #expect(narrow.rows.scrollerInsets.right == whole - 520)
        try save(narrow, "narrow")
        await scroll(narrow, to: 180)
        #expect(narrow.rows.scrollerInsets.right == whole - 520 - 180)
        try save(narrow, "narrow-scrolled")
        narrow.model.select(["i1414"])
        await runMainLoop(for: 0.3)
        try save(narrow, "narrow-selected")
        await close(narrow)
        let dark = try await rig(Self.gallery("table"), width: 900, scheme: .dark)
        dark.model.select(["i1677"])
        await runMainLoop(for: 0.6)
        try save(dark, "detail-dark")
        await close(dark)
        let header = try await rig(Self.gallery("table-header"), width: 700)
        try save(header, "header")
        await close(header)
    }

    /// What is on screen from `x` on, `width` wide, as its layers have it: `cacheDisplay` would lay the rows out first, and hide that a
    /// scroll didn't.
    private func shown(_ rig: Rig, x: CGFloat, width: CGFloat) throws -> [UInt8] {
        let height = Int(rig.host.bounds.height), columns = Int(width)
        var bytes = [UInt8](repeating: 0, count: columns * height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(
                data: buffer.baseAddress, width: columns, height: height, bitsPerComponent: 8, bytesPerRow: columns * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.translateBy(x: -x, y: 0)
            try #require(rig.host.layer).render(in: context)
        }
        return bytes
    }

    /// The titles, headings and groups stay as they are while the columns scroll (#1567).
    @Test func theTitlesStayWhileTheColumnsScroll() async throws {
        let rig = try await rig(Self.gallery("table"), width: 520)
        // From the pane's edge, where the lines between rows don't reach, to the title column's end, without the last title's fade-out into the
        // first column.
        let title = try shown(rig, x: 0, width: 216), columns = try shown(rig, x: 260, width: 240)
        #expect(Set(title).count > 10, "nothing drew")
        for x in [60.0, 180, 0] {
            await scroll(rig, to: x)
            try save(rig, "line-\(Int(x))")
            #expect(try shown(rig, x: 0, width: 216) == title, "scrolled by \(x)")
            #expect(try (shown(rig, x: 260, width: 240) == columns) == (x == 0))
        }
        await close(rig)
    }

    /// A header taller than the pane scrolls by itself; the rows keep their part.
    @Test func aTallHeaderLeavesRoomForTheRows() async throws {
        let fields = (0 ..< 30).map { #"{"label":"L\#($0)","value":"V"}"# }.joined(separator: ",")
        let tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: Data(#"""
            {"panelAPI":1,"body":{"kind":"table","id":"t","columns":[{"id":"a","title":"A"}],"header":[{"kind":"detail","title":"H","fields":[\#(fields)]}],
             "sections":[{"id":"s","rows":[{"id":"r","title":"R"}]}]}}
            """#.utf8))
        let rig = try await rig(tree, width: 700)
        #expect(rig.rows.frame.height > 120)
        #expect(Self.scrollViews(rig.host).contains { $0 !== rig.columns && $0 !== rig.rows && ($0.documentView?.frame.height ?? 0) > $0.frame.height })
        await close(rig)
    }

    /// Rows that come into view, or are drawn anew, while the columns are scrolled keep their lines off the pane's edge too.
    @Test func linesOfRowsThatComeIntoViewStartWithTheTitles() async throws {
        let sections = (0 ..< 20).map { section in
            let rows = (0 ..< 5).map { #"{"id":"\#(section)-\#($0)","title":"Row \#($0)","cells":{"a":{"value":{"kind":"text","value":"A"}}}}"# }
            return #"{"id":"\#(section)","title":"Group \#(section)","collapsible":true,"rows":[\#(rows.joined(separator: ","))]}"#
        }
        let columns = ["a", "b", "c"].map { #"{"id":"\#($0)","title":"\#($0)","width":"large"}"# }.joined(separator: ",")
        let tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: Data(
            #"{"panelAPI":1,"body":{"kind":"table","id":"t","columns":[\#(columns)],"sections":[\#(sections.joined(separator: ","))]}}"#.utf8))
        let rig = try await rig(tree, width: 520)
        func down(_ y: CGFloat) async {
            rig.rows.contentView.scroll(to: NSPoint(x: 0, y: y))
            rig.rows.reflectScrolledClipView(rig.rows.contentView)
            await runMainLoop(for: 0.3)
        }
        // Left of the rows' content, from under the floating header (another may be pushing it): how many colours there are.
        let height = Int(rig.host.bounds.height), top = Int(rig.host.convert(rig.rows.bounds, from: rig.rows).minY) + 60
        func colours(x: CGFloat) throws -> Int {
            let bytes = try shown(rig, x: x, width: 12)
            // The picture's first line is the pane's last.
            return Set((top ..< height - 4).flatMap { y in
                (0 ..< 12).map { x in
                    let at = ((height - 1 - y) * 12 + x) * 4
                    return bytes[at ..< at + 4].map { Int($0) }
                }
            }).count
        }
        await scroll(rig, to: 120)
        for y in [900.0, 2400, 300, 0] {
            await down(y)
            #expect(try colours(x: 2) == 1, "a line reaches the edge, down by \(y)")
            #expect(try colours(x: 20) > 1, "nothing drew")
        }
        rig.model.table.map { $0.list.sections.dropFirst().prefix(3).forEach(rig.model.toggleCollapsed) }
        await runMainLoop(for: 0.6)
        #expect(try colours(x: 2) == 1, "folded while scrolled")
        // Back at the start no line stays cut, on a row view drawn again later either.
        await down(900)
        await scroll(rig, to: 0)
        for y in [0.0, 600, 1500, 0] {
            await down(y)
            var cut = 0
            (rig.rows.documentView as? NSTableView)?.enumerateAvailableRowViews { row, _ in cut += row.subviews.filter { $0.layer?.mask != nil }.count }
            #expect(cut == 0, "down by \(y)")
        }
        await close(rig)
    }

    /// A detail beside the table leaves it the rest of the pane: every column scrolls into sight there.
    @Test func aFloatingDetailCoversNoColumnForGood() async throws {
        let rig = try await rig(Self.gallery("table"), width: 1100)
        rig.model.select(["i1677"])
        await runMainLoop(for: 0.6)
        let left = 1100 - PanelGeometry.mac.trailingDetailWidth(in: 1100) - 2 * PanelGeometry.mac.floatingDetailInset
        #expect(rig.columns.frame.width == left)
        let whole = try #require(rig.columns.documentView?.frame.width)
        #expect(whole > left && rig.rows.scrollerInsets.right == whole - left)
        try save(rig, "detail")
        await scroll(rig, to: whole - left)
        try save(rig, "detail-end")
        rig.model.select([])
        await runMainLoop(for: 0.6)
        #expect(rig.columns.frame.width == 1100 && rig.columns.documentView?.frame.width == 1100)
        await close(rig)
    }

    /// The columns are as wide as before in a pane resized while they scroll, which lays none of the rows out again.
    @Test func theRowsScrollerFollowsThePanesEdge() async throws {
        let rig = try await rig(Self.gallery("table"), width: 600)
        let whole = try #require(rig.columns.documentView?.frame.width)
        for width: CGFloat in [500, 560] {
            rig.window.setContentSize(NSSize(width: width, height: 320))
            await runMainLoop(for: 0.3)
            #expect(rig.rows.scrollerInsets.right == whole - width)
        }
        await close(rig)
    }

    private func table(sticky: Int) throws -> PanelTree {
        var tree = try Self.gallery("table")
        guard case .table(var table) = tree.body else { throw CancellationError() }
        table.sticky = sticky
        tree.body = .table(table)
        return tree
    }

    /// The panel says how many columns stay: none, or the first after the title's too.
    @Test func asManyColumnsStayAsThePanelSays() async throws {
        let none = try await rig(table(sticky: 0), width: 520)
        let before = try shown(none, x: 16, width: 200)
        await scroll(none, to: 60)
        #expect(try shown(none, x: 16, width: 200) != before)
        await close(none)
        let two = try await rig(table(sticky: 2), width: 640)
        let held = try shown(two, x: 16, width: 290), rest = try shown(two, x: 380, width: 240)
        try save(two, "two")
        await scroll(two, to: 120)
        try save(two, "two-scrolled")
        #expect(try shown(two, x: 16, width: 290) == held)
        #expect(try shown(two, x: 380, width: 240) != rest)
        await close(two)
        // No room for both beside others: the title alone.
        let narrow = try await rig(table(sticky: 2), width: 400)
        let title = try shown(narrow, x: 16, width: 200), first = try shown(narrow, x: 250, width: 100)
        await scroll(narrow, to: 60)
        #expect(try shown(narrow, x: 16, width: 200) == title)
        #expect(try shown(narrow, x: 250, width: 100) != first)
        await close(narrow)
    }

    /// The person's title width stays when the pane has more room, and is scrolled past in one with less.
    @Test func aTitleAsWideAsThePersonMadeIt() async throws {
        let rig = try await rig(Self.gallery("table"), width: 1100)
        rig.model.setColumns(PanelTableColumns(widths: ["title": 500]))
        await runMainLoop(for: 0.3)
        let whole = try #require(rig.columns.documentView?.frame.width)
        #expect(whole > 1100)
        try save(rig, "title-wide")
        let title = try shown(rig, x: 16, width: 470)
        await scroll(rig, to: whole - 1100)
        #expect(try shown(rig, x: 16, width: 470) == title)
        await scroll(rig, to: 0)
        rig.model.setColumns(PanelTableColumns(widths: ["title": 120]))
        await runMainLoop(for: 0.3)
        #expect(rig.columns.documentView?.frame.width == 1100, "room is left after the last column")
        try save(rig, "title-slim")
        await close(rig)
    }

    /// CGEvent phases: scroll 1 began, 2 changed, 4 ended; momentum 1 began, 2 continues, 3 ended.
    private func wheel(_ rig: Rig, dx: Int32, dy: Int32 = 0, phase: Int64 = 0, momentum: Int64 = 0) throws -> NSEvent {
        let cg = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0))
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        return try #require(NSEvent(cgEvent: cg))
    }

    /// A whole sideways gesture over the rows is the columns' scroll view's: one handed on by the rows' has no momentum. Only who takes it:
    /// AppKit moves nothing for events no trackpad sent.
    @Test func aSidewaysGestureOverTheRowsIsTheColumns() async throws {
        let rig = try await rig(Self.gallery("table"), width: 520)
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        let probe = try #require(all(rig.host).lazy.compactMap { $0 as? PanelTableScroller.ProbeView }.first)
        let middle = rig.rows.convert(NSPoint(x: 100, y: 60), to: nil)
        func over(_ event: NSEvent) -> Bool { probe.take(event, at: middle) }
        #expect(over(try wheel(rig, dx: -10, phase: 1)))
        #expect(over(try wheel(rig, dx: -30, dy: -40, phase: 2)), "it keeps the gesture")
        #expect(over(try wheel(rig, dx: 0, phase: 4)))
        for step in 0 ..< 6 { #expect(over(try wheel(rig, dx: -20, momentum: step == 0 ? 1 : 2))) }
        #expect(over(try wheel(rig, dx: 0, momentum: 3)))
        #expect(!over(try wheel(rig, dx: -2, dy: -10, phase: 1)), "a gesture down is the rows'")
        #expect(!over(try wheel(rig, dx: -40, phase: 2)))
        #expect(!probe.take(try wheel(rig, dx: -10, phase: 1), at: NSPoint(x: 100, y: rig.host.bounds.height - 4)), "over the toolbar")
        await close(rig)
        let wide = try await self.rig(Self.gallery("table"), width: 1100)
        let other = try #require(all(wide.host).lazy.compactMap { $0 as? PanelTableScroller.ProbeView }.first)
        #expect(!other.take(try wheel(wide, dx: -10, phase: 1), at: wide.rows.convert(NSPoint(x: 100, y: 60), to: nil)), "nothing to scroll")
        await close(wide)
    }

    /// "Show scroll bars: Always": beside the rows, the scroller would move every cell away from its heading.
    @Test func theRowsScrollerStaysOverThem() async throws {
        let rig = try await rig(Self.gallery("table"), width: 520)
        #expect(rig.rows.scrollerStyle == .overlay)
        rig.rows.scrollerStyle = .legacy
        #expect(rig.rows.scrollerStyle == .overlay)
        await close(rig)
    }
}
#endif
