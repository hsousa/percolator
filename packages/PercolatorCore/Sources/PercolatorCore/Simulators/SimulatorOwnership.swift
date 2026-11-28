import Foundation
import os
import PercolatorProtocol
import Slots

/// Which simulators belong to which checkout (#1017, ADR 0027): `xcslot`'s `sims.json`.
struct SimulatorOwnership: Sendable {
    /// A session's checkout as `xcslot` reads it (`CheckoutEnvironment`).
    struct Checkout: Sendable, Equatable {
        var worktree: String
        var label: String
    }

    /// Longest wait for another ensure of the same name.
    static let lockTimeout = Duration.seconds(30)
    static let lockPoll = Duration.milliseconds(200)

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "simulators")

    /// Global `xcslot.simIsolation`, read per call.
    let isolationEnabled: @Sendable () -> Bool
    /// `XCSLOT_HOME`/`HOME`, as `xcslot` finds its store; `XCSLOT_SIM_PREFIX` names private simulators as its runs do
    /// (the daemon's: `XcslotHome`).
    private let environment: @Sendable () async -> [String: String]
    private let clock: any Clock<Duration>
    /// Registry reads and writes block on files and flocks: never on the cooperative pool.
    private let io = DispatchQueue(label: "percolator.simulators.ownership")

    init(
        environment: @escaping @Sendable () async -> [String: String], isolationEnabled: @escaping @Sendable () -> Bool,
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.environment = environment
        self.isolationEnabled = isolationEnabled
        self.clock = clock
    }

    /// The udids registered to `worktree`; empty when the registry can't be read.
    func udids(of worktree: String) async -> Set<String> {
        let sims = await registry()
        return await onIO { Set(((try? sims.entries()) ?? []).filter { $0.worktree == worktree }.map(\.udid)) }
    }

    /// The UDID of `checkout`'s private simulator of device type `type` (nil = the default), found or created and
    /// registered as `xcslot sim ensure` does, under the same per-name lock. Failures are `simulatorUnavailable`.
    func ensure(type: String?, checkout: Checkout, simctl: any SimctlRunning) async throws -> String {
        // A simulator registered to a missing checkout would be pruned at once.
        guard await onIO({ Self.isDirectory(checkout.worktree) }) else {
            throw Self.unavailable("worktree \(checkout.worktree) is not a directory")
        }
        let typeName: String
        if let type {
            typeName = type
        } else {
            guard let found = SimEnsure.defaultType(in: try await catalog(simctl)) else {
                throw Self.unavailable("no available iOS runtime supports an iPhone; install one (Xcode > Settings > Components)")
            }
            typeName = found
        }
        let label = SimDestination.label(checkout.label)
        let prefix = SimDestination.prefix(environment: await environment())
        let sims = await registry()
        var locks: [SimRegistry.EnsureLock] = []
        var waited = Duration.zero
        for name in SimDestination.privateNames(prefix: prefix, label: label, name: typeName, worktree: checkout.worktree) {
            if let lock = try await ensureLock(name: name, sims: sims, waited: &waited) { locks.append(lock) }
        }
        let held = locks
        // Unstructured: a cancelled caller must not kill `simctl create` and leave a simulator nobody registered.
        return try await Task {
            defer { held.forEach { $0.release() } }
            return try await ensureLocked(prefix: prefix, label: label, type: typeName, worktree: checkout.worktree, sims: sims, simctl: simctl)
        }.value
    }

    /// nil = the lock can't be taken at all (I/O): ensure unlocked, as `xcslot` does.
    /// `waited` is shared by the locks of one ensure.
    private func ensureLock(name: String, sims: SimRegistry, waited: inout Duration) async throws -> SimRegistry.EnsureLock? {
        while true {
            switch await onIO({ Result { try sims.tryEnsureLock(name: name) } }) {
            case .success(let lock?):
                return lock
            case .success(nil):
                guard waited < Self.lockTimeout else {
                    throw Self.unavailable(
                        "gave up after \(Self.lockTimeout.components.seconds)s waiting for another 'sim ensure' of \(name)")
                }
                try await clock.sleep(for: Self.lockPoll)
                waited += Self.lockPoll
            case .failure(let error):
                Self.logger.error("simulator lock unavailable (\(error)); ensuring unlocked")
                return nil
            }
        }
    }

    private func ensureLocked(
        prefix: String, label: String, type: String, worktree: String, sims: SimRegistry, simctl: any SimctlRunning
    ) async throws -> String {
        let catalog = try await catalog(simctl)
        guard SimDestination.isDeviceType(type, in: catalog) else { throw Self.unavailable(SimEnsureError.unknownType(type).message) }
        let planned: Result<SimNamedPlan, SimEnsureError> = await onIO {
            do throws(SimEnsureError) {
                // An unreadable registry reads as empty: ownership then goes unchecked, as in `xcslot`.
                return .success(try SimEnsure.privatePlan(
                    catalog: catalog, prefix: prefix, label: label, type: type, runtime: nil, registry: (try? sims.entries()) ?? [],
                    worktree: worktree, isDirectory: SimRegistry.mayBeDirectory))
            } catch {
                return .failure(error)
            }
        }
        let named: SimNamedPlan
        switch planned {
        case .success(let value):
            named = value
        case .failure(let error):
            // "pick another name" is advice for `xcslot sim ensure`: a tool can't name its simulator.
            if case .ownedElsewhere(let udid, let owner) = error {
                throw Self.unavailable("simulator \(udid) belongs to \(owner); pass the udid of another simulator (simulator_list)")
            }
            throw Self.unavailable(error.message)
        }
        let name = named.name
        switch named.plan {
        case .reuse(let udid, let needsRegister):
            await record(udid, name: name, worktree: worktree, register: needsRegister, sims: sims)
            return udid
        case .create(let typeID, let runtimeID, _):
            // The shared argv starts with `simctl`, which the runner adds.
            let arguments = Array(SimEnsure.createArguments(name: name, typeID: typeID, runtimeID: runtimeID).dropFirst())
            let output = try await run(simctl, arguments, what: "create")
            guard let udid = SimEnsure.createdUDID(output) else {
                throw Self.unavailable("xcrun simctl create failed (no UDID printed)")
            }
            await record(udid, name: name, worktree: worktree, register: true, sims: sims)
            return udid
        }
    }

    private func record(_ udid: String, name: String, worktree: String, register: Bool, sims: SimRegistry) async {
        await onIO {
            do {
                if register { try sims.register(udid: udid, worktree: worktree, name: name) } else { try sims.touch(udid: udid, name: name) }
            } catch {
                Self.logger.error("could not register simulator \(udid, privacy: .public): \(error)")
            }
        }
    }

    private func catalog(_ simctl: any SimctlRunning) async throws -> SimCatalog {
        let output = try await run(simctl, ["list", "-j"], what: "list")
        guard let catalog = try? SimCatalog.parse(output) else { throw Self.unavailable("xcrun simctl list failed (unreadable output)") }
        return catalog
    }

    private func run(_ simctl: any SimctlRunning, _ arguments: [String], what: String) async throws -> Data {
        do {
            return try await simctl.run(arguments)
        } catch let error as SimctlError {
            let detail = switch error {
            case .xcrunMissing: "Xcode command line tools aren't available"
            case .timedOut: "timed out"
            case .outputTooLarge: "output was too large"
            case .failed(let status, let message):
                message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "exit \(status)" : message.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            throw Self.unavailable("xcrun simctl \(what) failed (\(detail))")
        }
    }

    private func registry() async -> SimRegistry {
        let values = await environment()
        return await SlotMonitor.resolveStore(environment: { values }).sims
    }

    private func onIO<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            io.async { continuation.resume(returning: body()) }
        }
    }

    private static func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private static func unavailable(_ message: String) -> ProtocolError {
        ProtocolError(code: .simulatorUnavailable, message: message)
    }
}
