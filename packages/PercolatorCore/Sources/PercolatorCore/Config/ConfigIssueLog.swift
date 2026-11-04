import Foundation
import os
import Synchronization

/// Config issues have no client channel; they go to the daemon log, once per change of a source's issue set (a source =
/// the global config, or one project id). Each line is `<context ?? source>: <file>: <message>`.
final class ConfigIssueLog: Sendable {
    typealias Sink = @Sendable (String) -> Void

    /// The source of the global config's own issues (`ConfigLoader.ConfigLayers.globalIssues`).
    static let globalSource = "global config"

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "config")
    private let sink: Sink
    private let logged = Mutex<[String: [ConfigIssue]]>([:])

    init(sink: @escaping Sink = { ConfigIssueLog.logger.warning("\($0, privacy: .public)") }) {
        self.sink = sink
    }

    /// Logs `issues` (duplicates dropped, order kept) unless they're exactly what `source` logged last. An empty set after a
    /// non-empty one logs one `config issues resolved` line; it is remembered, so the same issues coming back are logged again.
    func report(_ issues: [ConfigIssue], source: String, context: String? = nil) {
        var unique: [ConfigIssue] = []
        for issue in issues where !unique.contains(issue) { unique.append(issue) }
        let (changed, resolved) = logged.withLock { logged in
            let previous = logged[source, default: []]
            guard previous != unique else { return (false, false) }
            logged[source] = unique
            return (true, unique.isEmpty)
        }
        guard changed else { return }
        if resolved { sink("\(context ?? source): config issues resolved") }
        for issue in unique { sink("\(context ?? source): \(issue.file): \(issue.message)") }
    }

    func forget(_ source: String) {
        _ = logged.withLock { $0.removeValue(forKey: source) }
    }
}
