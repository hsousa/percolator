import Foundation
import Observation
import PercolatorProtocol

/// The Settings page's Cleanup Rules row (#1730, ADR 0017), git projects only: `disk.disposable` as it applies.
public struct CleanupRulesSettings: Equatable, Sendable {
    public let rules: [DisposableRule]

    public init(project: Project) {
        rules = project.settings?[.disposable].effective?.rulesValue ?? []
    }

    /// Only a daemon that has the key publishes it (built-in: no rules); an older one would refuse every write.
    public static func shows(_ project: Project) -> Bool {
        project.isGitRepository && project.settings?.entries[.disposable] != nil
    }

    public var countText: String { Self.count(rules.count) }

    static func count(_ rules: Int) -> String {
        switch rules {
        case 0: String(localized: "None")
        case 1: String(localized: "1 rule")
        default: String(localized: "\(rules) rules")
        }
    }
}

/// The Cleanup Rules sheet (#1730): a draft of the project's list, written whole to the User layer on Save. A list that can't
/// be written is said in the sheet, which stays open.
@MainActor @Observable
public final class CleanupRulesModel: Identifiable {
    /// A rule as typed.
    public struct Row: Equatable, Sendable, Identifiable {
        public let id: Int
        public var glob = ""
        public var keep = ""
        public var olderThanDays = ""

        var isBlank: Bool { [glob, keep, olderThanDays].allSatisfy { CleanupRulesModel.trimmed($0).isEmpty } }
    }

    public nonisolated let id = UUID()
    public let projectID: ProjectID
    public var rows: [Row] {
        didSet { if rows != oldValue { (problem, failure) = (nil, nil) } }
    }
    /// What is wrong with the draft the last Save tried; gone with the next edit.
    public private(set) var problem: String?
    /// The daemon's refusal of the last Save; gone with the next edit.
    public private(set) var failure: (any Error)?
    /// The sheet takes no edit and no Cancel meanwhile: the list on its way is the one that applies.
    public private(set) var isSaving = false
    /// What the rules the sheet opened with match but never delete (#1734); nil until told, without rules, or when the host
    /// can't say.
    public private(set) var skipped: DiskSkipped?
    @ObservationIgnored private let store: DaemonStore
    /// The rules the sheet opened with: saving them unedited writes nothing, whatever changed elsewhere since.
    @ObservationIgnored private let opened: [DisposableRule]
    @ObservationIgnored private var nextID: Int

    public init(project: Project, store: DaemonStore) {
        projectID = project.id
        self.store = store
        opened = CleanupRulesSettings(project: project).rules
        rows = opened.enumerated().map { index, rule in
            Row(id: index, glob: rule.glob, keep: rule.keep.map(String.init) ?? "", olderThanDays: rule.olderThanDays.map(String.init) ?? "")
        }
        nextID = opened.count
    }

    public var canAdd: Bool { rows.count < DisposableRule.maxRules }

    public func add() {
        guard canAdd else { return }
        rows.append(Row(id: nextID))
        nextID += 1
    }

    public func remove(_ id: Row.ID) { rows.removeAll { $0.id == id } }

    /// Writes the draft; true when the sheet can close (saved, or nothing to save). Ignored while a save is under way.
    public func save() async -> Bool {
        guard !isSaving else { return false }
        let rules: [DisposableRule]
        switch draft() {
        case .success(let drafted): rules = drafted
        case .failure(let refused):
            problem = refused.text
            return false
        }
        guard rules != opened else { return true }
        let project = store.projects.first { $0.id == projectID }
        // The list is written whole: one changed meanwhile (an agent, another window, the file) is never undone by it.
        if let project, CleanupRulesSettings(project: project).rules != opened {
            problem = String(localized: "These rules changed while you were editing them. Cancel and open them again.")
            return false
        }
        guard let write = SettingWrite.edit(.disposableRules(rules), key: .disposable, in: project?.settings) else { return true }
        isSaving = true
        failure = nil
        defer { isSaving = false }
        do {
            try await store.updateProjectSetting(projectID, write)
            return true
        } catch {
            failure = error
            return false
        }
    }

    // MARK: what stays

    /// What the sheet says a rule may name. A host that predates the guard (#1734) deletes `.env` files and setup's like any other.
    public var explanation: String {
        let rules = String(localized: """
            Each rule names ignored files by a path inside the project, where * matches anything in one folder name. Keep spares the \
            newest matches; Older Than deletes only matches unchanged for that many days.
            """)
        let limits = store.supports(method: "disk.skipped")
            ? String(localized: """
                Files named .env or .env.*, and the files and folders new worktrees copy or link, are never deleted, but a rule that \
                matches a folder deletes the .env files inside it. Don’t name other files you can’t rebuild.
                """)
            : String(localized: "Don’t name files you can’t rebuild, such as .env.")
        return rules + " " + limits
    }

    /// Asks what the saved rules skip. A host that predates it, or a failure, leaves it unsaid.
    public func loadSkipped() async {
        guard !opened.isEmpty, store.supports(method: "disk.skipped") else { return }
        skipped = try? await store.skippedByCleanup(projectID)
    }

    /// Most names the sheet lists.
    private static let maxNames = 10

    /// What the sheet says about it; nil when nothing is skipped.
    public var skippedText: String? {
        guard let skipped else { return nil }
        guard let paths = skipped.paths else {
            return String(localized: "Percolator deletes nothing in this project now, because it can’t read the project’s settings, git or the build queue.")
        }
        guard !paths.isEmpty else { return nil }
        // File names: no control or direction characters in the sheet.
        let names = paths.prefix(Self.maxNames).map { DeviceName.cleaned($0) + ($0.count > DeviceName.maxLength ? "…" : "") }.joined(separator: ", ")
        let more = skipped.total - min(paths.count, Self.maxNames)
        return more > 0
            ? String(localized: "These rules match files the project needs, which are never deleted: \(names) and \(more) more.")
            : String(localized: "These rules match files the project needs, which are never deleted: \(names).")
    }

    // MARK: the draft

    struct Problem: Error, Equatable { var text: String }

    /// The rows as rules, blank ones left out, or what is wrong with the first that isn't one.
    func draft() -> Result<[DisposableRule], Problem> {
        var rules: [DisposableRule] = []
        for row in rows where !row.isBlank {
            let glob = Self.trimmed(row.glob)
            guard let keep = Self.number(row.keep), let age = Self.number(row.olderThanDays) else {
                return .failure(Problem(text: String(localized: "“\(glob)”: use whole numbers.")))
            }
            let rule = DisposableRule(glob: glob, keep: keep.value, olderThanDays: age.value)
            if case .failure(let refusal) = rule.check() { return .failure(Problem(text: Self.text(refusal, glob: glob))) }
            rules.append(rule)
        }
        return .success(rules)
    }

    private static func text(_ refusal: DisposableRule.Refusal, glob: String) -> String {
        switch refusal {
        case .emptyGlob: String(localized: "Every rule needs a path.")
        case .notRelative, .climbsOut, .checkoutItself, .containsNUL: String(localized: "“\(glob)” isn’t a path inside the project.")
        case .noLimit, .deletesEverything: String(localized: "“\(glob)” needs a number to keep or an age in days, above 0.")
        case .negativeKeep, .negativeAge: String(localized: "“\(glob)”: numbers can’t be negative.")
        }
    }

    /// A number field: empty = none (`value` nil); nil when the text isn't a whole number.
    private static func number(_ text: String) -> (value: Int?, Void)? {
        let text = trimmed(text)
        guard !text.isEmpty else { return (nil, ()) }
        return Int(text).map { ($0, ()) }
    }

    private nonisolated static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}
