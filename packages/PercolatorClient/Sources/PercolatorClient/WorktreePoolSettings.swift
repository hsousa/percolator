import Foundation
import PercolatorProtocol

/// The Settings page's worktree pool rows (#750, ADR 0015), git projects only: the `worktrees.reuse` keys as they
/// apply, the live counts, Empty Pool's wording, and the writes the rows send.
public struct WorktreePoolSettings: Equatable, Sendable {
    public static let maxFreeRange = WorktreePoolRules.maxFreeRange
    public static let idleDaysRange = WorktreePoolRules.idleDaysRange

    public let enabled: Bool
    public let maxFree: Int
    public let idleDays: Int
    public let wipe: [String]
    /// Nil counts (none published yet) read as an empty pool.
    public let counts: WorktreePoolCounts
    let settings: ProjectSettings?

    public init(project: Project) {
        settings = project.settings
        let settings = project.settings ?? ProjectSettings()
        enabled = settings[.reuseWorktrees].effective?.boolValue ?? true
        maxFree = settings[.poolMaxFree].effective?.intValue ?? WorktreePoolRules.defaultMaxFree
        idleDays = settings[.poolIdleDays].effective?.intValue ?? WorktreePoolRules.defaultIdleDays
        wipe = settings[.poolWipe].effective?.stringsValue ?? []
        counts = project.worktreePool ?? WorktreePoolCounts(free: 0, held: 0)
    }

    public var wipeText: String { wipe.joined(separator: ", ") }

    public var countText: String {
        guard counts.free + counts.held > 0 else { return String(localized: "No worktrees") }
        return String(localized: "\(counts.free) free · \(counts.held) in use")
    }

    public var canEmpty: Bool { counts.free > 0 }

    public var confirmTitle: String { String(localized: "Empty the worktree pool?") }

    public var confirmMessage: String {
        let worktrees = counts.free == 1
            ? String(localized: "1 free worktree")
            : String(localized: "\(counts.free) free worktrees")
        return String(localized: "\(worktrees) and their build caches move to the trash. Worktrees in use stay. The next new worktree starts cold.")
    }

    /// Patterns from the field: split on commas and newlines, trimmed, blanks and repeats dropped.
    public static func parseWipe(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// A row's edit (User scope): the inherited value with nothing in Shared, or Shared's applied value, removes the User
    /// value; anything else sets it. Nil when nothing would change.
    public func write(_ value: ProjectSettingValue, key: ProjectSettingKey) -> SettingWrite? {
        let entry = (settings ?? ProjectSettings())[key]
        let current = entry.userApplied ? entry.user : nil
        let backToInherited = entry.shared == nil && value == entry.inherited
        let write = backToInherited ? SettingWrite(key: key, user: .remove) : SettingWrite.pick(value, key: key, in: settings)
        if write.user == .remove, current == nil { return nil }
        if write.user == .set(value), current == value { return nil }
        return write
    }

    /// The wipe field's commit. `baseline` = the text the field was last seeded or committed with: text still equal to
    /// it was not edited and sends nothing, so a list changed elsewhere while the field had focus is never written back.
    /// Nil also when the parsed list equals what applies now.
    public func wipeWrite(_ text: String, baseline: String) -> SettingWrite? {
        guard text != baseline else { return nil }
        let parsed = Self.parseWipe(text)
        guard parsed != wipe else { return nil }
        return write(.strings(parsed), key: .poolWipe)
    }
}
