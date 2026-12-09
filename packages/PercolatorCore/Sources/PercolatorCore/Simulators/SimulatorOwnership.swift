import Foundation
import os
import PercolatorProtocol
import SlotsClient

/// Which simulators belong to which checkout (#1017, ADR 0027): `xcslot`'s registry, through `xcslot sim` (#1060).
struct SimulatorOwnership: Sendable {
    /// A session's checkout as `xcslot` reads it (`CheckoutEnvironment`).
    struct Checkout: Sendable, Equatable {
        var worktree: String
        var label: String
        /// The session's chosen Xcode (#1066) its ensures run under, so the sim is on a runtime it runs (#1065); nil =
        /// xcslot's own (`.xcode-version`, else the daemon's `DEVELOPER_DIR`/`xcode-select`).
        var developerDir: String?
    }

    /// Longest wait for another ensure of the same names (xcslot's `XCSLOT_SIM_ENSURE_WAIT`, both names in total).
    static let lockWait = 30

    /// Global `xcslot.simIsolation`, read per call.
    let isolationEnabled: @Sendable () -> Bool
    private let registry: any SimulatorRegistry

    init(registry: any SimulatorRegistry, isolationEnabled: @escaping @Sendable () -> Bool) {
        self.registry = registry
        self.isolationEnabled = isolationEnabled
    }

    /// The udids registered to `worktree` exactly; empty when the registry can't be read.
    func udids(of worktree: String) async -> Set<String> {
        let list = await registry.list(inside: worktree, registryOnly: true)
        return Set((list?.sims ?? []).filter { $0.worktree == worktree }.map(\.udid))
    }

    /// The entries registered to `worktree` exactly, by udid; empty when the registry can't be read.
    func entries(of worktree: String) async -> [String: SlotsSimList.Sim] {
        let list = await registry.list(inside: worktree, registryOnly: true)
        let own = (list?.sims ?? []).filter { $0.worktree == worktree }
        return Dictionary(own.map { ($0.udid, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Every named entry of the registry, by udid; empty when it can't be read (#1319).
    func namedEntries() async -> [String: SlotsSimList.Sim] {
        let list = await registry.list(registryOnly: true)
        let named = (list?.sims ?? []).filter { $0.name != nil }
        return Dictionary(named.map { ($0.udid, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The UDID of `checkout`'s private simulator of device type `type` (nil = the default), found or created and
    /// registered by `xcslot sim ensure --private` under its name locks. Failures are `simulatorUnavailable`. xcslot
    /// registers what it creates itself, so a cancelled caller never leaves an unregistered simulator.
    func ensure(type: String?, checkout: Checkout) async throws -> String {
        let request = SimRegistryRequest.ensurePrivate(type: type, label: checkout.label, worktree: checkout.worktree)
        let registry = registry
        var environment = ["XCSLOT_SIM_ENSURE_WAIT": "\(Self.lockWait)"]
        if let developerDir = checkout.developerDir { environment["DEVELOPER_DIR"] = developerDir }
        let extra = environment
        // Unstructured: a cancelled caller must not kill `xcslot` mid-create.
        let result = await Task {
            await registry.call(request, as: SlotsSimEnsured.self, environment: extra)
        }.value
        switch result {
        case .success(let ensured): return ensured.udid
        case .failure(let error) where error.code == .ownedElsewhere:
            // "pick another name" is advice for `xcslot sim ensure`: a tool can't name its simulator.
            throw Self.unavailable(
                "simulator \(error.udid ?? "?") belongs to \(error.owner ?? "another checkout"); pass the udid of another simulator (simulator_list)")
        case .failure(let error): throw Self.unavailable(error.message)
        }
    }

    private static func unavailable(_ message: String) -> ProtocolError {
        ProtocolError(code: .simulatorUnavailable, message: message)
    }
}
