import Foundation
import PercolatorProtocol

/// The JSON Schema subset `PanelSchema` uses, checked strictly (tests only): `keywords` lists every keyword it knows, and
/// `PanelSchemaTests` fails a schema using any other, so nothing a schema says goes unchecked here.
struct SchemaValidator {
    static let keywords: Set<String> = [
        "$schema", "$id", "$defs", "$ref", "title", "description", "examples", "type", "const", "enum", "properties",
        "required", "additionalProperties", "items", "minItems", "maxItems", "maxLength", "pattern", "minimum", "maximum",
        "exclusiveMinimum", "oneOf", "anyOf", "not", "dependentRequired",
    ]

    let root: JSONValue

    /// Why `value` doesn't match `schema` (the root when nil), one line per problem; empty = valid.
    func errors(_ value: JSONValue, against schema: JSONValue? = nil) -> [String] {
        var errors: [String] = []
        check(value, schema ?? root, "$", &errors)
        return errors
    }

    func resolve(_ schema: JSONValue) -> JSONValue {
        guard let ref = schema["$ref"]?.stringValue else { return schema }
        let name = String(ref.dropFirst("#/$defs/".count))
        return root["$defs"]?[name].map(resolve) ?? .null
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private func check(_ value: JSONValue, _ schema: JSONValue, _ path: String, _ errors: inout [String]) {
        let schema = resolve(schema)
        if schema == .null { return errors.append("\(path): unresolved reference") }
        if let types = schema["type"].map({ $0.arrayValue ?? [$0] })?.compactMap(\.stringValue), !types.contains(where: { Self.isType(value, $0) }) {
            return errors.append("\(path): not \(types.joined(separator: " or "))")
        }
        if let constant = schema["const"], constant != value { errors.append("\(path): not \(constant)") }
        if let values = schema["enum"]?.arrayValue, !values.contains(value) { errors.append("\(path): not one of the values") }
        if case .string(let text) = value {
            if let max = schema["maxLength"]?.intValue, text.count > max { errors.append("\(path): longer than \(max)") }
            if let pattern = schema["pattern"]?.stringValue, text.range(of: pattern, options: .regularExpression) == nil {
                errors.append("\(path): doesn't match \(pattern)")
            }
        }
        if case .number(let number) = value {
            if let min = schema["minimum"]?.doubleValue, number < min { errors.append("\(path): below \(min)") }
            if let max = schema["maximum"]?.doubleValue, number > max { errors.append("\(path): above \(max)") }
            if let min = schema["exclusiveMinimum"]?.doubleValue, number <= min { errors.append("\(path): not above \(min)") }
        }
        if case .array(let items) = value {
            if let min = schema["minItems"]?.intValue, items.count < min { errors.append("\(path): fewer than \(min) items") }
            if let max = schema["maxItems"]?.intValue, items.count > max { errors.append("\(path): more than \(max) items") }
            if let itemSchema = schema["items"] {
                for (index, item) in items.enumerated() { check(item, itemSchema, "\(path)[\(index)]", &errors) }
            }
        }
        if case .object(let object) = value {
            for name in schema["required"]?.arrayValue?.compactMap(\.stringValue) ?? [] where object[name] == nil {
                errors.append("\(path): missing \(name)")
            }
            let properties = schema["properties"]?.objectValue ?? [:]
            for (key, field) in object {
                if let fieldSchema = properties[key] {
                    check(field, fieldSchema, "\(path).\(key)", &errors)
                } else if schema["additionalProperties"] == .bool(false) {
                    errors.append("\(path): unknown key \(key)")
                } else if let others = schema["additionalProperties"], others.objectValue != nil {
                    check(field, others, "\(path).\(key)", &errors)
                }
            }
            for (key, needs) in schema["dependentRequired"]?.objectValue ?? [:] where object[key] != nil {
                for need in needs.arrayValue?.compactMap(\.stringValue) ?? [] where object[need] == nil {
                    errors.append("\(path): \(key) needs \(need)")
                }
            }
        }
        if let branches = schema["oneOf"]?.arrayValue {
            let results = branches.map { self.errors(value, against: $0) }
            let matching = results.filter(\.isEmpty).count
            if matching != 1 {
                // The nearest branch's problems say what's wrong (e.g. the list's own, for a node of kind list).
                let nearest = results.filter { !$0.isEmpty }.min { $0.count < $1.count } ?? []
                errors.append("\(path): matches \(matching) of oneOf" + (matching == 0 ? " (nearest: \(nearest.joined(separator: "; ")))" : ""))
            }
        }
        if let branches = schema["anyOf"]?.arrayValue, !branches.contains(where: { self.errors(value, against: $0).isEmpty }) {
            errors.append("\(path): matches none of anyOf")
        }
        if let negated = schema["not"], self.errors(value, against: negated).isEmpty { errors.append("\(path): matches not") }
    }

    private static func isType(_ value: JSONValue, _ type: String) -> Bool {
        switch (type, value) {
        case ("string", .string), ("boolean", .bool), ("number", .number), ("object", .object), ("array", .array), ("null", .null): true
        case ("integer", .number(let number)): number == number.rounded()
        default: false
        }
    }
}

/// Values a schema describes (tests only): `full` = every property, one item per list, down to `depth`; else the fewest a
/// value needs. Examples win over anything else, so a schema's examples are what the decoders are fed.
struct SchemaSamples {
    let validator: SchemaValidator
    var depthLimit = 6

    func sample(_ schema: JSONValue, full: Bool, depth: Int = 0) -> JSONValue {
        let schema = validator.resolve(schema)
        let full = full && depth < depthLimit
        if let example = schema["examples"]?.arrayValue?.first { return example }
        if let constant = schema["const"] { return constant }
        if let first = schema["enum"]?.arrayValue?.first { return first }
        let type = schema["type"].flatMap { $0.arrayValue?.first ?? $0 }?.stringValue
        if type == nil, let first = schema["oneOf"]?.arrayValue?.first { return sample(first, full: full, depth: depth) }
        switch type {
        case "string": return .string("x")
        case "boolean": return .bool(true)
        case "integer", "number":
            return .number(schema["minimum"]?.doubleValue ?? schema["exclusiveMinimum"]?.doubleValue.map { $0 + 1 } ?? 1)
        case "array":
            let count = max(full ? 1 : 0, schema["minItems"]?.intValue ?? 0)
            return .array((0..<count).map { _ in sample(schema["items"] ?? .null, full: full, depth: depth + 1) })
        case "object":
            return .object(object(schema, keys: keys(of: schema, full: full), depth: depth, full: full))
        default: return .null
        }
    }

    /// An object of `schema` holding exactly `keys` (plus what they need), each sampled.
    func object(_ schema: JSONValue, keys: Set<String>, depth: Int, full: Bool) -> [String: JSONValue] {
        let properties = validator.resolve(schema)["properties"]?.objectValue ?? [:]
        var object: [String: JSONValue] = [:]
        for key in keys { object[key] = sample(properties[key] ?? .null, full: full, depth: depth + 1) }
        return object
    }

    /// The keys a sample holds: all (`full`) or the required ones; then each `oneOf`/`anyOf` of required lists satisfied
    /// by exactly one branch, `dependentRequired` met, and a `not` of required keys avoided.
    func keys(of schema: JSONValue, full: Bool, adding extra: String? = nil) -> Set<String> {
        let schema = validator.resolve(schema)
        var keys = Set(schema["required"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        if full { keys.formUnion((schema["properties"]?.objectValue ?? [:]).keys) }
        if let extra { keys.insert(extra) }
        for combinator in ["oneOf", "anyOf"] {
            let branches = (schema[combinator]?.arrayValue ?? []).map { Set($0["required"]?.arrayValue?.compactMap(\.stringValue) ?? []) }
            guard !branches.isEmpty else { continue }
            // The branch of the key being added wins, else the first one already met, else the first.
            let chosen = branches.first { extra != nil && $0.contains(extra!) } ?? branches.first { $0.isSubset(of: keys) } ?? branches[0]
            if combinator == "oneOf" { for other in branches where other != chosen { keys.subtract(other.subtracting(chosen)) } }
            keys.formUnion(chosen)
        }
        for (key, needs) in schema["dependentRequired"]?.objectValue ?? [:] where keys.contains(key) {
            keys.formUnion(needs.arrayValue?.compactMap(\.stringValue) ?? [])
        }
        if let excluded = schema["not"]?["required"]?.arrayValue?.compactMap(\.stringValue), Set(excluded).isSubset(of: keys) {
            keys.remove(excluded.last { $0 != extra } ?? excluded[0])
        }
        return keys
    }
}
