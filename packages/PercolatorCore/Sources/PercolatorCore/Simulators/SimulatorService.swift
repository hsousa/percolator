import Foundation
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
}

/// Simulator host surface: list/boot/shutdown, attach (worker lifecycle), ordered touch input, screenshots, controls.
actor SimulatorService {
    static let maxEventsPerBatch = 64
    static let maxPointer = 9
    private static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    private let provider: SimulatorProvider
    private let controls: SimulatorControlService
    private let simctl: any SimctlRunning
    private let workerFactory: @Sendable (String) -> any SimWorking
    private let attachments: any SimulatorAttaching
    private let registry = WorkerRegistry()
    private var closed = false
    private var lastInputSeq: [String: UInt64] = [:]
    /// Last queued input batch per udid: each batch awaits its predecessor, so batches never interleave across awaits.
    private var inputTail: [String: Task<Void, any Error>] = [:]
    private var pendingBatches: [String: Int] = [:]

    init(simctl: any SimctlRunning, workerFactory: @escaping @Sendable (String) -> any SimWorking,
         attachments: any SimulatorAttaching) {
        self.simctl = simctl
        self.workerFactory = workerFactory
        self.attachments = attachments
        provider = SimulatorProvider(simctl: simctl)
        let registry = registry
        controls = SimulatorControlService(simctl: simctl, workers: { registry.worker(for: $0) })
    }

    func isAttached(_ udid: String) -> Bool { registry.worker(for: udid) != nil }

    func list() async throws -> [SimulatorDevice] { try await provider.devices() }
    func boot(_ params: SimulatorDeviceParams) async throws { try await provider.boot(udid: params.udid) }

    /// Detaches first (worker stopped, input state cleared) so a failing `simctl shutdown` still leaves nothing attached.
    func shutdown(_ params: SimulatorDeviceParams) async throws {
        try await detach(params)
        try await provider.shutdown(udid: params.udid)
    }

    func attach(_ params: SimulatorDeviceParams) async throws {
        try SimulatorProvider.validate(params.udid)
        // After `shutdownAll` nothing would stop a new worker.
        if closed { throw ProtocolError(code: .simulatorUnavailable, message: "The simulator service is shutting down") }
        guard registry.worker(for: params.udid) == nil else { return }
        registry.insert(workerFactory(params.udid), for: params.udid)
        lastInputSeq[params.udid] = 0
    }

    func detach(_ params: SimulatorDeviceParams) async throws {
        lastInputSeq[params.udid] = nil
        inputTail[params.udid] = nil
        guard let worker = registry.remove(params.udid) else { return }
        await worker.stop()
    }

    /// Input batches queued or running for `udid`.
    // test seam
    func pendingInputBatches(udid: String) -> Int { pendingBatches[udid] ?? 0 }

    func control(_ params: SimulatorControlParams) async throws { try await controls.apply(params) }

    func input(_ params: SimulatorInputParams) async throws {
        guard let worker = registry.worker(for: params.udid) else {
            throw ProtocolError(code: .simulatorUnavailable, message: "Attach the simulator before sending input")
        }
        try Self.validate(params.events)
        // `seq` is consumed once the batch passes validation; a failed batch is not retried and does not block later seqs.
        guard params.seq > (lastInputSeq[params.udid] ?? 0) else { return }
        lastInputSeq[params.udid] = params.seq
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

    /// `simctl io <udid> screenshot --type=png -` writes the PNG to stdout (the `-` target, per `simctl io help`).
    func screenshot(_ params: SimulatorScreenshotParams) async throws -> SimulatorScreenshot {
        try SimulatorProvider.validate(params.udid)
        let png: Data
        do { png = try await simctl.run(["io", params.udid, "screenshot", "--type=png", "-"]) } catch is CancellationError {
            throw CancellationError()
        } catch SimctlError.outputTooLarge {
            throw ProtocolError(code: .simulatorUnavailable, message: "simctl output was too large")
        } catch {
            throw ProtocolError(code: .simulatorUnavailable, message: "Couldn't capture the simulator screen")
        }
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
        lastInputSeq.removeAll()
        inputTail.removeAll()
        for worker in registry.removeAll() { await worker.stop() }
    }
}
