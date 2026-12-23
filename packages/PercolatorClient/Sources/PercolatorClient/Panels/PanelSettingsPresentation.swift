import Foundation
import PercolatorProtocol

/// Settings > Panels (#1429): the rules every app draws the panels list and detail page with. Host Settings lists the
/// host's panels (Bundled, This Mac); a project's settings list its own, then the host's with that project's values (#1516).
/// Overrides are host settings: host and bundled panels' under `panels.refresh|every|props.<name>` and, for one project,
/// `panels.project.<id>.host.…`; a project's own under `panels.project.<id>.…`, never mixed.
public enum PanelSettingsPresentation {
    /// Whose panels, and which values of theirs, a page shows.
    public enum Scope: Hashable, Sendable {
        case host
        case project(ProjectID)
        /// The host's and bundled panels as one project uses them: a value it doesn't set is the host's (#1516).
        case hostPanel(in: ProjectID)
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
        /// Whose page the row opens.
        public var scope: Scope
        /// The panel this row opens; nil for a bundled panel a host one replaces (shown, not editable).
        public var info: PanelInfo?
        public var id: String { name }
    }

    /// Overrides kept for a panel that isn't there anymore, with the keys that remove them.
    public struct MissingOverride: Hashable, Sendable, Identifiable {
        public var panel: String
        public var summary: String
        public var keys: [String]
        /// Whether it was the host's: a project page lists its own panels' and the host panels' (#1516).
        public var scope: Scope
        /// A settable name has no dot, so a host panel's id is never a project panel's.
        public var id: String {
            if case .hostPanel = scope { return "host.\(panel)" }
            return panel
        }
    }

    /// One declared prop (#1486, ADR 0055): its value before a tab's own, whether that one was set in this scope, and the
    /// one a reset goes back to.
    public struct PropRow: Hashable, Sendable, Identifiable {
        public var prop: PanelProp
        public var value: JSONValue
        public var isSet: Bool
        public var inherited: JSONValue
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
        case .hostPanel(let project): HostSettingKey.projectHostPanel(project, .refresh, panel)
        }
    }

    public static func everyKey(_ panel: String, in scope: Scope) -> String {
        switch scope {
        case .host: HostSettingKey.panelEvery(panel)
        case .project(let project): HostSettingKey.projectPanel(project, .every, panel)
        case .hostPanel(let project): HostSettingKey.projectHostPanel(project, .every, panel)
        }
    }

    public static func propKey(_ panel: String, _ prop: String, in scope: Scope) -> String {
        switch scope {
        case .host: HostSettingKey.panelProp(panel, prop)
        case .project(let project): HostSettingKey.projectPanelProp(project, panel, prop)
        case .hostPanel(let project): HostSettingKey.projectHostPanelProp(project, panel, prop)
        }
    }

    /// The prop values set in `scope`, by panel then prop.
    static func savedProps(in scope: Scope, settings: HostSettings?) -> [String: [String: JSONValue]] {
        switch scope {
        case .host: settings?.panelProps ?? [:]
        case .project(let project): settings?.projectPanels?[project.local]?.props ?? [:]
        case .hostPanel(let project): settings?.projectPanels?[project.local]?.host?.props ?? [:]
        }
    }

    /// The scope a value unset in `scope` comes from, nil when that is the manifest.
    static func inherited(by scope: Scope) -> Scope? {
        if case .hostPanel = scope { return .host }
        return nil
    }

    /// `info`'s props to edit, in the daemon's order; empty for a panel without any and from a daemon before 218.
    public static func propRows(_ info: PanelInfo, scope: Scope, settings: HostSettings?) -> [PropRow] {
        let saved = savedProps(in: scope, settings: settings)[info.name] ?? [:]
        let above = inherited(by: scope).flatMap { savedProps(in: $0, settings: settings)[info.name] } ?? [:]
        return (info.propFields ?? []).map { prop in
            PropRow(
                prop: prop, value: prop.value(nearest: [saved[prop.name], above[prop.name]]), isSet: saved[prop.name].map(prop.accepts) ?? false,
                inherited: prop.value(saved: above[prop.name]))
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
        case .hostPanel(let project):
            (settings?.projectPanels?[project.local]?.host?.refresh?[panel], settings?.projectPanels?[project.local]?.host?.every?[panel])
        }
    }

    /// The refresh `info` has where nothing is set in `scope`: its manifest's, under the host's overrides for a
    /// host panel in a project.
    static func inheritedRefresh(_ info: PanelInfo, scope: Scope, settings: HostSettings?) -> (mode: PanelRefreshMode, every: Int?) {
        let above = inherited(by: scope).map { overrides(info.name, in: $0, settings: settings) }
        return (above?.refresh ?? info.refresh?.hidden ?? .backoff, above?.every ?? info.refresh?.every)
    }

    /// The list's groups: Bundled then This Mac for the host (a bundled panel a host one replaces stays listed, captioned),
    /// or the project's own followed by `hostPanels`, the host's as that project uses them (#1516): one its own panel replaces
    /// is captioned, not editable. Empty groups are left out.
    public static func groups(_ panels: [PanelInfo], hostPanels: [PanelInfo] = [], scope: Scope, settings: HostSettings?) -> [Group] {
        let sorted = panels.sorted { $0.name < $1.name }
        switch scope {
        case .project(let project):
            let own = Group(kind: .project, rows: sorted.map { row($0, scope: scope, settings: settings) })
            let names = Set(panels.map(\.name))
            let host = groups(hostPanels, scope: .hostPanel(in: project), settings: settings).reversed().map { group in
                var group = group
                group.rows = group.rows.map { row in
                    guard row.info != nil, names.contains(row.name) else { return row }
                    var replaced = row
                    replaced.caption = "Replaced by this project's"
                    replaced.info = nil
                    return replaced
                }
                return group
            }
            return ([own] + host).filter { !$0.rows.isEmpty }
        case .host, .hostPanel:
            var bundled: [Row] = []
            var mine: [Row] = []
            for info in sorted {
                if info.source == .bundled {
                    bundled.append(row(info, scope: scope, settings: settings))
                } else {
                    mine.append(row(info, scope: scope, settings: settings))
                    if info.shadows == .bundled {
                        bundled.append(Row(name: info.name, title: info.name, symbol: nil, caption: "Replaced by This Mac's", scope: scope, info: nil))
                    }
                }
            }
            return [Group(kind: .bundled, rows: bundled.sorted { $0.name < $1.name }), Group(kind: .host, rows: mine)].filter { !$0.rows.isEmpty }
        }
    }

    static func row(_ info: PanelInfo, scope: Scope, settings: HostSettings?) -> Row {
        Row(name: info.name, title: title(of: info), symbol: info.symbol, caption: caption(info, scope: scope, settings: settings), scope: scope, info: info)
    }

    /// The manifest's title, else the folder's name.
    public static func title(of info: PanelInfo) -> String {
        guard let title = info.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return info.name }
        return title
    }

    /// One line of state: what's wrong first (doesn't load, waits for approval, last run failed), then what it replaces,
    /// then how it refreshes. A host panel in a project tells no last run: it may be another project's.
    public static func caption(_ info: PanelInfo, scope: Scope, settings: HostSettings?) -> String {
        var parts: [String] = []
        let inProject = if case .hostPanel = scope { true } else { false }
        if info.error != nil {
            parts.append("Doesn't load")
        } else if info.needsApproval {
            parts.append(info.approval?.changed == true ? "Changed: needs approval" : "Needs approval")
        } else if !inProject, info.lastRun?.error != nil {
            parts.append("Last run failed")
        }
        if let shadows = info.shadows, info.source != .bundled {
            parts.append(shadows == .bundled ? "Replaces the bundled one" : "Replaces This Mac's")
        }
        if !inProject, info.customization == .outdated { parts.append(outdatedTitle) }
        if inProject {
            parts.append(projectSummary(info.name, scope: scope, settings: settings))
        } else if info.error == nil {
            parts.append(refreshSummary(info, scope: scope, settings: settings))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Customize (#1430)

    /// A customized panel whose bundled one changed since: its row, page and tab menu say so.
    public static let outdatedTitle = "Bundled version updated"

    /// What a panel's page and tab menu offer for how it stands to the bundled one.
    public enum BundledAction: Hashable, Sendable { case customize, compare, reset }

    public static func bundledActions(_ customization: PanelCustomization?) -> [BundledAction] {
        switch customization {
        case nil: []
        case .bundled: [.customize]
        case .replaced, .customized: [.reset]
        case .outdated: [.compare, .reset]
        }
    }

    /// The page's words below those actions: what they do, before the click.
    public static func bundledNote(_ customization: PanelCustomization) -> String {
        switch customization {
        case .bundled: "Customize makes a copy in your panels folder that you can edit. Percolator then uses your copy instead of the bundled panel, until you reset it."
        case .replaced: "This panel replaces the bundled one of the same name."
        case .customized: "This is your copy of the bundled panel. Edit the files in its folder to change it."
        case .outdated: "The bundled panel changed since you customized it. Your copy stays as it is."
        }
    }

    public static func resetTitle(_ panel: String) -> String { "Reset \u{201C}\(panel)\u{201D} to the bundled panel?" }
    public static let resetMessage = "Your copy moves to the Trash on the Mac it is on. Its settings stay."

    /// What a project sets for a host panel: `1 prop, refresh set here`.
    static func projectSummary(_ panel: String, scope: Scope, settings: HostSettings?) -> String {
        let props = (savedProps(in: scope, settings: settings)[panel] ?? [:]).keys.filter(PanelProp.isValid(name:)).count
        let refresh = overrides(panel, in: scope, settings: settings)
        var set: [String] = []
        if props > 0 { set.append(props == 1 ? "1 prop" : "\(props) props") }
        if refresh.refresh != nil || refresh.every != nil { set.append("refresh") }
        return set.isEmpty ? "Uses This Mac's settings" : "\(set.joined(separator: ", ")) set here"
    }

    /// The host page's line on the projects a change there may not reach (#1516), nil when no project sets anything for `panel`.
    public static func projectsNote(_ panel: String, projects: [Project], settings: HostSettings?) -> String? {
        let names = projects.filter { project in
            guard let host = settings?.projectPanels?[project.id.local]?.host else { return false }
            return host.refresh?[panel] != nil || host.every?[panel] != nil || host.props?[panel]?.isEmpty == false
        }.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard !names.isEmpty else { return nil }
        let list = names.formatted(.list(type: .and))
        return names.count == 1 ? "\(list) has its own settings for this panel." : "\(list) have their own settings for this panel."
    }

    /// How the panel refreshes now: the overrides over the manifest's.
    public static func refreshSummary(_ info: PanelInfo, scope: Scope, settings: HostSettings?) -> String {
        let set = overrides(info.name, in: scope, settings: settings)
        let above = inheritedRefresh(info, scope: scope, settings: settings)
        let mode = set.refresh ?? above.mode
        guard let every = set.every ?? above.every else { return "No background refresh" }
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

    /// The unset choice's title, naming what it gives: what the manifest asks for, or the host's for a host panel in a project.
    public static func defaultModeTitle(_ info: PanelInfo, scope: Scope, settings: HostSettings?) -> String {
        "\(inheritedName(scope)) (\(modeTitle(inheritedRefresh(info, scope: scope, settings: settings).mode).lowercased()))"
    }

    public static func defaultIntervalTitle(_ info: PanelInfo, scope: Scope, settings: HostSettings?) -> String {
        let every = inheritedRefresh(info, scope: scope, settings: settings).every
        return "\(inheritedName(scope)) (\(every.map { "every \(interval($0))" } ?? "none"))"
    }

    /// What an unset value follows: `Default` (the panel's own) or `This Mac's`.
    public static func inheritedName(_ scope: Scope) -> String { inherited(by: scope) == nil ? "Default" : "This Mac's" }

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
        case .hostPanel(let project):
            refresh = settings?.projectPanels?[project.local]?.host?.refresh ?? [:]
            every = settings?.projectPanels?[project.local]?.host?.every ?? [:]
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
            return MissingOverride(panel: name, summary: text.prefix(1).uppercased() + text.dropFirst(), keys: keys, scope: scope)
        }
    }
}
