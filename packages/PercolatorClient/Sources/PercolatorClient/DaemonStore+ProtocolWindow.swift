import Foundation
import PercolatorProtocol

/// The protocol window on the client side (ADR 0036): what the connected daemon supports, and the silent replacement of
/// an older local daemon this app still accepts.
extension DaemonStore {
    /// Whether the connected daemon knows request `method` (`ProtocolFeature`): UI hides what it predates. True while not
    /// connected (nothing is sent then anyway) and for any method without an entry.
    public func supports(method: String) -> Bool {
        guard let peerProtocol else { return true }
        return ProtocolFeature.isSupported(method: method, byPeer: peerProtocol)
    }

    /// This app's window (`appProtocol` stands in a newer app in tests).
    var appWindow: ProtocolWindow { ProtocolVersion.window(speaking: appProtocol) }

    /// The local app's store (the one with a replace hook) connected to an older daemon inside the window: used at once,
    /// and asked once per link to restart when its agents are idle (`daemon.shutdown` restart + whenIdle, ADR 0006), so
    /// the app's own daemon takes over without a prompt. Waits while a terminal runs (a restart ends it): checked again
    /// on every session change. Never a newer daemon, a remote host, or the menu bar helper (no hook).
    func restartOlderDaemonWhenIdle() {
        guard onVersionMismatchIsSet, !olderDaemonRestartAsked, let peerProtocol, peerProtocol < appProtocol, link != nil else { return }
        let terminalRunning = sessionStore.values.contains { session in
            session.status != .archived && session.terminals.contains { $0.state == .running }
        }
        guard !terminalRunning else { return }
        olderDaemonRestartAsked = true
        Task { [weak self] in try? await self?.shutdownDaemon(restart: true, whenIdle: true) }
    }
}

extension MismatchInfo {
    /// Which side of this refusal must update, from the app's side: `.this` = this app, `.peer` = the daemon/host. A daemon
    /// that sent no details (before 26) reads as the outdated one.
    public func outdated(app: ProtocolWindow = ProtocolVersion.window) -> ProtocolWindow.Outdated {
        guard let details else { return .peer }
        return app.outdated(against: details.window) ?? .peer
    }
}
