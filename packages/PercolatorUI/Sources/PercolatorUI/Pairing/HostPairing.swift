import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// Adding a host and following it until it is connected, shared by the Mac's Add Host and the iOS pairing sheet:
/// - from an address: `HostsStore.addHost` → the host's pairing code while it waits for approval → connected;
/// - from an invitation link: `HostsStore.addHost(link:)` → connected, with no code (the key comes from the link). Every
///   route unreachable reads `.unreachable` (the store keeps retrying; `retry` starts over now).
///
/// A host added here that doesn't end up connected (refused, cancelled) is removed again, so a half-added host never
/// lingers and the same link or address can be tried again. A link for a host already added re-invites that host,
/// which is never removed here. `device` names this device in what the person reads ("Mac", "iPhone").
@MainActor @Observable
public final class HostPairing {
    public enum Phase: Equatable, Sendable {
        case idle
        case connecting
        case awaiting(code: String)
        /// Link only: no route answered; the store keeps retrying and `retry` starts over now.
        case unreachable(String)
        case failed(String)
        case connected
    }

    public enum Message {
        public static let removed = String(localized: "This host was removed.", bundle: #bundle)

        public static func unreachable(name: String, routes: String) -> String {
            String(localized: "Couldn't reach \(name). Tried \(routes). Are you on the same network or VPN?", bundle: #bundle)
        }

        public static func removalFailed(_ reason: String) -> String {
            String(localized: "The host could not be removed again: \(reason)", bundle: #bundle)
        }
    }

    public let device: String
    public private(set) var phase: Phase = .idle
    /// The host this pairing added and is waiting on; nil once it connected or was removed again.
    public private(set) var addedHost: HostRef?
    /// The host once it connected.
    public private(set) var connectedHost: HostRef?
    /// The host being waited on: `addedHost`, or the host a link re-invited (never removed here).
    public private(set) var followedHost: HostRef?
    /// The host as messages name it.
    public private(set) var targetName = ""
    /// The host's routes, for the unreachable message.
    public private(set) var targetRoutes: [URL] = []
    /// Whether the connect under way is from a link (its failures read differently).
    public private(set) var fromLink = false

    /// The host a link connect re-invited (there before): never removed here; its invitation is dropped on cancel.
    @ObservationIgnored private var reinvited: HostConnection?
    @ObservationIgnored private var watch: Task<Void, Never>?
    /// Notices the host leaving the registry while waiting on it.
    @ObservationIgnored private var presence: Task<Void, Never>?
    /// Bumped by every add and cancel: a status from an earlier attempt changes nothing.
    @ObservationIgnored private var attempt = 0

    public init(device: String) {
        self.device = device
    }

    /// An add is under way (or done): no other may start.
    public var isUnderway: Bool {
        switch phase {
        case .idle, .failed: false
        case .connecting, .awaiting, .unreachable, .connected: true
        }
    }

    /// A failure shown is dismissed (the form is edited or a new link opened).
    public func clearFailure() {
        if case .failed = phase { phase = .idle }
    }

    /// The registered host a link is for (its pinned key), if any: adding it re-invites that host.
    public static func knownHost(for link: PairingLink, hosts: HostsStore) -> HostConnection? {
        let key = link.hostKey.base64EncodedString()
        return hosts.remotes.first { $0.remote?.pinnedHostKey == key }
    }

    /// Adds the host at `url` and follows it. Throws what the registry refuses (nothing changes then).
    @discardableResult
    public func add(name: String, url: URL, headers: [String: String], hosts: HostsStore) throws -> HostConnection {
        precondition(!isUnderway, "an add is under way")
        let connection = try hosts.addHost(name: name, url: url, headers: headers)
        start(connection, name: name, routes: [url], isNew: true, fromLink: false, staleStore: nil, hosts: hosts)
        return connection
    }

    /// Adds the link's host (named `name`; a re-invited host keeps its own) and follows it with no code. Throws what the
    /// registry refuses.
    @discardableResult
    public func add(link: PairingLink, name: String?, hosts: HostsStore) throws -> HostConnection {
        precondition(!isUnderway, "an add is under way")
        // Whether this added the host is what the registry says around the add: a host that was there before
        // (re-invited) is never removed here.
        let before = Set(hosts.remotes.map(\.ref))
        let connection = try hosts.addHost(link: link, name: name)
        let isNew = !before.contains(connection.ref)
        // A re-invite replaces the host's store on its lifecycle chain: until then the status is the old store's,
        // which may be a failure this invitation will get past.
        let routes = connection.remote?.routes ?? link.urls.compactMap { URL(string: $0) }
        start(connection, name: connection.name, routes: routes, isNew: isNew, fromLink: true, staleStore: isNew ? nil : connection.store, hosts: hosts)
        return connection
    }

    /// Try again after every route was unreachable: connects again from the first attempt.
    public func retry(hosts: HostsStore) async {
        guard case .unreachable = phase, let ref = followedHost else { return }
        phase = .connecting
        await hosts.reconnect(ref)
    }

    /// The person cancelled (or the sheet closed): a host still pairing or connecting is removed; a connected one
    /// stays. Back to `.idle`, or `.failed` when the host couldn't be removed.
    public func cancel(hosts: HostsStore) async {
        guard phase != .connected else { return }
        attempt += 1
        stopWatching()
        followedHost = nil
        // A re-invite the person gave up on: its token goes (the host stays, pairing the ordinary way if it must).
        reinvited?.discardInvitation()
        reinvited = nil
        phase = .idle
        if let problem = await forget(hosts: hosts) { phase = .failed(Message.removalFailed(problem)) }
    }

    /// What a status the pairing can't get past says (nil while it may still connect). `fromLink`: the host key came
    /// from an invitation link, so another key means another Mac answered.
    public static func failure(_ status: RemoteHostStatus, name: String, fromLink: Bool, device: String) -> String? {
        switch status {
        case .connecting, .awaitingPairing, .connected: nil
        case .hostKeyChanged where fromLink:
            String(localized: """
                Wrong Mac answered. Its key doesn't match this invitation, so nothing was sent. \
                You might be on an untrusted network.
                """, bundle: #bundle)
        case .pairingDenied: String(localized: "\(name) declined this \(device).", bundle: #bundle)
        case .pairingExpired: String(localized: "Nobody approved on \(name) in time.", bundle: #bundle)
        case .pairingCodeMismatch:
            String(localized: """
                The code \(name) reported isn't the one this \(device) showed: someone may be in the middle. \
                Nothing was trusted.
                """, bundle: #bundle)
        case .hostKeyChanged:
            String(localized: "\(name) presented another key than the one this \(device) trusts. Nothing was trusted.", bundle: #bundle)
        case .notAuthorized: String(localized: "\(name) refused this \(device).", bundle: #bundle)
        case .invitationExpired:
            String(localized: "Invitation expired. Ask for a new one on \(name) (Settings > Remote > Pair a Device…).", bundle: #bundle)
        case .invitationUsed:
            String(localized: """
                Already used. If that wasn't you, someone else paired with it. \
                Revoke the new device in Settings > Remote on \(name).
                """, bundle: #bundle)
        case .invitationInvalid:
            String(localized: """
                \(name) didn't accept this invitation: it was cancelled or replaced. \
                Ask for a new one (Settings > Remote > Pair a Device…).
                """, bundle: #bundle)
        case .versionMismatch: String(localized: "\(name) runs an older Percolator than this \(device) accepts. Update it there first.", bundle: #bundle)
        case .appOutdated: String(localized: "\(name) runs a newer Percolator than this \(device) accepts. Update Percolator here first.", bundle: #bundle)
        case .deviceKeyUnusable: String(localized: "This \(device)'s pairing key can't be read.", bundle: #bundle)
        }
    }

    /// What to show next to the pairing code: a check for the person, not proof of who answers (#162).
    public static func codeCheck(code: String, host: String, device: String) -> String {
        String(localized: """
            Check that \(code) is also shown on \(host), and approve there only if you recognise this \(device). \
            The code is a check, not a guarantee.
            """, bundle: #bundle)
    }

    // MARK: Private

    private func start(
        _ connection: HostConnection, name: String, routes: [URL], isNew: Bool, fromLink: Bool, staleStore: DaemonStore?, hosts: HostsStore
    ) {
        attempt += 1
        addedHost = isNew ? connection.ref : nil
        reinvited = fromLink && !isNew ? connection : nil
        followedHost = connection.ref
        connectedHost = nil
        targetName = name
        targetRoutes = routes
        self.fromLink = fromLink
        phase = .connecting
        follow(connection, hosts: hosts, attempt: attempt, staleStore: staleStore)
    }

    /// The store's own state says where the host stands (not the connector's last report).
    private static func storeDecided(_ store: DaemonStore) -> Bool {
        switch store.connection {
        case .connected, .blocked, .versionMismatch, .stopped: true
        case .connecting, .reconnecting: false
        }
    }

    /// No route answered (the store is backing off before its next try), while the host may still connect.
    private static func isUnreachable(_ connection: HostConnection) -> Bool {
        guard connection.status == .connecting, case .reconnecting(let attempt) = connection.store.connection else { return false }
        return attempt > 0
    }

    private func stopWatching() {
        watch?.cancel()
        watch = nil
        presence?.cancel()
        presence = nil
    }

    /// `staleStore`: the store a re-invite replaces; nothing is read from it. The new store's own verdicts (connected,
    /// blocked, version mismatch) count at once; while it is still connecting the status is the connector's last
    /// report, which may be the old connector's until the new one's first `.connecting` arrives.
    private func follow(_ connection: HostConnection, hosts: HostsStore, attempt: Int, staleStore: DaemonStore?) {
        let name = targetName
        let fromLink = fromLink
        let device = device
        let routes = InvitationPreview.routeList(targetRoutes)
        presence = Task { [weak self] in
            for await present in Observations({ hosts.remotes.contains { $0.ref == connection.ref } }) where !present {
                guard let self, self.attempt == attempt, !Task.isCancelled, followedHost != nil else { return }
                stopWatching()
                addedHost = nil
                followedHost = nil
                reinvited = nil
                phase = .failed(Message.removed)
                return
            }
        }
        watch = Task { [weak self] in
            // Only a link connect reads "unreachable": an address connect stays as it always was.
            var settled = staleStore == nil
            for await (status, unreachable, stale, decided) in Observations({
                (
                    connection.status, fromLink && Self.isUnreachable(connection), connection.store === staleStore,
                    Self.storeDecided(connection.store)
                )
            }) {
                guard let self, self.attempt == attempt, !Task.isCancelled else { return }
                if stale { continue }
                if !settled {
                    guard decided || status == .connecting else { continue }
                    settled = true
                }
                switch status {
                case .connecting:
                    phase = unreachable ? .unreachable(Message.unreachable(name: name, routes: routes)) : .connecting
                case .awaitingPairing(let info): phase = .awaiting(code: info.code)
                case .connected:
                    // A duplicate host id doesn't stop the add: the app warns about it.
                    connectedHost = followedHost
                    addedHost = nil
                    followedHost = nil
                    reinvited = nil
                    presence?.cancel()
                    presence = nil
                    phase = .connected
                    return
                default:
                    let reason = Self.failure(status, name: name, fromLink: fromLink, device: device) ?? ""
                    followedHost = nil
                    reinvited = nil
                    phase = .failed(reason)
                    presence?.cancel()
                    if let problem = await forget(hosts: hosts), self.attempt == attempt {
                        phase = .failed("\(reason) \(Message.removalFailed(problem))")
                    }
                    return
                }
            }
        }
    }

    /// Removes the host this added, if it is still waiting on it. Returns why it couldn't (nil when it is gone; a host
    /// already removed elsewhere is gone too).
    private func forget(hosts: HostsStore) async -> String? {
        guard case .remote(let id)? = addedHost else { return nil }
        addedHost = nil
        do { try await hosts.removeHost(id) } catch HostRegistryError.unknownHost {
            return nil
        } catch {
            return ErrorMessage.text(for: error)
        }
        return nil
    }
}
