import Foundation
import os
import PercolatorProtocol

/// Attachments on prompts (#130): resolving a prompt's ids, recording delivery, resolving rebuilt user messages.
extension AgentSupervisor {
    static let attachmentLogger = Logger(subsystem: "dev.percolator.daemon", category: "attachments")

    static let attachmentsUnavailable = ProtocolError(code: .invalidRequest, message: "Attachments aren't available here")

    /// The prompt's attachments with `info` filled from the store; `attachmentNotFound` for any id the agent's store lacks.
    func checkAttachments(_ attachments: [PromptAttachment], agent agentID: AgentID, in session: Session) async throws -> [PromptAttachment] {
        try await resolveAttachments(attachments, agent: agentID, in: session).resolved.map {
            PromptAttachment(number: $0.number, id: $0.info.id, info: $0.info)
        }
    }

    /// `checkAttachments` for an agent that doesn't exist yet (a create's pending core agent, #907): its store is named by `project`.
    func checkAttachments(_ attachments: [PromptAttachment], agent agentID: AgentID, project: ProjectID) async throws -> [PromptAttachment] {
        guard !attachments.isEmpty else { return [] }
        guard let attachmentStore else { throw Self.attachmentsUnavailable }
        let location = try attachmentStore.location(project: project, agent: agentID)
        return try await attachmentStore.resolve(attachments, in: location).map {
            PromptAttachment(number: $0.number, id: $0.info.id, info: $0.info)
        }
    }

    /// What rebuilt or mirrored user messages resolve their attachments against; nil without a store (events pass as they are).
    func attachmentResolver(for agentID: AgentID, in session: Session) async -> AttachmentResolver? {
        guard let attachmentStore, let location = try? attachmentStore.location(project: session.projectID, agent: agentID) else { return nil }
        return AttachmentResolver(index: await attachmentStore.index(in: location), directory: location.directory, aliases: await attachmentStore.aliases(in: location))
    }

    /// The agent's attachment directory (what a provider that names images by path accepts them from); nil without a store.
    func attachmentDirectory(of agentID: AgentID, in session: Session) -> URL? {
        try? attachmentStore?.location(project: session.projectID, agent: agentID).directory
    }

    /// A fork's attachments (#147): `source`'s store copied to `forked`'s (`AttachmentStore.copyStore`) and the fork's
    /// transcript pointed at the copy, so its rebuild resolves against its own store and outlives the source's. Logged,
    /// never thrown: a failed copy is removed and the fork goes on without it.
    func copyForkAttachments(from source: AgentID, to forked: AgentID, project: ProjectID, transcript: URL) async {
        guard let attachmentStore,
              let from = try? attachmentStore.location(project: project, agent: source),
              let to = try? attachmentStore.location(project: project, agent: forked) else { return }
        do {
            guard try await AttachmentStore.copyStore(from: from, to: to) else { return }
        } catch {
            Self.attachmentLogger.error("fork attachment copy failed: \(error.localizedDescription, privacy: .public)")
            await attachmentStore.removeStore(to)
            return
        }
        do {
            try await AttachmentStore.repointPaths(in: transcript, from: from, to: to)
        } catch {
            // Its images still resolve by hash; its file tokens keep naming the source's copies.
            Self.attachmentLogger.error("fork transcript repoint failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Removes the forked agent's attachment copy, for a fork that failed after `copyForkAttachments`.
    func discardForkAttachments(_ forked: AgentID, project: ProjectID) async {
        guard let attachmentStore, let location = try? attachmentStore.location(project: project, agent: forked) else { return }
        await attachmentStore.removeStore(location)
    }

    /// The prompt's attachments with their stored files; `attachmentNotFound` for an id the agent's store lacks.
    func resolveAttachments(
        _ attachments: [PromptAttachment], agent agentID: AgentID, in session: Session
    ) async throws -> (resolved: [ResolvedAttachment], location: AttachmentLocation?) {
        guard !attachments.isEmpty else { return ([], nil) }
        guard let attachmentStore else { throw Self.attachmentsUnavailable }
        let location = try attachmentStore.location(project: session.projectID, agent: agentID)
        return (try await attachmentStore.resolve(attachments, in: location), location)
    }

    /// Off the supervisor and the runner: image work for a turn (`AgentProvider.prepareAttachments`).
    @concurrent static func prepare(_ attachments: [ResolvedAttachment], provider: any AgentProvider, hook: (@Sendable () -> Void)?) async -> [ResolvedAttachment] {
        hook?()
        return await provider.prepareAttachments(attachments)
    }

    /// The turn's attachments made ready for `provider` (skipped, hook included, when there are none), with the aliases of
    /// what it will send recorded.
    func prepareTurnAttachments(_ resolved: [ResolvedAttachment], provider: any AgentProvider, location: AttachmentLocation?, agent agentID: AgentID) async -> [ResolvedAttachment] {
        guard !resolved.isEmpty else { return resolved }
        let prepared = await Self.prepare(resolved, provider: provider, hook: attachmentPrepareHook)
        if let location { await recordSentHashes(of: prepared, in: location, agent: agentID) }
        return prepared
    }

    /// The hashes of the bytes a provider sent for images that differ from the stored file (hashed off the actors).
    @concurrent static func sentHashes(of attachments: [ResolvedAttachment]) async -> [AttachmentID: AttachmentID] {
        var result: [AttachmentID: AttachmentID] = [:]
        for attachment in attachments {
            guard case .inline(_, let data)? = attachment.image else { continue }
            let hash = AttachmentID(hashing: data)
            if hash != attachment.info.id { result[hash] = attachment.info.id }
        }
        return result
    }

    /// Records the sent-bytes aliases of a prepared turn so a rebuilt transcript finds its images. A failed write is logged
    /// and the turn goes on (the rebuild then omits those images).
    func recordSentHashes(of attachments: [ResolvedAttachment], in location: AttachmentLocation, agent agentID: AgentID) async {
        let hashes = await Self.sentHashes(of: attachments)
        guard !hashes.isEmpty else { return }
        do {
            try await attachmentStore?.recordSentHashes(hashes, in: location)
        } catch {
            Self.attachmentLogger.error("Couldn't record the sent image hashes of \(agentID, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Marks the resolved attachments sent, before the prompt is launched or written, so the sweep never takes a file a turn is
    /// about to use (a launch that then fails leaves them kept like sent ones). A failed write is logged and the turn goes on:
    /// the attachments then look unsent to a later sweep, which spares them for a week.
    func recordSent(_ attachments: [ResolvedAttachment], in location: AttachmentLocation, agent agentID: AgentID) async {
        do {
            try await attachmentStore?.markSent(attachments.map(\.info.id), in: location)
        } catch {
            Self.attachmentLogger.error("Couldn't record the sent attachments of \(agentID, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Tells the agent's conversation that a queued prompt can't go out because attachments are gone from the store.
    func noteMissingAttachments(of prompt: QueuedPrompt, agent agentID: AgentID, in session: Session) async {
        guard let attachmentStore, let location = try? attachmentStore.location(project: session.projectID, agent: agentID) else { return }
        let index = await attachmentStore.index(in: location)
        let missing = (prompt.attachments ?? []).filter { index[$0.id] == nil }.map(\.number).sorted()
        guard !missing.isEmpty else { return }
        let which = missing.count == 1 ? "attachment #\(missing[0])" : "attachments " + missing.map { "#\($0)" }.joined(separator: ", ")
        let text = "A queued message can't be sent: \(which) \(missing.count == 1 ? "is" : "are") no longer available. Edit or remove it."
        hub.publish(.notice(AgentNotice(level: .warning, text: text, sentAt: now())), for: agentID)
    }
}
