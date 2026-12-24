import Foundation
import Slots
import SlotsClient

/// `xcslot sim register|list|prune|ensure|delete|expire|import` (`--json` forms: `SimAPI`, ADR 0030). Prune deletes (via `xcrun simctl delete`) registered simulators whose
/// worktree directory is gone (not one on an unmounted `/Volumes/<name>`); "Invalid device" (already deleted) counts as
/// gone. Ensure prints the UDID of the simulator called `--name`, creating and registering it as `SimEnsure.plan` says.
/// `XCSLOT_XCRUN` replaces `/usr/bin/xcrun` (test hook).
enum SimCommand {
    static func register(udid: String, worktree: String?, environment: [String: String]) -> Int32 {
        let path = worktree.map(Paths.canonical) ?? WorkspaceIdentity.detect(from: Paths.currentDirectory).worktree
        return perform(environment) { try $0.register(udid: udid, worktree: path) }
    }

    static func list(json: Bool, query: SimAPI.Query, api: Int?, environment: [String: String]) -> Int32 {
        if json {
            if let refusal = APIVersion.refusal(api) { return refusal }
            var query = query
            query.inside = query.inside.map(Paths.canonical)
            return print(SimAPI.list(query, context: SimAPI.Context(environment: environment)))
        }
        return perform(environment) { sims in
            let entries = try (query.inside.map { try sims.entries(inside: Paths.canonical($0)) } ?? sims.entries()).filter { entry in
                !query.gone || SimRegistry.worktreeIsGone(entry.worktree, isDirectory: SimRegistry.mayBeDirectory)
            }
            if !entries.isEmpty {
                Console.out(entries.map { "\($0.udid)  \($0.worktree)  \($0.registeredAt.ISO8601Format())" }.joined(separator: "\n"))
            }
        }
    }

    /// `sim ensure --json`: the `sim` document, else an `error` one (exit 1, 75 = gave up). Notes on stderr.
    static func ensureJSON(_ request: SimAPI.EnsureRequest, api: Int?, environment: [String: String]) -> Int32 {
        if let refusal = APIVersion.refusal(api) { return refusal }
        let path = request.worktree.map(Paths.canonical) ?? WorkspaceIdentity.detect(from: Paths.currentDirectory).worktree
        let result = SimAPI.ensure(
            request, worktree: path, context: SimAPI.Context(environment: withXcodeChoice(environment, directory: path)),
            onWait: { Console.error("xcslot: waiting for another 'sim ensure' of \($0)") }, note: { Console.error("xcslot: \($0)") })
        switch result {
        case .success(let ensured): return print(ensured)
        case .failure(let error): return fail(error)
        }
    }

    static func delete(_ target: SimAPI.DeleteTarget, api: Int?, environment: [String: String]) -> Int32 {
        if let refusal = APIVersion.refusal(api) { return refusal }
        let target: SimAPI.DeleteTarget = if case .inside(let root) = target { .inside(Paths.canonical(root)) } else { target }
        let changes = SimAPI.delete(target, context: SimAPI.Context(environment: environment))
        let status = print(changes)
        return status == ExitCode.ok && !changes.failed.isEmpty ? ExitCode.failure : status
    }

    static func expire(_ request: SimAPI.ExpireRequest, api: Int?, environment: [String: String]) -> Int32 {
        if let refusal = APIVersion.refusal(api) { return refusal }
        guard let changes = SimAPI.expire(request, context: SimAPI.Context(environment: environment)) else {
            return fail(SlotsSimError(code: .failed, message: "xcrun simctl list failed"))
        }
        let status = print(changes)
        return status == ExitCode.ok && !changes.failed.isEmpty ? ExitCode.failure : status
    }

    static func importing(from source: String, inside: [String], api: Int?, environment: [String: String]) -> Int32 {
        if let refusal = APIVersion.refusal(api) { return refusal }
        do {
            return print(try SimAPI.importing(
                from: URL(fileURLWithPath: source, isDirectory: true), inside: inside.map(Paths.canonical),
                context: SimAPI.Context(environment: environment)))
        } catch {
            return fail(SlotsSimError(code: .registry, message: "simulator registry unavailable (\(error.reason))"))
        }
    }

    /// `sim services --json`: the `simServices` document, else an `error` one (exit 1).
    static func services(_ request: SimAPI.ServicesRequest, api: Int?, environment: [String: String]) -> Int32 {
        if let refusal = APIVersion.refusal(api) { return refusal }
        switch SimAPI.services(request, context: SimAPI.Context(environment: environment)) {
        case .success(let state): return print(state)
        case .failure(let error): return fail(error)
        }
    }

    /// `sim services --worktree --json`: the `simCheckoutServices` document, else an `error` one (exit 1).
    static func checkoutServices(_ request: SimAPI.CheckoutServicesRequest, api: Int?, environment: [String: String]) -> Int32 {
        if let refusal = APIVersion.refusal(api) { return refusal }
        var request = request
        request.worktree = Paths.canonical(request.worktree)
        switch SimAPI.checkoutServices(request, context: SimAPI.Context(environment: environment)) {
        case .success(let state): return print(state)
        case .failure(let error): return fail(error)
        }
    }

    /// One document line on stdout.
    private static func print(_ document: some Encodable) -> Int32 {
        do {
            Console.out(try SlotsAPI.line(document))
            return ExitCode.ok
        } catch {
            Console.error("xcslot: \(error)")
            return ExitCode.failure
        }
    }

    /// The `error` document on stdout (clients read it there), its message on stderr too.
    private static func fail(_ error: SlotsSimError) -> Int32 {
        Console.error("xcslot: \(error.message)")
        _ = print(error)
        return error.code == .gaveUp ? ExitCode.gaveUp : ExitCode.failure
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
                        isDirectory: SimRegistry.mayBeDirectory,
                        support: SimRuntimeSupport.active(environment: withXcodeChoice(environment, directory: path))))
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

    typealias Ensured = SimAPI.Ensured
    typealias EnsureFailure = SimAPI.EnsureFailure
    typealias Output = SimProcess.Output

    /// `SimAPI.ensureLocked`, its notes on stderr.
    static func ensureLocked(
        worktree: String, sims: SimRegistry, xcrun: String, timeout: Int? = nil,
        check: (SimCatalog) -> String? = { _ in nil }, onCreate: (String) -> Void = { _ in },
        plan: (SimCatalog, [SimRegistry.Entry]) throws(SimEnsureError) -> SimNamedPlan
    ) -> Result<Ensured, EnsureFailure> {
        SimAPI.ensureLocked(
            worktree: worktree, sims: sims, xcrun: xcrun, timeout: timeout, check: check, onCreate: onCreate,
            note: { Console.error("xcslot: \($0)") }, plan: plan)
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

    static func xcrun(_ environment: [String: String]) -> String { SimAPI.xcrun(environment) }

    /// `environment` with the Xcode the shims give a build under `directory` (`.xcode-version` while `DEVELOPER_DIR` is
    /// unset, ADR 0031): an ensure picks a runtime that Xcode runs (#1065). Its note is the shim's to print.
    static func withXcodeChoice(_ environment: [String: String], directory: String) -> [String: String] {
        guard let developerDir = XcodeCommand.shimChoice(directory: URL(fileURLWithPath: directory), environment: environment).developerDir
        else { return environment }
        return environment.merging([XcodeShimChoice.variable: developerDir]) { $1 }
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

    static func directoryExists(_ path: String) -> Bool { SimProcess.directoryExists(path) }

    /// The git checkout (main or linked worktree) holding the current directory, if any: simulator isolation's
    /// checkout when `XCSLOT_CHECKOUT` is unset (#1011).
    static func gitCheckout() -> String? {
        let root = WorkspaceIdentity.detect(from: Paths.currentDirectory).worktree
        return WorkspaceIdentity.isCheckoutRoot(root) ? root : nil
    }

    static func run(_ executable: String, _ arguments: [String], timeout: Int? = nil, environment: [String: String]? = nil) -> Output {
        SimProcess.run(executable, arguments, timeout: timeout, environment: environment)
    }
}
