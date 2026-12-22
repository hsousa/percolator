import Foundation

/// How a panel prop is edited (`panel.json` `props.<name>.kind`, ADR 0055): the words of a panel form's fields. Added in
/// 218 (#1486).
public enum PanelPropKind: String, Codable, Hashable, Sendable, CaseIterable {
    case text, textarea, picker, toggle
}

/// One prop a panel's `panel.json` declares, for the form Open… shows and for Settings > Panels (ADR 0055). The value a run
/// gets is the default, then the one set in Settings, then the tab's own. Added in 218 (#1486).
public struct PanelProp: Codable, Hashable, Sendable, Identifiable {
    /// The longest name, in characters.
    public static let maxNameLength = 100
    /// The values set in Settings for one panel encode to at most this many bytes of JSON (what a tab's own props may).
    public static let maxValueBytes = PanelTab.maxJSONBytes

    public var name: String
    public var defaultValue: JSONValue
    public var kind: PanelPropKind
    /// Asked on the form when a person opens the panel; otherwise applied silently.
    public var ask: Bool
    public var label: String?
    /// A footnote under the field.
    public var help: String?
    /// A picker's choices.
    public var options: [PanelOption]?
    public var id: String { name }

    public init(
        name: String, defaultValue: JSONValue, kind: PanelPropKind = .text, ask: Bool = false, label: String? = nil, help: String? = nil,
        options: [PanelOption]? = nil
    ) {
        self.name = name
        self.defaultValue = defaultValue
        self.kind = kind
        self.ask = ask
        self.label = label
        self.help = help
        self.options = options
    }

    private enum CodingKeys: String, CodingKey { case name, defaultValue = "default", kind, ask, label, help, options }

    /// Tolerant: an unknown kind reads `text`, a missing default null, a malformed optional field nil.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        defaultValue = container.lossy(forKey: .defaultValue) ?? .null
        kind = container.lossy(forKey: .kind) ?? .text
        ask = container.lossy(forKey: .ask) ?? false
        label = container.lossy(forKey: .label)
        help = container.lossy(forKey: .help)
        options = container.decodeLossyList(PanelOption.self, forKey: .options)
    }

    /// The label, else the name.
    public var title: String { label ?? name }

    /// A name that can be a settings key's last part: not empty, short, no dot or control character.
    public static func isValid(name: String) -> Bool {
        !name.isEmpty && name.count <= maxNameLength && !name.contains(".")
            && !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    /// Whether `value` can be this prop's: a toggle takes a bool, a picker one of its options, a textarea a string, a text
    /// what its default is (anything for a null default). A saved value that doesn't fit is ignored.
    public func accepts(_ value: JSONValue) -> Bool {
        switch kind {
        case .toggle: value.boolValue != nil
        case .picker: value.stringValue.map { text in (options ?? []).contains { $0.value == text } } ?? false
        case .textarea: value.stringValue != nil
        case .text:
            switch (defaultValue, value) {
            case (_, .null): false
            case (.null, _), (.string, .string), (.number, .number), (.bool, .bool), (.array, .array), (.object, .object): true
            default: false
            }
        }
    }

    /// The value before a tab's own: `saved` (the one set in Settings) when it fits, else the default.
    public func value(saved: JSONValue?) -> JSONValue { value(nearest: [saved]) }

    /// The first of `saved` (nearest first: a project's value, then the host's, #1516) that fits, else the default.
    public func value(nearest saved: [JSONValue?]) -> JSONValue {
        saved.lazy.compactMap(\.self).first(where: accepts) ?? defaultValue
    }

    /// `value` as a field shows it: a string as itself, anything else as compact JSON.
    public static func text(of value: JSONValue) -> String {
        if case .string(let string) = value { return string }
        guard let data = try? PercolatorJSON.encoder().encode(value) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Typed `text` as a value this prop accepts, nil when it can't be one (letters for a number). A null default takes
    /// JSON where the text parses (`null` itself = the default), else the text. JSON reads with a keyboard's curly quotes too.
    public func parse(_ text: String) -> JSONValue? {
        let isText = kind == .textarea || kind == .picker || (kind == .text && defaultValue.stringValue != nil)
        if isText { return accepts(.string(text)) ? .string(text) : nil }
        let straight = text.replacing("\u{201C}", with: "\"").replacing("\u{201D}", with: "\"")
        for candidate in [text, straight] {
            guard let parsed = try? PercolatorJSON.decoder().decode(JSONValue.self, from: Data(candidate.utf8)) else { continue }
            if accepts(parsed) || (parsed == .null && defaultValue == .null) { return parsed }
        }
        return defaultValue == .null && kind == .text ? .string(text) : nil
    }
}
