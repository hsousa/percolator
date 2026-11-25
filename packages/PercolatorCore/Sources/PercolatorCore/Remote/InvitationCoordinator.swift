import Foundation
import PercolatorProtocol

/// The single open pairing invitation: created locally, redeemed once by a device that proves the token inside its Noise
/// channel (`InvitationProofs`). In memory only; a restart voids it.
actor InvitationCoordinator {
    typealias Event = PercolatorProtocol.Event

    private enum Ended: Sendable { case used, expired, cancelled }
    private struct Open {
        var token: Data
        var invitation: Invitation
        var timer: Task<Void, Never>
    }
    private enum Delivery: Sendable {
        case event(Event)
        case barrier(CheckedContinuation<Void, Never>)
    }

    static let maxTombstones = 16
    static let tombstoneAge: TimeInterval = 3600

    private let hostKey: Data
    /// Read for each link: the host can be renamed (#974).
    private let hostName: @Sendable () -> String
    private let scheme: String
    private let lifetime: Duration
    private let deviceStore: DeviceStore
    private let clock: any Clock<Duration>
    private let now: @Sendable () -> Date
    private let beforeAdd: @Sendable () async -> Void
    /// Redemptions between the guard and their notice; the delivery queue stays open for them after a shutdown.
    private var redemptionsInFlight = 0
    private var current: Open?
    private var tombstones: [(id: String, ended: Ended, at: Date)] = []
    private var isShutDown = false
    /// Notices go through this queue to one consumer, so they arrive in the order they were produced.
    private let deliveries: AsyncStream<Delivery>.Continuation
    private let deliveryTask: Task<Void, Never>

    init(
        hostKey: Data, hostName: @escaping @Sendable () -> String, scheme: String = PairingLink.currentScheme, lifetime: Duration = .seconds(300),
        notify: @escaping @Sendable (Event) async -> Void, deviceStore: DeviceStore,
        clock: any Clock<Duration> = ContinuousClock(), now: @escaping @Sendable () -> Date = Date.init,
        beforeAdd: @escaping @Sendable () async -> Void = {}  // Test seam: runs right before the device is added.
    ) {
        self.beforeAdd = beforeAdd
        self.hostKey = hostKey
        self.hostName = hostName
        self.scheme = scheme
        self.lifetime = lifetime
        self.deviceStore = deviceStore
        self.clock = clock
        self.now = now
        let (stream, continuation) = AsyncStream<Delivery>.makeStream(bufferingPolicy: .unbounded)
        deliveries = continuation
        deliveryTask = Task {
            for await delivery in stream {
                switch delivery {
                case .event(let event): await notify(event)
                case .barrier(let waiter): waiter.resume()
                }
            }
        }
    }

    isolated deinit { shutdown() }

    var open: Invitation? { current?.invitation }

    /// Opens a new invitation, ending the open one (if any) as cancelled. A failure leaves the open one alone.
    /// `lanSubnets` go into the link (#969).
    func create(urls: [String], lanSubnets: [String] = []) throws -> Invitation {
        guard !isShutDown else { throw ProtocolError(code: .internalError, message: "Invitations are shutting down.") }
        var token = Data(count: InvitationProofs.tokenLength)
        for index in token.indices { token[index] = .random(in: .min ... .max) }  // SystemRandomNumberGenerator: CSPRNG
        let expires = Date(timeIntervalSince1970: (now().timeIntervalSince1970 + Double(lifetime.components.seconds)).rounded(.down))
        var link = PairingLink(
            scheme: scheme, hostKey: hostKey, token: token, expiresAt: expires, hostName: DeviceName.sanitized(hostName()), urls: urls,
            lanSubnets: lanSubnets
        )
        let text: String
        do {
            do { text = try link.formatted() } catch .tooLong {
                // A long name never stops pairing (#974): the welcome brings it.
                link.hostName = nil
                text = try link.formatted()
            }
        } catch {
            throw ProtocolError(code: .internalError, message: "Can't build an invitation link: \(error)")
        }
        if let previous = take() { end(previous, .cancelled) }
        let invitation = Invitation(
            id: InvitationProofs.id(token: token), link: text, urls: urls, hostKey: hostKey.base64URL, expiresAt: expires
        )
        let id = invitation.id
        let clock = clock, lifetime = lifetime
        let timer = Task { [weak self] in
            do { try await clock.sleep(for: lifetime) } catch { return }
            await self?.expire(id: id)
        }
        current = Open(token: token, invitation: invitation, timer: timer)
        return invitation
    }

    func cancel(id: String) throws {
        guard current?.invitation.id == id, let open = take() else {
            throw ProtocolError(code: .notFound, message: "No such invitation.")
        }
        end(open, .cancelled)
    }

    /// The invited handshake's PSK for the invitation whose raw id is `idBytes` (`InvitationProofs.idBytes`), without
    /// consuming it: the open one (unless its `expiresAt` has passed on `now`, even before its timer ran) answers its PSK;
    /// an ended one is refused as it ended (cancelled reads as invalid); anything else is invalid.
    func pskLookup(idBytes: Data) -> InvitationPSKLookup {
        guard !isShutDown else { return .refused(.invalid) }
        if let open = current, InvitationProofs.idBytes(token: open.token) == idBytes {
            guard now() < open.invitation.expiresAt else { return .refused(.expired) }
            return .psk(InvitationProofs.psk(token: open.token))
        }
        prune()
        switch tombstones.first(where: { $0.id == idBytes.base64URL })?.ended {
        case .expired: return .refused(.expired)
        case .used: return .refused(.used)
        case .cancelled, nil: return .refused(.invalid)
        }
    }

    func redeem(_ proof: InvitationProof, handshakeHash: Data, deviceName: String?, key: Data, kind: ClientKind? = nil) async throws -> Device {
        guard !isShutDown else { throw Self.invalid }
        guard let open = current, open.invitation.id == proof.id else { throw refusal(for: proof.id) }
        guard InvitationProofs.verify(proof: proof.proof, token: open.token, handshakeHash: handshakeHash) else { throw Self.invalid }
        // Spent before any await: a second redemption (even a concurrent one) finds nothing open.
        _ = take()
        remember(open.invitation.id, .used)
        redemptionsInFlight += 1
        let device: Device
        do {
            await beforeAdd()
            device = try await deviceStore.add(name: DeviceName.sanitized(deviceName ?? ""), key: key, kind: kind)
        } catch {
            // The invitation is spent and nobody paired: the person creates a new one.
            deliveries.yield(.event(.invitationResult(InvitationResult(id: open.invitation.id, outcome: .cancelled))))
            redemptionEnded()
            throw error
        }
        deliveries.yield(.event(.invitationResult(InvitationResult(id: open.invitation.id, outcome: .paired, device: device))))
        redemptionEnded()
        return device
    }

    /// Ends the open invitation as cancelled (remote access stopped); the coordinator keeps working.
    func cancelOpen() {
        if let open = take() { end(open, .cancelled) }
    }

    /// `cancelOpen` and no new invitations. Idempotent.
    func shutdown() {
        guard !isShutDown else { return }
        cancelOpen()
        isShutDown = true
        if redemptionsInFlight == 0 { deliveries.finish() }
    }

    /// Returns once a shut-down coordinator has handed every notice to `notify` (tests; never returns before `shutdown`).
    func finished() async { await deliveryTask.value }

    /// Returns once every notice queued so far has been handed to `notify` (the gate orders a result before the device list with it; tests).
    func drainNotices() async {
        guard !isShutDown else { return }
        await withCheckedContinuation { deliveries.yield(.barrier($0)) }
    }

    // MARK: -

    private static let invalid = ProtocolError(code: .invitationInvalid, message: "This invitation isn't valid.")

    private func refusal(for id: String) -> ProtocolError {
        prune()
        switch tombstones.first(where: { $0.id == id })?.ended {
        case .expired: return ProtocolError(code: .invitationExpired, message: "This invitation has expired.")
        case .used: return ProtocolError(code: .invitationUsed, message: "This invitation was already used.")
        case .cancelled, nil: return Self.invalid
        }
    }

    private func redemptionEnded() {
        redemptionsInFlight -= 1
        if isShutDown && redemptionsInFlight == 0 { deliveries.finish() }
    }

    private func expire(id: String) {
        guard current?.invitation.id == id, let open = take() else { return }
        end(open, .expired)
    }

    /// Removes the open invitation and stops its timer.
    private func take() -> Open? {
        guard let open = current else { return nil }
        current = nil
        open.timer.cancel()
        return open
    }

    private func end(_ open: Open, _ how: Ended) {
        remember(open.invitation.id, how)
        let outcome: InvitationOutcome = how == .expired ? .expired : .cancelled
        deliveries.yield(.event(.invitationResult(InvitationResult(id: open.invitation.id, outcome: outcome))))
    }

    private func remember(_ id: String, _ ended: Ended) {
        tombstones.append((id, ended, now()))
        prune()
    }

    private func prune() {
        let cutoff = now().addingTimeInterval(-Self.tombstoneAge)
        tombstones.removeAll { $0.at < cutoff }
        if tombstones.count > Self.maxTombstones { tombstones.removeFirst(tombstones.count - Self.maxTombstones) }
    }
}
