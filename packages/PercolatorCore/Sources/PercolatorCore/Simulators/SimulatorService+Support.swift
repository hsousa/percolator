import Foundation
import PercolatorProtocol
import Synchronization

protocol SimulatorAttaching: Sendable {
    func ingest(data: Data, name: String, mimeType: String, agent: AgentID) async throws -> AttachmentInfo
}

/// The attached workers by udid. A lock-protected map so `SimulatorControlService` (its own actor) can look a worker up
/// synchronously without hopping through `SimulatorService`; the single source of truth for what is attached.
/// A warm worker (#352: released, kept alive for a quick re-attach) stays in the map but is not attached: `worker(for:)`
/// and `udids` skip it; `remove`/`removeAll` (teardown, `shutdownAll`) include it.
final class WorkerRegistry: Sendable {
    private let lock = NSLock()
    nonisolated(unsafe) private var map: [String: any SimWorking] = [:]
    nonisolated(unsafe) private var warm: Set<String> = []
    func worker(for udid: String) -> (any SimWorking)? { lock.withLock { warm.contains(udid) ? nil : map[udid] } }
    func insert(_ worker: any SimWorking, for udid: String) { lock.withLock { map[udid] = worker } }
    func remove(_ udid: String) -> (any SimWorking)? {
        lock.withLock {
            warm.remove(udid)
            return map.removeValue(forKey: udid)
        }
    }
    func removeAll() -> [any SimWorking] {
        lock.withLock {
            defer { map.removeAll(); warm.removeAll() }
            return Array(map.values)
        }
    }
    /// Attached udids (warm ones excluded).
    var udids: [String] { lock.withLock { map.keys.filter { !warm.contains($0) } } }
    /// Whether a worker is registered for `udid`, warm or attached.
    func contains(_ udid: String) -> Bool { lock.withLock { map[udid] != nil } }
    func setWarm(_ udid: String, _ isWarm: Bool) {
        lock.withLock {
            if isWarm, map[udid] != nil { warm.insert(udid) } else { warm.remove(udid) }
        }
    }
}

extension SimulatorService {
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

    /// nil unless `reply` is ok with a name and positive width/height (orientation 0 and epoch 0 when absent).
    static func ringInfo(_ reply: SimWorkerReply) -> RingInfo? {
        guard reply.ok, let result = reply.result, let name = result["name"], !name.isEmpty,
              let width = result["width"].flatMap({ Int($0) }), width > 0,
              let height = result["height"].flatMap({ Int($0) }), height > 0 else { return nil }
        return RingInfo(name: name, width: width, height: height,
                        orientationDegrees: result["orientationDegrees"].flatMap { Int($0) } ?? 0,
                        epoch: result["epoch"].flatMap { UInt32($0) } ?? 0)
    }

    /// `ringStop`, bounded by `ringStopBudget` (the send is cancelled past it).
    static func stopRing(_ worker: any SimWorking, budget: Duration, clock: any Clock<Duration>) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { _ = try? await worker.send(SimWorkerRequest(op: "ringStop", args: [:])) }
            group.addTask { try? await clock.sleep(for: budget) }
            await group.next()
            group.cancelAll()
        }
    }

    /// Worker `orientationSet` value for recorded degrees; nil for portrait (a new worker starts there).
    static func orientationName(degrees: Int) -> String? {
        switch degrees {
        case 90: "landscapeRight"
        case 180: "portraitUpsideDown"
        case 270: "landscapeLeft"
        default: nil
        }
    }

    static func validate(_ events: [SimulatorTouch]) throws {
        guard events.count <= maxEventsPerBatch else {
            throw ProtocolError(code: .invalidRequest, message: "Too many touch events in one batch")
        }
        for event in events {
            guard (0...1).contains(event.x), (0...1).contains(event.y), (0...maxPointer).contains(event.pointer) else {
                throw ProtocolError(code: .invalidRequest, message: "Invalid touch event")
            }
        }
    }
}

/// `SimulatorService`'s constants and value types (kept out of the actor's file, which holds its state and logic).
extension SimulatorService {
    static let maxEventsPerBatch = 64
    /// The worker is single-touch (`touch` refuses pointer ≠ 0, "multi-touch not supported"): refuse early here.
    static let maxPointer = 0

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

    /// How long a released device's worker stays warm (alive, ring stopped) for a quick re-attach (#352).
    static let warmGrace: Duration = .seconds(45)

    /// A non-last release (`setOnRelease`): `connectionReleased` = the connection holds the udid under no session now.
    struct ReleasedHold: Sendable, Equatable {
        let connection: UUID
        let udid: String
        let session: SessionID
        let connectionReleased: Bool
    }
}
