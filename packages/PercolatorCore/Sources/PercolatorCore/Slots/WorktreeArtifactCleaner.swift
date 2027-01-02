import Foundation
import os
import SlotsClient

/// Best-effort removal of what Xcode and the simulator left behind for an archived worktree. Never throws.
protocol WorktreeArtifactCleaning: Sendable {
    /// `worktree`: the path as stored, already removed from disk.
    func clean(worktree: String) async
    /// Leftovers whose owner is gone (#802): DerivedData whose checkout is gone from one of `roots` (Percolator's worktree
    /// folders, `isOwnerless`), every registered simulator whose worktree is gone, and the DerivedData xcslot recorded for
    /// gone checkouts (`derived-data delete --gone`, #1221).
    func sweepOwnerless(roots: [String]) async
    /// Read-only (#804): the DerivedData folders and xcslot-registered simulators of each of `checkouts` (canonical
    /// paths), each one given to the deepest checkout holding its workspace or worktree. Checkouts with none are absent.
    func artifacts(of checkouts: [String]) async -> [String: CheckoutArtifacts]
    /// Deletes the expired private simulators (`SimulatorExpiry`) among `udids`, nil = in the whole registry, each
    /// judged again at its turn. The udids that are gone.
    @discardableResult
    func deleteExpiredSimulators(_ udids: Set<String>?) async -> Set<String>
}

extension WorktreeArtifactCleaning {
    func artifacts(of checkouts: [String]) async -> [String: CheckoutArtifacts] { [:] }
    @discardableResult
    func deleteExpiredSimulators(_ udids: Set<String>?) async -> Set<String> { [] }
}

/// What Xcode and the simulator keep for one checkout, outside it (#804).
struct CheckoutArtifacts: Sendable, Equatable {
    var derivedData: [URL] = []
    var simulators: [RegisteredSimulator] = []

    /// Disposable like the project's declared paths (#1019).
    var expiredSimulators: [RegisteredSimulator] { simulators.filter(\.isExpired) }
}

/// A simulator xcslot registered to a checkout.
struct RegisteredSimulator: Sendable, Equatable {
    var udid: String
    /// Its device folder (`…/Devices/<udid>`).
    var directory: URL
    /// `simctl list` reports it `Shutdown`; false when it is in any other state or the list couldn't be read.
    var isShutDown: Bool
    /// A private simulator `deleteExpiredSimulators` would delete now.
    var isExpired = false
}

/// Deletes the worktree's DerivedData folders (matched by `info.plist` `WorkspacePath`) and the simulators `xcslot`
/// registered to it (through `xcslot sim`, #1060). Blocking file work runs on `io`, never the cooperative pool.
struct WorktreeArtifactCleaner: WorktreeArtifactCleaning {
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "slots")

    /// Nil = resolve the Xcode setting (`IDECustomDerivedDataLocation`), else `<home>/Library/Developer/Xcode/DerivedData`.
    private let derivedData: (@Sendable () -> URL?)?
    private let home: @Sendable () async -> URL
    private let registry: any SimulatorRegistry
    private let runner: any CommandRunning
    /// Whether the daemon uses a udid: a service hold or attach, or a session tab showing it.
    private let isInUse: @Sendable (String) async -> Bool
    /// This home's daemons' use locks (#1029); nil = none known (tests).
    private let uses: SimulatorUses?
    /// Where Xcode leaves UI test log archives; nil = not swept (tests).
    private let testLogs: URL?
    private let now: @Sendable () -> Date
    private let io = DispatchQueue(label: "percolator.slots.cleanup")

    init(
        derivedData: (@Sendable () -> URL?)? = nil, home: URL = FileManager.default.homeDirectoryForCurrentUser,
        registry: any SimulatorRegistry, runner: any CommandRunning = ProcessRunner(),
        isInUse: @escaping @Sendable (String) async -> Bool = { _ in false }, uses: SimulatorUses? = nil,
        testLogs: URL? = nil, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.testLogs = testLogs
        self.now = now
        self.derivedData = derivedData
        self.home = { home }
        self.registry = registry
        self.runner = runner
        self.isInUse = isInUse
        self.uses = uses
    }

    /// Production: `HOME` from the store environment (read when a clean first runs) for the default DerivedData.
    init(
        environment: @escaping @Sendable () async -> [String: String], registry: any SimulatorRegistry,
        runner: any CommandRunning = ProcessRunner(), isInUse: @escaping @Sendable (String) async -> Bool, uses: SimulatorUses
    ) {
        derivedData = nil
        testLogs = XcodeTestLeftovers.logsFolder
        now = { Date() }
        self.registry = registry
        self.runner = runner
        self.isInUse = isInUse
        self.uses = uses
        home = {
            await environment()["HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.homeDirectoryForCurrentUser
        }
    }

    func clean(worktree: String) async {
        let home = await home()
        // realpath and the volume probe touch the filesystem: on `io`. The worktree is already gone, so realpath
        // resolves its deepest existing ancestor (`/var` → `/private/var`).
        let (target, caseInsensitive) = await onIO {
            let target = URL(fileURLWithPath: worktree, isDirectory: true).canonicalized
            return (target.path, target.isOnCaseInsensitiveVolume)
        }
        await cleanDerivedData(target: target, caseInsensitive: caseInsensitive, home: home)
        _ = await registry.changes(.delete(.inside(target)))
    }

    func sweepOwnerless(roots: [String]) async {
        let home = await home()
        // A root that doesn't exist (an unmounted volume) makes every path under it look gone.
        let existing = await onIO {
            roots.compactMap { root -> Root? in
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: root, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
                let url = URL(fileURLWithPath: root, isDirectory: true).canonicalized
                return Root(path: url.path, caseInsensitive: url.isOnCaseInsensitiveVolume)
            }
        }
        if !existing.isEmpty {
            await removeDerivedData(home: home) { Self.isOwnerless(workspace: $0, roots: existing) }
        }
        // Every registry entry whose worktree is gone, wherever it was: xcslot made each of them for that worktree.
        _ = await registry.changes(.delete(.gone))
        // DerivedData of any checkout xcslot built for (#1221: other tools' worktrees, plain `git worktree add`).
        switch await registry.call(.deleteGoneDerivedData, as: SlotsDerivedDataChanges.self) {
        case .success(let changes):
            for folder in changes.deleted { Self.logger.info("deleted DerivedData \(folder, privacy: .public)") }
            for failure in changes.failed {
                Self.logger.error("Couldn't delete DerivedData \(failure.folder, privacy: .public): \(failure.message, privacy: .public)")
            }
        case .failure(let error): Self.logger.error("xcslot derived-data failed: \(error.message, privacy: .public)")
        }
        let (derivedData, now) = (await derivedDataRoot(home: home), now())
        await onIO {
            for folder in XcodeTestLeftovers.sweep(derivedData: derivedData, logs: testLogs, now: now) {
                Self.logger.info("deleted Xcode test leftover \(folder, privacy: .public)")
            }
        }
    }

    struct Root: Sendable {
        var path: String
        var caseInsensitive: Bool
    }

    func artifacts(of checkouts: [String]) async -> [String: CheckoutArtifacts] {
        guard !checkouts.isEmpty else { return [:] }
        let home = await home()
        let caseInsensitive = await onIO { checkouts.map { URL(fileURLWithPath: $0, isDirectory: true).isOnCaseInsensitiveVolume } }
        let roots = zip(checkouts, caseInsensitive).map { Root(path: $0, caseInsensitive: $1) }
        /// The deepest checkout holding `path` (canonical).
        @Sendable func owner(_ path: String) -> String? {
            roots.filter { Self.path(path, isInside: $0.path, caseInsensitive: $0.caseInsensitive) }
                .max { $0.path.count < $1.path.count }?.path
        }
        var result: [String: CheckoutArtifacts] = [:]
        let root = await derivedDataRoot(home: home)
        let derived = await onIO { () -> [(String, URL)] in
            let children = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
            return children.sorted().compactMap { name in
                let folder = root.appending(path: name, directoryHint: .isDirectory)
                guard let workspace = Self.workspacePath(in: folder),
                      let owner = owner(URL(fileURLWithPath: workspace).canonicalized.path) else { return nil }
                return (owner, folder)
            }
        }
        for (owner, folder) in derived { result[owner, default: CheckoutArtifacts()].derivedData.append(folder) }
        guard let list = await registry.list(prefix: SimulatorExpiry.privatePrefix), !list.sims.isEmpty else { return result }
        let entries = await onIO { () -> [(String, SlotsSimList.Sim)] in
            list.sims.compactMap { sim in owner(URL(fileURLWithPath: sim.worktree, isDirectory: true).canonicalized.path).map { ($0, sim) } }
        }
        let fallback = home.appending(path: "Library/Developer/CoreSimulator/Devices", directoryHint: .isDirectory)
        for (owner, sim) in entries {
            let expired = await isDeletable(sim)
            result[owner, default: CheckoutArtifacts()].simulators.append(RegisteredSimulator(
                udid: sim.udid,
                directory: sim.directory.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? fallback.appending(path: sim.udid, directoryHint: .isDirectory),
                isShutDown: sim.state == "Shutdown", isExpired: expired
            ))
        }
        return result
    }

    // MARK: Expiry

    @discardableResult
    func deleteExpiredSimulators(_ udids: Set<String>?) async -> Set<String> {
        // An unreadable registry or device list names none.
        guard let list = await registry.list(prefix: SimulatorExpiry.privatePrefix) else { return [] }
        var deleted: Set<String> = []
        // One device per `expire`: each is checked right before its own delete, never while another's runs (up to 60 s).
        for sim in list.sims where udids?.contains(sim.udid) != false {
            guard await isDeletable(sim) else { continue }
            // Held until xcslot is done: no daemon takes it up meanwhile; one that just did refuses this (#1029).
            var claim: SimUseLock?
            if let uses {
                guard let taken = await uses.claim(udid: sim.udid) else { continue }
                claim = taken
            }
            // A use this daemon published meanwhile was refused by the claim: take it now, not at the next idle check.
            defer {
                claim?.release()
                uses?.refresh()
            }
            guard await !isInUse(sim.udid),
                  let changes = await registry.changes(.expire(prefix: SimulatorExpiry.privatePrefix, delete: .udids([sim.udid]), shutdown: []))
            else { continue }
            for udid in changes.deleted { Self.logger.info("deleted expired simulator \(udid, privacy: .public)") }
            deleted.formUnion(changes.deleted)
        }
        return deleted
    }

    /// Expired (xcslot's judgement, with a readable device list), nobody leasing it, not in use by this daemon or another
    /// (#1029); unprobeable = leased or used. xcslot checks the lease and expiry again under the name's lock.
    private func isDeletable(_ sim: SlotsSimList.Sim) async -> Bool {
        guard sim.expired, sim.leased == false else { return false }
        guard await !isInUse(sim.udid) else { return false }
        if let uses { return await !uses.isUsed(udid: sim.udid) }
        return true
    }

    /// The workspace's checkout is gone from a root: the workspace is missing (ENOENT/ENOTDIR, never an unreadable path),
    /// its nearest existing ancestor lies inside a root, and no folder from there up to the root holds `.git`. A live
    /// checkout missing only its project file (a slot on another branch, a generated project after `git clean -fdx`) keeps
    /// its DerivedData.
    static func isOwnerless(workspace: String, roots: [Root]) -> Bool {
        var ancestor = URL(fileURLWithPath: workspace).standardizedFileURL
        guard isMissing(ancestor.path) else { return false }
        repeat {
            guard ancestor.path != "/" else { return false }
            ancestor = ancestor.deletingLastPathComponent()
        } while isMissing(ancestor.path)
        var current = ancestor.canonicalized.path
        guard let root = roots.first(where: { path(current, isInside: $0.path, caseInsensitive: $0.caseInsensitive) }) else { return false }
        let rootDepth = root.path.split(separator: "/").count
        while true {
            var info = stat()
            if lstat(current + "/.git", &info) == 0 { return false }
            // Can't tell (no permission): never gone.
            guard errno == ENOENT || errno == ENOTDIR else { return false }
            if current.split(separator: "/").count <= rootDepth { return true }
            current = (current as NSString).deletingLastPathComponent
        }
    }

    /// Only ENOENT/ENOTDIR count as gone; a path `stat` can't look at (no permission) exists as far as a sweep cares.
    private static func isMissing(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) != 0 && (errno == ENOENT || errno == ENOTDIR)
    }

    // MARK: DerivedData

    private func cleanDerivedData(target: String, caseInsensitive: Bool, home: URL) async {
        await removeDerivedData(home: home) { workspace in
            let resolved = URL(fileURLWithPath: workspace).canonicalized.path
            return Self.path(resolved, isInside: target, caseInsensitive: caseInsensitive)
        }
    }

    /// Deletes each DerivedData folder whose absolute `WorkspacePath` `matches` (called on `io`).
    private func removeDerivedData(home: URL, matching matches: @escaping @Sendable (String) -> Bool) async {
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
                guard let workspace = Self.workspacePath(in: folder), matches(workspace) else { continue }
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

    private func onIO<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            io.async { continuation.resume(returning: work()) }
        }
    }
}
