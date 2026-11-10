import PercolatorClient
import PercolatorUI
import SwiftUI

extension EnvironmentValues {
    /// The shown host is reconnecting: its host panes keep their content but refuse edits (never queued).
    @Entry var hostPaneReadOnly = false
}

/// What a Settings host pane shows for the picked host.
enum HostPaneDisplay: Equatable, Sendable {
    /// The host's `HostStateView` (with the state's actions).
    case state
    /// The pane itself; `readOnly` while the host reconnects.
    case content(readOnly: Bool)

    var showsContent: Bool { self != .state }

    /// `state` is the host's `HostStateModel`, `connection` its store's state, `showedContent` whether this pane was
    /// already showing this host's content. A remote that drops and reconnects (`HostStateModel.isReconnecting`) keeps
    /// the content it showed, read-only, so an open sheet (a sign-in, a pairing code) survives a brief drop; a host
    /// picked while it is already unreachable shows its state. This Mac never has a state: read-only while reconnecting.
    static func make(state: HostStateModel, connection: DaemonStore.Connection, showedContent: Bool) -> HostPaneDisplay {
        if !state.replacesContent { return .content(readOnly: isReconnecting(connection)) }
        if state.isReconnecting, showedContent { return .content(readOnly: true) }
        return .state
    }

    static func isReconnecting(_ connection: DaemonStore.Connection) -> Bool {
        if case .reconnecting = connection { true } else { false }
    }
}

/// A Settings host pane for the picked host: its `HostStateView` while the host isn't reachable, else `content` with
/// that host's scope (`HostPaneDisplay`).
struct HostPaneContainer<Content: View>: View {
    private struct Shown: Equatable {
        let ref: HostRef
        let showsContent: Bool
    }

    @Environment(AppModel.self) private var app
    @ViewBuilder let content: (HostScope) -> Content
    /// The host whose content this pane last showed (nil while it shows a state).
    @State private var contentHost: HostRef?

    var body: some View {
        let scope = app.shownScope(for: app.settingsHost)
        let display = HostPaneDisplay.make(
            state: HostStateModel(scope.connection), connection: scope.store.connection,
            showedContent: contentHost == scope.ref
        )
        Group {
            switch display {
            case .state:
                HostStateView(connection: scope.connection)
            case .content(let readOnly):
                content(scope)
                    .environment(\.hostPaneReadOnly, readOnly)
            }
        }
        .onChange(of: Shown(ref: scope.ref, showsContent: display.showsContent), initial: true) { _, shown in
            contentHost = shown.showsContent ? shown.ref : nil
        }
    }
}
