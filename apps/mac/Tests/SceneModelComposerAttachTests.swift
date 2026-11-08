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
                      hooks: .init(send: { _, _ in .sent }, persistText: { _ in }, persistAttachments: { _ in }))
    }

    @Test func anExistingDraftTakesTheAttachmentAtOnce() {
        let scene = SceneModel()
        let made = scene.composerDraft(for: Self.agent, make: draft)
        scene.attachToComposer(Self.info, agent: Self.agent)
        #expect(made.attachments.items.map(\.info) == [Self.info])
    }

    @Test func aDraftMadeLaterTakesThePendingAttachment() {
        let scene = SceneModel()
        scene.attachToComposer(Self.info, agent: Self.agent)
        let made = scene.composerDraft(for: Self.agent, make: draft)
        #expect(made.attachments.items.map(\.info) == [Self.info])
        #expect(scene.composerDraft(for: Self.agent, make: draft).attachments.items.count == 1)   // not applied twice
    }

    @Test func aPendingAttachmentGoesWithItsAgent() {
        let scene = SceneModel()
        scene.attachToComposer(Self.info, agent: Self.agent)
        scene.projectsChanged([], sessions: [])
        #expect(scene.composerDraft(for: Self.agent, make: draft).attachments.items.isEmpty)
    }
}
