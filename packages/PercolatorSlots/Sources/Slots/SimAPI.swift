import Foundation
import SlotsClient

/// `xcslot sim list|ensure|delete|expire|import --json` (ADR 0030, #1060): the registry's operations as API documents.
/// The CLI prints them. Blocking: off the
/// cooperative pool. `simctl` is `xcrun simctl` with `xcrun` = `XCSLOT_XCRUN` or `/usr/bin/xcrun`.
public enum SimAPI {
    /// A private simulator untouched this long is expired (#1019).
    public static let defaultRetentionDays = 14
    /// How stale a booted private simulator's recorded use gets before `expire` writes it again.
    public static let touchAfter: TimeInterval = 3600
    /// Each `simctl` call (`XCSLOT_SIMCTL_TIMEOUT` overrides).
    public static let defaultSimctlTimeout = 60
    /// Seconds `ensure` waits for another ensure of its names (`XCSLOT_SIM_ENSURE_WAIT` overrides).
    public static let defaultEnsureWait = 300

    /// The one path rule for `--inside`/`--worktree`: `realpath` of an absolute path, else its standardized form (the CLI
    /// makes a relative one absolute first).
    public static func canonical(_ path: String) -> String {
        let absolute = URL(fileURLWithPath: path).standardizedFileURL.path
        guard let resolved = realpath(absolute, nil) else { return absolute }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// What `sim list` reports, and the `expired` rule `expire` deletes by.
    public struct Query: Sendable, Equatable {
        /// Only entries whose worktree is this path or inside it (whole components).
        public var inside: String?
        /// Only entries whose worktree is gone.
        public var gone: Bool
        /// Private = name starts with it; nil = `XCSLOT_SIM_PREFIX`, else `xcslot-`.
        public var prefix: String?
        public var retentionDays: Int?
        /// No `simctl list` (`listed` false, no states, nothing expired); leases are still probed (no file is opened for writing).
        public var registryOnly: Bool

        public init(inside: String? = nil, gone: Bool = false, prefix: String? = nil, retentionDays: Int? = nil, registryOnly: Bool = false) {
            self.inside = inside
            self.gone = gone
            self.prefix = prefix
            self.retentionDays = retentionDays
            self.registryOnly = registryOnly
        }
    }

    /// `sim ensure --json`: a named simulator (`--name`), or the checkout's private one (`--private`: one of
    /// `SimDestination.privateNames`, under both names' locks in order).
    public struct EnsureRequest: Sendable, Equatable {
        public enum Target: Sendable, Equatable {
            case named(String)
            /// `label` nil = `XCSLOT_CHECKOUT_LABEL`, else the worktree folder's name.
            case privateFor(label: String?)
        }

        public var target: Target
        /// nil (private only) = `SimEnsure.defaultType`.
        public var type: String?
        public var runtime: String?
        /// nil = the current directory's checkout.
        public var worktree: String?

        public init(target: Target, type: String?, runtime: String? = nil, worktree: String? = nil) {
            self.target = target
            self.type = type
            self.runtime = runtime
            self.worktree = worktree
        }
    }

    /// `sim delete --json`'s selection: registered simulators only.
    public enum DeleteTarget: Sendable, Equatable {
        case udids([String])
        case inside(String)
        case gone
    }

    /// `sim expire --json`.
    public struct ExpireRequest: Sendable, Equatable {
        public enum Delete: Sendable, Equatable {
            case none
            /// Only these, each if expired.
            case udids([String])
            /// Every expired one.
            case expired
        }

        public var prefix: String?
        public var retentionDays: Int?
        public var delete: Delete
        /// Booted registered simulators with a name to shut down, each if still unleased.
        public var shutdown: [String]

        public init(prefix: String? = nil, retentionDays: Int? = nil, delete: Delete = .none, shutdown: [String] = []) {
            self.prefix = prefix
            self.retentionDays = retentionDays
            self.delete = delete
            self.shutdown = shutdown
        }
    }

    /// Where and how the operations run.
    public struct Context: Sendable {
        public var store: SlotStore
        public var xcrun: String
        public var simctlTimeout: Int
        public var ensureWait: Int
        public var defaultPrefix: String
        public var checkoutLabel: String?
        public var now: @Sendable () -> Date
        /// `isDirectory` for "gone" decisions (`SimRegistry.mayBeDirectory`).
        public var mayBeDirectory: @Sendable (String) -> Bool
        /// The runtimes `ensure` may reuse or create on (#1065).
        public var runtimeSupport: SimRuntimeSupport
        /// Where slimming reads device states and writes `disabled.plist` (ADR 0045).
        public var servicePaths: SimServices.Paths

        public init(
            store: SlotStore, xcrun: String, simctlTimeout: Int = SimAPI.defaultSimctlTimeout, ensureWait: Int = SimAPI.defaultEnsureWait,
            defaultPrefix: String = SimDestination.defaultPrefix, checkoutLabel: String? = nil, now: @escaping @Sendable () -> Date = { Date() },
            mayBeDirectory: @escaping @Sendable (String) -> Bool = SimRegistry.mayBeDirectory, runtimeSupport: SimRuntimeSupport = .any,
            servicePaths: SimServices.Paths = SimServices.Paths(environment: [:])
        ) {
            self.store = store
            self.xcrun = xcrun
            self.simctlTimeout = simctlTimeout
            self.ensureWait = ensureWait
            self.defaultPrefix = defaultPrefix
            self.checkoutLabel = checkoutLabel
            self.now = now
            self.mayBeDirectory = mayBeDirectory
            self.runtimeSupport = runtimeSupport
            self.servicePaths = servicePaths
        }

        /// As the CLI reads them: the store (`XCSLOT_HOME`), `XCSLOT_XCRUN`, `XCSLOT_SIMCTL_TIMEOUT`,
        /// `XCSLOT_SIM_ENSURE_WAIT`, `XCSLOT_SIM_PREFIX`, `XCSLOT_CHECKOUT_LABEL`; the runtimes of the active Xcode
        /// (`DEVELOPER_DIR`, else `xcode-select`'s); `SimServices.Paths` hooks.
        public init(environment: [String: String]) {
            func seconds(_ name: String) -> Int? { environment[name].flatMap { Int($0) }.flatMap { $0 >= 0 ? $0 : nil } }
            self.init(
                store: SlotStore(root: SlotStore.defaultRoot(environment: environment)), xcrun: SimAPI.xcrun(environment),
                simctlTimeout: seconds("XCSLOT_SIMCTL_TIMEOUT") ?? SimAPI.defaultSimctlTimeout,
                ensureWait: seconds("XCSLOT_SIM_ENSURE_WAIT") ?? SimAPI.defaultEnsureWait,
                defaultPrefix: SimDestination.prefix(environment: environment),
                checkoutLabel: environment[SimDestination.labelVariable].flatMap { $0.isEmpty ? nil : $0 },
                runtimeSupport: SimRuntimeSupport.active(environment: environment),
                servicePaths: SimServices.Paths(environment: environment))
        }
    }

    public static func xcrun(_ environment: [String: String]) -> String {
        environment["XCSLOT_XCRUN"].flatMap { $0.isEmpty ? nil : $0 } ?? "/usr/bin/xcrun"
    }

    // MARK: list

    public static func list(_ query: Query, context: Context) -> SlotsSimList {
        let sims = context.store.sims
        let entries = ((try? sims.entries()) ?? []).filter { entry in
            if let inside = query.inside, !Ticket.path(entry.worktree, isInside: inside) { return false }
            return !query.gone || SimRegistry.worktreeIsGone(entry.worktree, isDirectory: context.mayBeDirectory)
        }
        guard !entries.isEmpty else { return SlotsSimList(sims: [], listed: true) }
        let listing = query.registryOnly ? nil : devices(context: context)
        let prefix = query.prefix ?? context.defaultPrefix
        let retention = TimeInterval(query.retentionDays ?? defaultRetentionDays) * 86_400
        let devices = DeviceStore(root: context.store.root)
        let now = context.now()
        return SlotsSimList(
            sims: entries.map { entry in
                let listed = listing?[entry.udid]
                let leased = devices.isHeld(udid: entry.udid)
                let holder = leased == true ? devices.holder(udid: entry.udid) : nil
                return SlotsSimList.Sim(
                    udid: entry.udid, worktree: entry.worktree, registeredAt: entry.registeredAt, name: entry.name, lastUsed: entry.lastUsed,
                    runtimeMissing: entry.runtimeMissing, state: listed?.state, directory: listed?.directory,
                    leased: leased,
                    gone: SimRegistry.worktreeIsGone(entry.worktree, isDirectory: context.mayBeDirectory),
                    expired: listing.map { isExpired(entry, listed: $0[entry.udid], prefix: prefix, retention: retention, now: now) } ?? false,
                    // The writer's rule (`prepareServices`): the context's prefix, not `--prefix`.
                    servicesOff: isPrivate(entry, prefix: context.defaultPrefix) ? SimServices.off(entry) : nil,
                    leaseID: holder.map(DeviceStore.leaseID), leaseQueued: holder?.queued)
            },
            listed: listing != nil)
    }

    /// Private (`prefix`), shut down or unlisted (deleted behind the registry's back), untouched past `retention`.
    /// Unavailable devices get no early delete: another Xcode's devices list unavailable too.
    static func isExpired(_ entry: SimRegistry.Entry, listed: Listed?, prefix: String, retention: TimeInterval, now: Date) -> Bool {
        guard isPrivate(entry, prefix: prefix) else { return false }
        if let listed, listed.state != "Shutdown" { return false }
        return untouched(entry, now: now) > retention
    }

    static func isPrivate(_ entry: SimRegistry.Entry, prefix: String) -> Bool {
        !prefix.isEmpty && entry.name?.hasPrefix(prefix) == true
    }

    static func untouched(_ entry: SimRegistry.Entry, now: Date) -> TimeInterval {
        now.timeIntervalSince(entry.lastUsed ?? entry.registeredAt)
    }

    struct Listed: Equatable {
        var state: String
        var directory: String?
    }

    /// `simctl list devices -j` by udid (folder = the parent of `dataPath`); nil when it fails.
    static func devices(context: Context) -> [String: Listed]? {
        let result = SimProcess.run(context.xcrun, ["simctl", "list", "devices", "-j"], timeout: context.simctlTimeout)
        guard result.status == 0,
              let root = try? JSONSerialization.jsonObject(with: result.stdout) as? [String: Any],
              let lists = root["devices"] as? [String: Any] else { return nil }
        var devices: [String: Listed] = [:]
        for case let list as [Any] in lists.values {
            for case let device as [String: Any] in list {
                guard let udid = device["udid"] as? String else { continue }
                devices[udid] = Listed(
                    state: device["state"] as? String ?? "",
                    directory: (device["dataPath"] as? String).map { URL(fileURLWithPath: $0).deletingLastPathComponent().path })
            }
        }
        return devices
    }

    // MARK: ensure

    /// The simulator found or created and registered (`SimCommand.ensureLocked`), under its name lock(s): one wait for
    /// all of them; a lock that can't be opened at all ensures unlocked, as a run does. Never prunes.
    public static func ensure(
        _ request: EnsureRequest, worktree: String, context: Context, onWait: (String) -> Void = { _ in }, note: (String) -> Void = { _ in }
    ) -> Result<SlotsSimEnsured, SlotsSimError> {
        guard SimProcess.directoryExists(worktree) else {
            return .failure(SlotsSimError(code: .failed, message: "worktree \(worktree) is not a directory"))
        }
        let sims = context.store.sims
        var type = request.type
        if type == nil {
            // Only `--private` may leave it out (the parser enforces it).
            let listed = SimProcess.run(context.xcrun, ["simctl", "list", "-j"], timeout: context.simctlTimeout)
            guard listed.status == 0, let catalog = try? SimCatalog.parse(listed.stdout) else {
                return .failure(SlotsSimError(code: .failed, message: "xcrun simctl list failed (\(listed.failureDetail))"))
            }
            guard let found = SimEnsure.defaultType(in: catalog, support: context.runtimeSupport) else {
                return .failure(SlotsSimError(
                    code: .failed, message: "no available iOS runtime supports an iPhone that the active Xcode runs; install one (Xcode > Settings > Components)"))
            }
            type = found
        }
        let typeName = type ?? ""
        let names: [String]
        let plan: (SimCatalog, [SimRegistry.Entry]) throws(SimEnsureError) -> SimNamedPlan
        switch request.target {
        case .named(let name):
            names = [name]
            plan = { catalog, registry throws(SimEnsureError) in
                SimNamedPlan(name: name, plan: try SimEnsure.plan(
                    catalog: catalog, name: name, type: typeName, runtime: request.runtime, registry: registry, worktree: worktree,
                    isDirectory: context.mayBeDirectory, support: context.runtimeSupport))
            }
        case .privateFor(let label):
            let label = SimDestination.label(label ?? context.checkoutLabel ?? URL(fileURLWithPath: worktree).lastPathComponent)
            let prefix = context.defaultPrefix
            names = SimDestination.privateNames(prefix: prefix, label: label, name: typeName, worktree: worktree)
            plan = { catalog, registry throws(SimEnsureError) in
                try SimEnsure.privatePlan(
                    catalog: catalog, prefix: prefix, label: label, type: typeName, runtime: request.runtime, registry: registry,
                    worktree: worktree, isDirectory: context.mayBeDirectory, support: context.runtimeSupport)
            }
        }
        // The list the ensure read: the slimming's runtime check reuses it.
        var listed: SimCatalog?
        func body() -> Result<Ensured, EnsureFailure> {
            ensureLocked(
                worktree: worktree, sims: sims, xcrun: context.xcrun, timeout: context.simctlTimeout,
                check: { catalog in
                    listed = catalog
                    return SimDestination.isDeviceType(typeName, in: catalog)
                        ? nil : SimEnsure.unknownTypeMessage(typeName, in: catalog, support: context.runtimeSupport)
                },
                note: note, plan: plan)
        }
        let result: Result<Ensured, EnsureFailure>
        do {
            result = try withEnsureLocks(names, sims: sims, wait: context.ensureWait, onWait: onWait, body)
        } catch let timeout as EnsureLocksTimeout {
            return .failure(SlotsSimError(
                code: .gaveUp, message: "gave up after \(context.ensureWait)s waiting for another 'sim ensure' of \(timeout.name)"))
        } catch {
            note("simulator lock unavailable (\(error.reason)); ensuring unlocked")
            result = body()
        }
        switch result {
        case .success(let ensured):
            // Private ones only (`prepareServices` checks the registry entry): every ensure, as the file can vanish.
            if let prepared = prepareServices(udid: ensured.udid, catalog: listed, context: context, note: note), prepared.isInPlace,
               let line = prepared.note { note(line) }
            return .success(SlotsSimEnsured(udid: ensured.udid, name: ensured.name, created: ensured.created))
        case .failure(let failure):
            if case .ownedElsewhere(let udid, let owner) = failure.reason {
                return .failure(SlotsSimError(code: .ownedElsewhere, message: failure.message, udid: udid, owner: owner))
            }
            return .failure(SlotsSimError(code: .failed, message: failure.message))
        }
    }

    /// `names`' ensure locks in order, one `wait` (seconds) for all; `onWait` once per name it waits for.
    public struct EnsureLocksTimeout: Error, Sendable {
        public var name: String
    }

    public static func withEnsureLocks<T>(
        _ names: [String], sims: SimRegistry, wait: Int, onWait: (String) -> Void, _ body: () throws -> T
    ) throws -> T {
        let deadline = ContinuousClock.now + .seconds(wait)
        func locked(_ remaining: ArraySlice<String>) throws -> T {
            guard let name = remaining.first else { return try body() }
            let left = max(.zero, ContinuousClock.now.duration(to: deadline))
            do {
                return try sims.withEnsureLock(name: name, timeout: left, onWait: { onWait(name) }) { try locked(remaining.dropFirst()) }
            } catch is SimRegistry.EnsureLockTimeout {
                throw EnsureLocksTimeout(name: name)
            }
        }
        return try locked(names[...])
    }

    public struct Ensured: Sendable, Equatable {
        public var udid: String
        public var name: String
        public var created: Bool

        public init(udid: String, name: String, created: Bool) {
            self.udid = udid
            self.name = name
            self.created = created
        }
    }

    public struct EnsureFailure: Error, Sendable {
        public var message: String
        /// The plan's refusal, when it was one.
        public var reason: SimEnsureError?

        public init(message: String, reason: SimEnsureError? = nil) {
            self.message = message
            self.reason = reason
        }
    }

    /// The simulator `ensure` and a run's destination rewrite share, under the caller's name lock(s): list, `check` (its
    /// text refuses), `plan`, then reuse or create (`onCreate` gets the runtime first), registering it (a register
    /// failure is a `note`). `timeout` bounds each `simctl` call.
    public static func ensureLocked(
        worktree: String, sims: SimRegistry, xcrun: String, timeout: Int? = nil,
        check: (SimCatalog) -> String? = { _ in nil }, onCreate: (String) -> Void = { _ in }, note: (String) -> Void,
        plan: (SimCatalog, [SimRegistry.Entry]) throws(SimEnsureError) -> SimNamedPlan
    ) -> Result<Ensured, EnsureFailure> {
        func failed(_ message: String) -> Result<Ensured, EnsureFailure> { .failure(EnsureFailure(message: message)) }
        let listed = SimProcess.run(xcrun, ["simctl", "list", "-j"], timeout: timeout)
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
            return .failure(EnsureFailure(message: error.message, reason: error))
        }
        let name = named.name
        func register(_ udid: String, runtime: String?) {
            do {
                try sims.register(udid: udid, worktree: worktree, name: name, runtime: runtime)
            } catch {
                note("could not register \(name) (\(udid)) (\(error.reason)); delete it by hand once \(worktree) is gone")
            }
        }
        switch named.plan {
        case .reuse(let udid, let needsRegister):
            // The runtime it is listed under: recorded for older entries too (#1065).
            let runtime = catalog.devices.first { $0.udid == udid }?.runtime
            if needsRegister {
                register(udid, runtime: runtime)
            } else {
                // Recorded as used (#1019); fail open.
                try? sims.touch(udid: udid, name: name, runtime: runtime)
            }
            return .success(Ensured(udid: udid, name: name, created: false))
        case .create(let typeID, let runtimeID, let runtimeName):
            onCreate(runtimeName.isEmpty ? runtimeID : runtimeName)
            let created = SimProcess.run(xcrun, SimEnsure.createArguments(name: name, typeID: typeID, runtimeID: runtimeID), timeout: timeout)
            guard created.status == 0, let udid = SimEnsure.createdUDID(created.stdout) else {
                return failed("xcrun simctl create failed (\(created.failureDetail))")
            }
            register(udid, runtime: runtimeID)
            return .success(Ensured(udid: udid, name: name, created: true))
        }
    }

    // MARK: delete

    /// Deletes the selected registered simulators: exit 0 or "Invalid device" (already gone) drops the entry, any other
    /// failure keeps it. A udid not in the registry is skipped (only xcslot's own simulators are deleted here).
    public static func delete(_ target: DeleteTarget, context: Context) -> SlotsSimChanges {
        let entries = (try? context.store.sims.entries()) ?? []
        var changes = SlotsSimChanges()
        let selected: [SimRegistry.Entry]
        switch target {
        case .udids(let udids):
            let wanted = Set(udids)
            selected = entries.filter { wanted.contains($0.udid) }
            changes.skipped = udids.filter { udid in !entries.contains { $0.udid == udid } }
        case .inside(let root): selected = entries.filter { Ticket.path($0.worktree, isInside: root) }
        case .gone: selected = entries.filter { SimRegistry.worktreeIsGone($0.worktree, isDirectory: context.mayBeDirectory) }
        }
        for entry in selected {
            if let failure = simctlDelete(entry.udid, context: context) {
                changes.failed.append(SlotsSimChanges.Failure(udid: entry.udid, message: failure))
            } else {
                changes.deleted.append(entry.udid)
            }
        }
        forget(Set(changes.deleted), context: context)
        return changes
    }

    /// nil = gone now.
    static func simctlDelete(_ udid: String, context: Context) -> String? {
        let result = SimProcess.run(context.xcrun, ["simctl", "delete", udid], timeout: context.simctlTimeout)
        if result.status == 0 || result.stderr.contains("Invalid device") { return nil }
        return "xcrun simctl delete failed (\(result.failureDetail))"
    }

    /// The devices are gone either way: a registry that can't be written keeps their entries, which the next delete
    /// drops ("Invalid device").
    private static func forget(_ udids: Set<String>, context: Context) {
        guard !udids.isEmpty else { return }
        try? context.store.sims.remove(udids: udids)
    }

    // MARK: expire

    /// One pass: records the use of booted private simulators (stale past `touchAfter`); deletes the expired ones asked
    /// for; shuts down the ones asked for. Each delete and shutdown runs under its entry's name ensure lock (held =
    /// in use: skipped), with the device list, registry entry and lease read again under it; the entry goes before the
    /// lock does. nil = the device list can't be read (nothing done).
    public static func expire(_ request: ExpireRequest, context: Context) -> SlotsSimChanges? {
        let sims = context.store.sims
        guard let listing = devices(context: context) else { return nil }
        let prefix = request.prefix ?? context.defaultPrefix
        let retention = TimeInterval(request.retentionDays ?? defaultRetentionDays) * 86_400
        let entries = (try? sims.entries()) ?? []
        var changes = SlotsSimChanges()
        let now = context.now()
        for entry in entries
        where isPrivate(entry, prefix: prefix) && listing[entry.udid]?.state == "Booted" && untouched(entry, now: now) >= touchAfter {
            if (try? sims.touch(udid: entry.udid, name: entry.name ?? "", now: now)) != nil { changes.touched.append(entry.udid) }
        }
        let deletes: [SimRegistry.Entry]
        switch request.delete {
        case .none: deletes = []
        case .expired: deletes = entries.filter { isExpired($0, listed: listing[$0.udid], prefix: prefix, retention: retention, now: now) }
        case .udids(let udids):
            let wanted = Set(udids)
            deletes = entries.filter { wanted.contains($0.udid) }
            changes.skipped += udids.filter { udid in !entries.contains { $0.udid == udid } }
        }
        let leases = DeviceStore(root: context.store.root)
        for entry in deletes {
            let outcome = underNameLock(entry, sims: sims) { () -> Outcome in
                // The slow list first: the entry (a run may have just touched it) is read right before the delete.
                guard let fresh = devices(context: context),
                      let current = ((try? sims.entries()) ?? []).first(where: { $0.udid == entry.udid }),
                      isExpired(current, listed: fresh[entry.udid], prefix: prefix, retention: retention, now: context.now()),
                      leases.isHeld(udid: entry.udid) == false else { return .skipped }
                if let failure = simctlDelete(entry.udid, context: context) {
                    return .failed(SlotsSimChanges.Failure(udid: entry.udid, message: failure))
                }
                forget([entry.udid], context: context)
                return .done
            }
            record(outcome, udid: entry.udid, as: \SlotsSimChanges.deleted, in: &changes)
        }
        for udid in request.shutdown {
            guard let entry = entries.first(where: { $0.udid == udid }), entry.name != nil else {
                changes.skipped.append(udid)
                continue
            }
            let outcome = underNameLock(entry, sims: sims) { () -> Outcome in
                guard let fresh = devices(context: context), fresh[udid]?.state == "Booted",
                      leases.isHeld(udid: udid) == false else { return .skipped }
                let result = SimProcess.run(context.xcrun, ["simctl", "shutdown", udid], timeout: context.simctlTimeout)
                guard result.status == 0 else {
                    return .failed(SlotsSimChanges.Failure(udid: udid, message: "xcrun simctl shutdown failed (\(result.failureDetail))"))
                }
                return .done
            }
            record(outcome, udid: udid, as: \SlotsSimChanges.shutDown, in: &changes)
        }
        return changes
    }

    /// nil = the lock was held (or couldn't be opened: never delete unlocked).
    private static func underNameLock<T>(_ entry: SimRegistry.Entry, sims: SimRegistry, _ body: () -> T) -> T? {
        guard let lock = try? sims.tryEnsureLock(name: entry.name ?? "") else { return nil }
        defer { lock.release() }
        return body()
    }

    private enum Outcome {
        case done, skipped
        case failed(SlotsSimChanges.Failure)
    }

    private static func record(
        _ outcome: Outcome?, udid: String, as done: WritableKeyPath<SlotsSimChanges, [String]>, in changes: inout SlotsSimChanges
    ) {
        switch outcome {
        case .done?: changes[keyPath: done].append(udid)
        case .failed(let failure)?: changes.failed.append(failure)
        case .skipped?, nil: changes.skipped.append(udid)
        }
    }

    // MARK: import

    /// Adds the entries of the registry at `source` (another store's root) whose worktree is one of `inside` or in one
    /// (whole components), as they are; none when `source` is this store. The source is only read. Throws when this
    /// registry can't be written.
    public static func importing(from source: URL, inside roots: [String], context: Context) throws -> SlotsSimImported {
        guard source.standardizedFileURL.path != context.store.root.standardizedFileURL.path else { return SlotsSimImported(added: 0) }
        let roots = roots.filter { $0.hasPrefix("/") }
        let entries = ((try? SimRegistry(root: source).entries()) ?? []).filter { entry in
            !entry.worktree.isEmpty && roots.contains { Ticket.path(entry.worktree, isInside: $0) }
        }
        guard !entries.isEmpty else { return SlotsSimImported(added: 0) }
        return SlotsSimImported(added: try context.store.sims.importing(entries))
    }
}

/// A child process run to completion (`simctl`, `tart`).
public enum SimProcess {
    public struct Output: Sendable {
        public var status: Int32
        public var stdout: Data
        public var stderr: String
        /// Set when the executable could not be started or was killed at its timeout.
        public var launchError: String?

        public var failureDetail: String {
            if let launchError { return launchError }
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty ? "exit \(status)" : detail
        }
    }

    public static func directoryExists(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return !path.isEmpty && FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// Runs `executable args…` (stdin /dev/null), capturing stdout and stderr, each drained on its own thread so a chatty
    /// child never blocks on a full pipe. Past `timeout` seconds the child is killed. `environment` nil = ours.
    public static func run(
        _ executable: String, _ arguments: [String], timeout: Int? = nil, environment: [String: String]? = nil
    ) -> Output {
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
