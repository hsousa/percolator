import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing

@testable import PercolatorUI

/// The wiring both apps give a hosted draft.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ComposerDraftHostTests {
    final class Recorded {
        var texts: [String] = []
        var persisted: [ComposerAttachments] = []
        var afterSends = 0
    }

    static let agent = ComposerDraftTests.agent
    static let png = ComposerDraftTests.png

    static func hooks(_ recorded: Recorded, sessions: AgentSessionRegistry, size: ImageSizePreset = .large) -> ComposerDraft.Hooks {
        ComposerDraft.Hooks.host(
            agent: agent, sessions: sessions, store: nil, clientImageSize: { size },
            persistText: { recorded.texts.append($0) }, persistAttachments: { recorded.persisted.append($0) },
            didSend: { recorded.afterSends += 1 })
    }

    @Test func theHooksReachTheHost() async {
        let recorded = Recorded()
        var leased: [AgentID] = []
        let sessions = AgentSessionRegistry {
            leased.append($0)
            return AgentSession(agent: $0, source: { nil })
        }
        let hooks = Self.hooks(recorded, sessions: sessions, size: .medium)
        #expect(hooks.imageSize() == .medium)
        #expect(hooks.derive == nil, "nothing to derive with without a store")
        hooks.persistText("a")
        hooks.persistAttachments(ComposerAttachments())
        hooks.didSend()
        #expect(recorded.texts == ["a"])
        #expect(recorded.persisted == [ComposerAttachments()])
        #expect(recorded.afterSends == 1)
        // A send goes through the agent's shared session (here without a link: refused), whose lease is released.
        guard case .refused = await hooks.send("hi", [], .init()) else {
            Issue.record("sent without a link")
            return
        }
        #expect(leased == [Self.agent])
        #expect(sessions.existing(Self.agent) == nil, "released after the send")
    }

    /// #989: a send while the host isn't linked comes back (text and items) with the session's not-connected failure, so
    /// the composer offers Retry; Retry (Send of what came back) once linked goes and clears it.
    @Test func aNotConnectedSendComesBackAndRetrySendsItOnceLinked() async {
        let source = QuestionDraftBindingTests.Source()
        let linked = Mutex(false)
        let session = AgentSession(agent: Self.agent, source: { linked.withLock { $0 } ? source : nil })
        let sessions = AgentSessionRegistry { _ in session }
        var attachments = ComposerAttachments()
        let token = UploadToken()
        _ = attachments.add(name: "a", kind: .image, size: 1, token: token)
        attachments.apply([token: .ready(ComposerDraftTests.info)])
        let uploads = AttachmentUploads(agent: Self.agent, transport: { GatedAttachmentTransport() })
        let prompt = "x [Image #1]"
        let draft = ComposerDraft(text: prompt, attachments: attachments, uploads: uploads, hooks: Self.hooks(Recorded(), sessions: sessions))
        #expect(await draft.send(prompt, attachments: attachments.outgoing(prompt)) == false)
        #expect(draft.text == prompt)
        #expect(draft.attachments.items.map(\.number) == [1])
        #expect(session.failure == NotConnected.text(.message))
        #expect(ComposerState.offersRetry(
            sendNotConnected: session.sendNotConnected, text: draft.text, attachments: draft.attachments, isSending: draft.isBusy))
        linked.withLock { $0 = true }
        #expect(await draft.send(draft.text, attachments: draft.attachments.outgoing(draft.text)))
        #expect(draft.text == "" && draft.attachments.isEmpty)
        #expect(session.failure == nil && !session.sendNotConnected)
    }

    @Test func aStoreAddsDerive() {
        let scope = HostScopeTests.scope(HostFixtures.hosts())
        let hooks = ComposerDraft.Hooks.host(
            agent: Self.agent, sessions: scope.agentSessions, store: scope.store, clientImageSize: { .large },
            persistText: { _ in }, persistAttachments: { _ in })
        #expect(hooks.derive != nil)
        #expect(hooks.imageSize() == .large, "an unknown agent's project sets nothing")
    }

    @Test func noSendWhileAttachmentsAreStillBeingRead() {
        let draft = ComposerDraftTests.make(DraftHost(), transport: GatedAttachmentTransport())
        _ = ComposerDraftTests.attached(draft)
        #expect(draft.press(draft.text) == .wait)
        draft.beginLoading()
        draft.beginLoading()
        #expect(draft.pendingSend == nil, "a kept press is cancelled, as by any edit")
        #expect(draft.isBusy && draft.showsProgress)
        #expect(draft.press("hi") == .none)
        draft.endLoading()
        #expect(draft.isBusy)
        draft.endLoading()
        #expect(!draft.isBusy && !draft.showsProgress)
    }

    static func input(files: AttachmentPreviewFiles) -> (ComposerAttachmentsInput, ComposerDraft) {
        let scope = HostScopeTests.scope(HostFixtures.hosts())
        let draft = ComposerDraftTests.make(DraftHost(), transport: GatedAttachmentTransport())
        let input = ComposerAttachmentsInput.hosted(
            draft: draft, agent: agent, host: scope, files: files, testAttachFile: URL(filePath: "/tmp/x"))
        return (input, draft)
    }

    @Test func quickLookShowsALocalOriginalOrAFileOfItsBytes() async throws {
        let root = AttachmentPreviewFilesTests.root()
        let files = AttachmentPreviewFiles(root: root)
        defer { files.removeAll() }
        let (input, draft) = Self.input(files: files)
        #expect(input.draft === draft)
        #expect(input.previews != nil)
        #expect(input.testAttachFile == URL(filePath: "/tmp/x"))
        #expect(input.transcriptPreviewFile != nil)
        _ = ComposerDraftTests.attached(draft)
        let item = try #require(draft.attachments.item(1))
        let original = URL(filePath: "/tmp/original.png")
        #expect(await input.previewFile(item, .file(original)) == original)
        let written = try #require(await input.previewFile(item, Self.png))
        #expect(written.path.hasPrefix(root.path))
        #expect(written.lastPathComponent == "a.png")
        #expect((try? Data(contentsOf: written)) == Data([1]))
        #expect(await input.previewFile(item, nil) == nil, "no source and nothing stored yet")
    }
}
