import Foundation
import PercolatorProtocol
import SlotsClient

/// `simulators.services` resolved for one checkout (ADR 0045, #1322): per id, the last layer that sets it wins (global
/// `config.json` -> the checkout's `.percolator.json` -> the project root's `.percolator.local.json`, #1608) over what the checkout's
/// entitlements turn on (ADR 0059, #1517), over the built-in defaults of `SlotsSimServices`; a subgroup nobody sets
/// follows its group.
struct SimulatorServiceSettings: Sendable, Equatable {
    typealias Source = SimulatorServicesState.Source

    typealias Entitlement = SimulatorServicesState.Entitlement

    /// Per id, what the layers and the entitlements set (`true` keep running, `false` off): what xcslot is sent.
    var overrides: [String: Bool] = [:]
    /// Per id set by some layer, the last such layer.
    var sources: [String: Source] = [:]
    /// What the global layer, and the checkout's shared layer, set for each exact id (#1323: Settings shows and resets them).
    var global: [String: Bool] = [:]
    var shared: [String: Bool] = [:]
    /// Per id an entitlement turned on, which one.
    var entitled: [String: Entitlement] = [:]

    init(overrides: [String: Bool] = [:], sources: [String: Source] = [:]) {
        self.overrides = overrides
        self.sources = sources
    }

    /// `checkout`'s set, read now: a non-git project has the global layer only.
    init(checkout: URL, of project: Project, loader: ConfigLoader, entitlements: [String: Entitlement]) {
        let layers = project.isGitRepository
            ? loader.readLayers(checkout: checkout, projectRoot: URL(fileURLWithPath: project.path, isDirectory: true))
            : loader.readLayers(repositoryRoot: nil)
        self.init(layers: layers, entitlements: entitlements)
    }

    /// From a checkout's raw layers (`ConfigLoader.readLayers`) and what its entitlements turn on
    /// (`SimulatorEntitlementScan.Found.turnedOn`): never an id whose own or group's value some layer sets.
    init(layers: ConfigLoader.ConfigLayers, entitlements: [String: Entitlement] = [:]) {
        for (source, config) in [(Source.global, layers.global), (.shared, layers.shared), (.local, layers.local)] {
            for (id, keep) in config?.simulators?.services ?? [:] where SlotsSimServices.isKnown(id) {
                overrides[id] = keep
                sources[id] = source
                if source == .global { global[id] = keep }
                if source == .shared { shared[id] = keep }
            }
        }
        for (id, entitlement) in entitlements where SlotsSimServices.isKnown(id) {
            let group = String(id.prefix { $0 != "." })
            guard (sources[id] ?? .entitlement) == .entitlement, (sources[group] ?? .entitlement) == .entitlement else { continue }
            overrides[id] = true
            sources[id] = .entitlement
            entitled[id] = entitlement
        }
    }

    /// The host's defaults (#1323): the built-in table under the global layer only, what a project without its own
    /// setting gets (`HostSettings.simulatorServices`).
    init(global services: [String: Bool]) {
        for (id, keep) in services where SlotsSimServices.isKnown(id) {
            overrides[id] = keep
            sources[id] = .global
            global[id] = keep
        }
    }

    /// The off ids the checkout's private simulators run without.
    var off: [String] { SlotsSimServices.offList(overrides: overrides) }

    /// Every group and subgroup in table order, with its state and the layer that decided it. `drift` = the table labels
    /// the checkout's simulators' runtime lacks (nil = not checked).
    func services(drift: [String]?) -> [SimulatorServicesState.Service] {
        let off = Set(off)
        let missing = drift.map(Set.init)
        return SlotsSimServices.table.flatMap { group -> [SimulatorServicesState.Service] in
            func service(id: String, name: String, effect: String, memoryMB: Int?, labels: [String], parent: String?) -> SimulatorServicesState.Service {
                let source = sources[id] ?? parent.flatMap { sources[$0] } ?? .builtIn
                let gone = missing.map { missing in labels.filter(missing.contains) }
                return SimulatorServicesState.Service(
                    id: id, name: name, effect: effect, memoryMB: memoryMB, running: !off.contains(id), source: source,
                    notInRuntime: gone?.isEmpty == false ? gone : nil, global: global[id], shared: shared[id],
                    entitlement: source == .entitlement ? entitled[id] ?? parent.flatMap { entitled[$0] } : nil)
            }
            return [service(id: group.id, name: group.name, effect: group.effect, memoryMB: group.memoryMB, labels: group.labels, parent: nil)]
                + group.subgroups.map {
                    service(id: $0.id, name: $0.name, effect: $0.effect, memoryMB: nil, labels: $0.labels, parent: group.id)
                }
        }
    }

    /// The ids whose running state differs between `before` and `after` (off-lists), in table order.
    static func changed(from before: [String], to after: [String]) -> [String] {
        let lhs = Set(before), rhs = Set(after)
        return SlotsSimServices.ids.filter { lhs.contains($0) != rhs.contains($0) }
    }
}
