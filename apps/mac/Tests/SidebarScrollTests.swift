import AppKit
import PercolatorUI
import SwiftUI
import Testing
@testable import Percolator_Dev

/// `SidebarScroll` against a real sidebar List: a table row is a List row, and a reveal scrolls it into view.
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
