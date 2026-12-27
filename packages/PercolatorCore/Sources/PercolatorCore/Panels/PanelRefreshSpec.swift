import Foundation
import PercolatorProtocol

/// A manifest's `refresh` (#1418, ADR 0050): a number of seconds (the interval), or
/// `{"every": s, "hidden": "backoff|always|paused", "watch": ["relative/path"], "on": ["git", "agent", "sessions", "tabs", "workItems"]}`. Absent: the
/// tab reruns only when opened, on toolbar changes and when its panel's folder changes.
struct PanelRefreshSpec: Sendable, Equatable {
    /// The shortest interval: a smaller `every` is raised to it.
    static let minimumInterval: Duration = .seconds(10)
    static let maxWatchPaths = 16

    /// Session events a panel may rerun on.
    enum Event: String, Sendable, CaseIterable {
        /// The session's git state changed (branch, HEAD, changes, ahead/behind).
        case git
        /// An agent of the session finished a turn.
        case agent
        /// A session of the project was added, archived or renamed, or its branch, status or an agent's status changed
        /// (#1479; implied by `context: ["sessions"]`).
        case sessions
        /// The session's tabs changed: opened, closed, moved or retitled (#1479; implied by `context: ["tabs"]`).
        case tabs
        /// A session on an issue came or went, in any project of the host (#1649; implied by `context: ["workItems"]`).
        case workItems
    }

    var every: Duration?
    var hidden: PanelRefreshMode = .backoff
    /// Checkout-relative paths whose changes rerun the tab (a folder covers everything under it; `.` is the checkout).
    var watch: [String] = []
    var on: Set<Event> = []

    static let none = PanelRefreshSpec()

    static func parse(_ value: JSONValue?) throws(PanelManifestError) -> PanelRefreshSpec {
        switch value {
        case nil, .null?: return .none
        case .number(let seconds)?: return PanelRefreshSpec(every: try interval(seconds))
        case .object(let object)?: return try parse(object)
        default: throw .invalid("panel.json's refresh is a number of seconds or an object")
        }
    }

    private static func parse(_ object: [String: JSONValue]) throws(PanelManifestError) -> PanelRefreshSpec {
        var spec = PanelRefreshSpec()
        if let every = object["every"] {
            guard case .number(let seconds) = every else { throw .invalid("panel.json's refresh.every is a number of seconds") }
            spec.every = try interval(seconds)
        }
        if let hidden = object["hidden"] {
            guard case .string(let raw) = hidden, let mode = PanelRefreshMode(rawValue: raw) else {
                throw .invalid("panel.json's refresh.hidden is backoff, always or paused")
            }
            spec.hidden = mode
        }
        if let watch = object["watch"] {
            guard case .array(let entries) = watch else { throw .invalid("panel.json's refresh.watch is a list of paths in the checkout") }
            let paths = entries.compactMap(\.stringValue)
            guard paths.count == entries.count, paths.count <= maxWatchPaths else {
                throw .invalid("panel.json's refresh.watch is at most \(maxWatchPaths) paths in the checkout")
            }
            spec.watch = try paths.map { path throws(PanelManifestError) in
                guard let clean = cleanPath(path) else { throw .invalid("panel.json's refresh.watch path \(path) isn't inside the checkout") }
                return clean
            }
        }
        if let on = object["on"] {
            guard case .array(let entries) = on else { throw .invalid("panel.json's refresh.on is a list of events (git, agent, sessions, tabs, workItems)") }
            // A name this daemon doesn't know (a newer panel's) is ignored: the rest still apply.
            spec.on = Set(entries.compactMap { $0.stringValue.flatMap(Event.init(rawValue:)) })
        }
        return spec
    }

    private static func interval(_ seconds: Double) throws(PanelManifestError) -> Duration {
        guard seconds.isFinite, seconds > 0 else { throw .invalid("panel.json's refresh interval is a number of seconds above 0") }
        // Capped as a Double first (a huge value would trap converting to Int64), at a day.
        let capped = min(max(seconds, Double(minimumInterval.components.seconds)), 86_400)
        return .milliseconds(Int64((capped * 1000).rounded(.up)))
    }

    /// `path` as a relative path inside the checkout (`.` = the checkout itself), nil when absolute, empty, escaping
    /// with `..`, or holding a NUL or control character.
    static func cleanPath(_ path: String) -> String? {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("~"),
            !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).filter { $0 != "." }
        guard !parts.contains("..") else { return nil }
        return parts.isEmpty ? "." : parts.joined(separator: "/")
    }
}
