import Foundation
import PercolatorProtocol

/// Settings > Panels (#1429): the rules every app draws the panels list and detail page with. Host Settings lists the
/// host's panels (Bundled, This Mac); a project's settings list its own. Overrides are host settings: host and bundled
/// panels' under `panels.refresh|every|props.<name>`, a project's own under `panels.project.<id>.…`, never mixed.
public enum PanelSettingsPresentation {
    /// Whose panels a page lists.
    public enum Scope: Hashable, Sendable {
        case host
        case project(ProjectID)
    }

    public struct Group: Hashable, Sendable, Identifiable {
        public enum Kind: String, Hashable, Sendable { case bundled, host, project }
        public var kind: Kind
        public var rows: [Row]
        public var id: Kind { kind }

        public var title: String {
            switch kind {
            case .bundled: "Bundled"
            case .host: "This Mac"
            case .project: "This project"
            }
        }
    }

    public struct Row: Hashable, Sendable, Identifiable {
        public var name: String
        public var title: String
        public var symbol: String?
        public var caption: String
        /// The panel this row opens; nil for a bundled panel a host one replaces (shown, not editable).
        public var info: PanelInfo?
        public var id: String { name }
    }

    /// Overrides kept for a panel that isn't there anymore, with the keys that remove them.
    public struct MissingOverride: Hashable, Sendable, Identifiable {
        public var panel: String
        public var summary: String
        public var keys: [String]
        public var id: String { panel }
    }

    /// One declared prop (#1486, ADR 0055): its value before a tab's own, and whether that one was set in Settings.
    public struct PropRow: Hashable, Sendable, Identifiable {
        public var prop: PanelProp
        public var value: JSONValue
        public var isSet: Bool
        public var id: String { prop.name }
    }

    /// A value set in Settings that runs ignore: its prop is gone or takes something else now.
    public struct UnusedPropValue: Hashable, Sendable, Identifiable {
        public var name: String
        public var value: String
        public var id: String { name }
    }

    /// The host setting keys of `panel`'s overrides in `scope`.
    public static func refreshKey(_ panel: String, in scope: Scope) -> String {
        switch scope {
        case .host: HostSettingKey.panelRefresh(panel)
        case .project(let project): HostSettingKey.projectPanel(project, .refresh, panel)
        }
    }

    public static func everyKey(_ panel: String, in scope: Scope) -> String {
        switch scope {
        case .host: HostSettingKey.panelEvery(panel)
        case .project(let project): HostSettingKey.projectPanel(project, .every, panel)
        }
    }

    public static func propKey(_ panel: String, _ prop: String, in scope: Scope) -> String {
        switch scope {
        case .host: HostSettingKey.panelProp(panel, prop)
        case .project(let project): HostSettingKey.projectPanelProp(project, panel, prop)
        }
    }

    /// The prop values set in `scope`, by panel then prop.
    static func savedProps(in scope: Scope, settings: HostSettings?) -> [String: [String: JSONValue]] {
        switch scope {
        case .host: settings?.panelProps ?? [:]
        case .project(let project): settings?.projectPanels?[project.local]?.props ?? [:]
        }
    }

    /// `info`'s props to edit, in the daemon's order; empty for a panel without any and from a daemon before 218.
    public static func propRows(_ info: PanelInfo, scope: Scope, settings: HostSettings?) -> [PropRow] {
        let saved = savedProps(in: scope, settings: settings)[info.name] ?? [:]
        return (info.propFields ?? []).map { prop in
            PropRow(prop: prop, value: prop.value(saved: saved[prop.name]), isSet: saved[prop.name].map(prop.accepts) ?? false)
        }
    }

    /// The values kept for `info` that runs ignore, by name; none while its `panel.json` doesn't load (nothing to judge by).
    public static func unusedPropValues(_ info: PanelInfo, scope: Scope, settings: HostSettings?) -> [UnusedPropValue] {
        guard info.error == nil else { return [] }
        let props = Dictionary((info.propFields ?? []).map { ($0.name, $0) }) { first, _ in first }
        return (savedProps(in: scope, settings: settings)[info.name] ?? [:])
            .filter { PanelProp.isValid(name: $0.key) && props[$0.key]?.accepts($0.value) != true }
            .sorted { $0.key < $1.key }
            .map { UnusedPropValue(name: $0.key, value: PanelProp.text(of: $0.value)) }
    }

    /// The overrides set for `panel` in `scope`.
    public static func overrides(_ panel: String, in scope: Scope, settings: HostSettings?) -> (refresh: PanelRefreshMode?, every: Int?) {
        switch scope {
        case .host: (settings?.panelRefresh?[panel], settings?.panelEvery?[panel])
        case .project(let project):
            (settings?.projectPanels?[project.local]?.refresh?[panel], settings?.projectPanels?[project.local]?.every?[panel])
        }
    }

    /// The list's groups: Bundled then This Mac for the host (a bundled panel a host one replaces stays listed, captioned),
    /// or the project's own. Empty groups are left out.
    public static func groups(_ panels: [PanelInfo], scope: Scope, settings: HostSettings?) -> [Group] {
        let sorted = panels.sorted { $0.name < $1.name }
        switch scope {
        case .project:
            let rows = sorted.map { row($0, scope: scope, settings: settings) }
            return rows.isEmpty ? [] : [Group(kind: .project, rows: rows)]
        case .host:
            var bundled: [Row] = []
            var mine: [Row] = []
            for info in sorted {
                if info.source == .bundled {
                    bundled.append(row(info, scope: scope, settings: settings))
                } else {
                    mine.append(row(info, scope: scope, settings: settings))
                    if info.shadows == .bundled {
                        bundled.append(Row(name: info.name, title: info.name, symbol: nil, caption: "Replaced by This Mac's", info: nil))
                    }
                }
            }
            return [Group(kind: .bundled, rows: bundled.sorted { $0.name < $1.name }), Group(kind: .host, rows: mine)].filter { !$0.rows.isEmpty }
        }
    }

    static func row(_ info: PanelInfo, scope: Scope, settings: HostSettings?) -> Row {
        Row(name: info.name, title: title(of: info), symbol: info.symbol, caption: caption(info, scope: scope, settings: settings), info: info)
    }

    /// The manifest's title, else the folder's name.
    public static func title(of info: PanelInfo) -> String {
        guard let title = info.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return info.name }
        return title
    }

    /// One line of state: what's wrong first (doesn't load, waits for approval, last run failed), then what it replaces,
    /// then how it refreshes.
    public static func caption(_ info: PanelInfo, scope: Scope, settings: HostSettings?) -> String {
        var parts: [String] = []
        if info.error != nil {
            parts.append("Doesn't load")
        } else if info.needsApproval {
            parts.append(info.approval?.changed == true ? "Changed: needs approval" : "Needs approval")
        } else if info.lastRun?.error != nil {
            parts.append("Last run failed")
        }
        if let shadows = info.shadows, info.source != .bundled {
            parts.append(shadows == .bundled ? "Replaces the bundled one" : "Replaces This Mac's")
        }
        if info.error == nil { parts.append(refreshSummary(info, scope: scope, settings: settings)) }
        return parts.joined(separator: " · ")
    }

    /// How the panel refreshes now: the overrides over the manifest's.
    public static func refreshSummary(_ info: PanelInfo, scope: Scope, settings: HostSettings?) -> String {
        let set = overrides(info.name, in: scope, settings: settings)
        let mode = set.refresh ?? info.refresh?.hidden ?? .backoff
        guard let every = set.every ?? info.refresh?.every else { return "No background refresh" }
        if mode == .paused { return "Every \(interval(every)) while shown" }
        return "Every \(interval(every))"
    }

    /// `30 s`, `5 min`, `1 h`, `1 h 30 min`.
    public static func interval(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds) s" }
        if seconds < 3600 { return seconds % 60 == 0 ? "\(seconds / 60) min" : "\(seconds / 60) min \(seconds % 60) s" }
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        return minutes == 0 ? "\(hours) h" : "\(hours) h \(minutes) min"
    }

    /// The interval picker's choices: the presets plus the value set now when it isn't one.
    public static let intervalPresets = [30, 60, 300, 900, 1800, 3600]

    public static func intervalChoices(current: Int?) -> [Int] {
        guard let current, !intervalPresets.contains(current) else { return intervalPresets }
        return (intervalPresets + [current]).sorted()
    }

    /// The refresh picker's words for each mode while hidden.
    public static func modeTitle(_ mode: PanelRefreshMode) -> String {
        switch mode {
        case .backoff: "Slow down while hidden"
        case .always: "Keep refreshing while hidden"
        case .paused: "Pause while hidden"
        }
    }

    /// The default choice's title, naming what the manifest asks for.
    public static func defaultModeTitle(_ info: PanelInfo) -> String {
        "Default (\(modeTitle(info.refresh?.hidden ?? .backoff).lowercased()))"
    }

    public static func defaultIntervalTitle(_ info: PanelInfo) -> String {
        info.refresh?.every.map { "Default (every \(interval($0)))" } ?? "Default (none)"
    }

    /// The last run in a line: when, how long, how it went.
    public static func lastRunSummary(_ run: PanelLastRun?, now: Date = Date()) -> String {
        guard let run else { return "Hasn't run since Percolator started" }
        let when = RelativeDateTimeFormatter().localizedString(for: run.at, relativeTo: now)
        let took = run.milliseconds.map { $0 < 1000 ? " in \($0) ms" : String(format: " in %.1f s", Double($0) / 1000) } ?? ""
        if let error = run.error {
            let code = error.exitCode.map { " (exit \($0))" } ?? ""
            return "Failed \(when)\(took)\(code)"
        }
        return "Ran \(when)\(took)"
    }

    /// The output sheet's text: the program's standard error, else the failure's message.
    public static func output(of run: PanelLastRun) -> String {
        let stderr = (run.stderr ?? run.error?.stderr)?.trimmingCharacters(in: .newlines) ?? ""
        if !stderr.isEmpty { return stderr }
        return run.error?.message ?? "The panel printed nothing to standard error."
    }

    public static func hasOutput(_ run: PanelLastRun?) -> Bool {
        guard let run else { return false }
        return run.stderr?.isEmpty == false || run.error != nil
    }

    /// Overrides in `scope` for panels the list doesn't have (removed or renamed), so they can be removed.
    public static func missingOverrides(_ panels: [PanelInfo], scope: Scope, settings: HostSettings?) -> [MissingOverride] {
        let present = Set(panels.map(\.name))
        let refresh: [String: PanelRefreshMode]
        let every: [String: Int]
        switch scope {
        case .host:
            refresh = settings?.panelRefresh ?? [:]
            every = settings?.panelEvery ?? [:]
        case .project(let project):
            refresh = settings?.projectPanels?[project.local]?.refresh ?? [:]
            every = settings?.projectPanels?[project.local]?.every ?? [:]
        }
        let props = savedProps(in: scope, settings: settings).mapValues { $0.keys.filter(PanelProp.isValid(name:)).sorted() }.filter { !$0.value.isEmpty }
        let names = Set(refresh.keys).union(every.keys).union(props.keys).subtracting(present)
        return names.sorted().map { name in
            var summary: [String] = []
            var keys: [String] = []
            if let mode = refresh[name] {
                summary.append(modeTitle(mode))
                keys.append(refreshKey(name, in: scope))
            }
            if let seconds = every[name] {
                summary.append("every \(interval(seconds))")
                keys.append(everyKey(name, in: scope))
            }
            if let set = props[name] {
                summary.append(set.count == 1 ? "1 prop" : "\(set.count) props")
                keys += set.map { propKey(name, $0, in: scope) }
            }
            let text = summary.joined(separator: ", ")
            return MissingOverride(panel: name, summary: text.prefix(1).uppercased() + text.dropFirst(), keys: keys)
        }
    }
}
