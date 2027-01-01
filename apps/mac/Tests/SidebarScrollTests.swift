import AppKit
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import Testing
@testable import Percolator_Dev

/// Hands the table above it to `SidebarScroll`, as `SidebarTable` does with its own.
private struct SidebarScrollProbe: NSViewRepresentable {
    let scroll: SidebarScroll

    final class Probe: NSView {
        var scroll: SidebarScroll?
        var page: SpaceID?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attach()
        }

        func attach() {
            guard window != nil else { return }
            let table = sequence(first: superview, next: { $0?.superview }).lazy.compactMap { $0 as? NSTableView }.first
            if let table { scroll?.attach(table, page: page) }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ view: Probe, context: Context) {
        view.scroll = scroll
        view.page = context.environment.sidebarPage
        view.attach()
    }
}

/// `SidebarScroll` against a real table (a List's): which rows show, and a reveal scrolls one into view.
@Suite(.timeLimit(.minutes(1))) struct SidebarScrollTests {
    private struct Fixture: View {
        let scroll: SidebarScroll

        var body: some View {
            List {
                ForEach(0..<60, id: \.self) { row in
                    Text("row \(row)").background(SidebarScrollProbe(scroll: scroll))
                }
            }
            .listStyle(.sidebar)
        }
    }

    @MainActor @Test func revealingARowBringsItIntoViewBothWays() async throws {
        let scroll = SidebarScroll()
        let window = TestWindow(size: NSSize(width: 260, height: 300))
        window.contentView = NSHostingView(rootView: Fixture(scroll: scroll))
        window.show()
        defer { window.close() }
        try await until { scroll.visibleRows != nil }
        #expect(scroll.visibleRows?.lowerBound == 0)
        #expect(scroll.visibleRows?.contains(50) == false)

        scroll.reveal(50, animated: false)
        try await until { scroll.visibleRows?.contains(50) == true }

        // Unanimated here too: an animation never advances in an off-screen window while the display sleeps.
        scroll.reveal(3, animated: false)
        try await until { scroll.visibleRows?.contains(3) == true }
    }

    /// #1652: an update of what follows the visible rows, per row that comes and goes, halved the frames of a scroll.
    @MainActor @Test func aScrollCountsItsRowsOnceItRests() async throws {
        let clock = ManualClock()
        let scroll = SidebarScroll(clock: clock)
        let window = TestWindow(size: NSSize(width: 260, height: 300))
        window.contentView = NSHostingView(rootView: Fixture(scroll: scroll))
        window.show()
        defer { window.close() }
        try await until { scroll.visibleRows != nil }
        // The List settling its insets may have moved it.
        try await Task.sleep(for: .milliseconds(100))
        clock.advance(by: SidebarScroll.scrollRest)
        try await until { scroll.visibleRows?.lowerBound == 0 }
        let top = scroll.visibleRows
        let clip = try #require(tables(in: window.contentView!).first?.enclosingScrollView?.contentView)

        for step in 1...20 {
            clip.scroll(to: NSPoint(x: 0, y: Double(step) * 30))
            try await Task.sleep(for: .milliseconds(5))
            #expect(scroll.visibleRows == top, "step \(step)")
        }
        await clock.waitForSleepers()
        // Moved again before the rest: the wait starts over.
        clip.scroll(to: NSPoint(x: 0, y: 700))
        clock.advance(by: SidebarScroll.scrollRest)
        await clock.waitForSleepers()
        #expect(scroll.visibleRows == top)
        clock.advance(by: SidebarScroll.scrollRest)
        try await until { scroll.visibleRows != top }
        #expect(scroll.visibleRows?.contains(0) == false)
    }

    /// Another space shown mid-scroll counts at once, and the scroll left behind never does.
    @MainActor @Test func aSwitchMidScrollDoesNotWaitForTheRest() async throws {
        let next = SpaceID(host: HostID(rawValue: "h"), local: "next")
        let clock = ManualClock()
        let scroll = SidebarScroll(clock: clock)
        let window = TestWindow(size: NSSize(width: 520, height: 300))
        window.contentView = NSHostingView(rootView: HStack(spacing: 0) {
            Fixture(scroll: scroll)
            GrowingFixture(scroll: scroll, rows: Rows()).environment(\.sidebarPage, next)
        })
        window.show()
        defer { window.close() }
        try await until { scroll.visibleRows != nil && scroll.hasRows(next) }
        let table = try #require(tables(in: window.contentView!).first { $0.numberOfRows == 60 })
        table.enclosingScrollView?.contentView.scroll(to: NSPoint(x: 0, y: 700))
        await clock.waitForSleepers()
        scroll.show(next)
        try await until { scroll.visibleRows == 0..<3 }
        clock.advance(by: SidebarScroll.scrollRest)
        try await Task.sleep(for: .milliseconds(50))
        #expect(scroll.visibleRows == 0..<3)
    }

    @MainActor private func tables(in view: NSView) -> [NSTableView] {
        (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap { tables(in: $0) }
    }

    /// #1581: the space sliding out is no longer what a reveal scrolls.
    @MainActor @Test func aPageThatIsLeavingIsForgotten() async throws {
        let scroll = SidebarScroll()
        let window = TestWindow(size: NSSize(width: 260, height: 300))
        window.contentView = NSHostingView(rootView: Fixture(scroll: scroll))
        window.show()
        defer { window.close() }
        try await until { scroll.visibleRows != nil }
        scroll.show(SpaceID(host: HostID(rawValue: "h"), local: "next"))
        scroll.reveal(50, animated: false)
        try await until { scroll.visibleRows == nil }
        // Straight back: its List may still be there, and none of its rows says so.
        scroll.show(nil)
        try await until { scroll.visibleRows?.lowerBound == 0 }
        #expect(scroll.visibleRows?.contains(50) == false, "the reveal was the other page's")
        scroll.reveal(50, animated: false)
        try await until { scroll.visibleRows?.contains(50) == true }
    }

    /// A swipe draws the next space's List beside the shown one: it counts once its space is shown, without a new row.
    @MainActor @Test func theNextPagesListCountsOnceItIsShown() async throws {
        let next = SpaceID(host: HostID(rawValue: "h"), local: "next")
        let scroll = SidebarScroll()
        let window = TestWindow(size: NSSize(width: 520, height: 300))
        window.contentView = NSHostingView(rootView: HStack(spacing: 0) {
            Fixture(scroll: scroll)
            GrowingFixture(scroll: scroll, rows: Rows()).environment(\.sidebarPage, next)
        })
        window.show()
        defer { window.close() }
        try await until { scroll.visibleRows?.lowerBound == 0 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(scroll.visibleRows != 0..<3)
        scroll.show(next)
        try await until { scroll.visibleRows == 0..<3 }
    }

    private struct GrowingFixture: View {
        let scroll: SidebarScroll
        let rows: Rows

        var body: some View {
            List {
                ForEach(0..<rows.count, id: \.self) { row in
                    Text("row \(row)").background(SidebarScrollProbe(scroll: scroll))
                }
            }
            .listStyle(.sidebar)
        }
    }

    @MainActor @Observable final class Rows {
        var count = 3
    }

    /// A List shorter than its view keeps its table's frame when rows arrive.
    @MainActor @Test func aRowAddedToAShortListIsVisible() async throws {
        let scroll = SidebarScroll()
        let rows = Rows()
        let window = TestWindow(size: NSSize(width: 260, height: 600))
        window.contentView = NSHostingView(rootView: GrowingFixture(scroll: scroll, rows: rows))
        window.show()
        defer { window.close() }
        try await until { scroll.visibleRows == 0..<3 }

        rows.count = 5
        try await until { scroll.visibleRows == 0..<5 }
    }

    @MainActor private func until(_ condition: () -> Bool) async throws {
        while !condition() { try await Task.sleep(for: .milliseconds(20)) }
    }
}
