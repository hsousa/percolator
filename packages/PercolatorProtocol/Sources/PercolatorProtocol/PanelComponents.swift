import Foundation

// The components of a panel view tree (`PanelTree`, ADR 0050), one per section of `docs/internals/panels.md`. Required
// fields fail the value (its list drops it, or its node reads `.unknown`); optional ones read nil when malformed.
// Added in 202 (#1416).

// MARK: - Toolbar

/// A control in the panel's toolbar. Values of segmented, picker, search and toggle controls are the tab's state
/// (`PanelTab.state`, keyed by control id); a kind this build doesn't know is `.unknown`. `spacer` (220, #1494, no
/// fields) pushes the controls after it to the trailing edge. `menu` (260, #1656) holds pickers, toggles and buttons.
public enum PanelToolbarItem: Hashable, Sendable {
    case segmented(PanelChoice)
    case picker(PanelChoice)
    case search(PanelSearch)
    case toggle(PanelToggle)
    case button(PanelAction)
    case spacer
    case menu(PanelToolbarMenu)
    case unknown(kind: String, raw: JSONValue)

    public var kind: String {
        switch self {
        case .segmented: "segmented"
        case .picker: "picker"
        case .search: "search"
        case .toggle: "toggle"
        case .button: "button"
        case .spacer: "spacer"
        case .menu: "menu"
        case .unknown(let kind, _): kind
        }
    }
}

extension PanelToolbarItem {
    /// The key of its value in the tab's state; nil for one that holds none.
    public var stateID: String? {
        switch self {
        case .segmented(let choice), .picker(let choice): choice.id
        case .search(let search): search.id
        case .toggle(let toggle): toggle.id
        case .button, .spacer, .menu, .unknown: nil
        }
    }
}

extension PanelTree {
    /// The toolbar's items with each menu's own after it.
    public var toolbarItems: [PanelToolbarItem] {
        (toolbar ?? []).flatMap { item in if case .menu(let menu) = item { [item] + menu.items } else { [item] } }
    }

    /// The toolbar's buttons, those in menus too.
    public var toolbarButtons: [PanelAction] {
        toolbarItems.compactMap { if case .button(let button) = $0 { button } else { nil } }
    }
}

extension PanelToolbarItem: Codable {
    public init(from decoder: any Decoder) throws {
        let (kind, raw) = try PanelKinded.read(decoder)
        self = Self.known(kind, from: decoder) ?? .unknown(kind: kind, raw: raw)
    }

    /// An item of a menu: a kind a menu doesn't hold (another menu too, so nesting ends here) reads `.unknown`.
    fileprivate init(inMenu decoder: any Decoder) throws {
        let (kind, raw) = try PanelKinded.read(decoder)
        self = (PanelToolbarMenu.kinds.contains(kind) ? Self.known(kind, from: decoder) : nil) ?? .unknown(kind: kind, raw: raw)
    }

    private static func known(_ kind: String, from decoder: any Decoder) -> PanelToolbarItem? {
        switch kind {
        case "segmented": (try? PanelChoice(from: decoder)).map(PanelToolbarItem.segmented)
        case "picker": (try? PanelChoice(from: decoder)).map(PanelToolbarItem.picker)
        case "search": (try? PanelSearch(from: decoder)).map(PanelToolbarItem.search)
        case "toggle": (try? PanelToggle(from: decoder)).map(PanelToolbarItem.toggle)
        case "button": (try? PanelAction(from: decoder)).map(PanelToolbarItem.button)
        case "spacer": .spacer
        case "menu": (try? PanelToolbarMenu(from: decoder)).map(PanelToolbarItem.menu)
        default: nil
        }
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .segmented(let value), .picker(let value): try PanelKinded.write(value, kind: kind, to: encoder)
        case .search(let value): try PanelKinded.write(value, kind: kind, to: encoder)
        case .toggle(let value): try PanelKinded.write(value, kind: kind, to: encoder)
        case .button(let value): try PanelKinded.write(value, kind: kind, to: encoder)
        case .menu(let value): try PanelKinded.write(value, kind: kind, to: encoder)
        case .spacer: try JSONValue.object(["kind": .string(kind)]).encode(to: encoder)
        case .unknown(_, let raw): try raw.encode(to: encoder)
        }
    }
}

/// A segmented control or a menu picker.
public struct PanelChoice: Codable, Hashable, Sendable {
    public var id: String
    public var title: String?
    public var value: String?
    /// The value that filters nothing (260, #1656): in a menu, any other counts as active and Clear Filters goes back to it.
    public var `default`: String?
    /// Pickers only (260): stays in the bar on iPhone, and folds last with the search in a narrow one.
    public var prominent: Bool?
    public var options: [PanelOption]

    private enum CodingKeys: String, CodingKey { case id, title, value, `default`, prominent, options }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = container.lossy(forKey: .title)
        value = container.lossy(forKey: .value)
        `default` = container.lossy(forKey: .default)
        prominent = container.lossy(forKey: .prominent)
        options = container.decodeLossyList(PanelOption.self, forKey: .options) ?? []
    }
}

public struct PanelSearch: Codable, Hashable, Sendable {
    public var id: String
    public var placeholder: String?
    public var value: String?

    private enum CodingKeys: String, CodingKey { case id, placeholder, value }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        placeholder = container.lossy(forKey: .placeholder)
        value = container.lossy(forKey: .value)
    }
}

public struct PanelToggle: Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var symbol: String?
    public var value: Bool
    /// As `PanelChoice.default`.
    public var `default`: Bool?

    private enum CodingKeys: String, CodingKey { case id, title, symbol, value, `default` }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        symbol = container.lossy(forKey: .symbol)
        let cleared: Bool? = container.lossy(forKey: .default)
        `default` = cleared
        value = container.lossy(forKey: .value) ?? cleared ?? false
    }
}

/// A menu of controls (260, #1656), such as a filter menu. Its controls' values are the tab's state as any other's.
public struct PanelToolbarMenu: Codable, Hashable, Sendable {
    /// What a menu holds; anything else in `items` is `.unknown`.
    public static let kinds: Set<String> = ["picker", "toggle", "button"]

    public var id: String
    public var title: String
    public var symbol: String?
    public var items: [PanelToolbarItem]

    private enum CodingKeys: String, CodingKey { case id, title, symbol, items }

    private struct Item: Decodable {
        let item: PanelToolbarItem
        init(from decoder: any Decoder) throws { item = try PanelToolbarItem(inMenu: decoder) }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        symbol = container.lossy(forKey: .symbol)
        items = (container.decodeLossyList(Item.self, forKey: .items) ?? []).map(\.item)
    }
}

// MARK: - List

public enum PanelSelection: String, Codable, Hashable, Sendable, CaseIterable {
    case none, single, multi
}

public struct PanelList: Codable, Hashable, Sendable {
    /// Nil (or unknown) = `none`.
    public var selection: PanelSelection?
    /// Up to two detail or form nodes above the first section.
    public var header: [PanelNode]?
    public var sections: [PanelSection]

    private enum CodingKeys: String, CodingKey { case selection, header, sections }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        selection = container.lossy(forKey: .selection)
        header = container.decodeLossyList(PanelNode.self, forKey: .header)
        sections = try container.decode([LossyElement<PanelSection>].self, forKey: .sections).compactMap(\.value)
    }
}

public struct PanelSection: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String?
    public var footer: String?
    public var collapsible: Bool?
    /// The initial state; the client keeps it after that.
    public var collapsed: Bool?
    /// Shown on one row when `rows` is empty; without it an empty section hides.
    public var emptyText: String?
    public var rows: [PanelRow]

    private enum CodingKeys: String, CodingKey { case id, title, footer, collapsible, collapsed, emptyText, rows }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = container.lossy(forKey: .title)
        footer = container.lossy(forKey: .footer)
        collapsible = container.lossy(forKey: .collapsible)
        collapsed = container.lossy(forKey: .collapsed)
        emptyText = container.lossy(forKey: .emptyText)
        rows = container.decodeLossyList(PanelRow.self, forKey: .rows) ?? []
    }
}

public struct PanelRow: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var subtitle: String?
    /// Plain text under the title, up to 4 lines.
    public var body: String?
    public var icon: PanelIcon?
    public var badges: [PanelBadge]?
    public var accessories: [PanelAccessory]?
    /// A table's values by column id (265, #1567); a table draws them in place of `body`, `badges` and `accessories`.
    public var cells: [String: PanelCell]?
    public var actions: [PanelAction]?
    public var check: PanelCheck?
    public var disabled: Bool?
    /// One of detail, form, empty, loading or error.
    public var detail: PanelNode?
    /// The program draws the detail when the row is selected (a `detail` input).
    public var lazyDetail: Bool?
    /// Nested rows (221, #1436), drawn one indent deeper under a disclosure; at most `maxDepth` levels including this
    /// row (deeper ones are dropped on decode). Ids are unique across the whole list.
    public var children: [PanelRow]?
    /// The initial state of a row with children (nil = expanded); the client keeps it after that.
    public var collapsed: Bool?

    /// The deepest nesting a list keeps: a row and up to 7 levels under it.
    public static let maxDepth = 8

    private enum CodingKeys: String, CodingKey {
        case id, title, subtitle, body, icon, badges, accessories, cells, actions, check, disabled, detail, lazyDetail, children, collapsed
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        subtitle = container.lossy(forKey: .subtitle)
        body = container.lossy(forKey: .body)
        icon = container.lossy(forKey: .icon)
        badges = container.decodeLossyList(PanelBadge.self, forKey: .badges)
        accessories = container.decodeLossyList(PanelAccessory.self, forKey: .accessories)
        cells = (container.lossy(forKey: .cells) as [String: LossyElement<PanelCell>]?)?.compactMapValues(\.value)
        actions = container.decodeLossyList(PanelAction.self, forKey: .actions)
        check = container.lossy(forKey: .check)
        disabled = container.lossy(forKey: .disabled)
        detail = container.lossy(forKey: .detail)
        lazyDetail = container.lossy(forKey: .lazyDetail)
        children = container.decodeLossyList(PanelRow.self, forKey: .children)?.map { $0.trimmed(levels: Self.maxDepth - 1) }
        collapsed = container.lossy(forKey: .collapsed)
    }

    /// This row with at most `levels` levels of rows under it.
    private func trimmed(levels: Int) -> PanelRow {
        var row = self
        row.children = levels <= 1 ? nil : children?.map { $0.trimmed(levels: levels - 1) }
        return row
    }

    /// This row and its descendants, depth first (drawn order with everything expanded).
    public var withDescendants: [PanelRow] { [self] + (children ?? []).flatMap(\.withDescendants) }
}

extension PanelSection {
    /// Every row, nested ones included, depth first.
    public var allRows: [PanelRow] { rows.flatMap(\.withDescendants) }
}

extension PanelList {
    /// Every row of every section, nested ones included, depth first.
    public var allRows: [PanelRow] { sections.flatMap(\.allRows) }
}

/// A leading checkbox; clicking it runs `action` with the row id and the new value.
public struct PanelCheck: Codable, Hashable, Sendable {
    public var value: Bool
    public var action: PanelVerb
}

/// A trailing accessory of a row or card.
public enum PanelAccessory: Hashable, Sendable {
    case text(String)
    /// An ISO 8601 date as written (`PanelDate.parse`).
    case date(String)
    case count(Int, symbol: String?)
    case symbol(String, label: String)
    /// 0...1; nil = a spinner.
    case progress(Double?)
    case unknown(kind: String, raw: JSONValue)
}

extension PanelAccessory: Codable {
    private enum CodingKeys: String, CodingKey { case kind, value, symbol, label }

    public init(from decoder: any Decoder) throws {
        let (kind, raw) = try PanelKinded.read(decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let accessory: PanelAccessory? = switch kind {
        case "text": (container.lossy(forKey: .value) as String?).map(PanelAccessory.text)
        case "date": (container.lossy(forKey: .value) as String?).map(PanelAccessory.date)
        case "count": (container.lossy(forKey: .value) as Int?).map { .count($0, symbol: container.lossy(forKey: .symbol)) }
        case "symbol":
            if let symbol: String = container.lossy(forKey: .symbol), let label: String = container.lossy(forKey: .label) {
                .symbol(symbol, label: label)
            } else {
                nil
            }
        case "progress": .progress((container.lossy(forKey: .value) as Double?).map { min(max($0, 0), 1) })
        default: nil
        }
        self = accessory ?? .unknown(kind: kind, raw: raw)
    }

    public func encode(to encoder: any Encoder) throws {
        if case .unknown(_, let raw) = self { return try raw.encode(to: encoder) }
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .text(let value):
            try container.encode("text", forKey: .kind)
            try container.encode(value, forKey: .value)
        case .date(let value):
            try container.encode("date", forKey: .kind)
            try container.encode(value, forKey: .value)
        case .count(let value, let symbol):
            try container.encode("count", forKey: .kind)
            try container.encode(value, forKey: .value)
            try container.encodeIfPresent(symbol, forKey: .symbol)
        case .symbol(let symbol, let label):
            try container.encode("symbol", forKey: .kind)
            try container.encode(symbol, forKey: .symbol)
            try container.encode(label, forKey: .label)
        case .progress(let value):
            try container.encode("progress", forKey: .kind)
            try container.encodeIfPresent(value, forKey: .value)
        case .unknown:
            break
        }
    }
}

// MARK: - Detail

public struct PanelDetail: Codable, Hashable, Sendable {
    public var title: String?
    public var subtitle: String?
    public var fields: [PanelField]?
    /// A plain-text paragraph, or Markdown with `markdown`.
    public var text: String?
    /// `text` in the monospaced font, scrolling sideways. Ignored with `markdown`.
    public var monospaced: Bool?
    /// `text` is Markdown. Added in 253 (#1659).
    public var markdown: Bool?
    public var actions: [PanelAction]?
    /// Titled groups of entries under the text. Added in 255 (#1661).
    public var sections: [PanelDetailSection]?

    private enum CodingKeys: String, CodingKey { case title, subtitle, fields, text, monospaced, markdown, actions, sections }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = container.lossy(forKey: .title)
        subtitle = container.lossy(forKey: .subtitle)
        fields = container.decodeLossyList(PanelField.self, forKey: .fields)
        text = container.lossy(forKey: .text)
        monospaced = container.lossy(forKey: .monospaced)
        markdown = container.lossy(forKey: .markdown)
        actions = container.decodeLossyList(PanelAction.self, forKey: .actions)
        sections = container.decodeLossyList(PanelDetailSection.self, forKey: .sections)
    }
}

public enum PanelFieldFormat: String, Codable, Hashable, Sendable, CaseIterable {
    /// `value` is an ISO 8601 date.
    case date
}

/// A label/value line of a detail.
public struct PanelField: Codable, Hashable, Sendable {
    public var label: String
    public var value: String
    public var role: PanelRole?
    public var monospaced: Bool?
    public var format: PanelFieldFormat?

    private enum CodingKeys: String, CodingKey { case label, value, role, monospaced, format }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        label = try container.decode(String.self, forKey: .label)
        value = try container.decode(String.self, forKey: .value)
        role = container.lossy(forKey: .role)
        monospaced = container.lossy(forKey: .monospaced)
        format = container.lossy(forKey: .format)
    }
}

// MARK: - Form

public struct PanelForm: Codable, Hashable, Sendable {
    public var id: String
    public var title: String?
    public var fields: [PanelFormField]
    public var submit: PanelAction
    public var cancel: PanelCancel?

    private enum CodingKeys: String, CodingKey { case id, title, fields, submit, cancel }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = container.lossy(forKey: .title)
        fields = container.decodeLossyList(PanelFormField.self, forKey: .fields) ?? []
        submit = try container.decode(PanelAction.self, forKey: .submit)
        guard submit.action != nil else {
            throw DecodingError.dataCorruptedError(forKey: .submit, in: container, debugDescription: "A form's submit needs an action")
        }
        cancel = container.lossy(forKey: .cancel)
    }
}

/// Clears a form back to the tree's values.
public struct PanelCancel: Codable, Hashable, Sendable {
    public var title: String
}

public enum PanelInputKind: String, Codable, Hashable, Sendable, CaseIterable {
    case text, textarea, picker, segmented, toggle
    /// A date, or a date and time with `time` (206, #1420).
    case date
}

/// A form field; a kind this build doesn't know is `.unknown`.
public enum PanelFormField: Hashable, Sendable {
    case input(PanelInput)
    case unknown(kind: String, raw: JSONValue)
}

extension PanelFormField: Codable {
    public init(from decoder: any Decoder) throws {
        let (kind, raw) = try PanelKinded.read(decoder)
        if let kind = PanelInputKind(rawValue: kind), let input = try? PanelInput(kind: kind, from: decoder) {
            self = .input(input)
        } else {
            self = .unknown(kind: kind, raw: raw)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .input(let input): try input.encode(to: encoder)
        case .unknown(_, let raw): try raw.encode(to: encoder)
        }
    }
}

/// One input of a form. `value`: a string for every kind but toggle, a bool for toggle. A date's value is `yyyy-MM-dd`, or
/// with `time` an ISO 8601 date and time (`PanelDate`); either reads as written.
public struct PanelInput: Codable, Hashable, Sendable, Identifiable {
    public var kind: PanelInputKind
    public var id: String
    public var label: String
    public var placeholder: String?
    public var value: JSONValue?
    /// Picker and segmented choices.
    public var options: [PanelOption]?
    public var required: Bool?
    public var disabled: Bool?
    /// A footnote under the field.
    public var help: String?
    /// A validation message under the field.
    public var error: String?
    /// Date fields: pick a time too (206, #1420).
    public var time: Bool?

    private enum CodingKeys: String, CodingKey { case kind, id, label, placeholder, value, options, required, disabled, help, error, time }

    init(kind: PanelInputKind, from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.kind = kind
        id = try container.decode(String.self, forKey: .id)
        label = try container.decode(String.self, forKey: .label)
        placeholder = container.lossy(forKey: .placeholder)
        let raw: JSONValue? = container.lossy(forKey: .value)
        value = switch kind {
        case .toggle: raw?.boolValue.map(JSONValue.bool)
        case .text, .textarea, .picker, .segmented, .date: raw?.stringValue.map(JSONValue.string)
        }
        options = container.decodeLossyList(PanelOption.self, forKey: .options)
        required = container.lossy(forKey: .required)
        disabled = container.lossy(forKey: .disabled)
        help = container.lossy(forKey: .help)
        error = container.lossy(forKey: .error)
        time = container.lossy(forKey: .time)
    }

    public init(from decoder: any Decoder) throws {
        let (kind, _) = try PanelKinded.read(decoder)
        guard let kind = PanelInputKind(rawValue: kind) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown field kind \(kind)"))
        }
        try self.init(kind: kind, from: decoder)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(label, forKey: .label)
        try container.encodeIfPresent(placeholder, forKey: .placeholder)
        try container.encodeIfPresent(value, forKey: .value)
        try container.encodeIfPresent(options, forKey: .options)
        try container.encodeIfPresent(required, forKey: .required)
        try container.encodeIfPresent(disabled, forKey: .disabled)
        try container.encodeIfPresent(help, forKey: .help)
        try container.encodeIfPresent(error, forKey: .error)
        try container.encodeIfPresent(time, forKey: .time)
    }
}

// MARK: - Grid and board

public struct PanelGrid: Codable, Hashable, Sendable {
    public var tiles: [PanelTile]

    private enum CodingKeys: String, CodingKey { case tiles }

    public init(from decoder: any Decoder) throws {
        tiles = try decoder.container(keyedBy: CodingKeys.self).decodeLossyList(PanelTile.self, forKey: .tiles) ?? []
    }
}

/// A grid tile or a board card.
public struct PanelTile: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var subtitle: String?
    public var icon: PanelIcon?
    public var badges: [PanelBadge]?
    /// Cards only.
    public var accessories: [PanelAccessory]?
    public var actions: [PanelAction]?
    public var disabled: Bool?
    /// Cards only (234, #1566), as a row's: one of detail, form, empty, loading or error.
    public var detail: PanelNode?
    /// Cards only (234, #1566): the program draws the detail when the card is selected (a `detail` input with its id).
    public var lazyDetail: Bool?

    private enum CodingKeys: String, CodingKey {
        case id, title, subtitle, icon, badges, accessories, actions, disabled, detail, lazyDetail
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        subtitle = container.lossy(forKey: .subtitle)
        icon = container.lossy(forKey: .icon)
        badges = container.decodeLossyList(PanelBadge.self, forKey: .badges)
        accessories = container.decodeLossyList(PanelAccessory.self, forKey: .accessories)
        actions = container.decodeLossyList(PanelAction.self, forKey: .actions)
        disabled = container.lossy(forKey: .disabled)
        detail = container.lossy(forKey: .detail)
        lazyDetail = container.lossy(forKey: .lazyDetail)
    }
}

public struct PanelBoard: Codable, Hashable, Sendable {
    /// The callback id a card move runs (`PanelUserInput.move`); nil = cards don't move.
    public var move: String?
    public var columns: [PanelColumn]

    private enum CodingKeys: String, CodingKey { case move, columns }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        move = container.lossy(forKey: .move)
        columns = container.decodeLossyList(PanelColumn.self, forKey: .columns) ?? []
    }
}

public struct PanelColumn: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var tint: String?
    /// Shown as "count/limit", in `attention` when over.
    public var limit: Int?
    /// False refuses drops; nil = true.
    public var droppable: Bool?
    public var emptyText: String?
    public var cards: [PanelTile]

    private enum CodingKeys: String, CodingKey { case id, title, tint, limit, droppable, emptyText, cards }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        tint = container.lossyTint(forKey: .tint)
        limit = container.lossy(forKey: .limit)
        droppable = container.lossy(forKey: .droppable)
        emptyText = container.lossy(forKey: .emptyText)
        cards = container.decodeLossyList(PanelTile.self, forKey: .cards) ?? []
    }
}

// MARK: - Empty, loading, error

public struct PanelEmpty: Codable, Hashable, Sendable {
    public var symbol: String?
    public var title: String
    public var message: String?
    public var action: PanelAction?

    private enum CodingKeys: String, CodingKey { case symbol, title, message, action }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        symbol = container.lossy(forKey: .symbol)
        title = try container.decode(String.self, forKey: .title)
        message = container.lossy(forKey: .message)
        action = container.lossy(forKey: .action)
    }
}

public struct PanelLoading: Codable, Hashable, Sendable {
    public var title: String?

    private enum CodingKeys: String, CodingKey { case title }

    public init(from decoder: any Decoder) throws {
        title = try decoder.container(keyedBy: CodingKeys.self).lossy(forKey: .title)
    }
}

/// An error the program drew (not a failed run: that is `PanelView.error`).
public struct PanelErrorState: Codable, Hashable, Sendable {
    public var title: String
    public var message: String?
    /// Shows Retry, which reruns the last input.
    public var retry: Bool?

    private enum CodingKeys: String, CodingKey { case title, message, retry }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decode(String.self, forKey: .title)
        message = container.lossy(forKey: .message)
        retry = container.lossy(forKey: .retry)
    }
}
