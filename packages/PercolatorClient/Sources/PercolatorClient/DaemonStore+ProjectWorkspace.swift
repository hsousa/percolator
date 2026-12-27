import Foundation
import PercolatorProtocol

/// A project's workspace (#1634, ADR 0067): the session `Project.workspaceSessionID` names.
extension DaemonStore {
    /// Whether the connected daemon has project workspaces: without them a project shows its page.
    public var supportsProjectWorkspaces: Bool { supports(method: "project.openWorkspace") }

    /// The project's workspace, made with the project; nil on an older daemon, or when it couldn't be made.
    public func workspace(of project: ProjectID) -> Session? { self.project(project)?.workspaceSessionID.flatMap { session($0) } }

    /// The project whose workspace `session` is; nil for any other session. A reader follows `projects`.
    public func workspaceProject(of session: SessionID) -> ProjectID? { projects.first { $0.workspaceSessionID == session }?.id }

    /// Opens the project's workspace, made if it is missing. The project and session arrive as events.
    @discardableResult
    public func openProjectWorkspace(_ project: ProjectID) async throws -> Session {
        guard case .session(let session) = try await send(.projectOpenWorkspace(ProjectTarget(projectID: project))) else {
            throw ClientError.unexpectedResponse
        }
        return session.showingOverview()
    }
}
