import Darwin
import Foundation
import os
import PercolatorProtocol

protocol SimulatorAttaching: Sendable {
    func ingest(data: Data, name: String, mimeType: String, agent: AgentID) async throws -> AttachmentID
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
    private static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    private let provider: SimulatorProvider
    private let controls: SimulatorControlService
    private let simctl: any SimctlRunning
    private let workerFactory: @Sendable (String) -> any SimWorking
    private let attachments: any SimulatorAttaching
    private let registry = WorkerRegistry()
    private let validator: SimulatorIDValidator
    private var workerCapabilities: [String: Set<String>] = [:]
    private var closed = false
    /// Attaches between factory and registration, by udid; `detach`/`shutdown`/`shutdownAll` clear them to abort.
    private var attaching: [String: (token: Int, task: Task<Void, any Error>)] = [:]
    private var nextAttachToken = 0
    /// Last applied input `seq` per (connection, udid): each client numbers its own batches from 1, so one connection's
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
    /// `isBooted`'s cache: the last completed device list (nil = `simctl list` failed), stamped when it COMPLETED, valid
    /// for `bootStateMaxAge`; `bootList` = the list in flight, shared by every caller (a hung list never spawns another).
    private var bootStates: (states: [String: SimulatorBootState]?, at: ContinuousClock.Instant)?
    private var bootList: Task<[String: SimulatorBootState]?, Never>?
    private let bootStateMaxAge: Duration

    /// Stands in for the connection on calls that have none (in-process tests, CLI paths).
    static let noConnection = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    struct InputKey: Hashable, Sendable {
        let connection: UUID
        let udid: String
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
         ringStopBudget: Duration = SimulatorService.ringStopBudget, bootStateMaxAge: Duration = .seconds(1)) {
        self.ringStopBudgetValue = ringStopBudget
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

    func list() async throws -> [SimulatorDevice] { try await provider.devices() }
    func boot(_ params: SimulatorDeviceParams) async throws { try await provider.boot(udid: params.udid) }

    /// Detaches first (worker stopped, input state cleared) so a failing `simctl shutdown` still leaves nothing attached.
    func shutdown(_ params: SimulatorDeviceParams) async throws {
        try await detach(params)
        try await provider.shutdown(udid: params.udid)
    }

    /// Attaches (worker + hello, as `attach(_:)`), then asks a `framebuffer`-capable worker for its ring (`ringStart`,
    /// idempotent on the worker: every attach re-asks, so a relaunched worker's new ring is reported). Ring failures
    /// are not attach failures: no ring, width/height 0. `ringName` only when `wantsRing` (local connections).
    func attach(_ params: SimulatorDeviceParams, wantsRing: Bool,
                streamID: UInt32 = SimulatorWire.streamFlag | 1) async throws -> SimulatorAttached {
        try await attach(params)
        let ring = try await refreshRing(udid: params.udid)
        return SimulatorAttached(udid: params.udid, streamID: streamID, width: ring?.width ?? 0, height: ring?.height ?? 0,
                                 orientationDegrees: ring?.orientationDegrees ?? 0, ringName: wantsRing ? ring?.name : nil)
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
        guard !closed, attaching[udid]?.token == token else {
            await worker.stop()
            throw closed ? Self.shuttingDown
                : ProtocolError(code: .simulatorUnavailable, message: "The simulator was detached while attaching")
        }
        registry.insert(worker, for: udid)
        workerTokens[udid] = token
        workerCapabilities[udid] = capabilities
        clearInputSeq(udid: udid)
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

    /// Clears a tripped crash fuse on the attached worker; no-op when not attached or the worker isn't fused.
    func recover(udid: String) async {
        await registry.worker(for: udid)?.recover()
    }

    func detach(_ params: SimulatorDeviceParams) async throws {
        attaching[params.udid] = nil
        // Forgotten before the hook's await: a lane opened meanwhile finds no ring, an in-flight ringStart is dropped.
        workerTokens[params.udid] = nil
        let ring = rings.removeValue(forKey: params.udid)
        await onDetach?(params.udid)
        clearInputSeq(udid: params.udid)
        inputTail[params.udid] = nil
        workerCapabilities[params.udid] = nil
        guard let worker = registry.remove(params.udid) else {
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

    func control(_ params: SimulatorControlParams) async throws { try await controls.apply(params) }

    /// Drops that connection's counters (every udid), so a new connection starts at 1.
    func connectionEnded(_ connection: UUID) async {
        lastInputSeq = lastInputSeq.filter { $0.key.connection != connection }
    }

    private func clearInputSeq(udid: String) {
        lastInputSeq = lastInputSeq.filter { $0.key.udid != udid }
    }

    func input(_ params: SimulatorInputParams, connection: UUID = SimulatorService.noConnection) async throws {
        guard let worker = registry.worker(for: params.udid) else {
            throw ProtocolError(code: .simulatorUnavailable, message: "Attach the simulator before sending input")
        }
        try Self.validate(params.events)
        // `seq` is consumed once the batch passes validation; a failed batch is not retried and does not block later seqs.
        let key = InputKey(connection: connection, udid: params.udid)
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

    /// `simctl io <udid> screenshot --type=png --display=primary <file>`: Xcode 27's simctl ignores the documented `-`
    /// (stdout) target and writes a file named `-` into its cwd, so the PNG goes to a file in a private 0700 temp dir that
    /// is read back and removed. `--display=primary` names the main screen: foldables (iPhone Duo) have two displays and
    /// simctl refuses to pick one ("Cannot choose between 2 displays"); there it captures `primary` (the cover screen,
    /// 1398x2034), never the inner `primary-1`.
    func screenshot(_ params: SimulatorScreenshotParams) async throws -> SimulatorScreenshot {
        try validator(params.udid)
        let directory = try await Self.makePrivateDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = directory.appending(path: "screenshot.png")
        let arguments = ["io", params.udid, "screenshot", "--type=png", "--display=primary", target.path]
        do { _ = try await simctl.run(arguments) } catch is CancellationError {
            throw CancellationError()
        } catch SimctlError.outputTooLarge {
            throw ProtocolError(code: .simulatorUnavailable, message: "simctl output was too large")
        } catch {
            throw ProtocolError(code: .simulatorUnavailable, message: "Couldn't capture the simulator screen")
        }
        let png = try await Self.readCapture(target)
        guard png.starts(with: Self.pngSignature) else {
            throw ProtocolError(code: .simulatorUnavailable, message: "The simulator didn't return a PNG image")
        }
        var id: AttachmentID?
        if let agent = params.attachTo {
            id = try await attachments.ingest(data: png, name: "Simulator \(Self.stamp(Date())).png", mimeType: "image/png",
                                              agent: agent)
        }
        return SimulatorScreenshot(png: try await Self.inlineCopy(of: png), attachmentID: id)
    }

    /// Largest capture file read back (simctl's stdout cap was 16 MiB; a foldable's inner display PNG is well under this).
    static let maxCaptureBytes = 64 << 20

    /// A fresh `percolator-sim-shot-<uuid>` directory in the temp dir, mode 0700 (created with it: never world-readable).
    @concurrent private static func makePrivateDirectory() async throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "percolator-sim-shot-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            throw ProtocolError(code: .simulatorUnavailable, message: "Couldn't capture the simulator screen")
        }
        return directory
    }

    /// The capture file's bytes; empty when simctl left none (refused as not a PNG). Over `maxCaptureBytes` → too large.
    @concurrent private static func readCapture(_ file: URL) async throws -> Data {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return Data() }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: maxCaptureBytes + 1)) ?? nil
        guard let data else { return Data() }
        guard data.count <= maxCaptureBytes else {
            throw ProtocolError(code: .simulatorUnavailable, message: "simctl output was too large")
        }
        return data
    }

    /// The PNG sent back in the response: `png` itself up to `AttachmentLimits.maxReadBytes`, else a smaller PNG re-encoded
    /// by `ImageNormalizer` (so base64-in-JSON stays under the 16 MiB frame limit). The attachment keeps full resolution.
    @concurrent private static func inlineCopy(of png: Data) async throws -> Data {
        let cap = Int(AttachmentLimits.maxReadBytes)
        if png.count <= cap { return png }
        let file = FileManager.default.temporaryDirectory.appending(path: "sim-shot-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        guard (try? png.write(to: file)) != nil,
              let encoded = ImageNormalizer.encode(file, limits: .init(maxEncodedBytes: cap, maxLongEdge: 4096, allowJPEG: false)),
              encoded.mediaType == "image/png", encoded.data.count <= cap else {
            throw ProtocolError(code: .simulatorUnavailable, message: "The screenshot was too large to return")
        }
        return encoded.data
    }

    /// `yyyy-MM-dd 'at' HH.mm.ss` in the local time zone.
    private static func stamp(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04d-%02d-%02d at %02d.%02d.%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0,
                      c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }

    /// Closes the service: later `attach` calls throw.
    func shutdownAll() async {
        closed = true
        attaching.removeAll()
        // Forgotten before the hooks' awaits (as in `detach`).
        workerTokens.removeAll()
        let names = rings.values.map(\.name)
        rings.removeAll()
        if let onDetach { for udid in registry.udids { await onDetach(udid) } }
        lastInputSeq.removeAll()
        inputTail.removeAll()
        workerCapabilities.removeAll()
        // No ringStop: stopping closes the worker's stdin, and it unlinks its rings on EOF.
        for worker in registry.removeAll() { await worker.stop() }
        for name in names { shm_unlink(name) }
    }
}
