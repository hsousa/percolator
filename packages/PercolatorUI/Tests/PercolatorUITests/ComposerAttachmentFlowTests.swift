import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing

@testable import PercolatorUI

/// The composer's attachment decisions (`ComposerAttachmentFlow`): attaching at the caret, the send gate, refusals, Edit.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ComposerAttachmentFlowTests {
    final class FakeUploads {
        var started: [UploadSource] = []
        var tokens: [UploadToken] = []
        var cancelled: [UploadToken] = []

        func start(_ source: UploadSource) -> UploadToken {
            started.append(source)
            let token = UploadToken()
            tokens.append(token)
            return token
        }

        func cancel(_ token: UploadToken) { cancelled.append(token) }
    }

    static let png = UploadSource.data(Data([1]), name: "a.png", mimeType: "image/png")
    static let pdf = UploadSource.data(Data([1, 2]), name: "b.pdf", mimeType: "application/pdf")
    static func info(_ byte: UInt8, kind: AttachmentKind = .image) -> AttachmentInfo {
        AttachmentInfo(id: AttachmentID(hashing: Data([byte])), name: "f\(byte)", kind: kind, mimeType: "image/png", size: Int64(byte))
    }

    static func attach(
        _ sources: [UploadSource], to draft: inout ComposerAttachments, text: String, caret: Int?, fake: FakeUploads
    ) -> ComposerAttachmentFlow.Attached {
        let index = caret.map { text.index(text.startIndex, offsetBy: $0) }
        return ComposerAttachmentFlow.attach(
            sources.map(ComposerAttachmentFlow.described), to: &draft, text: text, selection: index.map { $0..<$0 },
            start: fake.start, cancel: fake.cancel)
    }

    // MARK: Attaching

    @Test func eachSourceIsAddedInOrderWithItsTokenAtTheCaret() throws {
        var draft = ComposerAttachments()
        let fake = FakeUploads()
        let result = Self.attach([Self.png, Self.pdf], to: &draft, text: "look here", caret: 4, fake: fake)
        #expect(result.text == "look [Image #1] [File #2] here")
        let caret = try #require(result.caret)
        #expect(result.text.distance(from: result.text.startIndex, to: caret) == 25)
        #expect(result.notice == nil)
        #expect(fake.started == [Self.png, Self.pdf])
        #expect(draft.items.map(\.token) == fake.tokens)
        #expect(draft.items.map(\.name) == ["a.png", "b.pdf"])
        #expect(fake.cancelled.isEmpty)
    }

    @Test func withoutASelectionTokensAreAppended() {
        var draft = ComposerAttachments()
        let result = Self.attach([Self.png], to: &draft, text: "hi", caret: nil, fake: FakeUploads())
        #expect(result.text == "hi [Image #1]")
    }

    /// A typed `[Image #3]` already in the text is never auto-placed: numbering moves past it.
    @Test func numbersSkipTokensAlreadyTyped() {
        var draft = ComposerAttachments()
        let result = Self.attach([Self.png], to: &draft, text: "[Image #3]", caret: nil, fake: FakeUploads())
        #expect(result.text == "[Image #3] [Image #4]")
    }

    @Test func aFullDraftSaysSoAndStopsWithoutKeepingTheUpload() {
        var draft = ComposerAttachments()
        let fake = FakeUploads()
        let filled = Self.attach(Array(repeating: Self.png, count: 20), to: &draft, text: "", caret: nil, fake: fake)
        #expect(filled.notice == nil && draft.items.count == 20)
        let over = Self.attach([Self.png, Self.pdf], to: &draft, text: filled.text, caret: nil, fake: fake)
        #expect(over.notice == "At most 20 attachments per message")
        #expect(over.text == filled.text)
        #expect(draft.items.count == 20)
        #expect(fake.cancelled == [fake.tokens[20]]) // the 21st started, then cancelled; the 22nd never started
        #expect(fake.started.count == 21)
    }

    @Test func anExhaustedDraftSaysSo() throws {
        var draft = try JSONDecoder().decode(ComposerAttachments.self, from: Data(#"{"items":[],"nextNumber":1000001}"#.utf8))
        let fake = FakeUploads()
        let result = Self.attach([Self.png], to: &draft, text: "x", caret: nil, fake: fake)
        #expect(result.notice == "This draft can't number any more attachments. Send it or start a new message.")
        #expect(result.text == "x")
        #expect(fake.cancelled == fake.tokens)
        #expect(draft.isEmpty)
    }

    // MARK: Send gate

    @Test func aReadyPressSendsThePlacedAttachments() {
        var draft = ComposerAttachments()
        let token = UploadToken()
        _ = draft.add(name: "a", kind: .image, size: 1, token: token)
        draft.apply([token: .ready(Self.info(1))])
        #expect(ComposerAttachmentFlow.press("see [Image #1]", attachments: draft)
            == .send([PromptAttachment(number: 1, id: Self.info(1).id)]))
        #expect(ComposerAttachmentFlow.press("plain", attachments: draft) == .send([])) // detached: not sent
    }

    @Test func slashCommandsIgnoreAttachments() {
        var draft = ComposerAttachments()
        _ = draft.add(name: "a", kind: .image, size: 1, token: UploadToken())
        #expect(ComposerAttachmentFlow.press("/review [Image #1]", attachments: draft) == .send([]))
    }

    @Test func blockedOrEmptyPressesDoNothing() {
        var draft = ComposerAttachments()
        let token = UploadToken()
        _ = draft.add(name: "a", kind: .image, size: 1, token: token)
        draft.apply([token: .failed(.connectionLost)])
        #expect(ComposerAttachmentFlow.press("x [Image #1]", attachments: draft) == .none)
        #expect(ComposerAttachmentFlow.press("  ", attachments: ComposerAttachments()) == .none)
    }

    @Test func aPressWaitingForUploadsSendsWhenTheyFinish() {
        var draft = ComposerAttachments()
        let token = UploadToken()
        _ = draft.add(name: "a", kind: .image, size: 1, token: token)
        let text = "see [Image #1]"
        #expect(ComposerAttachmentFlow.press(text, attachments: draft) == .wait)
        draft.apply([token: .uploading(0.5)])
        #expect(ComposerAttachmentFlow.resolve(pending: text, text: text, attachments: draft) == .keep)
        draft.apply([token: .ready(Self.info(1))])
        #expect(ComposerAttachmentFlow.resolve(pending: text, text: text, attachments: draft)
            == .send([PromptAttachment(number: 1, id: Self.info(1).id)]))
    }

    @Test func editingCancelsAKeptPress() {
        var draft = ComposerAttachments()
        _ = draft.add(name: "a", kind: .image, size: 1, token: UploadToken())
        #expect(ComposerAttachmentFlow.resolve(pending: "see [Image #1]", text: "see [Image #1]!", attachments: draft) == .cancel)
    }

    @Test func aFailedUploadCancelsAKeptPress() {
        var draft = ComposerAttachments()
        let token = UploadToken()
        _ = draft.add(name: "a", kind: .image, size: 1, token: token)
        draft.apply([token: .failed(.connectionLost)])
        #expect(ComposerAttachmentFlow.resolve(pending: "[Image #1]", text: "[Image #1]", attachments: draft) == .cancel)
    }

    @Test func blockedDisablesSendButWaitingKeepsItEnabled() {
        var draft = ComposerAttachments()
        let token = UploadToken()
        _ = draft.add(name: "a", kind: .image, size: 1, token: token)
        #expect(ComposerState.canSend(text: "[Image #1]", attachments: draft, isSending: false))          // waiting: the press is kept
        #expect(!ComposerState.canSend(text: "  ", attachments: ComposerAttachments(), isSending: false))
        draft.apply([token: .failed(.connectionLost)])
        #expect(!ComposerState.canSend(text: "hi [Image #1]", attachments: draft, isSending: false))
        #expect(ComposerState.canSend(text: "hi", attachments: draft, isSending: false))                  // detached error
        #expect(ComposerState.canSend(text: "/model", attachments: draft, isSending: false))              // slash: attachments ignored
        #expect(!ComposerState.canSend(text: "hi", attachments: draft, isSending: true))
        #expect(!ComposerState.canSend(text: "hi", attachments: draft, isSending: false, isDisabled: true))
    }

    // MARK: After a send

    /// Dimmed (detached) items are dropped on send too (the agreed design); one attached while the send was in flight stays.
    @Test func aSentPromptTakesEveryItemItHadAndTheirUploads() {
        var draft = ComposerAttachments()
        let sent = UploadToken(), detached = UploadToken(), later = UploadToken()
        _ = draft.add(name: "a", kind: .image, size: 1, token: sent)
        _ = draft.add(name: "b", kind: .image, size: 1, token: detached)
        draft.apply([sent: .ready(Self.info(1)), detached: .ready(Self.info(2))])
        let atSend = Set(draft.items.map(\.number))
        _ = draft.add(name: "c", kind: .image, size: 1, token: later)
        let tokens = ComposerAttachmentFlow.afterSend(removing: atSend, attachments: &draft)
        #expect(tokens == [sent, detached])
        #expect(draft.items.map(\.number) == [3])
        #expect(draft.nextNumber == 4)
    }

    @Test func attachmentNotFoundMarksThatItemMissing() {
        var draft = ComposerAttachments()
        let token = UploadToken()
        _ = draft.add(name: "a", kind: .image, size: 1, token: token)
        draft.apply([token: .ready(Self.info(1))])
        ComposerAttachmentFlow.noteRefusal(ProtocolError(code: .attachmentNotFound, message: "No attachment \(Self.info(1).id.rawValue)"), in: &draft)
        #expect(draft.items.first?.state == .missing)
        #expect(draft.sendability("[Image #1]") == .blocked(errorCount: 1))
    }

    @Test func otherRefusalsChangeNothing() {
        var draft = ComposerAttachments()
        let token = UploadToken()
        _ = draft.add(name: "a", kind: .image, size: 1, token: token)
        draft.apply([token: .ready(Self.info(1))])
        let before = draft
        ComposerAttachmentFlow.noteRefusal(ProtocolError(code: .notFound, message: "No attachment \(Self.info(1).id.rawValue)"), in: &draft)
        ComposerAttachmentFlow.noteRefusal(nil, in: &draft)
        #expect(draft == before)
    }

    // MARK: Edit of a queued message

    @Test func editRestoresTextAndStrip() {
        var draft = ComposerAttachments()
        let insertion = ComposerInsertion(
            serial: 1, text: "see [Image #4] and [File #7]",
            attachments: [PromptAttachment(number: 4, id: Self.info(1).id, info: Self.info(1)),
                          PromptAttachment(number: 7, id: Self.info(2).id, info: Self.info(2, kind: .file))])
        let restored = ComposerAttachmentFlow.restore(insertion, text: "", attachments: &draft)
        #expect(restored.text == "see [Image #1] and [File #2]")
        #expect(restored.notice == nil)
        #expect(draft.items.map(\.state) == [.ready, .ready])
        #expect(draft.outgoing(restored.text).map(\.id) == [Self.info(1).id, Self.info(2).id])
    }

    @Test func editSaysHowManyAttachmentsDidntFit() {
        var draft = ComposerAttachments()
        for _ in 0..<19 { _ = draft.add(name: "a", kind: .image, size: 1, token: UploadToken()) }
        let insertion = ComposerInsertion(
            serial: 1, text: "[Image #1] [Image #2] [Image #3]",
            attachments: (1...3).map { PromptAttachment(number: Int($0), id: Self.info($0).id, info: Self.info($0)) })
        let restored = ComposerAttachmentFlow.restore(insertion, text: "typed", attachments: &draft)
        #expect(restored.notice == "2 attachments didn't fit")
        #expect(draft.items.count == 20)
        #expect(restored.text.hasPrefix("typed\n\n[Image #20]"))
        var one = ComposerAttachments()
        for _ in 0..<20 { _ = one.add(name: "a", kind: .image, size: 1, token: UploadToken()) }
        let single = ComposerInsertion(serial: 2, text: "[Image #1]", attachments: [PromptAttachment(number: 1, id: Self.info(1).id, info: Self.info(1))])
        #expect(ComposerAttachmentFlow.restore(single, text: "", attachments: &one).notice == "1 attachment didn't fit")
    }

    @Test func editTakesTheQueuedPromptsAttachmentsAlong() {
        let taken = QueueTaken(text: "x [Image #1]", attachments: [PromptAttachment(number: 1, id: Self.info(1).id, info: Self.info(1))])
        let insertion = AgentSurfaceRules.insertion(taking: taken, after: nil)
        #expect(insertion == ComposerInsertion(serial: 1, text: "x [Image #1]", attachments: taken.attachments ?? []))
    }

    // MARK: Notices

    /// A notice raised together with the text change it caused stays; typing after it dismisses it.
    @Test func aNoticeSurvivesTheTextChangeThatRaisedIt() {
        #expect(!ComposerState.dismissesNotice(newText: "x [Image #1]", heldFor: "x [Image #1]"))
        #expect(ComposerState.dismissesNotice(newText: "x [Image #1]!", heldFor: "x [Image #1]"))
        #expect(ComposerState.dismissesNotice(newText: "typed", heldFor: nil))
        #expect(!ComposerState.dismissesNotice(newText: "", heldFor: nil))
    }
}
