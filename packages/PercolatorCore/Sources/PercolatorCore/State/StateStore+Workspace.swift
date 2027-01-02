import Foundation
import PercolatorProtocol

extension Project {
    /// Whether `session` is this project's workspace with no agent or terminal (#1635): every project has one, so it alone
    /// is no use of the project's folder.
    func isUnusedWorkspace(_ session: Session) -> Bool {
        workspaceSessionID == session.id && session.agents.isEmpty && session.terminals.isEmpty
    }

    /// What names its folders on disk: the name the person gave it, else its own folder's. Never a detected name (#902): that
    /// one has spaces, and would move the worktrees of a project that already has some.
    var folderLabel: String { detected?.name == nil ? name : URL(fileURLWithPath: path).lastPathComponent }

    /// The person's name for it: no longer the detected one (#902).
    mutating func rename(to name: String) {
        self.name = name
        detected?.name = nil
    }
}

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

    /// The projects to give a workspace, but one whose stored workspace this build can't read: it stays for the build that can.
    func projectsWithoutWorkspace() -> [ProjectID] {
        projects.filter { workspace(of: $0) == nil && !hasUnreadableWorkspace($0.id) }.map(\.id)
    }

    /// Renames the project and its workspace in one transaction: the name is then the person's, not the detected one (#902).
    /// An unchanged name does nothing.
    func renameProject(_ id: ProjectID, to name: String) throws -> Project {
        guard var project = project(id) else { throw StateError.unknownProject(id) }
        guard var session = workspace(of: project) else { return try updateProject(id) { if $0.name != name { $0.rename(to: name) } } }
        guard project.name != name || session.name != name else { return project }
        if project.name != name { project.rename(to: name) }
        session.name = name
        try commit(project, workspace: session, cause: "renameProject")
        return project
    }

    /// Stores what the files of the project say now and answers the project; nil when it is gone. The name follows while it
    /// is the detected one (never looked for yet: while it is the folder's), or with `resetting`, the name
    /// the person gives up, while it still is that one; the person's stays.
    /// The icon found is always kept: one the person or the repo set wins over it (`ProjectSettingsService`). Judged and
    /// stored in one actor turn, so a rename made while the files were read wins.
    func applyDetection(_ id: ProjectID, _ found: ProjectDetection, resetting: String? = nil) throws -> Project? {
        guard var project = project(id) else { return nil }
        let folder = URL(fileURLWithPath: project.path, isDirectory: true)
        let follows = project.name == resetting || (project.detected.map { $0.name != nil } ?? (project.name == folder.lastPathComponent))
        var detected = found
        detected.name = follows ? found.name.map { availableName($0, folder: folder, for: id) } : nil
        project.detected = detected
        if let name = detected.name?.value { project.name = name }
        guard var session = workspace(of: project), session.name != project.name else {
            return try updateProject(id) { [project] in
                $0.detected = project.detected
                $0.name = project.name
            }
        }
        session.name = project.name
        try commit(project, workspace: session, cause: "applyDetection")
        return project
    }

    /// `name`, or the folder's when another project already has it: two checkouts of one app stay apart.
    func availableName(_ name: DetectedName, folder: URL, for id: ProjectID?) -> DetectedName {
        let isTaken = projects.contains { $0.id != id && $0.name.caseInsensitiveCompare(name.value) == .orderedSame }
        return isTaken ? ProjectIdentityDetector.folderName(folder) : name
    }

    /// The live session `project`'s field names; nil without one.
    func workspace(of project: Project) -> Session? {
        project.workspaceSessionID.flatMap { session($0) }.flatMap { $0.status == .archived ? nil : $0 }
    }
}
