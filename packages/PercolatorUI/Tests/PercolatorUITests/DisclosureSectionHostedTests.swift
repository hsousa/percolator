#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import PercolatorUI

/// #186: the plain-button disclosure shows its content only while expanded, and takes it away when collapsed.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DisclosureSectionHostedTests {
    @Observable @MainActor final class Model {
        var expanded = false
        var shown = 0
    }

    struct Harness: View {
        @Bindable var model: Model

        var body: some View {
            VStack {
                DisclosureSection("Headers", isExpanded: $model.expanded, accessibilityID: "test-disclosure") {
                    Color.clear.frame(width: 10, height: 10)
                        .onAppear { model.shown += 1 }
                        .onDisappear { model.shown -= 1 }
                }
            }
        }
    }

    @Test func theContentShowsOnlyWhileExpanded() async {
        let model = Model()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: Harness(model: model))
        await runMainLoop(for: 0.05)
        #expect(model.shown == 0, "collapsed: no content")

        model.expanded = true
        #expect(await waitFor { model.shown == 1 }, "expanded: the content shows")

        model.expanded = false
        #expect(await waitFor { model.shown == 0 }, "collapsed again: the content goes")
    }
}
#endif
