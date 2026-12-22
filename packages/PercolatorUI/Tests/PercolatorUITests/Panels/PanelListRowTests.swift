#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// A list row as drawn (#1488): badges whole (beside the title, else under the subtitle, wrapping), no action buttons on a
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
            .environment(\.panelRowWidth, width)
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

    @Test(arguments: [PanelGeometry.mac, .touch]) func badgesLeaveTheTitlesLineOnlyWhenTheyDontFitWhole(geometry: PanelGeometry) async throws {
        let runner = await runner()
        let width = geometry.inlineRowMinWidth
        let bare = height(try row(), runner, width: width, geometry: geometry)
        #expect(height(try row(badges(["bug"])), runner, width: width, geometry: geometry) == bare, "a badge that fits stays beside")
        let long = height(try row(title: Self.longTitle), runner, width: width, geometry: geometry)
        #expect(height(try row(title: Self.longTitle, badges(["bug", "crash"])), runner, width: width, geometry: geometry) > long,
                "badges beside a title that needs the room")
        await runner.model.stop()
    }

    /// Accessories draw whole whatever the title's and subtitle's lengths, and with badges beside or below: the same
    /// trailing pixels.
    @Test(arguments: [false, true], [#"{"kind":"text","value":"yesterday"}"#, #"{"kind":"count","value":1234,"symbol":"bubble.left"}"#])
    func aLongTitleOrSubtitleNeverCutsTheAccessories(withBadge: Bool, accessory: String) async throws {
        let runner = await runner()
        let rest = (withBadge ? badges(["bug"]) : "") + #","accessories":[\#(accessory)]"#
        func trailing(title: String, subtitle: String, width: CGFloat) throws -> [[NSColor?]] {
            let row = try PanelPresentationTests.decode(PanelRow.self, #"{"id":"r","title":"\#(title)","subtitle":"\#(subtitle)"\#(rest)}"#)
            let image = try bitmap(drawn(row, runner, width: width))
            // Rows with badges below are taller: the lines with ink only.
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

    /// Stacked: badges that don't fit one line wrap to the next, and accessories never squeeze them.
    @Test func stackedBadgesWrapInsteadOfTruncating() async throws {
        let runner = await runner()
        let one = height(try row(badges(["bug"])), runner, width: 240)
        let wide = ["needs reproduction", "waiting for author", "good first issue"]
        let wrapped = height(try row(badges(wide)), runner, width: 240)
        #expect(wrapped > one)
        let text = #","accessories":[{"kind":"text","value":"a trailing accessory too long to share the line"}]"#
        #expect(height(try row(badges(["needs reproduction"]) + text), runner, width: 200) > one)
        await runner.model.stop()
    }

    /// One badge wider than its row is the only one that truncates: it never runs past the edge.
    @Test func aBadgeWiderThanTheRowStaysInside() {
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
