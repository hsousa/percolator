import CryptoKit
import Foundation
import Synchronization
import PercolatorProtocol

/// Where a remote host's connection attempt stands, for the UI to word. Reported by `RemoteConnector`.
public enum RemoteHostStatus: Equatable, Sendable {
    case connecting
    /// The host doesn't know this device: the person approves `info.code` on the host's Mac.
    case awaitingPairing(PairingInfo)
    case connected
    /// The host's key isn't the pinned one (base64 keys). No hello is sent until the person re-trusts it.
    case hostKeyChanged(expected: String, actual: String)
    case pairingDenied
    case pairingExpired
    /// The host's pairing code isn't the one this device derived from its own handshake: someone may be in the middle.
    case pairingCodeMismatch
    /// Spare: the host refused this device outright.
    case notAuthorized
    /// The host's Percolator is older than this app accepts (only an update on that host fixes it; ADR 0036), or the
    /// host didn't say which side is outdated.
    case versionMismatch
    /// This app is older than the host accepts: only updating this app fixes it (ADR 0036). Keeps retrying like
    /// `versionMismatch`.
    case appOutdated
    /// The host says the invitation this device paired from has expired: the person makes a new one.
    case invitationExpired
    /// The invitation was already used (by this device or another one).
    case invitationUsed
    /// The host doesn't know the invitation (cancelled, never made) or the proof didn't check out.
    case invitationInvalid
    /// This device's own key is missing, corrupt or not the recorded one (`DeviceIdentityError`): nothing is sent
    /// until the person resets the identity (which unpairs every host). Never on the Mac (no key record).
    case deviceKeyUnusable
}

/// A connect failure retrying can't fix: the person has to act first (re-trust a host key, ask for pairing again).
/// `DaemonStore` stops reconnecting on one.
public protocol PermanentConnectError: Error, Sendable {}

/// Connect failures the person must resolve before another attempt.
public enum RemoteTrustError: PermanentConnectError, Equatable {
    /// The host's static key (base64) isn't the pinned one: maybe another machine, maybe a reinstalled daemon.
    case hostKeyMismatch(expected: String, actual: String)
    /// The person on the host's Mac denied pairing.
    case pairingDenied
    /// Nobody approved in time (or the host said it expired). Permanent so an unattended host isn't prompted again
    /// every couple of minutes (each prompt holding its one pending slot): the person retries.
    case pairingExpired
    /// The host's pairing code (well-formed) isn't the one this device derived from its own handshake hash: each end
    /// is in a different handshake, so someone may be in the middle. Nothing is pinned. Permanent so this device
    /// doesn't retry itself into more guesses for a relay every backoff (a hostile relay can still make its own).
    case pairingCodeMismatch
}

/// The host's verdict on the invitation this device paired from. Permanent for that invitation: the token is
/// discarded and only a new invitation helps. Never thrown for a handshake refusal of a re-invited known host
/// (`PairingInvitationBox.forKnownHost`): that connect goes on with the plain handshake instead.
public enum RemoteInvitationError: PermanentConnectError, Equatable {
    case expired
    case used
    case invalid
}

/// Connect failures a later attempt may get past.
public enum RemoteConnectError: Error, Equatable, Sendable {
    /// Another device is pairing with the host right now.
    case pairingBusy
    /// The host paused pairing from this network (a denied, expired or dropped pairing, #524); the store's backoff
    /// asks again.
    case pairingPaused
    case notPaired
    /// The host answered hello with something that isn't a welcome, a pairing or a failure.
    case unexpectedResponse
    /// The host didn't answer hello in time.
    case timedOut
    /// The host has no route to try (retryable: routes are read again on each connect).
    case noRoutes
    /// A route the host reported (not one the person typed) answered with another key than the expected one: it is
    /// skipped like a route that is down, never a changed key (the address may simply belong to another machine now).
    case unexpectedHostKey
}

/// Connects to one remote host over the first of its routes that answers with the expected key: WebSocket (`dialer`),
/// Noise with this device's key, host-key pinning, then hello (with pairing when the host doesn't know the device yet,
/// or with an invitation's proof when pairing from a link).
public struct RemoteConnector: DaemonConnecting {
    public typealias Dialer = @Sendable (URL, [String: String]) async throws -> any FrameTransport

    /// The daemon's pairing timeout: a host-supplied `expiresAt` never makes the client wait longer.
    public static let pairingTimeout: Duration = .seconds(120)
    /// How long a route gets before the next one starts racing it (a failed route starts the next one at once).
    public static let routeStagger: Duration = .milliseconds(300)

    public let hostID: String
    private let routes: @Sendable () async throws -> [RemoteRoute]
    private let routeWorked: @Sendable (URL) async -> Void
    private let routesAdvertised: @Sendable ([URL], URL) async -> Void
    private let subnetsAdvertised: (@Sendable ([String]) async -> Void)?
    private let invitation: PairingInvitationBox?
    private let identity: DeviceIdentity
    private let pinnedKey: @Sendable () async throws -> String?
    private let pin: @Sendable (String) async throws -> Void
    private let headers: @Sendable () async throws -> [String: String]
    private let deviceName: String
    private let clientKind: ClientKind
    private let handshakeTimeout: Duration
    private let responseTimeout: Duration
    private let pairingGrace: Duration
    private let pairingTimeout: Duration
    private let routeStagger: Duration
    /// Times the route stagger.
    private let clock: any Clock<Duration>
    private let dialer: Dialer
    private let status: @Sendable (RemoteHostStatus) -> Void

    /// - Parameters:
    ///   - remoteRoutes: the routes to try, in order, read on every connect; a host-origin one is dialled without
    ///     `headers`, and another key on it only makes it unreachable.
    ///   - pinnedKey: the host's pinned key (base64), read on every connect.
    ///   - pin: stores the key of a host seen for the first time.
    ///   - handshakeTimeout: bounds each route's dial and Noise handshake together.
    ///   - routeStagger: routes race: each starts this long after the previous one, or at once when one fails.
    ///   - invitation: pair from this invitation while it holds a token (it keys the invited handshake; the hello and
    ///     its proof go only to its host key; spent by a welcome or the host's verdict, or for a `forKnownHost` box by
    ///     a refusal in the handshake, after which the same connect goes on the plain way).
    ///   - routeWorked: called once with the route that was welcomed.
    ///   - routesAdvertised: called once per welcome with the host's advertised routes and the route that carried the
    ///     connection; best effort.
    ///   - subnetsAdvertised: called once per welcome that names the host's LAN subnets (#969); best effort.
    ///   - responseTimeout: bounds each wait for an answer to hello.
    ///   - pairingGrace: how long past the pairing's `expiresAt` the result is still awaited (clock skew, latency).
    ///   - pairingTimeout: the longest a pairing is awaited (before `pairingGrace`) whatever `expiresAt` the host sends.
    public init(
        hostID: String, remoteRoutes: @escaping @Sendable () async throws -> [RemoteRoute], identity: DeviceIdentity,
        pinnedKey: @escaping @Sendable () async throws -> String?, pin: @escaping @Sendable (String) async throws -> Void,
        headers: @escaping @Sendable () async throws -> [String: String] = { [:] },
        deviceName: String, clientKind: ClientKind = .mac,
        handshakeTimeout: Duration = .seconds(10), responseTimeout: Duration = .seconds(20), pairingGrace: Duration = .seconds(10), pairingTimeout: Duration = RemoteConnector.pairingTimeout,
        routeStagger: Duration = RemoteConnector.routeStagger, clock: any Clock<Duration> = ContinuousClock(),
        dialer: @escaping Dialer = { url, headers in try await WebSocketTransport.connect(url: url, headers: headers) },
        invitation: PairingInvitationBox? = nil,
        routeWorked: @escaping @Sendable (URL) async -> Void = { _ in },
        routesAdvertised: @escaping @Sendable ([URL], URL) async -> Void = { _, _ in },
        subnetsAdvertised: (@Sendable ([String]) async -> Void)? = nil,
        status: @escaping @Sendable (RemoteHostStatus) -> Void = { _ in }
    ) {
        self.hostID = hostID
        self.subnetsAdvertised = subnetsAdvertised
        self.routes = remoteRoutes
        self.routeWorked = routeWorked
        self.routesAdvertised = routesAdvertised
        self.invitation = invitation
        self.identity = identity
        self.pinnedKey = pinnedKey
        self.pin = pin
        self.headers = headers
        self.deviceName = deviceName
        self.clientKind = clientKind
        self.handshakeTimeout = handshakeTimeout
        self.responseTimeout = responseTimeout
        self.pairingGrace = pairingGrace
        self.pairingTimeout = pairingTimeout
        self.routeStagger = routeStagger
        self.clock = clock
        self.dialer = dialer
        self.status = status
    }

    /// Every route typed (as when the person entered them all): header secrets go to each.
    public init(
        hostID: String, routes: @escaping @Sendable () async throws -> [URL], identity: DeviceIdentity,
        pinnedKey: @escaping @Sendable () async throws -> String?, pin: @escaping @Sendable (String) async throws -> Void,
        headers: @escaping @Sendable () async throws -> [String: String] = { [:] },
        deviceName: String, clientKind: ClientKind = .mac,
        handshakeTimeout: Duration = .seconds(10), responseTimeout: Duration = .seconds(20), pairingGrace: Duration = .seconds(10), pairingTimeout: Duration = RemoteConnector.pairingTimeout,
        routeStagger: Duration = RemoteConnector.routeStagger, clock: any Clock<Duration> = ContinuousClock(),
        dialer: @escaping Dialer = { url, headers in try await WebSocketTransport.connect(url: url, headers: headers) },
        invitation: PairingInvitationBox? = nil,
        routeWorked: @escaping @Sendable (URL) async -> Void = { _ in },
        routesAdvertised: @escaping @Sendable ([URL], URL) async -> Void = { _, _ in },
        status: @escaping @Sendable (RemoteHostStatus) -> Void = { _ in }
    ) {
        self.init(
            hostID: hostID, remoteRoutes: { try await routes().map { RemoteRoute(url: $0, hostOrigin: false) } }, identity: identity,
            pinnedKey: pinnedKey, pin: pin, headers: headers, deviceName: deviceName, clientKind: clientKind,
            handshakeTimeout: handshakeTimeout, responseTimeout: responseTimeout, pairingGrace: pairingGrace, pairingTimeout: pairingTimeout, routeStagger: routeStagger, clock: clock,
            dialer: dialer, invitation: invitation, routeWorked: routeWorked, routesAdvertised: routesAdvertised, status: status
        )
    }

    /// One route: `url`.
    public init(
        hostID: String, url: URL, identity: DeviceIdentity,
        pinnedKey: @escaping @Sendable () async throws -> String?, pin: @escaping @Sendable (String) async throws -> Void,
        headers: @escaping @Sendable () async throws -> [String: String] = { [:] },
        deviceName: String, clientKind: ClientKind = .mac,
        handshakeTimeout: Duration = .seconds(10), responseTimeout: Duration = .seconds(20), pairingGrace: Duration = .seconds(10), pairingTimeout: Duration = RemoteConnector.pairingTimeout,
        routeStagger: Duration = RemoteConnector.routeStagger, clock: any Clock<Duration> = ContinuousClock(),
        dialer: @escaping Dialer = { url, headers in try await WebSocketTransport.connect(url: url, headers: headers) },
        status: @escaping @Sendable (RemoteHostStatus) -> Void = { _ in }
    ) {
        self.init(
            hostID: hostID, routes: { [url] }, identity: identity, pinnedKey: pinnedKey, pin: pin, headers: headers,
            deviceName: deviceName, clientKind: clientKind,
            handshakeTimeout: handshakeTimeout, responseTimeout: responseTimeout, pairingGrace: pairingGrace, pairingTimeout: pairingTimeout, routeStagger: routeStagger, clock: clock,
            dialer: dialer, status: status
        )
    }

    /// Reads the routes (the last one that worked first, each typed or host-origin; a LAN address on a network this
    /// device isn't on skipped, `LANRoutes` with `deviceAddresses`), the pin and the header secrets
    /// from `registry` on each connect (so a re-trust or an edited route applies to the next attempt), and remembers the route that worked
    /// (best effort: failing to remember never fails a connect). A host removed from the registry fails with
    /// `HostRegistryError.unknownHost`.
    @MainActor
    public init(
        host id: String, registry: HostRegistry, identity: DeviceIdentity, deviceName: String, clientKind: ClientKind = .mac,
        handshakeTimeout: Duration = .seconds(10), responseTimeout: Duration = .seconds(20), pairingGrace: Duration = .seconds(10), pairingTimeout: Duration = RemoteConnector.pairingTimeout,
        routeStagger: Duration = RemoteConnector.routeStagger, clock: any Clock<Duration> = ContinuousClock(),
        dialer: @escaping Dialer = { url, headers in try await WebSocketTransport.connect(url: url, headers: headers) },
        invitation: PairingInvitationBox? = nil,
        deviceAddresses: @escaping @Sendable () -> [String] = DeviceAddresses.current,
        status: @escaping @Sendable (RemoteHostStatus) -> Void = { _ in }
    ) {
        // An unknown id still makes a connector (its connects fail), so callers needn't special-case a race with removal.
        self.init(
            hostID: id,
            remoteRoutes: { @MainActor [weak registry] in
                guard let host = registry?.host(id) else { throw HostRegistryError.unknownHost }
                return LANRoutes.kept(
                    host.classifiedRoutes, lanSubnets: host.lanSubnets, lastGood: host.lastGoodURL, deviceAddresses: deviceAddresses()
                )
            },
            identity: identity,
            pinnedKey: { @MainActor [weak registry] in
                guard let host = registry?.host(id) else { throw HostRegistryError.unknownHost }
                return host.pinnedHostKey
            },
            pin: { @MainActor [weak registry] key in
                guard let registry else { throw HostRegistryError.unknownHost }
                try registry.pin(id, key: key)
            },
            headers: { @MainActor [weak registry] in
                guard let registry else { throw HostRegistryError.unknownHost }
                return try await registry.readHeaders(for: id)
            },
            deviceName: deviceName, clientKind: clientKind,
            handshakeTimeout: handshakeTimeout, responseTimeout: responseTimeout, pairingGrace: pairingGrace, pairingTimeout: pairingTimeout, routeStagger: routeStagger, clock: clock,
            dialer: dialer, invitation: invitation,
            routeWorked: { @MainActor [weak registry] url in try? registry?.recordGoodRoute(id, url: url) },
            routesAdvertised: { @MainActor [weak registry] urls, carrying in try? registry?.applyAdvertised(id, urls: urls, carrying: carrying) },
            subnetsAdvertised: { @MainActor [weak registry] subnets in try? registry?.setLANSubnets(id, subnets) },
            status: status
        )
    }

    /// Tries each route in order until one reaches the host with the expected key, then says hello there. A route
    /// that is down, silent or shows another key is skipped; once hello is sent the outcome is final. Header secrets
    /// go only to typed routes; another key on a host-origin route counts as unreachable, never as a changed key.
    /// An invited handshake refused on a route is the invitation's verdict only if no route works, except for a
    /// `forKnownHost` invitation, where it drops the token and every route is tried once more the plain way.
    public func connect() async throws -> any DaemonLink {
        status(.connecting)
        // Read before dialling: a removed host or missing secret never opens a connection.
        let routes = try await routes()
        _ = try await pinnedKey()
        let headers = try await headers()
        let deviceKey = try await identity.privateKey()
        guard !routes.isEmpty else { throw RemoteConnectError.noRoutes }
        LinkLog.logger.notice(
            "\(HostRef.remote(self.hostID).rawValue, privacy: .public) racing routes \(routes.map { LinkLog.route($0.url) }.joined(separator: " "), privacy: .public)"
        )
        let attempts = RouteAttempts()
        return try await withTaskCancellationHandler {
            do {
                var failures = RouteFailures()
                if let link = try await firstWelcome(routes, headers: headers, deviceKey: deviceKey, attempts: attempts, failures: &failures) {
                    return link
                }
                // A link reopened for a host this device already knows (a re-invite) that the host refused in the
                // handshake (used or expired): not a verdict on the host. The token is dropped and the routes are tried
                // again with the plain handshake, so a paired device just connects (an unpaired one pairs the
                // ordinary way). Safe though the refusal is unauthenticated: the plain handshake still has to show the
                // pinned key, so a forged refusal only costs the token (as dropping the connection would).
                if failures.refusal != nil, let invitation, invitation.forKnownHost {
                    invitation.discard()
                    failures = RouteFailures()
                    if let link = try await firstWelcome(routes, headers: headers, deviceKey: deviceKey, attempts: attempts, failures: &failures) {
                        return link
                    }
                }
                if let mismatch = failures.mismatch {
                    status(.hostKeyChanged(expected: mismatch.expected, actual: mismatch.actual))
                    throw RemoteTrustError.hostKeyMismatch(expected: mismatch.expected, actual: mismatch.actual)
                }
                if let refusal = failures.refusal {
                    switch refusal {
                    case .expired: throw refused(.expired, shown: .invitationExpired)
                    case .used: throw refused(.used, shown: .invitationUsed)
                    case .invalid: throw refused(.invalid, shown: .invitationInvalid)
                    }
                }
                throw failures.last ?? RemoteConnectError.noRoutes
            } catch {
                await attempts.close()
                // A trust or invitation failure is the person's to resolve, whatever else happened.
                if error is any PermanentConnectError { throw error }
                // Cancelling closes the connection, so whatever failed first is the cancellation's doing.
                if Task.isCancelled { throw CancellationError() }
                throw error
            }
        } onCancel: {
            attempts.cancel()
        }
    }

    // MARK: Private

    /// One pass over `routes`: the link from the first route whose key checks out (hello there is final, whatever the
    /// answer), or nil when none did (the reasons in `failures`). Routes race (`RouteRace`): only the winner says hello,
    /// every other is closed first.
    private func firstWelcome(
        _ routes: [RemoteRoute], headers: [String: String], deviceKey: Curve25519.KeyAgreement.PrivateKey, attempts: RouteAttempts,
        failures: inout RouteFailures
    ) async throws -> (any DaemonLink)? {
        let race = RouteRace(routes: routes, stagger: routeStagger, clock: clock) { route in
            // Read once per route: the key check and the hello agree on whether an invitation is unspent.
            let invited = invitation?.invitation
            let opened = attempts.next()
            // Header secrets (e.g. Cloudflare Access) are for the routes the person typed, never the host's.
            let outcome: RouteOutcome
            do {
                outcome = try await reach(route, headers: route.hostOrigin ? [:] : headers, deviceKey: deviceKey, invited: invited, opened: opened)
            } catch {
                await opened.close()
                outcome = .down(error)
            }
            return RouteAttempt(route: route, invited: invited, opened: opened, outcome: outcome)
        }
        guard let winner = await race.run(failures: &failures) else {
            try Task.checkCancellation()
            return nil
        }
        guard case .reached(let secure, let unpinned) = winner.outcome else { return nil }
        return try await hello(over: secure, route: winner.route.url, unpinned: unpinned, invited: winner.invited, opened: winner.opened)
    }

    /// Dials `url` and runs the Noise handshake (bounded together by `handshakeTimeout`), then checks the host's key
    /// against the pin and the invitation's key (`invited`, the unspent one, whose token keys the invited handshake).
    /// Anything but `.reached` when the route can't be used (its connection closed). Nothing is sent on it after
    /// the handshake (no hello) unless the key matches; the handshake itself goes to whoever answers the route, so an
    /// invited message 1, with the invitation's id in clear (never the token), may reach another key before the check
    /// (it can't finish that handshake without the token). On first contact (no pin) the presented key comes back as
    /// `unpinned`: it is pinned only once the host proved to be in this handshake (a matching pairing code, or a welcome).
    private func reach(
        _ route: RemoteRoute, headers: [String: String], deviceKey: Curve25519.KeyAgreement.PrivateKey, invited: PairingInvitation?,
        opened: OpenedTransport
    ) async throws -> RouteOutcome {
        let url = route.url
        try Task.checkCancellation()
        let secure: SecureTransport
        do {
            secure = try await within(handshakeTimeout, orThrow: SecureTransportError.handshakeTimeout) { [dialer, handshakeTimeout] in
                let base = try await dialer(url, headers)
                opened.set(base)
                try Task.checkCancellation()
                // An unspent invitation runs the invited handshake (#176), keyed by its token: only its host can finish it.
                let secure = SecureTransport(
                    base: base, role: .initiator, staticKey: deviceKey, invitation: invited.flatMap { InvitedHandshake.Token($0.token) },
                    handshakeTimeout: handshakeTimeout
                )
                opened.set(secure)
                try await secure.start()
                return secure
            }
            try Task.checkCancellation()
        } catch {
            await opened.close()
            if Task.isCancelled { throw CancellationError() }
            // The invitation refused in the handshake: recorded like a key mismatch, a verdict only if no route works.
            if case SecureTransportError.invitationRefused(let reason) = error {
                return .refused(reason, error)
            }
            return .down(error)
        }
        guard let actual = secure.peerStaticKey?.rawRepresentation.base64EncodedString() else {
            await opened.close()
            return .down(SecureTransportError.malformedHandshake)
        }
        let pinned = try await pinnedKey()
        // The token is only ever presented to the invited key.
        let invitedKey = invited?.hostKey.base64EncodedString()
        if let expected = [pinned, invitedKey].compactMap(\.self).first(where: { $0 != actual }) {
            await opened.close()
            // A host-origin address may belong to another machine now: unreachable, not the host's key changing.
            // Except while a first-time invitation is unspent: its link handed over these routes with its key, so
            // another key there is the key problem ("Wrong Mac answered"). A re-invite (`forKnownHost`) also keeps
            // older host-origin routes, which stay unreachable.
            let linkRoute = invited != nil && invitation?.forKnownHost == false
            if route.hostOrigin && !linkRoute { return .down(RemoteConnectError.unexpectedHostKey) }
            return .mismatch(expected: expected, actual: actual)
        }
        return .reached(secure, unpinned: pinned == nil ? actual : nil)
    }

    /// Hello over a route whose key checked out (an invited one while the invitation is unspent); final whatever the
    /// answer. The route is reported as working once welcomed.
    private func hello(
        over secure: SecureTransport, route url: URL, unpinned: String?, invited: PairingInvitation?, opened: OpenedTransport
    ) async throws -> any DaemonLink {
        guard let handshakeHash = secure.handshakeHash else { throw SecureTransportError.malformedHandshake }
        let client = await DaemonClient.open(transport: secure)
        opened.set(client)
        let welcome = if let invited {
            try await sayInvitedHello(client, invitation: invited, handshakeHash: handshakeHash, unpinned: unpinned)
        } else {
            try await sayHello(client, code: PairingCode.code(handshakeHash: handshakeHash), unpinned: unpinned)
        }
        // Atomic with the cancellation handler: either the attempt was cancelled (the connection is closed
        // and this throws) or the link is handed over and a later cancellation leaves it alone.
        guard opened.commit() else { throw CancellationError() }
        LinkLog.logger.notice(
            "\(HostRef.remote(self.hostID).rawValue, privacy: .public) welcomed on \(LinkLog.route(url), privacy: .public), protocol \(welcome.protocolVersion)"
        )
        status(.connected)
        await routeWorked(url)
        // A bounded prefix only: a hostile host can't make the registry do unbounded work.
        let listed = welcome.routes?.prefix(HostRegistry.advertisedInputLimit) ?? []
        let advertised = listed.compactMap { URL(string: $0, encodingInvalidCharacters: false) }
        if !advertised.isEmpty {
            await routesAdvertised(advertised, url)
        }
        if let subnets = welcome.lanSubnets { await subnetsAdvertised?(subnets) }
        return DaemonClientLink(client: client, welcome: welcome)
    }

    /// Hello with the invitation's proof, bound to this handshake (the token itself is never sent). A welcome means
    /// paired: no pairing code is derived or shown, and the token is spent.
    private func sayInvitedHello(_ client: DaemonClient, invitation invited: PairingInvitation, handshakeHash: Data, unpinned: String?) async throws -> Welcome {
        let proof = InvitationProof(
            id: InvitationProofs.id(token: invited.token),
            proof: InvitationProofs.proof(token: invited.token, handshakeHash: handshakeHash)
        )
        let hello = Hello(
            protocolVersion: ProtocolVersion.current, clientKind: clientKind, transport: "remote", deviceName: deviceName, invitation: proof,
            minimumPeer: ProtocolVersion.minimumPeer, drawsPanels: await client.drawsPanels(clientKind))
        // A host asking to pair instead ignored the invitation: never fall back to a code here.
        guard case .welcome(let welcome) = try await answer(to: hello, on: client) else { throw RemoteConnectError.unexpectedResponse }
        invitation?.discard()
        if let unpinned { try await pinFirstContact(unpinned) }
        return welcome
    }

    /// Trust on first use. Pairing is the check: the person compares the codes both ends derived from their own
    /// handshake (#162).
    private func pinFirstContact(_ actual: String) async throws {
        do {
            try await pin(actual)
        } catch {
            // Someone else pinned in the meantime (another window, a re-trust): compare with what they stored.
            guard let stored = try await pinnedKey() else { throw error }
            try requireMatch(expected: stored, actual: actual)
        }
    }

    private func requireMatch(expected: String, actual: String) throws {
        guard expected == actual else {
            status(.hostKeyChanged(expected: expected, actual: actual))
            throw RemoteTrustError.hostKeyMismatch(expected: expected, actual: actual)
        }
    }

    /// Hello; a pairing answer waits (same connection) for the result, then says hello again once approved.
    /// `code` is the pairing code derived from this end's handshake hash: the one shown, never the host's. `unpinned`
    /// (first contact) is pinned after a welcome or a matching code, never after a mismatch.
    private func sayHello(_ client: DaemonClient, code: String, unpinned: String?) async throws -> Welcome {
        let hello = Hello(
            protocolVersion: ProtocolVersion.current, clientKind: clientKind, transport: "remote", deviceName: deviceName,
            minimumPeer: ProtocolVersion.minimumPeer, drawsPanels: await client.drawsPanels(clientKind))
        switch try await answer(to: hello, on: client) {
        case .welcome(let welcome):
            if let unpinned { try await pinFirstContact(unpinned) }
            return welcome
        case .pairing(let info):
            // Anything but six ASCII digits is a broken (or hostile) host.
            guard info.code.utf8.count == 6, info.code.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }) else {
                throw RemoteConnectError.unexpectedResponse
            }
            // The host derived its code from its own handshake: a different one means each end is in a different
            // handshake (someone in the middle). Past this, the code shown is this end's own.
            guard info.code == code else {
                status(.pairingCodeMismatch)
                throw RemoteTrustError.pairingCodeMismatch
            }
            if let unpinned { try await pinFirstContact(unpinned) }
            status(.awaitingPairing(info))
            do {
                try await waitForApproval(of: info, on: client)
                // Approved: the host now knows the key; anything but a welcome is a broken host.
                guard case .welcome(let welcome) = try await answer(to: hello, on: client) else {
                    throw RemoteConnectError.unexpectedResponse
                }
                return welcome
            } catch {
                // The pairing is over without a verdict of its own (closed, timed out, cancelled, broken host):
                // stop showing its code.
                if !Self.reportsStatus(error) { status(.connecting) }
                throw error
            }
        default:
            throw RemoteConnectError.unexpectedResponse
        }
    }

    /// The status naming the side a `versionMismatch` refusal says must update.
    static func mismatchStatus(_ error: ProtocolError, app: ProtocolWindow = ProtocolVersion.window) -> RemoteHostStatus {
        MismatchInfo(message: error.message, details: error.mismatch).outdated(app: app) == .this ? .appOutdated : .versionMismatch
    }

    /// Failures that report a status of their own when thrown.
    private static func reportsStatus(_ error: any Error) -> Bool {
        switch error {
        case is RemoteTrustError, is RemoteInvitationError: true
        case let error as ProtocolError: error.code == .versionMismatch
        default: false
        }
    }

    /// The host's answer to `hello`, with failures mapped: busy/paused/not paired to `RemoteConnectError`, an invitation's
    /// verdict to `RemoteInvitationError` (spending the token), the rest (version mismatch included) thrown as the
    /// `ProtocolError` itself.
    private func answer(to hello: Hello, on client: DaemonClient) async throws -> Response {
        let response = try await within(responseTimeout, orThrow: RemoteConnectError.timedOut) {
            try await client.request(.hello(hello))
        }
        guard case .failure(let error) = response else { return response }
        switch error.code {
        case .versionMismatch:
            status(Self.mismatchStatus(error))
            throw error
        case .pairingBusy: throw RemoteConnectError.pairingBusy
        case .pairingPaused: throw RemoteConnectError.pairingPaused
        case .notPaired: throw RemoteConnectError.notPaired
        case .invitationExpired: throw refused(.expired, shown: .invitationExpired)
        case .invitationUsed: throw refused(.used, shown: .invitationUsed)
        case .invitationInvalid: throw refused(.invalid, shown: .invitationInvalid)
        default: throw error
        }
    }

    private func refused(_ error: RemoteInvitationError, shown: RemoteHostStatus) -> RemoteInvitationError {
        invitation?.discard()
        status(shown)
        return error
    }

    /// Waits for this pairing's result (seq 0, before any welcome: the client holds it, so the link's `events` never
    /// replay it), bounded by its expiry (never more than `pairingTimeout` away) plus `pairingGrace`.
    private func waitForApproval(of info: PairingInfo, on client: DaemonClient) async throws {
        let untilExpiry = Duration.milliseconds(Int64(min(max(0, info.expiresAt.timeIntervalSinceNow), 365 * 24 * 3600) * 1000))
        let deadline = min(untilExpiry, pairingTimeout) + pairingGrace
        let outcome = try await within(deadline) {
            while true {
                let event = try await client.nextPreludeEvent()
                if case .pairingResult(let result) = event.event, result.id == info.id { return result.outcome }
            }
        }
        switch outcome ?? .expired {
        case .approved:
            return
        case .denied:
            status(.pairingDenied)
            throw RemoteTrustError.pairingDenied
        case .expired:
            status(.pairingExpired)
            throw RemoteTrustError.pairingExpired
        }
    }
}
