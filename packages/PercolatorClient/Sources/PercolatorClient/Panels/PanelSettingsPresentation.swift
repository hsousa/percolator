import Foundation
import PercolatorProtocol

/// Settings > Panels (#1429): the rules every app draws the panels list and detail page with. Host Settings lists the
/// host's panels (Bundled, This Mac); a project's settings list its own, then the host's with that project's values (#1516).
/// A project's values are in its config files by panel name (ADR 0058): the person's, then the shared one, then, for a host
/// panel, the host's own.
public enum PanelSettingsPresentation {
    /// Whose panels, and which values of theirs, a page shows.
    public enum Scope: Hashable, Sendable {
        case host
        case project(ProjectID)
        /// The host's and bundled panels as one project uses them: a value it doesn't set is the host's (#1516).
        case hostPanel(in: ProjectID)

        var project: ProjectID? {
            switch self {
            case .host: nil
            case .project(let id), .hostPanel(let id): id
            }
        }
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

    /// Overrides kept for a panel that isn't there anymore, with the settings to remove.
    public struct MissingOverride: Hashable, Sendable, Identifiable {
        public var panel: String
        public var summary: String
        public var fields: [PanelSettingField]
        public var id: String { panel }
    }

    /// One declared prop (#1486, ADR 0055): its value before a tab's own, whether the person set one in this scope, and the
    /// one a reset goes back to, with where that comes from.
    public struct PropRow: Hashable, Sendable, Identifiable {
        public var prop: PanelProp
        public var value: JSONValue
        public var isSet: Bool
        public var inherited: JSONValue
        public var inheritedName: String
        /// The project's value that isn't used until the person approves its file's (ADR 0058), nearest first.
        public var waiting: JSONValue?
        public var id: String { prop.name }
    }

    /// A value set in Settings that runs ignore: its prop is gone or takes something else now.
    public struct UnusedPropValue: Hashable, Sendable, Identifiable {
        public var name: String
        public var value: String
        public var id: String { name }
    }

    /// The host setting key of `panel`'s `field`.
    static func hostKey(_ panel: String, _ field: PanelSettingField) -> String {
        switch field {
        case .refresh: HostSettingKey.panelRefresh(panel)
        case .every: HostSettingKey.panelEvery(panel)
        case .prop(let name): HostSettingKey.panelProp(panel, name)
        }
    }

    /// A layer below the page's own, in force there.
    struct Inherited {
        var name: String
        var settings: PanelSettings
    }

    /// The layers a value unset in `scope` comes from, nearest first; after them, the manifest.
    static func inherited(_ panel: String, by scope: Scope, settings: PanelSettingsValues) -> [Inherited] {
        guard let project = scope.project else { return [] }
        let layers = settings.layers(panel, in: project)
        var below: [Inherited] = []
        if let shared = PanelSettingLayers(shared: layers.shared, sharedApplied: layers.sharedApplied).inForce.first {
            below.append(Inherited(name: "Shared", settings: shared))
        }
        if case .hostPanel = scope { below.append(Inherited(name: "This Mac's", settings: settings.ofHost(panel))) }
        return below
    }

    /// What an unset value follows when no layer sets it: the panel's own `panel.json`, reached through the host for a host panel.
    static func fallbackName(_ scope: Scope) -> String {
        if case .hostPanel = scope { return "This Mac's" }
        return "Default"
    }

    /// `info`'s props to edit, in the daemon's order; empty for a panel without any and from a daemon before 218.
    public static func propRows(_ info: PanelInfo, scope: Scope, settings: PanelSettingsValues) -> [PropRow] {
        let layers = scope.project.map { settings.layers(info.name, in: $0) }
        let own = settings.own(info.name, in: scope).props ?? [:]
        let applied = layers?.userApplied ?? true
        let below = inherited(info.name, by: scope, settings: settings)
        return (info.propFields ?? []).map { prop in
            let name = prop.name
            let next = below.first { $0.settings.props?[name].map(prop.accepts) == true }
            let inherited = prop.value(saved: next?.settings.props?[name])
            let isSet = own[name].map(prop.accepts) ?? false
            var held: [JSONValue?] = []
            if !applied { held.append(own[name]) }
            // The person's own value in force: a shared one waiting behind it changes nothing.
            if let layers, !layers.sharedApplied, !(isSet && applied) { held.append(layers.shared?.props?[name]) }
            return PropRow(
                prop: prop, value: applied ? prop.value(nearest: [own[name], inherited]) : inherited, isSet: isSet,
                inherited: inherited, inheritedName: next?.name ?? fallbackName(scope), waiting: held.compactMap(\.self).first(where: prop.accepts))
        }
    }

    /// The values the page's own layer keeps for `info` that runs ignore, by name; none while its `panel.json` doesn't load
    /// (nothing to judge by).
    public static func unusedPropValues(_ info: PanelInfo, scope: Scope, settings: PanelSettingsValues) -> [UnusedPropValue] {
        guard info.error == nil else { return [] }
        let props = Dictionary((info.propFields ?? []).map { ($0.name, $0) }) { first, _ in first }
        return (settings.own(info.name, in: scope).props ?? [:])
            .filter { PanelProp.isValid(name: $0.key) && props[$0.key]?.accepts($0.value) != true }
            .sorted { $0.key < $1.key }
            .map { UnusedPropValue(name: $0.key, value: PanelProp.text(of: $0.value)) }
    }

    /// The overrides the page's own layer sets for `panel`: the host's, or the person's in a project.
    public static func overrides(_ panel: String, in scope: Scope, settings: PanelSettingsValues) -> (refresh: PanelRefreshMode?, every: Int?) {
        let own = settings.own(panel, in: scope)
        return (own.refresh, own.every)
    }

    /// The refresh `info` has where the page's own layer sets nothing.
    static func inheritedRefresh(_ info: PanelInfo, scope: Scope, settings: PanelSettingsValues) -> (mode: PanelRefreshMode, every: Int?) {
        let below = inherited(info.name, by: scope, settings: settings)
        return (below.lazy.compactMap(\.settings.refresh).first ?? info.refresh?.hidden ?? .backoff,
                below.lazy.compactMap(\.settings.every).first ?? info.refresh?.every)
    }

    /// The list's groups: Bundled then This Mac for the host (a bundled panel a host one replaces stays listed, captioned),
    /// or the project's own followed by `hostPanels`, the host's as that project uses them (#1516): one its own panel replaces
    /// is captioned, not editable. Empty groups are left out.
    public static func groups(_ panels: [PanelInfo], hostPanels: [PanelInfo] = [], scope: Scope, settings: PanelSettingsValues) -> [Group] {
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

    static func row(_ info: PanelInfo, scope: Scope, settings: PanelSettingsValues) -> Row {
        Row(name: info.name, title: title(of: info), symbol: info.symbol, caption: caption(info, scope: scope, settings: settings), scope: scope, info: info)
    }

    /// The manifest's title, else the folder's name.
    public static func title(of info: PanelInfo) -> String {
        guard let title = info.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return info.name }
        return title
    }

    /// One line of state: what's wrong first (doesn't load, waits for approval, last run failed), then what it replaces,
    /// then how it refreshes. A host panel in a project tells no last run: it may be another project's.
    public static func caption(_ info: PanelInfo, scope: Scope, settings: PanelSettingsValues) -> String {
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
        if waits(info.name, scope: scope, settings: settings) { parts.append("Props need trust") }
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

    /// Whether some of the project's prop values for `panel` wait for the person's approval (ADR 0058).
    public static func waits(_ panel: String, scope: Scope, settings: PanelSettingsValues) -> Bool {
        guard let project = scope.project else { return false }
        let layers = settings.layers(panel, in: project)
        return (!layers.userApplied && layers.user?.props?.isEmpty == false) || (!layers.sharedApplied && layers.shared?.props?.isEmpty == false)
    }

    /// What a project sets for a host panel: `1 prop, refresh set here`, the person's and the shared ones together.
    static func projectSummary(_ panel: String, scope: Scope, settings: PanelSettingsValues) -> String {
        guard let project = scope.project else { return "" }
        let layers = settings.layers(panel, in: project)
        let here = (layers.shared ?? PanelSettings()).merging(layers.user ?? PanelSettings())
        let props = (here.props ?? [:]).keys.filter(PanelProp.isValid(name:)).count
        var set: [String] = []
        if props > 0 { set.append(props == 1 ? "1 prop" : "\(props) props") }
        if here.refresh != nil || here.every != nil { set.append("refresh") }
        return set.isEmpty ? "Uses This Mac's settings" : "\(set.joined(separator: ", ")) set here"
    }

    /// The host page's line on the projects a change there may not reach (#1516), nil when no project sets anything for `panel`.
    public static func projectsNote(_ panel: String, projects: [Project]) -> String? {
        let names = projects.filter { $0.settings?.panels?[panel]?.isEmpty == false }.map(\.name)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard !names.isEmpty else { return nil }
        let list = names.formatted(.list(type: .and))
        return names.count == 1 ? "\(list) has its own settings for this panel." : "\(list) have their own settings for this panel."
    }

    /// How the panel refreshes now: the overrides over the manifest's.
    public static func refreshSummary(_ info: PanelInfo, scope: Scope, settings: PanelSettingsValues) -> String {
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

    /// The unset choice's title, naming where it comes from and what it gives.
    public static func defaultModeTitle(_ info: PanelInfo, scope: Scope, settings: PanelSettingsValues) -> String {
        let name = inherited(info.name, by: scope, settings: settings).first { $0.settings.refresh != nil }?.name ?? fallbackName(scope)
        return "\(name) (\(modeTitle(inheritedRefresh(info, scope: scope, settings: settings).mode).lowercased()))"
    }

    public static func defaultIntervalTitle(_ info: PanelInfo, scope: Scope, settings: PanelSettingsValues) -> String {
        let name = inherited(info.name, by: scope, settings: settings).first { $0.settings.every != nil }?.name ?? fallbackName(scope)
        let every = inheritedRefresh(info, scope: scope, settings: settings).every
        return "\(name) (\(every.map { "every \(interval($0))" } ?? "none"))"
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

    /// The page's own overrides for panels that aren't there anymore (removed or renamed), so they can be removed. `present`:
    /// every panel of the scope, for a project the host's too; a value only the shared file sets isn't the person's to remove here.
    public static func missingOverrides(_ present: [PanelInfo], scope: Scope, settings: PanelSettingsValues) -> [MissingOverride] {
        let names = settings.ownPanels(in: scope).subtracting(present.map(\.name))
        return names.sorted().compactMap { name in
            let own = settings.own(name, in: scope)
            let props = (own.props ?? [:]).keys.filter(PanelProp.isValid(name:)).sorted()
            var summary: [String] = []
            var fields: [PanelSettingField] = []
            if let mode = own.refresh {
                summary.append(modeTitle(mode))
                fields.append(.refresh)
            }
            if let seconds = own.every {
                summary.append("every \(interval(seconds))")
                fields.append(.every)
            }
            if !props.isEmpty {
                summary.append(props.count == 1 ? "1 prop" : "\(props.count) props")
                fields += props.map { .prop($0) }
            }
            guard !fields.isEmpty else { return nil }
            let text = summary.joined(separator: ", ")
            return MissingOverride(panel: name, summary: text.prefix(1).uppercased() + text.dropFirst(), fields: fields)
        }
    }
}
