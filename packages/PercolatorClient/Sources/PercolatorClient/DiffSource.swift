import Foundation
import PercolatorProtocol

/// Whether a diff can be shown: still loading, live, reconnecting, or never (`unavailable`).
public enum DiffPhase: Equatable, Sendable {
    case loading, live, reconnecting
    /// The daemon can't produce a diff for this session (not a git repository, archived, unknown): no retrying.
    case unavailable(String)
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
    /// `path`'s `side` (#1153): its size, and its bytes unless `sizeOnly` or over `DiffBlob.maxBytes`. Nil: the file isn't in
    /// the summary or has no such side (an added file's base, a deleted file's current). Throws when the read failed.
    func blob(_ path: String, side: DiffBlobSide, sizeOnly: Bool) async throws -> DiffBlob?
}
