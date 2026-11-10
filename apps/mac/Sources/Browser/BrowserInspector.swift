import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Show/Hide Web Inspector (#417) for a daemon tab: the ⋯ menu's `browser-menu-inspector` and Session > ⌥⌘I. This Mac
/// only (a remote tab's inspector video waits for #418); only while connected (never while the host reconnects). The
/// daemon owns the inspector: open/close are requests and the docked pane follows `BrowserTab.inspector` (closed by the
/// daemon = gone, never reopened).
enum BrowserInspectorCommand {
    static func isOpen(_ tab: BrowserTab?) -> Bool { tab?.inspector != nil }

    static func title(_ tab: BrowserTab?) -> String {
        isOpen(tab) ? String(localized: "Hide Web Inspector") : String(localized: "Show Web Inspector")
    }

    static func isEnabled(_ tab: BrowserTab?, isLocal: Bool, connection: DaemonStore.Connection) -> Bool {
        guard tab != nil, isLocal, case .connected = connection else { return false }
        return true
    }

    /// Opens or closes `tab`'s inspector (from its mirrored state); a refusal shows in the window's alert.
    @MainActor
    static func toggle(_ tab: BrowserTab, store: DaemonStore, scene: SceneModel) {
        let id = tab.id, open = !isOpen(tab)
        Task {
            do {
                if open { try await store.openBrowserInspector(id) } else { try await store.closeBrowserInspector(id) }
            } catch {
                scene.errorMessage = ErrorMessage.text(for: error)
            }
        }
    }
}

/// The page with the tab's inspector docked below it while `BrowserTab.inspector` is set; the page view keeps its
/// identity when the inspector comes and goes (no surface re-made).
struct BrowserInspectorSplitView<Page: View, Inspector: View>: View {
    let tabID: BrowserTabID
    let showsInspector: Bool
    let splits: BrowserInspectorSplits
    @ViewBuilder let page: () -> Page
    @ViewBuilder let inspector: () -> Inspector
    /// The inspector height when the drag began (nil = no drag).
    @State private var dragStart: CGFloat?

    var body: some View {
        GeometryReader { proxy in
            let total = proxy.size.height
            let height = BrowserInspectorSplit.inspectorHeight(fraction: splits.fraction(for: tabID), total: total)
            VStack(spacing: 0) {
                page()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if showsInspector {
                    divider(height: height, total: total)
                    inspector()
                        .frame(maxWidth: .infinity)
                        .frame(height: height)
                }
            }
        }
    }

    private func divider(height: CGFloat, total: CGFloat) -> some View {
        ZStack {
            Color.clear
            Divider()
        }
        .frame(maxWidth: .infinity)
        .frame(height: BrowserInspectorSplit.dividerThickness)
        .contentShape(Rectangle())
        .pointerStyle(.rowResize)
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    let start = dragStart ?? height
                    if dragStart == nil { dragStart = start }
                    splits.set(BrowserInspectorSplit.fraction(inspectorHeight: start - drag.translation.height, total: total), for: tabID)
                }
                .onEnded { _ in dragStart = nil }
        )
        .accessibilityElement()
        .accessibilityLabel(Text("Web Inspector divider"))
        .accessibilityValue(Text(verbatim: "\(Int((splits.fraction(for: tabID) * 100).rounded()))%"))
        .accessibilityAdjustableAction { direction in
            let current = splits.fraction(for: tabID)
            switch direction {
            case .increment: splits.set(current + BrowserInspectorSplit.step, for: tabID)
            case .decrement: splits.set(current - BrowserInspectorSplit.step, for: tabID)
            @unknown default: break
            }
        }
        .accessibilityIdentifier("browser-inspector-divider")
    }
}

/// The inspector surface (its own `BrowserTabModel`, `surface: .inspector`), leased while the inspector is docked.
struct BrowserInspectorPane: View {
    let tabID: BrowserTabID
    let session: Session
    let scene: SceneModel
    let host: HostScope
    @State private var lease: SessionLease<BrowserTabModel>?

    var body: some View {
        ZStack {
            if let model = lease?.session {
                BrowserSurfaceHost(model: model, onFocus: focusHandler())
                if model.contextID == nil {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityIdentifier("browser-inspector-loading")
                }
            } else {
                Color.clear
            }
        }
        .onAppear {
            if lease == nil {
                lease = SessionLease.acquire(BrowserTabKey(session: session.id, tab: tabID, surface: .inspector), from: host.browserTabs)
            }
        }
        .onDisappear {
            lease?.release()
            lease = nil
        }
    }

    /// The inspector focused = the tab focused (Session menu commands act on the tab).
    private func focusHandler() -> @MainActor () -> Void {
        let store = host.store
        let sessionID = session.id
        return scene.browserFocusHandler(tabID) { [weak store] in store?.session(sessionID) }
    }
}
