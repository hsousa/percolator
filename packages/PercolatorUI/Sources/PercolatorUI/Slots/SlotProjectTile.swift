import Foundation
import PercolatorClient
import PercolatorProtocol

/// The project tile drawn on a queue row's first line (#746). Pure.
public struct SlotProjectTile: Equatable, Sendable {
    /// nil: no project of this client matched (the default folder tile).
    public var project: ProjectID?
    /// The project's name (else the job's), for people.
    public var name: String
    public var icon: ProjectIcon
    public var tint: String?
    /// The image's bytes for an `.image` icon, when the host has them.
    public var image: ProjectTileImage?

    public init(project: ProjectID?, name: String, icon: ProjectIcon, tint: String?, image: ProjectTileImage? = nil) {
        self.project = project
        self.name = name
        self.icon = icon
        self.tint = tint
        self.image = image
    }

    /// The job's session's project (`sessionProject`) or its merge queue's when this client knows it, else the one project whose name or folder matches
    /// the job's (case ignored; a CLI run in a checkout has no session), else the default tile. `imageData` gives the
    /// host's bytes for an image icon's token.
    public static func resolve(
        job: SlotJob, sessionProject: ProjectID?, projects: [Project], imageData: (ProjectID, String) -> Data? = { _, _ in nil }
    ) -> SlotProjectTile {
        let bySession = (sessionProject ?? job.mergeQueue?.projectID).flatMap { id in projects.first { $0.id == id } }
        // xcslot names a job by its checkout's folder, which a project's name needn't be (#902).
        let named = projects.filter {
            [$0.name, ($0.path as NSString).lastPathComponent].contains { $0.caseInsensitiveCompare(job.project) == .orderedSame }
        }
        guard let project = bySession ?? (named.count == 1 ? named[0] : nil) else {
            return SlotProjectTile(project: nil, name: job.project, icon: .default, tint: nil)
        }
        let icon = ProjectIcon(resolved: project.settings?.effectiveIcon)
        var image: ProjectTileImage?
        if case .image(let token) = icon, let data = imageData(project.id, token) {
            image = ProjectTileImage(project: project.id, data: data)
        }
        return SlotProjectTile(project: project.id, name: project.name, icon: icon, tint: ProjectTint.shown(project.settings), image: image)
    }
}
