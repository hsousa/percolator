import Darwin
import Foundation
import os
import PercolatorProtocol

/// Simulator host surface: list/boot/shutdown, attach (worker lifecycle), ordered touch input, screenshots, controls.
actor SimulatorService {
    let provider: SimulatorProvider
    private let controls: SimulatorControlService
    /// Read by the screenshot extension (`SimulatorService+Screenshot.swift`).
    let simctl: any SimctlRunning
    private let workerFactory: @Sendable (String) -> any SimWorking
    let attachments: any SimulatorAttaching
    /// Full-resolution copies of downscaled screenshots (`SimulatorService+Screenshot.swift`).
    let screenshotCache: ScreenshotCache
    private let registry = WorkerRegistry()
    let validator: SimulatorIDValidator
    private var workerCapabilities: [String: Set<String>] = [:]
    /// 2D device frames (#351), resolved once per (device type, foldable) and kept; an empty result is dropped after
    /// `frameRetry` on `frameClock` (`SimulatorService+Frames.swift`).
    let chrome: any DeviceChromeResolving
    let frameClock: any Clock<Duration>
    var frameResolutions: [FrameKey: FrameResolution] = [:]
    private var closed = false
    /// Attaches between factory and registration, by udid; `detach`/`shutdown`/`shutdownAll` clear them to abort.
    private var attaching: [String: (token: Int, task: Task<Void, any Error>)] = [:] {
        didSet { publishUses() }
    }
    private var nextAttachToken = 0
    /// Who keeps each device's worker alive: one hold per (connection, session) (in-process callers `noConnection`). Two
    /// sessions' tabs on one connection hold the device separately; the connection's lane and input end only when it
    /// holds the device under no session.
    private var holders: [String: Set<HoldKey>] = [:] {
        didSet { publishUses() }
    }
    /// The connections that attached as agent tools (`startsRing` false), for `holdKinds`; dropped with the connection.
    private var toolConnections: Set<UUID> = []
    /// The device rotation (degrees) a rotate turned each udid to (reply `deviceDegrees`, else `degrees`): survives detach
    /// (the device keeps it), re-applied to every NEW worker (which assumes portrait); dropped by erase. Never a
    /// foldable's lit-screen picture turn (`folds`): replaying that would rotate the real device.
    private var orientations: [String: Int] = [:]
    /// Per attached foldable (hinge, lit screen, picture turn): seeded from the worker's `foldStatus` at attach (and after
    /// a boot or a refused fold), updated by `fold`/`rotate` and by worker `pose` events (`applyPose`), dropped with the
    /// worker (`teardown`).
    private(set) var folds: [String: SimulatorFoldRecord] = [:]
    /// Worker `pose` events (#350), by udid and the registering attach token, in the order the worker sent them: one stream
    /// consumed by one task, so two quick events never apply out of order (a `Task` per event would).
    private enum PoseInput: Sendable {
        case pose(udid: String, token: Int, event: SimWorkerEvent)
        case fence(CheckedContinuation<Void, Never>)
    }
    private let poseInputs: AsyncStream<PoseInput>.Continuation
    /// Capability re-reads started when an attached device booted (`rederiveCapabilities`), by udid.
    private var capabilityRefreshes: [String: Task<Void, Never>] = [:]
    /// The last boot state the device list showed per attached udid (a non-booted → booted change re-reads capabilities).
    private var listedStates: [String: SimulatorBootState] = [:]
    /// Last applied input `seq` per (connection, session, udid): each client tab numbers its own batches from 1, so one
    /// counter never swallows another's. Dropped with the udid (attach/detach/shutdown) or the connection (`connectionEnded`).
    private var lastInputSeq: [InputKey: UInt64] = [:]
    /// The hold whose tab shows each device's own pointer (`SimulatorService+Pointer`).
    var pointerOwners: [String: HoldKey] = [:]
    /// Last queued input batch per udid: each batch awaits its predecessor, so batches never interleave across awaits.
    var inputTail: [String: Task<Void, any Error>] = [:]
    private var pendingBatches: [String: Int] = [:]
    /// The worker's frame ring per udid, from its last `ringStart` reply. The service unlinks the name whenever it
    /// forgets a ring whose worker may be gone (detach, shutdown, a replaced or failed ring on a dead worker).
    private var rings: [String: RingInfo] = [:]
    /// Per udid: the last `ringStart` sent and the newest one whose reply was applied. A reply to an older request
    /// than the applied one is stale (replies may resume out of order; the worker answers in order, so the newer
    /// request's reply is the current ring). Not the epoch: a relaunched worker numbers its rings from 1 again.
    private var ringRequests: [String: (sent: Int, applied: Int)] = [:]
    /// The attach token of the registered worker per udid: tells a ring reply from a worker detached across the await.
    private var workerTokens: [String: Int] = [:]
    private var onDetach: (@Sendable (String) async -> Void)?
    private var onRelease: (@Sendable (ReleasedHold) async -> Void)?
    private var onChange: (@Sendable () async -> Void)?
    private var beforeBoot: (@Sendable (String) async -> Void)?
    private var uses: SimulatorUses?
    /// Last read-back per attached udid (`refreshSettings`); dropped on detach.
    private var settings: [String: SimulatorSettingValues] = [:]
    /// Last location set per udid (`"%.6f,%.6f"`): simctl has no location getter. Cleared by `locationClear`, detach, erase.
    private var locations: [String: String] = [:]
    private let axReadBudget: Duration
    private let axReadClock: any Clock<Duration>
    /// Per udid: the last `refreshSettings` started and the newest applied (an older, slower read never overwrites).
    private var settingsGenerations: [String: (started: Int, applied: Int)] = [:]
    /// The outstanding `axStatus` per udid (at most one); `late` = a reader stopped waiting, so its landing pushes.
    private var axReads: [String: (id: Int, task: Task<Void, Never>, late: Bool)] = [:]
    private var nextAXReadID = 0
    /// AX values a control just set, shown over the read-back until a read agrees or `axPendingTTL` passes.
    private var pendingAX: [String: [SimulatorSetting: (value: String, at: ContinuousClock.Instant)]] = [:]
    private var axRechecks: [String: Task<Void, Never>] = [:]
    private let axRecheckDelay: Duration
    private let axPendingTTL: Duration
    /// `isBooted`'s cache: the last completed device list (nil = `simctl list` failed), stamped when it COMPLETED, valid
    /// for `bootStateMaxAge`; `bootList` = the list in flight, shared by every caller (a hung list never spawns another).
    var bootStates: (states: [String: SimulatorBootState]?, at: ContinuousClock.Instant)?
    var bootList: Task<[String: SimulatorBootState]?, Never>?
    /// Callers awaiting `bootList` (test seam: they joined the list in flight).
    var bootListWaiters = 0
    let bootStateMaxAge: Duration
    /// The boot-state cache's clock (`{ .now }`; tests freeze it so a loaded machine can't age the cache).
    let bootStateNow: @Sendable () -> ContinuousClock.Instant

    private let ringStopBudgetValue: Duration
    /// Times `ringStopBudget` (tests inject a `ManualClock`).
    private let ringStopClock: any Clock<Duration>

    private let warmGraceValue: Duration
    private let graceClock: any Clock<Duration>
    /// Warm devices (#352): `settle` = the ring stop after the lanes let go (awaited by a re-attach before its own
    /// `ringStart`), `grace` = the timer that tears down once `warmGrace` passes. The entry itself is the token: a
    /// re-attach or teardown removes it, so a timer firing later finds another token (or none) and does nothing.
    private struct WarmEntry {
        let token: Int
        let settle: Task<Void, Never>
        var grace: Task<Void, Never>?
    }
    private var warm: [String: WarmEntry] = [:]
    /// Warm devices being attached again: the ring stop every attach awaits before using the worker (`wake`).
    private var waking: [String: Task<Void, Never>] = [:]
    private var nextWarmToken = 0

    /// Whether `udid`'s worker is warm (test seam).
    func isWarm(udid: String) -> Bool { warm[udid] != nil }

    /// `udid`'s running grace timer (test seam).
    func warmGraceTask(udid: String) -> Task<Void, Never>? { warm[udid]?.grace }

    init(simctl: any SimctlRunning, workerFactory: @escaping @Sendable (String) -> any SimWorking,
         attachments: any SimulatorAttaching, validator: @escaping SimulatorIDValidator = SimulatorProvider.validateUUID,
         ringStopBudget: Duration = SimulatorService.ringStopBudget, bootStateMaxAge: Duration = .seconds(1),
         bootStateNow: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
         axReadBudget: Duration = SimulatorReadback.axBudget, axRecheckDelay: Duration = .milliseconds(1500),
         axPendingTTL: Duration = .seconds(10), axReadClock: any Clock<Duration> = ContinuousClock(),
         warmGrace: Duration = SimulatorService.warmGrace, graceClock: any Clock<Duration> = ContinuousClock(),
         chrome: any DeviceChromeResolving = NoDeviceChrome(), frameClock: any Clock<Duration> = ContinuousClock(),
         screenshotCache: ScreenshotCache = ScreenshotCache(), ringStopClock: any Clock<Duration> = ContinuousClock()) {
        self.screenshotCache = screenshotCache
        self.chrome = chrome
        self.frameClock = frameClock
        self.warmGraceValue = warmGrace
        self.graceClock = graceClock
        self.ringStopBudgetValue = ringStopBudget
        self.ringStopClock = ringStopClock
        self.axReadBudget = axReadBudget
        self.axReadClock = axReadClock
        self.axRecheckDelay = axRecheckDelay
        self.axPendingTTL = axPendingTTL
        self.bootStateMaxAge = bootStateMaxAge
        self.bootStateNow = bootStateNow
        self.validator = validator
        self.simctl = simctl
        self.workerFactory = workerFactory
        self.attachments = attachments
        provider = SimulatorProvider(simctl: simctl, validator: validator)
        let registry = registry
        controls = SimulatorControlService(simctl: simctl, workers: { registry.worker(for: $0) }, validator: validator)
        let (stream, continuation) = AsyncStream.makeStream(of: PoseInput.self)
        poseInputs = continuation
        // Ends when `deinit` finishes the stream (the task holds the service weakly).
        Task { [weak self] in
            for await input in stream {
                switch input {
                case .fence(let waiter): waiter.resume()
                case let .pose(udid, token, event): await self?.applyPose(udid: udid, token: token, event: event)
                }
            }
        }
    }

    deinit { poseInputs.finish() }

    /// A worker `pose` event (a rotation or fold made outside Percolator): updates `folds[udid]` only while the worker that
    /// sent it is still the registered one (`token`: a detached, replaced or torn-down worker records nothing, nothing is
    /// resurrected) and has `fold`. Never touches `orientations` (the device rotation replayed to new workers). Pushes
    /// only when the record changed. From a worker whose hello lacked `fold` (answered as the device booted, #1103: its
    /// frame source found both screens later and announces them) the capabilities are re-read instead.
    private func applyPose(udid: String, token: Int, event: SimWorkerEvent) async {
        guard event.event == "pose", workerTokens[udid] == token else { return }
        guard workerCapabilities[udid]?.contains("fold") == true else {
            rederiveCapabilities(udid: udid)
            return
        }
        var record = folds[udid] ?? SimulatorFoldRecord()
        let before = record
        record.apply(event)
        guard record != before else { return }
        folds[udid] = record
        await changed()
    }

    /// Returns once every `pose` event delivered before this call was applied (test seam).
    func settlePoseEvents() async {
        await withCheckedContinuation { waiter in
            // A finished stream drops the fence: nothing will ever resume it, so settle at once.
            if case .terminated = poseInputs.yield(.fence(waiter)) { waiter.resume() }
        }
    }

    func isAttached(_ udid: String) -> Bool { registry.worker(for: udid) != nil }

    /// The attached worker's status; nil when unattached (the lane watchdog's dead-ring check).
    func workerStatus(udid: String) async -> SimWorkerStatus? { await registry.worker(for: udid)?.status }

    func list() async throws -> [SimulatorDevice] {
        let devices = try await provider.devices()
        noteListed(devices.map { ($0.udid, $0.state) })
        return devices
    }

    /// Boots (its stored services written first, `setBeforeBoot`), then re-reads an attached worker's capabilities (in the
    /// background: `rederiveCapabilities`).
    func boot(_ params: SimulatorDeviceParams) async throws {
        try validator(params.udid)
        await beforeBoot?(params.udid)
        try await boot(udid: params.udid)
    }

    /// `boot(_:)` for a services reboot (#1322), which wrote the device's services itself.
    func boot(udid: String) async throws {
        try await provider.boot(udid: udid)
        rederiveCapabilities(udid: udid)
        await changed()
    }

    /// An attached device the list shows booted after it showed it otherwise (booted from Xcode/simctl, or by `boot`):
    /// its capabilities are re-read. First sight of a udid only records its state.
    func noteListed(_ states: [(udid: String, state: SimulatorBootState)]) {
        for (udid, state) in states where registry.worker(for: udid) != nil {
            let previous = listedStates.updateValue(state, forKey: udid)
            if state == .booted, let previous, previous != .booted { rederiveCapabilities(udid: udid) }
        }
    }

    /// A hello answered before the device booted saw no screens (no `fold`, no framebuffer): the cached hello is dropped
    /// and asked again in the background (a hello may take its whole budget; a boot answer never waits on it), a newly
    /// foldable worker is seeded (`foldSeed`), then the change is reported. One re-read per udid at a time (a running
    /// one is joined, never cancelled: a cancelled send would leave the serial worker busy); dropped by `teardown`.
    private func rederiveCapabilities(udid: String) {
        guard capabilityRefreshes[udid] == nil, let worker = registry.worker(for: udid), let token = workerTokens[udid] else {
            return
        }
        capabilityRefreshes[udid] = Task {
            await worker.invalidateCapabilities()
            let fresh = await capabilities(udid: udid)
            guard workerTokens[udid] == token else { return }
            if folds[udid] == nil, let seed = await foldSeed(worker, capabilities: fresh), workerTokens[udid] == token {
                folds[udid] = seed
            }
            guard workerTokens[udid] == token else { return }
            capabilityRefreshes[udid] = nil
            await changed()
        }
    }

    /// Waits for `udid`'s running capability re-read, if any (test seam).
    func awaitCapabilityRefresh(udid: String) async { await capabilityRefreshes[udid]?.value }

    /// Detaches first (worker stopped, input state cleared) so a failing `simctl shutdown` still leaves nothing attached.
    func shutdown(_ params: SimulatorDeviceParams) async throws { try await shutdown(udid: params.udid) }

    func shutdown(udid: String) async throws {
        await teardown(udid)
        try await powerOff(udid)
    }

    /// Whether anyone holds `udid` (any connection or session) or an attach of it is under way, in any letter case.
    func isInUse(udid: String) -> Bool {
        let wanted = udid.uppercased()
        return holders.keys.contains { $0.uppercased() == wanted } || attaching.keys.contains { $0.uppercased() == wanted }
    }

    /// Who holds or is attaching each device, by uppercased udid (the booted inventory, #1304).
    func holdKinds() -> [String: BootedSimulators.Holds] {
        var kinds: [String: BootedSimulators.Holds] = [:]
        for (udid, holds) in holders {
            for hold in holds {
                if hold.connection == Self.noConnection {
                    kinds[udid.uppercased(), default: .init()].other = true
                } else if toolConnections.contains(hold.connection) {
                    kinds[udid.uppercased(), default: .init()].tool = true
                } else {
                    kinds[udid.uppercased(), default: .init()].client = true
                }
            }
        }
        for udid in attaching.keys where kinds[udid.uppercased()] == nil { kinds[udid.uppercased()] = .init(other: true) }
        return kinds
    }

    /// `shutdown` unless `isInUse` or the service is closed (#1018). Nothing suspends between the check and the
    /// teardown; an attach arriving during the teardown keeps the device booted. False = not shut down.
    /// `powerOff` replaces `simctl shutdown` (the idle monitor's: xcslot's, under its name lock, #1060).
    func shutdownIfUnused(udid: String, powerOff: (@Sendable (String) async throws -> Void)? = nil) async throws -> Bool {
        guard !closed, !isInUse(udid: udid) else { return false }
        await teardown(udid)
        guard !isInUse(udid: udid) else {
            await changed()
            return false
        }
        try await self.powerOff(udid, using: powerOff)
        return true
    }

    /// `simctl shutdown` (or `using`) after a teardown.
    private func powerOff(_ udid: String, using: (@Sendable (String) async throws -> Void)? = nil) async throws {
        // The detach happened either way: reported even when the shutdown fails.
        do {
            if let using { try await using(udid) } else { try await provider.shutdown(udid: udid) }
        } catch {
            await changed()
            throw error
        }
        await changed()
    }

    /// Attaches (worker + hello, as `attach(_:)`), then asks a `framebuffer`-capable worker for its ring (`ringStart`,
    /// idempotent on the worker: every attach re-asks, so a relaunched worker's new ring is reported). Ring failures
    /// are not attach failures: no ring, width/height 0. `ringName` only when `wantsRing` (local connections).
    /// `holder` (wire: the connection id) keeps the worker alive until it `release`s or its connection ends. The hold is
    /// recorded before the awaits, so a `release`/`connectionEnded` during them is seen afterwards (last hold gone →
    /// detached, this attach throws "detached while attaching"). Idempotent per (holder, `params.sessionID`): each
    /// session attaching on one connection gets its own hold. A failed FIRST attach drops the hold; a failed re-attach
    /// keeps the one the holder already had (it owns it until it detaches).
    /// `startsRing` false (tool connections, #291: they never read frames): no `ringStart`, the reply carries no ring
    /// (width/height/orientation 0, like a ring failure); a ring another holder started keeps running untouched.
    func attach(_ params: SimulatorDeviceParams, holder: UUID = SimulatorService.noConnection, wantsRing: Bool,
                startsRing: Bool = true, streamID: UInt32 = SimulatorWire.streamFlag | 1) async throws -> SimulatorAttached {
        let udid = params.udid
        let hold = HoldKey(connection: holder, session: params.sessionID)
        // Before the hold: it is never seen as a client's.
        if !startsRing, holder != Self.noConnection { toolConnections.insert(holder) }
        let isNew = holders[udid, default: []].insert(hold).inserted
        // A new hold is a new client tab whose input numbering restarts at 1 (a tab reopened after its release, while
        // other holders kept the worker); a re-attach of an existing hold keeps counting.
        if isNew { lastInputSeq[InputKey(connection: holder, session: params.sessionID, udid: udid)] = nil }
        // #352 measurement: entry → ringStart reply, by how the worker was found.
        let started = ContinuousClock.now
        let path = warm[udid] != nil || waking[udid] != nil ? "warm" : registry.worker(for: udid) == nil ? "cold" : "attached"
        let signpostID = Self.signposter.makeSignpostID()
        var interval: OSSignpostIntervalState? = Self.signposter.beginInterval("attach", id: signpostID, "\(path, privacy: .public)")
        do {
            try await attach(params)
            let ring = startsRing ? try await refreshRing(udid: udid) : nil
            interval.take().map { Self.signposter.endInterval("attach", $0) }
            let elapsed = started.duration(to: .now)
            let milliseconds = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
            if startsRing {
                Self.logger.info("""
                    attach \(udid, privacy: .public) \(path, privacy: .public): ring in \
                    \(milliseconds, format: .fixed(precision: 1), privacy: .public) ms
                    """)
            } else {
                Self.logger.info("attach \(udid, privacy: .public) \(path, privacy: .public): ring none")
            }
            try await requireHold(hold, udid: udid)
            // AX only on the first read for this worker (extra holders re-read simctl only).
            await refreshSettings(udid: udid, readAX: settings[udid] == nil)
            try await requireHold(hold, udid: udid)
            await changed()
            return SimulatorAttached(udid: udid, streamID: streamID, width: ring?.width ?? 0, height: ring?.height ?? 0,
                                     orientationDegrees: ring?.orientationDegrees ?? 0, ringName: wantsRing ? ring?.name : nil)
        } catch {
            interval.take().map { Self.signposter.endInterval("attach", $0) }
            if isNew {
                dropHold(hold, udid: udid)
                // E.g. cancelled in `ringStart` after the worker registered: no hold left would ever detach it.
                if holders[udid] == nil, registry.contains(udid) { await teardown(udid) }
            }
            throw error
        }
    }

    /// A hold released across an attach's await: the last one gone detaches; the attach fails.
    private func requireHold(_ hold: HoldKey, udid: String) async throws {
        guard holders[udid]?.contains(hold) != true else { return }
        if holders[udid] == nil { await teardown(udid) }
        throw ProtocolError(code: .simulatorUnavailable, message: "The simulator was detached while attaching")
    }

    /// `simulator.detach`: drops `holder`'s hold for `params.sessionID`; the last hold on the udid sends it warm (`retire`). No
    /// such hold: no-op. Otherwise `onRelease` runs with `connectionReleased`: false while the connection still holds
    /// the udid under another session (its stream drops only that session; lane and input stay), true for its last
    /// hold (its video stream for the udid ends; its input is refused).
    func release(_ params: SimulatorDeviceParams, holder: UUID) async throws {
        let hold = HoldKey(connection: holder, session: params.sessionID)
        guard holders[params.udid]?.contains(hold) == true else { return }
        endPointer(udid: params.udid) { $0 == hold }
        dropHold(hold, udid: params.udid)
        if holders[params.udid] == nil {
            await retire(params.udid)
        } else {
            await onRelease?(ReleasedHold(connection: holder, udid: params.udid, session: params.sessionID,
                                          connectionReleased: !isHeld(params.udid, by: holder)))
        }
        await changed()
    }

    /// Drops every hold taken for `session`, whoever's connection, as its `detach` would (an archived session, #1330).
    func releaseHolds(session: SessionID) async {
        let held = holders.flatMap { udid, holds in holds.filter { $0.session == session }.map { (udid, $0.connection) } }
        for (udid, connection) in held {
            // Never throws: a hold gone meanwhile is a no-op.
            try? await release(SimulatorDeviceParams(sessionID: session, udid: udid), holder: connection)
        }
    }

    /// Whether `connection` holds `udid` under any session.
    private func isHeld(_ udid: String, by connection: UUID) -> Bool {
        holders[udid]?.contains { $0.connection == connection } == true
    }

    /// Runs on every release that leaves the udid held (`Daemon` wires `SimulatorLanes.release(_:)`: the session leaves
    /// the connection's stream; the connection's last hold ends its stream and lane subscription).
    func setOnRelease(_ hook: @escaping @Sendable (ReleasedHold) async -> Void) { onRelease = hook }

    /// Runs at the end of every successful state-changing call (wire attach, release, detach, control, button, rotate,
    /// erase, recover, boot, shutdown; `connectionEnded` when it detached something): `Daemon` pushes `deviceStates()`.
    func setOnChange(_ hook: @escaping @Sendable () async -> Void) { onChange = hook }

    /// Runs before each `boot(_:)`, for a valid udid (#1577: xcslot writes the device's stored services).
    func setBeforeBoot(_ hook: @escaping @Sendable (String) async -> Void) { beforeBoot = hook }

    /// Publishes held and attaching devices to other daemons (#1029).
    func setUses(_ uses: SimulatorUses) {
        self.uses = uses
        publishUses()
    }

    private func publishUses() { uses?.set(Set(holders.keys).union(attaching.keys), from: .holds) }

    /// Every attached device, by udid: worker status, cached capabilities (sorted; never a hello here), recorded
    /// orientation, read-back settings with the pending AX overlay and location, and the hello's `reason.axSettings`.
    func deviceStates() async -> [SimulatorDeviceState] {
        var states: [SimulatorDeviceState] = []
        for udid in registry.udids.sorted() {
            guard let worker = registry.worker(for: udid) else { continue }
            let status = await worker.status
            let reasons = await worker.helloReasons()
            let capabilities = workerCapabilities[udid] ?? []
            states.append(SimulatorDeviceState(
                udid: udid, status: SimulatorWorkerStatus(rawValue: status.rawValue) ?? .stopped,
                capabilities: capabilities.sorted(), orientationDegrees: orientation(udid: udid),
                settings: shownSettings(udid: udid), axReason: reasons["axSettings"],
                foldable: capabilities.contains("fold") ? true : nil, hinge: folds[udid]?.hinge,
                frames: await frameStates(udid: udid, capabilities: capabilities), litScreen: litScreen(udid: udid)))
        }
        return states
    }

    /// `udid`'s cached capabilities when attached (not warm); nil otherwise (`frameImage`).
    func attachedCapabilities(udid: String) -> Set<String>? {
        registry.worker(for: udid) == nil ? nil : workerCapabilities[udid] ?? []
    }

    /// `settings[udid]` with every unexpired pending AX value laid over it and the recorded location.
    private func shownSettings(udid: String) -> SimulatorSettingValues {
        var values = settings[udid] ?? SimulatorSettingValues()
        let now = ContinuousClock.now
        for (key, pending) in pendingAX[udid] ?? [:] where pending.at.duration(to: now) < axPendingTTL {
            SimulatorReadback.setAX(key, pending.value, in: &values)
        }
        values.location = locations[udid]
        return values
    }

    /// Re-reads `udid`'s settings: simctl getters always; the worker's `axStatus` only when `readAX` and the cached
    /// capabilities have `axSettings`. Attached only; a result is dropped when the worker was detached or replaced
    /// across the read, or a newer read already applied (per-udid generation). AX: one `axStatus` outstanding per udid
    /// (joined, never duplicated), waited at most `axReadBudget` and cancelled only by teardown, never by the budget or
    /// on entering warm (a cancelled send would leave the
    /// worker busy with no pending request in front of the next one, which then times out as a wedge); it lands in
    /// `axReadLanded`, which pushes a change when nobody was still waiting for it.
    func refreshSettings(udid: String, readAX: Bool = true) async {
        guard let worker = registry.worker(for: udid), let token = workerTokens[udid] else { return }
        let generation = (settingsGenerations[udid]?.started ?? 0) + 1
        settingsGenerations[udid, default: (0, 0)].started = generation
        async let read = SimulatorReadback.simctlValues(udid: udid, simctl: simctl)
        if readAX, workerCapabilities[udid]?.contains("axSettings") == true {
            await awaitAXRead(udid: udid, worker: worker, token: token)
        }
        let values = await read
        guard workerTokens[udid] == token, generation > settingsGenerations[udid, default: (0, 0)].applied else { return }
        settingsGenerations[udid, default: (0, 0)].applied = generation
        var merged = values
        if let known = settings[udid] { SimulatorReadback.copyAX(from: known, to: &merged) }
        settings[udid] = merged
    }

    /// Starts (or joins) `udid`'s `axStatus` and waits for it at most `axReadBudget`; past it the read is marked late
    /// (its landing pushes a change) and left running.
    private func awaitAXRead(udid: String, worker: any SimWorking, token: Int) async {
        let task: Task<Void, Never>
        if let running = axReads[udid] {
            task = running.task
        } else {
            nextAXReadID += 1
            let id = nextAXReadID
            task = Task { [weak self] in
                let result = await SimulatorReadback.axStatus(worker)
                await self?.axReadLanded(udid: udid, token: token, id: id, result: result)
            }
            axReads[udid] = (id, task, false)
        }
        guard await Self.finishes(task, within: axReadBudget, clock: axReadClock) == false else { return }
        if axReads[udid]?.task == task { axReads[udid]?.late = true }
    }

    /// An `axStatus` reply (nil = failed: AX fields unknown). Applied only for the worker that was asked; pending
    /// overlay keys the read now agrees with (or that expired) are dropped. A late read pushes a change.
    private func axReadLanded(udid: String, token: Int, id: Int, result: [String: String]?) async {
        guard let read = axReads[udid], read.id == id else { return }
        axReads[udid] = nil
        guard workerTokens[udid] == token else { return }
        var values = settings[udid] ?? SimulatorSettingValues()
        SimulatorReadback.applyAX(result ?? [:], to: &values)
        settings[udid] = values
        let now = ContinuousClock.now
        pendingAX[udid] = pendingAX[udid]?.filter { key, pending in
            values[key] != pending.value && pending.at.duration(to: now) < axPendingTTL
        }
        if pendingAX[udid]?.isEmpty == true { pendingAX[udid] = nil }
        if read.late { await changed() }
    }

    /// One delayed AX re-read after an AX control (the helper may read a stale preference right after a set): replaces
    /// any scheduled one; skipped when the worker changed meanwhile; pushes a change.
    private func scheduleAXRecheck(udid: String) {
        guard let token = workerTokens[udid] else { return }
        axRechecks[udid]?.cancel()
        let delay = axRecheckDelay
        axRechecks[udid] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.axRecheck(udid: udid, token: token)
        }
    }

    private func axRecheck(udid: String, token: Int) async {
        guard workerTokens[udid] == token else { return }
        await refreshSettings(udid: udid, readAX: true)
        await changed()
    }

    /// Waits for `udid`'s scheduled AX re-read, if any (test seam).
    func awaitAXRecheck(udid: String) async { await axRechecks[udid]?.value }

    /// Whether an `axStatus` is outstanding for `udid` (test seam).
    func isReadingAX(udid: String) -> Bool { axReads[udid] != nil }

    func changed() async { await onChange?() }

    /// The connections holding `udid` (test seam).
    func holders(udid: String) -> Set<UUID> { Set((holders[udid] ?? []).map(\.connection)) }

    /// Every (connection, session) hold on `udid` (test seam).
    func holds(udid: String) -> Set<HoldKey> { holders[udid] ?? [] }

    private func dropHold(_ hold: HoldKey, udid: String) {
        holders[udid]?.remove(hold)
        if holders[udid]?.isEmpty == true { holders[udid] = nil }
    }

    /// The recorded ring for `udid` (the video lane maps it: `ServiceRingSource`).
    func ring(udid: String) -> RingInfo? { rings[udid] }

    /// A reader found the ring it mapped (epoch `staleEpoch`) retired by the worker (resize/restart). Recorded ring
    /// already newer → returned as is; still `staleEpoch` → re-read with `ringStart`, which records the new ring and
    /// unlinks the stale name (no leak once the worker later stops). nil when unattached or the re-read fails.
    func refreshRingIfStale(udid: String, staleEpoch: UInt32) async -> RingInfo? {
        guard let recorded = rings[udid] else { return nil }
        guard recorded.epoch == staleEpoch else { return recorded }
        return try? await refreshRing(udid: udid)
    }

    /// Runs in every `teardown` (`detach`, `shutdown`, `erase`, warm expiry), on entering warm (`retire`, before its
    /// `ringStop`) and for every attached udid in `shutdownAll`, after the udid's ring is forgotten (`ring(udid:)` nil
    /// during the hook; `teardown` also drops the worker token) and before the worker or its ring stops: the video lanes
    /// stop that udid's streams (`Daemon` wires `SimulatorLanes.detach`).
    func setOnDetach(_ hook: @escaping @Sendable (String) async -> Void) { onDetach = hook }

    private func refreshRing(udid: String) async throws -> RingInfo? {
        guard let worker = registry.worker(for: udid), let token = workerTokens[udid] else {
            throw ProtocolError(code: .simulatorUnavailable, message: "The simulator was detached while attaching")
        }
        guard await capabilities(udid: udid).contains("framebuffer") else {
            guard workerTokens[udid] == token else { throw detachedWhileAttaching }
            await forgetRing(udid: udid, worker: worker)
            return nil
        }
        let request = ringRequests[udid, default: (0, 0)].sent + 1
        ringRequests[udid, default: (0, 0)].sent = request
        // A cancelled attach propagates; any other failure is a non-fatal "no ring".
        let reply: SimWorkerReply?
        do { reply = try await worker.send(SimWorkerRequest(op: "ringStart", args: [:])) } catch is CancellationError {
            throw CancellationError()
        } catch { reply = nil }
        // Detached (or shut down, or detached and re-attached) across the await: that path already stopped this
        // worker and forgot its ring; drop what it made.
        guard workerTokens[udid] == token, registry.worker(for: udid) != nil else {
            if let name = reply.flatMap(Self.ringInfo)?.name { shm_unlink(name) }
            throw detachedWhileAttaching
        }
        // A newer `ringStart` already answered: keep its ring. This reply's ring (if another) was retired by then.
        guard request > ringRequests[udid, default: (0, 0)].applied else {
            if let name = reply.flatMap(Self.ringInfo)?.name, let recorded = rings[udid], recorded.name != name { shm_unlink(name) }
            return rings[udid]
        }
        ringRequests[udid, default: (0, 0)].applied = request
        guard let reply, let info = Self.ringInfo(reply) else {
            Self.logger.error("ringStart failed for \(udid, privacy: .public): \(reply?.message ?? "no usable reply", privacy: .public)")
            await forgetRing(udid: udid, worker: worker)
            return nil
        }
        if let old = rings[udid], old.name != info.name { shm_unlink(old.name) }
        rings[udid] = info
        return info
    }

    /// Forgets `udid`'s ring; unlinks its name only when the worker isn't running (a crashed child's ring outlives it;
    /// a live worker still owns and serves its ring).
    private func forgetRing(udid: String, worker: any SimWorking) async {
        guard let old = rings.removeValue(forKey: udid) else { return }
        if await worker.status != .running { shm_unlink(old.name) }
    }

    /// Why an attach whose worker went away across an await fails: service closed, else detached.
    private var detachedWhileAttaching: ProtocolError {
        closed ? Self.shuttingDown : ProtocolError(code: .simulatorUnavailable, message: "The simulator was detached while attaching")
    }

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "simulators")
    private static let signposter = OSSignposter(subsystem: "dev.percolator.daemon", category: "simulators")

    /// Worker + hello only, no ring (the payload-less form; `attach(_:wantsRing:streamID:)` adds the ring).
    func attach(_ params: SimulatorDeviceParams) async throws {
        let udid = params.udid
        try validator(udid)
        // After `shutdownAll` nothing would stop a new worker.
        if closed { throw Self.shuttingDown }
        await wake(udid)
        guard registry.worker(for: udid) == nil else { return }
        // An attach already in its hello: join it (one worker, one child) and share its outcome.
        if let inFlight = attaching[udid] {
            try await inFlight.task.value
            return
        }
        nextAttachToken += 1
        let token = nextAttachToken
        let task = Task { try await self.startWorker(udid: udid, token: token) }
        attaching[udid] = (token, task)
        try await task.value
    }

    /// Factory + hello, then registers unless `detach`/`shutdown`/`shutdownAll` ran across the hello (token cleared).
    private func startWorker(udid: String, token: Int) async throws {
        let worker = workerFactory(udid)
        let inputs = poseInputs
        await worker.setEventHandler { event in inputs.yield(.pose(udid: udid, token: token, event: event)) }
        defer { if attaching[udid]?.token == token { attaching[udid] = nil } }
        // Hello first: a worker that can't answer is never left registered. `UnavailableWorker` answers with no capabilities.
        let capabilities: Set<String>
        do { capabilities = try await worker.capabilities() } catch {
            await worker.stop()
            throw error
        }
        // A new worker assumes portrait: re-apply the device's recorded orientation before registering it, so no caller
        // reaches it still in portrait (best effort).
        await reapplyOrientation(udid: udid, worker: worker)
        let seed = await foldSeed(worker, capabilities: capabilities)
        guard !closed, attaching[udid]?.token == token else {
            await worker.stop()
            throw closed ? Self.shuttingDown
                : ProtocolError(code: .simulatorUnavailable, message: "The simulator was detached while attaching")
        }
        registry.insert(worker, for: udid)
        workerTokens[udid] = token
        workerCapabilities[udid] = capabilities
        folds[udid] = seed
        clearInputSeq(udid: udid)
    }

    /// A foldable's hinge, lit screen and picture turn, read from its worker (`foldStatus`; best effort: a failure or an
    /// invalid hinge leaves all unknown). Only the picture follows the lit screen; the device rotation stays recorded apart.
    private func foldSeed(_ worker: any SimWorking, capabilities: Set<String>) async -> SimulatorFoldRecord? {
        guard capabilities.contains("fold"),
              let reply = try? await worker.send(SimWorkerRequest(op: "foldStatus", args: [:])), reply.ok,
              SimulatorFoldRecord.hinge(reply.result?["angle"]) != nil else { return nil }
        var record = SimulatorFoldRecord()
        record.apply(reply.result)
        return record
    }

    /// The settle time asked of the worker's `fold` (`ms`).
    private static let foldMilliseconds = "600"

    /// `orientationSet` to the recorded orientation (none for portrait/unknown); errors ignored.
    private func reapplyOrientation(udid: String, worker: any SimWorking) async {
        guard let name = orientations[udid].flatMap(Self.orientationName) else { return }
        _ = try? await worker.send(SimWorkerRequest(op: "orientationSet", args: ["value": name]))
    }

    private static let shuttingDown = ProtocolError(code: .simulatorUnavailable, message: "The simulator service is shutting down")

    /// The attached worker's current capabilities: its cached hello (no I/O while it runs); after a crash the worker
    /// re-hellos on its relaunch, so a changed set is picked up here. Empty when not attached, the worker is unavailable,
    /// or its hello fails (fused, stopped, timed out).
    func capabilities(udid: String) async -> Set<String> {
        guard let worker = registry.worker(for: udid) else { return [] }
        guard let fresh = try? await worker.capabilities() else { return [] }
        if registry.worker(for: udid) != nil { workerCapabilities[udid] = fresh }
        return fresh
    }

    /// `simulator.button`: worker `button {name}` (home|lock|volumeUp|volumeDown). `connection` nil = in-process (no hold check).
    func button(_ params: SimulatorButtonParams, connection: UUID?) async throws {
        _ = try await workerOp(params.udid, connection: connection,
                               SimWorkerRequest(op: "button", args: ["name": params.button.rawValue]))
        await changed()
    }

    /// `simulator.rotate`: `direction` (default right) = one worker `rotate` turn; `orientation` = one absolute worker
    /// `orientationSet` (sent even when the record says it is already there: the record may be stale after a daemon
    /// restart, and one op cannot be split by another caller's turn); both = `invalidRequest`. Answers the recorded device
    /// orientation and the turn clients show.
    func rotate(_ params: SimulatorRotateParams, connection: UUID?) async throws -> SimulatorRotated {
        switch (params.direction, params.orientation) {
        case (_?, _?): throw ProtocolError(code: .invalidRequest, message: "Pass a direction or an orientation, not both")
        case (nil, let target?):
            try await turn(params.udid, SimWorkerRequest(op: "orientationSet", args: ["value": target.rawValue]),
                           landing: target.degrees, connection: connection)
        case (let direction, nil):
            try await turn(params.udid, SimWorkerRequest(op: "rotate", args: ["direction": (direction ?? .right).rawValue]),
                           landing: nil, connection: connection)
        }
        return SimulatorRotated(orientation: SimulatorOrientation(degrees: deviceOrientation(udid: params.udid)) ?? .portrait,
                                displayDegrees: orientation(udid: params.udid))
    }

    /// One worker `rotate` or `orientationSet`; records the device rotation (reply `deviceDegrees`, else `degrees`, else
    /// `landing` for an absolute set; re-applied to a new worker) and, on a foldable, the picture turn (`degrees`). A
    /// relative turn whose reply lacks `degrees` keeps the known orientation; a worker detached or replaced across the
    /// await records nothing (its successor was oriented from what was recorded then).
    private func turn(_ udid: String, _ request: SimWorkerRequest, landing: Int?, connection: UUID?) async throws {
        let token = workerTokens[udid]
        let reply = try await workerOp(udid, connection: connection, request)
        let degrees = reply.result?["degrees"].flatMap { Int($0) }
        guard let device = reply.result?["deviceDegrees"].flatMap({ Int($0) }) ?? degrees ?? landing else {
            await changed()
            return
        }
        guard token != nil, workerTokens[udid] == token else {
            throw ProtocolError(code: .simulatorUnavailable, message: "The simulator was detached while rotating")
        }
        orientations[udid] = device
        if let degrees, workerCapabilities[udid]?.contains("fold") == true { folds[udid, default: .init()].pictureDegrees = degrees }
        await changed()
    }

    /// The turn clients show for `udid` (clockwise degrees from portrait): a foldable's lit-screen picture turn when known,
    /// else the device rotation; 0 when none.
    func orientation(udid: String) -> Int { folds[udid]?.pictureDegrees ?? orientations[udid] ?? 0 }

    /// The recorded device rotation (what a new worker is turned to), 0 when none (test seam).
    func deviceOrientation(udid: String) -> Int { orientations[udid] ?? 0 }

    /// `simulator.fold`: worker `fold {angle, ms}` on a foldable device. The angle must be finite in 0...180 (`invalidRequest`,
    /// checked before anything else); the device must be attached (and held by the caller) and have the `fold` capability.
    /// Records the reply's `angle` (the worker's settled value), `screen` and `degrees` (the lit screen's picture turn);
    /// a worker detached or replaced across the await records nothing. A refusal (the helper may have stopped mid-ease)
    /// re-reads `foldStatus` before it is thrown, so the recorded hinge is the worker's. Without `fold` the hello is
    /// re-read once before refusing (#1103: one answered as the device booted saw one screen; a tool-only attach has no
    /// frame pump to announce the second).
    func fold(_ params: SimulatorFoldParams, connection: UUID?) async throws {
        guard SimulatorFoldRecord.validHinge(params.angle) else {
            throw ProtocolError(code: .invalidRequest, message: "Invalid hinge angle")
        }
        let worker = try heldWorker(params.udid, connection: connection, refusal: "Attach the simulator first")
        let token = workerTokens[params.udid]
        if workerCapabilities[params.udid]?.contains("fold") != true {
            rederiveCapabilities(udid: params.udid)
            await awaitCapabilityRefresh(udid: params.udid)
            guard token != nil, workerTokens[params.udid] == token else {
                throw ProtocolError(code: .simulatorUnavailable, message: "The simulator was detached while folding")
            }
        }
        guard workerCapabilities[params.udid]?.contains("fold") == true else {
            throw ProtocolError(code: .simulatorUnavailable, message: "This simulator can't be folded")
        }
        let reply = try await worker.send(SimWorkerRequest(
            op: "fold", args: ["angle": SimulatorFoldRecord.argument(params.angle), "ms": Self.foldMilliseconds]))
        guard token != nil, workerTokens[params.udid] == token else {
            throw ProtocolError(code: .simulatorUnavailable, message: "The simulator was detached while folding")
        }
        guard reply.ok else {
            let seed = await foldSeed(worker, capabilities: ["fold"])
            if let seed, workerTokens[params.udid] == token { folds[params.udid] = seed }
            await changed()
            throw ProtocolError(code: .simulatorUnavailable, message: reply.message ?? "The simulator refused fold")
        }
        var record = folds[params.udid] ?? SimulatorFoldRecord()
        record.hinge = SimulatorFoldRecord.normalized(params.angle)
        record.apply(reply.result)
        folds[params.udid] = record
        await changed()
    }

    /// The hinge recorded for `udid` (nil: not foldable, unknown, or not attached).
    func hinge(udid: String) -> Double? { folds[udid]?.hinge }

    /// Whether `udid`'s inner screen is recorded lit (nil: unknown or not foldable).
    func innerLit(udid: String) -> Bool? { folds[udid]?.innerLit }

    /// The attached worker's ok reply. Unattached, a held device asked by a connection without a hold, or ok:false →
    /// `simulatorUnavailable` (the worker's message); a thrown worker error (e.g. `workerFuse`) passes through.
    private func workerOp(_ udid: String, connection: UUID?, _ request: SimWorkerRequest) async throws -> SimWorkerReply {
        let worker = try heldWorker(udid, connection: connection, refusal: "Attach the simulator first")
        let reply = try await worker.send(request)
        guard reply.ok else {
            throw ProtocolError(code: .simulatorUnavailable, message: reply.message ?? "The simulator refused \(request.op)")
        }
        return reply
    }

    /// The attached worker, when `connection` (nil = in-process, unchecked) may drive it: a held device only from a holder.
    func heldWorker(_ udid: String, connection: UUID?, refusal: String) throws -> any SimWorking {
        guard let worker = registry.worker(for: udid),
              connection.map({ connection in holders[udid] == nil || isHeld(udid, by: connection) }) ?? true else {
            throw ProtocolError(code: .simulatorNotAttached, message: refusal)
        }
        return worker
    }

    /// `simulator.erase`: only a listed, shut-down device. Every hold dropped (forced detach), orientation forgotten,
    /// then `simctl erase`.
    func erase(_ params: SimulatorDeviceParams) async throws {
        try validator(params.udid)
        guard let state = try await provider.state(of: params.udid) else {
            throw ProtocolError(code: .notFound, message: "No such simulator")
        }
        guard state == .shutdown else {
            throw ProtocolError(code: .invalidRequest, message: "Shut down the simulator before erasing it")
        }
        await teardown(params.udid)
        orientations[params.udid] = nil
        locations[params.udid] = nil
        // The detach happened either way: reported even when simctl fails.
        do { try await provider.erase(udid: params.udid) } catch {
            await changed()
            throw error
        }
        await changed()
    }

    /// `simulator.recover`: a fused worker gets `recover()` then, when it had a ring, a ring re-ask (`ringStart` relaunches
    /// it); a ring-less one (tool-only holds, #1286) is relaunched by a hello alone, never starting a frame pump nobody
    /// reads. Every worker then drops its cached hello and re-hellos (the AX helper Retry: a fixed toolchain is picked up).
    func recover(_ params: SimulatorDeviceParams, connection: UUID?) async throws {
        let worker = try heldWorker(params.udid, connection: connection, refusal: "Attach the simulator before recovering it")
        let fused = await worker.status == .fused
        if fused { await worker.recover() }
        await worker.invalidateCapabilities()
        if fused, rings[params.udid] != nil {
            // `refreshRing` asks `capabilities(udid:)` first (the relaunch's one hello), then `ringStart`; the relaunched
            // child assumes portrait, so the recorded orientation is re-applied.
            _ = try? await refreshRing(udid: params.udid)
            await reapplyOrientation(udid: params.udid, worker: worker)
        } else {
            _ = await capabilities(udid: params.udid)
            if fused { await reapplyOrientation(udid: params.udid, worker: worker) }
        }
        // A fixed toolchain (AX helper Retry) makes the accessibility values readable now.
        await refreshSettings(udid: params.udid, readAX: true)
        await changed()
    }

    /// Forced `teardown` plus a change report: clears every hold on the udid. (`shutdown`, `erase` and a last-hold
    /// `release` call `teardown` themselves; `shutdownAll` has its own path.)
    func detach(_ params: SimulatorDeviceParams) async throws {
        await teardown(params.udid)
        await changed()
    }

    /// Read-back state of `udid` dropped; its outstanding `axStatus` and scheduled re-read cancelled (the worker is going).
    private func forgetSettings(udid: String) {
        settings[udid] = nil
        locations[udid] = nil
        pendingAX[udid] = nil
        settingsGenerations[udid] = nil
        axReads.removeValue(forKey: udid)?.task.cancel()
        axRechecks.removeValue(forKey: udid)?.cancel()
    }

    /// The last hold on `udid` went (`release`, `connectionEnded`): the worker goes warm for `warmGrace` instead of
    /// stopping (zero grace, a closed service or no registered worker → `teardown` now). Warm = not attached for clients
    /// (`worker(for:)` nil: no input, actions, states, ring refresh), lanes detached (`onDetach`, first: else the lane
    /// watchdog's remap would `ringStart` again), ring stopped + unlinked, AX recheck cancelled (an outstanding AX read
    /// lands), input state cleared; worker, its token, capabilities, folds and settings kept. Then the grace timer runs
    /// `teardown`.
    private func retire(_ udid: String) async {
        guard warmGraceValue > .zero, !closed, warm[udid] == nil, let worker = registry.worker(for: udid) else {
            await teardown(udid)
            return
        }
        nextWarmToken += 1
        let token = nextWarmToken
        registry.setWarm(udid, true)
        let ring = rings.removeValue(forKey: udid)
        // Any ringStart still in flight is now older than the applied one: its reply records nothing.
        if let requests = ringRequests[udid] { ringRequests[udid] = (requests.sent, requests.sent) }
        // The outstanding `axStatus` is left to land (token kept): cancelling it would leave the serial worker busy with
        // nothing pending in front of the next request (a wedge signal), and AX unread for a warm re-attach.
        axRechecks.removeValue(forKey: udid)?.cancel()
        // `inputTail` stays with the worker: a pointer's queued `end` must not reach it after a re-attached client's `begin`.
        clearInputSeq(udid: udid)
        let onDetach = onDetach, budget = ringStopBudgetValue, stopClock = ringStopClock
        let settle = Task {
            await onDetach?(udid)
            guard let ring else { return }
            await Self.stopRing(worker, budget: budget, clock: stopClock)
            shm_unlink(ring.name)
        }
        warm[udid] = WarmEntry(token: token, settle: settle)
        await settle.value
        guard warm[udid]?.token == token else { return }
        let grace = warmGraceValue, clock = graceClock
        warm[udid]?.grace = Task { [weak self] in
            guard (try? await clock.sleep(for: grace)) != nil else { return }
            await self?.warmExpired(udid: udid, token: token)
        }
    }

    private func warmExpired(udid: String, token: Int) async {
        guard warm[udid]?.token == token else { return }
        await teardown(udid)
    }

    /// A warm `udid` attached again: the timer is cancelled, then (once the ring stop finished, so no `ringStart` reaches
    /// the worker before its `ringStop`) the worker is attached once more. Concurrent attaches all wait for that same
    /// settle (`waking`) before the registered-worker check; the registry stays marked warm until it completes. Loops
    /// when the device went warm again meanwhile.
    private func wake(_ udid: String) async {
        while true {
            if let entry = warm.removeValue(forKey: udid) {
                entry.grace?.cancel()
                waking[udid] = entry.settle
            }
            guard let settle = waking[udid] else { return }
            await settle.value
            if waking[udid] == settle {
                waking[udid] = nil
                registry.setWarm(udid, false)
            }
        }
    }

    /// Cancels `udid`'s warm timer and any wake (the caller tears the worker down).
    private func forgetWarm(_ udid: String) {
        warm.removeValue(forKey: udid)?.grace?.cancel()
        waking[udid] = nil
    }

    /// `detach` without the change report (callers report once for their whole call).
    private func teardown(_ udid: String) async {
        forgetWarm(udid)
        holders[udid] = nil
        attaching[udid] = nil
        // A live pointer goes with the worker.
        pointerOwners[udid] = nil
        // Forgotten before the hook's await: a lane opened meanwhile finds no ring, an in-flight ringStart is dropped.
        workerTokens[udid] = nil
        let ring = rings.removeValue(forKey: udid)
        forgetSettings(udid: udid)
        await onDetach?(udid)
        clearInputSeq(udid: udid)
        inputTail[udid] = nil
        workerCapabilities[udid] = nil
        folds[udid] = nil
        listedStates[udid] = nil
        capabilityRefreshes.removeValue(forKey: udid)?.cancel()
        guard let worker = registry.remove(udid) else {
            if let ring { shm_unlink(ring.name) }
            return
        }
        if ring != nil { await Self.stopRing(worker, budget: ringStopBudgetValue, clock: ringStopClock) }
        await worker.stop()
        // The worker unlinks on ringStop/EOF; a wedged or SIGKILLed one can't: best effort by the recorded name.
        if let ring { shm_unlink(ring.name) }
    }

    /// Input batches queued or running for `udid` (test seam).
    func pendingInputBatches(udid: String) -> Int { pendingBatches[udid] ?? 0 }

    /// Applies the control; on success records the location (`locationSet` → `"%.6f,%.6f"`, `locationClear` → none),
    /// re-reads the settings and reports the change.
    /// An AX control also lays the set value over the read-back (`pendingAX`), reads AX now and schedules one delayed
    /// re-read. Nothing is recorded when the worker was detached or replaced across the apply.
    func control(_ params: SimulatorControlParams) async throws {
        let udid = params.udid
        let token = workerTokens[udid]
        try await controls.apply(params)
        let isAX = SimulatorReadback.axKeys.contains(params.setting)
        if workerTokens[udid] == token {
            switch params.setting {
            case .locationSet: locations[udid] = SimulatorControlService.location(params.value)
            case .locationClear: locations[udid] = nil
            default:
                if isAX, token != nil { pendingAX[udid, default: [:]][params.setting] = (params.value, ContinuousClock.now) }
            }
        }
        await refreshSettings(udid: udid, readAX: isAX)
        if isAX { scheduleAXRecheck(udid: udid) }
        await changed()
    }

    /// Connection gone: its input seq keys (a new connection starts at 1) AND its holds under every session (each udid
    /// left without one is detached).
    func connectionEnded(_ connection: UUID) async {
        defer { toolConnections.remove(connection) }
        lastInputSeq = lastInputSeq.filter { $0.key.connection != connection }
        var detached = false
        for udid in holders.filter({ $0.value.contains { $0.connection == connection } }).keys.sorted() {
            endPointer(udid: udid) { $0.connection == connection }
            holders[udid] = holders[udid]?.filter { $0.connection != connection }
            if holders[udid]?.isEmpty == true { holders[udid] = nil }
            guard holders[udid] == nil else { continue }
            await retire(udid)
            detached = true
        }
        if detached { await changed() }
    }

    private func clearInputSeq(udid: String) {
        lastInputSeq = lastInputSeq.filter { $0.key.udid != udid }
    }

    func input(_ params: SimulatorInputParams, connection: UUID = SimulatorService.noConnection) async throws {
        // A held device takes input only from its holders (a connection that released it no longer drives it); one
        // attached without a holder (`attach(_:)`, in-process) takes it from anyone.
        guard let worker = registry.worker(for: params.udid),
              holders[params.udid] == nil || isHeld(params.udid, by: connection) else {
            throw ProtocolError(code: .simulatorNotAttached, message: "Attach the simulator before sending input")
        }
        try Self.validate(params.events)
        // `seq` is consumed once the batch passes validation; a failed batch is not retried and does not block later seqs.
        let key = InputKey(connection: connection, session: params.sessionID, udid: params.udid)
        guard params.seq > (lastInputSeq[key] ?? 0) else { return }
        lastInputSeq[key] = params.seq
        let previous = inputTail[params.udid]
        let events = params.events
        let task = Task<Void, any Error> {
            _ = await previous?.result
            // A failed event never strands a touch down: the remaining `.up` events are still attempted, then the first
            // error is thrown. The batch is not retried by the daemon (its seq was consumed at validation).
            var firstError: (any Error)?
            for event in events where firstError == nil || event.phase == .up {
                do {
                    let reply = try await worker.send(SimWorkerRequest(op: "touch", args: [
                        "phase": event.phase.rawValue, "x": String(format: "%.6f", event.x), "y": String(format: "%.6f", event.y),
                        "pointer": String(event.pointer)]))
                    guard reply.ok else { throw ProtocolError(code: .simulatorUnavailable, message: reply.message ?? "Input failed") }
                } catch { firstError = firstError ?? error }
            }
            if let firstError { throw firstError }
        }
        inputTail[params.udid] = task
        pendingBatches[params.udid, default: 0] += 1
        defer { finishBatch(params.udid) }
        try await task.value
    }

    private func finishBatch(_ udid: String) {
        let left = (pendingBatches[udid] ?? 1) - 1
        pendingBatches[udid] = left > 0 ? left : nil
    }

    /// Closes the service: later `attach` calls throw.
    func shutdownAll() async {
        closed = true
        for entry in warm.values { entry.grace?.cancel() }
        warm.removeAll()
        waking.removeAll()
        attaching.removeAll()
        holders.removeAll()
        // Forgotten before the hooks' awaits (as in `detach`).
        workerTokens.removeAll()
        let names = rings.values.map(\.name)
        rings.removeAll()
        if let onDetach { for udid in registry.udids { await onDetach(udid) } }
        lastInputSeq.removeAll()
        pointerOwners.removeAll()
        inputTail.removeAll()
        workerCapabilities.removeAll()
        folds.removeAll()
        listedStates.removeAll()
        for refresh in capabilityRefreshes.values { refresh.cancel() }
        capabilityRefreshes.removeAll()
        for udid in Set(settings.keys).union(locations.keys).union(axReads.keys).union(axRechecks.keys) {
            forgetSettings(udid: udid)
        }
        // No ringStop: stopping closes the worker's stdin, and it unlinks its rings on EOF.
        for worker in registry.removeAll() { await worker.stop() }
        for name in names { shm_unlink(name) }
        await screenshotCache.removeAll()
    }
}
