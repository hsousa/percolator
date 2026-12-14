import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A terminal tab (#443): holds the terminal's shared `TerminalSession` (`TerminalSessionRegistry`) while in a window and
/// draws the shared `TerminalSurfaceView` (SwiftTerm's UIKit view, its modifier bar over the keyboard). An exited shell
/// keeps its scrollback and offers Restart; a terminal the session no longer lists says it closed. Keyed `.id` per scope +
/// terminal by the workspace.
struct TerminalTab: View {
    let terminalID: TerminalID
    let session: Session
    let scope: HostScope
    @Binding var scene: ClientSceneState
    /// Restarts the exited shell (`WorkspaceActions.restart`); true when it did.
    let restart: @MainActor (TerminalID) async -> Bool
    @State private var lease: SessionLease<TerminalSession>?
    /// Decided once, when the tab is first in a window: a later focus change must not bring the keyboard up again.
    @State private var wantsFocus: Bool?

    private var info: TerminalInfo? { session.terminals.first { $0.id == terminalID } }

    var body: some View {
        VStack(spacing: 0) {
            if info?.state == .exited {
                HStack {
                    Text("The shell exited.").accessibilityIdentifier("terminal-exited")
                    Spacer()
                    Button("Restart Terminal") { restartShell() }.accessibilityIdentifier("terminal-restart")
                }
                .padding(Spacing.s)
                .background(.quaternary.opacity(0.5))
            }
            ZStack {
                Color.clear
                if info == nil {
                    ContentUnavailableView("Terminal Closed", systemImage: "xmark.circle")
                        .emptyStateFill()
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("terminal-closed")
                } else if let terminalSession = lease?.session {
                    TerminalSurfaceView(
                        session: terminalSession, wantsFocus: wantsFocus ?? false,
                        onFocusGained: { [session, id = terminalID] in
                            if scene.focus(in: session) != .terminal(id) { scene.setFocus(.terminal(id), in: session) }
                        }
                    )
                }
            }
        }
        // In a window, never `onAppear`/`onDisappear` (#1280: a stray disappear left a surface blank on screen).
        .whileInWindow { attached in
            if attached { acquire() } else { release() }
        }
    }

    private func acquire() {
        guard lease == nil, info != nil else { return }
        if wantsFocus == nil { wantsFocus = scene.focus(in: session) == .terminal(terminalID) }
        lease = SessionLease.acquire(terminalID, from: scope.terminalSessions)
    }

    private func release() {
        guard let held = lease else { return }
        lease = nil
        held.release()
    }

    private func restartShell() {
        Task {
            guard await restart(terminalID) else { return }
            // The old stream ended with the shell; a fresh attach replays the scrollback and then the new shell.
            lease?.session.reattach()
        }
    }
}
