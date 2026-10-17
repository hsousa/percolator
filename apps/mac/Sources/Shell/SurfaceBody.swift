import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The content of the selected tab. Agent, diff and terminal bodies are placeholders until their surfaces land
/// (Plan 5, Plan 6 and the SwiftTerm terminal view); the shell around them is real.
struct SurfaceBody: View {
    @Environment(AppModel.self) private var app
    let surface: Surface?
    let session: Session
    let scene: SceneModel

    var body: some View {
        switch surface {
        case nil:
            ContentUnavailableView(
                "No Open Tabs", systemImage: "rectangle.dashed",
                description: Text("Press ⌘D for the diff or ⌘T for a terminal.")
            )
        case .agent?:
            ContentUnavailableView(
                "Agent", systemImage: "sparkles", description: Text("The conversation surface arrives in Plan 5.")
            )
        case .diff?:
            ContentUnavailableView(
                "Diff", systemImage: "plusminus", description: Text("The diff surface arrives in Plan 6.")
            )
        case .terminal(let id)?:
            terminal(id)
        case .unknown(let kind, _)?:
            ContentUnavailableView(
                "Unsupported Tab", systemImage: "questionmark.square.dashed",
                description: Text("This version of Percolator can't show a \(kind) tab.")
            )
        }
    }

    @ViewBuilder
    private func terminal(_ id: TerminalID) -> some View {
        if let info = session.terminals.first(where: { $0.id == id }) {
            VStack(spacing: Spacing.m) {
                Image(systemName: "apple.terminal").font(.largeTitle).foregroundStyle(.secondary)
                Text(info.name).font(.headline)
                Text(info.cwd).font(.callout.monospaced()).foregroundStyle(.secondary)
                if info.restoredAt != nil {
                    Text("Restored after a daemon restart: this is a new shell.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if info.state == .exited {
                    Button("Restart Terminal") {
                        Task { await WorkspaceActions(store: app.store, scene: scene).restart(id) }
                    }
                    .accessibilityIdentifier("terminal-restart")
                }
                Text("Terminal output arrives with the SwiftTerm surface.").font(.caption).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView("Terminal Closed", systemImage: "xmark.circle")
        }
    }
}
