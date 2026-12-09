import Foundation
import PercolatorProtocol

/// Settings for the services private simulators run without (#1323, ADR 0045): the host's defaults (Settings > Build
/// Queue, `simulators.services.<id>` through `host.setSetting`) and a project's overrides (project settings,
/// `project.simulatorServices`, the shared `.percolator.json`). Rows, where each value comes from, and what a change does;
/// the apps only lay them out.
public enum SimulatorServicesPresentation {
    /// One group or subgroup.
    public struct Row: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
        /// What stops working while it is off.
        public let effect: String
        public let isSubgroup: Bool
        public let running: Bool
        /// "Saves about 40 MB when off"; nil = unmeasured.
        public let memory: String?
        /// Where the value in force comes from ("Built-in default", "This project", "Follows Siri…").
        public let origin: String
        /// The level being edited sets this exact id, so Reset removes it.
        public let canReset: Bool
        /// Project rows: what the project gets without its own value ("On · host default"); nil on host rows or unknown.
        public let inherited: String?
        /// Project rows: the checkout's `.percolator.local.json` decides, so the shared value isn't the one in force.
        public let localWins: Bool
        /// Project rows: entitlements that suggest keeping it ("healthkit in App/App.entitlements").
        public let suggestions: [String]
        /// Project rows: its launchd jobs this simulator runtime doesn't have; nil = none, or not checked.
        public let drift: String?

        /// `sim-service-<id>` (`.` kept): the toggle; `-reset`, `-origin` suffixes for the rest.
        public var accessibilityID: String { "sim-service-\(id)" }

        /// The line under the effect: "Saves about 40 MB when off · This project · Inherited: Off · host default".
        public var facts: String {
            [memory, origin, inherited.map { String(localized: "Inherited: \($0)") }].compactMap(\.self).joined(separator: " · ")
        }
    }

    /// A group with its subgroups (shown when expanded).
    public struct Group: Identifiable, Equatable, Sendable {
        public let row: Row
        public let subgroups: [Row]
        public var id: String { row.id }
        /// The disclosure holding its subgroups.
        public var partsTitle: String { String(localized: "Parts of \(row.name)") }
    }

    public static let hostTitle = String(localized: "Simulator services")
    public static let hostFooter = String(
        localized: """
        Private simulators run without the services turned off here, which saves memory. These are the defaults for every \
        project without its own setting. A booted simulator restarts with a change once nothing uses it.
        """)
    public static let projectFooter = String(
        localized: """
        Saved in .percolator.json in the project folder, for its simulators. Commit it so other checkouts and everyone \
        working on the project get the same set. A booted simulator restarts with a change once nothing uses it.
        """)
    public static let resetToBuiltIn = String(localized: "Reset to Built-in Default")
    public static let resetToHost = String(localized: "Use Host Default")

    // MARK: Host defaults

    /// The host's rows, grouped; nil when the host doesn't report them (an older daemon), so the list is hidden.
    public static func hostGroups(_ services: [SimulatorServicesState.Service]?) -> [Group]? {
        guard let services, !services.isEmpty else { return nil }
        return grouped(services) { service, group in
            row(service, group: group, origin: hostOrigin(service, group: group), canReset: service.global != nil,
                inherited: nil, localWins: false, suggestions: [], drift: nil)
        }
    }

    /// The `host.setSetting` a host toggle sends.
    public static func hostWrite(_ id: String, running: Bool) -> (key: String, value: HostSettingValue) {
        (HostSettingKey.simulatorService(id), .bool(running))
    }

    /// Reset: the id leaves `config.json`, back to the built-in default.
    public static func hostReset(_ id: String) -> (key: String, value: HostSettingValue) {
        (HostSettingKey.simulatorService(id), .unset)
    }

    private static func hostOrigin(_ service: SimulatorServicesState.Service, group: SimulatorServicesState.Service?) -> String {
        if service.global != nil { return String(localized: "Set on this host") }
        return group.map(follows) ?? String(localized: "Built-in default")
    }

    // MARK: Project overrides

    /// The project's rows: each value in force, where it comes from, what the host would give it, suggestions and drift.
    /// `host` = the host's table (`HostSettings.simulatorServices`); without it the inherited value is read off rows
    /// that inherit, else unknown.
    public static func projectGroups(_ state: SimulatorServicesState, host: [SimulatorServicesState.Service]?) -> [Group] {
        let hostByID = Dictionary((host ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let suggestions = Dictionary(grouping: state.suggestions, by: \.id)
        return grouped(state.services) { service, group in
            row(
                service, group: group, origin: projectOrigin(service, group: group), canReset: service.shared != nil,
                inherited: inherited(service, host: hostByID[service.id]), localWins: service.source == .local,
                suggestions: (suggestions[service.id] ?? []).map { String(localized: "\($0.entitlement) in \($0.file)") },
                drift: drift(service.notInRuntime))
        }
    }

    /// What a project toggle or Reset sends (`set` keeps the value in the shared file, `unset` removes it).
    public static func projectWrite(_ id: String, running: Bool?) -> (set: [String: Bool]?, unset: [String]?) {
        guard let running else { return (nil, [id]) }
        return ([id: running], nil)
    }

    /// After a change: which booted simulators restart once free, or when it applies.
    public static func projectApplies(_ state: SimulatorServicesState) -> String? {
        let pending = state.devices.filter(\.rebootPending).map(\.name)
        guard !state.changed.isEmpty || !pending.isEmpty else { return nil }
        if pending.isEmpty { return String(localized: "Applies the next time this project's simulators boot.") }
        let names = ListFormatter.localizedString(byJoining: pending)
        return pending.count == 1
            ? String(localized: "\(names) restarts with the change once nothing uses it.")
            : String(localized: "\(names) restart with the change once nothing uses them.")
    }

    private static func projectOrigin(_ service: SimulatorServicesState.Service, group: SimulatorServicesState.Service?) -> String {
        switch service.source {
        case .local: return String(localized: "This checkout's .percolator.local.json")
        case .shared: return service.shared != nil || group == nil ? String(localized: "This project") : follows(group)
        case .global: return service.global != nil || group == nil ? String(localized: "Host default") : follows(group)
        case .builtIn: return group.map(follows) ?? String(localized: "Built-in default")
        }
    }

    /// The value without the project's own layers: the host's row, else this row when it inherits.
    private static func inherited(_ service: SimulatorServicesState.Service, host: SimulatorServicesState.Service?) -> String? {
        let source: SimulatorServicesState.Source, running: Bool
        if let host {
            (source, running) = (host.source, host.running)
        } else if service.source == .builtIn || service.source == .global {
            (source, running) = (service.source, service.running)
        } else {
            return nil
        }
        let state = running ? String(localized: "On") : String(localized: "Off")
        return source == .global ? String(localized: "\(state) · host default") : String(localized: "\(state) · built-in default")
    }

    private static func drift(_ labels: [String]?) -> String? {
        guard let labels, !labels.isEmpty else { return nil }
        return labels.count == 1
            ? String(localized: "1 of its jobs isn't in this simulator runtime")
            : String(localized: "\(labels.count) of its jobs aren't in this simulator runtime")
    }

    // MARK: Shared

    private static func follows(_ group: SimulatorServicesState.Service?) -> String {
        String(localized: "Follows \(group?.name ?? "")")
    }

    private static func row(
        _ service: SimulatorServicesState.Service, group: SimulatorServicesState.Service?, origin: String, canReset: Bool,
        inherited: String?, localWins: Bool, suggestions: [String], drift: String?
    ) -> Row {
        Row(
            id: service.id, name: service.name, effect: service.effect, isSubgroup: group != nil, running: service.running,
            memory: service.memoryMB.map { String(localized: "Saves about \($0) MB when off") }, origin: origin,
            canReset: canReset, inherited: inherited, localWins: localWins, suggestions: suggestions, drift: drift)
    }

    /// Table order kept: a subgroup (`<group>.<name>`) goes under the group before it; one without its group stands alone.
    private static func grouped(
        _ services: [SimulatorServicesState.Service],
        _ make: (SimulatorServicesState.Service, SimulatorServicesState.Service?) -> Row
    ) -> [Group] {
        var groups: [(service: SimulatorServicesState.Service, subgroups: [SimulatorServicesState.Service])] = []
        for service in services {
            if let dot = service.id.firstIndex(of: "."), let last = groups.indices.last,
               groups[last].service.id == service.id[..<dot] {
                groups[last].subgroups.append(service)
            } else {
                groups.append((service, []))
            }
        }
        return groups.map { entry in
            Group(row: make(entry.service, nil), subgroups: entry.subgroups.map { make($0, entry.service) })
        }
    }
}
