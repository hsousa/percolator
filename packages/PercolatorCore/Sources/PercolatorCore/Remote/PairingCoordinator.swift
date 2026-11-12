import Foundation
import PercolatorProtocol

/// The single pending pairing request: a new device waits on `outcome` while a local client approves or denies.
/// Throttled per source (#524, ADR 0007): a source whose request was denied, expired or dropped is refused with
/// `pairingPaused` for `cooldown`; past `notifiedPerHour` prompts in the last hour, prompts are `quiet`.
actor PairingCoordinator {
    typealias Event = PercolatorProtocol.Event

    private struct Pending {
        var info: PairingInfo
        var key: Data
        /// What the device said hello as (#433), stored with it on approval.
        var kind: ClientKind?
        /// The device's rate key (`PeerAddress.rateKey`: IPv6 by /64); nil = never paused (tests).
        var source: String?
        var continuation: AsyncStream<PairingOutcome>.Continuation
        var timeout: Task<Void, Never>
    }

    /// What the single delivery task handles, in order.
    private enum Delivery: Sendable {
        case event(Event)
        case barrier(CheckedContinuation<Void, Never>)
    }

    private let timeout: Duration
    private let deviceStore: DeviceStore
    private let clock: any Clock<Duration>
    private let maxCoolingSources: Int
    /// Time elapsed since the coordinator was created, on `clock`.
    private let elapsed: @Sendable () -> Duration
    /// Paused sources and when their pause ends (offsets of `elapsed`); at most `maxCoolingSources`.
    private var coolingUntil: [String: Duration] = [:]
    /// When each prompt of the last hour was raised (offsets of `elapsed`), oldest first.
    private var prompts: [Duration] = []
    private var current: Pending?
    private var isShutDown = false
    /// Local notices go through this queue to one consumer, so they arrive in the order they were produced and a slow
    /// `notify` never holds up the actor or a waiting device.
    private let deliveries: AsyncStream<Delivery>.Continuation
    private let deliveryTask: Task<Void, Never>

    init(
        timeout: Duration = .seconds(120),
        notify: @escaping @Sendable (Event) async -> Void,
        deviceStore: DeviceStore,
        clock: any Clock<Duration> = ContinuousClock(),
        maxCoolingSources: Int = 4096
    ) {
        self.timeout = timeout
        self.deviceStore = deviceStore
        self.clock = clock
        self.maxCoolingSources = maxCoolingSources
        elapsed = Self.elapsed(on: clock)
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

    isolated deinit {
        shutdown()
    }

    /// Ends the pending request (its waiter's stream finishes, local clients hear it expired), cancels the timer and
    /// stops accepting requests. Idempotent.
    func shutdown() {
        guard !isShutDown else { return }
        isShutDown = true
        if let pending = take(id: current?.info.id ?? "") {
            pending.continuation.finish()
            deliveries.yield(.event(.pairingResult(PairingResult(id: pending.info.id, outcome: .expired))))
        }
        deliveries.finish()
    }

    /// Returns once every notice queued so far has been handed to `notify` (tests; `notify` may be slow).
    func drainNotices() async {
        guard !isShutDown else { return }
        await withCheckedContinuation { deliveries.yield(.barrier($0)) }
    }

    var pending: PairingInfo? { current?.info }

    /// How long a source is refused after its request was denied, expired or dropped.
    static let cooldown: Duration = .seconds(300)
    /// Prompts per rolling hour that clients notify about; later ones are `quiet`.
    static let notifiedPerHour = 3
    private static let promptWindow: Duration = .seconds(3600)

    /// Sources paused right now (tests).
    var coolingSourceCount: Int {
        prune(now: elapsed())
        return coolingUntil.count
    }

    private static func elapsed<C: Clock>(on clock: C) -> @Sendable () -> Duration where C.Duration == Duration {
        let origin = clock.now
        return { origin.duration(to: clock.now) }
    }

    /// Registers the single pending pairing; throws `pairingBusy` while one is pending (a reconnecting device waits too)
    /// and `pairingPaused` while `source` (the peer's address, keyed by `PeerAddress.rateKey`) is cooling down.
    func request(
        deviceName: String?, key: Data, handshakeHash: Data, kind: ClientKind? = nil, source: String? = nil
    ) throws -> (info: PairingInfo, outcome: AsyncStream<PairingOutcome>) {
        guard !isShutDown else { throw ProtocolError(code: .internalError, message: "Pairing is shutting down.") }
        guard current == nil else { throw ProtocolError(code: .pairingBusy, message: "Another device is pairing right now.") }
        let source = source.map(PeerAddress.rateKey)
        let now = elapsed()
        prune(now: now)
        if let source, coolingUntil[source] != nil {
            throw ProtocolError(code: .pairingPaused, message: "This Mac paused pairing from this network for a few minutes.")
        }
        prompts.removeAll { now - $0 >= Self.promptWindow }
        let quiet = prompts.count >= Self.notifiedPerHour
        prompts.append(now)
        let info = PairingInfo(
            id: UUID().uuidString,
            code: PairingCode.code(handshakeHash: handshakeHash),
            deviceName: deviceName.map(DeviceName.sanitized),
            expiresAt: Date().addingTimeInterval(Double(timeout.components.seconds)),
            quiet: quiet ? true : nil
        )
        let (stream, continuation) = AsyncStream<PairingOutcome>.makeStream(bufferingPolicy: .unbounded)
        let id = info.id
        let clock = clock
        let timeout = timeout
        let task = Task { [weak self] in
            do { try await clock.sleep(for: timeout) } catch { return }
            await self?.expire(id: id)
        }
        current = Pending(info: info, key: key, kind: kind, source: source, continuation: continuation, timeout: task)
        deliveries.yield(.event(.pairingRequested(info)))
        return (info, stream)
    }

    /// Stores the device and resolves the waiter; returns the request it resolved and the new device. `notFound` when
    /// `id` isn't the pending request (stale or expired). Taking the request is the check, so it can't change in between.
    @discardableResult
    func approve(id: String) async throws -> (info: PairingInfo, device: Device) {
        guard let pending = take(id: id) else { throw ProtocolError(code: .notFound, message: "No such pairing request.") }
        do {
            let device = try await deviceStore.add(name: pending.info.deviceName ?? DeviceName.fallback, key: pending.key, kind: pending.kind)
            resolve(pending, .approved)
            return (pending.info, device)
        } catch {
            resolve(pending, .denied)
            throw error
        }
    }

    /// Resolves the waiter as denied; returns the request it resolved. `notFound` like `approve`.
    @discardableResult
    func deny(id: String) throws -> PairingInfo {
        guard let pending = take(id: id) else { throw ProtocolError(code: .notFound, message: "No such pairing request.") }
        pause(pending.source)
        resolve(pending, .denied)
        return pending.info
    }

    /// The waiting device disconnected: drop the request. Only local clients hear about it (their prompt closes).
    func connectionGone(id: String) {
        guard let pending = take(id: id) else { return }
        pause(pending.source)
        pending.continuation.finish()
        deliveries.yield(.event(.pairingResult(PairingResult(id: pending.info.id, outcome: .expired))))
    }

    private func expire(id: String) {
        guard let pending = take(id: id) else { return }
        pause(pending.source)
        resolve(pending, .expired)
    }

    /// Pauses `source` for `cooldown` from now. Full: the pause that ends soonest makes room.
    private func pause(_ source: String?) {
        guard let source else { return }
        let now = elapsed()
        prune(now: now)
        if coolingUntil[source] == nil, coolingUntil.count >= maxCoolingSources,
           let soonest = coolingUntil.min(by: { $0.value < $1.value })?.key {
            coolingUntil[soonest] = nil
        }
        coolingUntil[source] = now + Self.cooldown
    }

    private func prune(now: Duration) {
        coolingUntil = coolingUntil.filter { $0.value > now }
    }

    private func take(id: String) -> Pending? {
        guard let pending = current, pending.info.id == id else { return nil }
        current = nil
        pending.timeout.cancel()
        return pending
    }

    private func resolve(_ pending: Pending, _ outcome: PairingOutcome) {
        pending.continuation.yield(outcome)
        pending.continuation.finish()
        deliveries.yield(.event(.pairingResult(PairingResult(id: pending.info.id, outcome: outcome))))
    }
}
