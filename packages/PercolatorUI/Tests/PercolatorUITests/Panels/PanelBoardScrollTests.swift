#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// A board with hundreds of cards (#1654): only the cards near the screen are built, and one far down can still be
/// scrolled to.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelBoardScrollTests {
    private typealias Marks = PanelActMarksTests

    private func tree(cards: Int) throws -> PanelTree {
        let columns = (0 ..< 2).map { column in
            let cards = (0 ..< cards).map { ##"{"id":"c\##(column)-\##($0)","title":"Card \##($0)","subtitle":"#\##($0)","detail":{"kind":"empty","title":"Nothing"}}"## }
            return #"{"id":"\#(column)","title":"Column","cards":[\#(cards.joined(separator: ","))]}"#
        }
        return try PanelPresentationTests.decode(PanelTree.self, #"{"panelAPI":1,"body":{"kind":"board","columns":[\#(columns.joined(separator: ","))]}}"#)
    }

    /// The board in a window, laid out, for `check`. Reduce Motion: an animated scroll never advances while the display
    /// sleeps (#1687).
    private func hosted(cards: Int, width: CGFloat = 640, _ check: (PanelTabModel, NSWindow) async throws -> Void) async throws {
        var view = PanelView(sessionID: Marks.session, tabID: Marks.tab)
        view.tree = try tree(cards: cards)
        let model = PanelTabModel(key: PanelTabKey(session: Marks.session, tab: Marks.tab), source: Marks.Source(view))
        model.start()
        #expect(await waitUntil { model.view != nil })
        let window = TestWindow(width: width, height: 600)
        window.contentView = NSHostingView(
            rootView: PanelTabView(model: model, onRemove: {}).environment(\.panelGeometry, .mac).environment(\._accessibilityReduceMotion, true))
        window.show()
        await runMainLoop(for: 0.2)
        try await check(model, window)
        window.close()
        await model.stop()
    }

    private func layers(_ layer: CALayer) -> Int { 1 + (layer.sublayers ?? []).reduce(0) { $0 + layers($1) } }

    private func boardScroll(in view: NSView) -> NSScrollView? {
        func all(_ view: NSView) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(all) }
        return all(view).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
    }

    @Test func onlyTheCardsNearTheScreenAreBuilt() async throws {
        var counts: [Int] = []
        for cards in [30, 300] {
            try await hosted(cards: cards) { _, window in
                counts.append(layers(try #require(window.contentView?.layer)))
            }
        }
        #expect(counts[0] > 20)
        #expect(counts[1] < counts[0] * 2, "layers: \(counts)")
    }

    /// Its detail opening takes room from the board: the card, never built until now, is brought in sight.
    @Test func aFarCardIsBroughtInSightAsItsDetailOpens() async throws {
        try await hosted(cards: 300) { model, window in
            let content = try #require(window.contentView)
            #expect(boardScroll(in: content)?.contentView.bounds.origin.y ?? -1 < 10)
            model.select(["c0-250"])
            while (boardScroll(in: content)?.contentView.bounds.origin.y ?? 0) < 5000, !Task.isCancelled { await runMainLoop(for: 0.05) }
            #expect((boardScroll(in: content)?.contentView.bounds.origin.y ?? 0) > 5000)
        }
    }

    /// Over a wide board the detail trails: a card far down in a covered column is brought in sight both ways.
    @Test func aFarCardIsBroughtClearOfATrailingDetail() async throws {
        try await hosted(cards: 300, width: 760) { model, window in
            let content = try #require(window.contentView)
            model.select(["c1-250"])
            @MainActor func origin() -> CGPoint { boardScroll(in: content)?.contentView.bounds.origin ?? .zero }
            while origin().y < 5000 || origin().x < 250, !Task.isCancelled { await runMainLoop(for: 0.05) }
            await runMainLoop(for: 0.5)
            #expect(origin().y > 5000 && origin().x > 250, "at \(origin())")
        }
    }
}
#endif
