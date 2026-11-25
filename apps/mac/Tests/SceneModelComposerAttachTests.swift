import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Testing
@testable import Percolator_Dev

@MainActor @Suite(.timeLimit(.minutes(1))) struct SceneModelComposerAttachTests {
    static let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
    static let info = AttachmentInfo(id: AttachmentID(hashing: Data([7])), name: "Simulator.png", kind: .image, mimeType: "image/png", size: 10)

    /// No upload ever runs here: the transport is never asked.
    private func draft() -> ComposerDraft {
        ComposerDraft(text: "", attachments: ComposerAttachments(),
                      uploads: AttachmentUploads(agent: Self.agent, transport: { nil }),
                      hooks: .init(send: { _, _, _ in .sent }, persistText: { _ in }, persistAttachments: { _ in }))
    }

    @Test func anExistingDraftTakesTheAttachmentAtOnce() {
        let scene = SceneModel()
        let made = scene.composerDraft(for: Self.agent, make: draft)
        scene.attachToComposer(StoredAttachment(info: Self.info), agent: Self.agent)
        #expect(made.attachments.items.map(\.info) == [Self.info])
    }

    @Test func aDraftMadeLaterTakesThePendingAttachment() {
        let scene = SceneModel()
        scene.attachToComposer(StoredAttachment(info: Self.info), agent: Self.agent)
        let made = scene.composerDraft(for: Self.agent, make: draft)
        #expect(made.attachments.items.map(\.info) == [Self.info])
        #expect(scene.composerDraft(for: Self.agent, make: draft).attachments.items.count == 1)   // not applied twice
    }

    /// #395: the pending screenshot arrives placed (its token in the draft's text, which the composer starts from) and
    /// the stored draft text follows, so nothing shows it detached.
    @Test func aPendingAttachmentArrivesPlacedInTheDraftText() {
        let scene = SceneModel()
        scene.setDraft("look", for: Self.agent)
        scene.attachToComposer(StoredAttachment(info: Self.info), agent: Self.agent)
        // As `ComposerDraftHost.make`: the stored text, and its text hook writing back to the window's state.
        let made = scene.composerDraft(for: Self.agent) {
            ComposerDraft(text: scene.state.draft(for: Self.agent), attachments: ComposerAttachments(),
                          uploads: AttachmentUploads(agent: Self.agent, transport: { nil }),
                          hooks: .init(send: { _, _, _ in .sent }, persistText: { scene.setDraft($0, for: Self.agent) },
                                       persistAttachments: { _ in }))
        }
        #expect(made.text == "look [Image #1]")
        #expect(made.attachments.placement(in: made.text) == [1: .placed])
        #expect(scene.state.draft(for: Self.agent) == made.text)
    }

    /// A seed for an agent whose draft this window already made reaches that draft too: the composer starts from it.
    @Test func aSeedReachesAnExistingDraft() {
        let scene = SceneModel()
        let made = scene.composerDraft(for: Self.agent, make: draft)
        scene.seedDraft("Fix it", for: Self.agent)
        #expect(made.text == "Fix it")
        #expect(scene.state.draft(for: Self.agent) == "Fix it")
    }

    /// #800: a draft's send runs the after-send step from the draft's hooks, whether or not a composer shows the agent (a
    /// kept press resolving after a switch): only its agent's start error goes and only its transcript is asked to re-pin.
    @Test func aDraftSendClearsItsAgentsStartErrorAndRepinsItsTranscript() {
        let scene = SceneModel()
        let other = AgentID(host: HostID(rawValue: "h"), local: "b")
        scene.startErrors[Self.agent] = "Couldn't start"
        scene.startErrors[other] = "kept"
        let sessions = AgentSessionRegistry { AgentSession(agent: $0, source: { nil }) }
        let hooks = ComposerDraftHost.hooks(agent: Self.agent, scene: scene, sessions: sessions)
        hooks.didSend()
        #expect(scene.startErrors == [other: "kept"])
        #expect(scene.surfaceState(for: Self.agent).followRequest == 1)
        #expect(scene.surfaceState(for: other).followRequest == 0)
        hooks.didSend()  // a later send is harmless
        #expect(scene.surfaceState(for: Self.agent).followRequest == 2)
    }

    @Test func aPendingAttachmentGoesWithItsAgent() {
        let scene = SceneModel()
        scene.attachToComposer(StoredAttachment(info: Self.info), agent: Self.agent)
        scene.projectsChanged([], sessions: [])
        #expect(scene.composerDraft(for: Self.agent, make: draft).attachments.items.isEmpty)
    }
}
