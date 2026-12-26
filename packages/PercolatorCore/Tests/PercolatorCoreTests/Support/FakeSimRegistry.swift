import Foundation
import SlotsClient
import Synchronization
@testable import PercolatorCore

/// `xcslot sim` for Core tests (#1060): an in-memory registry answering each request with xcslot's documents. It records
/// every request; `sims` is the registry (with each entry's state, lease and expiry already judged). Defaults: `delete`
/// drops what it selects; `expire` deletes the asked-for ones that are `expired` and unleased and shuts down the asked-for
/// named ones that are booted and unleased; `ensure` answers `ensureReply`; `import` adds nothing.
final class FakeSimRegistry: SimulatorRegistry, Sendable {
    struct State {
        var sims: [SlotsSimList.Sim] = []
        var requests: [SimRegistryRequest] = []
        var environments: [[String: String]] = []
        var ensureReply: Result<SlotsSimEnsured, SlotsSimError> = .failure(SlotsSimError(code: .failed, message: "no ensure configured"))
        var importReply: Result<SlotsSimImported, SlotsSimError> = .success(SlotsSimImported(added: 0))
        /// `simctl` can't list devices: `list` says `listed` false (states nil), `expire` answers an error.
        var unlisted = false
        /// nil = xcslot can't be run at all.
        var unavailable = false
        /// udids whose `simctl` delete/shutdown fails.
        var failing: Set<String> = []
        /// Runs while a request is answered (before its document is made).
        var onRequest: (@Sendable (SimRegistryRequest) -> Void)?
        /// Set: `expired` is judged at each request as xcslot does (`ptr-` name, shut down or unlisted, untouched past 14
        /// days before this date); nil: `expired` is as staged.
        var judgeExpiry: Date?
        /// Every udid deleted, in order.
        var deleted: [String] = []
        /// Set: each entry's `simctl` state comes from it (nil = unlisted), in `list` and `expire`.
        var liveState: (@Sendable (String) -> String?)?
        /// Set: answers `ensurePrivate` (instead of `ensureReply`); a success is registered to the request's worktree.
        var onEnsure: (@Sendable (_ type: String?, _ label: String, _ worktree: String) -> Result<SlotsSimEnsured, SlotsSimError>)?
        /// Set: runs xcslot's `simctl shutdown` of a due device; false = it failed.
        var onShutdown: (@Sendable (String) -> Bool)?
        /// `derived-data delete --gone`'s answer (#1221).
        var derivedDataReply = SlotsDerivedDataChanges()
        /// `sim services`' `unknownLabels` by udid (#1322).
        var serviceDrift: [String: [String]] = [:]
        /// udids whose `sim services` answers an error.
        var servicesFailing: Set<String> = []
        /// Set: `sim services` answers only once it opens (an xcslot that hangs).
        var servicesGate: Gate?
        /// #1363: labels a booted device's change turns on that don't load live (they start at its next boot).
        var notStartingLive: Set<String> = []
        /// An xcslot older than #1363: no live start, `started`/`startsAtNextBoot` absent.
        var startsNothingLive = false
        /// `sim services --worktree` (#1517): each checkout's stored off-list; nil answer (an older xcslot) while `storesNoCheckouts`.
        var checkoutServices: [String: [String]] = [:]
        var storesNoCheckouts = false
    }

    let state = Mutex(State())

    init(_ sims: [SlotsSimList.Sim] = []) { state.withLock { $0.sims = sims } }

    var requests: [SimRegistryRequest] { state.withLock { $0.requests } }
    var sims: [SlotsSimList.Sim] { state.withLock { $0.sims } }
    func update(_ body: (inout State) -> Void) { state.withLock { body(&$0) } }

    /// A registry entry; `expired` and `leased` as xcslot would judge them.
    static func sim(
        _ udid: String, worktree: String = "/w", name: String? = "ptr-a", state: String? = "Shutdown", leased: Bool? = false,
        expired: Bool = false, gone: Bool = false, lastUsed: Date? = nil, registeredAt: Date = Date(timeIntervalSince1970: 1_800_000_000),
        servicesOff: [String]? = nil, leaseID: String? = nil, leaseQueued: Bool? = nil
    ) -> SlotsSimList.Sim {
        SlotsSimList.Sim(
            udid: udid, worktree: worktree, registeredAt: registeredAt, name: name, lastUsed: lastUsed, state: state,
            directory: state == nil ? nil : "/devices/\(udid)", leased: leased, gone: gone, expired: expired, servicesOff: servicesOff, leaseID: leaseID, leaseQueued: leaseQueued)
    }

    /// `sim services`, as xcslot answers it: a private entry (`servicesOff` set) takes `overrides` (`[:]` = the defaults).
    private static func services(udid: String, overrides: [String: Bool]?, state: inout State) -> String? {
        guard let index = state.sims.firstIndex(where: { $0.udid == udid }), !state.servicesFailing.contains(udid) else {
            return try? SlotsAPI.line(SlotsSimError(code: .failed, message: "simulator \(udid) is not registered"))
        }
        let slimmed = state.sims[index].servicesOff != nil
        let before = state.sims[index].servicesOff ?? []
        if slimmed, let overrides { state.sims[index].servicesOff = SlotsSimServices.offList(overrides: overrides) }
        let sim = state.sims[index]
        // xcslot writes `disabled.plist` only into a device that is shut down.
        let live = state.liveState.map { $0(udid) } ?? sim.state
        var reply = SlotsSimServicesState(
            udid: udid, off: sim.servicesOff ?? [], isDefault: overrides?.isEmpty ?? false, slimmed: slimmed,
            written: slimmed && live == "Shutdown", unknownLabels: state.serviceDrift[udid])
        // A booted device's change starts what it turns on, live (#1363).
        if slimmed, overrides != nil, live == "Booted", !state.startsNothingLive {
            let turnedOn = SlotsSimServices.disabledLabels(off: before).subtracting(SlotsSimServices.disabledLabels(off: sim.servicesOff ?? []))
            reply.started = turnedOn.subtracting(state.notStartingLive).sorted()
            reply.startsAtNextBoot = turnedOn.intersection(state.notStartingLive).sorted()
        }
        return try? SlotsAPI.line(reply)
    }

    func run(_ request: SimRegistryRequest, environment extra: [String: String]) async -> Data? {
        let hook = state.withLock { state -> (@Sendable (SimRegistryRequest) -> Void)? in
            state.requests.append(request)
            state.environments.append(extra)
            return state.onRequest
        }
        hook?(request)
        if case .services = request { await state.withLock { $0.servicesGate }?.wait() }
        return state.withLock { state -> Data? in
            guard !state.unavailable else { return nil }
            if let live = state.liveState {
                for index in state.sims.indices { state.sims[index].state = live(state.sims[index].udid) }
            }
            if let now = state.judgeExpiry {
                for index in state.sims.indices {
                    let sim = state.sims[index]
                    state.sims[index].expired = sim.name?.hasPrefix("ptr-") == true && (sim.state == nil || sim.state == "Shutdown")
                        && now.timeIntervalSince(sim.lastUsed ?? sim.registeredAt) > 14 * 86_400
                }
            }
            let line: String?
            switch request {
            case .list(let inside, _, let registryOnly):
                var sims = state.sims.filter { sim in inside.map { Self.path(sim.worktree, isInside: $0) } ?? true }
                if registryOnly || state.unlisted {
                    sims = sims.map { sim in
                        var sim = sim
                        sim.state = nil
                        sim.directory = nil
                        sim.expired = false
                        return sim
                    }
                }
                line = try? SlotsAPI.line(SlotsSimList(sims: sims, listed: !(registryOnly || state.unlisted)))
            case .ensurePrivate(let type, let label, let worktree):
                let reply = state.onEnsure?(type, label, worktree) ?? state.ensureReply
                if case .success(let ensured) = reply, !state.sims.contains(where: { $0.udid == ensured.udid }) {
                    state.sims.append(Self.sim(ensured.udid, worktree: worktree, name: ensured.name, lastUsed: Date()))
                }
                switch reply {
                case .success(let ensured): line = try? SlotsAPI.line(ensured)
                case .failure(let error): line = try? SlotsAPI.line(error)
                }
            case .checkoutServices(let worktree, let overrides):
                // An older xcslot: a usage error on stderr, nothing on stdout.
                guard !state.storesNoCheckouts else { return Data() }
                let off = SlotsSimServices.offList(overrides: overrides)
                state.checkoutServices[worktree] = overrides.isEmpty ? nil : off
                line = try? SlotsAPI.line(SlotsSimCheckoutServices(worktree: worktree, off: off, isDefault: overrides.isEmpty))
            case .delete(let target):
                let selected: [SlotsSimList.Sim]
                var changes = SlotsSimChanges()
                switch target {
                case .udids(let udids):
                    selected = state.sims.filter { udids.contains($0.udid) }
                    changes.skipped = udids.filter { udid in !state.sims.contains { $0.udid == udid } }
                case .inside(let root): selected = state.sims.filter { Self.path($0.worktree, isInside: root) }
                case .gone: selected = state.sims.filter(\.gone)
                }
                for sim in selected {
                    if state.failing.contains(sim.udid) {
                        changes.failed.append(.init(udid: sim.udid, message: "simctl delete failed"))
                    } else {
                        changes.deleted.append(sim.udid)
                    }
                }
                state.sims.removeAll { changes.deleted.contains($0.udid) }
                state.deleted += changes.deleted
                line = try? SlotsAPI.line(changes)
            case .expire(_, let delete, let shutdown):
                guard !state.unlisted else {
                    line = try? SlotsAPI.line(SlotsSimError(code: .failed, message: "xcrun simctl list failed"))
                    break
                }
                var changes = SlotsSimChanges()
                if case .udids(let udids) = delete {
                    for udid in udids {
                        guard let sim = state.sims.first(where: { $0.udid == udid }), sim.expired, sim.leased == false else {
                            changes.skipped.append(udid)
                            continue
                        }
                        if state.failing.contains(udid) {
                            changes.failed.append(.init(udid: udid, message: "simctl delete failed"))
                        } else {
                            changes.deleted.append(udid)
                        }
                    }
                }
                for udid in shutdown {
                    guard let index = state.sims.firstIndex(where: { $0.udid == udid }), state.sims[index].name != nil,
                          state.sims[index].state == "Booted", state.sims[index].leased == false else {
                        changes.skipped.append(udid)
                        continue
                    }
                    if state.failing.contains(udid) || state.onShutdown?(udid) == false {
                        changes.failed.append(.init(udid: udid, message: "simctl shutdown failed"))
                    } else {
                        state.sims[index].state = "Shutdown"
                        changes.shutDown.append(udid)
                    }
                }
                state.sims.removeAll { changes.deleted.contains($0.udid) }
                state.deleted += changes.deleted
                line = try? SlotsAPI.line(changes)
            case .importing:
                switch state.importReply {
                case .success(let imported): line = try? SlotsAPI.line(imported)
                case .failure(let error): line = try? SlotsAPI.line(error)
                }
            case .deleteGoneDerivedData: line = try? SlotsAPI.line(state.derivedDataReply)
            case .services(let udid, let overrides): line = Self.services(udid: udid, overrides: overrides, state: &state)
            }
            return line.map { Data(($0 + "\n").utf8) }
        }
    }

    /// Whole components, as xcslot's `--inside`.
    static func path(_ path: String, isInside root: String) -> Bool {
        let lhs = path.split(separator: "/"), rhs = root.split(separator: "/")
        return lhs.count >= rhs.count && zip(lhs, rhs).allSatisfy { $0 == $1 }
    }
}
