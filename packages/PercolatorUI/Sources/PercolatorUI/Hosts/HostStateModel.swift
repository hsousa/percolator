import Foundation
import PercolatorClient
import PercolatorProtocol

/// Where a remote host stands, as a window shows it: nothing (connected), a warning that doesn't hide its content (a
/// host-id conflict), or a state that replaces its sessions (no stale sessions while it isn't connected). Shared by the
/// Mac and iOS apps; the copy takes the device word (`device: "Mac"|"iPhone"`).
public enum HostStateModel: Equatable, Sendable {
    case none
    /// Not connected yet (`attempt` 0) or reconnecting with backoff after `attempt` failures.
    case offline(attempt: Int, name: String)
    /// The host doesn't know this device yet: the person approves `code` on the host.
    case awaitingApproval(code: String, name: String)
    case pairingDenied(name: String)
    case pairingExpired(name: String)
    /// The host's key isn't the pinned one: nothing connects until the person re-trusts it.
    case hostKeyChanged(name: String)
    case notAuthorized(name: String)
    /// Only an update on that host fixes it (a client can't replace a remote daemon).
    case versionMismatch(name: String)
    /// The host is newer than this app accepts (ADR 0036): only updating this app fixes it.
    case appOutdated(name: String)
    /// The host reported another pairing code than the one this device derived: nothing was pinned.
    case codeMismatch(name: String)
    /// Connected, but the host reports the same `HostID` as This Mac or another connected remote.
    case hostIDConflict(name: String)

    /// `update`: update this app (the Mac's updater, the iPhone's TestFlight).
    public enum Action: Equatable, Sendable { case retry, edit, remove, retrust, update }

    /// `status` is the connection's report (`HostConnection.status`), `connection` its store's state: a `.connected`
    /// report whose store lost its link reads as offline.
    public static func make(
        status: RemoteHostStatus, connection: DaemonStore.Connection, name: String, hostIDConflict: Bool = false
    ) -> HostStateModel {
        switch status {
        case .connected:
            guard case .connected = connection else { return .offline(attempt: attempt(connection), name: name) }
            return hostIDConflict ? .hostIDConflict(name: name) : .none
        case .connecting: return .offline(attempt: attempt(connection), name: name)
        case .awaitingPairing(let info): return .awaitingApproval(code: info.code, name: name)
        case .hostKeyChanged: return .hostKeyChanged(name: name)
        case .pairingDenied: return .pairingDenied(name: name)
        case .pairingExpired: return .pairingExpired(name: name)
        case .pairingCodeMismatch: return .codeMismatch(name: name)
        // A refused invitation: its token is gone, so Retry pairs the ordinary way.
        // `.deviceKeyUnusable`: only a client with a key record (iOS) reports it.
        case .notAuthorized, .invitationExpired, .invitationUsed, .invitationInvalid, .deviceKeyUnusable: return .notAuthorized(name: name)
        case .versionMismatch: return .versionMismatch(name: name)
        case .appOutdated: return .appOutdated(name: name)
        }
    }

    /// The state of `host`; This Mac never has one (the Mac's `ConnectionBanner` speaks for it).
    @MainActor public init(_ host: HostConnection) {
        guard host.ref != .local else {
            self = .none
            return
        }
        self = Self.make(
            status: host.status, connection: host.store.connection, name: host.name, hostIDConflict: host.hostIDConflict
        )
    }

    private static func attempt(_ connection: DaemonStore.Connection) -> Int {
        if case .reconnecting(let attempt) = connection { attempt } else { 0 }
    }

    /// A host that was connected and is trying again (not the first connect): a shown remote browser tab stays up and
    /// shows its own reconnecting state.
    public var isReconnecting: Bool {
        if case .offline(let attempt, _) = self { attempt > 0 } else { false }
    }

    /// Whether a window shows this instead of the host's projects and sessions.
    public var replacesContent: Bool {
        switch self {
        case .none, .hostIDConflict: false
        default: true
        }
    }

    /// `replacesContent` for a view that may already show this host's content (`showedContent`), `connection` the host
    /// store's state: while the store makes its first attempt (`.connecting`: a restart) or the first redial of a lost
    /// link (`.reconnecting(attempt: 1)`: a kept link found dead on return, #1196) the last-known content stays, updated
    /// live once the link is back, and the status line says what is going on. A failed redial (`attempt` > 1), a quit
    /// daemon (`.stopped`) or a state the person must act on replaces it.
    public func replacesContent(showedContent: Bool, connection: DaemonStore.Connection) -> Bool {
        guard replacesContent else { return false }
        guard showedContent, case .offline = self else { return true }
        switch connection {
        case .connecting, .reconnecting(attempt: 1): return false
        default: return true
        }
    }

    public var actions: [Action] {
        switch self {
        case .none, .hostIDConflict: []
        case .offline, .pairingDenied, .pairingExpired, .notAuthorized, .codeMismatch: [.retry, .edit, .remove]
        case .awaitingApproval: [.edit, .remove]
        case .hostKeyChanged: [.retrust, .edit, .remove]
        case .versionMismatch: [.retry, .remove]
        case .appOutdated: [.update, .retry, .remove]
        }
    }

    /// Still trying by itself (a spinner rather than a warning).
    public var showsProgress: Bool {
        switch self {
        case .offline, .awaitingApproval: true
        default: false
        }
    }

    /// The pairing code to compare with the host's screen.
    public var code: String? {
        if case .awaitingApproval(let code, _) = self { code } else { nil }
    }

    public var title: String {
        switch self {
        case .none: ""
        case .offline(0, let name): String(localized: "Connecting to \(name)…", bundle: #bundle)
        case .offline(_, let name): String(localized: "\(name) is offline", bundle: #bundle)
        case .awaitingApproval: String(localized: "Waiting for approval", bundle: #bundle)
        case .pairingDenied: String(localized: "Pairing denied", bundle: #bundle)
        case .pairingExpired: String(localized: "Pairing expired", bundle: #bundle)
        case .hostKeyChanged: String(localized: "Host identity changed", bundle: #bundle)
        case .notAuthorized: String(localized: "Not authorized", bundle: #bundle)
        case .versionMismatch(let name): String(localized: "Update Percolator on \(name)", bundle: #bundle)
        case .appOutdated(let name): String(localized: "Update Percolator to connect to \(name)", bundle: #bundle)
        case .codeMismatch: String(localized: "Pairing codes didn't match", bundle: #bundle)
        case .hostIDConflict: String(localized: "Duplicate host id", bundle: #bundle)
        }
    }

    /// What is going on, naming this client as "this <device>" (`"Mac"`, `"iPhone"`).
    public func detail(device: String) -> String {
        switch self {
        case .none: ""
        case .offline(0, let name): String(localized: "Waiting for \(name) to answer.", bundle: #bundle)
        case .offline(let attempt, _): String(localized: "Reconnecting… (attempt \(attempt)). Retry to try again now.", bundle: #bundle)
        case .awaitingApproval(_, let name):
            String(localized: "Approve on \(name). Both screens must show the same code:", bundle: #bundle)
        case .pairingDenied(let name): String(localized: "\(name) declined this \(device). Retry to ask again.", bundle: #bundle)
        case .pairingExpired(let name): String(localized: "Nobody approved on \(name) in time. Retry to ask again.", bundle: #bundle)
        case .hostKeyChanged(let name):
            String(
                localized: """
                \(name) presented another key than the one this \(device) trusts: it may have been reinstalled, or another \
                machine may be answering. Re-trust it only if you know why it changed.
                """,
                bundle: #bundle
            )
        case .notAuthorized(let name): String(localized: "\(name) refused this \(device). Retry to pair again.", bundle: #bundle)
        case .versionMismatch(let name):
            String(localized: "\(name) runs an older Percolator than this \(device) accepts. Update it there; this \(device) reconnects by itself.", bundle: #bundle)
        case .appOutdated(let name):
            String(localized: "\(name) runs a newer Percolator than this \(device) accepts. Update Percolator here; it reconnects by itself.", bundle: #bundle)
        case .codeMismatch(let name):
            String(
                localized: "The code \(name) reported isn't the one this \(device) showed: someone may be in the middle. Nothing was trusted.",
                bundle: #bundle
            )
        case .hostIDConflict: String(localized: "Another host reports the same host id; sessions may be confusing.", bundle: #bundle)
        }
    }
}
