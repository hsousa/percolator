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

    public init(project: Project, queue: ProjectMergeQueue?) {
        settings = project.settings
        let settings = project.settings ?? ProjectSettings()
        verify = WorktreeSetupSettings.written(.mergeQueueVerify, in: settings)
        landed = WorktreeSetupSettings.written(.mergeQueueLanded, in: settings)
        consent = queue?.consent
    }

    /// The command comes from a file whose trust gate isn't honoured: it doesn't apply until the commands are trusted.
    public func isWithheld(_ key: ProjectSettingKey) -> Bool { WorktreeSetupSettings.isWithheld(key, in: settings) }

    /// A field's commit, as `WorktreeSetupSettings.commandWrite`.
    public func commandWrite(_ text: String, baseline: String, key: ProjectSettingKey) -> SettingWrite? {
        WorktreeSetupSettings.commandWrite(text, baseline: baseline, current: key == .mergeQueueLanded ? landed : verify, key: key, in: settings)
    }
}
