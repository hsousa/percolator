import AppKit
import PercolatorUI
import SwiftUI
import Testing

@MainActor @Suite(.timeLimit(.minutes(1))) struct NativeSelectionSuppressorHostedTests {
    private struct Harness: View {
        @State var selection: Int? = 1
        var body: some View {
            NavigationSplitView {
                List(selection: $selection) {
                    ForEach(0..<4, id: \.self) { index in
                        Text("Row \(index)").tag(index).background(NativeSelectionSuppressor())
                    }
                }
                .listStyle(.sidebar)
            } detail: {
                Text("Detail")
            }
        }
    }

    private static func tables(in view: NSView) -> [NSTableView] {
        (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap { tables(in: $0) }
    }

    @Test func aHostedListLosesItsNativeSelectionHighlight() async throws {
        let window = TestWindow(size: NSSize(width: 600, height: 400))
        window.contentView = NSHostingView(rootView: Harness())
        window.show()
        defer {
            // Tear the hosting view down inside this test (#881): closing with it still attached left its List's
            // AppKit objects to be released by a later suite's main-queue job (objc_release crash in the test host).
            window.orderOut(nil)
            window.contentView = nil
        }
        var found: [NSTableView] = []
        _ = await waitFor {
            found = Self.tables(in: window.contentView!)
            return !found.isEmpty && found.allSatisfy { $0.selectionHighlightStyle == .none }
        }
        // If SwiftUI stops using a table, fail loudly rather than pass vacuously.
        #expect(!found.isEmpty)
        #expect(found.allSatisfy { $0.selectionHighlightStyle == .none })
        found = []
        window.orderOut(nil)
        window.contentView = nil
        // Let the main-queue jobs SwiftUI queued for the torn-down view run before the next suite starts.
        for _ in 0..<20 { await Task.yield() }
    }
}
