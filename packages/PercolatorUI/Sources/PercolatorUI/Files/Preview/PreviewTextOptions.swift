import Foundation
import Observation

/// A text preview's language (#1172): the one its path suggests, none (Plain Text, no highlighting), or a picked one.
public enum PreviewLanguageChoice: Hashable, Sendable, Codable {
    case detected
    case plain
    /// A canonical `Languages` name.
    case language(String)
}

/// The language pop-up of a text preview's status strip (#1172): "Detected: <language>" (disabled), then Plain Text and
/// every language with a grammar, the current one checked. Picking re-highlights; Plain Text = no highlighting.
public struct PreviewLanguageMenu: Equatable, Sendable {
    public struct Item: Equatable, Sendable, Identifiable {
        /// A canonical language; nil = Plain Text.
        public let language: String?
        public let title: String
        public let isCurrent: Bool
        public var id: String { language ?? "plain" }
    }

    /// The first, disabled row.
    public let detectedTitle: String
    /// Plain Text, then every language by title.
    public let items: [Item]
    /// The pop-up's own label: the current language's name.
    public let title: String
    /// What highlights the text: a canonical language, nil = plain.
    public let language: String?

    public init(path: String, choice: PreviewLanguageChoice) {
        let detected = Self.detected(path: path)
        let language = Self.resolve(choice, path: path)
        let plain = String(localized: "Plain Text", bundle: #bundle)
        detectedTitle = String(localized: "Detected: \(detected.flatMap(Languages.label(for:)) ?? plain)", bundle: #bundle)
        items = [Item(language: nil, title: plain, isCurrent: language == nil)]
            + Self.languages.map { Item(language: $0.0, title: $0.1, isCurrent: $0.0 == language) }
        title = language.flatMap(Languages.label(for:)) ?? plain
        self.language = language
    }

    /// Every language with its title, by title (built once: the strip's body runs on every caret move).
    private static let languages: [(String, String)] = Languages.all.map { ($0, Languages.label(for: $0) ?? $0) }
        .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }

    /// The canonical language `path` suggests (nil: none of ours).
    public static func detected(path: String) -> String? {
        Languages.canonical(DiffPresentation.language(forPath: path)).flatMap(known)
    }

    /// What highlights a file at `path` under `choice`: a canonical language with a grammar, nil = plain.
    public static func resolve(_ choice: PreviewLanguageChoice, path: String) -> String? {
        switch choice {
        case .detected: detected(path: path)
        case .plain: nil
        case .language(let name): Languages.canonical(name).flatMap(known)
        }
    }

    /// A canonical language we ship a grammar for (`Languages.all`).
    private static func known(_ canonical: String) -> String? { Languages.all.contains(canonical) ? canonical : nil }

    /// The choice a pick (`language`, nil = Plain Text) is kept as: the detected language is `.detected` (the tab keeps
    /// following the file's kind), Plain Text over a file with no language too.
    public static func choice(picking language: String?, path: String) -> PreviewLanguageChoice {
        if language == detected(path: path) { return .detected }
        return language.map(PreviewLanguageChoice.language) ?? .plain
    }
}

/// Each preview tab's language and wrap on this client (#1172), kept in `UserDefaults` across relaunch, never sent to a
/// daemon. Keyed by the tab's host-qualified id and its path (a tab never changes file; an entry for another path is
/// another file's). The newest `limit` tabs (set or shown, `touch`) are kept: a closed tab's entry ages out (the client
/// can't see every host's tabs close). Wrap follows the `wrapDefaultKey` preference (observed) until set on the tab.
@MainActor @Observable
public final class PreviewTextOptions {
    /// The preference new tabs wrap by (Settings > General); absent = `wrapDefault`.
    public static let wrapDefaultKey = "previewWrapLines"
    public static let wrapDefault = true
    static let storageKey = "previewTextOptions"
    static let limit = 200

    struct Entry: Codable, Equatable {
        var tab: String
        var path: String
        var language: PreviewLanguageChoice?
        var wraps: Bool?
    }

    /// Oldest first.
    private var entries: [Entry]
    @ObservationIgnored private let defaults: UserDefaults?
    /// The preference (`wrapDefaultKey`), kept current as it changes.
    public private(set) var wrapsByDefault: Bool
    @ObservationIgnored private var preferenceObserver: NSObjectProtocol?

    /// `defaults` nil: kept in memory only (UI tests).
    public init(defaults: UserDefaults?) {
        self.defaults = defaults
        entries = defaults?.data(forKey: Self.storageKey).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
        wrapsByDefault = Self.preference(defaults)
        guard let defaults else { return }
        preferenceObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = Self.preference(self.defaults)
                if now != self.wrapsByDefault { self.wrapsByDefault = now }
            }
        }
    }

    isolated deinit {
        if let preferenceObserver { NotificationCenter.default.removeObserver(preferenceObserver) }
    }

    private static func preference(_ defaults: UserDefaults?) -> Bool {
        (defaults?.object(forKey: wrapDefaultKey) as? Bool) ?? wrapDefault
    }

    public func language(tab: String, path: String) -> PreviewLanguageChoice {
        entry(tab: tab, path: path)?.language ?? .detected
    }

    public func wraps(tab: String, path: String) -> Bool {
        entry(tab: tab, path: path)?.wraps ?? wrapsByDefault
    }

    public func setLanguage(_ language: PreviewLanguageChoice, tab: String, path: String) {
        update(tab: tab, path: path) { $0.language = language }
    }

    public func setWraps(_ wraps: Bool, tab: String, path: String) {
        update(tab: tab, path: path) { $0.wraps = wraps }
    }

    /// The tab is shown: its entry (if any) becomes the newest, so an open tab never ages out.
    public func touch(tab: String, path: String) {
        guard let entry = entry(tab: tab, path: path), entries.last != entry else { return }
        update(tab: tab, path: path) { _ in }
    }

    private func entry(tab: String, path: String) -> Entry? {
        entries.last { $0.tab == tab }.flatMap { $0.path == path ? $0 : nil }
    }

    private func update(tab: String, path: String, _ change: (inout Entry) -> Void) {
        var entry = entry(tab: tab, path: path) ?? Entry(tab: tab, path: path)
        change(&entry)
        entries.removeAll { $0.tab == tab }
        entries.append(entry)
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
        if let defaults, let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: Self.storageKey) }
    }
}
