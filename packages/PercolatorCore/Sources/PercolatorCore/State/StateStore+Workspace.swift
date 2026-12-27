import Foundation
import PercolatorProtocol

/// Each project's workspace (#1634, ADR 0067).
extension StateStore {
    /// The session `id`'s field names, else the one `make` builds, stored with the field in one transaction. Check and insert
    /// happen in one actor turn, so concurrent opens get the same session.
    func openWorkspace(of id: ProjectID, make: @Sendable (Project) -> Session) throws -> (session: Session, made: Bool) {
        guard var project = project(id) else { throw StateError.unknownProject(id) }
        if let existing = workspace(of: project) { return (existing, false) }
        var session = make(project)
        session.createdAt = PercolatorJSON.wirePrecision(session.createdAt)
        project.workspaceSessionID = session.id
        try commit(project, workspace: session, cause: "openWorkspace")
        return (session, true)
    }

    /// Renames the project and its workspace in one transaction. An unchanged name does nothing.
    func renameProject(_ id: ProjectID, to name: String) throws -> Project {
        guard var project = project(id) else { throw StateError.unknownProject(id) }
        guard var session = workspace(of: project) else { return try updateProject(id) { $0.name = name } }
        guard project.name != name || session.name != name else { return project }
        project.name = name
        session.name = name
        try commit(project, workspace: session, cause: "renameProject")
        return project
    }

    /// The live session `project`'s field names; nil without one.
    func workspace(of project: Project) -> Session? {
        project.workspaceSessionID.flatMap { session($0) }.flatMap { $0.status == .archived ? nil : $0 }
    }
}
