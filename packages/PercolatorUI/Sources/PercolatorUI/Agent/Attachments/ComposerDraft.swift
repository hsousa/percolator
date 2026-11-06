import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// One window's composer draft for one agent (#130), kept by the host beside the window's state so it outlives the
/// composer: the draft's attachments, a mirror of its text, and a Send kept while placed uploads finish. It follows the
/// agent's uploads itself, so a kept press sends (through `Hooks.send`) and a send's answer lands (text cleared, items
/// dropped, a missing one marked) whether or not a composer is on screen. Decisions are `ComposerAttachmentFlow`'s.
@MainActor @Observable
public final class ComposerDraft {
    public enum SendOutcome: Sendable {
        case sent
        /// Refused or not delivered; the daemon's refusal when there was one (`attachmentNotFound` marks an item missing).
        case refused(ProtocolError?)
    }

    /// What the draft asks of its host.
    public struct Hooks {
        /// Sends a prompt for the agent (the host holds the agent's session for the call).
        public var send: @MainActor (String, [PromptAttachment]) async -> SendOutcome
        /// The draft's text changed here (a send cleared it): the host's stored draft follows.
        public var persistText: @MainActor (String) -> Void
        /// What the host keeps of the attachments changed (`Persisted`: ready items and numbering, not upload progress).
        public var persistAttachments: @MainActor (ComposerAttachments) -> Void

        public init(
            send: @escaping @MainActor (String, [PromptAttachment]) async -> SendOutcome,
            persistText: @escaping @MainActor (String) -> Void,
            persistAttachments: @escaping @MainActor (ComposerAttachments) -> Void
        ) {
            self.send = send
            self.persistText = persistText
            self.persistAttachments = persistAttachments
        }
    }

    /// The part of the attachments a host writes out (`ComposerAttachments`' Codable keeps ready items only): reported
    /// only when it changes, never per progress tick.
    struct Persisted: Equatable {
        struct Entry: Equatable {
            var number: Int
            var info: AttachmentInfo
        }

        var items: [Entry]
        var nextNumber: Int

        init(_ attachments: ComposerAttachments) {
            items = attachments.items.compactMap { item in
                item.state == .ready ? item.info.map { Entry(number: item.number, info: $0) } : nil
            }
            nextNumber = attachments.nextNumber
        }
    }

    public let uploads: AttachmentUploads
    public private(set) var text: String
    public private(set) var attachments: ComposerAttachments
    /// A Send pressed while placed uploads ran: its text, until it sends or is cancelled.
    public private(set) var pendingSend: String?
    /// A send of this draft is in flight.
    public private(set) var isSending = false
    /// Counts the sends this draft started (the composer follows it to re-pin the transcript).
    public private(set) var sendCount = 0

    @ObservationIgnored private let hooks: Hooks
    @ObservationIgnored private var persisted: Persisted
    /// Follows `uploads.states`; cancelled when the draft goes (`deinit`), so a dropped draft leaves no task behind.
    @ObservationIgnored private(set) var watch: Task<Void, Never>?

    public init(text: String, attachments: ComposerAttachments, uploads: AttachmentUploads, hooks: Hooks) {
        self.text = text
        self.attachments = attachments
        self.uploads = uploads
        self.hooks = hooks
        persisted = Persisted(attachments)
        follow()
    }

    isolated deinit { watch?.cancel() }

    /// Kept or sending: the composer shows the spinner and takes no other press.
    public var isBusy: Bool { pendingSend != nil || isSending }

    /// The agent's upload states, applied as they change, for as long as both the draft and the uploads exist.
    private func follow() {
        let states = Observations { [weak uploads] in uploads?.states }
        watch = Task { [weak self] in
            for await current in states {
                guard let current, let self else { return }
                self.apply(current)
            }
        }
    }

    func apply(_ states: [UploadToken: UploadState]) {
        var next = attachments
        next.apply(states)
        guard next != attachments else { return }
        attachments = next
        changed()
        resolvePending()
    }

    // MARK: The person's edits (each cancels a kept press)

    /// The composer's text, on every change: anything but the kept text cancels the kept press.
    public func setText(_ new: String) {
        guard new != text else { return }
        text = new
        if let pending = pendingSend, pending != new { pendingSend = nil }
    }

    func attach(_ sources: [ComposerAttachmentFlow.DescribedSource], text current: String, selection: Range<String.Index>?)
        -> ComposerAttachmentFlow.Attached {
        pendingSend = nil
        let uploads = uploads
        let result = ComposerAttachmentFlow.attach(
            sources, to: &attachments, text: current, selection: selection,
            start: { uploads.start($0) }, cancel: { uploads.cancel($0) })
        text = result.text
        apply(uploads.states)
        changed()
        return result
    }

    /// The strip's ×: the item and its tokens go; its upload is cancelled.
    func remove(_ number: Int, from current: String) -> String {
        pendingSend = nil
        if let token = attachments.item(number)?.token { uploads.cancel(token) }
        let result = attachments.remove(number, from: current)
        text = result
        changed()
        return result
    }

    func markMissing(_ id: AttachmentID) {
        attachments.markMissing(id)
        changed()
        resolvePending()
    }

    /// A queued message's Edit: its text after `current`, its attachments back in the strip.
    func restore(_ insertion: ComposerInsertion, text current: String) -> (text: String, notice: String?) {
        pendingSend = nil
        let restored = ComposerAttachmentFlow.restore(insertion, text: current, attachments: &attachments)
        text = restored.text
        changed()
        return restored
    }

    /// A stored attachment (a simulator screenshot the daemon committed, #290) joins the strip as a ready item, its token
    /// after the text (one space). The host's stored text follows (`persistText`: no composer may be on screen). The
    /// notice says why it didn't (strip full, numbers exhausted); then nothing changes (a kept press stays kept).
    @discardableResult
    public func attachStored(_ info: AttachmentInfo) -> String? {
        var next = attachments
        let taken = [PromptAttachment(number: 1, id: info.id, info: info)]
        let restored = next.restore(taken, text: ComposerAttachments.tokenText(1, kind: info.kind), currentText: text)
        if let notice = ComposerAttachmentFlow.skippedNotice(restored.skipped) { return notice }
        pendingSend = nil
        attachments = next
        let separator = ComposerState.isEmpty(text) || text.last?.isWhitespace == true ? "" : " "
        text = (ComposerState.isEmpty(text) ? "" : text) + separator + restored.text
        hooks.persistText(text)
        changed()
        return nil
    }

    // MARK: Sending

    /// Send pressed with `prompt`: `.send` → the caller sends now (`send`); `.wait` → kept until the uploads finish.
    func press(_ prompt: String) -> ComposerAttachmentFlow.Press {
        guard !isBusy else { return .none }
        text = prompt
        let press = ComposerAttachmentFlow.press(prompt, attachments: attachments)
        if press == .wait { pendingSend = prompt }
        return press
    }

    /// Sends `prompt` with `outgoing`. Sent: the text empties if it is still the prompt, and every item the draft had
    /// when sent goes (a slash command leaves them). Refused: `attachmentNotFound` marks that item missing.
    @discardableResult
    func send(_ prompt: String, attachments outgoing: [PromptAttachment]) async -> Bool {
        isSending = true
        sendCount += 1
        let numbers = Set(attachments.items.map(\.number))
        let outcome = await hooks.send(prompt, outgoing)
        isSending = false
        switch outcome {
        case .sent:
            if text == prompt {
                text = ""
                hooks.persistText("")
            }
            if !prompt.hasPrefix("/") {
                for token in ComposerAttachmentFlow.afterSend(removing: numbers, attachments: &attachments) { uploads.cancel(token) }
                changed()
            }
            return true
        case .refused(let error):
            ComposerAttachmentFlow.noteRefusal(error, in: &attachments)
            changed()
            return false
        }
    }

    private func resolvePending() {
        guard let pending = pendingSend else { return }
        switch ComposerAttachmentFlow.resolve(pending: pending, text: text, attachments: attachments) {
        case .keep: break
        case .cancel: pendingSend = nil
        case .send(let outgoing):
            pendingSend = nil
            isSending = true // busy from here, not only once the task runs
            Task { await send(pending, attachments: outgoing) }
        }
    }

    /// Tells the host when what it keeps changed.
    private func changed() {
        let now = Persisted(attachments)
        guard now != persisted else { return }
        persisted = now
        hooks.persistAttachments(attachments)
    }
}
