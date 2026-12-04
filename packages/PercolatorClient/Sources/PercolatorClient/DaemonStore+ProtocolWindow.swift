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
    /// and asked once per link to restart when its agents are idle without holding new work (`daemon.shutdown` restart +
    /// whenIdle + holdNewWork false, ADR 0006/0040), so the app's own daemon takes over without a prompt or a pause.
    /// Waits while a terminal runs (a restart ends it): checked again on every session change. Never a newer daemon, a
    /// remote host, or the menu bar helper (no hook). A daemon that would hold all work is never asked: like a waiting
    /// terminal or a cancelled drain, `olderDaemonUpdatePending` lets the person ask.
    func restartOlderDaemonWhenIdle() {
        guard isOlderLocalDaemon, !olderDaemonRestartAsked, !olderDaemonDrainHolds, !terminalRunning else { return }
        olderDaemonRestartAsked = true
        Task { [weak self] in try? await self?.shutdownDaemon(restart: true, whenIdle: true, holdNewWork: false) }
    }

    /// The local app's store connected to an older daemon, no drain running, and nothing will ask it on its own: it
    /// predates non-holding drains (`olderDaemonDrainHolds`), a terminal runs, or the automatic drain was cancelled.
    /// The person decides when it restarts (#1248).
    public var olderDaemonUpdatePending: Bool {
        guard isOlderLocalDaemon, drain == nil else { return false }
        return olderDaemonDrainHolds || olderDaemonDrainSeen || terminalRunning
    }

    /// The connected older daemon can only drain by holding all new work (before `DaemonDrain.firstNonHoldingProtocol`).
    public var olderDaemonDrainHolds: Bool {
        guard isOlderLocalDaemon, let peerProtocol else { return false }
        return peerProtocol < DaemonDrain.firstNonHoldingProtocol
    }

    /// A restart would end a running terminal.
    private var terminalRunning: Bool {
        sessionStore.values.contains { session in
            session.status != .archived && session.terminals.contains { $0.state == .running }
        }
    }

    /// Connected, as the local app's store, to a daemon older than this app.
    private var isOlderLocalDaemon: Bool {
        guard onVersionMismatchIsSet, link != nil, let peerProtocol else { return false }
        return peerProtocol < appProtocol
    }

    /// Retargets the running drain to hold new work until the restart or let it run (`daemon.shutdown` with whenIdle,
    /// keeping its action). Throws `notFound` when no drain runs, the daemon's refusal otherwise.
    public func setDrainHold(_ holds: Bool) async throws {
        guard let drain else {
            throw ProtocolError(code: .notFound, message: String(localized: "The daemon isn't waiting to restart."))
        }
        try await shutdownDaemon(restart: drain.action == .restart, whenIdle: true, holdNewWork: holds)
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
