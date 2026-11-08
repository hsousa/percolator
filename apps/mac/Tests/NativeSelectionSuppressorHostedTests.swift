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
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: Harness())
        window.orderFront(nil)
        defer { window.close() }
        var found: [NSTableView] = []
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(50))
            found = Self.tables(in: window.contentView!)
            if !found.isEmpty, found.allSatisfy({ $0.selectionHighlightStyle == .none }) { break }
        }
        // If SwiftUI stops using a table, fail loudly rather than pass vacuously.
        #expect(!found.isEmpty)
        #expect(found.allSatisfy { $0.selectionHighlightStyle == .none })
    }
}
