import Foundation
import PercolatorClient
import PercolatorProtocol

extension DaemonClient {
    /// `project.add` of `path`, then a root session of it named after the project: what a project's home was before
    /// #893 (`project.add` makes no session now). Nil when either answer isn't the expected one.
    func addProjectWithRootSession(path: String) async throws -> (project: Project, session: SessionID)? {
        guard case let .project(project) = try await request(.projectAdd(ProjectAddParams(path: path))) else { return nil }
        let params = SessionCreateParams(projectID: project.id, name: project.name, workspace: .root)
        guard case let .sessionCreated(created) = try await request(.sessionCreate(params)) else { return nil }
        return (project, created.session.id)
    }
}
