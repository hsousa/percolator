import Foundation
import PercolatorProtocol
import SlotsClient

/// `simulators.services` resolved for one checkout (ADR 0045, #1322): per id, the last layer that sets it wins (global
/// `config.json` -> the checkout's `.percolator.json` -> its `.percolator.local.json`) over the built-in defaults of
/// `SlotsSimServices`; a subgroup nobody sets follows its group.
struct SimulatorServiceSettings: Sendable, Equatable {
    typealias Source = SimulatorServicesState.Source

    /// Per id, what the layers set (`true` keep running, `false` off).
    var overrides: [String: Bool] = [:]
    /// Per id set by some layer, the last such layer.
    var sources: [String: Source] = [:]
    /// What the global layer, and the checkout's shared layer, set for each exact id (#1323: Settings shows and resets them).
    var global: [String: Bool] = [:]
    var shared: [String: Bool] = [:]

    init(overrides: [String: Bool] = [:], sources: [String: Source] = [:]) {
        self.overrides = overrides
        self.sources = sources
    }

    /// From a checkout's raw layers (`ConfigLoader.readLayers`).
    init(layers: ConfigLoader.ConfigLayers) {
        for (source, config) in [(Source.global, layers.global), (.shared, layers.shared), (.local, layers.local)] {
            for (id, keep) in config?.simulators?.services ?? [:] where SlotsSimServices.isKnown(id) {
                overrides[id] = keep
                sources[id] = source
                if source == .global { global[id] = keep }
                if source == .shared { shared[id] = keep }
            }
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
                    notInRuntime: gone?.isEmpty == false ? gone : nil, global: global[id], shared: shared[id])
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

/// What a checkout's entitlements say it uses (#1322): suggestions only, never a change. Scans `*.entitlements` under the
/// checkout (no hidden folders, build output or dependencies; bounded depth, count and size).
enum SimulatorEntitlementScan {
    /// Entitlement key (or key prefix ending in `-`) -> the service id it needs.
    static let needs: [(key: String, id: String)] = [
        ("com.apple.developer.icloud-services", "icloud"),
        ("com.apple.developer.icloud-container-identifiers", "icloud"),
        ("com.apple.developer.ubiquity-kvstore-identifier", "icloud"),
        ("com.apple.developer.ubiquity-container-identifiers", "icloud"),
        ("com.apple.developer.healthkit", "health"),
        ("com.apple.developer.sensorkit.reader.allow", "health"),
        ("com.apple.developer.homekit", "health.home"),
        ("com.apple.developer.family-controls", "family.screentime"),
        ("com.apple.developer.siri", "siri"),
        ("com.apple.developer.game-center", "apps.gamecenter"),
        ("com.apple.developer.weatherkit", "apps"),
        ("com.apple.developer.carplay-", "connectivity.carplay"),
        ("com.apple.developer.contacts.notes", "pim.contacts"),
        ("com.apple.developer.foundation-model-adapter", "siri.models"),
        ("aps-environment", "connectivity.push"),
        ("com.apple.developer.in-app-payments", "apps.wallet"),
        ("com.apple.developer.pass-type-identifiers", "apps.wallet"),
        ("com.apple.developer.on-demand-install-capable", "apps.clips"),
    ]

    static let skippedFolders: Set<String> = ["DerivedData", "build", "Build", "node_modules", "Pods", "Carthage"]
    static let maxDepth = 8
    static let maxEntries = 20_000
    static let maxFileBytes = 256 * 1024

    /// Suggestions for `checkout`, by file then id; only ids `off` lists (a running one needs nothing).
    static func suggestions(checkout: URL, off: [String]) -> [SimulatorServicesState.Suggestion] {
        let off = Set(off)
        var found: [SimulatorServicesState.Suggestion] = []
        for file in entitlementFiles(under: checkout) {
            guard let keys = entitlementKeys(file) else { continue }
            let relative = String(file.path.dropFirst(checkout.path.count).drop { $0 == "/" })
            var seen: Set<String> = []
            for (key, id) in needs where off.contains(id) && !seen.contains(id) {
                let hit = key.hasSuffix("-") ? keys.first { $0.hasPrefix(key) } : keys.contains(key) ? key : nil
                guard let hit else { continue }
                seen.insert(id)
                found.append(SimulatorServicesState.Suggestion(id: id, entitlement: hit, file: relative))
            }
        }
        return found
    }

    /// The entitlement keys `file` grants (a value that is false, empty or absent grants nothing); nil = unreadable.
    static func entitlementKeys(_ file: URL) -> [String]? {
        guard let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= maxFileBytes,
              let data = try? Data(contentsOf: file),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return plist.compactMap { key, value in
            switch value {
            case let flag as Bool: flag ? key : nil
            case let list as [Any]: list.isEmpty ? nil : key
            case let text as String: text.isEmpty ? nil : key
            default: key
            }
        }.sorted()
    }

    /// `*.entitlements` regular files under `root`, sorted; never follows a symbolic link.
    static func entitlementFiles(under root: URL) -> [URL] {
        var found: [URL] = []
        var visited = 0
        var queue: [(URL, Int)] = [(root, 0)]
        var next = 0
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]
        while next < queue.count, visited < maxEntries {
            let (folder, depth) = queue[next]
            next += 1
            guard let children = try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { continue }
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                visited += 1
                guard visited <= maxEntries else { break }
                let values = try? child.resourceValues(forKeys: Set(keys))
                if values?.isSymbolicLink == true { continue }
                if values?.isDirectory == true {
                    let name = child.lastPathComponent
                    if depth + 1 < maxDepth, !skippedFolders.contains(name), !name.hasSuffix(".xcassets") { queue.append((child, depth + 1)) }
                } else if values?.isRegularFile == true, child.pathExtension == "entitlements" {
                    found.append(child)
                }
            }
        }
        return found.sorted { $0.path < $1.path }
    }
}
