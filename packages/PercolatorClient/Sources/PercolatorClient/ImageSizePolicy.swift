import Foundation
import PercolatorProtocol

/// The size a new image attachment is sent at (#271): the project's `attachments.imageSize` when it sets one, else the
/// client's own setting.
public enum ImageSizePolicy {
    public static func effective(client: ImageSizePreset, project: ProjectSettings?) -> ImageSizePreset {
        project?.imageSize ?? client
    }

    /// `effective` for the project `agent` works in, as `store` mirrors it (unknown agent or project: the client's).
    @MainActor public static func effective(client: ImageSizePreset, agent: AgentID, store: DaemonStore) -> ImageSizePreset {
        let session = store.sessionID(forAgent: agent).flatMap(store.session)
        let project = session.flatMap { session in store.projects.first { $0.id == session.projectID } }
        return effective(client: client, project: project?.settings)
    }
}
