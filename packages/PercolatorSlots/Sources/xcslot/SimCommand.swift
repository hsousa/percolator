import Foundation
import Slots

/// `xcslot sim register|list|prune`. Prune deletes (via `xcrun simctl delete`) registered simulators whose worktree
/// directory is gone (not one on an unmounted `/Volumes/<name>`); "Invalid device" (already deleted) counts as gone.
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
        let xcrun = environment["XCSLOT_XCRUN"].flatMap { $0.isEmpty ? nil : $0 } ?? "/usr/bin/xcrun"
        var failed = false
        let status = perform(environment) { sims in
            var removed: Set<String> = []
            for entry in try sims.entries() where SimRegistry.worktreeIsGone(entry.worktree, isDirectory: directoryExists) {
                switch delete(udid: entry.udid, xcrun: xcrun) {
                case .success: removed.insert(entry.udid)
                case .failure(let reason):
                    failed = true
                    Console.error("xcslot: could not delete simulator \(entry.udid) (\(reason)); kept")
                }
            }
            try sims.remove(udids: removed)
            Console.error("xcslot: pruned \(removed.count) simulator(s)")
        }
        return status == ExitCode.ok && failed ? ExitCode.failure : status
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

    struct DeleteFailure: Error {
        var reason: String
    }

    /// `xcrun simctl delete <udid>`: success, or already gone ("Invalid device").
    private static func delete(udid: String, xcrun: String) -> Result<Void, DeleteFailure> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: xcrun)
        process.arguments = ["simctl", "delete", udid]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        // Not `waitUntilExit()`: it can miss an exit that lands as it starts (here: right after stderr's EOF) and block
        // forever. The handler is set before `run()`, so it can't be missed.
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            return .failure(DeleteFailure(reason: "\(xcrun): \(error.localizedDescription)"))
        }
        let output = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        exited.wait()
        if process.terminationStatus == 0 || output.contains("Invalid device") { return .success(()) }
        let detail = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return .failure(DeleteFailure(reason: detail.isEmpty ? "exit \(process.terminationStatus)" : detail))
    }
}
