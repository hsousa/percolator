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

    @MainActor private func until(_ condition: () -> Bool) async throws {
        while !condition() { try await Task.sleep(for: .milliseconds(20)) }
    }
}
