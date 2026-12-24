import Foundation
import SlotsClient

/// `xcslot sim services` and the slimming every ensure of a private simulator does (ADR 0045, #1321).
extension SimAPI {
    /// `sim services <udid> --json`.
    public struct ServicesRequest: Sendable, Equatable {
        public enum Change: Sendable, Equatable {
            case none
            /// Per-id overrides over the built-in defaults (`SlotsSimServices.offList`): `true` keep, `false` off.
            case set([String: Bool])
            /// Forget the stored list: the built-in defaults.
            case defaults
        }

        public var udid: String
        public var change: Change
        /// Booted: compare `launchctl print-disabled system` with the off-list (`notApplied`).
        public var check: Bool

        public init(udid: String, change: Change = .none, check: Bool = false) {
            self.udid = udid
            self.change = change
            self.check = check
        }
    }

    /// Reads or sets a registered simulator's off-list. A private one's `disabled.plist` is written right away when it
    /// is shut down (else before its next boot by xcslot). A simulator that isn't private stores the list and is never
    /// slimmed.
    public static func services(_ request: ServicesRequest, context: Context) -> Result<SlotsSimServicesState, SlotsSimError> {
        let sims = context.store.sims
        let before = ((try? sims.entries()) ?? []).first(where: { $0.udid == request.udid }).map(SimServices.off)
        do {
            switch request.change {
            case .none: break
            case .set(let overrides):
                guard try sims.setServices(udid: request.udid, off: SlotsSimServices.offList(overrides: overrides)) else {
                    return .failure(notRegistered(request.udid))
                }
            case .defaults:
                guard try sims.setServices(udid: request.udid, off: nil) else { return .failure(notRegistered(request.udid)) }
            }
        } catch {
            return .failure(SlotsSimError(code: .registry, message: "simulator registry unavailable (\(error.reason))"))
        }
        guard let entry = ((try? sims.entries()) ?? []).first(where: { $0.udid == request.udid }) else {
            return .failure(notRegistered(request.udid))
        }
        let slimmed = isPrivate(entry, prefix: context.defaultPrefix)
        let off = slimmed ? SimServices.off(entry) : []
        if slimmed, let runtime = entry.runtime { checkDrift(runtime: runtime, catalog: nil, context: context, note: { _ in }) }
        var state = SlotsSimServicesState(
            udid: entry.udid, off: off, isDefault: entry.servicesOff == nil, slimmed: slimmed,
            unknownLabels: entry.runtime.flatMap { sims.serviceDrift()[$0] })
        guard slimmed else { return .success(state) }
        let outcome = SimServices.write(udid: entry.udid, off: off, live: Set(entry.servicesLive ?? []), paths: context.servicePaths)
        switch outcome {
        case .failed(let message):
            // The list is stored either way: the next ensure writes it.
            return .failure(SlotsSimError(code: .failed, message: "off-list stored; disabled.plist not written (\(message))"))
        case .written, .unchanged:
            state.written = outcome == .written
            // The file says the list now: launchd's `false` entries are gone or match it.
            if entry.servicesLive != nil { _ = try? sims.setServicesLive(udid: entry.udid, adding: nil) }
        case .notShutDown:
            if request.change != .none, let before,
               SimServices.deviceState(udid: entry.udid, paths: context.servicePaths) == .booted {
                let turnedOn = SlotsSimServices.disabledLabels(off: before).subtracting(SlotsSimServices.disabledLabels(off: off))
                let live = startLive(udid: entry.udid, labels: turnedOn, runtime: entry.runtime, context: context)
                state.started = live.started
                state.startsAtNextBoot = live.startsAtNextBoot
            }
        }
        if request.check, SimServices.deviceState(udid: entry.udid, paths: context.servicePaths) == .booted {
            state.notApplied = notApplied(udid: entry.udid, off: off, context: context)
        }
        return .success(state)
    }

    /// `sim services --worktree <path> --json` (#1517, ADR 0059).
    public struct CheckoutServicesRequest: Sendable, Equatable {
        public var worktree: String
        public var change: ServicesRequest.Change

        public init(worktree: String, change: ServicesRequest.Change = .none) {
            self.worktree = worktree
            self.change = change
        }
    }

    /// Reads or sets the off-list new private simulators of a checkout start with. Its existing ones keep theirs.
    public static func checkoutServices(
        _ request: CheckoutServicesRequest, context: Context
    ) -> Result<SlotsSimCheckoutServices, SlotsSimError> {
        let sims = context.store.sims
        do {
            switch request.change {
            case .none: break
            case .set(let overrides):
                guard SimProcess.directoryExists(request.worktree) else {
                    return .failure(SlotsSimError(code: .failed, message: "worktree \(request.worktree) is not a directory"))
                }
                try sims.setCheckoutServices(worktree: request.worktree, off: SlotsSimServices.offList(overrides: overrides))
            case .defaults: try sims.setCheckoutServices(worktree: request.worktree, off: nil)
            }
        } catch {
            return .failure(SlotsSimError(code: .registry, message: "simulator registry unavailable (\(error.reason))"))
        }
        let stored = sims.checkoutServices()[request.worktree]
        return .success(SlotsSimCheckoutServices(
            worktree: request.worktree, off: stored ?? SlotsSimServices.defaultOff, isDefault: stored == nil))
    }

    /// How long a `sim services` call spends starting jobs live; the rest waits for the reboot (#1363).
    static let liveStartBudget = Duration.seconds(20)

    /// Starts `labels` in booted `udid` now (#1363, `SimServices.startLive`) and records the ones it enabled. Its runtime's
    /// jobs unreadable = all of them start at the next boot.
    static func startLive(udid: String, labels: Set<String>, runtime: String?, context: Context) -> SimServices.LiveStart {
        var result = SimServices.LiveStart()
        guard !labels.isEmpty else { return result }
        var jobs: [String: SimServices.RuntimeJob]?
        if let runtime {
            let listed = SimProcess.run(context.xcrun, ["simctl", "list", "runtimes", "-j"], timeout: context.simctlTimeout)
            if listed.status == 0, let catalog = try? SimCatalog.parse(listed.stdout) {
                jobs = SimServices.runtimeJobs(roots: catalog.runtimes.filter { $0.identifier == runtime }.compactMap(\.root))
            }
        }
        guard let jobs else {
            result.startsAtNextBoot = labels.sorted()
            return result
        }
        let clock = ContinuousClock(), deadline = clock.now + liveStartBudget
        result = SimServices.startLive(labels: Array(labels), jobs: jobs, launchctl: { args in
            SimProcess.run(context.xcrun, ["simctl", "spawn", udid, "launchctl"] + args, timeout: context.simctlTimeout).status == 0
        }, timeUp: { clock.now >= deadline })
        // A failed record leaves launchd's `false` for these: turning them off later stays undone until a write that knows.
        if !result.enabled.isEmpty { _ = try? context.store.sims.setServicesLive(udid: udid, adding: result.enabled) }
        return result
    }

    private static func notRegistered(_ udid: String) -> SlotsSimError {
        SlotsSimError(code: .failed, message: "simulator \(udid) is not registered")
    }

    /// Booted: the labels `off` disables that launchd reports enabled; nil when `launchctl` can't be asked.
    public static func notApplied(udid: String, off: [String], context: Context) -> [String]? {
        let result = SimProcess.run(
            context.xcrun, ["simctl", "spawn", udid, "launchctl", "print-disabled", "system"], timeout: context.simctlTimeout)
        guard result.status == 0 else { return nil }
        return SimServices.notApplied(off: off, reported: SimServices.parsePrintDisabled(String(decoding: result.stdout, as: UTF8.self)))
    }

    /// What `prepareServices` did, for the caller's note and its check after a boot.
    public struct PreparedServices: Sendable, Equatable {
        public var udid: String
        public var name: String
        public var off: [String]
        /// The device was shut down and its file says `off`: its next boot applies it.
        public var wasShutDown: Bool
        /// Its file couldn't be written (already noted).
        public var failed = false
        /// Booted with a file that already says `off` (it booted slimmed, unless CoreSimulator dropped the file since).
        public var bootedAsWritten = false

        /// The file says `off` now: shut down (written or unchanged), or booted and matching.
        public var isInPlace: Bool { wasShutDown || bootedAsWritten }

        /// `SlotsSimServices.note`: the caller's line for an ensure or a boot; nil after a failed write.
        public var note: String? { failed ? nil : SlotsSimServices.note(off: off) }
    }

    /// Before a private simulator is used: writes its `disabled.plist` when it is shut down (`note`s a failure) and checks its runtime's launchd jobs against the table once per runtime (`note`s the labels it
    /// lacks; only given the `catalog` its ensure listed). nil = `udid` isn't a registered private simulator.
    @discardableResult
    public static func prepareServices(
        udid: String, catalog: SimCatalog? = nil, context: Context, note: (String) -> Void
    ) -> PreparedServices? {
        guard let entry = ((try? context.store.sims.entries()) ?? []).first(where: { $0.udid == udid }),
              isPrivate(entry, prefix: context.defaultPrefix), let name = entry.name else { return nil }
        let off = SimServices.off(entry)
        let live = Set(entry.servicesLive ?? [])
        let outcome = SimServices.write(udid: udid, off: off, live: live, paths: context.servicePaths)
        if case .failed(let message) = outcome { note("could not slim \(name) (\(message))") }
        if !live.isEmpty, outcome == .written || outcome == .unchanged {
            _ = try? context.store.sims.setServicesLive(udid: udid, adding: nil)
        }
        // Only with a list in hand: an isolated run's registry hit asks `simctl` nothing.
        if let catalog, let runtime = entry.runtime ?? catalog.devices.first(where: { $0.udid == udid })?.runtime {
            checkDrift(runtime: runtime, catalog: catalog, context: context, note: note)
        }
        var prepared = PreparedServices(udid: udid, name: name, off: off, wasShutDown: outcome == .written || outcome == .unchanged)
        if case .failed = outcome { prepared.failed = true }
        if outcome == .notShutDown, SimServices.deviceState(udid: udid, paths: context.servicePaths) == .booted {
            // A live start's `false` is in place while the list keeps the label on, not once it turns it off.
            let turnedOffAgain = live.intersection(SlotsSimServices.disabledLabels(off: off))
            prepared.bootedAsWritten = SimServices.matches(udid: udid, off: off, live: turnedOffAgain, paths: context.servicePaths)
        }
        return prepared
    }

    /// Once per runtime identifier: the table labels its launchd jobs lack, recorded (for `sim services`) and noted.
    /// `catalog` nil = `simctl list runtimes` (only while it isn't recorded).
    static func checkDrift(runtime: String, catalog: SimCatalog?, context: Context, note: (String) -> Void) {
        let sims = context.store.sims
        guard sims.serviceDrift()[runtime] == nil else { return }
        let runtimes: [SimCatalog.Runtime]
        if let catalog {
            runtimes = catalog.runtimes
        } else {
            let listed = SimProcess.run(context.xcrun, ["simctl", "list", "runtimes", "-j"], timeout: context.simctlTimeout)
            guard listed.status == 0, let parsed = try? SimCatalog.parse(listed.stdout) else { return }
            runtimes = parsed.runtimes
        }
        let roots = runtimes.filter { $0.identifier == runtime }.compactMap(\.root)
        guard let labels = SimServices.runtimeLabels(roots: roots) else { return }
        let missing = SimServices.drift(runtimeLabels: labels)
        guard (try? sims.recordServiceDrift(runtime: runtime, missing: missing)) == true, !missing.isEmpty else { return }
        let shown = missing.prefix(5).joined(separator: ", ") + (missing.count > 5 ? ", …" : "")
        note("simulator service table: \(missing.count) label(s) not in \(runtime) (\(shown)); see xcslot sim services")
    }
}
