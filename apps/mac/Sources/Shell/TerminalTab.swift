import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Holds the terminal's shared `TerminalSession` (`TerminalSessionRegistry`) while the tab is on screen and shows its
/// output. An exited shell keeps its scrollback and offers Restart.
struct TerminalTab: View {
    let info: TerminalInfo
    let session: Session
    let scene: SceneModel
    let host: HostScope
    @State private var lease: SessionLease<TerminalSession>?
    @AppStorage(TerminalFontSetting.familyKey) private var fontFamily = ""
    @AppStorage(TerminalFontSetting.sizeKey) private var fontSize = TerminalFontSetting.defaultSize
    private var terminalSession: TerminalSession? { lease?.session }
    /// Decided once, when the tab appears: a later focus change must not re-trigger the restore.
    @State private var wantsFocus: Bool?

    /// The stored preference, sanitised (blank family = system monospaced, size clamped).
    private var fontSetting: TerminalFontSetting { TerminalFontSetting(storedFamily: fontFamily, storedSize: fontSize) }

    var body: some View {
        // A stable container: the lifecycle modifiers must sit on a view that exists while `session` is still nil.
        VStack(spacing: 0) {
            if scene.showsRestoreNotice(for: info) {
                HStack(alignment: .firstTextBaseline) {
                    Text("The daemon restarted. Your scrollback is kept; the shell is new, so running programs and shell state are gone.")
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("terminal-restored")
                    Spacer()
                    Button { scene.dismissRestoreNotice(for: info) } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless).help("Dismiss")
                        .accessibilityLabel("Dismiss").accessibilityIdentifier("terminal-restored-dismiss")
                }
                .padding(Spacing.s)
                // Out of the way once the person has had time to read it.
                .task(id: info.restoredAt) {
                    try? await Task.sleep(for: .seconds(20))
                    if !Task.isCancelled { scene.dismissRestoreNotice(for: info) }
                }
            }
            if info.state == .exited {
                HStack {
                    Text("The shell exited.").accessibilityIdentifier("terminal-exited")
                    Button("Restart Terminal") { restart() }.accessibilityIdentifier("terminal-restart")
                    Spacer()
                }
                .padding(Spacing.s)
                .background(.quaternary.opacity(0.5))
            }
            ZStack {
                Color.clear
                if let terminalSession {
                    TerminalSurfaceView(
                        session: terminalSession, wantsFocus: wantsFocus ?? false,
                        onFocusGained: { [scene, session, id = info.id] in scene.setFocus(.terminal(id), in: session) },
                        onOpenLink: host.linkOpener(scene: scene, session: session.id),
                        fontFamily: fontSetting.family, fontSize: fontSetting.size
                    )
                }
            }
        }
        .onAppear {
            guard lease == nil else { return }
            if wantsFocus == nil { wantsFocus = scene.hasFocus(.terminal(info.id), in: session) }
            lease = SessionLease.acquire(info.id, from: host.terminalSessions)
        }
        .onDisappear {
            guard let held = lease else { return }
            lease = nil
            held.release()
        }
    }

    private func restart() {
        Task {
            guard await WorkspaceActions(store: host.store, scene: scene).restart(info.id) else { return }
            // The old stream ended with the shell; a fresh attach replays the scrollback and then the new shell.
            terminalSession?.reattach()
        }
    }
}
