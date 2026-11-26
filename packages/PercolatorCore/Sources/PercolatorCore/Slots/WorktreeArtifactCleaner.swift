import Foundation
import os
import Slots

/// Best-effort removal of what Xcode and the simulator left behind for an archived worktree. Never throws.
protocol WorktreeArtifactCleaning: Sendable {
    /// `worktree`: the path as stored, already removed from disk.
    func clean(worktree: String) async
    /// Leftovers whose owner is gone (#802): DerivedData whose checkout is gone from one of `roots` (Percolator's worktree
    /// folders, `isOwnerless`), and every registered simulator whose worktree is gone.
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
    private let now: @Sendable () -> Date
    /// Whether the daemon uses a udid: a service hold or attach, or a session tab showing it.
    private let isInUse: @Sendable (String) async -> Bool
    private let io = DispatchQueue(label: "percolator.slots.cleanup")

    init(
        derivedData: (@Sendable () -> URL?)? = nil, home: URL = FileManager.default.homeDirectoryForCurrentUser,
        sims: @escaping @Sendable () async -> SimRegistry, runner: any CommandRunning = ProcessRunner(),
        xcrun: URL = URL(filePath: "/usr/bin/xcrun"), now: @escaping @Sendable () -> Date = { Date() },
        isInUse: @escaping @Sendable (String) async -> Bool = { _ in false }
    ) {
        self.derivedData = derivedData
        self.context = { Context(sims: await sims(), home: home, xcrun: xcrun) }
        self.runner = runner
        self.now = now
        self.isInUse = isInUse
    }

    /// Production: store root from `XCSLOT_HOME` (as the monitor), `HOME` for the default DerivedData, `XCSLOT_XCRUN`
    /// (the CLI's test hook) for `xcrun`; read when a clean first runs.
    init(
        environment: @escaping @Sendable () async -> [String: String], runner: any CommandRunning = ProcessRunner(),
        isInUse: @escaping @Sendable (String) async -> Bool
    ) {
        derivedData = nil
        self.runner = runner
        now = { Date() }
        self.isInUse = isInUse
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

    func sweepOwnerless(roots: [String]) async {
        let context = await context()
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
            await removeDerivedData(home: context.home) { Self.isOwnerless(workspace: $0, roots: existing) }
        }
        await sweepGoneSimulators(context: context)
    }

    struct Root: Sendable {
        var path: String
        var caseInsensitive: Bool
    }

    func artifacts(of checkouts: [String]) async -> [String: CheckoutArtifacts] {
        guard !checkouts.isEmpty else { return [:] }
        let context = await context()
        let caseInsensitive = await onIO { checkouts.map { URL(fileURLWithPath: $0, isDirectory: true).isOnCaseInsensitiveVolume } }
        let roots = zip(checkouts, caseInsensitive).map { Root(path: $0, caseInsensitive: $1) }
        /// The deepest checkout holding `path` (canonical).
        @Sendable func owner(_ path: String) -> String? {
            roots.filter { Self.path(path, isInside: $0.path, caseInsensitive: $0.caseInsensitive) }
                .max { $0.path.count < $1.path.count }?.path
        }
        var result: [String: CheckoutArtifacts] = [:]
        let root = await derivedDataRoot(home: context.home)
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
        let registry = context.sims
        let entries = await onIO { () -> [(String, SimRegistry.Entry)] in
            ((try? registry.entries()) ?? []).compactMap { entry in
                owner(URL(fileURLWithPath: entry.worktree, isDirectory: true).canonicalized.path).map { ($0, entry) }
            }
        }
        guard !entries.isEmpty else { return result }
        let listing = await listedDevices(xcrun: context.xcrun)
        let fallback = context.home.appending(path: "Library/Developer/CoreSimulator/Devices", directoryHint: .isDirectory)
        for (owner, entry) in entries {
            let udid = entry.udid
            let listed = listing?[udid]
            var expired = false
            if let listing { expired = await isDeletable(entry, listing: listing, context: context) }
            result[owner, default: CheckoutArtifacts()].simulators.append(RegisteredSimulator(
                udid: udid, directory: listed?.directory ?? fallback.appending(path: udid, directoryHint: .isDirectory),
                isShutDown: listed?.state == "Shutdown", isExpired: expired
            ))
        }
        return result
    }

    // MARK: Expiry

    @discardableResult
    func deleteExpiredSimulators(_ udids: Set<String>?) async -> Set<String> {
        let context = await context()
        let registry = context.sims
        // An unreadable registry names none.
        let entries = await onIO { (try? registry.entries()) ?? [] }
        let named = entries.filter { SimulatorExpiry.isPrivate($0) && udids?.contains($0.udid) != false }
        guard !named.isEmpty, let listing = await listedDevices(xcrun: context.xcrun) else { return [] }
        let date = now()
        var gone: Set<String> = []
        for entry in named where SimulatorExpiry.isExpired(entry, listing: listing, now: date) {
            if await deleteIfStillExpired(entry, context: context) { gone.insert(entry.udid) }
        }
        return gone
    }

    /// Expired, nobody leasing it, not in use by this daemon or another (#1029); unprobeable = leased or used.
    private func isDeletable(_ entry: SimRegistry.Entry, listing: [String: SimulatorExpiry.Listed], context: Context) async -> Bool {
        guard SimulatorExpiry.isExpired(entry, listing: listing, now: now()) else { return false }
        let devices = Slots.DeviceStore(root: context.sims.root)
        let udid = entry.udid
        guard await onIO({ devices.isHeld(udid: udid) }) == false else { return false }
        guard await !isInUse(udid) else { return false }
        let uses = SimUseStore(root: context.sims.root)
        return await onIO({ uses.isUsed(udid: udid) }) == false
    }

    /// Under the name's ensure lock (held = it is being used right now): registry, device list, lease and holds read
    /// again, since earlier deletes may have taken minutes. The entry goes before the lock does.
    private func deleteIfStillExpired(_ entry: SimRegistry.Entry, context: Context) async -> Bool {
        let registry = context.sims
        let name = entry.name ?? ""
        let udid = entry.udid
        do {
            guard let lock = try await throwingOnIO({ try registry.tryEnsureLock(name: name) }) else { return false }
            defer { lock.release() }
            // The slow list first: the entry (a run may have just touched it) is read right before the delete.
            guard let listing = await listedDevices(xcrun: context.xcrun),
                  let current = try await throwingOnIO({ try registry.entries().first { $0.udid == udid } }),
                  await isDeletable(current, listing: listing, context: context) else { return false }
            // Held until the device is gone: no daemon takes it up meanwhile; one that just did refuses this (#1029).
            let uses = SimUseStore(root: registry.root)
            guard let claim = try await throwingOnIO({ try uses.claim(udid: udid) }) else { return false }
            defer { claim.release() }
            guard await delete(udid: udid, xcrun: context.xcrun) else { return false }
            Self.logger.info("deleted expired simulator \(udid, privacy: .public) (\(name, privacy: .public))")
            await forget([udid], in: registry)
            return true
        } catch {
            Self.logger.error("Couldn't expire simulator \(udid, privacy: .public): \(String(describing: error), privacy: .public)")
            return false
        }
    }

    private func forget(_ udids: Set<String>, in registry: SimRegistry) async {
        do {
            try await throwingOnIO { try registry.remove(udids: udids) }
        } catch {
            Self.logger.error("Couldn't update the simulator registry: \(String(describing: error), privacy: .public)")
        }
    }

    /// `simctl list devices --json` by udid (device folder = the parent of `dataPath`); nil when it fails.
    private func listedDevices(xcrun: URL) async -> [String: SimulatorExpiry.Listed]? {
        struct Listing: Decodable {
            struct Device: Decodable {
                var udid: String
                var state: String
                var dataPath: String?
            }
            var devices: [String: [Device]]
        }
        do {
            let result = try await runner.run(
                xcrun, arguments: ["simctl", "list", "devices", "--json"], currentDirectory: nil, environment: nil, timeout: Self.simctlTimeout
            )
            guard result.status == 0 else {
                Self.logger.error("simctl list failed (\(result.status)): \(result.stderr, privacy: .public)")
                return nil
            }
            let listing = try JSONDecoder().decode(Listing.self, from: Data(result.stdout.utf8))
            var devices: [String: SimulatorExpiry.Listed] = [:]
            for device in listing.devices.values.joined() {
                devices[device.udid] = SimulatorExpiry.Listed(
                    state: device.state,
                    directory: device.dataPath.map { URL(fileURLWithPath: $0, isDirectory: true).deletingLastPathComponent() })
            }
            return devices
        } catch {
            Self.logger.error("simctl list failed: \(String(describing: error), privacy: .public)")
            return nil
        }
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

    // MARK: Simulators

    private func cleanSimulators(target: String, context: Context) async {
        let registry = context.sims
        await deleteSimulators(context: context) { try registry.entries(inside: target) }
    }

    /// Every registry entry whose worktree is gone, wherever it was: xcslot made each of them for that worktree. Unreadable
    /// (no permission) is never gone.
    private func sweepGoneSimulators(context: Context) async {
        let registry = context.sims
        await deleteSimulators(context: context) {
            try registry.entries().filter { entry in
                SimRegistry.worktreeIsGone(entry.worktree, isDirectory: SimRegistry.mayBeDirectory)
            }
        }
    }

    /// Deletes the simulators `select` lists (read on `io`) and drops the ones gone from the registry.
    private func deleteSimulators(context: Context, select: @escaping @Sendable () throws -> [SimRegistry.Entry]) async {
        let registry = context.sims
        let entries: [SimRegistry.Entry]
        do {
            entries = try await throwingOnIO(select)
        } catch {
            Self.logger.error("Couldn't read the simulator registry: \(String(describing: error), privacy: .public)")
            return
        }
        var gone: Set<String> = []
        for entry in entries where await delete(udid: entry.udid, xcrun: context.xcrun) { gone.insert(entry.udid) }
        guard !gone.isEmpty else { return }
        await forget(gone, in: registry)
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
