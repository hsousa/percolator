import Foundation
import PercolatorClient
import PercolatorProtocol

/// A table's shown columns and how wide each is (#1567, spec `docs/internals/panels.md` Table). Without a width of its own, the title's
/// column takes what they leave, down to its least width. In a narrower pane they scroll sideways, under the first `sticky`.
public struct PanelTableLayout: Equatable, Sendable {
    public struct Column: Equatable, Sendable, Identifiable {
        public let spec: PanelColumnSpec
        public let width: CGFloat
        /// From the first column's start.
        public let x: CGFloat

        public var id: String { spec.id }
    }

    public let columns: [Column]
    /// All of them, without the title's.
    public let width: CGFloat
    /// The title's, set by the person; nil = what the others leave.
    public let titleWidth: CGFloat?
    /// The columns that stay while the others scroll, the title's counted: 0 = none.
    public let sticky: Int
    /// The columns that stay after the title's, and the others from the first one's start.
    public let held: [Column]
    public let rest: [Column]
    public let heldWidth: CGFloat
    public var restWidth: CGFloat { width - heldWidth }

    public init(_ columns: [(spec: PanelColumnSpec, width: CGFloat)], titleWidth: CGFloat? = nil, sticky: Int = 1) {
        self.titleWidth = titleWidth
        var x: CGFloat = 0
        self.columns = columns.map { column in
            defer { x += column.width }
            return Column(spec: column.spec, width: column.width, x: x)
        }
        width = x
        self.sticky = min(max(0, sticky), columns.count + 1)
        held = Array(self.columns.prefix(max(0, self.sticky - 1)))
        let end = held.last.map { $0.x + $0.width } ?? 0
        heldWidth = end
        rest = self.columns.dropFirst(held.count).map { Column(spec: $0.spec, width: $0.width, x: $0.x - end) }
    }

    /// The title's and the columns that stay with it, as they are once the others scroll.
    public func leadWidth(_ geometry: PanelGeometry) -> CGFloat { (titleWidth ?? geometry.tableTitleMinWidth) + heldWidth }

    /// The narrowest the whole table draws.
    public func minWidth(_ geometry: PanelGeometry) -> CGFloat { 2 * geometry.tableInset + leadWidth(geometry) + restWidth }

    /// How many of `wanted` columns can stay in a pane `width` wide: the others keep room for a small one.
    public func sticky(wanted: Int, width: CGFloat, geometry: PanelGeometry) -> Int {
        let room = width - geometry.tableInset - geometry.tableColumnWidths.small
        let ends = [0] + columns.map { $0.x + $0.width }
        return ends.prefix(max(0, wanted)).prefix { (titleWidth ?? geometry.tableTitleMinWidth) + $0 <= room }.count
    }

    /// Where a pointer at `x` of its heading's own part (`held` or `rest`, `rest` scrolled by `scrolled` under the other) is, from the
    /// first column's start.
    public func place(_ x: CGFloat, inHeld: Bool, scrolled: CGFloat) -> CGFloat {
        let under = sticky > 0 ? max(0, scrolled) : 0
        if inHeld { return x <= heldWidth ? x : x + under }
        return heldWidth + (x < under ? x - under : x)
    }

    /// The column a heading dropped at `x` (from the first column's start) goes before; nil = after the last.
    public func dropTarget(at x: CGFloat) -> String? { columns.first { $0.x + $0.width / 2 > x }?.id }

    /// Where the line showing that drop stands.
    public func dropLine(before column: String?) -> CGFloat { columns.first { $0.id == column }?.x ?? width }
}

/// How a table is drawn: pure rules, both platforms.
public enum PanelTableLook {
    /// Whether a pane `width` wide has room for columns; a narrower one (touch) draws rows.
    public static func hasColumns(width: CGFloat, geometry: PanelGeometry) -> Bool { width >= geometry.tableMinWidth }

    /// `resizing`: the column whose edge is dragged, not saved yet. `sticky`: what `PanelTableLayout.sticky(wanted:width:geometry:)` allows.
    public static func layout(
        of table: PanelTable, saved: PanelTableColumns?, own: [String: CGFloat], resizing: PanelColumnResize? = nil,
        sticky: Int = 1, geometry: PanelGeometry
    ) -> PanelTableLayout {
        PanelTableLayout(PanelTableRules.shownColumns(of: table, saved: saved).map { spec in
            let set = resizing?.column == spec.id ? resizing?.width : saved?.widths?[spec.id].map { CGFloat($0) }
            return (spec, set.map { clamped($0, geometry: geometry) } ?? own[spec.id] ?? geometry.tableColumnWidths.medium)
        }, titleWidth: titleWidth(saved: saved, resizing: resizing, geometry: geometry), sticky: sticky)
    }

    /// No most: it starts as wide as the pane leaves it.
    private static func titleWidth(saved: PanelTableColumns?, resizing: PanelColumnResize?, geometry: PanelGeometry) -> CGFloat? {
        let dragged = resizing?.column == PanelTable.titleColumn ? resizing?.width : resizing?.title
        return (dragged ?? saved?.widths?[PanelTable.titleColumn].map { CGFloat($0) }).map { max($0, geometry.tableTitleLeastWidth) }
    }

    public static func clamped(_ width: CGFloat, geometry: PanelGeometry) -> CGFloat {
        min(max(width, geometry.tableColumnMinWidth), geometry.tableColumnMaxWidth)
    }

    /// Every column's width where the person set none: the program's hint, else by what its cells hold; never less than its heading
    /// needs, up to a medium column.
    public static func ownWidths(of table: PanelTable, geometry: PanelGeometry) -> [String: CGFloat] {
        let widths = geometry.tableColumnWidths
        var content: [String: CGFloat] = [:]
        for row in table.list.allRows {
            for (column, cell) in row.cells ?? [:] {
                content[column] = max(content[column] ?? 0, width(of: cell, geometry: geometry))
            }
        }
        return Dictionary(table.columns.map { column in
            let own: CGFloat = switch column.width {
            case .small?: widths.small
            case .medium?: widths.medium
            case .large?: widths.large
            case nil: content[column.id] ?? widths.small
            }
            let heading = CGFloat(column.title.count) * geometry.tableHeadingCharacterWidth + 2 * geometry.tableCellPadding + geometry.tableSortSlot
            return (column.id, max(own, min(heading, widths.medium)))
        }, uniquingKeysWith: { first, _ in first })
    }

    /// By kind, never by measuring: rows that come and go would move the columns.
    private static func width(of cell: PanelCell, geometry: PanelGeometry) -> CGFloat {
        let widths = geometry.tableColumnWidths
        let badges: CGFloat = switch cell.badges?.count ?? 0 {
        case 0: 0
        case 1: (widths.medium * 0.8).rounded()
        default: widths.large
        }
        let value: CGFloat = switch cell.value {
        case .text?: widths.medium
        case .date?, .count?, .symbol?, .progress?, .unknown?: widths.small
        case nil: badges == 0 && cell.action != nil ? widths.small : 0
        }
        return value > 0 && badges > 0 ? widths.large : max(value, badges)
    }

    /// The table as a list's rows, for a pane without room for columns: each shown column's badges, dates, counts and symbols join
    /// the row's, texts its subtitle, actions its menu (after its own).
    public static func rows(of table: PanelTable, saved: PanelTableColumns?) -> PanelList {
        let columns = PanelTableRules.shownColumns(of: table, saved: saved)
        func folded(_ row: PanelRow) -> PanelRow {
            var result = row
            let cells = columns.compactMap { row.cells?[$0.id] }
            var texts = [row.subtitle].compactMap(\.self).filter { !$0.isEmpty }
            var accessories: [PanelAccessory] = []
            for cell in cells {
                switch cell.value {
                case .text(let text)?: if !text.isEmpty { texts.append(text) }
                case let value?: accessories.append(value)
                case nil: break
                }
            }
            result.subtitle = texts.isEmpty ? nil : texts.joined(separator: " · ")
            result.body = nil
            result.badges = cells.flatMap { $0.badges ?? [] }
            result.accessories = accessories
            result.actions = (row.actions ?? []) + cells.compactMap(\.action)
            result.cells = nil
            result.children = row.children?.map(folded)
            return result
        }
        var list = table.list
        list.sections = list.sections.map { section in
            var section = section
            section.rows = section.rows.map(folded)
            return section
        }
        return list
    }
}

/// What a row's actions run as: `PanelIDs.action`, but for the cells' in a table drawn as rows, which keep the cell's key. So one still
/// running shows on both forms, and never starts twice.
public struct PanelActionKeys: Equatable, Sendable {
    /// By row, its cells' in the order they follow its own actions.
    var cells: [String: [String]] = [:]

    public init() {}

    public func action(_ row: PanelRow, _ index: Int) -> String {
        guard let own = cells[row.id] else { return PanelIDs.action(row.id, index) }
        let cell = index - ((row.actions?.count ?? 0) - own.count)
        return own.indices.contains(cell) ? own[cell] : PanelIDs.action(row.id, index)
    }
}

extension PanelTableLook {
    /// For `rows(of:saved:)`.
    public static func actionKeys(of table: PanelTable, saved: PanelTableColumns?) -> PanelActionKeys {
        let columns = PanelTableRules.shownColumns(of: table, saved: saved)
        var keys = PanelActionKeys()
        for row in table.list.allRows {
            let cells = columns.filter { row.cells?[$0.id]?.action != nil }.map { PanelIDs.cell(row.id, $0.id) }
            if !cells.isEmpty { keys.cells[row.id] = cells }
        }
        return keys
    }
}

/// A column's edge being dragged.
public struct PanelColumnResize: Equatable, Sendable {
    public let column: String
    public let width: CGFloat
    /// What the title's column was given when another's drag began: kept, or it would shrink as that one grows, whose edge would
    /// then stay behind the pointer.
    public let title: CGFloat?

    public init(column: String, width: CGFloat, title: CGFloat? = nil) {
        self.column = column
        self.width = width
        self.title = title
    }
}

/// How a heading shows its column's sort.
public struct PanelHeadingSort: Equatable, Sendable {
    public let descending: Bool
    /// Its place among two sorted columns, from 1; nil = the only one.
    public let place: Int?
    /// The person chose it; else the program's own order, drawn lighter.
    public let chosen: Bool

    public static func of(_ column: String, chosen: [PanelTableSort], program: [PanelTableSort]?) -> PanelHeadingSort? {
        let sort = chosen.isEmpty ? program ?? [] : chosen
        guard let index = sort.firstIndex(where: { $0.column == column }) else { return nil }
        return PanelHeadingSort(descending: sort[index].descending == true, place: sort.count > 1 ? index + 1 : nil, chosen: !chosen.isEmpty)
    }
}

extension PanelIDs {
    /// A cell's action, also the key of its progress and failure.
    public static func cell(_ row: String, _ column: String) -> String { "panel-cell-\(row)-\(column)" }
    public static func heading(_ column: String) -> String { "panel-heading-\(column)" }
    public static func headingEdge(_ column: String) -> String { "panel-heading-edge-\(column)" }
}

extension PanelText {
    static var titleHeading: String { String(localized: "Title", bundle: #bundle) }
    static var clearSorting: String { String(localized: "Clear Sorting", bundle: #bundle) }
    static var columns: String { String(localized: "Columns", bundle: #bundle) }
    static var moveLeft: String { String(localized: "Move Left", bundle: #bundle) }
    static var moveRight: String { String(localized: "Move Right", bundle: #bundle) }
    static var makeWider: String { String(localized: "Make Wider", bundle: #bundle) }
    static var makeNarrower: String { String(localized: "Make Narrower", bundle: #bundle) }
    static func sortOnly(by title: String) -> String { String(localized: "Sort Only by \(title)", bundle: #bundle) }
    static func hideColumn(_ title: String) -> String { String(localized: "Hide \(title)", bundle: #bundle) }

    /// A heading's accessibility value; empty when nothing sorts by it.
    static func sortValue(_ sort: PanelHeadingSort?) -> String {
        guard let sort else { return "" }
        let order = sort.descending
            ? String(localized: "Sorted descending", bundle: #bundle) : String(localized: "Sorted ascending", bundle: #bundle)
        return switch sort.place {
        case 1?: String(localized: "\(order), first", bundle: #bundle)
        case _?: String(localized: "\(order), second", bundle: #bundle)
        case nil: order
        }
    }

    /// A table row's accessibility label: its title and subtitle, then each shown cell after its column's heading.
    static func rowLabel(_ row: PanelRow, columns: [PanelTableLayout.Column], now: Date) -> String {
        var parts = [row.title]
        if let subtitle = row.subtitle, !subtitle.isEmpty { parts.append(subtitle) }
        for column in columns {
            guard let cell = row.cells?[column.id], let text = cellText(cell, now: now) else { continue }
            parts.append("\(column.spec.title): \(text)")
        }
        return parts.joined(separator: ", ")
    }

    /// What a cell shows, as words; nil = blank.
    static func cellText(_ cell: PanelCell, now: Date) -> String? {
        let parts = [cell.value.flatMap { accessory($0, now: now) }].compactMap(\.self).filter { !$0.isEmpty } + (cell.badges ?? []).map(\.text)
        guard parts.isEmpty else { return parts.joined(separator: ", ") }
        return cell.value == nil ? cell.action?.title : nil
    }
}

extension PanelActMarks {
    /// A cell's mark: its action runs or failed.
    public static func cellStatus(row: String, column: String, action: PanelAction?, in model: PanelTabModel) -> PanelRowStatus? {
        guard let action else { return nil }
        let id = PanelIDs.cell(row, column)
        if model.isBusy(id) { return .busy }
        return model.actFailure(id).map { .failed(PanelText.actFailed(action.title, $0)) }
    }
}
