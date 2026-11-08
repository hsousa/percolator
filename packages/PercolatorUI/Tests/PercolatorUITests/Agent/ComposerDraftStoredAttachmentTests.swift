import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing

@testable import PercolatorUI

/// A stored attachment (a simulator screenshot the daemon committed, #290) joins the draft without an upload.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ComposerDraftStoredAttachmentTests {
    static func info(_ byte: UInt8) -> AttachmentInfo {
        AttachmentInfo(id: AttachmentID(hashing: Data([byte])), name: "Simulator.png", kind: .image, mimeType: "image/png", size: 1)
    }

    @Test func aStoredAttachmentJoinsAsAReadyItemAfterTheText() {
        let host = DraftHost()
        let draft = ComposerDraftTests.make(host, transport: GatedAttachmentTransport(), text: "look")
        let first = Self.info(1)
        #expect(draft.attachStored(first) == nil)
        #expect(draft.text == "look [Image #1]")
        #expect(draft.attachments.items.first?.state == .ready)
        #expect(draft.attachments.items.first?.info == first)
        #expect(host.texts.last == "look [Image #1]")
        #expect(host.persisted.last?.items.count == 1)
        #expect(draft.attachStored(Self.info(2)) == nil)
        #expect(draft.text == "look [Image #1] [Image #2]")
        #expect(draft.attachments.items.map(\.number) == [1, 2])
    }

    @Test func anEmptyDraftTakesTheTokenAlone() {
        let draft = ComposerDraftTests.make(DraftHost(), transport: GatedAttachmentTransport())
        draft.attachStored(Self.info(1))
        #expect(draft.text == "[Image #1]")
    }

    @Test func aFullStripRefusesWithANotice() {
        let draft = ComposerDraftTests.make(DraftHost(), transport: GatedAttachmentTransport(), text: "x")
        for byte in 0..<UInt8(AttachmentLimits.maxPerPrompt) { #expect(draft.attachStored(Self.info(byte)) == nil) }
        let before = draft.text
        let notice = draft.attachStored(Self.info(250))
        #expect(notice != nil)
        #expect(draft.attachments.items.count == AttachmentLimits.maxPerPrompt)
        #expect(draft.text == before)
    }

    /// A refused stored attachment changes nothing, a kept press included; an accepted one cancels it (an edit).
    @Test func aRefusedStoredAttachmentKeepsAKeptPress() {
        let draft = ComposerDraftTests.make(DraftHost(), transport: GatedAttachmentTransport())
        _ = ComposerDraftTests.attached(draft) // one placed upload, still running
        for byte in 1..<UInt8(AttachmentLimits.maxPerPrompt) { draft.attachStored(Self.info(byte)) }
        #expect(draft.press(draft.text) == .wait)
        let kept = draft.pendingSend
        #expect(kept != nil)
        #expect(draft.attachStored(Self.info(250)) != nil)
        #expect(draft.pendingSend == kept)
    }

    @Test func anAcceptedStoredAttachmentCancelsAKeptPress() {
        let draft = ComposerDraftTests.make(DraftHost(), transport: GatedAttachmentTransport())
        _ = ComposerDraftTests.attached(draft)
        #expect(draft.press(draft.text) == .wait)
        #expect(draft.attachStored(Self.info(9)) == nil)
        #expect(draft.pendingSend == nil)
    }
}
