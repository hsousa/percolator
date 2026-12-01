import Foundation
import PercolatorProtocol

/// Whether a diff can be shown: still loading, live, reconnecting, or never (`unavailable`).
public enum DiffPhase: Equatable, Sendable {
    case loading, live, reconnecting
    /// The daemon can't produce a diff for this session (not a git repository, archived, unknown): no retrying.
    case unavailable(String)
}

/// Which side of a changed file a blob read returns.
public enum DiffBlobSide: Sendable {
    /// The file at the diff's base.
    case base
    /// The file as it is now.
    case current
}

/// What the diff views read (#1152): a summary of changed files, their hunks loaded on demand, and a blob read for
/// binary previews. The working tree's `DiffSession` is the only one today; a commit or range source (#1154) conforms
/// the same way, so views never take a `DiffSession`.
@MainActor
public protocol DiffSource: AnyObject {
    var summary: DiffSummary? { get }
    var phase: DiffPhase { get }
    /// Hunks loaded so far, by path; an entry is current only while its hash matches the summary's.
    var files: [String: DiffFile] { get }
    /// Why the last load failed; nil once one succeeds.
    var failure: String? { get }
    /// Loads `path`'s hunks unless the current ones match the summary's hash.
    func load(_ path: String) async
    /// The file's bytes on `side`; nil when the source has none to give (no such side, or no blob reads yet: #1153).
    func blob(_ path: String, side: DiffBlobSide) async throws -> Data?
}
