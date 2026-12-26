import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// One window's composer drafts (#1076), one per agent, kept by the shell so uploads and a kept press outlive the agent
/// tab. Each starts from the scene's stored text and attachments and goes back there.
@MainActor final class ComposerDrafts {
    private struct Entry {
        let draft: ComposerDraft
        let scope: HostScope
        let scene: Binding<ClientSceneState>
    }

    /// The draft its own hooks write the text of.
    @MainActor private final class Made {
        weak var draft: ComposerDraft?
    }

    private var entries: [AgentID: [HostRef: Entry]] = [:]

    /// The agent's draft on `scope`'s host; made anew when the host's scope was replaced (its uploads went with it).
    /// Called from view bodies: writes no scene state.
    func draft(for agent: AgentID, scope: HostScope, scene: Binding<ClientSceneState>) -> ComposerDraft {
        let old = entries[agent]?[scope.ref]
        if let old, old.scope === scope { return old.draft }
        let made = Made()
        let draft = ComposerDraft(
            text: old?.draft.text ?? scene.wrappedValue.draft(for: agent),
            attachments: Self.ready(old?.draft.attachments ?? scene.wrappedValue.draftAttachments(for: agent)),
            uploads: scope.attachmentUploads.uploads(for: agent),
            // iOS has no image size setting of its own: the project's, else the standard one.
            hooks: .host(
                agent: agent, sessions: scope.agentSessions, store: scope.store, clientImageSize: { .standard },
                persistText: { scene.wrappedValue.setDraft($0, for: agent) },
                persistAttachments: { attachments in
                    var state = scene.wrappedValue
                    state.setDraftAttachments(attachments, for: agent)
                    // With its tokens: attachments stored without the text naming them would come back detached.
                    if let text = made.draft?.text { state.setDraft(text, for: agent) }
                    scene.wrappedValue = state
                }))
        made.draft = draft
        entries[agent, default: [:]][scope.ref] = Entry(draft: draft, scope: scope, scene: scene)
        return draft
    }

    /// Puts `text` in `agent`'s composer on `host` (a first prompt that couldn't start), its tab already open or not.
    func seed(_ text: String, for agent: AgentID, on host: HostRef, scene: Binding<ClientSceneState>) {
        scene.wrappedValue.setDraft(text, for: agent)
        entries[agent]?[host]?.draft.setText(text)
    }

    /// What `agent`'s message field holds on `host`, its tab opened yet or not.
    func text(for agent: AgentID, on host: HostRef, scene: ClientSceneState) -> String {
        entries[agent]?[host]?.draft.text ?? scene.draft(for: agent)
    }

    /// Writes every draft's text to its scene: typing doesn't (every key would redraw the shell), so this runs as a tab
    /// goes and as the scene leaves the foreground.
    func flush() {
        for (agent, hosts) in entries {
            for entry in hosts.values { Self.writeText(of: entry, agent: agent) }
        }
    }

    /// Drops the drafts, and their stored text and attachments, of hosts no longer registered (no key in `live`) and of
    /// agents a connected host no longer has (a nil value: not connected, everything stays).
    func prune(_ live: [HostRef: Set<AgentID>?]) {
        for (agent, hosts) in entries {
            for (ref, entry) in hosts {
                if let agents = live[ref], agents?.contains(agent) ?? true { continue }
                entries[agent]?[ref] = nil
                // The stored draft is keyed by the agent alone: it stays while another host's draft holds it.
                guard entries[agent]?.isEmpty == true else { continue }
                entries[agent] = nil
                var state = entry.scene.wrappedValue
                state.setDraft("", for: agent)
                state.setDraftAttachments(ComposerAttachments(), for: agent)
                entry.scene.wrappedValue = state
            }
        }
    }

    /// What a new draft can use: ready items only (what the scene encodes); an unfinished upload's token belongs to the
    /// replaced scope.
    private static func ready(_ attachments: ComposerAttachments) -> ComposerAttachments {
        (try? JSONDecoder().decode(ComposerAttachments.self, from: JSONEncoder().encode(attachments))) ?? ComposerAttachments()
    }

    private static func writeText(of entry: Entry, agent: AgentID) {
        guard entry.scene.wrappedValue.draft(for: agent) != entry.draft.text else { return }
        entry.scene.wrappedValue.setDraft(entry.draft.text, for: agent)
    }
}
