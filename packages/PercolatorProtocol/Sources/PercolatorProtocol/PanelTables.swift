import Foundation

// A table in a panel's tree (265, #1567; spec `docs/internals/panels.md` Table) and the columns the person set, kept with the tab.

/// A list's sections and rows plus columns; each row's values are its `cells`. The program sorts: the person's choice reaches it
/// as the state value under the table's `id` (`PanelTableSort.list(from:)`), like a toolbar control's.
public struct PanelTable: Hashable, Sendable {
    /// The id of the title column: always first, never moved or hidden. An entry of `columns` may name it, to give it a
    /// heading and make it sortable.
    public static let titleColumn = "title"

    /// Names the table in the tab's state and saved columns; no toolbar control has the same one.
    public var id: String
    /// In the program's order.
    public var columns: [PanelColumnSpec]
    /// The order the rows are in when the person chose none, first column first; at most `PanelTableSort.maxColumns`.
    public var sort: [PanelTableSort]?
    /// How many columns stay while the others scroll sideways, from the title's on; nil = 1, the title's. By place, not by column:
    /// one the person moves there stays too.
    public var sticky: Int?
    /// The table's selection, header nodes and sections.
    public var list: PanelList
}

extension PanelTable: Codable {
    private enum CodingKeys: String, CodingKey { case id, columns, sort, sticky }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        columns = try container.decode([LossyElement<PanelColumnSpec>].self, forKey: .columns).compactMap(\.value)
        sort = container.decodeLossyList(PanelTableSort.self, forKey: .sort).map(PanelTableSort.trimmed)
        sticky = container.lossy(forKey: .sticky)
        list = try PanelList(from: decoder)
    }

    public func encode(to encoder: any Encoder) throws {
        try list.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(columns, forKey: .columns)
        try container.encodeIfPresent(sort, forKey: .sort)
        try container.encodeIfPresent(sticky, forKey: .sticky)
    }
}

/// How wide a column starts, by meaning; nil = by what its cells hold.
public enum PanelColumnWidth: String, Codable, Hashable, Sendable, CaseIterable {
    case small, medium, large
}

/// A table's column as the program declares it.
public struct PanelColumnSpec: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    /// Its heading.
    public var title: String
    public var width: PanelColumnWidth?
    /// Hidden until the person shows it.
    public var hidden: Bool?
    /// The program sorts by it: a click on its heading asks for that.
    public var sortable: Bool?

    private enum CodingKeys: String, CodingKey { case id, title, width, hidden, sortable }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        width = container.lossy(forKey: .width)
        hidden = container.lossy(forKey: .hidden)
        sortable = container.lossy(forKey: .sortable)
    }
}

/// One column a table is sorted by.
public struct PanelTableSort: Codable, Hashable, Sendable {
    public static let maxColumns = 2

    public var column: String
    /// Nil = ascending.
    public var descending: Bool?

    public init(column: String, descending: Bool = false) {
        self.column = column
        self.descending = descending ? true : nil
    }

    private enum CodingKeys: String, CodingKey { case column, descending }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        column = try container.decode(String.self, forKey: .column)
        let down: Bool? = container.lossy(forKey: .descending)
        descending = down == true ? true : nil
    }

    static func trimmed(_ sort: [PanelTableSort]) -> [PanelTableSort] {
        var seen: Set<String> = []
        return Array(sort.filter { seen.insert($0.column).inserted }.prefix(maxColumns))
    }

    /// The person's sort as the tab's state holds it; nil when there is none (also a malformed or empty one).
    public static func list(from value: JSONValue?) -> [PanelTableSort]? {
        guard case .array(let entries)? = value else { return nil }
        let sort = trimmed(entries.compactMap { entry in
            guard let column = entry["column"]?.stringValue else { return nil }
            return PanelTableSort(column: column, descending: entry["descending"] == .bool(true))
        })
        return sort.isEmpty ? nil : sort
    }

    public static func value(of sort: [PanelTableSort]) -> JSONValue {
        .array(sort.map { entry in
            var fields: [String: JSONValue] = ["column": .string(entry.column)]
            if entry.descending == true { fields["descending"] = .bool(true) }
            return .object(fields)
        })
    }
}

/// A row's value in one column: `value`, then `badges`; neither = the title of its `action`, or blank.
public struct PanelCell: Codable, Hashable, Sendable {
    public var value: PanelAccessory?
    public var badges: [PanelBadge]?
    /// Draws the cell as a link; its title is what VoiceOver calls it.
    public var action: PanelAction?

    private enum CodingKeys: String, CodingKey { case value, badges, action }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        value = container.lossy(forKey: .value)
        badges = container.decodeLossyList(PanelBadge.self, forKey: .badges)
        action = container.lossy(forKey: .action)
    }
}

/// What the person did to a table's columns: kept by the daemon in `PanelTab.tables` under the table's id, never sent to the
/// program. Ids the table no longer has stay: it may show them again.
public struct PanelTableColumns: Codable, Hashable, Sendable {
    /// Points by column id, the title's too, where the person resized one.
    public var widths: [String: Double]?
    /// Column ids in the person's order (without the title's); a column it leaves out follows its neighbour in the program's order.
    public var order: [String]?
    /// Shown or hidden by hand, by column id; any other as the program declares it.
    public var hidden: [String: Bool]?

    public init(widths: [String: Double]? = nil, order: [String]? = nil, hidden: [String: Bool]? = nil) {
        self.widths = widths
        self.order = order
        self.hidden = hidden
    }

    /// Nothing changed by the person.
    public var isEmpty: Bool { widths?.isEmpty != false && order?.isEmpty != false && hidden?.isEmpty != false }

    private enum CodingKeys: String, CodingKey { case widths, order, hidden }

    /// Tolerant: a malformed field reads nil, a width that isn't a positive number is dropped.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let widths: [String: Double]? = container.lossy(forKey: .widths)
        self.widths = widths?.filter { $0.value.isFinite && $0.value > 0 }
        order = container.lossy(forKey: .order)
        hidden = container.lossy(forKey: .hidden)
    }
}

/// `panel.setColumns`: replace the person's columns of one table of a panel tab; nil or empty = as the program declares them.
/// Answered `.accepted`, then the session's upsert; the program never reruns. Person only: never from a tool connection.
public struct PanelSetColumnsParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var tabID: PanelTabID
    public var table: String
    public var columns: PanelTableColumns?

    public init(sessionID: SessionID, tabID: PanelTabID, table: String, columns: PanelTableColumns?) {
        self.sessionID = sessionID
        self.tabID = tabID
        self.table = table
        self.columns = columns
    }
}

extension PanelNode {
    /// The rows a list or a table draws: what holds for one's rows (details, checks, actions, selection) holds for the other's.
    public var rowList: PanelList? {
        switch self {
        case .list(let list): list
        case .table(let table): table.list
        default: nil
        }
    }
}
