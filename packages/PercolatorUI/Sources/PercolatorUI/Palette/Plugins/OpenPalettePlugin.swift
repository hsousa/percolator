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

/// The palette's Open… (#1428): everything the window's session can open, the host's built-in tabs then its panels, with
/// a destination chip (Auto / Tab / Side / Bottom, ⇥ cycles it). A panel declaring props asks for them on a form first.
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
        let host = context.windowHost, destination = context.destination, actions = actions
        let kinds = source.openKinds(in: session, on: host).map { kind in
            PaletteItem(
                id: "open:\(host.rawValue):kind:\(kind.rawValue)", title: kind.title, symbol: kind.symbol, section: Self.section.id,
                actions: Self.actions(from: destination, symbol: kind.symbol) { region in
                    .run { actions.open(kind, region: region, in: session, on: host) }
                })
        }
        return kinds + panels.map { panelItem($0, session: session, host: host, destination: destination) }
    }

    /// ↵ opens at the chip's destination; ⌘K also lists each other place (Tab, Side, Bottom).
    static func actions(
        from destination: PaletteDestination, symbol: String?, effect: (LayoutRegion?) -> PaletteEffect
    ) -> [PaletteAction] {
        let others = PaletteDestination.allCases.filter { $0 != .auto && $0 != destination }
        return ([destination] + others).map { place in
            PaletteAction(id: place == destination ? "open" : "open-\(place.rawValue)", title: place.openTitle, symbol: symbol, effect: effect(place.region))
        }
    }

    private func panelItem(_ panel: PanelInfo, session: SessionID, host: HostRef, destination: PaletteDestination) -> PaletteItem {
        let actions = actions, name = panel.name
        let symbol = panel.symbol ?? "square.grid.2x2"
        return PaletteItem(
            id: "open:\(host.rawValue):panel:\(name)", title: panel.title ?? name,
            subtitle: panel.needsApproval ? paletteText("Panel · Needs approval") : paletteText("Panel"), symbol: symbol,
            section: Self.section.id, keywords: [name],
            actions: Self.actions(from: destination, symbol: symbol) { region in
                if let props = panel.props, !props.isEmpty {
                    return .push(PalettePage(
                        id: "open-panel:\(name)", title: panel.title ?? name,
                        content: .form(OpenPanelProps.form(props) { values in
                            await actions.openPanel(name, props: values, region: region, in: session, on: host)
                        })))
                }
                return .run {
                    Task { @MainActor in
                        if let error = await actions.openPanel(name, props: nil, region: region, in: session, on: host) { actions.showError(error) }
                    }
                }
            })
    }
}

extension PaletteDestination {
    /// A row action's title: Open, or Open in Tab / Side / Bottom.
    public var openTitle: String {
        switch self {
        case .auto: paletteText("Open")
        case .tab: paletteText("Open in Tab")
        case .side: paletteText("Open in Side")
        case .bottom: paletteText("Open in Bottom")
        }
    }
}

/// A panel's declared props as Open…'s form (#1428): one text field per prop, by name, holding its default; what's typed
/// goes back as JSON where it parses (a string default always stays a string), else as the text.
public enum OpenPanelProps {
    public static func form(
        _ defaults: [String: JSONValue], open: @escaping @MainActor @Sendable ([String: JSONValue]) async -> String?
    ) -> PaletteForm {
        let fields = defaults.keys.sorted().map { key in
            PaletteFormField(id: key, label: key, initial: text(of: defaults[key] ?? .null))
        }
        return PaletteForm(fields: fields, submitTitle: paletteText("Open")) { values in
            await open(Self.values(values.values, defaults: defaults))
        }
    }

    /// A default as the field shows it: a string as itself, anything else as compact JSON.
    public static func text(of value: JSONValue) -> String {
        if case .string(let string) = value { return string }
        guard let data = try? PercolatorJSON.encoder().encode(value) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// The typed `values` as props: a prop whose default is a string stays a string; any other parses as JSON, else
    /// is the text. Every declared prop is sent (an untouched one with its shown default).
    public static func values(_ values: [String: String], defaults: [String: JSONValue]) -> [String: JSONValue] {
        defaults.reduce(into: [:]) { result, entry in
            let typed = values[entry.key] ?? text(of: entry.value)
            if case .string = entry.value {
                result[entry.key] = .string(typed)
            } else if let parsed = try? PercolatorJSON.decoder().decode(JSONValue.self, from: Data(typed.utf8)) {
                result[entry.key] = parsed
            } else {
                result[entry.key] = .string(typed)
            }
        }
    }
}
