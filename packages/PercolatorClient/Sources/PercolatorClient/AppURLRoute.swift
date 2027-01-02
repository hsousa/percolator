import Foundation
import PercolatorProtocol

/// What a URL opened with the app asks for (#110): a session of any host this device knows
/// (`<scheme>://session?id=<host:local>`, the Mac menu bar helper's rows and the issue extensions, #1709), an issue's session
/// or New Session on it (`<scheme>://issue?url=<address>`, #1709), a job window of its build queue
/// (`<scheme>://slot-job?id=<pool>:<seq>`, #707), the project of a git remote (`<scheme>://open?remote=<remote>`, #1411),
/// or anything else, which goes to Add Host (it
/// shows a pairing link, or why the link can't be used). Pure. `scheme` is the app's own (`PairingLink.debugScheme` or
/// `.releaseScheme`, chosen by the app's configuration).
public enum AppURLRoute: Equatable, Sendable {
    /// Which host has it: `HostsStore.target(of:isSettled:)`.
    case session(SessionID)
    /// A GitHub issue: its session, else New Session filled in, which the person still has to send.
    case issue(WorkItem)
    /// This Mac's xcslot job `<pool>:<seq>` (`<scheme>://slot-job?id=<pool>:<seq>`, the helper's queue rows, #707).
    case slotJob(String)
    /// A local session and one of its simulator tabs, by device (`<scheme>://session?id=…&simulator=<udid>`, the
    /// helper's Show in Session). Only ever selects a tab the session already has.
    case simulator(SessionID, udid: String)
    /// The project(s) holding a git remote (`<scheme>://open?remote=<remote>`, #1411): a `host/owner/repo`, an `owner/repo`
    /// (github.com), a remote URL or a repository web page, read by `RemoteKey`. Resolved by `GitRemoteRoute`.
    case openRemote(RemoteRequest)
    /// A booted simulator in This Mac's build queue (`<scheme>://build-queue?simulator=<udid>`, the helper's high-CPU
    /// notification, #1573).
    case queueSimulator(String)
    case addHost(String)
    case ignored

    /// The longest session id a link may carry: real ids are far shorter, and a hostile link gets no further.
    public static let maxIDLength = 256

    public static func sessionURL(_ id: SessionID, scheme: String) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "session"
        components.queryItems = [URLQueryItem(name: "id", value: id.description)]
        // Every part is set and plain: a URL always results.
        return components.url!
    }

    public static func issueURL(_ item: WorkItem, scheme: String) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "issue"
        components.queryItems = [URLQueryItem(name: "url", value: item.url)]
        // Every part is set; the value is percent-encoded: a URL always results.
        return components.url!
    }

    public static func simulatorURL(_ id: SessionID, udid: String, scheme: String) -> URL {
        var components = URLComponents(url: sessionURL(id, scheme: scheme), resolvingAgainstBaseURL: false)!
        components.queryItems?.append(URLQueryItem(name: "simulator", value: udid))
        return components.url!
    }

    public static func openRemoteURL(_ remote: String, scheme: String) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "remote", value: remote)]
        // Every part is set; the value is percent-encoded: a URL always results.
        return components.url!
    }

    public static func queueSimulatorURL(_ udid: String, scheme: String) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "build-queue"
        components.queryItems = [URLQueryItem(name: "simulator", value: udid)]
        // Every part is set; the value is percent-encoded: a URL always results.
        return components.url!
    }

    public static func slotJobURL(_ jobID: String, scheme: String) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "slot-job"
        components.queryItems = [URLQueryItem(name: "id", value: jobID)]
        // Every part is set and plain: a URL always results.
        return components.url!
    }

    /// `localHost` is the local daemon's host id once known; another host's simulator is ignored. Before the daemon
    /// answered (nil) the id is taken as given (`PendingRoutes.takeSelection` resolves it against known hosts).
    public static func parse(_ url: URL, localHost: HostID?, scheme: String) -> AppURLRoute {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return .addHost(url.absoluteString) }
        if components.host?.lowercased() == "slot-job" {
            guard components.scheme?.lowercased() == scheme, let items = components.queryItems, items.count == 1,
                  items[0].name == "id", let value = items[0].value, isJobID(value) else { return .ignored }
            return .slotJob(value)
        }
        if components.host?.lowercased() == "build-queue" {
            guard components.scheme?.lowercased() == scheme, let items = components.queryItems, items.count == 1,
                  items[0].name == "simulator", let udid = items[0].value, UUID(uuidString: udid) != nil else { return .ignored }
            return .queueSimulator(udid)
        }
        if components.host?.lowercased() == "issue" {
            guard components.scheme?.lowercased() == scheme, let items = components.queryItems, items.count == 1, items[0].name == "url",
                  let item = items[0].value.flatMap({ WorkItemRecognizer.item(for: $0) }), item.tracker == .github else { return .ignored }
            return .issue(item)
        }
        if components.host?.lowercased() == "open" {
            guard components.scheme?.lowercased() == scheme, let items = components.queryItems, items.count == 1,
                  items[0].name == "remote", let value = items[0].value, let remote = RemoteRequest(parsing: value) else { return .ignored }
            return .openRemote(remote)
        }
        guard components.host?.lowercased() == "session" else { return .addHost(url.absoluteString) }
        guard components.scheme?.lowercased() == scheme, let items = components.queryItems, (1...2).contains(items.count),
              items[0].name == "id", let value = items[0].value, isPlainID(value),
              let id = SessionID(string: value) else { return .ignored }
        guard items.count == 2 else { return .session(id) }
        if let localHost, id.host != localHost { return .ignored }
        guard items[1].name == "simulator", let udid = items[1].value, UUID(uuidString: udid) != nil else { return .ignored }
        return .simulator(id, udid: udid)
    }

    /// `<pool>:<seq>`: a bounded ASCII pool name (letters, digits, `-`, `_`) and a UInt64 seq.
    public static func isJobID(_ value: String) -> Bool {
        guard value.count <= maxIDLength else { return false }
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty,
              parts[0].unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_") }),
              parts[1].unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }), UInt64(parts[1]) != nil else { return false }
        return true
    }

    /// Bounded, with no whitespace, control or format (bidi) characters: an id the daemon could have minted.
    private static func isPlainID(_ value: String) -> Bool {
        guard value.count <= maxIDLength else { return false }
        let disallowed = CharacterSet.whitespacesAndNewlines.union(.controlCharacters).union(.illegalCharacters)
        return value.unicodeScalars.allSatisfy { !disallowed.contains($0) && $0.properties.generalCategory != .format }
    }
}
