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
    }

    /// The person's own command waits for the project's commands to be trusted. One in a repository file never does: it
    /// waits for its branch (`branchDifference`).
    public func isWithheld(_ key: ProjectSettingKey) -> Bool {
        guard let settings, !settings.localFileTracked else { return false }
        return settings[key].user != nil && !settings[key].userApplied
    }

    /// The branch whose Shared command isn't the project folder's (ADR 0063): only the branch's is used.
    public struct BranchDifference: Equatable, Sendable {
        public let branch: String
        /// The branch's; nil: it shares none. Untrusted text.
        public let command: String?
        /// The folder has one, waiting to get there.
        public let isPending: Bool
    }

    /// Nil when they are the same, when it isn't known, and when the person's own command goes before both.
    public func branchDifference(_ key: ProjectSettingKey) -> BranchDifference? {
        let entry = (settings ?? ProjectSettings())[key]
        guard let consent, let onBranch, entry.user == nil || !entry.userApplied else { return nil }
        // A local file git tracks is the repository's too.
        let inFolder = settings?.localFileTracked == true ? entry.user ?? entry.shared : entry.shared
        let folder = inFolder?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let branch = key == .mergeQueueLanded ? onBranch.landed : onBranch.verify
        guard folder != branch ?? "" else { return nil }
        return BranchDifference(branch: consent.destination.branch, command: branch, isPending: !folder.isEmpty)
    }

    /// A field's commit, as `WorktreeSetupSettings.commandWrite`.
    public func commandWrite(_ text: String, baseline: String, key: ProjectSettingKey) -> SettingWrite? {
        WorktreeSetupSettings.commandWrite(text, baseline: baseline, current: key == .mergeQueueLanded ? landed : verify, key: key, in: settings)
    }
}
