import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A host's connection at a glance (the host button and its popover rows).
public enum StatusDot: Equatable, Sendable {
    case connected, connecting, offline
    /// The person has to act (approve, re-trust, update) or look (a duplicate host id).
    case attention

    public var color: Color {
        switch self {
        case .connected: .green
        case .connecting: .secondary
        case .offline: .gray
        case .attention: .statusWaiting
        }
    }

    public var label: String {
        switch self {
        case .connected: String(localized: "Connected", bundle: #bundle)
        case .connecting: String(localized: "Connecting", bundle: #bundle)
        case .offline: String(localized: "Offline", bundle: #bundle)
        case .attention: String(localized: "Needs attention", bundle: #bundle)
        }
    }
}

/// What a host button and its popover show: the shown host, the other hosts' activity, a row per host. Shared by the
/// Mac sidebar's host row and the iOS sessions list's toolbar button.
@MainActor
public struct HostButtonModel {
    public struct Row: Identifiable, Equatable {
        public let ref: HostRef
        public let name: String
        public let dot: StatusDot
        public let waiting: Int
        public let unread: Int
        /// Why the host isn't simply connected (nil when it is).
        public let caption: String?
        public let isSelected: Bool
        public var id: HostRef { ref }
    }

    public let shown: HostRef
    public let title: String
    public let dot: StatusDot
    /// Waiting and unread sessions on every host but the shown one.
    public let badge: HostActivity
    public let rows: [Row]

    /// The one number a toolbar badge carries (iOS): the other hosts' waiting and unread sessions together.
    public var badgeCount: Int { badge.waiting + badge.unread }

    /// `selected` is the window's host; one that is no longer known reads as This Mac, or (no local daemon: iOS) the
    /// first host. Nil when there is no host at all (no button).
    public init?(hosts: HostsStore, selected: HostRef) {
        guard let shown = Self.shownHost(in: hosts, selected: selected) else { return nil }
        self.shown = shown.ref
        title = shown.name
        dot = Self.dot(for: Self.state(of: shown))
        badge = hosts.activity(excluding: shown.ref)
        rows = hosts.hosts.map { connection in
            let state = Self.state(of: connection)
            let activity = connection.activity
            return Row(
                ref: connection.ref, name: connection.name, dot: Self.dot(for: state), waiting: activity.waiting,
                unread: activity.unread, caption: Self.caption(for: state), isSelected: connection.ref == shown.ref
            )
        }
    }

    /// The ONE shown-host rule: `selected` while known, else This Mac, else (no local daemon: iOS) the first host.
    public static func shownHost(in hosts: HostsStore, selected: HostRef) -> HostConnection? {
        hosts.connection(for: selected) ?? hosts.local ?? hosts.hosts.first
    }

    /// Every host (This Mac included) through the same mapping as the state view.
    private static func state(of connection: HostConnection) -> HostStateModel {
        HostStateModel.make(
            status: connection.status, connection: connection.store.connection, name: connection.name,
            hostIDConflict: connection.hostIDConflict
        )
    }

    public static func dot(for state: HostStateModel) -> StatusDot {
        switch state {
        case .none: .connected
        case .offline(let attempt, _): attempt == 0 ? .connecting : .offline
        case .awaitingApproval, .pairingDenied, .pairingExpired, .hostKeyChanged, .notAuthorized, .versionMismatch,
             .appOutdated, .codeMismatch, .hostIDConflict: .attention
        }
    }

    // Exhaustive, one case per state: a lookup, not branching.
    public static func caption(for state: HostStateModel) -> String? {
        switch state {
        case .none: nil
        case .offline(0, _): String(localized: "connecting…", bundle: #bundle)
        case .offline: String(localized: "offline", bundle: #bundle)
        case .awaitingApproval: String(localized: "awaiting approval", bundle: #bundle)
        case .pairingDenied: String(localized: "pairing denied", bundle: #bundle)
        case .pairingExpired: String(localized: "pairing expired", bundle: #bundle)
        case .hostKeyChanged: String(localized: "identity changed", bundle: #bundle)
        case .notAuthorized: String(localized: "not authorized", bundle: #bundle)
        case .versionMismatch: String(localized: "needs an update", bundle: #bundle)
        case .appOutdated: String(localized: "update this app", bundle: #bundle)
        case .codeMismatch: String(localized: "codes didn't match", bundle: #bundle)
        case .hostIDConflict: String(localized: "duplicate host id", bundle: #bundle)
        }
    }
}
