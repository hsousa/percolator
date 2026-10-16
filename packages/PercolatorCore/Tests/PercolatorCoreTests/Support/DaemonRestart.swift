import Foundation
@testable import PercolatorCore

extension Daemon {
    /// Creates a daemon right after another one on the same `paths` was stopped.
    /// A child forked by a concurrently running test can briefly hold a duplicate of the old instance lock
    /// (until its `exec` closes it), so `alreadyRunning` is retried for a short while.
    static func restarting(paths: PercolatorPaths, version: String, environment: (@Sendable () async -> [String: String])? = nil) async throws -> Daemon {
        var attempts = 0
        while true {
            do {
                return try await Daemon(paths: paths, version: version, environment: environment)
            } catch DaemonError.alreadyRunning where attempts < 100 {
                attempts += 1
                try await Task.sleep(for: .milliseconds(20))
            }
        }
    }
}
