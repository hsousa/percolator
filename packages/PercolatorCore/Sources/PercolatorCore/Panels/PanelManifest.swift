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
    /// Declared props with their defaults: a tab's own props replace them by key.
    var props: [String: JSONValue]?
    /// Extra words the palette matches (#1428).
    var words: [String]?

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
        if case .string(let symbol)? = object["symbol"] { manifest.symbol = clean(symbol, limit: 100) }
        manifest.refresh = try PanelRefreshSpec.parse(object["refresh"])
        if let timeout = object["timeout"] {
            guard case .number(let seconds) = timeout, seconds.isFinite, seconds > 0 else {
                throw .invalid("panel.json's timeout is a number of seconds above 0")
            }
            // Capped as a Double first: a huge value would trap converting to Int64.
            let capped = min(seconds, Double(maxTimeout.components.seconds))
            manifest.timeout = .milliseconds(Int64((capped * 1000).rounded(.up)))
        }
        if let props = object["props"] {
            guard case .object(let declared) = props else { throw .invalid("panel.json's props is an object of defaults") }
            manifest.props = declared.isEmpty ? nil : declared
        }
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

    /// `text` trimmed, nil when empty, longer than `limit` or holding a control character.
    private static func clean(_ text: String, limit: Int) -> String? {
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
