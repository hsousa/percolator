import Foundation
import PercolatorProtocol

/// The iOS project settings page's header and Project section (#1099): scoped to the project's host. Feature sections
/// (disk #808, Xcode #1068) are the app's own.
public struct ProjectSettingsPageModel: Equatable, Sendable {
    public let title: String
    public let hostName: String
    public let location: String
    /// "Git · <held> held · <free> free" (counts unknown read 0), or "Folder" outside git.
    public let repository: String

    public init(project: Project, hostName: String) {
        title = project.name
        self.hostName = hostName
        location = project.path
        if project.isGitRepository {
            let counts = project.worktreePool ?? WorktreePoolCounts(free: 0, held: 0)
            repository = String(localized: "Git · \(counts.held) held · \(counts.free) free")
        } else {
            repository = String(localized: "Folder")
        }
    }
}
