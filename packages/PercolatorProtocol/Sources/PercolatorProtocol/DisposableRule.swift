import Foundation

/// One `disk.disposable` rule (#801, ADR 0017): ignored paths matching `glob` in a checkout that the daemon may delete.
/// `glob` is relative to the checkout, matched one component at a time (`fnmatch`, a leading `.` only matched by a
/// literal `.`; no `**`). `keep`: the newest N matches by mtime are kept; `olderThanDays`: only matches older than D days
/// go; both: both conditions. A rule that would delete every match (neither set, or both below 1) is refused (ADR 0017:
/// retention, never "delete all"). Also the daemon's config type. On the wire since 270 (#1730).
public struct DisposableRule: Codable, Hashable, Sendable {
    public var glob: String
    public var keep: Int?
    public var olderThanDays: Int?
    /// The daemon's own rule, never coded, so never read from a config or a peer: what it keeps yields to a project's rules
    /// (`DisposableSweeper`).
    public var builtIn = false

    public init(glob: String, keep: Int? = nil, olderThanDays: Int? = nil) {
        self.glob = glob
        self.keep = keep
        self.olderThanDays = olderThanDays
    }

    public enum CodingKeys: String, CodingKey, CaseIterable { case glob, keep, olderThanDays }

    /// Most rules a layer may declare: a config file's others are ignored with an issue, a longer list is refused on write.
    public static let maxRules = 32

    /// The glob's components, or why the rule is refused. THE check: the daemon's (load, write and sweep) and the clients'.
    public func check() -> Result<[String], Refusal> {
        let trimmed = glob.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.emptyGlob) }
        guard !trimmed.hasPrefix("/"), !trimmed.hasPrefix("~") else { return .failure(.notRelative) }
        guard !trimmed.contains("\0") else { return .failure(.containsNUL) }
        let components = trimmed.split(separator: "/").map(String.init).filter { $0 != "." }
        guard !components.isEmpty else { return .failure(.checkoutItself) }
        guard !components.contains("..") else { return .failure(.climbsOut) }
        guard keep != nil || olderThanDays != nil else { return .failure(.noLimit) }
        if let keep, keep < 0 { return .failure(.negativeKeep) }
        if let olderThanDays, olderThanDays < 0 { return .failure(.negativeAge) }
        guard (keep ?? 0) >= 1 || (olderThanDays ?? 0) >= 1 else {
            return .failure(.deletesEverything)
        }
        return .success(components)
    }

    public enum Refusal: Error, Equatable, Sendable {
        case emptyGlob, notRelative, containsNUL, checkoutItself, climbsOut, noLimit, negativeKeep, negativeAge, deletesEverything

        /// After the rule's glob, as the config log and a refused write say it.
        public var reason: String {
            switch self {
            case .emptyGlob: "has an empty glob"
            case .notRelative: "isn't relative"
            case .containsNUL: "contains NUL"
            case .checkoutItself: "names the checkout itself"
            case .climbsOut: "climbs out with \"..\""
            case .noLimit: "needs keep or olderThanDays"
            case .negativeKeep: "has a negative keep"
            case .negativeAge: "has a negative olderThanDays"
            case .deletesEverything: "would delete every match (needs keep >= 1 or olderThanDays >= 1)"
            }
        }
    }

    /// Why a list can't be written (its first refused rule, or too many); nil when it can.
    public static func refusal(of rules: [DisposableRule]) -> String? {
        guard rules.count <= maxRules else { return "takes at most \(maxRules) rules, not \(rules.count)" }
        for (index, rule) in rules.enumerated() {
            if case .failure(let refusal) = rule.check() { return "rule \(index + 1) \"\(rule.glob)\" \(refusal.reason)" }
        }
        return nil
    }
}
