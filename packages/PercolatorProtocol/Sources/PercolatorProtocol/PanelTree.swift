import Foundation

/// One view tree a panel program printed (ADR 0050; component spec `docs/internals/panels.md`). Decoded tolerantly: a node,
/// toolbar item, form field or accessory of a kind this build doesn't know (or a known one that is malformed) decodes as
/// its `.unknown` case, kept for a round trip and drawn as a "needs a newer Percolator" placeholder; a bad entry of a list
/// is dropped, a bad optional field reads nil, a tint that isn't `#RRGGBB` reads nil. A new node kind or field is a wire
/// addition (`ProtocolVersion`). Added in 202 (#1416).
public struct PanelTree: Codable, Hashable, Sendable {
    /// The panel API version this build draws.
    public static let currentAPI = 1

    /// The API version the program wrote the tree for (`panel.json`'s `panelAPI`).
    public var panelAPI: Int
    /// The badge on the panel's tab.
    public var badge: PanelBadge?
    public var toolbar: [PanelToolbarItem]?
    public var body: PanelNode
    /// A callback run's one verb to run next under the same click (never `callback` or `refresh`); ignored on every other
    /// run. Malformed reads nil. Added in 207 (#1424).
    public var then: PanelVerb?
    /// True: the program printed what it fetched last and wants one more run at once, as a refresh. Ignored on
    /// the answer to a refresh, or to a detail the client asked for by itself. Malformed reads nil. Added in 251 (#1655).
    public var stale: Bool?

    private enum CodingKeys: String, CodingKey { case panelAPI, badge, toolbar, body, then, stale }

    /// A bare tree (tests); programs' trees only ever decode.
    init(panelAPI: Int = PanelTree.currentAPI, body: PanelNode) {
        self.panelAPI = panelAPI
        self.body = body
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        panelAPI = try container.decode(Int.self, forKey: .panelAPI)
        badge = container.lossy(forKey: .badge)
        toolbar = container.decodeLossyList(PanelToolbarItem.self, forKey: .toolbar)
        body = try container.decode(PanelNode.self, forKey: .body)
        then = container.lossy(forKey: .then)
        stale = container.lossy(forKey: .stale)
    }
}

/// A body or detail node. A kind this build doesn't know, or a known kind that doesn't decode, is `.unknown` with the raw
/// JSON it came as (encoded back unchanged).
public enum PanelNode: Hashable, Sendable {
    case list(PanelList)
    /// Added in 265 (#1567).
    case table(PanelTable)
    case detail(PanelDetail)
    case form(PanelForm)
    case grid(PanelGrid)
    case board(PanelBoard)
    case empty(PanelEmpty)
    case loading(PanelLoading)
    case error(PanelErrorState)
    case unknown(kind: String, raw: JSONValue)

    public var kind: String {
        switch self {
        case .list: "list"
        case .table: "table"
        case .detail: "detail"
        case .form: "form"
        case .grid: "grid"
        case .board: "board"
        case .empty: "empty"
        case .loading: "loading"
        case .error: "error"
        case .unknown(let kind, _): kind
        }
    }
}

extension PanelNode: Codable {
    public init(from decoder: any Decoder) throws {
        let (kind, raw) = try PanelKinded.read(decoder)
        let node: PanelNode? = switch kind {
        case "list": (try? PanelList(from: decoder)).map(PanelNode.list)
        case "table": (try? PanelTable(from: decoder)).map(PanelNode.table)
        case "detail": (try? PanelDetail(from: decoder)).map(PanelNode.detail)
        case "form": (try? PanelForm(from: decoder)).map(PanelNode.form)
        case "grid": (try? PanelGrid(from: decoder)).map(PanelNode.grid)
        case "board": (try? PanelBoard(from: decoder)).map(PanelNode.board)
        case "empty": (try? PanelEmpty(from: decoder)).map(PanelNode.empty)
        case "loading": (try? PanelLoading(from: decoder)).map(PanelNode.loading)
        case "error": (try? PanelErrorState(from: decoder)).map(PanelNode.error)
        default: nil
        }
        self = node ?? .unknown(kind: kind, raw: raw)
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .list(let value): try PanelKinded.write(value, kind: kind, to: encoder)
        case .table(let value): try PanelKinded.write(value, kind: kind, to: encoder)
        case .detail(let value): try PanelKinded.write(value, kind: kind, to: encoder)
        case .form(let value): try PanelKinded.write(value, kind: kind, to: encoder)
        case .grid(let value): try PanelKinded.write(value, kind: kind, to: encoder)
        case .board(let value): try PanelKinded.write(value, kind: kind, to: encoder)
        case .empty(let value): try PanelKinded.write(value, kind: kind, to: encoder)
        case .loading(let value): try PanelKinded.write(value, kind: kind, to: encoder)
        case .error(let value): try PanelKinded.write(value, kind: kind, to: encoder)
        case .unknown(_, let raw): try raw.encode(to: encoder)
        }
    }
}

/// A colour by meaning (`PanelTint.Role` in PercolatorUI). An unknown role decodes nil: the renderer draws neutral, and a
/// colour is never the only cue.
public enum PanelRole: String, Codable, Hashable, Sendable, CaseIterable {
    case neutral, info, success, attention, error, merged
}

/// How an action button looks. An unknown style decodes nil (a plain button).
public enum PanelActionStyle: String, Codable, Hashable, Sendable, CaseIterable {
    case primary, destructive
}

/// A capsule on a row, tile, card or the panel's tab: text plus a role or a tint.
public struct PanelBadge: Codable, Hashable, Sendable {
    public var text: String
    public var role: PanelRole?
    /// `#RRGGBB` (uppercased), else nil.
    public var tint: String?

    public init(text: String, role: PanelRole? = nil, tint: String? = nil) {
        self.text = text
        self.role = role
        self.tint = tint.flatMap(TintHex.normalized)
    }

    private enum CodingKeys: String, CodingKey { case text, role, tint }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = try container.decode(String.self, forKey: .text)
        role = container.lossy(forKey: .role)
        tint = container.lossyTint(forKey: .tint)
    }
}

/// An SF Symbol on a row, tile or card; `role` wins over `tint`.
public struct PanelIcon: Codable, Hashable, Sendable {
    public var symbol: String
    public var role: PanelRole?
    public var tint: String?

    private enum CodingKeys: String, CodingKey { case symbol, role, tint }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        symbol = try container.decode(String.self, forKey: .symbol)
        role = container.lossy(forKey: .role)
        tint = container.lossyTint(forKey: .tint)
    }
}

/// A daemon-owned verb and its arguments, as the program wrote them: `{"verb": "open.url", "url": …}`. Typed and validated
/// by the daemon when a person's click runs it (#1424); a client only reports which one was clicked.
public struct PanelVerb: Hashable, Sendable {
    public var verb: String
    /// Every other field.
    public var arguments: [String: JSONValue]

    public init(verb: String, arguments: [String: JSONValue] = [:]) {
        self.verb = verb
        self.arguments = arguments
    }
}

extension PanelVerb: Codable {
    public init(from decoder: any Decoder) throws {
        var fields = try [String: JSONValue](from: decoder)
        guard let verb = fields.removeValue(forKey: "verb")?.stringValue, !verb.isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "A panel action needs a verb"))
        }
        self.verb = verb
        arguments = fields
    }

    public func encode(to encoder: any Encoder) throws {
        var fields = arguments
        fields["verb"] = .string(verb)
        try fields.encode(to: encoder)
    }
}

/// A native confirmation shown before an action runs.
public struct PanelConfirm: Codable, Hashable, Sendable {
    public var title: String
    public var message: String?
    /// The confirming button's title; nil = the action's.
    public var button: String?
    /// The confirming button is destructive; nil = when the action's style is `destructive` (`isDestructive(for:)`).
    /// Added in 207 (#1424).
    public var destructive: Bool?

    public init(title: String, message: String? = nil, button: String? = nil, destructive: Bool? = nil) {
        self.title = title
        self.message = message
        self.button = button
        self.destructive = destructive
    }

    /// THE destructive rule for a confirmation of `action` (Mac and iOS).
    public func isDestructive(for action: PanelAction) -> Bool {
        destructive ?? (action.style == .destructive)
    }

    private enum CodingKeys: String, CodingKey { case title, message, button, destructive }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decode(String.self, forKey: .title)
        message = container.lossy(forKey: .message)
        button = container.lossy(forKey: .button)
        destructive = container.lossy(forKey: .destructive)
    }
}

/// A button: a toolbar button, a row/tile/card/detail action, an empty state's action, a form's submit. It runs its
/// `action`, or (206, #1420) opens its `form` in a sheet: then `action` may be absent and the form's submit runs instead.
public struct PanelAction: Codable, Hashable, Sendable {
    /// Toolbar buttons only (`panel-toolbar-<id>`); other actions are addressed by position.
    public var id: String?
    public var title: String
    public var symbol: String?
    public var style: PanelActionStyle?
    public var disabled: Bool?
    public var confirm: PanelConfirm?
    /// The verb a click runs; nil only on a button that opens `form`.
    public var action: PanelVerb?
    /// A form this button opens in a sheet (ignored on a form's own submit). Stored in a one-element list: a struct can't
    /// hold itself (a form's submit is an action).
    public var form: PanelForm? {
        get { sheet?.first }
        set { sheet = newValue.map { [$0] } }
    }

    private var sheet: [PanelForm]?

    private enum CodingKeys: String, CodingKey { case id, title, symbol, style, disabled, confirm, action, form }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = container.lossy(forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        symbol = container.lossy(forKey: .symbol)
        style = container.lossy(forKey: .style)
        disabled = container.lossy(forKey: .disabled)
        confirm = container.lossy(forKey: .confirm)
        let form: PanelForm? = container.lossy(forKey: .form)
        sheet = form.map { [$0] }
        action = form == nil ? try container.decode(PanelVerb.self, forKey: .action) : container.lossy(forKey: .action)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encodeIfPresent(symbol, forKey: .symbol)
        try container.encodeIfPresent(style, forKey: .style)
        try container.encodeIfPresent(disabled, forKey: .disabled)
        try container.encodeIfPresent(confirm, forKey: .confirm)
        try container.encodeIfPresent(action, forKey: .action)
        try container.encodeIfPresent(form, forKey: .form)
    }
}

/// One choice of a segmented control or picker (toolbar or form).
public struct PanelOption: Codable, Hashable, Sendable {
    public var value: String
    public var title: String
    public var symbol: String?
    /// Toolbar pickers only (260, #1656): the heading it is listed under, and its title there (`title` otherwise, and
    /// when the menu is closed).
    public var section: String?
    public var shortTitle: String?

    private enum CodingKeys: String, CodingKey { case value, title, symbol, section, shortTitle }

    public init(value: String, title: String, symbol: String? = nil, section: String? = nil, shortTitle: String? = nil) {
        self.value = value
        self.title = title
        self.symbol = symbol
        self.section = section
        self.shortTitle = shortTitle
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        value = try container.decode(String.self, forKey: .value)
        title = try container.decode(String.self, forKey: .title)
        symbol = container.lossy(forKey: .symbol)
        section = container.lossy(forKey: .section)
        shortTitle = container.lossy(forKey: .shortTitle)
    }
}

/// Dates in a tree are ISO 8601 strings (with or without fractional seconds), kept as written.
public enum PanelDate {
    public static func parse(_ text: String) -> Date? {
        (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            ?? (try? Date(text, strategy: Date.ISO8601FormatStyle()))
    }
}

/// The `{"kind": …}` envelope every kinded panel value shares.
enum PanelKinded {
    private struct KindKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(_ string: String) { stringValue = string }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    /// The value's `kind` ("" when missing or not a string) and its raw JSON.
    static func read(_ decoder: any Decoder) throws -> (kind: String, raw: JSONValue) {
        let raw = try JSONValue(from: decoder)
        return (raw["kind"]?.stringValue ?? "", raw)
    }

    static func write(_ value: some Encodable, kind: String, to encoder: any Encoder) throws {
        try value.encode(to: encoder)
        var container = encoder.container(keyedBy: KindKey.self)
        try container.encode(kind, forKey: KindKey("kind"))
    }
}

extension KeyedDecodingContainer {
    /// An optional field, tolerantly: absent, null or malformed reads nil.
    func lossy<T: Decodable>(forKey key: Key) -> T? {
        (try? decodeIfPresent(T.self, forKey: key)) ?? nil
    }

    /// A panel tint: `#RRGGBB` (uppercased), anything else nil.
    func lossyTint(forKey key: Key) -> String? {
        (lossy(forKey: key) as String?).flatMap(TintHex.normalized)
    }
}
