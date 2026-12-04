#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import PercolatorUI

/// #1264: a surface's `.paneBar` reaches the host through `PaneBarKey`: published once, again when its key changes, and
/// gone (nil) with the surface; the host draws the published view (44 pt group, button and ⋯ menu).
@MainActor @Suite(.timeLimit(.minutes(1))) struct PaneBarHostedTests {
    @MainActor @Observable final class Model {
        var key = 1
        var shows = true
        var received: [PaneBarContent?] = []
    }

    private struct Host: View {
        let model: Model

        var body: some View {
            VStack {
                if model.shows {
                    Color.clear.frame(width: 10, height: 10)
                        .paneBar(id: "surface", key: model.key) {
                            PaneBarGroup {
                                PaneBarButton(systemImage: "house", title: Text(verbatim: "Home"), id: "home") {}
                                PaneBarMenu { Button("Lock") {} }
                            }
                        }
                }
                // The host draws what arrived, as the workspace's bar does.
                if let last = model.received.last, let bar = last { bar.view }
            }
            .onPreferenceChange(PaneBarKey.self) { [model] bar in
                MainActor.assumeIsolated { model.received.append(bar) }
            }
        }
    }

    private static func content(_ key: Int) -> PaneBarContent {
        PaneBarContent(id: AnyHashable("surface"), key: key, view: AnyView(EmptyView()))
    }

    @Test func publishesOnChangeOfItsKeyAndClearsWithTheSurface() async {
        let model = Model()
        let window = TestWindow(width: 300, height: 200)
        window.contentView = NSHostingView(rootView: Host(model: model))
        window.show()
        while model.received.compactMap(\.self).isEmpty, !Task.isCancelled { await runMainLoop(for: 0.02) }
        #expect(model.received.compactMap(\.self).first == Self.content(1))

        model.key = 2
        while model.received.last != .some(Self.content(2)), !Task.isCancelled { await runMainLoop(for: 0.02) }
        #expect(model.received.last == .some(Self.content(2)))

        model.shows = false
        while model.received.last != .some(nil), !Task.isCancelled { await runMainLoop(for: 0.02) }
        #expect(model.received.last == .some(nil))
        window.close()
    }
}
#endif
