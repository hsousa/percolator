import Foundation
import PercolatorClient
import PercolatorProtocol

/// A built-in tab Open… offers (#1428); each host lists the ones it opens (`PaletteSource.openKinds`).
public enum PaletteOpenKind: String, CaseIterable, Hashable, Sendable {
    case terminal, diff, files, browser, simulator, tasks

    public var title: String {
        switch self {
        case .terminal: paletteText("Terminal")
        case .diff: paletteText("Diff")
        case .files: paletteText("Files")
        case .browser: paletteText("Browser")
        case .simulator: paletteText("Simulator")
        case .tasks: paletteText("Background Tasks")
        }
    }

    public var symbol: String {
        switch self {
        case .terminal: "apple.terminal"
        case .diff: "plusminus"
        case .files: "folder"
        case .browser: "globe"
        case .simulator: "iphone"
        case .tasks: "list.bullet.rectangle"
        }
    }

    /// iOS's New Tab kind, for the kinds it has.
    public var newTabKind: NewTabKind? { NewTabKind(rawValue: rawValue) }
}

/// The palette's Open… (#1428): everything the window's session can open, New Agent (#1454), the host's built-in tabs, its
/// panels, with a destination chip (Auto / Main / Side / Bottom, ⇥ cycles the last three). A panel with props its `panel.json`
/// asks for (`ask`, #1486) shows them on a form first.
/// Panels load once per palette (`prepare`); one whose `panel.json` doesn't parse isn't offered.
@MainActor public final class OpenPalettePlugin: PalettePlugin {
    public static let section = PaletteSection(id: "open", title: paletteText("Open"), order: 25)
    public static let scope = PaletteScope(id: "open", title: paletteText("Open…"), sections: ["open"], cyclesDestination: true)

    public let id = "open"
    public let sections = [OpenPalettePlugin.section]
    public let scopes = [OpenPalettePlugin.scope]
    private let source: any PaletteSource
    private let actions: any PaletteActions
    /// The window session's panels, once loaded.
    private(set) var panels: [PanelInfo] = []

    public init(source: any PaletteSource, actions: any PaletteActions) {
        self.source = source
        self.actions = actions
    }

    public func prepare(in context: PaletteContext) async -> Bool {
        guard let session = context.session, let listed = await source.panels(in: session, on: context.windowHost) else { return false }
        let offered = listed.filter { $0.error == nil }
        guard offered != panels else { return false }
        panels = offered
        return true
    }

    /// Inside Open…: every tab and panel. At the root (a typed query; the empty state lists none) Open… itself, which
    /// narrows to the scope, then every tab and panel opening in Auto (#1484).
    public func items(in context: PaletteContext) -> [PaletteItem] {
        guard context.session != nil else { return [] }
        guard context.scope == Self.scope.id else {
            var root = context
            root.destination = .auto
            return [entry] + openable(in: root)
        }
        return openable(in: context)
    }

    /// A recent pick from inside Open… comes back at the root (opening in Auto there).
    public func recentItems(in context: PaletteContext) -> [PaletteItem] {
        context.session == nil ? [] : openable(in: context)
    }

    private var entry: PaletteItem {
        PaletteItem(
            id: "open:scope", title: paletteText("Open…"), subtitle: paletteText("A tab or panel, where you choose"),
            symbol: "plus.square.on.square", section: Self.section.id, keywords: ["new tab", "panel", "tab"],
            actions: [PaletteAction(id: "enter", title: paletteText("Choose"), effect: .enterScope(Self.scope.id))])
    }

    private func openable(in context: PaletteContext) -> [PaletteItem] {
        guard let session = context.session else { return [] }
        let host = context.windowHost, destination = context.destination, actions = actions, source = source
        let kinds = source.openKinds(in: session, on: host).map { kind in
            PaletteItem(
                id: "open:\(host.rawValue):kind:\(kind.rawValue)", title: kind.title, symbol: kind.symbol, section: Self.section.id,
                actions: Self.actions(
                    from: destination, symbol: kind.symbol,
                    landing: { region in source.openSession(session, on: host).flatMap { Self.landing(of: kind, named: region, in: $0, on: host, source: source) } },
                    effect: { region in .run { actions.open(kind, region: region, in: session, on: host) } }))
        }
        return newAgent(session: session, host: host, destination: destination) + kinds
            + panels.map { panelItem($0, session: session, host: host, destination: destination) } + setUpProject(of: session, in: context)
    }

    /// Set Up Project… (#1383), of the project the window shows: last, as it opens where chats do and asks for no place.
    private func setUpProject(of session: SessionID, in context: PaletteContext) -> [PaletteItem] {
        let host = context.windowHost
        let id = context.project ?? source.sessions(on: host).first { $0.id == session }?.projectID
        guard let project = source.projects(on: host).first(where: { id == nil ? $0.workspaceSessionID == session : $0.id == id }),
              actions.canSetUp(project, on: host) else { return [] }
        return [PaletteItem(
            id: "open:\(host.rawValue):set-up", title: paletteText("Set Up Project…"), subtitle: project.name, symbol: "wand.and.stars",
            section: Self.section.id, keywords: ["setup", "worktree", "dependencies", "configure"],
            actions: [ProjectsPalettePlugin.setUpAction(of: project.id, on: host, actions: actions)])]
    }

    /// Where `kind`'s tab lands, as the openers place it: an open one-per-session tab stays where it is, whatever is named.
    private static func landing(
        of kind: PaletteOpenKind, named: LayoutRegion?, in session: Session, on host: HostRef, source: any PaletteSource
    ) -> LayoutRegion? {
        let layout = session.effectiveLayout
        let surface = kind == .tasks ? source.tasksAgent(in: session.id, on: host).map(Surface.tasks) : kind.newTabKind?.surface
        if let surface { return layout.openingRegion(for: surface, named: named) }
        return named ?? kind.newTabKind?.openingRegion(in: layout)
    }

    /// Where `panel`'s tab lands: its open tab without props (`panel.open` shows that one), else a new tab's place. One that
    /// asks for props counts as new: they aren't typed yet.
    private static func landing(of panel: PanelInfo, named: LayoutRegion?, in session: Session) -> LayoutRegion {
        let isAsked = !OpenPanelProps.asked(panel).isEmpty
        let open = isAsked ? nil : session.panelTabs?.first { $0.panel == panel.name && $0.props == nil }
        return session.effectiveLayout.openingRegion(for: .panel(open?.id ?? PanelTabID(host: session.id.host)), named: named)
    }

    /// New Agent's composer; its agents are never listed here, open (a tab to click) or closed (⇧⌘T, history search).
    private func newAgent(session: SessionID, host: HostRef, destination: PaletteDestination) -> [PaletteItem] {
        guard actions.capabilities.contains(.agents) else { return [] }
        let actions = actions
        return [PaletteItem(
            id: "open:\(host.rawValue):agent", title: paletteText("New Agent"), symbol: "sparkles", section: Self.section.id,
            keywords: ["chat", "conversation"],
            actions: Self.actions(
                from: destination, symbol: "sparkles", landing: { $0 ?? .main },
                effect: { region in .pushPage { actions.newAgent(in: session, region: region, on: host) } }))]
    }

    /// ↵ opens at the chip's destination; ⌘K also lists each other place (Main, Side, Bottom).
    static func actions(
        from destination: PaletteDestination, symbol: String?, landing: @escaping @MainActor @Sendable (LayoutRegion?) -> LayoutRegion?,
        effect: (LayoutRegion?) -> PaletteEffect
    ) -> [PaletteAction] {
        let others = PaletteDestination.allCases.filter { $0 != .auto && $0 != destination }
        return ([destination] + others).map { place in
            PaletteAction(
                id: place == destination ? "open" : "open-\(place.rawValue)", title: place.openTitle, symbol: symbol,
                effect: effect(place.region), landing: { landing(place.region) })
        }
    }

    private func panelItem(_ panel: PanelInfo, session: SessionID, host: HostRef, destination: PaletteDestination) -> PaletteItem {
        let actions = actions, source = source, name = panel.name
        let symbol = panel.symbol ?? "square.grid.2x2"
        return PaletteItem(
            id: "open:\(host.rawValue):panel:\(name)", title: panel.title ?? name,
            subtitle: panel.needsApproval ? paletteText("Panel · Needs approval") : paletteText("Panel"), symbol: symbol,
            section: Self.section.id, keywords: [name],
            actions: Self.actions(
                from: destination, symbol: symbol, landing: { region in source.openSession(session, on: host).map { Self.landing(of: panel, named: region, in: $0) } },
                effect: { region in Self.panelEffect(panel, region: region, session: session, host: host, actions: actions) }))
    }

    /// The panel's asked props on a form first, else opened at once.
    private static func panelEffect(
        _ panel: PanelInfo, region: LayoutRegion?, session: SessionID, host: HostRef, actions: any PaletteActions
    ) -> PaletteEffect {
        let name = panel.name
        let asked = OpenPanelProps.asked(panel)
        if !asked.isEmpty {
            return .push(PalettePage(
                id: "open-panel:\(name)", title: panel.title ?? name,
                content: .form(OpenPanelProps.form(asked, values: panel.props ?? [:]) { values in
                    await actions.openPanel(name, props: values, region: region, in: session, on: host)
                })))
        }
        return .run {
            Task { @MainActor in
                if let error = await actions.openPanel(name, props: nil, region: region, in: session, on: host) { actions.showError(error) }
            }
        }
    }
}

extension PaletteDestination {
    /// A row action's title: Open, or Open in Main / Side / Bottom.
    public var openTitle: String {
        switch self {
        case .auto: paletteText("Open")
        case .main: paletteText("Open in Main")
        case .side: paletteText("Open in Side")
        case .bottom: paletteText("Open in Bottom")
        }
    }
}

/// A panel's asked props as Open…'s form (#1428, #1486): one field per prop, edited as its kind, holding the value in
/// force (Settings' or the default). The tab keeps every asked prop; the others stay silent.
public enum OpenPanelProps {
    /// The props to ask for. A daemon before 218 says no `propFields`: every prop, as text.
    public static func asked(_ panel: PanelInfo) -> [PanelProp] {
        if let fields = panel.propFields { return fields.filter(\.ask) }
        return (panel.props ?? [:]).sorted { $0.key < $1.key }.map { PanelProp(name: $0.key, defaultValue: $0.value, ask: true) }
    }

    public static func form(
        _ props: [PanelProp], values: [String: JSONValue], open: @escaping @MainActor @Sendable ([String: JSONValue]) async -> String?
    ) -> PaletteForm {
        let fields = props.map { prop in
            PaletteFormField(
                id: prop.name, label: prop.title, initial: PanelProp.text(of: values[prop.name] ?? prop.defaultValue), kind: kind(of: prop),
                help: prop.help, isExact: true)
        }
        return PaletteForm(fields: fields, submitTitle: paletteText("Open"), validate: { typed in
            let problems = props.reduce(into: [String: String]()) { problems, prop in
                if prop.parse(typed[prop.name] ?? "") == nil { problems[prop.name] = PanelPropText.problem(prop) }
            }
            return PaletteFormValidation(problems: problems, canSubmit: problems.isEmpty)
        }, submit: { typed in
            await open(Self.values(typed.values, of: props, shown: values))
        })
    }

    private static func kind(of prop: PanelProp) -> PaletteFormField.Kind {
        switch prop.kind {
        case .text: .text
        case .textarea: .textarea
        case .toggle: .toggle
        case .picker: .menu((prop.options ?? []).map { PaletteFormField.Option(id: $0.value, title: $0.title) })
        }
    }

    /// The typed `values` as the props a tab keeps; a field left as `shown` keeps that value exactly.
    static func values(_ values: [String: String], of props: [PanelProp], shown: [String: JSONValue]) -> [String: JSONValue] {
        props.reduce(into: [:]) { result, prop in
            let before = shown[prop.name] ?? prop.defaultValue
            let typed = values[prop.name] ?? PanelProp.text(of: before)
            result[prop.name] = typed == PanelProp.text(of: before) ? before : prop.parse(typed)
        }
    }
}
