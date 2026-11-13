import Foundation
import os
import PercolatorProtocol
import Synchronization

/// The re-title marker (#303): a session whose create-time name had nothing to go on (a bare `/command`, an unresolved
/// reference) is named again from its prompt and the agent's first replies, at most `retitleTurns` times. The marker is
/// cleared by a successful re-title, the last attempt ending, a manual rename and archive; `applyRetitle` (in
/// `SessionManager+Rename`) applies under the operation guard only while it is still set.
extension SessionManager {
    private static let retitleLogger = Logger(subsystem: "dev.percolator.daemon", category: "naming")
    static let retitlePromptCap = 2048
    static let retitleReplyCap = 1500

    func setBeforeRetitleArmForTesting(_ hook: (@Sendable () async -> Void)?) { beforeRetitleArm = hook }

    /// Namer, when the create-time naming had a thin prompt. No-op unless: session exists, namePending == true, not
    /// archived/missing, not the project's home, retitle == nil, config retitleTurns > 0. Not `autoName.enabled`: a pending
    /// name already means auto-naming applied (the request's own `autoName` may have turned it on). Answers whether the
    /// session now carries a marker (#582: the namer then leaves the placeholder for the re-title to replace).
    @discardableResult
    func armRetitle(_ id: SessionID, prompt: String, renameBranch: Bool) async -> Bool {
        guard let session = await store.session(id), session.namePending == true, session.retitle == nil,
              session.status != .archived, session.status != .missing,
              let project = await store.project(session.projectID), project.homeSessionID != id else { return false }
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

    /// nil unless session has retitle with turnsLeft > 0, not archived/missing, not home, config retitleTurns > 0 (not `enabled`, as for arming).
    func retitleContext(for id: SessionID) async -> (context: NamingContext, retitle: Retitle)? {
        guard let session = await store.session(id), let retitle = session.retitle, retitle.turnsLeft > 0,
              session.status != .archived, session.status != .missing,
              let project = await store.project(session.projectID), project.homeSessionID != id else { return nil }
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

    /// Last assistant reply text of the agent's in-memory conversation: the newest of a non-empty `.turnResult` text and
    /// the text blocks of an `.assistant` item (mid-turn, #582, the running turn's text is newer than the last result);
    /// trimmed, capped to 1500 unicode scalars; "" when none. A subagent's message (`parentToolUseID` set) is not the
    /// agent's reply; a tool-use-only message and a blank result are skipped.
    func latestReplyText(agent: AgentID) -> String {
        var text = ""
        for item in agents.hub.conversation(agent).items.reversed() {
            switch item {
            case let .turnResult(turn): text = (turn.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            case let .assistant(message) where message.parentToolUseID == nil: text = Self.textBlocks(of: message)
            default: continue
            }
            if !text.isEmpty { break }
        }
        return String(String.UnicodeScalarView(text.unicodeScalars.prefix(Self.retitleReplyCap)))
    }

    private static func textBlocks(of message: AssistantMessage) -> String {
        message.blocks.compactMap { block -> String? in
            if case let .text(value) = block { return value }
            return nil
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
