import Foundation
import PercolatorProtocol

/// What a URL opened with the app asks for (#110): a session of This Mac (`<scheme>://session?id=<host:local>`, the
/// menu bar helper's rows), or anything else, which goes to Add Host as before (it shows a pairing link, or why the
/// link can't be used). Pure.
enum AppURLRoute: Equatable {
    case session(SessionID)
    case addHost(String)
    case ignored

    #if DEBUG
    static let scheme = PairingLink.debugScheme
    #else
    static let scheme = PairingLink.releaseScheme
    #endif

    /// The longest session id a link may carry: real ids are far shorter, and a hostile link gets no further.
    static let maxIDLength = 256

    static func sessionURL(_ id: SessionID, scheme: String = AppURLRoute.scheme) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "session"
        components.queryItems = [URLQueryItem(name: "id", value: id.description)]
        // Every part is set and plain: a URL always results.
        return components.url!
    }

    /// `localHost` is This Mac's daemon's host id once known; another host's session is ignored. Before the daemon
    /// answered (nil) the id is taken as given (`takePendingSelection` resolves it against This Mac).
    static func parse(_ url: URL, localHost: HostID?, scheme: String = AppURLRoute.scheme) -> AppURLRoute {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.host?.lowercased() == "session" else { return .addHost(url.absoluteString) }
        guard components.scheme?.lowercased() == scheme, let items = components.queryItems, items.count == 1,
              items[0].name == "id", let value = items[0].value, isPlainID(value),
              let id = SessionID(string: value) else { return .ignored }
        if let localHost, id.host != localHost { return .ignored }
        return .session(id)
    }

    /// Bounded, with no whitespace, control or format (bidi) characters: an id the daemon could have minted.
    private static func isPlainID(_ value: String) -> Bool {
        guard value.count <= maxIDLength else { return false }
        let disallowed = CharacterSet.whitespacesAndNewlines.union(.controlCharacters).union(.illegalCharacters)
        return value.unicodeScalars.allSatisfy { !disallowed.contains($0) && $0.properties.generalCategory != .format }
    }
}
