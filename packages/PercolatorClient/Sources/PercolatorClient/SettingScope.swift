import Foundation
import PercolatorProtocol

/// Where a project setting's value comes from, as the Settings page's scope column shows it (#249).
public struct SettingScope: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Only the User layer (`.percolator.local.json`, or `project.json` on a non-git project) holds a value.
        case user
        /// The Shared layer (`.percolator.json`) holds the value and no applied User value differs from it.
        case shared
        /// An applied User value differs from the Shared one (`sharedValue`).
        case override
        /// Nothing applied is set: the global config / CLI default applies (an inherited value is never a scope).
        case `default`
    }

    /// A tint as a role, so this package needs no UI types: the view maps it to a color.
    public enum Tint: Equatable, Sendable { case secondary, accent, orange, dimmed }

    public let key: ProjectSettingKey
    /// Rule: a User value equal to an applied Shared value is `.shared` (choosing the value Shared holds removes the
    /// override, `SettingWrite.pick`); an equal value while Shared is unapplied stays `.user` (User is what applies).
    public let kind: Kind
    /// Shared's value; set for `.override` (the line "Overrides Shared"), also for `.shared`.
    public let sharedValue: ProjectSettingValue?
    /// Shared holds a gated value the daemon didn't apply: the repo isn't trusted. Never the merge queue's, which waits for
    /// its branch (`MergeQueueSettings.branchDifference`).
    public let sharedNeedsTrust: Bool
    /// A User value exists but isn't applied (a git-tracked `.percolator.local.json` while untrusted): never shown as
    /// the scope, but still something a Reset to Default clears.
    let userNotApplied: Bool
    /// False on a non-git project: no Shared layer, so no scope column and no Shared choices.
    public let sharedAvailable: Bool
    let user: ProjectSettingValue?
    let inherited: ProjectSettingValue?
    let hasAnythingSet: Bool

    /// `settings` nil (not loaded) and a missing key read as nothing set.
    public init(settings: ProjectSettings?, key: ProjectSettingKey) {
        let settings = settings ?? ProjectSettings()
        let entry = settings[key]
        self.key = key
        sharedAvailable = settings.sharedAvailable
        let user = entry.userApplied ? entry.user : nil
        self.user = user
        inherited = entry.inherited
        sharedValue = entry.shared
        sharedNeedsTrust = entry.shared != nil && !entry.sharedApplied && !key.isLandingKey
        userNotApplied = entry.user != nil && !entry.userApplied
        hasAnythingSet = entry.user != nil || entry.shared != nil
        switch (user, entry.shared) {
        case (let user?, let shared?):
            if user != shared { kind = .override } else { kind = entry.sharedApplied ? .shared : .user }
        case (_?, nil): kind = .user
        case (nil, _?): kind = .shared
        case (nil, nil): kind = .default
        }
    }

    public var showsScopeColumn: Bool { sharedAvailable }

    /// The "needs trust" note: only where the scope column shows (a non-git project has no Shared layer).
    public var showsNeedsTrust: Bool { showsScopeColumn && sharedNeedsTrust }

    /// The value the row currently shows: applied User, else Shared (even unapplied, so a scope move keeps it), else
    /// the inherited one.
    var currentValue: ProjectSettingValue? { user ?? sharedValue ?? inherited }

    // MARK: presentation

    public var symbolName: String {
        switch kind {
        case .user, .override: "person.fill"
        case .shared: "person.2.fill"
        case .default: "circle.dashed"
        }
    }

    /// An exclamation badge on the symbol.
    public var showsOverrideBadge: Bool { kind == .override }

    public var tint: Tint {
        switch kind {
        case .user: .secondary
        case .shared: .accent
        case .override: .orange
        case .default: .dimmed
        }
    }

    public var help: String {
        let text: String
        switch kind {
        case .user: text = String(localized: "User · .percolator.local.json")
        case .shared: text = String(localized: "Shared · .percolator.json")
        case .default: return String(localized: "Default")
        case .override:
            let value = sharedValue?.scopeDisplay ?? ""
            text = String(localized: "User override · .percolator.local.json. Shared value: \(value)")
        }
        return sharedNeedsTrust ? text + String(localized: " (needs trust: the repo's shared settings don't apply yet)") : text
    }

    public var accessibilityLabel: String {
        switch kind {
        case .user: String(localized: "Set for you only")
        case .shared: String(localized: "Shared with the repo")
        case .override: String(localized: "Your override of a shared value")
        case .default: String(localized: "Default")
        }
    }

    public var accessibilityID: String { "settings-scope-" + key.rawValue.replacingOccurrences(of: ".", with: "-") }

    /// "Overrides Shared: <value>" under an overriding row; nil otherwise.
    public var overrideLine: String? {
        guard showsScopeColumn, kind == .override, let value = sharedValue?.scopeDisplay else { return nil }
        return String(localized: "Overrides Shared: \(value)")
    }

    /// The scope cell of the fixed host rows (name, default account, trust): not a project setting, no menu.
    public struct HostRow: Equatable, Sendable {
        public let symbolName = "desktopcomputer"
        public let tint = Tint.dimmed
        let hasMenu = false
        public let help = String(localized: "Stored by the host's daemon")
    }

    public static let hostRow = HostRow()
}

extension ProjectSettingValue {
    /// A value as text: a string as is, an icon's symbol name, emoji or image path.
    public var scopeDisplay: String {
        switch self {
        case .string(let value): value
        case .icon(.symbol(let name)): name
        case .icon(.emoji(let emoji)): emoji
        case .icon(.image(let path)): path
        case .bool(true): String(localized: "On")
        case .bool(false): String(localized: "Off")
        case .int(let number): number.formatted()
        case .strings([]): String(localized: "None")
        case .strings(let list): list.joined(separator: ", ")
        case .rules(let rules): CleanupRulesSettings.count(rules.count)
        }
    }
}
