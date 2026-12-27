import Foundation
import PercolatorProtocol
import os

/// A project's workspace (#1634, ADR 0067): the `.root` session `Project.workspaceSessionID` names, made with the project (#1635).
extension SessionManager {
    /// `project.openWorkspace`: the project's workspace, made without an agent when it has none. Idempotent.
    public func openProjectWorkspace(_ id: ProjectID) async throws -> Session {
        let opened = try await makeWorkspace(of: id)
        if opened.made { await checkoutReady?(opened.session, opened.project) }
        return opened.session
    }

    private func makeWorkspace(of id: ProjectID) async throws -> (session: Session, project: Project, made: Bool) {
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
        return (opened.session, project, opened.made)
    }

    /// At startup, before serving: a project without a workspace (from before #1635, one whose session is gone, a save that
    /// failed) gets one. A failure is logged and tried again at the next start; until then the project shows its page.
    func ensureProjectWorkspaces() async {
        await ensureWorkspaces(of: await store.projectsWithoutWorkspace())
    }

    /// Best effort: a workspace that can't be made never fails what asked for it. `checkoutReady` (up to 5 s each) runs
    /// behind it, one at a time: neither the first Welcome nor Add Project waits for it.
    func ensureWorkspaces(of ids: [ProjectID]) async {
        var made: [(Session, Project)] = []
        for id in ids {
            do {
                let opened = try await makeWorkspace(of: id)
                if opened.made { made.append((opened.session, opened.project)) }
            } catch {
                Self.logger.error("Couldn't make the workspace of \(id, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        guard let checkoutReady, !made.isEmpty else { return }
        Task { [made] in
            for (session, project) in made { await checkoutReady(session, project) }
        }
    }
}
