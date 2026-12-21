/// Why a host shows none of its stored projects (`Snapshot.databaseProblem`, 216, #1515): an empty list from a failed
/// load must never read as a host without projects.
public struct DatabaseProblem: Codable, Hashable, Sendable {
    public enum Reason: String, Codable, Hashable, Sendable, CaseIterable {
        /// The database couldn't be opened (`detail`: the error); nothing is saved this run.
        case openFailed
        /// A newer Percolator wrote the database; nothing is saved this run.
        case newerSchema
        /// The database was damaged and no backup could replace it (`detail`: the damaged file's path); it started empty.
        case startedEmpty
        /// Projects are stored, and none could be read.
        case unreadable
    }

    public var reason: Reason
    public var detail: String?

    public init(reason: Reason, detail: String? = nil) {
        self.reason = reason
        self.detail = detail
    }

    /// For showing a remote host's text (ADR 0007): `detail` without unsafe scalars, bounded, but long enough for a path.
    public var cleaned: DatabaseProblem {
        DatabaseProblem(reason: reason, detail: detail.map { String(DeviceName.stripped($0).prefix(1024)) })
    }

    /// A reason this build doesn't know (a newer daemon's) reads as `openFailed`: a problem is never dropped.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        reason = Reason(rawValue: try container.decode(String.self, forKey: .reason)) ?? .openFailed
        detail = (try? container.decodeIfPresent(String.self, forKey: .detail)) ?? nil
    }
}
