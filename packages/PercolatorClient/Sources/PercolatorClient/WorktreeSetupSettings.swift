import Foundation
import PercolatorProtocol

/// The Settings page's Worktree Setup rows (#1375, ADR 0047), git projects only: the `worktrees.setup.*` and
/// `worktrees.teardown.command` keys as they apply, and the writes the rows send (User scope).
public struct WorktreeSetupSettings: Equatable, Sendable {
    /// The commands as written, also while their trust gate withholds them (`isWithheld`); empty when none.
    public let command: String
    public let wait: Bool
    public let copy: [String]
    public let link: [String]
    public let teardownCommand: String
    let settings: ProjectSettings?

    public init(project: Project) {
        settings = project.settings
        let settings = project.settings ?? ProjectSettings()
        command = Self.written(.setupCommand, in: settings)
        wait = settings[.setupWait].effective?.boolValue ?? false
        copy = settings[.setupCopy].effective?.stringsValue ?? []
        link = settings[.setupLink].effective?.stringsValue ?? []
        teardownCommand = Self.written(.teardownCommand, in: settings)
    }

    /// A command as a file says it, applied or not; empty when none does.
    static func written(_ key: ProjectSettingKey, in settings: ProjectSettings) -> String {
        let entry = settings[key]
        return (entry.user ?? entry.shared ?? entry.inherited)?.stringValue ?? ""
    }

    /// The section exists only in git projects (the keys are git-only) of a daemon that has the keys: one that does
    /// always publishes `setupWait` (built-in off); an older one would refuse every write.
    public static func shows(_ project: Project) -> Bool {
        project.isGitRepository && project.settings?.entries[.setupWait] != nil
    }

    public var copyText: String { copy.joined(separator: ", ") }
    public var linkText: String { link.joined(separator: ", ") }

    /// The command shown for `key` comes from a file whose trust gate isn't honoured: it won't run until the project's
    /// commands are trusted.
    public func isWithheld(_ key: ProjectSettingKey) -> Bool { Self.isWithheld(key, in: settings) }

    static func isWithheld(_ key: ProjectSettingKey, in settings: ProjectSettings?) -> Bool {
        let entry = (settings ?? ProjectSettings())[key]
        if entry.user != nil { return !entry.userApplied }
        return entry.shared != nil && !entry.sharedApplied
    }

    /// Paths from a list field: split on commas and newlines, trimmed, blanks and repeats dropped.
    public static func parseList(_ text: String) -> [String] { WorktreePoolSettings.parseWipe(text) }

    /// A row's edit (User scope, `SettingWrite.edit`). Nil when nothing would change.
    public func write(_ value: ProjectSettingValue, key: ProjectSettingKey) -> SettingWrite? {
        SettingWrite.edit(value, key: key, in: settings)
    }

    /// A copy/link field's commit. `baseline` = the text the field was last seeded or committed with: text still equal
    /// to it was not edited and sends nothing, so a list changed elsewhere while the field had focus is never written
    /// back. Nil also when the parsed list equals what applies now.
    public func listWrite(_ text: String, baseline: String, key: ProjectSettingKey) -> SettingWrite? {
        guard text != baseline else { return nil }
        let parsed = Self.parseList(text)
        guard parsed != (key == .setupLink ? link : copy) else { return nil }
        return write(.strings(parsed), key: key)
    }

    /// A command field's commit, `baseline` as in `listWrite`. A blank field removes the User command (the Shared one,
    /// if any, then applies); nil when nothing would change.
    public func commandWrite(_ text: String, baseline: String, key: ProjectSettingKey) -> SettingWrite? {
        Self.commandWrite(text, baseline: baseline, current: key == .teardownCommand ? teardownCommand : command, key: key, in: settings)
    }

    static func commandWrite(
        _ text: String, baseline: String, current: String, key: ProjectSettingKey, in settings: ProjectSettings?
    ) -> SettingWrite? {
        guard text != baseline else { return nil }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return (settings ?? ProjectSettings())[key].user == nil ? nil : SettingWrite(key: key, user: .remove)
        }
        guard text != current else { return nil }
        return SettingWrite.edit(.string(text), key: key, in: settings)
    }
}
