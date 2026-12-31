#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// Dragging a region's handle beside a panel (#1676): a step does again only what the width changes.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct PanelResizeTests {
    private typealias Marks = PanelActMarksTests

    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let items = (0 ..< 12).map { index in
        ##"{"id":"r\##(index)","title":"Issue \##(index): the window loses its place when a long download is still running","subtitle":"#\##(index) opened by someone","icon":{"symbol":"circle","role":"success"},"badges":[{"text":"bug","tint":"#D73A4A"},{"text":"area:mac"}],"accessories":[{"kind":"count","value":3,"symbol":"bubble.left"},{"kind":"date","value":"2026-01-01T00:00:00Z"}],"detail":{"kind":"detail","title":"T","text":"Body"}}"##
    }.joined(separator: ",")

    private static func body(_ kind: String) -> String {
        switch kind {
        case "list": #"{"kind":"list","selection":"single","sections":[{"id":"s","title":"S","rows":[\#(items)]}]}"#
        case "table":
            #"{"kind":"table","id":"t","columns":[{"id":"a","title":"A"},{"id":"b","title":"B","width":"large"}],"sections":[{"id":"s","title":"S","rows":[\#(items.replacingOccurrences(of: #","subtitle""#, with: #","cells":{"a":{"badges":[{"text":"Todo"}]},"b":{"value":{"kind":"text","value":"Note"}}},"subtitle""#))]}]}"#
        default: #"{"kind":"board","columns":[{"id":"c","title":"C","cards":[\#(items)]}]}"#
        }
    }

    /// Off every width where the layout changes (stacked rows, room for a detail).
    @Test(arguments: [("list", false, 790.0), ("list", false, 410), ("list", true, 790), ("board", false, 1200), ("board", true, 1200),
                      // The title and what follows it fit, and the columns scroll.
                      ("table", false, 1400), ("table", false, 540)])
    func aResizeStepRunsNoItemAndDrawsNothingAgain(kind: String, detail: Bool, width: Double) async throws {
        var view = PanelView(sessionID: Marks.session, tabID: Marks.tab)
        view.tree = try PanelPresentationTests.decode(PanelTree.self, #"{"panelAPI":1,"body":\#(Self.body(kind))}"#)
        let model = PanelTabModel(key: PanelTabKey(session: Marks.session, tab: Marks.tab), source: Marks.Source(view))
        model.start()
        #expect(await waitUntil { model.view != nil })
        if detail { model.select(["r1"]) }
        let probe = PanelProbe()
        let window = TestWindow(width: width, height: 500)
        let host = NSHostingView(rootView: PanelTabView(model: model, onRemove: nil).environment(\.panelGeometry, .mac).environment(\.panelProbe, probe))
        host.sizingOptions = []
        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 500))
        host.frame = container.bounds
        container.addSubview(host)
        window.contentView = container
        window.show()
        #expect(await waitUntil { probe.bodies >= 6 })
        await runMainLoop(for: 0.5)
        (probe.bodies, probe.resolved) = (0, 0)
        for step in 1 ... 10 {
            // The first step measures the rows' parts, the second draws them.
            if step == 3 { probe.drawn = 0 }
            host.setFrameSize(NSSize(width: width - Double(step) * 6, height: 500))
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            await runMainLoop(for: 0.02)
        }
        #expect(probe.bodies == 0)
        #expect(probe.resolved == 0)
        // Every row's title is too long for a narrow list, and only that.
        #expect(probe.drawn <= (width == 410 ? 8 * 12 : 0), "parts that fit draw no more")
        window.close()
        await model.stop()
    }

    @MainActor @Observable final class Divider { var dragged = false }

    private struct Dragged: View {
        let model: PanelTabModel
        let divider: Divider
        var body: some View {
            PanelTabView(model: model, onRemove: nil).environment(\.panelGeometry, .mac).environment(\.panesResizing, divider.dragged)
                // An animated scroll never advances while the display sleeps (#1687).
                .environment(\._accessibilityReduceMotion, true)
        }
    }

    /// A step of a divider's drag starts no scroll to the card whose detail shows; the drag's end does.
    @Test func aDraggedDividerBringsTheCardInSightOnceItEnds() async throws {
        var view = PanelView(sessionID: Marks.session, tabID: Marks.tab)
        view.tree = try PanelPresentationTests.decode(PanelTree.self, #"{"panelAPI":1,"body":\#(Self.body("board"))}"#)
        let model = PanelTabModel(key: PanelTabKey(session: Marks.session, tab: Marks.tab), source: Marks.Source(view))
        model.start()
        #expect(await waitUntil { model.view != nil })
        model.select(["r0"])
        let divider = Divider(), window = TestWindow(width: 1200, height: 400)
        let host = NSHostingView(rootView: Dragged(model: model, divider: divider))
        host.sizingOptions = []
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 1200, height: 400))
        host.frame = container.bounds
        container.addSubview(host)
        window.contentView = container
        window.show()
        func scrollViews(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews) }
        var board: NSScrollView?
        #expect(await waitUntil {
            board = scrollViews(host).first { ($0.documentView?.frame.height ?? 0) > 900 }
            return board != nil
        })
        await runMainLoop(for: 0.5)
        let clip = try #require(board?.contentView)
        divider.dragged = true
        await runMainLoop(for: 0.1)
        clip.scroll(to: NSPoint(x: 0, y: 500))
        for step in 1 ... 5 {
            host.setFrameSize(NSSize(width: 1200 - Double(step) * 6, height: 400))
            await runMainLoop(for: 0.05)
        }
        await runMainLoop(for: 0.4)
        #expect(clip.bounds.minY == 500)
        divider.dragged = false
        #expect(await waitUntil { clip.bounds.minY < 100 })
        window.close()
        await model.stop()
    }

    /// Holds rows out of sight, as AppKit's do on a screen (never in a test's window).
    private final class OverdrawnTable: NSTableView {
        var prepared: NSRect?
        var trims: [NSRect] = []
        override var preparedContentRect: NSRect {
            get { prepared ?? super.preparedContentRect }
            set { super.preparedContentRect = newValue }
        }
        override func prepareContent(in rect: NSRect) {
            trims.append(rect)
            prepared = rect
        }
    }

    /// #1696: a drag's steps would lay the rows out of sight out too.
    @Test func aDraggedPanesListKeepsOnlyItsVisibleRows() throws {
        let window = TestWindow(width: 900, height: 300)
        func scroll(x: CGFloat) -> (NSScrollView, OverdrawnTable) {
            let scroll = NSScrollView(frame: NSRect(x: x, y: 0, width: 400, height: 300))
            let table = OverdrawnTable(frame: NSRect(x: 0, y: 0, width: 400, height: 2000))
            scroll.documentView = table
            return (scroll, table)
        }
        let (other, otherTable) = scroll(x: 0), (own, table) = scroll(x: 450)
        let probe = PanelListOverdraw.ProbeView(frame: own.frame)
        for view in [other, own, probe] { window.contentView?.addSubview(view) }
        let tall = NSRect(x: 0, y: 0, width: 400, height: 900)
        (table.prepared, otherTable.prepared) = (tall, tall)
        table.trims = []
        probe.setFrameSize(NSSize(width: 390, height: 300))
        #expect(table.trims.isEmpty, "not dragged")
        probe.isDragged = true
        #expect(table.trims == [table.visibleRect])
        probe.setFrameSize(NSSize(width: 380, height: 300))
        #expect(table.trims.count == 1, "nothing to trim again")
        table.prepared = tall
        probe.setFrameSize(NSSize(width: 370, height: 300))
        #expect(table.trims.count == 2, "AppKit made more meanwhile")
        table.prepared = tall
        probe.viewWillStartLiveResize()
        #expect(table.trims.count == 3, "a window's resize starts")
        probe.isDragged = false
        table.prepared = tall
        probe.setFrameSize(NSSize(width: 360, height: 300))
        #expect(table.trims.count == 3)
        #expect(otherTable.trims.isEmpty, "another list's")
        window.close()
    }

    /// The table behind SwiftUI's `List` is found from beside it, and the list still scrolls once the drag ends.
    @Test func aDragFindsTheListsTable() async throws {
        let rows = (0 ..< 100).map { #"{"id":"r\#($0)","title":"Issue \#($0)","subtitle":"opened by someone"}"# }.joined(separator: ",")
        var view = PanelView(sessionID: Marks.session, tabID: Marks.tab)
        view.tree = try PanelPresentationTests.decode(PanelTree.self, #"{"panelAPI":1,"body":{"kind":"list","sections":[{"id":"s","rows":[\#(rows)]}]}}"#)
        let model = PanelTabModel(key: PanelTabKey(session: Marks.session, tab: Marks.tab), source: Marks.Source(view))
        model.start()
        #expect(await waitUntil { model.view != nil })
        let divider = Divider(), window = TestWindow(width: 800, height: 400)
        let host = NSHostingView(rootView: Dragged(model: model, divider: divider))
        host.sizingOptions = []
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
        host.frame = container.bounds
        container.addSubview(host)
        window.contentView = container
        window.show()
        func find<V: NSView>(_ type: V.Type, in view: NSView) -> V? { (view as? V) ?? view.subviews.lazy.compactMap { find(type, in: $0) }.first }
        #expect(await waitUntil { (find(NSTableView.self, in: host)?.numberOfRows ?? 0) > 90 })
        let list = try #require(find(NSTableView.self, in: host)), probe = try #require(find(PanelListOverdraw.ProbeView.self, in: host))
        #expect(probe.table == nil)
        divider.dragged = true
        for step in 1 ... 5 {
            host.setFrameSize(NSSize(width: 800 - Double(step) * 6, height: 400))
            host.layoutSubtreeIfNeeded()
            await runMainLoop(for: 0.02)
        }
        #expect(probe.isDragged && probe.table === list)
        divider.dragged = false
        #expect(await waitUntil { !probe.isDragged })
        list.scrollRowToVisible(60)
        #expect(await waitUntil { list.rowView(atRow: 60, makeIfNecessary: false)?.frame.width == list.bounds.width })
        window.close()
        await model.stop()
    }

    @MainActor @Observable final class Look {
        var width = 640.0
        var scheme = ColorScheme.light
        var now = PanelResizeTests.now
        var layout = PanelGeometry.RowLayout.inline
        var resizing = false
        var row: PanelRow
        init(_ row: PanelRow) { self.row = row }
    }

    private struct Drawn: View {
        let look: Look
        let probe: PanelProbe
        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                PanelDrawnRow(row: look.row, layout: look.layout).frame(width: look.width)
                Spacer(minLength: 0)
            }
            .frame(width: 640, height: 80, alignment: .topLeading)
            .background(look.scheme == .dark ? Color.black : .white)
            .environment(\.panelGeometry, .mac).environment(\.panelRowRoom, PanelRowRoom(width: 640, geometry: .mac))
            .environment(\.colorScheme, look.scheme).environment(\.panelNow, look.now).environment(\.panelProbe, probe).environment(\.panesResizing, look.resizing)
        }
    }

    /// While a divider is dragged a cut part keeps its drawing for `cutStep`, never past its room; the drag's end draws it to its room.
    @Test func aCutPartStepsWhileADividerIsDragged() {
        let step = PanelRowPartsLayout.cutStep
        func width(_ room: CGFloat, resizing: Bool = true, row: String = "r1") -> CGFloat {
            PanelRowPartsLayout.width(whole: 500, room: room, resizing: resizing, row: row)
        }
        let rooms = Array(stride(from: 100.0, to: 400, by: 1))
        #expect(rooms.allSatisfy { width($0) <= $0 && width($0) > $0 - step })
        #expect(Set(rooms.map { width($0) }).count <= Int(300 / step) + 2)
        #expect(rooms.allSatisfy { width($0, resizing: false) == $0 })
        #expect(width(500) == 500 && width(800) == 500, "whole")
        #expect([-20.0, 0, 3].allSatisfy { width($0) >= 0 && width($0, resizing: false) >= 0 })
        #expect(Set((0 ..< 40).map { width(300, row: "r\($0)") }).count > 8, "rows don't draw in the same frame")
    }

    /// While a divider is dragged a paragraph wraps again once a step, never past its room (#1696).
    @Test func aParagraphStepsWhileADividerIsDragged() {
        let step = PanelStepLayout.step
        func width(_ room: CGFloat, resizing: Bool = true, rest: CGFloat? = nil, phase: CGFloat = 5) -> CGFloat {
            PanelStepLayout.width(room: room, rest: rest, resizing: resizing, phase: phase)
        }
        let rooms = Array(stride(from: 100.0, to: 400, by: 1))
        #expect(rooms.allSatisfy { width($0) <= $0 && width($0) > $0 - step })
        #expect(Set(rooms.map { width($0) }).count <= Int(300 / step) + 2)
        #expect(rooms.allSatisfy { width($0, resizing: false) == $0 })
        #expect(width(335, rest: 335) == 335 && width(334, rest: 335) <= 325, "its room before the drag")
        #expect(width(40) == 40 && width(0) == 0 && width(.infinity) == .infinity)
        #expect((0 ..< 16).allSatisfy { width(65, phase: CGFloat($0)) > 0 })
        let phases = (0 ..< 40).map { PanelStepLayout.phase(length: $0) }
        #expect(Set(phases).count > 8, "texts don't wrap in the same frame")
        #expect(phases.allSatisfy { $0 >= 0 && $0 < step })
    }

    private struct Paragraph: View {
        let look: Look
        let told: (CGFloat) -> Void
        var body: some View {
            PanelStepped(length: 0) {
                Color.clear.frame(height: 20).onGeometryChange(for: CGFloat.self) { $0.size.width } action: { told($0) }
            }
            .frame(width: look.width, alignment: .leading)
            .frame(width: 640, height: 80, alignment: .topLeading)
            .environment(\.panesResizing, look.resizing)
        }
    }

    /// A drag that leaves a paragraph's room alone doesn't move it; one that changes it offers the same width within a step, and its
    /// room again when it ends.
    @Test func aDraggedParagraphTakesItsRoomOnceTheDragEnds() async throws {
        let look = Look(try PanelPresentationTests.decode(PanelRow.self, #"{"id":"r","title":"T"}"#))
        look.width = 335
        var widths: [CGFloat] = []
        let window = TestWindow(width: 640, height: 80)
        window.contentView = NSHostingView(rootView: Paragraph(look: look) { widths.append($0) })
        window.show()
        #expect(await waitUntil { !widths.isEmpty })
        look.resizing = true
        await runMainLoop(for: 0.1)
        #expect(widths == [335])
        for width in [333.0, 330, 325, 321] {
            look.width = width
            await runMainLoop(for: 0.05)
        }
        #expect(widths == [335, 320])
        look.resizing = false
        #expect(await waitUntil { widths == [335, 320, 321] })
        window.close()
    }

    private struct Prose: View {
        let look: Look
        let text: String
        var body: some View {
            PanelMarkdown(text: text).frame(width: look.width, alignment: .leading)
                .frame(width: 640, height: 300, alignment: .topLeading).background(.white)
                .environment(\.colorScheme, .light).environment(\.panesResizing, look.resizing)
        }
    }

    /// A code block's fill follows the divider: only the prose around it steps.
    @Test(arguments: [("```\nlet a = 1\n```", false), (String(repeating: "words that wrap ", count: 30), true)])
    func onlyAMarkdownsProseSteps(text: String, steps: Bool) async throws {
        func picture(dragged: Bool) async throws -> NSBitmapImageRep {
            let look = Look(try PanelPresentationTests.decode(PanelRow.self, #"{"id":"r","title":"T"}"#))
            look.width = 400
            let window = TestWindow(width: 640, height: 300)
            let host = NSHostingView(rootView: Prose(look: look, text: text))
            window.contentView = host
            window.show()
            await runMainLoop(for: 0.4)
            look.resizing = dragged
            look.width = 391
            defer { window.close() }
            return try await Self.picture(host)
        }
        let plain = try await picture(dragged: false), dragged = try await picture(dragged: true)
        #expect(try Self.differ(plain, dragged) == steps)
    }

    /// By more than the rounding of its parts put together.
    private static func differ(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) throws -> Bool {
        let (a, b) = (try #require(a.bitmapData.map { UnsafeBufferPointer(start: $0, count: a.bytesPerPlane) }), try #require(b.bitmapData.map { UnsafeBufferPointer(start: $0, count: b.bytesPerPlane) }))
        return a.count != b.count || zip(a, b).contains { abs(Int($0) - Int($1)) > 2 }
    }

    private static func picture(_ host: NSView) async throws -> NSBitmapImageRep {
        await runMainLoop(for: 0.1)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }

    /// What was resolved is used again at another width, and never once the row, the appearance or the time changed.
    @Test func aKeptDrawingLooksAsAFreshOne() async throws {
        let rows = try PanelPresentationTests.decode([PanelRow].self, "[\(Self.items)]")
        let look = Look(rows[0]), probe = PanelProbe()
        let window = TestWindow(width: 640, height: 80)
        let host = NSHostingView(rootView: Drawn(look: look, probe: probe))
        window.contentView = host
        window.show()
        var last = try await Self.picture(host)
        #expect(probe.resolved > 0)
        let changes: [(name: String, resolves: Bool, change: () -> Void)] = [
            ("narrower", false, { look.width = 470 }), ("cut to its badges", false, { look.width = 300 }), ("wider", false, { look.width = 600 }),
            ("stacked", false, { look.layout = .stacked }), ("stacked and narrower", false, { look.width = 360 }), ("stacked and cut", false, { look.width = 280 }),
            ("between pixels", false, { look.width = 360.25 }), ("whole pixels", false, { look.width = 280 }),
            ("dragged", false, { (look.resizing, look.width) = (true, 292) }), ("let go", false, { look.resizing = false }), ("dark", true, { look.scheme = .dark }),
            ("another row", true, { look.row = rows[1] }), ("later", true, { look.now = look.now.addingTimeInterval(800 * 86_400) }),
        ]
        for (name, resolves, change) in changes {
            probe.resolved = 0
            change()
            // The second drawing measures the parts, the next is made of them.
            for step in [0.0, -2, 2] {
                look.width += step
                _ = try await Self.picture(host)
            }
            let kept = try await Self.picture(host)
            #expect((probe.resolved > 0) == resolves, "\(name)")
            let other = Look(look.row)
            (other.width, other.scheme, other.now, other.layout) = (look.width, look.scheme, look.now, look.layout)
            let freshWindow = TestWindow(width: 640, height: 80)
            let fresh = NSHostingView(rootView: Drawn(look: other, probe: PanelProbe()))
            freshWindow.contentView = fresh
            freshWindow.show()
            // A drag may show less of what is cut, up to a step.
            #expect(try Self.differ(try await Self.picture(fresh), kept) == look.resizing, "\(name)")
            #expect(try Self.differ(kept, last), "\(name): the picture shows it")
            last = kept
            freshWindow.close()
        }
        window.close()
    }
}
#endif
