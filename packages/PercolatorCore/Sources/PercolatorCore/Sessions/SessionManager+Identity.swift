import Foundation
import PercolatorProtocol
import os

/// A project's name and icon from its files (#902, `ProjectIdentityDetector`).
extension SessionManager {
    /// What the files of the project at `root` say. Its folder's name when another project already has the one found: two
    /// checkouts of one app stay apart.
    func detectIdentity(_ root: URL, for id: ProjectID? = nil) async -> ProjectDetection {
        let detector = identityDetector
        var found = await BlockingIO.runToCompletion { detector.detect(root: root) }
        if let name = found.name?.value, await store.projects.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            found.name = ProjectIdentityDetector.folderName(root)
        }
        return found
    }

    /// The projects from before #902, one at a time, once each. Runs in the background after the start: a project whose
    /// folder isn't there now (an unmounted disk) is tried again at the next one.
    func detectMissingIdentities() async {
        for project in await store.projects where project.detected == nil {
            guard !shuttingDown, !Task.isCancelled else { return }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: project.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            let found = await detectIdentity(URL(fileURLWithPath: project.path, isDirectory: true), for: project.id)
            if let hook = afterIdentityRead { await hook(project.id) }
            guard !shuttingDown, !Task.isCancelled else { return }
            guard !removingProjects.contains(project.id) else { continue }
            do {
                guard let adopted = try await store.adoptDetection(project.id, found) else { continue }
                // The icon is resolved with the settings.
                await projectSettings.refresh(project.id)
                if adopted.name != project.name, let workspace = await store.workspace(of: adopted) {
                    await agents.titleConversations(of: workspace, project: adopted)
                }
            } catch {
                Self.logger.error("Couldn't store the detected name and icon of \(project.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
