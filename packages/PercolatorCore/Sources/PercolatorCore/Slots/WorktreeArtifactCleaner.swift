import Foundation
import os
import Slots

/// Best-effort removal of what Xcode and the simulator left behind for an archived worktree. Never throws.
protocol WorktreeArtifactCleaning: Sendable {
    /// `worktree`: the path as stored, already removed from disk.
    func clean(worktree: String) async
}

/// Deletes the worktree's DerivedData folders (matched by `info.plist` `WorkspacePath`) and the simulators `xcslot`
/// registered to it. Blocking file/flock work runs on `io`, never the cooperative pool.
struct WorktreeArtifactCleaner: WorktreeArtifactCleaning {
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "slots")
    static let simctlTimeout = Duration.seconds(60)

    /// What a clean needs, resolved on first use (the daemon's environment may not be known at startup).
    struct Context: Sendable {
        var sims: SimRegistry
        var home: URL
        var xcrun: URL
    }

    /// Nil = resolve the Xcode setting (`IDECustomDerivedDataLocation`), else `<home>/Library/Developer/Xcode/DerivedData`.
    private let derivedData: (@Sendable () -> URL?)?
    private let context: @Sendable () async -> Context
    private let runner: any CommandRunning
    private let io = DispatchQueue(label: "percolator.slots.cleanup")

    init(
        derivedData: (@Sendable () -> URL?)? = nil, home: URL = FileManager.default.homeDirectoryForCurrentUser,
        sims: @escaping @Sendable () async -> SimRegistry, runner: any CommandRunning = ProcessRunner(),
        xcrun: URL = URL(filePath: "/usr/bin/xcrun")
    ) {
        self.derivedData = derivedData
        self.context = { Context(sims: await sims(), home: home, xcrun: xcrun) }
        self.runner = runner
    }

    /// Production: store root from `XCSLOT_HOME` (as the monitor), `HOME` for the default DerivedData, `XCSLOT_XCRUN`
    /// (the CLI's test hook) for `xcrun`; read when a clean first runs.
    init(environment: @escaping @Sendable () async -> [String: String], runner: any CommandRunning = ProcessRunner()) {
        derivedData = nil
        self.runner = runner
        context = {
            let values = await environment()
            let home = values["HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.homeDirectoryForCurrentUser
            let xcrun = URL(filePath: values["XCSLOT_XCRUN"] ?? "/usr/bin/xcrun")
            return Context(sims: await SlotMonitor.resolveStore(environment: { values }).sims, home: home, xcrun: xcrun)
        }
    }

    func clean(worktree: String) async {
        let context = await context()
        // realpath and the volume probe touch the filesystem: on `io`. The worktree is already gone, so realpath
        // resolves its deepest existing ancestor (`/var` → `/private/var`).
        let (target, caseInsensitive) = await onIO {
            let target = URL(fileURLWithPath: worktree, isDirectory: true).canonicalized
            return (target.path, target.isOnCaseInsensitiveVolume)
        }
        await cleanDerivedData(target: target, caseInsensitive: caseInsensitive, home: context.home)
        await cleanSimulators(target: target, context: context)
    }

    // MARK: DerivedData

    private func cleanDerivedData(target: String, caseInsensitive: Bool, home: URL) async {
        let root = await derivedDataRoot(home: home)
        await onIO {
            let children: [String]
            do {
                children = try FileManager.default.contentsOfDirectory(atPath: root.path)
            } catch {
                // A missing folder is the normal case for a machine that never built.
                if (error as NSError).code != NSFileReadNoSuchFileError {
                    Self.logger.error("DerivedData at \(root.path, privacy: .public) unreadable: \(error.localizedDescription, privacy: .public)")
                }
                return
            }
            for name in children {
                let folder = root.appending(path: name, directoryHint: .isDirectory)
                guard let workspace = Self.workspacePath(in: folder) else { continue }
                let resolved = URL(fileURLWithPath: workspace).canonicalized.path
                guard Self.path(resolved, isInside: target, caseInsensitive: caseInsensitive) else { continue }
                do {
                    try FileManager.default.removeItem(at: folder)
                } catch {
                    Self.logger.error("Couldn't delete DerivedData \(folder.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    private func derivedDataRoot(home: URL) async -> URL {
        let fallback = home.appending(path: "Library/Developer/Xcode/DerivedData", directoryHint: .isDirectory)
        if let derivedData { return await onIO { derivedData() ?? fallback } }
        do {
            let result = try await runner.run(
                URL(filePath: "/usr/bin/defaults"), arguments: ["read", "com.apple.dt.Xcode", "IDECustomDerivedDataLocation"],
                currentDirectory: nil, environment: nil, timeout: .seconds(10)
            )
            let value = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            // Relative custom locations are relative to each project: not supported, use the default.
            if result.status == 0, value.hasPrefix("/") { return URL(fileURLWithPath: value, isDirectory: true) }
        } catch {
            Self.logger.error("Couldn't read the DerivedData location: \(String(describing: error), privacy: .public)")
        }
        return fallback
    }

    private static func workspacePath(in folder: URL) -> String? {
        guard let data = try? Data(contentsOf: folder.appending(path: "info.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let path = plist["WorkspacePath"] as? String, path.hasPrefix("/") else { return nil }
        return path
    }

    /// Whole-component prefix: `/a/wt` contains `/a/wt/x` and itself, not `/a/wt2`.
    static func path(_ path: String, isInside root: String, caseInsensitive: Bool) -> Bool {
        let options: String.CompareOptions = caseInsensitive ? [.caseInsensitive] : []
        let lhs = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let rhs = root.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !rhs.isEmpty, lhs.count >= rhs.count else { return false }
        return zip(lhs, rhs).allSatisfy { $0.compare($1, options: options) == .orderedSame }
    }

    // MARK: Simulators

    private func cleanSimulators(target: String, context: Context) async {
        let registry = context.sims
        let entries: [SimRegistry.Entry]
        do {
            entries = try await throwingOnIO { try registry.entries(inside: target) }
        } catch {
            Self.logger.error("Couldn't read the simulator registry: \(String(describing: error), privacy: .public)")
            return
        }
        var gone: Set<String> = []
        for entry in entries where await delete(udid: entry.udid, xcrun: context.xcrun) { gone.insert(entry.udid) }
        guard !gone.isEmpty else { return }
        do {
            try await throwingOnIO { [gone] in try registry.remove(udids: gone) }
        } catch {
            Self.logger.error("Couldn't update the simulator registry: \(String(describing: error), privacy: .public)")
        }
    }

    /// True when the simulator no longer exists.
    private func delete(udid: String, xcrun: URL) async -> Bool {
        do {
            let result = try await runner.run(
                xcrun, arguments: ["simctl", "delete", udid], currentDirectory: nil, environment: nil, timeout: Self.simctlTimeout
            )
            if result.status == 0 || result.stderr.contains("Invalid device") { return true }
            Self.logger.error("simctl delete \(udid, privacy: .public) failed (\(result.status)): \(result.stderr, privacy: .public)")
        } catch {
            Self.logger.error("simctl delete \(udid, privacy: .public) failed: \(String(describing: error), privacy: .public)")
        }
        return false
    }

    private func throwingOnIO<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            io.async { continuation.resume(with: Result { try work() }) }
        }
    }

    private func onIO<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            io.async { continuation.resume(returning: work()) }
        }
    }
}
