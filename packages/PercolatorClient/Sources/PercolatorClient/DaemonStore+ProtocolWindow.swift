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

    /// The local app's store (the one with a replace hook) connected to an older daemon inside the window, or to one on
    /// this protocol that runs an older build or a stale executable (#1259): used at once, and asked once per link to
    /// restart when its agents are idle without holding new work (`daemon.shutdown` restart + whenIdle + holdNewWork
    /// false, ADR 0006/0040), so the app's own daemon takes over without a prompt or a pause. Waits while a terminal runs
    /// (a restart ends it): checked again on every session change. Never a newer daemon that isn't stale, a remote host,
    /// or the menu bar helper (no hook). A drain already running is never retargeted (the person may have chosen a quit or a hold). A
    /// daemon that would hold all work is never asked: like a waiting terminal, a cancelled drain, a failed ask or an
    /// update restart the store gives up on (`updateRestartGivenUp`), `olderDaemonUpdatePending` lets the person ask.
    func restartOlderDaemonWhenIdle() {
        guard let replacement = localReplacement, drain == nil, !olderDaemonRestartAsked, !olderDaemonDrainHolds, !terminalRunning,
              !updateRestartGivenUp(replacement)
        else { return }
        if replacement != .olderProtocol { updateRestartsAsked += 1 }
        if replacement == .olderBuild { olderBuildAsked = peerDaemonVersion }
        olderDaemonRestartAsked = true
        let link = linkGeneration
        Task { [weak self] in
            do {
                try await self?.shutdownDaemon(restart: true, whenIdle: true, holdNewWork: false)
            } catch {
                guard let self, self.linkGeneration == link else { return }
                self.olderDaemonAskFailed = true
            }
        }
    }

    /// An update restart (#1259) the store no longer asks on its own: past `maxUpdateRestarts`, or the same older build
    /// came back after its restart. An older protocol is never given up.
    private func updateRestartGivenUp(_ replacement: LocalDaemonReplacement) -> Bool {
        switch replacement {
        case .olderProtocol: false
        case .staleExecutable: updateRestartsAsked >= Self.maxUpdateRestarts
        case .olderBuild: updateRestartsAsked >= Self.maxUpdateRestarts || (olderBuildAsked != nil && olderBuildAsked == peerDaemonVersion)
        }
    }

    /// Automatic restarts per app run for an older build or a stale executable (#1259). launchd resolves the daemon by
    /// bundle id and may start an update's unpacked copy again. That one runs the installed daemon instead (#1611); when
    /// it can't (or predates that) the store asks again on the next link, then leaves it to the person: never a loop.
    public static let maxUpdateRestarts = 3

    /// The local app's store connected to a daemon it would replace (`localReplacement`), no drain running, and nothing
    /// will ask it on its own: it predates non-holding drains (`olderDaemonDrainHolds`), a terminal runs, the automatic
    /// drain was cancelled, the ask failed, or the store gave an update restart up. The person decides when it restarts (#1248).
    public var olderDaemonUpdatePending: Bool {
        guard let replacement = localReplacement, drain == nil else { return false }
        if olderDaemonDrainHolds || olderDaemonDrainSeen || terminalRunning || olderDaemonAskFailed { return true }
        return !olderDaemonRestartAsked && updateRestartGivenUp(replacement)
    }

    /// The connected older daemon can only drain by holding all new work (before `DaemonDrain.firstNonHoldingProtocol`).
    public var olderDaemonDrainHolds: Bool {
        guard localReplacement != nil, let peerProtocol else { return false }
        return peerProtocol < DaemonDrain.firstNonHoldingProtocol
    }

    /// A restart would end a running terminal.
    private var terminalRunning: Bool {
        sessionStore.values.contains { session in
            session.status != .archived && session.terminals.contains { $0.state == .running }
        }
    }

    /// Why the local app's store would replace its connected daemon; nil for a current one, a newer one (unless its
    /// executable is stale: an update's unpacked copy may be newer than this app, #1611), a remote host or the menu bar
    /// helper (no hook).
    private var localReplacement: LocalDaemonReplacement? {
        guard onVersionMismatchIsSet, link != nil, let peerProtocol else { return nil }
        if peerProtocol < appProtocol { return .olderProtocol }
        if daemonExecutableStale { return .staleExecutable }
        guard peerProtocol == appProtocol else { return nil }
        if let peerDaemonVersion, let appVersion, AppBuildVersion.isOlder(peerDaemonVersion, than: appVersion) { return .olderBuild }
        return nil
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

/// Why This Mac's store restarts its daemon.
enum LocalDaemonReplacement {
    case olderProtocol
    /// Same protocol, older app version (an update that kept the protocol, #1259).
    case olderBuild
    /// `Welcome.staleExecutable` (#1259).
    case staleExecutable
}

/// Marketing versions (`CFBundleShortVersionString`, the daemon's `Welcome.daemonVersion`) compared numerically. Only
/// dotted numbers compare: "dev" (`swift run`), "?" and test names never read older.
enum AppBuildVersion {
    static func isOlder(_ version: String, than other: String) -> Bool {
        guard let lhs = components(version), let rhs = components(other) else { return false }
        for index in 0..<max(lhs.count, rhs.count) {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            if left != right { return left < right }
        }
        return false
    }

    private static func components(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }
        let numbers = parts.map { part in part.allSatisfy(\.isASCII) && part.allSatisfy(\.isNumber) && !part.isEmpty ? Int(part) : nil }
        guard numbers.allSatisfy({ $0 != nil }) else { return nil }
        return numbers.compactMap { $0 }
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
