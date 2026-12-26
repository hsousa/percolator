import Foundation
import Observation
import OSLog
import PercolatorProtocol
import Synchronization

/// One simulator tab's model key: the session and the device it shows.
public struct SimulatorKey: Hashable, Sendable {
    public let session: SessionID
    /// nil: a tab with no device yet (follows state, never attaches).
    public let udid: String?
    public init(session: SessionID, udid: String?) { self.session = session; self.udid = udid }
}

/// One simulator tab's view model (#290): follows the session's `simulator` state, attaches its device (the daemon's
/// per-(connection, session) hold, answered with the frame ring), re-follows and re-attaches after a lost connection.
/// Share one per key (`SimulatorSessionRegistry`): two models of one key would share (and release) a single hold. Two
/// keys of one device (two sessions' tabs) hold it separately; their video shares the connection's one stream id.
@MainActor @Observable
public final class SimulatorSession {
    public enum Phase: Equatable, Sendable {
        /// Following, no state yet.
        case loading
        /// State received (and, with a udid, the attach answered or refused).
        case live
        /// Link lost; `devices`/`device` kept, `attachment` nil until re-attached.
        case reconnecting
        /// Subscribe refused `simulatorUnavailable`/`invalidRequest`/`notFound`: no retry.
        case unavailable(String)
    }

    public let key: SimulatorKey
    public private(set) var phase: Phase = .loading
    public private(set) var devices: [SimulatorDevice] = []
    /// The daemon's last device list failed (`SimulatorState.listProblem`): `devices` may be out of date (#1477).
    public private(set) var listProblem: String?
    /// `key.udid`'s entry in `devices`.
    public private(set) var device: SimulatorDevice?
    /// `key.udid`'s entry in `attached`.
    public private(set) var deviceState: SimulatorDeviceState?
    /// Latest successful attach on the current link.
    public private(set) var attachment: SimulatorAttached?
    /// Bumps on every new follow (link).
    public private(set) var linkGeneration = 0
    /// Bumps on every successful (re)attach: the ring view rebinds on it even when the ring name is unchanged.
    public private(set) var attachGeneration = 0
    /// Last attach refusal (e.g. fused worker), cleared by a success.
    public private(set) var attachError: String?

    /// Bumps when the device's pointer was lost (a refused or failed event): the view stops pointing.
    public private(set) var pointerFailures = 0

    @ObservationIgnored private let provider: @MainActor () -> (any SimulatorSource)?
    @ObservationIgnored private let backoff: Backoff
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The session's topic, held from the first subscribe until `stop` (#226).
    @ObservationIgnored private let hold: TopicHold
    /// The current follow: its connection (attach/detach go to it) and follower id.
    @ObservationIgnored private var link: (source: any SimulatorSource, id: UUID)?
    /// The connection an attach was last sent on: `stop` detaches there (while it is still the provider's or the
    /// current link's connection) even when no attach succeeded or no link is current (a refused re-attach keeps the
    /// daemon hold; the run loop may be between links, backing off).
    @ObservationIgnored private weak var attachSentOn: (any SimulatorSource)?
    /// The session's own devices as `simulator.list` last answered (`refreshOwnership`).
    @ObservationIgnored private var owned: Set<String> = []
    /// Each listed device's checkout and project (#1319): pushed states don't carry them either.
    @ObservationIgnored private var origins: [String: (checkout: String?, project: String?)] = [:]
    @ObservationIgnored private var ownershipSeq = 0
    /// Per-call sequence: only the newest attach's answer applies.
    @ObservationIgnored private var attachSeq = 0
    /// Attach requests in flight (unstructured, so a cancelled caller can't cut them short): `stop` awaits them before
    /// detaching, since the daemon ignores a detach that overtakes its attach.
    @ObservationIgnored private var attachesInFlight: [Int: Task<Result<Response, any Error>, Never>] = [:]
    /// Set by `stop`: no attach starts, no answer applies.
    @ObservationIgnored private var stopping = false
    /// The booted device's one retry attach without a usable ring (reset when it leaves `.booted` and per link).
    @ObservationIgnored private var retriedThisBoot = false
    /// Touches to the device, numbered per connection and session (`simulator.input`).
    @ObservationIgnored private lazy var input = SimulatorInputQueue { [weak self] seq, events in
        await self?.deliverInput(seq: seq, events: events)
    }
    /// The connection the input numbering belongs to.
    @ObservationIgnored private weak var inputConnection: (any SimulatorSource)?
    /// Mouse events for the device's own pointer (`simulator.pointer`).
    @ObservationIgnored private lazy var pointer = SimulatorPointerQueue { [weak self] events in
        await self?.deliverPointer(events) ?? false
    } onFailure: { [weak self] in
        self?.pointerFailures += 1
    }
    /// Set by `stop` once the open touch was lifted, before the detach: no input goes out until the next `start`.
    @ObservationIgnored private var inputClosed = false
    /// The newest `type` request in flight: the next one awaits it, so keystrokes reach the device in call order.
    @ObservationIgnored private var typingTail: Task<Void, Never>?
    /// Requests and worker characters queued behind `typingTail` and not yet answered (the backlog cap's gauge).
    @ObservationIgnored private var pendingTypingRequests = 0
    @ObservationIgnored private var pendingTypingChars = 0
    @ObservationIgnored private static let logger = Logger(subsystem: "dev.percolator.client", category: "simulator")
    /// How long `stop` waits for attaches in flight before detaching anyway.
    @ObservationIgnored private let attachWaitLimit: Duration
    @ObservationIgnored private let clock: any Clock<Duration>
    /// Frame PNGs by `SimulatorFrame.id`, and the requests in flight (unstructured: a cancelled waiter leaves the others' alone).
    @ObservationIgnored private var frameCache: [String: Data] = [:]
    @ObservationIgnored private var frameFetches: [String: (token: Int, task: Task<Data?, Never>)] = [:]
    @ObservationIgnored private var fetchSeq = 0

    public static let defaultAttachWaitLimit: Duration = .seconds(5)

    public init(
        key: SimulatorKey,
        source: @escaping @MainActor () -> (any SimulatorSource)?,
        backoff: Backoff = .standard,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        topic: SessionTopic? = nil,
        attachWaitLimit: Duration = SimulatorSession.defaultAttachWaitLimit,
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.key = key
        provider = source
        self.backoff = backoff
        self.sleep = sleep
        hold = TopicHold(topic)
        self.attachWaitLimit = attachWaitLimit
        self.clock = clock
    }

    /// `task`'s value, or nil as soon as the calling task is cancelled (`task` keeps running).
    nonisolated private static func value(of task: Task<Result<Response, any Error>, Never>) async -> Result<Response, any Error>? {
        let pending = Mutex<CheckedContinuation<Result<Response, any Error>?, Never>?>(nil)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pending.withLock { $0 = continuation }
                if Task.isCancelled { pending.withLock { $0.take() }?.resume(returning: nil) }
                Task {
                    let value = await task.value
                    pending.withLock { $0.take() }?.resume(returning: value)
                }
            }
        } onCancel: {
            pending.withLock { $0.take() }?.resume(returning: nil)
        }
    }

    /// Whether every task finished within `limit` on `clock`; never cancels them. The timer is cancelled as soon as they
    /// all finish.
    nonisolated private static func waitForAll<Value: Sendable>(_ tasks: [Task<Value, Never>], within limit: Duration,
                                                                clock: any Clock<Duration>) async -> Bool {
        guard !tasks.isEmpty else { return true }
        let pending = Mutex<CheckedContinuation<Bool, Never>?>(nil)
        let timer = Mutex<Task<Void, Never>?>(nil)
        return await withCheckedContinuation { continuation in
            pending.withLock { $0 = continuation }
            timer.withLock {
                $0 = Task {
                    guard (try? await clock.sleep(for: limit)) != nil else { return }
                    pending.withLock { $0.take() }?.resume(returning: false)
                }
            }
            Task {
                for task in tasks { _ = await task.value }
                timer.withLock { $0 }?.cancel()
                pending.withLock { $0.take() }?.resume(returning: true)
            }
        }
    }

    public func start(after previous: Task<Void, Never>? = nil) {
        guard task == nil else { return }
        stopping = false
        inputClosed = false
        task = Task {
            await previous?.value
            await run()
        }
    }

    /// Detaches (releases this connection's hold on the device), unfollows, then leaves the topic.
    public func stop() async {
        let running = task
        stopping = true
        running?.cancel()
        await running?.value
        task = nil
        guard running != nil else { return }
        // A detach overtaking its attach is ignored by the daemon: let every attach answer first, but at most
        // `attachWaitLimit` (a hung attach must not hold up `RefCountedSessions`' next start for this key; the daemon
        // drops the connection's holds when the connection ends).
        let answered = await Self.waitForAll(Array(attachesInFlight.values), within: attachWaitLimit, clock: clock)
        if !answered { Self.logger.info("simulator.attach still unanswered at stop: detaching anyway") }
        attachesInFlight.removeAll()
        // Another holder may keep the device: never leave this view's finger down on it.
        input.lift()
        pointer.submit(.end)
        // Bounded like the attaches: a hung batch goes with the hold the detach gives up.
        let lifted = Task { [input, pointer] in
            await input.drain()
            await pointer.drain()
        }
        if !(await Self.waitForAll([lifted], within: attachWaitLimit, clock: clock)) {
            Self.logger.info("simulator input still unanswered at stop: detaching anyway")
        }
        // Nothing goes after the detach (a view's late lift on dismantle included): the touch is already up.
        inputClosed = true
        // On the connection the last attach went to, whether or not a link is current (the run loop may be between
        // links), while it is still in use: another connection's holds end with it.
        if let source = attachSentOn, isInUse(source), let params = try? params {
            _ = try? await source.request(.simulatorDetach(params))
        }
        attachSentOn = nil
        attachment = nil
        await unfollow()
        await hold.leave()
    }

    // MARK: Actions (throw the daemon's `ProtocolError`; a tab with no device throws `ClientError.unexpectedResponse`)

    public func boot() async throws { try await accept(.simulatorBoot(params)) }
    public func shutdown() async throws { try await accept(.simulatorShutdown(params)) }
    public func erase() async throws { try await accept(.simulatorErase(params)) }
    /// `simulator.setSound` (#1612): for the test run that holds the device now.
    public func setSound(on: Bool) async throws {
        let params = try params
        try await accept(.simulatorSetSound(SimulatorSoundParams(sessionID: params.sessionID, udid: params.udid, on: on)))
    }

    public func rotate() async throws {
        let params = try params
        try await accept(.simulatorRotate(SimulatorRotateParams(sessionID: params.sessionID, udid: params.udid)))
    }

    /// `simulator.fold`: the hinge angle in degrees (0...180) of a foldable device; the daemon validates.
    public func fold(angle: Double) async throws {
        let params = try params
        try await accept(.simulatorFold(SimulatorFoldParams(sessionID: params.sessionID, udid: params.udid, angle: angle)))
    }

    public func press(_ button: SimulatorButton) async throws {
        let params = try params
        try await accept(.simulatorButton(SimulatorButtonParams(sessionID: params.sessionID, udid: params.udid, button: button)))
    }

    public func set(_ setting: SimulatorSetting, value: String) async throws {
        let params = try params
        try await accept(.simulatorControl(SimulatorControlParams(
            sessionID: params.sessionID, udid: params.udid, setting: setting, value: value)))
    }

    /// `imageSize` (with `agent`, #271): the attachment is the capture at that size, `attachmentSource` the full capture.
    public func screenshot(attachTo agent: AgentID?, imageSize: ImageSizePreset? = nil) async throws -> SimulatorScreenshot {
        let params = try params
        let request = Request.simulatorScreenshot(SimulatorScreenshotParams(
            sessionID: params.sessionID, udid: params.udid, attachTo: agent, imageSize: agent == nil ? nil : imageSize))
        guard case .simulatorScreenshot(let shot) = try await send(request) else { throw ClientError.unexpectedResponse }
        return shot
    }

    /// Bytes `offset..<offset+length` of a daemon-held full-resolution capture (#312).
    public func screenshotChunk(id: String, offset: Int, length: Int) async throws -> SimulatorScreenshotChunk {
        let params = try params
        let request = Request.simulatorScreenshotRead(SimulatorScreenshotReadParams(
            sessionID: params.sessionID, udid: params.udid, id: id, offset: offset, length: length))
        guard case .simulatorScreenshotChunk(let chunk) = try await send(request) else { throw ClientError.unexpectedResponse }
        return chunk
    }

    /// All of `full` in order; verifies chunk totals equal `full.size`, the result length equals `full.size`, and the PNG
    /// signature (#312). `chunkBytes` is a test seam.
    public func fullScreenshot(_ full: SimulatorFullCapture, chunkBytes: Int = SimulatorFullCapture.maxChunkBytes) async throws -> Data {
        // `size` comes off the wire: bound it before reserving memory or sending anything.
        guard (1...SimulatorFullCapture.maxSize).contains(full.size), chunkBytes > 0 else { throw ClientError.unexpectedResponse }
        var data = Data()
        data.reserveCapacity(full.size)
        while data.count < full.size {
            try Task.checkCancellation()
            let chunk = try await screenshotChunk(id: full.id, offset: data.count, length: min(chunkBytes, full.size - data.count))
            guard chunk.total == full.size, !chunk.data.isEmpty, data.count + chunk.data.count <= full.size else {
                throw ClientError.unexpectedResponse
            }
            data.append(chunk.data)
        }
        guard data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) else { throw ClientError.unexpectedResponse }
        return data
    }

    /// The PNG of one of `deviceState.frames` (#351), nil when unavailable (no device, request failed or refused, frame
    /// no longer current). Cached per frame id (ids are content hashes) until the frame leaves `deviceState.frames`;
    /// callers of one id share one request; failures are not cached. The bytes are not validated (the UI decodes).
    public func frameImage(for frame: SimulatorFrame) async -> Data? {
        if let cached = frameCache[frame.id] { return cached }
        if let running = frameFetches[frame.id] { return await running.task.value }
        guard let params = try? params else { return nil }
        let id = frame.id
        fetchSeq += 1
        let token = fetchSeq
        let fetch = Task { @MainActor [weak self] () -> Data? in
            let request = Request.simulatorFrameImage(SimulatorFrameImageParams(sessionID: params.sessionID, udid: params.udid, frameID: id))
            let png: Data?
            if let self, case .simulatorFrameImage(let image)? = try? await self.send(request) { png = image.png } else { png = nil }
            guard let self else { return png }
            // An evicted fetch must not clear a newer fetch of the same id.
            if self.frameFetches[id]?.token == token { self.frameFetches[id] = nil }
            // Only a frame still current is kept (a state that dropped it meanwhile must not leave an orphan entry).
            if let png, self.deviceState?.frames?.contains(where: { $0.id == id }) == true { self.frameCache[id] = png }
            return png
        }
        frameFetches[id] = (token, fetch)
        return await fetch.value
    }

    /// `simulator.recover` (restarts a fused worker), then attaches again.
    public func recover() async throws {
        try await accept(.simulatorRecover(params))
        await reattach()
    }

    /// `simulator.attach` again (ring replaced or lost, boot finished): updates `attachment` and `attachGeneration`, or
    /// `attachError` on a refusal. Only on the current link (none while reconnecting: the run loop attaches on the next);
    /// transport failures are left to the run loop's reconnect.
    public func reattach() async {
        if let error = await attach() as? ProtocolError, error.code == .notSubscribed { await hold.rejoin() }
    }

    /// Another device of the session, for the picker's boot-and-switch: a plain request on this session's connection.
    public func boot(udid: String) async throws {
        try await accept(.simulatorBoot(SimulatorDeviceParams(sessionID: key.session, udid: udid)))
    }

    /// Asks `simulator.list` which devices are the session's own (`ownedBySession`; pushed states never carry it) and
    /// marks `devices`. No link, a refusal or a failure keeps what was known; only the newest ask's answer applies.
    public func refreshOwnership() async {
        guard !stopping, let current = link else { return }
        ownershipSeq += 1
        let seq = ownershipSeq
        let request = Request.simulatorList(SessionTarget(sessionID: key.session))
        guard case .simulators(let listed)? = try? await current.source.request(request),
              seq == ownershipSeq, !stopping else { return }
        owned = Set(listed.filter { $0.ownedBySession == true }.map(\.udid))
        origins = Dictionary(listed.map { ($0.udid, ($0.checkout, $0.project)) }, uniquingKeysWith: { first, _ in first })
        show(devices.map { device in
            var device = device
            device.ownedBySession = nil
            return device
        })
    }

    /// `devices` and `device`, marked with what `simulator.list` said is the session's own.
    private func show(_ listed: [SimulatorDevice]) {
        devices = listed.map { device in
            var device = device
            if owned.contains(device.udid) { device.ownedBySession = true }
            if let origin = origins[device.udid] {
                device.checkout = device.checkout ?? origin.checkout
                device.project = device.project ?? origin.project
            }
            return device
        }
        device = key.udid.flatMap { udid in devices.first { $0.udid == udid } }
    }

    // MARK: Input

    /// Touches reach the device only while it is booted, attached, its worker running and HID-capable.
    public var canSendInput: Bool {
        guard attachment != nil, device?.state == .booted, let deviceState else { return false }
        return deviceState.status == .running && deviceState.capabilities.contains("hid")
    }

    /// A touch (normalised, displayed orientation) through the input queue: new gestures only while `canSendInput`,
    /// an open touch always lifts. Failures are logged, never shown (a gesture is not retried).
    public func send(_ touch: SimulatorTouch) {
        input.isEnabled = canSendInput && !stopping
        input.submit(touch)
    }

    /// The device has a pointer of its own to drive (an iPad, worker capability `pointer`).
    public var canPoint: Bool {
        canSendInput && !stopping && !inputClosed && (deviceState?.capabilities.contains("pointer") ?? false)
    }

    /// A mouse event for the device's own pointer: the first one begins it, only while `canPoint`. `end` always goes
    /// for a begun one, so the device never keeps a pointer or a held button.
    public func send(_ event: SimulatorPointerEvent) {
        guard pointer.isActive || canPoint else { return }
        pointer.submit(event)
    }

    /// Worker `text` limits per request (`simulator.text`).
    static let maxTextChars = 1000
    static let maxTextKeys = 100
    /// Typing is dropped while this much is already queued (a held key against a slow worker must not pile up).
    static let maxPendingTypingRequests = 200
    static let maxPendingTypingChars = 1000

    /// Typing needs the `keyboard` capability on top of `canSendInput`.
    public var canType: Bool {
        canSendInput && !stopping && !inputClosed && (deviceState?.capabilities.contains("keyboard") ?? false)
    }

    /// `simulator.text`: types `text`, then presses the named `keys` (the worker's allow-list). No-op unless `canType`.
    /// Calls are delivered one at a time in call order (a later call never overtakes an earlier one); oversized input
    /// is split (1000 characters / 100 keys per request, text before keys). Failures are logged, never shown.
    public func type(text: String, keys: [String] = []) {
        guard canType, !(text.isEmpty && keys.isEmpty), let udid = key.udid else { return }
        guard pendingTypingRequests < Self.maxPendingTypingRequests, pendingTypingChars <= Self.maxPendingTypingChars else {
            Self.logger.info("simulator.text dropped: backlog")
            return
        }
        let sessionID = key.session
        var requests: [SimulatorTextParams] = []
        // The worker counts unicode scalars ("\r\n" is two), not Characters.
        var rest = text.unicodeScalars[...]
        var pendingKeys = keys[...]
        repeat {
            let chunk = rest.prefix(Self.maxTextChars)
            rest = rest.dropFirst(chunk.count)
            // Keys follow the text within a request, so they go with the last text chunk only.
            let attached = rest.isEmpty ? Array(pendingKeys.prefix(Self.maxTextKeys)) : []
            if rest.isEmpty { pendingKeys = pendingKeys.dropFirst(attached.count) }
            requests.append(SimulatorTextParams(sessionID: sessionID, udid: udid, text: String(chunk),
                                                keys: attached.isEmpty ? nil : attached))
        } while !rest.isEmpty
        while !pendingKeys.isEmpty {
            let batch = Array(pendingKeys.prefix(Self.maxTextKeys))
            pendingKeys = pendingKeys.dropFirst(batch.count)
            requests.append(SimulatorTextParams(sessionID: sessionID, udid: udid, text: "", keys: batch))
        }
        pendingTypingRequests += requests.count
        pendingTypingChars += text.unicodeScalars.count
        let previous = typingTail
        typingTail = Task { [weak self] in
            await previous?.value
            for params in requests {
                await self?.deliverText(params)
                self?.pendingTypingRequests -= 1
                self?.pendingTypingChars -= params.text.unicodeScalars.count
            }
        }
    }

    private func deliverText(_ params: SimulatorTextParams) async {
        guard !inputClosed, let current = link else { return }
        do {
            if case .failure(let error) = try await current.source.request(.simulatorText(params)) {
                Self.logger.info("simulator.text refused: \(error.message, privacy: .public)")
            }
        } catch {
            Self.logger.info("simulator.text failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func deliverInput(seq: UInt64, events: [SimulatorTouch]) async {
        guard !inputClosed, let current = link, let udid = key.udid else { return }
        let request = Request.simulatorInput(SimulatorInputParams(sessionID: key.session, udid: udid, seq: seq, events: events))
        do {
            if case .failure(let error) = try await current.source.request(request) {
                Self.logger.info("simulator.input refused: \(error.message, privacy: .public)")
            }
        } catch {
            Self.logger.info("simulator.input failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Whether the daemon took the batch.
    private func deliverPointer(_ events: [SimulatorPointerEvent]) async -> Bool {
        // Between links (the state stream is followed anew) the daemon still has the hold, and the pointer with it: the
        // `end` goes over the connection of the attach, or the device keeps its pointer and held buttons.
        guard !inputClosed, let source = link?.source ?? attachSentOn, isInUse(source), let udid = key.udid else { return false }
        do {
            let params = SimulatorPointerParams(sessionID: key.session, udid: udid, events: events)
            guard case .failure(let error) = try await source.request(.simulatorPointer(params)) else { return true }
            Self.logger.info("simulator.pointer refused: \(error.message, privacy: .public)")
        } catch {
            Self.logger.info("simulator.pointer failed: \(String(describing: error), privacy: .public)")
        }
        return false
    }

    /// Input numbering follows the connection (the daemon counts per connection and session, and restarts a session's
    /// count when its hold is new): a new connection restarts at 1, a resubscribe over the same one keeps counting.
    private func noteInputConnection(_ source: any SimulatorSource) {
        guard inputConnection !== source else { return }
        inputConnection = source
        input.reset()
        pointer.reset()
    }

    // MARK: Run loop

    /// Accepted streams in a row that may end having delivered no state past the subscribe's first and still reset the
    /// backoff (`PortsSession`'s quiet-resubscribe rule).
    static let maxQuietResubscribes = 3

    private func run() async {
        var attempt = 0
        var quietEnds = 0
        while !Task.isCancelled {
            // Remote daemons admit the stream only once the session's topic is joined (#226).
            await hold.join()
            if Task.isCancelled { return }
            if let source = provider() {
                do {
                    let follow = try await source.follow(simulators: key.session)
                    link = (source, follow.id)
                    linkGeneration += 1
                    noteInputConnection(source)
                    retriedThisBoot = false
                    if quietEnds < Self.maxQuietResubscribes { attempt = 0 }
                    // Before reading states: `.live` means the attach was answered (states buffer newest-only meanwhile).
                    if key.udid != nil, let error = await attach(fromRunLoop: true) { throw error }
                    var lastBoot: SimulatorBootState?
                    var received = 0
                    for await state in follow.states where state.sessionID == key.session {
                        received += 1
                        // The first state is the subscribe's own; only a later one shows the stream lived.
                        if received == 2 {
                            quietEnds = 0
                            attempt = 0
                        }
                        apply(state)
                        phase = .live
                        try await attachIfBooted(after: lastBoot)
                        lastBoot = device?.state
                    }
                    if received < 2 { quietEnds += 1 }
                } catch is CancellationError {
                    return
                } catch let error as ProtocolError where error.code == .notSubscribed {
                    // The connection lost (or never got) the topic: join again, then retry after the backoff.
                    await hold.rejoin()
                } catch let error as ProtocolError where [.simulatorUnavailable, .invalidRequest, .notFound].contains(error.code) {
                    phase = .unavailable(error.message)
                    return
                } catch {
                    // Fall through to the backoff below.
                }
                // A cancelled stream is `stop`'s to tear down.
                if Task.isCancelled { return }
                await unfollow()
            }
            if Task.isCancelled { return }
            // The daemon dropped this connection's holds with the link: the next pass attaches again.
            attachment = nil
            phase = .reconnecting
            attempt += 1
            do { try await sleep(backoff.delay(forAttempt: attempt)) } catch { return }
        }
    }

    private func apply(_ state: SimulatorState) {
        show(state.devices)
        listProblem = state.listProblem
        deviceState = key.udid.flatMap { udid in state.attached.first { $0.udid == udid } }
        let current = Set(deviceState?.frames?.map(\.id) ?? [])
        frameCache = frameCache.filter { current.contains($0.key) }
        for id in Array(frameFetches.keys) where !current.contains(id) { frameFetches.removeValue(forKey: id)?.task.cancel() }
    }

    /// The ring exists only once booted: a device that just finished booting needs a fresh attach, and a booted device
    /// without a usable ring (a boot missed between the attach and the first state, a refusal) gets one retry per boot.
    private func attachIfBooted(after lastBoot: SimulatorBootState?) async throws {
        guard key.udid != nil else { return }
        guard device?.state == .booted else {
            retriedThisBoot = false
            return
        }
        if let lastBoot, lastBoot != .booted {
            if let error = await attach(fromRunLoop: true) { throw error }
        } else if !retriedThisBoot, attachment.map({ $0.width == 0 || $0.height == 0 }) ?? true {
            retriedThisBoot = true
            if let error = await attach(fromRunLoop: true) { throw error }
        }
    }

    /// `simulator.attach` on the current link. Applies the answer only while that link is current, the session isn't
    /// stopping and no newer attach was sent; daemon refusals (and odd answers) land in `attachError`. Returns what the
    /// run loop must handle: a transport error or `notSubscribed`.
    private func attach(fromRunLoop: Bool = false) async -> (any Error)? {
        guard !stopping, let current = link, let params = try? params else { return nil }
        attachSeq += 1
        let seq = attachSeq
        let source = current.source
        attachSentOn = source
        let request = Task { () -> Result<Response, any Error> in
            do { return .success(try await source.request(.simulatorAttach(params))) } catch { return .failure(error) }
        }
        attachesInFlight[seq] = request
        // Only the run loop stops waiting when cancelled (by `stop`: a hung attach must not block `stop` behind the run
        // task); the request then stays in `attachesInFlight` for `stop`'s bounded wait. Any other caller (`reattach`,
        // `recover`) waits for the answer even when its own task is cancelled, applies it and clears its entry.
        let result: Result<Response, any Error>
        if fromRunLoop {
            guard let answered = await Self.value(of: request) else { return nil }
            result = answered
        } else {
            result = await request.value
        }
        attachesInFlight[seq] = nil
        let isCurrent = !stopping && link?.id == current.id
        let response: Response
        switch result {
        case .success(let answer): response = answer
        case .failure(let error as ProtocolError): response = .failure(error)
        case .failure(let error): return isCurrent ? error : nil
        }
        guard isCurrent else {
            // Stale link: release the hold it may have made, unless that connection is still in use (its hold is the
            // current link's too). A stopping session's hold is `stop`'s to release.
            if !stopping, case .simulatorAttached = response, !isInUse(source) {
                _ = try? await source.request(.simulatorDetach(params))
            }
            return nil
        }
        guard seq == attachSeq else { return nil }
        switch response {
        case .simulatorAttached(let attached):
            attachment = attached
            attachGeneration += 1
            attachError = nil
        case .failure(let error) where error.code == .notSubscribed:
            return error
        case .failure(let error):
            attachError = error.message
        default:
            attachError = "Unexpected answer to simulator.attach"
        }
        return nil
    }

    private func isInUse(_ source: any SimulatorSource) -> Bool {
        [link?.source, provider()].contains { candidate in
            candidate.map { $0 === source } ?? false
        }
    }

    private func unfollow() async {
        guard let current = link else { return }
        link = nil
        await current.source.unfollow(simulators: key.session, id: current.id)
    }

    private func send(_ request: Request) async throws -> Response {
        guard let source = provider() else { throw ClientError.connectionClosed }
        let response = try await source.request(request)
        if case .failure(let error) = response { throw error }
        return response
    }

    private func accept(_ request: Request) async throws {
        guard case .accepted = try await send(request) else { throw ClientError.unexpectedResponse }
    }

    private var params: SimulatorDeviceParams {
        get throws {
            guard let udid = key.udid else { throw ClientError.unexpectedResponse }
            return SimulatorDeviceParams(sessionID: key.session, udid: udid)
        }
    }
}
