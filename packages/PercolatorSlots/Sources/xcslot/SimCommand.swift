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
        let body = { ensureLocked(name: name, type: type, runtime: runtime, worktree: path, sims: sims, xcrun: xcrun) }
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

    private static func ensureLocked(name: String, type: String, runtime: String?, worktree: String, sims: SimRegistry, xcrun: String) -> EnsureOutcome {
        let failed = EnsureOutcome(status: ExitCode.failure)
        let listed = run(xcrun, ["simctl", "list", "-j"])
        guard listed.status == 0, let catalog = try? SimCatalog.parse(listed.stdout) else {
            Console.error("xcslot: xcrun simctl list failed (\(listed.failureDetail))")
            return failed
        }
        // An unreadable registry reads as empty (`SimRegistry`): ownership then goes unchecked.
        let registry = (try? sims.entries()) ?? []
        let plan: SimEnsurePlan
        do {
            plan = try SimEnsure.plan(
                catalog: catalog, name: name, type: type, runtime: runtime, registry: registry, worktree: worktree,
                isDirectory: SimRegistry.mayBeDirectory)
        } catch {
            Console.error("xcslot: \(error.message)")
            return failed
        }
        switch plan {
        case .reuse(let udid, let needsRegister):
            if needsRegister { register(udid, name: name, worktree: worktree, sims: sims) }
            Console.out(udid)
            return EnsureOutcome(status: ExitCode.ok)
        case .create(let typeID, let runtimeID, let runtimeName):
            Console.error("xcslot: creating \(name) (\(type), \(runtimeName.isEmpty ? runtimeID : runtimeName))")
            let created = run(xcrun, ["simctl", "create", name, typeID, runtimeID])
            let udid = String(decoding: created.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard created.status == 0, !udid.isEmpty, !udid.contains(where: \.isWhitespace) else {
                Console.error("xcslot: xcrun simctl create failed (\(created.failureDetail))")
                return failed
            }
            register(udid, name: name, worktree: worktree, sims: sims)
            Console.out(udid)
            return EnsureOutcome(status: ExitCode.ok, created: true)
        }
    }

    private static func register(_ udid: String, name: String, worktree: String, sims: SimRegistry) {
        do {
            try sims.register(udid: udid, worktree: worktree)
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

    private static func xcrun(_ environment: [String: String]) -> String {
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

    private static func directoryExists(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return !path.isEmpty && FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    struct Output {
        var status: Int32
        var stdout: Data
        var stderr: String
        /// Set when the executable could not be started.
        var launchError: String?

        var failureDetail: String {
            if let launchError { return launchError }
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty ? "exit \(status)" : detail
        }
    }

    /// Runs `executable args…` (stdin /dev/null), capturing stdout and stderr. stderr drains on another thread so a
    /// chatty child never blocks on a full pipe while stdout is read.
    private static func run(_ executable: String, _ arguments: [String]) -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        // Not `waitUntilExit()`: it can miss an exit that lands as it starts (here: right after the pipes' EOF) and
        // block forever. The handler is set before `run()`, so it can't be missed.
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            return Output(status: -1, stdout: Data(), stderr: "", launchError: "\(executable): \(error.localizedDescription)")
        }
        let stderrBox = StderrBox()
        let drained = DispatchSemaphore(value: 0)
        let reader = errors.fileHandleForReading
        Thread.detachNewThread {
            stderrBox.data = reader.readDataToEndOfFile()
            drained.signal()
        }
        let stdout = output.fileHandleForReading.readDataToEndOfFile()
        drained.wait()
        exited.wait()
        return Output(status: process.terminationStatus, stdout: stdout, stderr: String(decoding: stderrBox.data, as: UTF8.self))
    }

    /// Written by the stderr thread before `drained` is signalled, read after the wait.
    private final class StderrBox: @unchecked Sendable {
        var data = Data()
    }
}
