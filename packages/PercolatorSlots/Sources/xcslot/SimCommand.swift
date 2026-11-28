import Foundation
import Slots

/// `xcslot sim register|list|prune|ensure`. Prune deletes (via `xcrun simctl delete`) registered simulators whose
/// worktree directory is gone (not one on an unmounted `/Volumes/<name>`); "Invalid device" (already deleted) counts as
/// gone. Ensure prints the UDID of the simulator called `--name`, creating and registering it as `SimEnsure.plan` says.
/// `XCSLOT_XCRUN` replaces `/usr/bin/xcrun` (test hook).
enum SimCommand {
    static func register(udid: String, worktree: String?, environment: [String: String]) -> Int32 {
        let path = worktree.map(Paths.canonical) ?? WorkspaceIdentity.detect(from: Paths.currentDirectory).worktree
        return perform(environment) { try $0.register(udid: udid, worktree: path) }
    }

    static func list(json: Bool, environment: [String: String]) -> Int32 {
        perform(environment) { sims in
            let entries = try sims.entries()
            if json {
                Console.out(try JSONOutput.encode(entries))
            } else if !entries.isEmpty {
                Console.out(entries.map { "\($0.udid)  \($0.worktree)  \($0.registeredAt.ISO8601Format())" }.joined(separator: "\n"))
            }
        }
    }

    static func prune(environment: [String: String]) -> Int32 {
        var failed = false
        let status = perform(environment) { sims in failed = try pruneGone(sims, xcrun: xcrun(environment)) }
        return status == ExitCode.ok && failed ? ExitCode.failure : status
    }

    /// Default seconds `sim ensure` waits for another one of the same name (`XCSLOT_SIM_ENSURE_WAIT` overrides).
    static let defaultEnsureWait = 300

    /// stdout = the UDID alone; progress and failures on stderr. Serialized per name by `withEnsureLock` (gives up with
    /// 75 after `XCSLOT_SIM_ENSURE_WAIT` s); registry or lock I/O failures fail open (no ownership check / unlocked /
    /// unregistered, with a note), like the run queue. The worktree must exist (a create registered to a missing one
    /// would be pruned at once). The prune after a create runs after the UDID is printed and the lock released.
    static func ensure(name: String, type: String, runtime: String?, worktree: String?, environment: [String: String]) -> Int32 {
        let path = worktree.map(Paths.canonical) ?? WorkspaceIdentity.detect(from: Paths.currentDirectory).worktree
        guard directoryExists(path) else {
            Console.error("xcslot: sim ensure: worktree \(path) is not a directory")
            return ExitCode.failure
        }
        let sims = SlotStore(root: SlotStore.defaultRoot(environment: environment)).sims
        let xcrun = xcrun(environment)
        let wait = environment["XCSLOT_SIM_ENSURE_WAIT"].flatMap { Int($0) }.flatMap { $0 >= 0 ? $0 : nil } ?? defaultEnsureWait
        let body = { () -> EnsureOutcome in
            switch ensureLocked(
                worktree: path, sims: sims, xcrun: xcrun,
                onCreate: { Console.error("xcslot: creating \(name) (\(type), \($0))") },
                plan: { catalog, registry throws(SimEnsureError) in
                    SimNamedPlan(name: name, plan: try SimEnsure.plan(
                        catalog: catalog, name: name, type: type, runtime: runtime, registry: registry, worktree: path,
                        isDirectory: SimRegistry.mayBeDirectory))
                }
            ) {
            case .success(let ensured):
                Console.out(ensured.udid)
                return EnsureOutcome(status: ExitCode.ok, created: ensured.created)
            case .failure(let failure):
                Console.error("xcslot: \(failure.message)")
                return EnsureOutcome(status: ExitCode.failure)
            }
        }
        let outcome: EnsureOutcome
        do {
            outcome = try sims.withEnsureLock(
                name: name, timeout: .seconds(wait), onWait: { Console.error("xcslot: waiting for another 'sim ensure' of \(name)") }, body)
        } catch is SimRegistry.EnsureLockTimeout {
            Console.error("xcslot: gave up waiting for another 'sim ensure' of \(name) after \(wait)s")
            return ExitCode.gaveUp
        } catch {
            Console.error("xcslot: simulator lock unavailable (\(error.reason)); ensuring \(name) unlocked")
            outcome = body()
        }
        if outcome.created { _ = try? pruneGone(sims, xcrun: xcrun) }
        return outcome.status
    }

    struct EnsureOutcome {
        var status: Int32
        var created = false
    }

    struct Ensured {
        var udid: String
        var name: String
        var created: Bool
    }

    struct EnsureFailure: Error {
        var message: String
    }

    /// The simulator `ensure` and a run's destination rewrite share, under the caller's name lock(s): list, `check` (its
    /// text refuses), `plan`, then reuse or create (`onCreate` gets the runtime first), registering it. `timeout` bounds
    /// each `simctl` call.
    static func ensureLocked(
        worktree: String, sims: SimRegistry, xcrun: String, timeout: Int? = nil,
        check: (SimCatalog) -> String? = { _ in nil }, onCreate: (String) -> Void = { _ in },
        plan: (SimCatalog, [SimRegistry.Entry]) throws(SimEnsureError) -> SimNamedPlan
    ) -> Result<Ensured, EnsureFailure> {
        func failed(_ message: String) -> Result<Ensured, EnsureFailure> { .failure(EnsureFailure(message: message)) }
        let listed = run(xcrun, ["simctl", "list", "-j"], timeout: timeout)
        guard listed.status == 0, let catalog = try? SimCatalog.parse(listed.stdout) else {
            return failed("xcrun simctl list failed (\(listed.failureDetail))")
        }
        if let refusal = check(catalog) { return failed(refusal) }
        // An unreadable registry reads as empty (`SimRegistry`): ownership then goes unchecked.
        let registry = (try? sims.entries()) ?? []
        let named: SimNamedPlan
        do throws(SimEnsureError) {
            named = try plan(catalog, registry)
        } catch {
            return failed(error.message)
        }
        let name = named.name
        switch named.plan {
        case .reuse(let udid, let needsRegister):
            if needsRegister { register(udid, name: name, worktree: worktree, sims: sims) }
            return .success(Ensured(udid: udid, name: name, created: false))
        case .create(let typeID, let runtimeID, let runtimeName):
            onCreate(runtimeName.isEmpty ? runtimeID : runtimeName)
            let created = run(
                xcrun, SimEnsure.createArguments(name: name, typeID: typeID, runtimeID: runtimeID), timeout: timeout)
            guard created.status == 0, let udid = SimEnsure.createdUDID(created.stdout) else {
                return failed("xcrun simctl create failed (\(created.failureDetail))")
            }
            register(udid, name: name, worktree: worktree, sims: sims)
            return .success(Ensured(udid: udid, name: name, created: true))
        }
    }

    private static func register(_ udid: String, name: String, worktree: String, sims: SimRegistry) {
        do {
            try sims.register(udid: udid, worktree: worktree, name: name)
        } catch {
            Console.error("xcslot: could not register \(name) (\(udid)) (\(error.reason)); delete it by hand once \(worktree) is gone")
        }
    }

    /// Deletes registered simulators of gone worktrees and drops them; true when some delete failed (entry kept).
    private static func pruneGone(_ sims: SimRegistry, xcrun: String) throws -> Bool {
        var failed = false
        var removed: Set<String> = []
        for entry in try sims.entries() where SimRegistry.worktreeIsGone(entry.worktree, isDirectory: SimRegistry.mayBeDirectory) {
            let result = run(xcrun, ["simctl", "delete", entry.udid])
            if result.status == 0 || result.stderr.contains("Invalid device") {
                removed.insert(entry.udid)
            } else {
                failed = true
                Console.error("xcslot: could not delete simulator \(entry.udid) (\(result.failureDetail)); kept")
            }
        }
        try sims.remove(udids: removed)
        Console.error("xcslot: pruned \(removed.count) simulator(s)")
        return failed
    }

    static func xcrun(_ environment: [String: String]) -> String {
        environment["XCSLOT_XCRUN"].flatMap { $0.isEmpty ? nil : $0 } ?? "/usr/bin/xcrun"
    }

    private static func perform(_ environment: [String: String], _ body: (SimRegistry) throws -> Void) -> Int32 {
        do {
            try body(SlotStore(root: SlotStore.defaultRoot(environment: environment)).sims)
            return ExitCode.ok
        } catch {
            Console.error("xcslot: simulator registry unavailable (\(error.reason))")
            return ExitCode.failure
        }
    }

    static func directoryExists(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return !path.isEmpty && FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    struct Output {
        var status: Int32
        var stdout: Data
        var stderr: String
        /// Set when the executable could not be started or was killed at its timeout.
        var launchError: String?

        var failureDetail: String {
            if let launchError { return launchError }
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty ? "exit \(status)" : detail
        }
    }

    /// Runs `executable args…` (stdin /dev/null), capturing stdout and stderr, each drained on its own thread so a chatty
    /// child never blocks on a full pipe. Past `timeout` seconds the child is killed.
    /// `environment` nil = ours.
    static func run(_ executable: String, _ arguments: [String], timeout: Int? = nil, environment: [String: String]? = nil) -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment { process.environment = environment }
        process.standardInput = FileHandle.nullDevice
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        // Not `waitUntilExit()`: it can miss an exit that lands as it starts (here: right after the pipes' EOF) and
        // block forever. The handler is set before `run()`, so it can't be missed.
        let done = DispatchGroup()
        done.enter()
        process.terminationHandler = { _ in done.leave() }
        do {
            try process.run()
        } catch {
            done.leave()
            return Output(status: -1, stdout: Data(), stderr: "", launchError: "\(executable): \(error.localizedDescription)")
        }
        let stdout = drain(output.fileHandleForReading, in: done)
        let stderr = drain(errors.fileHandleForReading, in: done)
        if done.wait(timeout: timeout.map { .now() + .seconds($0) } ?? .distantFuture) == .timedOut {
            kill(process.processIdentifier, SIGKILL)
            // Bounded: a grandchild may keep the pipes open.
            _ = done.wait(timeout: .now() + .seconds(1))
            return Output(status: -1, stdout: Data(), stderr: "", launchError: "timed out after \(timeout ?? 0)s")
        }
        return Output(status: process.terminationStatus, stdout: stdout.data, stderr: String(decoding: stderr.data, as: UTF8.self))
    }

    private static func drain(_ handle: FileHandle, in group: DispatchGroup) -> DataBox {
        let box = DataBox()
        group.enter()
        Thread.detachNewThread {
            box.data = handle.readDataToEndOfFile()
            group.leave()
        }
        return box
    }

    /// Written by its drain thread before it leaves the group, read after the wait.
    private final class DataBox: @unchecked Sendable {
        var data = Data()
    }
}
