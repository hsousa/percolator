import Foundation
import OSLog
import PercolatorProtocol

/// The link lifecycle's persisted log (#1258): `dev.percolator.client`/`link`, default level (kept in Release) so a stale
/// mirror can be traced from the phone. Only ids, counts, routes, versions and reasons, all `.public` (Release redacts
/// the rest); never prompts, transcript text, invitation tokens or keys.
enum LinkLog {
    static let logger = Logger(subsystem: "dev.percolator.client", category: "link")

    /// What a Welcome brought: versions, seq and counts, then one line per project with how many slash commands each
    /// provider has (one line each: a long message is cut by the log).
    static func welcome(_ welcome: Welcome) -> [String] {
        let snapshot = welcome.snapshot
        let summary = "welcome protocol \(welcome.protocolVersion) daemon \(welcome.daemonVersion) seq \(welcome.seq) "
            + "epoch \(welcome.epoch ?? "none"): \(snapshot.projects.count) projects, \(snapshot.sessions.count) sessions"
        return [summary] + snapshot.projects.map { "welcome project \($0.id) (\($0.name)) slashCommands \(counts($0.slashCommands))" }
    }

    /// One `project.upserted` against the mirror's copy: a new project, or what changed in its name and slash commands.
    static func projectChanges(old: Project?, new: Project) -> String {
        guard let old else { return "project \(new.id) (\(new.name)) added: slashCommands \(counts(new.slashCommands))" }
        var changes: [String] = []
        if old.name != new.name { changes.append("name \(old.name) -> \(new.name)") }
        let before = old.slashCommands ?? [:], after = new.slashCommands ?? [:]
        for provider in Set(before.keys).union(after.keys).sorted() {
            let was = before[provider]?.count, now = after[provider]?.count
            if was != now { changes.append("slashCommands[\(provider)] \(was.map(String.init) ?? "none") -> \(now.map(String.init) ?? "none")") }
        }
        return "project \(new.id) upserted: " + (changes.isEmpty ? "no name or slash-command change" : changes.joined(separator: ", "))
    }

    /// A route as `scheme://host:port` only: never a path, query or user info.
    static func route(_ url: URL) -> String {
        var host = url.host(percentEncoded: true) ?? "?"
        if host.contains(":"), !host.hasPrefix("[") { host = "[\(host)]" }
        return "\(url.scheme ?? "?")://\(host)" + (url.port.map { ":\($0)" } ?? "")
    }

    /// A connect failure by type and code or case name only: a description or payload may hold a whole URL (path,
    /// query) or other text the log must not keep.
    static func reason(_ error: any Error) -> String {
        // Foundation errors (`URLError`, `POSIXError`, `CocoaError` box as NSError on Darwin): domain and code.
        if type(of: error) is NSError.Type {
            let error = error as NSError
            return "\(error.domain) \(error.code)"
        }
        if let error = error as? ProtocolError { return "ProtocolError \(error.code.rawValue)" }
        let value = String(describing: error)
        let name = "\(type(of: error))"
        // A struct (or a class) describes itself by its fields: the type alone.
        guard let first = value.first, first.isLowercase else { return name }
        // An enum case: its name only, never its payload (nor anything a custom description adds).
        return "\(name).\(value.prefix { $0.isLetter || $0.isNumber || $0 == "_" })"
    }

    private static func counts(_ commands: [ProviderID: [String]]?) -> String {
        guard let commands, !commands.isEmpty else { return "none" }
        return commands.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.count)" }.joined(separator: " ")
    }
}
