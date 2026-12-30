#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// A list row as drawn (#1488): badges after the subtitle on its line (#1658), folding into "+N", no action buttons on a
/// selected row but a mark for a running or failed action, and one ink on an emphasized selection.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelListRowTests {
    private typealias Marks = PanelActMarksTests

    private static let longTitle = "The window loses its place when a long download is still running in the background"

    private func row(title: String = "Fix", _ rest: String = "") throws -> PanelRow {
        try PanelPresentationTests.decode(PanelRow.self, ##"{"id":"r","title":"\##(title)","subtitle":"#12"\##(rest)}"##)
    }

    private func badges(_ texts: [String]) -> String {
        #","badges":["# + texts.map { ##"{"text":"\##($0)","tint":"#34C759"}"## }.joined(separator: ",") + "]"
    }

    private func runner(acts: [String: PanelActState] = [:]) async -> PanelActionRunner {
        var view = PanelView(sessionID: Marks.session, tabID: Marks.tab)
        view.acts = acts
        let model = PanelTabModel(key: PanelTabKey(session: Marks.session, tab: Marks.tab), source: Marks.Source(view))
        model.start()
        _ = await waitUntil { model.view != nil }
        return PanelActionRunner(model: model)
    }

    private func drawn(
        _ row: PanelRow, _ runner: PanelActionRunner, width: CGFloat, geometry: PanelGeometry = .mac, selected: Bool = false,
        prominence: BackgroundProminence = .standard
    ) -> some View {
        PanelRowView(row: row, runner: runner, selected: selected)
            .environment(\.panelRowRoom, PanelRowRoom(width: width, deepest: 1, geometry: geometry))
            .environment(\.panelGeometry, geometry)
            .environment(\.backgroundProminence, prominence)
            .environment(\.colorScheme, .light)
            .frame(width: width)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func height(_ row: PanelRow, _ runner: PanelActionRunner, width: CGFloat, geometry: PanelGeometry = .mac) -> CGFloat {
        NSHostingView(rootView: drawn(row, runner, width: width, geometry: geometry)).fittingSize.height
    }

    private func bitmap(_ view: some View) throws -> NSBitmapImageRep {
        NSBitmapImageRep(cgImage: try #require(ImageRenderer(content: view).cgImage))
    }

    /// Pixels with a hue (text and selection inks have none).
    private func tintedPixels(_ image: NSBitmapImageRep) -> Int {
        var count = 0
        for y in 0..<image.pixelsHigh {
            for x in 0..<image.pixelsWide {
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.alphaComponent > 0.1 else { continue }
                if color.saturationComponent > 0.1 { count += 1 }
            }
        }
        return count
    }

    /// The tinted badges a row draws: the runs of columns with a hue (badges stand apart; their
    /// pale fill counts) and the lines they span.
    private struct TintedBadges: Equatable {
        var runs: [Range<Int>] = []
        var rows: ClosedRange<Int>?
        var height = 0
    }

    private func tintedBadges(_ view: some View) throws -> TintedBadges {
        let image = try bitmap(view)
        var columns = Set<Int>(), lines = Set<Int>()
        for y in 0..<image.pixelsHigh {
            for x in 0..<image.pixelsWide {
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.alphaComponent > 0.1, color.saturationComponent > 0.04 else { continue }
                columns.insert(x)
                lines.insert(y)
            }
        }
        var found = TintedBadges(height: image.pixelsHigh)
        for x in columns.sorted() {
            if let last = found.runs.last, last.upperBound == x {
                found.runs[found.runs.count - 1] = last.lowerBound..<(x + 1)
            } else {
                found.runs.append(x..<(x + 1))
            }
        }
        if let first = lines.min(), let last = lines.max() { found.rows = first...last }
        return found
    }

    /// Wide and narrow, with a body, accessories or nesting: the title's length moves nothing.
    @Test(arguments: [PanelGeometry.mac, .touch], [240.0, 340, 640])
    func theTitlesLengthNeverMovesTheBadges(geometry: PanelGeometry, width: Double) async throws {
        let runner = await runner()
        let accessories = #","accessories":[{"kind":"count","value":3},{"kind":"date","value":"2026-01-01T00:00:00Z"}]"#
        for rest in ["", accessories, #","body":"A comment""#, #","icon":{"symbol":"circle"}"#] {
            let short = try tintedBadges(drawn(row(badges(["bug"]) + rest), runner, width: width, geometry: geometry))
            let long = try tintedBadges(drawn(row(title: Self.longTitle, badges(["bug"]) + rest), runner, width: width, geometry: geometry))
            #expect(short.runs.count == 1, "\(rest)")
            #expect(short == long, "\(rest)")
        }
        let nested = PanelListRules.outline(try PanelOutlineTests.rows()) { _ in false }
        func draw(_ title: String) throws -> TintedBadges {
            try tintedBadges(PanelRowView(row: row(title: title, badges(["bug"])), runner: runner, selected: false, outline: nested[1])
                .environment(\.panelRowRoom, PanelRowRoom(width: width, deepest: 1, geometry: geometry)).environment(\.panelGeometry, geometry).environment(\.colorScheme, .light)
                .frame(width: width).fixedSize(horizontal: false, vertical: true))
        }
        #expect(try draw("Fix") == draw(Self.longTitle), "nested")
        await runner.model.stop()
    }

    @Test(arguments: [240.0, 640]) func badgesFollowTheSubtitleAndStandAloneWithoutOne(width: Double) async throws {
        let runner = await runner()
        func start(_ subtitle: String?) throws -> Int {
            let subtitle = subtitle.map { #","subtitle":"\#($0)""# } ?? ""
            let row = try PanelPresentationTests.decode(PanelRow.self, #"{"id":"r","title":"Fix"\#(subtitle)\#(badges(["bug"]))}"#)
            return try #require(try tintedBadges(drawn(row, runner, width: width)).runs.first).lowerBound
        }
        #expect(try start(nil) <= 1)
        #expect(try start("#12") > 1)
        #expect(try start("#12 opened") > start("#12"))
        // A long subtitle shortens: the badge ends the line, whole.
        let row = try PanelPresentationTests.decode(
            PanelRow.self, #"{"id":"r","title":"Fix","subtitle":"\#(Self.longTitle + Self.longTitle)"\#(badges(["bug", "crash"]))}"#)
        let long = try tintedBadges(drawn(row, runner, width: width))
        #expect(long.runs.count == 2)
        let end = try #require(long.runs.last).upperBound
        #expect(end >= Int(width) - 2, "ends at \(end)")
        await runner.model.stop()
    }

    /// Every badge that fits draws; the rest fold and never add a line.
    @Test func badgesFoldByWidthOnly() async throws {
        let runner = await runner()
        let six = badges(["one", "two", "three", "four", "five", "six"])
        #expect(try tintedBadges(drawn(row(six), runner, width: 640)).runs.count == 6)
        let one = height(try row(badges(["one"])), runner, width: 200)
        let folded = try tintedBadges(drawn(row(six), runner, width: 200))
        #expect((1..<6).contains(folded.runs.count))
        #expect(height(try row(six), runner, width: 200) == one)
        await runner.model.stop()
    }

    /// A badge wider than the line folds beside a subtitle; alone it truncates (a bare "+1" says nothing).
    @Test func aBadgeWiderThanTheLineFoldsBesideASubtitleElseTruncates() async throws {
        let runner = await runner()
        let wide = String(repeating: "wide ", count: 40)
        #expect(try tintedBadges(drawn(row(badges([wide])), runner, width: 240)).runs.isEmpty)
        for texts in [[wide], [wide, "bug"]] {
            let row = try PanelPresentationTests.decode(PanelRow.self, #"{"id":"r","title":"Fix"\#(badges(texts))}"#)
            let alone = try tintedBadges(drawn(row, runner, width: 240))
            #expect(alone.runs.count == 1)
            #expect(try #require(alone.runs.first).upperBound <= 240)
        }
        await runner.model.stop()
    }

    /// Narrow: accessories other than the date end the subtitle's line, with badges, a subtitle or neither.
    @Test func stackedAccessoriesStayAtTheTrailingEdge() async throws {
        let runner = await runner()
        let count = #","accessories":[{"kind":"count","value":1234}]"#
        for row in [try row(count), try row(badges(["bug"]) + count),
                    try PanelPresentationTests.decode(PanelRow.self, #"{"id":"r","title":"Fix"\#(count)}"#)] {
            let image = try bitmap(drawn(row, runner, width: 240))
            let inked = (0..<image.pixelsHigh).contains { y in
                ((image.pixelsWide - 6)..<image.pixelsWide).contains { (image.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.1 }
            }
            #expect(inked)
        }
        #expect(height(try row(badges(["bug"]) + count), runner, width: 240) == height(try row(badges(["bug"])), runner, width: 240))
        await runner.model.stop()
    }

    /// Accessories that leave the subtitle's line no room take the next line, never drawn over by a badge.
    @Test func wideStackedAccessoriesMoveUnderTheSubtitlesLine() async throws {
        let runner = await runner()
        let text = #"{"kind":"text","value":"a trailing accessory"}"#
        let wide = badges(["bug"]) + #","accessories":[\#(text),\#(text)]"#
        let one = height(try row(badges(["bug"])), runner, width: 240)
        #expect(height(try row(wide), runner, width: 240) > one)
        #expect(height(try row(title: Self.longTitle, wide), runner, width: 240) == height(try row(wide), runner, width: 240))
        #expect(try tintedBadges(drawn(row(wide), runner, width: 240)).runs.count == 1, "the badge has the line to itself")
        #expect(height(try row(wide), runner, width: 400) == one, "room for both")
        await runner.model.stop()
    }

    /// Accessories draw whole whatever the title's and subtitle's lengths, and with badges or without: the same
    /// trailing pixels.
    @Test(arguments: [false, true], [#"{"kind":"text","value":"yesterday"}"#, #"{"kind":"count","value":1234,"symbol":"bubble.left"}"#])
    func aLongTitleOrSubtitleNeverCutsTheAccessories(withBadge: Bool, accessory: String) async throws {
        let runner = await runner()
        let rest = (withBadge ? badges(["bug"]) : "") + #","accessories":[\#(accessory)]"#
        func trailing(title: String, subtitle: String, width: CGFloat) throws -> [[NSColor?]] {
            let row = try PanelPresentationTests.decode(PanelRow.self, #"{"id":"r","title":"\#(title)","subtitle":"\#(subtitle)"\#(rest)}"#)
            let image = try bitmap(drawn(row, runner, width: width))
            // The lines with ink only.
            return (0..<image.pixelsHigh).map { y in ((image.pixelsWide - 45)..<image.pixelsWide).map { image.colorAt(x: $0, y: y) } }
                .filter { line in line.contains { ($0?.alphaComponent ?? 0) > 0.01 } }
        }
        for width in [430.0, 500, 640] {
            let short = try trailing(title: "Fix", subtitle: "Sub", width: width)
            #expect(!short.isEmpty)
            #expect(try trailing(title: "Fix", subtitle: Self.longTitle + Self.longTitle, width: width) == short, "\(width): long subtitle")
            #expect(try trailing(title: Self.longTitle + Self.longTitle, subtitle: "Sub", width: width).count == short.count, "\(width): long title")
        }
        await runner.model.stop()
    }

    /// A text accessory over its cap truncates at it, whatever the subtitle.
    @Test func aLongSubtitleTakesNoRoomFromACappedTextAccessory() async throws {
        let runner = await runner()
        func trailing(subtitle: String) throws -> [NSColor?] {
            let row = try PanelPresentationTests.decode(PanelRow.self, #"""
            {"id":"r","title":"The window loses its place when a long","subtitle":"\#(subtitle)",
             "accessories":[{"kind":"text","value":"a trailing accessory too long to share the line"}]}
            """#)
            let image = try bitmap(drawn(row, runner, width: 500))
            return (0..<image.pixelsHigh).flatMap { y in ((image.pixelsWide - 130)..<image.pixelsWide).map { image.colorAt(x: $0, y: y) } }
        }
        #expect(try trailing(subtitle: Self.longTitle + Self.longTitle) == trailing(subtitle: "Sub"))
        await runner.model.stop()
    }

    /// One item wider than its line is the only one that truncates: it never runs past the edge.
    @Test func aWrappedItemWiderThanItsLineStaysInside() {
        let wrap = PanelWrap(spacing: 4) { Text(String(repeating: "wide ", count: 40)).lineLimit(1) }
        #expect(NSHostingView(rootView: wrap.frame(maxWidth: 200)).fittingSize.width <= 200)
        let renderer = ImageRenderer(content: wrap)
        renderer.proposedSize = ProposedViewSize(width: 200, height: nil)
        #expect((renderer.nsImage?.size.width ?? .infinity) <= 200)
    }

    @Test func aSelectedRowDrawsNoActionButtons() async throws {
        let runner = await runner()
        let row = try row(#","actions":[{"title":"Open","symbol":"globe","action":{"verb":"refresh"}}]"#)
        let plain = try bitmap(drawn(row, runner, width: 500))
        let selected = try bitmap(drawn(row, runner, width: 500, selected: true))
        #expect(plain.tiffRepresentation == selected.tiffRepresentation)
        await runner.model.stop()
    }

    /// Mac sizes only: `ImageRenderer` can't draw touch rows' `swipeActions` (same mark, same view).
    @Test func aFailedActionMarksItsRow() async throws {
        let row = try row(#","actions":[{"title":"Open","symbol":"globe","action":{"verb":"refresh"}}]"#)
        let (idle, failed) = (await runner(), await runner(acts: ["panel-action-r-0": .failed("No network")]))
        #expect(tintedPixels(try bitmap(drawn(row, idle, width: 600))) == 0)
        #expect(tintedPixels(try bitmap(drawn(row, failed, width: 600))) > 0)
        await idle.model.stop()
        await failed.model.stop()
    }

    @Test func aRowsStatusIsItsRunningActionElseItsFirstFailedOneNamed() async throws {
        let actions = #","actions":[{"title":"Open","action":{"verb":"refresh"}},{"title":"Close","action":{"verb":"refresh"}}]"#
        let row = try row(actions)
        let failed = await runner(acts: ["panel-action-r-1": .failed("No network"), "panel-check-r": .failed("check")])
        #expect(PanelActMarks.rowStatus(row, in: failed.model) == .failed("Close failed: No network"))
        let busy = await runner(acts: ["panel-action-r-0": .failed("x"), "panel-action-r-1": .running])
        #expect(PanelActMarks.rowStatus(row, in: busy.model) == .busy)
        // The check draws its own mark; an action the row no longer has marks nothing.
        let other = await runner(acts: ["panel-check-r": .failed("check"), "panel-action-r-2": .failed("gone")])
        #expect(PanelActMarks.rowStatus(row, in: other.model) == nil)
        for runner in [failed, busy, other] { await runner.model.stop() }
    }

    @Test func aRowsValueSaysItsSelectionAndItsStatus() throws {
        #expect(PanelText.rowValue(selected: false, status: nil).isEmpty)
        #expect(PanelText.rowValue(selected: true, status: nil) == "Selected")
        #expect(PanelText.rowValue(selected: false, status: .busy) == "In progress")
        #expect(PanelText.rowValue(selected: true, status: .failed("Open failed: x")) == "Selected, Open failed: x")
        let nested = PanelListRules.outline(try PanelOutlineTests.rows()) { _ in false }
        #expect(PanelText.rowValue(selected: true, status: .busy, outline: nested[0]) == "Selected, Expanded, level 1, In progress")
        #expect(PanelText.rowValue(selected: false, status: .busy, outline: nested[4]) == "In progress", "a top leaf adds nothing")
    }

    /// On an emphasized selection icon, badges and the failure mark take its foreground colour; anywhere else their own.
    @Test func anEmphasizedSelectionDropsTheTints() async throws {
        #expect(PanelTint.ink(on: .standard) == .tint)
        #expect(PanelTint.ink(on: .increased) == .selection)
        let row = try row(badges(["bug"]) + #","icon":{"symbol":"circle.fill","role":"success"},"actions":[{"title":"Open","action":{"verb":"refresh"}}]"#)
        let runner = await runner(acts: ["panel-action-r-0": .failed("No network")])
        #expect(tintedPixels(try bitmap(drawn(row, runner, width: 500, selected: true))) > 0)
        #expect(tintedPixels(try bitmap(drawn(row, runner, width: 500, selected: true, prominence: .increased))) == 0)
        await runner.model.stop()
    }
}
#endif
