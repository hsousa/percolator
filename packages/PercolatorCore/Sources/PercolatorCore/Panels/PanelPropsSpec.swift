import Foundation
import PercolatorProtocol

/// `panel.json`'s `props` (#1486, ADR 0055): by name, a descriptor `{default, ask, kind, label, help, options}`, or any
/// value but an object, shorthand for a plain default. Strict, so an author sees a mistake at once; unknown keys are
/// ignored as everywhere in the manifest.
enum PanelPropsSpec {
    static let maxOptions = 100

    static func parse(_ value: JSONValue?) throws(PanelManifestError) -> [PanelProp]? {
        guard let value else { return nil }
        guard case .object(let declared) = value else { throw .invalid("panel.json's props is an object of props by name") }
        var props: [PanelProp] = []
        for (name, value) in declared.sorted(by: { $0.key < $1.key }) {
            guard PanelProp.isValid(name: name) else {
                throw .invalid("panel.json's prop names are 1 to \(PanelProp.maxNameLength) characters without a dot or a control character")
            }
            props.append(try prop(name, value))
        }
        return props.isEmpty ? nil : props
    }

    private static func prop(_ name: String, _ value: JSONValue) throws(PanelManifestError) -> PanelProp {
        guard case .object(let fields) = value else {
            return PanelProp(name: name, defaultValue: value, kind: value.boolValue == nil ? .text : .toggle)
        }
        guard let fallback = fields["default"] else {
            throw .invalid("panel.json's props.\(name) needs a default (an object default is written {\"default\": {...}})")
        }
        var prop = PanelProp(name: name, defaultValue: fallback, kind: fallback.boolValue == nil ? .text : .toggle)
        if let kind = fields["kind"] {
            guard let known = kind.stringValue.flatMap(PanelPropKind.init(rawValue:)) else {
                throw .invalid("panel.json's props.\(name).kind is one of \(PanelPropKind.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            prop.kind = known
        }
        if let ask = fields["ask"] {
            guard let ask = ask.boolValue else { throw .invalid("panel.json's props.\(name).ask is true or false") }
            prop.ask = ask
        }
        prop.label = try text(fields["label"], limit: 200, "\(name).label")
        prop.help = try text(fields["help"], limit: 500, "\(name).help")
        prop.options = try options(fields["options"], of: prop)
        guard prop.accepts(fallback) || (prop.kind == .text && fallback == .null) else {
            throw .invalid("panel.json's props.\(name).default doesn't fit its kind, \(prop.kind.rawValue)")
        }
        return prop
    }

    private static func text(_ value: JSONValue?, limit: Int, _ field: String) throws(PanelManifestError) -> String? {
        guard let value else { return nil }
        guard let text = value.stringValue.flatMap({ PanelManifest.clean($0, limit: limit) }) else {
            throw .invalid("panel.json's props.\(field) is a line of at most \(limit) characters")
        }
        return text
    }

    private static func options(_ value: JSONValue?, of prop: PanelProp) throws(PanelManifestError) -> [PanelOption]? {
        guard prop.kind == .picker else {
            guard value == nil else { throw .invalid("panel.json's props.\(prop.name).options needs kind picker") }
            return nil
        }
        let items = value?.arrayValue ?? []
        let options = items.compactMap { item -> PanelOption? in
            guard let value = item["value"]?.stringValue, let title = item["title"]?.stringValue.flatMap({ PanelManifest.clean($0, limit: 200) })
            else { return nil }
            return PanelOption(value: value, title: title, symbol: item["symbol"]?.stringValue)
        }
        guard !options.isEmpty, options.count == items.count, options.count <= maxOptions, Set(options.map(\.value)).count == options.count else {
            throw .invalid("panel.json's props.\(prop.name).options is a list of 1 to \(maxOptions) different {value, title}")
        }
        return options
    }
}
