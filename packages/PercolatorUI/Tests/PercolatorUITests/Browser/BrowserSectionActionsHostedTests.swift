#if os(macOS)
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// #1707: a click in Percolator's section of an issue page acts once, in the window in front.
@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserSectionActionsHostedTests {
    private final class Performed {
        var front: [BrowserSectionAction] = []
        var behind = 0
    }

    @Test func onlyTheWindowInFrontActsAndEveryClickCounts() async throws {
        var session = SessionControlsTests.session("s")
        let id = BrowserTabID(host: session.id.host, local: "b")
        session.browserTabs = [BrowserTab(id: id, url: "u")]
        let link = BrowserAgentCursorLayerTests.Link(session: session)
        let store = DaemonStore(connector: BrowserAgentCursorLayerTests.Connector(link: link))
        store.start()
        #expect(await waitUntil { store.session(session.id) != nil })
        let performed = Performed()
        let window = TestWindow(width: 100, height: 100, styleMask: [.borderless])
        defer { window.close() }
        window.contentView = NSHostingView(rootView: VStack {
            Color.clear.onBrowserSectionAction(for: id, in: store) { _ in performed.behind += 1 }.environment(\.appearsActive, false)
            Color.clear.onBrowserSectionAction(for: id, in: store) { performed.front.append($0) }.environment(\.appearsActive, true)
        })
        let item = try #require(WorkItemRecognizer.item(for: "https://github.com/acme/widgets/issues/42"))
        let action = BrowserSectionAction(sessionID: session.id, tabID: id, item: item)
        // Nothing is replayed: again until the views listen.
        while performed.front.isEmpty, !Task.isCancelled {
            link.emit(.browserSectionAction(action))
            await runMainLoop(for: 0.02)
        }
        await runMainLoop(for: 0.1)
        let before = performed.front.count
        link.emit(.browserSectionAction(action))
        while performed.front.count == before, !Task.isCancelled { await runMainLoop(for: 0.02) }
        #expect(performed.front.count == before + 1, "the same click again")
        #expect(performed.front.allSatisfy { $0 == action } && performed.behind == 0)
        await store.stop()
    }
}
#endif
