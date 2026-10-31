import Foundation
import PercolatorProtocol

extension SessionManager {
    /// Renames the project (trimmed, never empty) and its home session with it. The store republishes `projects.order`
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
            let renamed = try await store.updateProject(project.id) { $0.name = name }
            if let home = renamed.homeSessionID, await store.session(home) != nil {
                try await store.updateSession(home) { $0.name = name }
            }
            return renamed
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the project's name: \(error.localizedDescription)")
        }
    }
}
