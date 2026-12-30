import Foundation
import PercolatorProtocol

/// A panel's `panel.json` (ADR 0050): what the folder's program is and how to run it. Parsed by `parse`, never by a
/// synthesized decoder: an unknown key is ignored, a missing or bad required one is a `PanelManifestError` naming it.
struct PanelManifest: Sendable, Equatable {
    static let fileName = "panel.json"
    /// A `panel.json` larger than this isn't read.
    static let maxBytes = 64 * 1024
    static let defaultTimeout: Duration = .seconds(30)
    /// The longest `timeout` a manifest may ask for; a larger one is capped to it.
    static let maxTimeout: Duration = .seconds(120)

    /// The view tree API the program prints (`PanelTree.panelAPI`): 1 ... `PanelTree.currentAPI`.
    var panelAPI: Int
    var title: String
    var symbol: String?
    /// The program and its arguments, never a shell line. A first element holding a `/` is a path inside the panel's
    /// folder (`./panel.py`); a bare name is looked up on `PATH` (`python3`).
    var run: [String]
    /// When the tab reruns on its own (#1418): interval, hidden mode, watched paths, session events.
    var refresh: PanelRefreshSpec = .none
    var timeout: Duration
    /// Declared props by name (`PanelPropsSpec`, ADR 0055), nil when there are none.
    var props: [PanelProp]?
    /// Extra words the palette matches (#1428).
    var words: [String]?
    /// `capabilities` as written (trimmed, duplicates dropped): the effectful verbs its clicks may run (#1478). Required:
    /// `[]` declares none.
    var capabilities: [String] = []
    /// `context` as written (trimmed, duplicates dropped): the Percolator state the program reads (#1479).
    var context: [String] = []
    /// `images`: the program answers `image` events, saying how to fetch a picture its Markdown names (#1663, ADR 0071).
    var images = false

    /// The `context` fields this Percolator knows.
    var contextFields: Set<PanelContextField> { Set(context.compactMap(PanelContextField.init(rawValue:))) }

    /// Names in `context` this Percolator has no field for: ignored, warned by `panel.check`.
    var unknownContext: [String] { context.filter { PanelContextField(rawValue: $0) == nil } }

    /// What a run gets as `props`: each declared one's default, or the nearest value set in Settings that fits (`saved`,
    /// `PanelOverrideSet.savedProps`), then the tab's `own` by key.
    func props(saved: [[String: JSONValue]], own: [String: JSONValue]?) -> [String: JSONValue] {
        let declared = Dictionary(uniqueKeysWithValues: (props ?? []).map { prop in (prop.name, prop.value(nearest: saved.map { $0[prop.name] })) })
        return declared.merging(own ?? [:]) { _, own in own }
    }

    /// The verbs that need declaring (`PanelCommand.Verb.needsCapability`) this manifest declares.
    var allowed: Set<PanelCommand.Verb> {
        Set(capabilities.compactMap(PanelCommand.Verb.init(rawValue:)).filter(\.needsCapability))
    }

    /// Names in `capabilities` this Percolator has no verb for (a typo, a newer verb): ignored, warned by `panel.check`.
    var unknownCapabilities: [String] {
        capabilities.filter { PanelCommand.Verb(rawValue: $0) == nil }
    }

    static func parse(_ data: Data) throws(PanelManifestError) -> PanelManifest {
        guard data.count <= maxBytes else { throw .invalid("panel.json is larger than \(maxBytes / 1024) KB") }
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: data), case .object(let object) = value else {
            throw .invalid("panel.json isn't a JSON object")
        }
        guard case .number(let api)? = object["panelAPI"], api == api.rounded(), api >= 1, api <= Double(Int32.max) else {
            throw .invalid("panel.json needs a whole-number panelAPI")
        }
        guard Int(api) <= PanelTree.currentAPI else { throw .newerAPI(Int(api)) }
        guard case .string(let rawTitle)? = object["title"], let title = clean(rawTitle, limit: 200) else {
            throw .invalid("panel.json needs a title")
        }
        let run = try parseRun(object["run"])
        var manifest = PanelManifest(panelAPI: Int(api), title: title, run: run, timeout: defaultTimeout)
        manifest.capabilities = try parseCapabilities(object["capabilities"])
        if case .string(let symbol)? = object["symbol"] { manifest.symbol = clean(symbol, limit: 100) }
        manifest.refresh = try PanelRefreshSpec.parse(object["refresh"])
        manifest.context = try parseContext(object["context"])
        // Reading a field reruns on its event, whether or not `refresh.on` names it.
        manifest.refresh.on.formUnion(manifest.contextFields.map(\.event))
        if let images = object["images"], images != .null {
            guard case .bool(let answers) = images else { throw .invalid("panel.json's images is true or false") }
            manifest.images = answers
        }
        if let timeout = object["timeout"] {
            guard case .number(let seconds) = timeout, seconds.isFinite, seconds > 0 else {
                throw .invalid("panel.json's timeout is a number of seconds above 0")
            }
            // Capped as a Double first: a huge value would trap converting to Int64.
            let capped = min(seconds, Double(maxTimeout.components.seconds))
            manifest.timeout = .milliseconds(Int64((capped * 1000).rounded(.up)))
        }
        manifest.props = try PanelPropsSpec.parse(object["props"])
        if case .array(let words)? = object["words"] {
            let kept = words.compactMap { $0.stringValue.flatMap { clean($0, limit: 100) } }
            manifest.words = kept.isEmpty ? nil : Array(kept.prefix(32))
        }
        return manifest
    }

    /// `run`: a non-empty list of strings (a single string is a one-element list), none empty or holding a NUL.
    private static func parseRun(_ value: JSONValue?) throws(PanelManifestError) -> [String] {
        let parts: [JSONValue] = switch value {
        case .string(let program)?: [.string(program)]
        case .array(let parts)?: parts
        default: []
        }
        let run = parts.compactMap(\.stringValue)
        guard !run.isEmpty, run.count == parts.count, run.count <= 64, !run[0].isEmpty, !run.contains(where: { $0.contains("\0") }) else {
            throw .invalid("panel.json's run is the program and its arguments, as a list of strings")
        }
        return run
    }

    /// `capabilities`: a list of verb names (<= 32, each <= 100 characters), duplicates dropped. Missing is an error, so an
    /// author always says what the panel's buttons reach.
    private static func parseCapabilities(_ value: JSONValue?) throws(PanelManifestError) -> [String] {
        guard let value else {
            throw .invalid("panel.json needs capabilities: the verbs its buttons run, [] for none")
        }
        guard case .array(let items) = value, items.count <= 32 else {
            throw .invalid("panel.json's capabilities is a list of verb names")
        }
        var names: [String] = []
        for item in items {
            guard let name = item.stringValue.flatMap({ clean($0, limit: 100) }) else {
                throw .invalid("panel.json's capabilities is a list of verb names")
            }
            if !names.contains(name) { names.append(name) }
        }
        return names
    }

    /// `context`: an optional list of field names (<= 16, each <= 100 characters), duplicates dropped.
    private static func parseContext(_ value: JSONValue?) throws(PanelManifestError) -> [String] {
        guard let value, value != .null else { return [] }
        guard case .array(let items) = value, items.count <= 16 else {
            throw .invalid("panel.json's context is a list of names (sessions, tabs)")
        }
        var names: [String] = []
        for item in items {
            guard let name = item.stringValue.flatMap({ clean($0, limit: 100) }) else {
                throw .invalid("panel.json's context is a list of names (sessions, tabs)")
            }
            if !names.contains(name) { names.append(name) }
        }
        return names
    }

    /// `text` trimmed, nil when empty, longer than `limit` or holding a control character.
    static func clean(_ text: String, limit: Int) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= limit,
            !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        return trimmed
    }
}

/// Why a panel folder can't run: shown as the run's error.
enum PanelManifestError: Error, Sendable, Equatable {
    case missing
    case invalid(String)
    /// The manifest asks for a view tree API this daemon doesn't know.
    case newerAPI(Int)

    var isNewerAPI: Bool {
        if case .newerAPI = self { return true }
        return false
    }

    var message: String {
        switch self {
        case .missing: "The panel's folder has no panel.json"
        case .invalid(let message): message
        case .newerAPI(let api): "This panel needs a newer Percolator (panelAPI \(api))"
        }
    }
}
