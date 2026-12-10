import Foundation
import os
import PercolatorProtocol
import Synchronization

/// The re-title marker (#303): a session whose create-time name had nothing to go on (a bare `/command`, an unresolved
/// reference) is named again from its conversation after a successful turn (#612), at most `retitleTurns` times. The marker is
/// cleared by a successful re-title, the last attempt ending, a manual rename and archive; `applyRetitle` (in
/// `SessionManager+Rename`) applies under the operation guard only while it is still set.
extension SessionManager {
    private static let retitleLogger = Logger(subsystem: "dev.percolator.daemon", category: "naming")
    static let retitlePromptCap = 2048

    func setBeforeRetitleArmForTesting(_ hook: (@Sendable () async -> Void)?) { beforeRetitleArm = hook }

    /// Namer, when the create-time naming had a thin prompt. No-op unless: session exists, namePending == true, not
    /// archived/missing, retitle == nil, config retitleTurns > 0. Not `autoName.enabled`: a pending
    /// name already means auto-naming applied (the request's own `autoName` may have turned it on). Answers whether the
    /// session now carries a marker (#582: the namer then leaves the placeholder for the re-title to replace).
    @discardableResult
    func armRetitle(_ id: SessionID, prompt: String, renameBranch: Bool) async -> Bool {
        guard let session = await store.session(id), session.namePending == true, session.retitle == nil,
              session.status != .archived, session.status != .missing,
              let project = await store.project(session.projectID) else { return false }
        let auto = await configs.config(for: project).autoName
        guard auto.retitleTurns > 0 else { return false }
        let marker = Retitle(
            turnsLeft: auto.retitleTurns, renameBranch: renameBranch, prompt: String(String.UnicodeScalarView(prompt.unicodeScalars.prefix(Self.retitlePromptCap)))
        )
        await beforeRetitleArm?()
        do {
            // Re-checked in the store, since the config read above suspended: a manual rename that landed meanwhile
            // (pending cleared) stays the winner, and an archive (which leaves `namePending`) must not get a marker that
            // unarchive would revive.
            let updated = try await store.updateSession(id) {
                guard $0.namePending == true, $0.retitle == nil, $0.status != .archived, $0.status != .missing else { return }
                $0.retitle = marker
            }
            return updated.retitle == marker
        } catch {
            Self.retitleLogger.error("Couldn't arm \(id, privacy: .public)'s re-title: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// nil unless session has retitle with turnsLeft > 0, not archived/missing, config retitleTurns > 0 (not `enabled`, as for arming).
    func retitleContext(for id: SessionID) async -> (context: NamingContext, retitle: Retitle)? {
        guard let session = await store.session(id), let retitle = session.retitle, retitle.turnsLeft > 0,
              session.status != .archived, session.status != .missing,
              let project = await store.project(session.projectID) else { return nil }
        let context = await makeNamingContext(session: session, project: project)
        guard context.autoName.retitleTurns > 0 else { return nil }
        return (context, retitle)
    }

    /// One store update: turnsLeft -= 1 (marker stays, even at 0, until the attempt ends). Returns the marker after the
    /// decrement; nil when ineligible (same rules as retitleContext) — nothing changed.
    func beginRetitleAttempt(_ id: SessionID) async -> Retitle? {
        guard await retitleContext(for: id) != nil else { return nil }
        let decremented = Mutex(false)
        do {
            let updated = try await store.updateSession(id) { session in
                // Re-checked in the store, since `retitleContext` suspended: an archive, a manual rename or a concurrent
                // attempt may have cleared or spent the marker meanwhile.
                guard var marker = session.retitle, marker.turnsLeft > 0, session.status != .archived, session.status != .missing else { return }
                marker.turnsLeft -= 1
                session.retitle = marker
                decremented.withLock { $0 = true }
            }
            return decremented.withLock { $0 } ? updated.retitle : nil
        } catch {
            Self.retitleLogger.error("Couldn't count \(id, privacy: .public)'s re-title attempt: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// The attempt ended without a name: clears the marker when turnsLeft == 0.
    func finishRetitleAttempt(_ id: SessionID) async {
        guard await store.session(id)?.retitle?.turnsLeft == 0 else { return }
        do {
            // Re-checked in the store: an apply or archive may have cleared the marker since the read above.
            _ = try await store.updateSession(id) { if $0.retitle?.turnsLeft == 0 { $0.retitle = nil } }
        } catch {
            Self.retitleLogger.error("Couldn't clear \(id, privacy: .public)'s re-title: \(String(describing: error), privacy: .public)")
        }
    }

    /// The agent's in-memory conversation, what the re-title reads (`RetitleContext`, #612).
    func conversationItems(agent: AgentID) -> [ConversationItem] {
        agents.hub.conversation(agent).items
    }

    /// What a slash command says it does, from the host's command list (nil: never listed, or no description).
    func commandDescription(_ command: String, provider: ProviderID) async -> String? {
        await store.slashCommandDetails[provider]?.first { $0.name == command }?.description
    }

    /// The session's current name (the re-title's "previous title").
    func sessionName(_ id: SessionID) async -> String? {
        await store.session(id)?.name
    }

    /// The branch fallback's title (#612): from the branch the session's worktree HEAD is on (the stored one when HEAD
    /// can't be read). Nil for a root session, a default branch, the daemon's own placeholder branch made from `prompt`
    /// (`branchPrefix` + slug: it only repeats the prompt), or a title the session already has (any case).
    func branchFallbackTitle(for id: SessionID, prompt: String?) async -> String? {
        guard let session = await store.session(id), case let .worktree(path, stored, _, _) = session.workspace,
              let project = await store.project(session.projectID) else { return nil }
        let head = try? await worktrees.currentBranch(worktree: URL(fileURLWithPath: path, isDirectory: true))
        guard let branch = (head ?? nil) ?? stored else { return nil }
        if let prompt {
            let config = await configs.config(for: project)
            if NameNormalizer.isPlaceholderBranch(branch, prompt: prompt, references: config.autoName.matchReferences, prefix: config.branchPrefix) {
                return nil
            }
        }
        guard let title = NameNormalizer.branchTitle(branch), title.lowercased() != session.name.lowercased() else { return nil }
        return title
    }
}
