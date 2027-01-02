import Foundation
import PercolatorProtocol
import os

/// A project's name and icon from its files (#902, #1729, `ProjectIdentityDetector`): always the project folder's, never a
/// worktree's.
extension SessionManager {
    /// What the files of a project about to be added at `root` say.
    func detectIdentity(_ root: URL) async -> ProjectDetection {
        let detector = identityDetector
        var found = await BlockingIO.runToCompletion { detector.detect(root: root) }
        if let name = found.name { found.name = await store.availableName(name, folder: root, for: nil) }
        return found
    }

    /// Every project, one at a time, in the background after the start: what changed while the daemon was away.
    func followIdentities() async {
        for project in await store.projects {
            guard !shuttingDown, !Task.isCancelled else { return }
            await followIdentity(project.id)
        }
    }

    /// Reads the project's files again and takes over a changed name or icon; what the person set stays. A folder that
    /// can't be read (an unmounted disk) or is halfway through a merge changes nothing: the next change or start looks again.
    func followIdentity(_ id: ProjectID) async {
        do {
            _ = try await readIdentity(id)
        } catch {
            Self.logger.error("Couldn't store the detected name and icon of \(id, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Back to the name from the project's files, read now (`project.resetName`). A rename made meanwhile wins.
    public func resetProjectName(_ target: ProjectTarget) async throws -> Project {
        let id = target.projectID
        guard let name = await store.project(id)?.name, !removingProjects.contains(id) else { throw Self.noSuchProject(id) }
        let project: Project?
        do {
            project = try await readIdentity(id, resetting: name)
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the project's name: \(error.localizedDescription)")
        }
        guard let project else { throw ProtocolError(code: .invalidRequest, message: "The project's folder can't be read right now") }
        return project
    }

    /// One read per project at a time, in call order, so an older read never overwrites a newer one. Nil: nothing stored.
    private func readIdentity(_ id: ProjectID, resetting: String? = nil) async throws -> Project? {
        let before = identityReads[id]
        let task = Task { () throws -> Project? in
            _ = await before?.result
            return try await performIdentityRead(id, resetting: resetting)
        }
        identityReads[id] = task
        defer { if identityReads[id] == task { identityReads[id] = nil } }
        return try await task.value
    }

    private func performIdentityRead(_ id: ProjectID, resetting: String?) async throws -> Project? {
        guard !shuttingDown, !removingProjects.contains(id), let project = await store.project(id) else { return nil }
        let root = URL(fileURLWithPath: project.path, isDirectory: true), detector = identityDetector, current = project.detected
        let found = await BlockingIO.runToCompletion { () -> ProjectDetection? in
            guard resetting != nil || !ProjectIdentityDetector.isMidGitOperation(root) else { return nil }
            return detector.detectIfReadable(root: root, keeping: current)
        }
        if let hook = afterIdentityRead { await hook(id) }
        guard let found, !shuttingDown, !removingProjects.contains(id),
              let applied = try await store.applyDetection(id, found, resetting: resetting) else { return nil }
        // The icon is resolved with the settings. Outside git nothing else watches its file.
        if applied.detected?.icon != current?.icon || !applied.isGitRepository { await configFilesChanged(id) }
        if applied.name != project.name, let workspace = await store.workspace(of: applied) {
            await agents.titleConversations(of: workspace, project: applied)
        }
        return await store.project(id)
    }
}
