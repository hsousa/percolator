import Foundation
import PercolatorProtocol

/// One drawn row of a list with nested rows (#1436, spec "List, section, row" Nesting): the row, how deep it sits, its
/// parent and its disclosure.
public struct PanelOutlineRow: Equatable, Sendable, Identifiable {
    public enum Disclosure: Equatable, Sendable {
        /// A leaf (no children, or an empty list of them).
        case none
        case expanded
        case collapsed
    }

    public let row: PanelRow
    /// 0 = a section's own row.
    public let depth: Int
    public let parentID: String?
    public let disclosure: Disclosure

    public var id: String { row.id }
}

/// An arrow key on a selected outline row.
public enum PanelOutlineKey: Equatable, Sendable {
    case left
    case right
}

/// What ←/→ does to the selected row (Finder's rule).
public enum PanelOutlineMove: Equatable, Sendable {
    case expand(String)
    case collapse(String)
    case select(String)
}

extension PanelListRules {
    /// The rows as drawn, depth first: a collapsed row's descendants left out. `isCollapsed` is asked only of rows
    /// with children.
    public static func outline(_ rows: [PanelRow], isCollapsed: (PanelRow) -> Bool) -> [PanelOutlineRow] {
        var out: [PanelOutlineRow] = []
        func visit(_ rows: [PanelRow], depth: Int, parent: String?) {
            for row in rows {
                let children = row.children ?? []
                let shut = !children.isEmpty && isCollapsed(row)
                let disclosure: PanelOutlineRow.Disclosure = children.isEmpty ? .none : shut ? .collapsed : .expanded
                out.append(PanelOutlineRow(row: row, depth: depth, parentID: parent, disclosure: disclosure))
                if disclosure == .expanded { visit(children, depth: depth + 1, parent: row.id) }
            }
        }
        visit(rows, depth: 0, parent: nil)
        return out
    }

    /// Whether a section's rows nest at all: only then do its rows keep a disclosure column.
    public static func nests(_ rows: [PanelRow]) -> Bool { rows.contains { !($0.children ?? []).isEmpty } }

    /// The rows in drawn order: collapsed sections' rows and collapsed rows' descendants left out.
    public static func visibleRows(
        _ sections: [PanelSection], isCollapsed: (PanelSection) -> Bool, isRowCollapsed: (PanelRow) -> Bool
    ) -> [PanelRow] {
        sections.filter { !isCollapsed($0) }.flatMap { outline($0.rows, isCollapsed: isRowCollapsed).map(\.row) }
    }

    /// → expands a collapsed row, then enters its first child; ← collapses an expanded row, then goes to the parent.
    /// Only for exactly one selected row that is drawn; never selects a disabled row; nil = the key does nothing.
    public static func outlineMove(_ key: PanelOutlineKey, selection: Set<String>, in outline: [PanelOutlineRow]) -> PanelOutlineMove? {
        guard selection.count == 1, let id = selection.first, let index = outline.firstIndex(where: { $0.id == id }) else { return nil }
        let row = outline[index]
        func select(_ target: String?) -> PanelOutlineMove? {
            guard let target, outline.first(where: { $0.id == target })?.row.disabled != true else { return nil }
            return .select(target)
        }
        switch (key, row.disclosure) {
        case (.right, .collapsed): return .expand(id)
        case (.right, .expanded): return select(outline.indices.contains(index + 1) ? outline[index + 1].id : nil)
        case (.right, .none): return nil
        case (.left, .expanded): return .collapse(id)
        case (.left, _): return select(row.parentID)
        }
    }

    /// How deep the list's rows nest, collapsed ones included (0 = a flat list).
    public static func deepest(_ list: PanelList) -> Int {
        func depth(_ rows: [PanelRow]) -> Int {
            rows.map { row in row.children.map { $0.isEmpty ? 0 : 1 + depth($0) } ?? 0 }.max() ?? 0
        }
        return list.sections.map { depth($0.rows) }.max() ?? 0
    }
}

/// What a list's width gives its rows (#1676), never the width itself: that changes at every step of a resize, and every
/// row would run again.
public struct PanelRowRoom: Equatable, Sendable {
    /// The deepest level whose rows draw inline; nil = every row is stacked.
    public let inlineDepth: Int?
    /// What a row bounds its badges by (`PanelListRules.badgeLimit`): the list's width or up to `badgeStep` more.
    public let badgeWidth: CGFloat

    static let badgeStep: CGFloat = 160
    /// The list is at least this wide.
    var leastWidth: CGFloat { max(0, badgeWidth - Self.badgeStep) }

    /// `width` 0 = a list not measured yet. `deepest`: how deep its rows nest.
    public init(width: CGFloat, deepest: Int = 0, geometry: PanelGeometry) {
        inlineDepth = (0...max(0, deepest)).last { geometry.rowLayout(width: width - geometry.outlineInset(depth: $0)) == .inline }
        badgeWidth = (width / Self.badgeStep).rounded(.up) * Self.badgeStep
    }

    /// Whether a row draws stacked: narrow at its own width (the list's less its indent), or it has a body.
    public func layout(of row: PanelRow, depth: Int) -> PanelGeometry.RowLayout {
        guard row.body?.isEmpty != false, let inlineDepth, depth <= inlineDepth else { return .stacked }
        return .inline
    }
}

extension PanelGeometry {
    /// A nested row's leading inset: one `outlineIndent` per level.
    public func outlineInset(depth: Int) -> CGFloat { CGFloat(max(0, depth)) * outlineIndent }
}

extension PanelText {
    /// A row's accessibility value: selected, then its disclosure and level ("level 2") when it nests or holds rows.
    public static func outlineValue(_ row: PanelOutlineRow, selected: Bool) -> String {
        var parts: [String] = []
        if selected { parts.append(String(localized: "Selected", bundle: #bundle)) }
        switch row.disclosure {
        case .expanded: parts.append(String(localized: "Expanded", bundle: #bundle))
        case .collapsed: parts.append(String(localized: "Collapsed", bundle: #bundle))
        case .none: break
        }
        if row.depth > 0 || row.disclosure != .none { parts.append(String(localized: "level \(row.depth + 1)", bundle: #bundle)) }
        return parts.joined(separator: ", ")
    }
}
