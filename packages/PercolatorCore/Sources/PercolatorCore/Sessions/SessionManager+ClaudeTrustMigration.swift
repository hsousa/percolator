import Foundation
import PercolatorProtocol
import os

/// Startup migration (#1271): before it, the project root's Claude project files were part of the shared gate's hash
/// (`trustedConfigHash` = hash of the `.percolator.json` items followed by the Claude items). Since, they are approved on
/// their own (`Project.trustedClaudeFiles`). A project whose stored hash still is that combined hash keeps both
/// approvals: the shared hash re-pinned to the config items alone, the Claude items stored, the review copies rebound.
/// Any other project (files changed since, or approved before they existed) shows `changed` and is reviewed again.
extension SessionManager {
    func migrateClaudeTrust() async {
        for project in await store.projects { await carryOverClaudeTrust(project) }
    }

    /// One project's carry-over; also run for a project re-added with an approval remembered before #1271.
    func carryOverClaudeTrust(_ project: Project) async {
        guard project.trustedClaudeFiles == nil, let stored = project.trustedConfigHash else { return }
        let trust = await configs.layers(for: project).trust
        let items = trust.claude.items
        guard !items.isEmpty, ConfigLoader.hash(of: trust.shared.items + items) == stored else { return }
        let shared = trust.shared.hash
        do {
            _ = try await projectSettings.update(project.id) {
                $0.trustedConfigHash = shared
                $0.trustedClaudeFiles = items
            }
        } catch {
            Self.logger.error("Couldn't carry over the Claude files trust of \(project.id.description, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return
        }
        await rebindApprovedFiles(of: project, from: stored, to: TrustedFileCopies.binding(items))
    }
}
