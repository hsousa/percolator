#if os(macOS)
import AppKit
import PercolatorProtocol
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

    private struct OverviewHost: View {
        let project: ProjectID
        let model: Model

        var body: some View {
            Color.clear.frame(width: 10, height: 10)
                .projectOverviewBar(of: project) {}
                .paneBarSurface(.overview)
                .onPreferenceChange(PaneBarKey.self) { [model] bar in
                    MainActor.assumeIsolated { model.received.append(bar) }
                }
        }
    }

    private static func overviewBar(of project: String) async -> PaneBarContent? {
        let model = Model()
        let window = TestWindow(width: 300, height: 200)
        window.contentView = NSHostingView(rootView: OverviewHost(
            project: ProjectID(host: HostID(rawValue: "h"), local: project), model: model))
        window.show()
        while model.received.compactMap(\.self).isEmpty, !Task.isCancelled { await runMainLoop(for: 0.02) }
        window.close()
        return model.received.compactMap(\.self).first
    }

    /// The workspace drops its stored controls when it switches project (#1636), and SwiftUI reports only a changed
    /// value: equal ones would leave the next project's Overview without its gear.
    @Test func eachProjectsOverviewPublishesItsOwnControls() async {
        let first = await Self.overviewBar(of: "a"), again = await Self.overviewBar(of: "a"), second = await Self.overviewBar(of: "b")
        #expect(first?.surface == .overview && first == again)
        #expect(first != second)
    }
}
#endif
