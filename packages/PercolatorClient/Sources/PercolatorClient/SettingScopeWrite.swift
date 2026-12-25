import Foundation
import PercolatorProtocol

/// A scope-menu entry (#249).
public enum SettingScopeAction: Equatable, Sendable, CaseIterable {
    /// "User · .percolator.local.json": keep the value in User.
    case useUser
    /// "Shared · .percolator.json": keep the value in Shared.
    case useShared
    /// An override's value becomes the Shared one.
    case shareThisValue
    /// Drop the override: Shared's value applies again.
    case revertToShared
    case resetToDefault

    public var title: String {
        switch self {
        case .useUser: String(localized: "User · .percolator.local.json")
        case .useShared: String(localized: "Shared · .percolator.json")
        case .shareThisValue: String(localized: "Share this value")
        case .revertToShared: String(localized: "Revert to Shared")
        case .resetToDefault: String(localized: "Reset to Default")
        }
    }
}

/// One `project.updateSetting` request's payload: a nil side is left alone.
public struct SettingWrite: Equatable, Sendable {
    public var key: ProjectSettingKey
    public var user: SettingChange?
    public var shared: SettingChange?

    public init(key: ProjectSettingKey, user: SettingChange? = nil, shared: SettingChange? = nil) {
        self.key = key
        self.user = user
        self.shared = shared
    }

    /// A picker / field change: nil ("Default") or the value an applied Shared layer already holds removes the User
    /// value; any other sets it (editing a Shared value makes a User override).
    public static func pick(_ value: ProjectSettingValue?, key: ProjectSettingKey, in settings: ProjectSettings?) -> SettingWrite {
        let entry = (settings ?? ProjectSettings())[key]
        guard let value, !(entry.sharedApplied && entry.shared == value) else { return SettingWrite(key: key, user: .remove) }
        return SettingWrite(key: key, user: .set(value))
    }

    /// A row with no "Default" entry (a toggle, a stepper, a picker of values only): the inherited value with nothing
    /// in Shared, or Shared's applied value, removes the User value; anything else sets it. Nil when nothing would change.
    public static func edit(_ value: ProjectSettingValue, key: ProjectSettingKey, in settings: ProjectSettings?) -> SettingWrite? {
        let entry = (settings ?? ProjectSettings())[key]
        let current = entry.userApplied ? entry.user : nil
        let backToInherited = entry.shared == nil && value == entry.inherited
        let write = backToInherited ? SettingWrite(key: key, user: .remove) : pick(value, key: key, in: settings)
        if write.user == .remove, current == nil { return nil }
        if write.user == .set(value), current == value { return nil }
        return write
    }
}

extension SettingScope {
    /// The menu's entries: User / Shared choices (Shared absent on a non-git project), for an override "Share this
    /// value" and "Revert to Shared" instead, and "Reset to Default" last whenever any layer holds the setting.
    /// A default row with no value to move (no inherited one) has no scope choices.
    public var menuActions: [SettingScopeAction] {
        var actions: [SettingScopeAction] = []
        if kind == .override {
            actions = sharedAvailable ? [.shareThisValue, .revertToShared] : [.revertToShared]
        } else if currentValue != nil {
            actions = (offersUser ? [.useUser] : []) + (sharedAvailable ? [.useShared] : [])
        }
        if hasAnythingSet { actions.append(.resetToDefault) }
        return actions
    }

    /// The choice that matches the row's current scope (a checkmark).
    public func isCurrent(_ action: SettingScopeAction) -> Bool {
        switch (action, kind) {
        case (.useUser, .user), (.useShared, .shared): true
        default: false
        }
    }

    /// The request for `action`; nil when it would change nothing or doesn't apply (already in that scope, no value
    /// to move, a Shared action without a Shared layer, an override action on a non-override, nothing set to reset).
    public func write(for action: SettingScopeAction) -> SettingWrite? {
        switch action {
        case .resetToDefault:
            // No Shared side on a non-git project: the daemon refuses any shared change there (`invalidRequest`).
            return hasAnythingSet ? SettingWrite(key: key, user: .remove, shared: sharedAvailable ? .remove : nil) : nil
        case .revertToShared:
            return kind == .override ? SettingWrite(key: key, user: .remove) : nil
        case .shareThisValue:
            return kind == .override ? moveToShared() : nil
        case .useShared:
            return kind == .shared ? nil : moveToShared()
        case .useUser:
            guard offersUser, kind != .user, let value = currentValue else { return nil }
            return SettingWrite(key: key, user: .set(value), shared: sharedValue == nil || !sharedAvailable ? nil : .remove)
        }
    }

    /// The folder's shared value of a landing choice may not be the one that applies (`MergeQueueSettings`): the person makes one
    /// theirs by picking it, or a shared `finished` would be turned on by moving it.
    private var offersUser: Bool { !(key.isLandingChoice && kind == .shared) }

    private func moveToShared() -> SettingWrite? {
        guard sharedAvailable, let value = currentValue else { return nil }
        return SettingWrite(key: key, user: .remove, shared: .set(value))
    }
}

extension DaemonStore {
    /// Sends one `SettingWrite` as `project.updateSetting`; the answer is upserted.
    @discardableResult
    public func updateProjectSetting(_ id: ProjectID, _ write: SettingWrite) async throws -> Project {
        try await updateProjectSetting(id, key: write.key, user: write.user, shared: write.shared)
    }
}
