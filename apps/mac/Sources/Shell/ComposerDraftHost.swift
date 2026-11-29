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

    /// The shared hosted hooks (`ComposerDraft.Hooks.host`) over this window's stored draft and this Mac's image size.
    static func hooks(
        agent: AgentID, scene: SceneModel, sessions: AgentSessionRegistry, store: DaemonStore? = nil,
        defaults: UserDefaults = .standard
    ) -> ComposerDraft.Hooks {
        ComposerDraft.Hooks.host(
            agent: agent, sessions: sessions, store: store, clientImageSize: { ImageSizeSetting.current(defaults) },
            persistText: { [weak scene] in scene?.setDraft($0, for: agent) },
            persistAttachments: { [weak scene] in scene?.setDraftAttachments($0, for: agent) },
            // #800: the agent's after-send step from the draft, so a kept press sending after a switch still runs it.
            didSend: { [weak scene] in
                scene?.surfaceState(for: agent).follow()
                scene?.clearStartError(agent)
            })
    }
}
