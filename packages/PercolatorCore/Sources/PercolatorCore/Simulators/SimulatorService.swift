import Darwin
import Foundation
import os
import PercolatorProtocol
import Synchronization

protocol SimulatorAttaching: Sendable {
    func ingest(data: Data, name: String, mimeType: String, agent: AgentID) async throws -> AttachmentInfo
}

/// The attached workers by udid. A lock-protected map so `SimulatorControlService` (its own actor) can look a worker up
/// synchronously without hopping through `SimulatorService`; the single source of truth for what is attached.
private final class WorkerRegistry: Sendable {
    private let lock = NSLock()
    nonisolated(unsafe) private var map: [String: any SimWorking] = [:]
    func worker(for udid: String) -> (any SimWorking)? { lock.withLock { map[udid] } }
    func insert(_ worker: any SimWorking, for udid: String) { lock.withLock { map[udid] = worker } }
    func remove(_ udid: String) -> (any SimWorking)? { lock.withLock { map.removeValue(forKey: udid) } }
    func removeAll() -> [any SimWorking] { lock.withLock { defer { map.removeAll() }; return Array(map.values) } }
    var udids: [String] { lock.withLock { Array(map.keys) } }
}

/// Simulator host surface: list/boot/shutdown, attach (worker lifecycle), ordered touch input, screenshots, controls.
actor SimulatorService {
    static let maxEventsPerBatch = 64
    /// The worker is single-touch (`touch` refuses pointer ≠ 0, "multi-touch not supported"): refuse early here.
    static let maxPointer = 0

    let provider: SimulatorProvider
    private let controls: SimulatorControlService
    /// Read by the screenshot extension (`SimulatorService+Screenshot.swift`).
    let simctl: any SimctlRunning
    private let workerFactory: @Sendable (String) -> any SimWorking
    let attachments: any SimulatorAttaching
    private let registry = WorkerRegistry()
    let validator: SimulatorIDValidator
    private var workerCapabilities: [String: Set<String>] = [:]
    private var closed = false
    /// Attaches between factory and registration, by udid; `detach`/`shutdown`/`shutdownAll` clear them to abort.
    private var attaching: [String: (token: Int, task: Task<Void, any Error>)] = [:]
    private var nextAttachToken = 0
    /// Who keeps each device's worker alive: one hold per (connection, session) (in-process callers `noConnection`). Two
    /// sessions' tabs on one connection hold the device separately; the connection's lane and input end only when it
    /// holds the device under no session.
    private var holders: [String: Set<HoldKey>] = [:]
    /// The device rotation (degrees) a rotate turned each udid to (reply `deviceDegrees`, else `degrees`): survives detach
    /// (the device keeps it), re-applied to every NEW worker (which assumes portrait); dropped by erase. Never a
    /// foldable's lit-screen picture turn (`folds`): replaying that would rotate the real device.
    private var orientations: [String: Int] = [:]
    /// Per attached foldable (hinge, lit screen, picture turn): seeded from the worker's `foldStatus` at attach (and after
    /// a boot or a refused fold), updated by `fold`/`rotate`, dropped with the worker (`teardown`).
    private(set) var folds: [String: SimulatorFoldRecord] = [:]
    /// Capability re-reads started when an attached device booted (`rederiveCapabilities`), by udid.
    private var capabilityRefreshes: [String: Task<Void, Never>] = [:]
    /// The last boot state the device list showed per attached udid (a non-booted → booted change re-reads capabilities).
    private var listedStates: [String: SimulatorBootState] = [:]
    /// Last applied input `seq` per (connection, session, udid): each client tab numbers its own batches from 1, so one
    /// counter never swallows another's. Dropped with the udid (attach/detach/shutdown) or the connection (`connectionEnded`).
    private var lastInputSeq: [InputKey: UInt64] = [:]
    /// Last queued input batch per udid: each batch awaits its predecessor, so batches never interleave across awaits.
    private var inputTail: [String: Task<Void, any Error>] = [:]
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
    private var bootStates: (states: [String: SimulatorBootState]?, at: ContinuousClock.Instant)?
    private var bootList: Task<[String: SimulatorBootState]?, Never>?
    private let bootStateMaxAge: Duration

    /// Stands in for the connection on calls that have none (in-process tests, CLI paths).
    static let noConnection = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    /// Input numbering: each session's tab on a connection numbers its own batches (two tabs of one device on one
    /// connection never swallow each other's).
    struct InputKey: Hashable, Sendable {
        let connection: UUID
        let session: SessionID
        let udid: String
    }

    /// One hold on a device: the connection and the session it attached for.
    struct HoldKey: Hashable, Sendable {
        let connection: UUID
        let session: SessionID
    }

    struct RingInfo: Equatable, Sendable {
        var name: String
        var width: Int
        var height: Int
        var orientationDegrees: Int
        var epoch: UInt32
    }

    /// Bound on `ringStop` during detach: a wedged worker is stopped (and its name unlinked) anyway.
    static let ringStopBudget: Duration = .seconds(2)
    private let ringStopBudgetValue: Duration

    init(simctl: any SimctlRunning, workerFactory: @escaping @Sendable (String) -> any SimWorking,
         attachments: any SimulatorAttaching, validator: @escaping SimulatorIDValidator = SimulatorProvider.validateUUID,
         ringStopBudget: Duration = SimulatorService.ringStopBudget, bootStateMaxAge: Duration = .seconds(1),
         axReadBudget: Duration = SimulatorReadback.axBudget, axRecheckDelay: Duration = .milliseconds(1500),
         axPendingTTL: Duration = .seconds(10), axReadClock: any Clock<Duration> = ContinuousClock()) {
        self.ringStopBudgetValue = ringStopBudget
        self.axReadBudget = axReadBudget
        self.axReadClock = axReadClock
        self.axRecheckDelay = axRecheckDelay
        self.axPendingTTL = axPendingTTL
        self.bootStateMaxAge = bootStateMaxAge
        self.validator = validator
        self.simctl = simctl
        self.workerFactory = workerFactory
        self.attachments = attachments
        provider = SimulatorProvider(simctl: simctl, validator: validator)
        let registry = registry
        controls = SimulatorControlService(simctl: simctl, workers: { registry.worker(for: $0) }, validator: validator)
    }

    func isAttached(_ udid: String) -> Bool { registry.worker(for: udid) != nil }

    /// The attached worker's status; nil when unattached (the lane watchdog's dead-ring check).
    func workerStatus(udid: String) async -> SimWorkerStatus? { await registry.worker(for: udid)?.status }

    /// Whether `udid` is booted (the lane watchdog acts only then), from the device list: a completed one is reused for
    /// `bootStateMaxAge` after it completed; while one is in flight every caller awaits that same list (no new `simctl
    /// list` until it finishes, however long it hangs). A failed list counts as booted: a broken `simctl` must not
    /// suppress recovery. A udid missing from the list is not booted.
    func isBooted(udid: String) async -> Bool {
        let states: [String: SimulatorBootState]?
        if let done = bootStates, done.at.duration(to: ContinuousClock.now) < bootStateMaxAge {
            states = done.states
        } else if let running = bootList {
            states = await running.value
        } else {
            let provider = provider
            let task = Task { () -> [String: SimulatorBootState]? in
                let devices = try? await provider.devices()
                let result = devices.map { Dictionary($0.map { ($0.udid, $0.state) }, uniquingKeysWith: { first, _ in first }) }
                if let devices { noteListed(devices.map { ($0.udid, $0.state) }) }
                bootStates = (result, ContinuousClock.now)
                bootList = nil
                return result
            }
            bootList = task
            states = await task.value
        }
        guard let states else { return true }
        return states[udid] == .booted
    }

    func list() async throws -> [SimulatorDevice] {
        let devices = try await provider.devices()
        noteListed(devices.map { ($0.udid, $0.state) })
        return devices
    }

    /// Boots, then re-reads an attached worker's capabilities (in the background: `rederiveCapabilities`).
    func boot(_ params: SimulatorDeviceParams) async throws {
        try await provider.boot(udid: params.udid)
        rederiveCapabilities(udid: params.udid)
        await changed()
    }

    /// An attached device the list shows booted after it showed it otherwise (booted from Xcode/simctl, or by `boot`):
    /// its capabilities are re-read. First sight of a udid only records its state.
    private func noteListed(_ states: [(udid: String, state: SimulatorBootState)]) {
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
    func shutdown(_ params: SimulatorDeviceParams) async throws {
        await teardown(params.udid)
        // The detach happened either way: reported even when simctl fails.
        do { try await provider.shutdown(udid: params.udid) } catch {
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
        let isNew = holders[udid, default: []].insert(hold).inserted
        // A new hold is a new client tab whose input numbering restarts at 1 (a tab reopened after its release, while
        // other holders kept the worker); a re-attach of an existing hold keeps counting.
        if isNew { lastInputSeq[InputKey(connection: holder, session: params.sessionID, udid: udid)] = nil }
        do {
            try await attach(params)
            let ring = startsRing ? try await refreshRing(udid: udid) : nil
            try await requireHold(hold, udid: udid)
            // AX only on the first read for this worker (extra holders re-read simctl only).
            await refreshSettings(udid: udid, readAX: settings[udid] == nil)
            try await requireHold(hold, udid: udid)
            await changed()
            return SimulatorAttached(udid: udid, streamID: streamID, width: ring?.width ?? 0, height: ring?.height ?? 0,
                                     orientationDegrees: ring?.orientationDegrees ?? 0, ringName: wantsRing ? ring?.name : nil)
        } catch {
            if isNew {
                dropHold(hold, udid: udid)
                // E.g. cancelled in `ringStart` after the worker registered: no hold left would ever detach it.
                if holders[udid] == nil, registry.worker(for: udid) != nil { await teardown(udid) }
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

    /// `simulator.detach`: drops `holder`'s hold for `params.sessionID`; the last hold on the udid tears it down. No
    /// such hold: no-op. Otherwise `onRelease` runs with `connectionReleased`: false while the connection still holds
    /// the udid under another session (its stream drops only that session; lane and input stay), true for its last
    /// hold (its video stream for the udid ends; its input is refused).
    func release(_ params: SimulatorDeviceParams, holder: UUID) async throws {
        let hold = HoldKey(connection: holder, session: params.sessionID)
        guard holders[params.udid]?.contains(hold) == true else { return }
        dropHold(hold, udid: params.udid)
        if holders[params.udid] == nil {
            await teardown(params.udid)
        } else {
            await onRelease?(ReleasedHold(connection: holder, udid: params.udid, session: params.sessionID,
                                          connectionReleased: !isHeld(params.udid, by: holder)))
        }
        await changed()
    }

    /// A non-last release (`setOnRelease`): `connectionReleased` = the connection holds the udid under no session now.
    struct ReleasedHold: Sendable, Equatable {
        let connection: UUID
        let udid: String
        let session: SessionID
        let connectionReleased: Bool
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
                foldable: capabilities.contains("fold") ? true : nil, hinge: folds[udid]?.hinge))
        }
        return states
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
    /// (joined, never duplicated), waited at most `axReadBudget` and never cancelled (a cancelled send would leave the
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

    /// Whether `task` completes within `budget` on `clock`; never cancels it. The budget timer is cancelled as soon as
    /// the task finishes first (no sleeper left behind per read).
    static func finishes(_ task: Task<Void, Never>, within budget: Duration, clock: any Clock<Duration>) async -> Bool {
        let resume = Mutex<CheckedContinuation<Bool, Never>?>(nil)
        let timer = Mutex<Task<Void, Never>?>(nil)
        return await withCheckedContinuation { continuation in
            resume.withLock { $0 = continuation }
            timer.withLock {
                $0 = Task {
                    guard (try? await clock.sleep(for: budget)) != nil else { return }
                    resume.withLock { $0.take() }?.resume(returning: false)
                }
            }
            Task {
                await task.value
                timer.withLock { $0 }?.cancel()
                resume.withLock { $0.take() }?.resume(returning: true)
            }
        }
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

    private func changed() async { await onChange?() }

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

    /// Runs in every `detach` (also via `shutdown`) and for every attached udid in `shutdownAll`, after the udid's ring
    /// and worker token are forgotten (`ring(udid:)` nil during the hook) and before the worker stops: the video lanes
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
        guard workerTokens[udid] == token else {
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

    /// nil unless `reply` is ok with a name and positive width/height (orientation 0 and epoch 0 when absent).
    private static func ringInfo(_ reply: SimWorkerReply) -> RingInfo? {
        guard reply.ok, let result = reply.result, let name = result["name"], !name.isEmpty,
              let width = result["width"].flatMap({ Int($0) }), width > 0,
              let height = result["height"].flatMap({ Int($0) }), height > 0 else { return nil }
        return RingInfo(name: name, width: width, height: height,
                        orientationDegrees: result["orientationDegrees"].flatMap { Int($0) } ?? 0,
                        epoch: result["epoch"].flatMap { UInt32($0) } ?? 0)
    }

    /// Why an attach whose worker went away across an await fails: service closed, else detached.
    private var detachedWhileAttaching: ProtocolError {
        closed ? Self.shuttingDown : ProtocolError(code: .simulatorUnavailable, message: "The simulator was detached while attaching")
    }

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "simulators")

    /// `ringStop`, bounded by `ringStopBudget` (the send is cancelled past it).
    private static func stopRing(_ worker: any SimWorking, budget: Duration) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { _ = try? await worker.send(SimWorkerRequest(op: "ringStop", args: [:])) }
            group.addTask { try? await Task.sleep(for: budget) }
            await group.next()
            group.cancelAll()
        }
    }

    /// Worker + hello only, no ring (the payload-less form; `attach(_:wantsRing:streamID:)` adds the ring).
    func attach(_ params: SimulatorDeviceParams) async throws {
        let udid = params.udid
        try validator(udid)
        // After `shutdownAll` nothing would stop a new worker.
        if closed { throw Self.shuttingDown }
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

    /// `simulator.button`: worker `button {name}` (home|lock). `connection` nil = in-process (no hold check).
    func button(_ params: SimulatorButtonParams, connection: UUID?) async throws {
        _ = try await workerOp(params.udid, connection: connection,
                               SimWorkerRequest(op: "button", args: ["name": params.button.rawValue]))
        await changed()
    }

    /// `simulator.rotate`: worker `rotate {direction: right}`; records the device rotation (reply `deviceDegrees`, else
    /// `degrees`; re-applied to a new worker) and, on a foldable, the picture turn (`degrees`). A reply without `degrees`
    /// keeps the known orientation; a worker detached or replaced across the await records nothing (its successor was
    /// oriented from what was recorded then).
    func rotate(_ params: SimulatorDeviceParams, connection: UUID?) async throws -> Int {
        let token = workerTokens[params.udid]
        let reply = try await workerOp(params.udid, connection: connection,
                                       SimWorkerRequest(op: "rotate", args: ["direction": "right"]))
        guard let degrees = reply.result?["degrees"].flatMap({ Int($0) }) else {
            await changed()
            return orientation(udid: params.udid)
        }
        guard token != nil, workerTokens[params.udid] == token else {
            throw ProtocolError(code: .simulatorUnavailable, message: "The simulator was detached while rotating")
        }
        orientations[params.udid] = reply.result?["deviceDegrees"].flatMap { Int($0) } ?? degrees
        if workerCapabilities[params.udid]?.contains("fold") == true { folds[params.udid, default: .init()].pictureDegrees = degrees }
        await changed()
        return degrees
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
    /// re-reads `foldStatus` before it is thrown, so the recorded hinge is the worker's.
    func fold(_ params: SimulatorFoldParams, connection: UUID?) async throws {
        guard SimulatorFoldRecord.validHinge(params.angle) else {
            throw ProtocolError(code: .invalidRequest, message: "Invalid hinge angle")
        }
        let worker = try heldWorker(params.udid, connection: connection, refusal: "Attach the simulator first")
        guard workerCapabilities[params.udid]?.contains("fold") == true else {
            throw ProtocolError(code: .simulatorUnavailable, message: "This simulator can't be folded")
        }
        let token = workerTokens[params.udid]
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

    /// `simulator.recover`: a fused worker gets `recover()` then a ring re-ask (`ringStart` relaunches it); every worker
    /// then drops its cached hello and re-hellos (the AX helper Retry: a fixed toolchain is picked up).
    func recover(_ params: SimulatorDeviceParams, connection: UUID?) async throws {
        let worker = try heldWorker(params.udid, connection: connection, refusal: "Attach the simulator before recovering it")
        let fused = await worker.status == .fused
        if fused { await worker.recover() }
        await worker.invalidateCapabilities()
        if fused {
            // `refreshRing` asks `capabilities(udid:)` first (the relaunch's one hello), then `ringStart`; the relaunched
            // child assumes portrait, so the recorded orientation is re-applied.
            _ = try? await refreshRing(udid: params.udid)
            await reapplyOrientation(udid: params.udid, worker: worker)
        } else {
            _ = await capabilities(udid: params.udid)
        }
        // A fixed toolchain (AX helper Retry) makes the accessibility values readable now.
        await refreshSettings(udid: params.udid, readAX: true)
        await changed()
    }

    /// Worker `orientationSet` value for recorded degrees; nil for portrait (a new worker starts there).
    private static func orientationName(degrees: Int) -> String? {
        switch degrees {
        case 90: "landscapeRight"
        case 180: "portraitUpsideDown"
        case 270: "landscapeLeft"
        default: nil
        }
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

    /// `detach` without the change report (callers report once for their whole call).
    private func teardown(_ udid: String) async {
        holders[udid] = nil
        attaching[udid] = nil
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
        if ring != nil { await Self.stopRing(worker, budget: ringStopBudgetValue) }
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
        lastInputSeq = lastInputSeq.filter { $0.key.connection != connection }
        var detached = false
        for udid in holders.filter({ $0.value.contains { $0.connection == connection } }).keys.sorted() {
            holders[udid] = holders[udid]?.filter { $0.connection != connection }
            if holders[udid]?.isEmpty == true { holders[udid] = nil }
            guard holders[udid] == nil else { continue }
            await teardown(udid)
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

    private static func validate(_ events: [SimulatorTouch]) throws {
        guard events.count <= maxEventsPerBatch else {
            throw ProtocolError(code: .invalidRequest, message: "Too many touch events in one batch")
        }
        for event in events {
            guard (0...1).contains(event.x), (0...1).contains(event.y), (0...maxPointer).contains(event.pointer) else {
                throw ProtocolError(code: .invalidRequest, message: "Invalid touch event")
            }
        }
    }

    /// Closes the service: later `attach` calls throw.
    func shutdownAll() async {
        closed = true
        attaching.removeAll()
        holders.removeAll()
        // Forgotten before the hooks' awaits (as in `detach`).
        workerTokens.removeAll()
        let names = rings.values.map(\.name)
        rings.removeAll()
        if let onDetach { for udid in registry.udids { await onDetach(udid) } }
        lastInputSeq.removeAll()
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
    }
}
