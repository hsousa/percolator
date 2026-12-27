import Foundation
import PercolatorProtocol

extension SessionManager {
    /// Renames the project (trimmed, never empty); its sessions keep their names, but its workspace carries the project's. The store republishes `sidebar`
    /// when the by-name order moves; a name that doesn't change publishes nothing.
    public func renameProject(_ params: ProjectRenameParams) async throws -> Project {
        guard let project = await store.project(params.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)")
        }
        let name = params.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            throw ProtocolError(code: .invalidRequest, message: "A project name can't be empty")
        }
        do {
            let renamed = try await store.renameProject(project.id, to: name)
            // As a session's rename does (#835): its chats' titles follow.
            if name != project.name, let workspace = await store.workspace(of: renamed) {
                await agents.titleConversations(of: workspace, project: renamed)
            }
            return renamed
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the project's name: \(error.localizedDescription)")
        }
    }
}
