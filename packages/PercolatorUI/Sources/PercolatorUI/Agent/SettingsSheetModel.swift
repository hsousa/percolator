import Foundation

/// A settings pick the daemon refused, as the host words it: the iOS toolbar closes its sheet and shows it (#1077).
public struct PickRefusal {
    public let message: String
    public let dismiss: @MainActor () -> Void

    public init(message: String, dismiss: @escaping @MainActor () -> Void) {
        self.message = message
        self.dismiss = dismiss
    }
}

/// The iOS settings sheet (#1077) as data, over the settings menu's nodes (`SettingsMenu`): the root's rows, each
/// pushing its submenu as a page.
struct SettingsSheetModel {
    /// A page's rows between separators; a menu header titles its section.
    struct Section: Equatable {
        var title: String?
        /// Why the section's rows are disabled.
        var help: String?
        var rows: [SettingsMenuNode] = []
    }

    /// The root's rows: the account (New Session), then each setting with its current value.
    let rows: [SettingsMenuNode]
    /// Nil with the account row: there is no agent to apply to yet.
    let footer: String?

    @MainActor init(_ model: StatusBarModel, account: ComposerAccountRow?) {
        rows = SettingsMenu.nodes(model, account: account).filter { $0.kind != .separator }
        footer = account == nil ? String(localized: "Changes apply to this agent right away.", bundle: #bundle) : nil
    }

    /// The submenu `id`, at any depth.
    func page(_ id: String) -> SettingsMenuNode? {
        func find(_ nodes: [SettingsMenuNode]) -> SettingsMenuNode? {
            for node in nodes where node.kind == .submenu {
                if node.id == id { return node }
                if let found = find(node.children) { return found }
            }
            return nil
        }
        return find(rows)
    }

    /// The leading pushed pages that still exist, each under the one before it.
    func reachable(_ path: [String]) -> [String] {
        var nodes = rows
        var kept: [String] = []
        for id in path {
            guard let page = nodes.first(where: { $0.kind == .submenu && $0.id == id }) else { break }
            kept.append(id)
            nodes = page.children
        }
        return kept
    }

    static func sections(_ nodes: [SettingsMenuNode]) -> [Section] {
        var sections: [Section] = []
        var current = Section()
        func close() {
            if !current.rows.isEmpty { sections.append(current) }
            current = Section()
        }
        for node in nodes {
            switch node.kind {
            case .separator: close()
            case .header:
                close()
                current = Section(title: node.title, help: node.help)
            case .item, .submenu, .note: current.rows.append(node)
            }
        }
        close()
        return sections
    }

    /// The setting a root row changes (its spinner while the pick is in flight); nil for the account row.
    static func field(of row: SettingsMenuNode) -> ComposerToolbar.Field? {
        switch row.id {
        case "status-model": .model
        case "status-effort": .effort
        case "status-mode": .mode
        default: nil
        }
    }
}
