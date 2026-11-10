import Foundation
import PercolatorClient
import PercolatorProtocol

/// The composer's attachment decisions (#130), pure so they are tested without a view: attaching at the caret, the send
/// gate (a press kept while uploads finish), what a send or a refusal changes, and a queued message's Edit.
enum ComposerAttachmentFlow {
    struct Attached: Equatable {
        var text: String
        /// Where the caret goes (after the last token); nil when nothing was inserted.
        var caret: String.Index?
        /// Why some sources weren't attached (`.full`, `.exhausted`).
        var notice: String?
    }

    /// A source with what the strip shows of it before the upload knows more (a file's size is a stat: `describe` runs off
    /// the main actor).
    struct DescribedSource: Sendable {
        var source: UploadSource
        var name: String
        var kind: AttachmentKind
        var size: Int64?
    }

    nonisolated static func described(_ source: UploadSource) -> DescribedSource {
        let described = AttachmentUploads.describe(source)
        return DescribedSource(source: source, name: described.name, kind: described.kind, size: described.size)
    }

    /// `described` for each source, in order, off the main actor.
    @concurrent static func describe(_ sources: [UploadSource]) async -> [DescribedSource] { sources.map(described) }

    /// Adds each source in order (`start` begins its upload), putting its token at the caret, which moves past it. The
    /// first one that doesn't fit stops the rest: its upload is cancelled and `notice` says why.
    @MainActor static func attach(
        _ sources: [DescribedSource], to attachments: inout ComposerAttachments, text: String, selection: Range<String.Index>?,
        imageSize: ImageSizePreset = .original, start: (UploadSource) -> UploadToken, cancel: (UploadToken) -> Void
    ) -> Attached {
        var result = Attached(text: text, caret: nil, notice: nil)
        var range = selection
        for described in sources {
            let token = start(described.source)
            switch attachments.add(name: described.name, kind: described.kind, size: described.size, token: token, text: result.text,
                                   imageSize: imageSize) {
            case .added(let item):
                let inserted = ComposerTokenInsertion.insert(item.tokenText, into: result.text, replacing: range)
                result.text = inserted.text
                result.caret = inserted.caret
                range = inserted.caret..<inserted.caret
            case .full:
                cancel(token)
                result.notice = String(localized: "At most \(AttachmentLimits.maxPerPrompt) attachments per message", bundle: .module)
                return result
            case .exhausted:
                cancel(token)
                result.notice = String(localized: "This draft can't number any more attachments. Send it or start a new message.", bundle: .module)
                return result
            }
        }
        return result
    }

    enum Press: Equatable {
        /// Send now with these attachments.
        case send([PromptAttachment])
        /// Keep the press until the placed uploads finish (`resolve`).
        case wait
        /// Nothing to send, or a placed item is in error.
        case none
    }

    /// Send pressed (or Return) with `prompt`: a slash command goes without attachments (they stay in the draft).
    static func press(_ prompt: String, attachments: ComposerAttachments) -> Press {
        if prompt.hasPrefix("/") { return ComposerState.isEmpty(prompt) ? .none : .send([]) }
        switch attachments.sendability(prompt) {
        case .ready: return .send(attachments.outgoing(prompt))
        case .waitingForUploads: return .wait
        case .empty, .blocked: return .none
        }
    }

    enum Pending: Equatable {
        case keep
        case send([PromptAttachment])
        case cancel
    }

    /// A kept press after the text or the uploads changed: any edit cancels it, as does a placed upload failing; it sends once
    /// every placed upload is ready.
    static func resolve(pending: String, text: String, attachments: ComposerAttachments) -> Pending {
        guard pending == text else { return .cancel }
        switch attachments.sendability(pending) {
        case .ready: return .send(attachments.outgoing(pending))
        case .waitingForUploads: return .keep
        case .empty, .blocked: return .cancel
        }
    }

    /// After a successful send: every item the draft had when it was sent leaves, placed or dimmed (dimmed attachments are
    /// dropped on send); one attached while the send was in flight stays. Numbers still never come back. Returns the
    /// removed items' upload tokens (to cancel or forget).
    static func afterSend(removing numbers: Set<Int>, attachments: inout ComposerAttachments) -> [UploadToken] {
        let tokens = attachments.items.filter { numbers.contains($0.number) }.compactMap(\.token)
        for number in numbers { _ = attachments.remove(number, from: "") }
        return tokens
    }

    /// A refused send: `attachmentNotFound` names the attachment the host no longer has, which turns missing.
    static func noteRefusal(_ error: ProtocolError?, in attachments: inout ComposerAttachments) {
        guard let error, let id = ComposerAttachments.missingID(in: error) else { return }
        attachments.markMissing(id)
    }

    /// A queued message's Edit: its text after whatever the field holds, its attachments back in the strip (renumbered);
    /// `notice` counts the ones that didn't fit.
    static func restore(_ insertion: ComposerInsertion, text: String, attachments: inout ComposerAttachments) -> (text: String, notice: String?) {
        let restored = attachments.restore(insertion.attachments, text: insertion.text, currentText: text)
        return (ComposerState.text(afterTaking: restored.text, current: text), skippedNotice(restored.skipped))
    }

    /// Why `skipped` restored/stored attachments aren't in the strip; nil when none were skipped.
    static func skippedNotice(_ skipped: Int) -> String? {
        switch skipped {
        case ...0: nil
        case 1: String(localized: "1 attachment didn't fit", bundle: .module)
        default: String(localized: "\(skipped) attachments didn't fit", bundle: .module)
        }
    }
}
