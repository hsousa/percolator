import Foundation
import PercolatorProtocol

/// The project settings row for `sessions.defaultWorkspace` (#874): what New Session's "Project default" makes, git
/// projects only (outside git a session always uses the folder).
public struct DefaultWorkspaceSetting: Equatable, Sendable {
    public struct Choice: Equatable, Sendable {
        public let value: DefaultWorkspace
        public let title: String
    }

    public static let choices = [
        Choice(value: .worktree, title: String(localized: "Worktree")),
        Choice(value: .root, title: String(localized: "Project Folder")),
    ]

    /// What applies; the built-in worktree when unset or unknown.
    public let choice: DefaultWorkspace
    let settings: ProjectSettings?

    public init(project: Project) {
        settings = project.settings
        choice = project.settings?.defaultWorkspace ?? .worktree
    }

    /// The pick's edit (User scope, `SettingWrite.edit`); nil when it is already what applies.
    public func write(_ value: DefaultWorkspace) -> SettingWrite? {
        SettingWrite.edit(.string(value.rawValue), key: .defaultWorkspace, in: settings)
    }
}
