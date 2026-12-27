import Foundation
import PercolatorProtocol

/// A project's workspace (#1634, ADR 0067): the `.root` session `Project.workspaceSessionID` names, made on first use.
extension SessionManager {
    /// `project.openWorkspace`: the project's workspace, made without an agent when it has none. Idempotent.
    public func openProjectWorkspace(_ id: ProjectID) async throws -> Session {
        await adoptGitIfNeeded(id)
        // Counted with no suspension after the lookup, like `createSession`: a removal marked before refuses it.
        guard let project = await store.project(id), beginProjectCreate(id) else {
            throw ProtocolError(code: .notFound, message: "No such project \(id)")
        }
        defer { endProjectCreate(id) }
        let timestamp = now(), sessionID = SessionID(host: hostID)
        let opened: (session: Session, made: Bool)
        do {
            opened = try await store.openWorkspace(of: id) { project in
                // No `startHead`: it outlives any start. Its Session diff (the Files marks, an older app's scope) is then the
                // uncommitted work, the scope Open in Diff shows it in.
                Session(
                    id: sessionID, projectID: project.id, name: project.name, workspace: .root, status: .idle, agents: [],
                    createdAt: timestamp, lastActivityAt: timestamp)
            }
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't open \(project.name)'s workspace: \(error.localizedDescription)")
        }
        if opened.made { await checkoutReady?(opened.session, project) }
        return opened.session
    }
}
