import PercolatorClient
import PercolatorProtocol
import SwiftUI

extension View {
    /// Runs `perform` when this device's person clicked Show Session or Start Session in Percolator's section of the issue page
    /// in `tab` (#1707), while the window is the active one: another window may show the same tab.
    public func onBrowserSectionAction(
        for tab: BrowserTabID, in store: DaemonStore, perform: @escaping @MainActor (BrowserSectionAction) -> Void
    ) -> some View {
        modifier(BrowserSectionActionFollow(tab: tab, store: store, perform: perform))
    }
}

private struct BrowserSectionActionFollow: ViewModifier {
    struct Source: Hashable {
        let tab: BrowserTabID
        let store: ObjectIdentifier
    }

    /// Two clicks can ask for the same thing.
    struct Click: Equatable {
        let count: Int
        let action: BrowserSectionAction
    }

    let tab: BrowserTabID
    let store: DaemonStore
    let perform: @MainActor (BrowserSectionAction) -> Void
    @State private var click: Click?
    @Environment(\.appearsActive) private var appearsActive

    func body(content: Content) -> some View {
        content
            .task(id: Source(tab: tab, store: ObjectIdentifier(store))) {
                for await action in store.browserSectionActions(for: tab) {
                    click = Click(count: (click?.count ?? 0) + 1, action: action)
                }
            }
            // Here, not in the task: it holds the view of when it began.
            .onChange(of: click) { _, click in
                if let click, appearsActive { perform(click.action) }
            }
    }
}
