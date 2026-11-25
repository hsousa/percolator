import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// Builds a window's `ComposerDraft` for an agent (#130): its text and attachments start from the window's stored draft
/// and go back there; its sends hold the agent's shared session for the call (the tab may be gone by then).
@MainActor enum ComposerDraftHost {
    static func make(agent: AgentID, scene: SceneModel, host: HostScope) -> ComposerDraft {
        ComposerDraft(
            text: scene.unobservedState.draft(for: agent), attachments: scene.unobservedState.draftAttachments(for: agent),
            uploads: host.attachmentUploads.uploads(for: agent),
            hooks: hooks(agent: agent, scene: scene, sessions: host.agentSessions, store: host.store))
    }

    /// `store` (#271): the project's image size over this Mac's setting, and `attachment.derive` on its connection.
    static func hooks(
        agent: AgentID, scene: SceneModel, sessions: AgentSessionRegistry, store: DaemonStore? = nil,
        defaults: UserDefaults = .standard
    ) -> ComposerDraft.Hooks {
        weak let weakStore = store
        let imageSize: @MainActor () -> ImageSizePreset = {
            let client = ImageSizeSetting.current(defaults)
            guard let store = weakStore else { return client }
            return ImageSizePolicy.effective(client: client, agent: agent, store: store)
        }
        var derive: (@MainActor (AttachmentID, ImageSizePreset) async throws -> AttachmentInfo)?
        if store != nil {
            derive = { id, preset in
                guard let store = weakStore else { throw ClientError.connectionClosed }
                return try await store.deriveAttachment(agent: agent, id: id, imageSize: preset)
            }
        }
        return ComposerDraft.Hooks(
            send: { text, attachments, declining in
                let lease = SessionLease.acquire(agent, from: sessions)
                defer { lease.release() }
                if await lease.session.sendTyped(text, attachments: attachments, declining: declining) { return .sent }
                return .refused(lease.session.lastSendError)
            },
            persistText: { [weak scene] in scene?.setDraft($0, for: agent) },
            persistAttachments: { [weak scene] in scene?.setDraftAttachments($0, for: agent) },
            imageSize: imageSize, derive: derive,
            // #800: the agent's after-send step from the draft, so a kept press sending after a switch still runs it.
            didSend: { [weak scene] in
                scene?.surfaceState(for: agent).follow()
                scene?.clearStartError(agent)
            })
    }
}
