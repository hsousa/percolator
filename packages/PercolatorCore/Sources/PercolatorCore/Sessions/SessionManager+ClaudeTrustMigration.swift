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
        for project in await store.projects {
            await carryOverClaudeTrust(project)
            await carryOverLandingTrust(project)
        }
    }

    /// Before ADR 0063 the shared gate's hash covered the project folder's `mergeQueue` commands. An approval that still is of
    /// exactly those items keeps the rest of them trusted, and the commands approved for the queue. Also run for a project re-added with a remembered approval.
    func carryOverLandingTrust(_ project: Project) async {
        guard let stored = project.trustedConfigHash else { return }
        let read = await configs.layers(for: project)
        let items = (read.layers.shared?.trustGatedItems(file: ConfigLoader.repositoryFileName) ?? [])
            + (read.localTracked ? read.layers.local?.trustGatedItems(file: ConfigLoader.localFileName) ?? [] : [])
        guard items != read.trust.shared.items, ConfigLoader.hash(of: items) == stored else { return }
        let shared = read.trust.shared.hash
        // First: cut short in between, both are done again.
        let (file, local) = (read.layers.shared?.mergeQueue, read.localTracked ? read.layers.local?.mergeQueue : nil)
        await mergeQueue?.carryOver(project.id, MergeQueueCommands(
            verify: (local?.verify ?? file?.verify).flatMap(MergeQueueText.asShown), landed: (local?.landed ?? file?.landed).flatMap(MergeQueueText.asShown)))
        do {
            _ = try await projectSettings.update(project.id) { $0.trustedConfigHash = shared }
        } catch {
            Self.logger.error("Couldn't carry over the trust of \(project.id.description, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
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
