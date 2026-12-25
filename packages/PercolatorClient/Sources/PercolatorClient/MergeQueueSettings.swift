import Foundation
import PercolatorProtocol

/// The project settings' Merge Queue rows (#1592, ADR 0061), git projects only: the trusted-only commands as written, what
/// the person approved, and the writes the rows send (User scope).
public struct MergeQueueSettings: Equatable, Sendable {
    /// As written, also while their trust gate withholds them (`isWithheld`); empty when none.
    public let verify: String
    public let landed: String
    /// What the person approved; nil: nothing lands.
    public let consent: MergeQueueConsent?
    /// Whether the project folder follows the branch (#1605): the person's own, else the branch's, else the global one, else on.
    public let updatesProjectFolder: Bool
    /// What applies without the person's own.
    private let updatesWithoutUser: Bool
    let settings: ProjectSettings?
    /// What the branch work lands on shares; nil: not known.
    let onBranch: MergeQueueCommands?

    public init(project: Project, queue: ProjectMergeQueue?) {
        settings = project.settings
        let settings = project.settings ?? ProjectSettings()
        verify = WorktreeSetupSettings.written(.mergeQueueVerify, in: settings)
        landed = WorktreeSetupSettings.written(.mergeQueueLanded, in: settings)
        consent = queue?.consent
        onBranch = queue?.shared
        let folder = settings[.mergeQueueUpdatesFolder]
        let shared = queue?.shared.map { $0.updatesProjectFolder } ?? folder.shared?.boolValue
        updatesWithoutUser = shared ?? folder.inherited?.boolValue ?? true
        updatesProjectFolder = (folder.userApplied ? folder.user?.boolValue : nil) ?? updatesWithoutUser
    }

    /// The person's own command waits for the project's commands to be trusted. One in a repository file never does: it
    /// waits for its branch (`branchDifference`).
    public func isWithheld(_ key: ProjectSettingKey) -> Bool {
        guard let settings, !settings.localFileTracked else { return false }
        return settings[key].user != nil && !settings[key].userApplied
    }

    /// The branch whose Shared value isn't the project folder's (ADR 0063): only the branch's is used.
    public struct BranchDifference: Equatable, Sendable {
        public let branch: String
        /// The branch's; nil: it shares none. Untrusted text.
        public let value: String?
        /// The folder has one, waiting to get there.
        public let isPending: Bool
    }

    /// Nil when they are the same, when it isn't known, and when the person's own command goes before both.
    public func branchDifference(_ key: ProjectSettingKey) -> BranchDifference? {
        let entry = (settings ?? ProjectSettings())[key]
        guard let consent, let onBranch, entry.user == nil || !entry.userApplied else { return nil }
        // A local file git tracks is the repository's too.
        let inFolder = settings?.localFileTracked == true ? entry.user ?? entry.shared : entry.shared
        let folder = inFolder?.scopeDisplay.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let branch = switch key {
        case .mergeQueueLanded: onBranch.landed
        case .mergeQueueUpdatesFolder: onBranch.updatesProjectFolder.map { ProjectSettingValue.bool($0).scopeDisplay }
        default: onBranch.verify
        }
        guard folder != branch ?? "" else { return nil }
        return BranchDifference(branch: consent.destination.branch, value: branch, isPending: !folder.isEmpty)
    }

    /// The toggle's edit. Nil when nothing would change. Not `SettingWrite.edit`: that compares with the project folder's
    /// Shared value, which isn't the one that applies.
    public func updatesFolderWrite(_ isOn: Bool) -> SettingWrite? {
        guard isOn != updatesProjectFolder else { return nil }
        return SettingWrite(key: .mergeQueueUpdatesFolder, user: isOn == updatesWithoutUser ? .remove : .set(.bool(isOn)))
    }

    /// A field's commit, as `WorktreeSetupSettings.commandWrite`.
    public func commandWrite(_ text: String, baseline: String, key: ProjectSettingKey) -> SettingWrite? {
        WorktreeSetupSettings.commandWrite(text, baseline: baseline, current: key == .mergeQueueLanded ? landed : verify, key: key, in: settings)
    }
}
