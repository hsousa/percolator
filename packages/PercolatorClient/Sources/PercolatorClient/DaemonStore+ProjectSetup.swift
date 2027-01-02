import Foundation
import PercolatorProtocol

/// What is wrong with a project's setup (#1731).
public enum ProjectSetupNotice: Equatable, Sendable {
    /// The command failed in a new worktree, or files to copy are gone. Stays until setup works again.
    case broken(ProjectSetupFailure?, missing: [String])
    /// Files the setup relied on changed; can be dismissed.
    case outOfDate(ProjectSetupChange)
}

/// Setting a project up with an agent (#1383). The card and the command of both apps read these rules, never their own.
extension DaemonStore {
    /// Whether Set Up Project… applies: a git project on a daemon that has it. Always there, also after a dismissal.
    public func canSetUp(_ project: Project) -> Bool { project.isGitRepository && supports(method: "project.setUp") }

    /// Whether the Overview offers setup: nothing but the look is set, for the person or the repository, nobody dismissed it
    /// on any device, and no setup chat is open.
    public func offersSetup(_ project: Project) -> Bool {
        guard canSetUp(project), project.settings?.isConfigured == false, project.setup?.dismissed != true, setupNotice(project) == nil else { return false }
        guard let chat = project.setup?.agentID else { return true }
        return workspace(of: project.id)?.agents.contains { $0.id == chat } != true
    }

    /// What the Overview says about the setup it has, also while its chat is open; what broke goes before what changed.
    public func setupNotice(_ project: Project) -> ProjectSetupNotice? {
        guard canSetUp(project), let setup = project.setup else { return nil }
        if setup.failure != nil || setup.missing != nil { return .broken(setup.failure, missing: setup.missing ?? []) }
        return setup.openChange.map { .outOfDate($0) }
    }

    /// Hides the out-of-date card for `change` only, on every device.
    public func dismissSetupChange(_ project: ProjectID, change: String) async throws {
        guard case .project = try await send(.projectDismissSetupChange(DismissSetupChangeParams(projectID: project, change: change))) else {
            throw ClientError.unexpectedResponse
        }
    }

    /// Starts the project's setup chat, or answers the one open: the workspace and the chat's agent. Both arrive as events too.
    public func setUpProject(_ project: ProjectID) async throws -> (workspace: Session, agent: AgentID) {
        guard case .sessionCreated(let created) = try await send(.projectSetUp(ProjectTarget(projectID: project))), let agent = created.agentID else {
            throw ClientError.unexpectedResponse
        }
        return (created.session, agent)
    }

    /// Hides the Overview's offer on every device.
    public func dismissProjectSetup(_ project: ProjectID) async throws {
        guard case .project = try await send(.projectDismissSetup(ProjectTarget(projectID: project))) else { throw ClientError.unexpectedResponse }
    }
}

/// When a checkout's trust status must be read again: another checkout, or the project's settings changed (#1383: an agent
/// saved a command while its chat shows). The daemon pushes no trust status.
public struct TrustRefreshKey: Hashable, Sendable {
    public let scope: TrustScope?
    let settings: ProjectSettings?

    @MainActor public init(_ scope: TrustScope?, in store: DaemonStore) {
        self.scope = scope
        settings = scope.flatMap { store.project($0.projectID)?.settings }
    }
}
