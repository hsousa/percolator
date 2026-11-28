import Foundation
import PercolatorProtocol
import Synchronization
import os

/// Writes the projects' sessions files for `StateStore` (#646): deferred writes encode and write on a serial queue of
/// their own (never the store's actor, never the cooperative pool); immediate ones on the caller. Each write carries a
/// sequence number the store hands out in order; one lock spans every write, and a write older than the newest written
/// for its project, or for a project `forget` dropped, is skipped. So a slow deferred write never replaces a newer file,
/// and none recreates a removed project's folder.
final class SessionsFileWriter: Sendable {
    enum Outcome: Sendable, Equatable { case written, skipped, failed }

    private struct Files {
        var written: [ProjectID: UInt64] = [:]
        var forgotten: Set<ProjectID> = []
    }

    private let queue = DispatchQueue(label: "dev.percolator.daemon.sessions-writer", qos: .utility)
    private let files = Mutex(Files())

    init() {}

    /// Writes at once on the caller (a creation, deletion or status change), throwing what the write threw. Waits for a
    /// deferred write in progress.
    func writeNow(_ value: some Encodable & Sendable, to url: URL, of project: ProjectID, seq: UInt64) throws {
        try files.withLock { files in
            _ = try Self.write(value, to: url, of: project, seq: seq, in: &files)
        }
    }

    /// Writes on the writer's queue, then reports what happened there.
    func writeLater(
        _ value: some Encodable & Sendable, to url: URL, of project: ProjectID, seq: UInt64,
        then done: @escaping @Sendable (Outcome) -> Void
    ) {
        queue.async {
            let outcome = self.files.withLock { files -> Outcome in
                do {
                    return try Self.write(value, to: url, of: project, seq: seq, in: &files) ? .written : .skipped
                } catch {
                    StateStore.logger.error(
                        "Couldn't save the sessions of \(project, privacy: .public): \(error.localizedDescription, privacy: .public)"
                    )
                    return .failed
                }
            }
            done(outcome)
        }
    }

    /// No write for `project` lands from here on (its folder is being removed). Waits for a write in progress.
    func forget(_ project: ProjectID) {
        files.withLock { _ = $0.forgotten.insert(project) }
    }

    /// Undoes `forget` (the removal failed: the project stays).
    func remember(_ project: ProjectID) {
        files.withLock { _ = $0.forgotten.remove(project) }
    }

    /// Returns once every deferred write queued so far is done.
    func drain() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { continuation.resume() }
        }
    }

    /// false: skipped (stale or forgotten).
    private static func write(
        _ value: some Encodable, to url: URL, of project: ProjectID, seq: UInt64, in files: inout Files
    ) throws -> Bool {
        guard !files.forgotten.contains(project), seq > files.written[project, default: 0] else { return false }
        try StateStore.write(value, to: url, userInfo: [.persistsSpawnRequests: true])
        files.written[project] = seq
        return true
    }
}
