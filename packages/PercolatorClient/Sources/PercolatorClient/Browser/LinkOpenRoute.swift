import Foundation
import PercolatorProtocol

/// Where a clicked link opens: the session's browser or the system's (#256). A client preference (the Mac app's
/// `UserDefaults`), never daemon state.
public enum LinkOpenMode: String, CaseIterable, Sendable {
    case sessionBrowser, systemBrowser

    /// The `UserDefaults` / `@AppStorage` key.
    public static let storageKey = "linkOpenMode"
    public static let `default`: LinkOpenMode = .sessionBrowser

    /// The mode stored as `raw`; the default for nothing or a string this build doesn't know.
    public init(stored raw: String?) {
        self = raw.flatMap(LinkOpenMode.init(rawValue:)) ?? Self.default
    }
}

/// What a clicked link does (#256). Pure.
public enum LinkOpenRoute: Equatable, Sendable {
    case system(URL)
    /// Select the session's tab; `navigateTo` is set when its URL differs from the clicked one.
    case focusExisting(BrowserTabID, navigateTo: URL?)
    case openNew(URL)
    case ignore

    /// A non-http(s) or host-less link is ignored. Otherwise the target is `mode`, flipped by `commandDown`: system, or
    /// the session's browser, which reuses the first tab of the same origin (preferring one showing exactly `url`) and
    /// opens a new tab when none matches.
    public static func decide(url: URL, mode: LinkOpenMode, commandDown: Bool, tabs: [BrowserTab]) -> LinkOpenRoute {
        guard let origin = Origin(url) else { return .ignore }
        let toSystem = (mode == .systemBrowser) != commandDown
        if toSystem { return .system(url) }
        let sameOrigin = tabs.filter { URL(string: $0.url).flatMap(Origin.init) == origin }
        if let exact = sameOrigin.first(where: { BrowserURL.isSamePage($0.url, url.absoluteString) }) {
            return .focusExisting(exact.id, navigateTo: nil)
        }
        if let first = sameOrigin.first { return .focusExisting(first.id, navigateTo: url) }
        return .openNew(url)
    }

    /// Scheme, host and port, normalised: case-insensitive, default ports made explicit, IPv6 brackets dropped.
    private struct Origin: Equatable {
        let scheme: String
        let host: String
        let port: Int

        init?(_ url: URL) {
            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  let host = url.host(), !host.isEmpty else { return nil }
            self.scheme = scheme
            self.host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            port = url.port ?? (scheme == "https" ? 443 : 80)
        }
    }
}
