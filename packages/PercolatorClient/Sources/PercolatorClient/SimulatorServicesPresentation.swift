import Foundation
import PercolatorProtocol

/// Settings for the services private simulators run without (#1323, ADR 0045): the host's defaults (Settings > Simulators >
/// Simulator services, `simulators.services.<id>` through `host.setSetting`) and a project's overrides (project settings,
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
        /// Only a value somebody changed says where it comes from ("Changed on this host", "Set by this project"); nil = the default.
        public let origin: String?
        /// The level being edited sets this exact id, so Reset removes it.
        public let canReset: Bool
        /// Project rows with their own value: what the host sets instead ("Host: Off"); nil = the host leaves the default.
        public let inherited: String?
        /// Project rows: the checkout's `.percolator.local.json` decides, so the shared value isn't the one in force.
        public let localWins: Bool
        /// Project rows: what the host's config.json sets for this exact id; nil = unset or a host row.
        public let hostValue: Bool?
        /// Project rows: entitlements that suggest keeping it ("healthkit in App/App.entitlements").
        public let suggestions: [String]
        /// Project rows: its launchd jobs this simulator runtime doesn't have; nil = none, or not checked.
        public let drift: String?

        /// `sim-service-<id>` (`.` kept): the toggle; `-reset`, `-origin` suffixes for the rest.
        public var accessibilityID: String { "sim-service-\(id)" }

        /// The line under the effect: "Saves about 40 MB when off · Set by this project · Host: Off"; empty = nothing to say.
        public var facts: String { [memory, origin, inherited].compactMap(\.self).joined(separator: " · ") }
    }

    /// A group with its subgroups.
    public struct Group: Identifiable, Equatable, Sendable {
        public let row: Row
        public let subgroups: [Row]
        public var id: String { row.id }
        /// Its subgroups show while any of it runs (a config file or agent can keep one part of an off group).
        public var showsParts: Bool { row.running || subgroups.contains(where: \.running) }
    }

    public static let hostTitle = String(localized: "Simulator services")
    public static let hostFooter = String(
        localized: """
        Private simulators run without the services turned off here, which saves memory. These are the defaults for every \
        project without its own setting. A booted simulator starts the services turned on right away and restarts for the rest once nothing uses it.
        """)
    public static let projectFooter = String(
        localized: """
        Saved in .percolator.json in the project folder, for its simulators. Commit it so other checkouts and everyone \
        working on the project get the same set. A booted simulator starts the services turned on right away and restarts for the rest once nothing uses it.
        """)
    public static let resetToBuiltIn = String(localized: "Reset to Default")
    public static let resetToHost = String(localized: "Use Host Default")

    /// What a project's change sends (`set` keeps values in the shared file, `unset` removes them).
    public struct ProjectChange: Equatable, Sendable {
        public var set: [String: Bool]
        public var unset: [String]

        public init(set: [String: Bool] = [:], unset: [String] = []) {
            self.set = set
            self.unset = unset
        }
    }

    // MARK: Host defaults

    /// The host's rows, grouped; nil when the host doesn't report them (an older daemon), so the list is hidden.
    public static func hostGroups(_ services: [SimulatorServicesState.Service]?) -> [Group]? {
        guard let services, !services.isEmpty else { return nil }
        return grouped(services) { service, group in
            row(service, group: group, origin: hostOrigin(service, group: group), canReset: service.global != nil,
                inherited: nil, hostValue: nil, suggestions: [], drift: nil)
        }
    }

    /// The `host.setSetting`s a host toggle sends, in order. A group's toggle covers all of it: its parts' own values go,
    /// so they follow it.
    public static func hostWrites(_ id: String, running: Bool, in groups: [Group]) -> [(key: String, value: HostSettingValue)] {
        [(HostSettingKey.simulatorService(id), .bool(running))] + hostResets(parts(of: id, in: groups))
    }

    /// Reset: the id, and for a group its parts, leave `config.json`, back to the built-in default.
    public static func hostReset(_ id: String, in groups: [Group]) -> [(key: String, value: HostSettingValue)] {
        [(HostSettingKey.simulatorService(id), .unset)] + hostResets(parts(of: id, in: groups))
    }

    private static func hostResets(_ rows: [Row]) -> [(key: String, value: HostSettingValue)] {
        rows.filter(\.canReset).map { (HostSettingKey.simulatorService($0.id), .unset) }
    }

    private static func hostOrigin(_ service: SimulatorServicesState.Service, group: SimulatorServicesState.Service?) -> String? {
        service.global != nil ? String(localized: "Changed on this host") : nil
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
                inherited: inherited(service, host: hostByID[service.id]),
                hostValue: hostByID[service.id]?.global ?? service.global,
                suggestions: (suggestions[service.id] ?? []).map { String(localized: "\($0.entitlement) in \($0.file)") },
                drift: drift(service.notInRuntime))
        }
    }

    /// A project toggle (`running`) or Use Host Default (`nil`). A group's covers all of it: its parts' shared values
    /// go; a part the host sets differently gets the group's value, else the host's would win over the group.
    public static func projectChange(_ id: String, running: Bool?, in groups: [Group]) -> ProjectChange {
        var change = ProjectChange()
        if let running { change.set[id] = running } else { change.unset = [id] }
        for part in parts(of: id, in: groups) {
            if let running, let host = part.hostValue, host != running {
                change.set[part.id] = running
            } else if part.canReset {
                change.unset.append(part.id)
            }
        }
        return change
    }

    /// After a change: which booted simulators restart once free, which started it now, or when it applies.
    public static func projectApplies(_ state: SimulatorServicesState) -> String? {
        let pending = state.devices.filter(\.rebootPending).map(\.name)
        guard !state.changed.isEmpty || !pending.isEmpty else { return nil }
        if pending.isEmpty {
            // Turned on in a booted simulator: started right away (#1363).
            let started = state.devices.filter { $0.booted && !($0.started ?? []).isEmpty }.map(\.name)
            if !started.isEmpty {
                let names = ListFormatter.localizedString(byJoining: started)
                return state.devices.contains(where: { !$0.booted })
                    ? String(localized: "Started now on \(names). Applies to the others the next time they boot.")
                    : String(localized: "Started now on \(names).")
            }
            return String(localized: "Applies the next time this project's simulators boot.")
        }
        let names = ListFormatter.localizedString(byJoining: pending)
        return pending.count == 1
            ? String(localized: "\(names) restarts with the change once nothing uses it.")
            : String(localized: "\(names) restart with the change once nothing uses them.")
    }

    /// Only a value somebody set says so; a part following its group, or the default, says nothing.
    private static func projectOrigin(_ service: SimulatorServicesState.Service, group: SimulatorServicesState.Service?) -> String? {
        switch service.source {
        case .local: return String(localized: "Set by this checkout's .percolator.local.json")
        case .shared: return service.shared != nil || group == nil ? String(localized: "Set by this project") : nil
        case .global: return service.global != nil || group == nil ? String(localized: "Set on this host") : nil
        case .entitlement:
            // A part its group's entitlement turned on says nothing, like one following its group.
            guard let entitlement = service.entitlement, group?.entitlement != entitlement else { return nil }
            return String(localized: "On for \(entitlement.key) in \(entitlement.file)")
        case .builtIn: return nil
        }
    }

    /// For a row the project (or checkout) sets itself: what the host sets instead, when it sets anything.
    private static func inherited(_ service: SimulatorServicesState.Service, host: SimulatorServicesState.Service?) -> String? {
        guard service.shared != nil || service.source == .local else { return nil }
        guard let host, host.source == .global else { return nil }
        return host.running ? String(localized: "Host: On") : String(localized: "Host: Off")
    }

    private static func drift(_ labels: [String]?) -> String? {
        guard let labels, !labels.isEmpty else { return nil }
        return labels.count == 1
            ? String(localized: "1 of its jobs isn't in this simulator runtime")
            : String(localized: "\(labels.count) of its jobs aren't in this simulator runtime")
    }

    // MARK: Shared

    private static func parts(of id: String, in groups: [Group]) -> [Row] {
        groups.first { $0.id == id }?.subgroups ?? []
    }

    private static func row(
        _ service: SimulatorServicesState.Service, group: SimulatorServicesState.Service?, origin: String?, canReset: Bool,
        inherited: String?, hostValue: Bool?, suggestions: [String], drift: String?
    ) -> Row {
        Row(
            id: service.id, name: service.name, effect: service.effect, isSubgroup: group != nil, running: service.running,
            memory: service.memoryMB.map(savings), origin: origin,
            canReset: canReset, inherited: inherited, localWins: service.source == .local, hostValue: hostValue,
            suggestions: suggestions, drift: drift)
    }

    /// "Saves about 500 MB when off", in GB from 1024 MB.
    static func savings(_ megabytes: Int) -> String {
        if megabytes < 1024 { return String(localized: "Saves about \(megabytes) MB when off") }
        let gigabytes = (Double(megabytes) / 1024).formatted(.number.precision(.fractionLength(0...1)))
        return String(localized: "Saves about \(gigabytes) GB when off")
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
