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
        /// Sends a prompt for the agent (the host holds the agent's session for the call). The last value is the request the
        /// message declines (#930: the one pending when Send was pressed).
        public var send: @MainActor (String, [PromptAttachment], String?) async -> SendOutcome
        /// The draft's text changed here (a send cleared it): the host's stored draft follows.
        public var persistText: @MainActor (String) -> Void
        /// What the host keeps of the attachments changed (`Persisted`: ready items and numbering, not upload progress).
        public var persistAttachments: @MainActor (ComposerAttachments) -> Void
        /// The size a new image is sent at (#271: the project's, else the client's).
        public var imageSize: @MainActor () -> ImageSizePreset
        /// `attachment.derive` for the agent (#271): a stored full image at another size; nil: stored items can't be resized.
        public var derive: (@MainActor (AttachmentID, ImageSizePreset) async throws -> AttachmentInfo)?
        /// A send of the draft starts (a press or a kept press resolving, refused or not; #800): the host's after-send step
        /// (re-pin the agent's transcript, clear its start error), run here so it runs with no composer showing the agent.
        /// The composer never runs its own `onSend` for a draft.
        public var didSend: @MainActor () -> Void
        /// The composer empties as a send starts, the host showing the prompt from then on (the transcript's faded row);
        /// what is refused comes back. False (New Session, with nowhere else to show it): it empties on success.
        public var clearsOnSend = true

        public init(
            send: @escaping @MainActor (String, [PromptAttachment], String?) async -> SendOutcome,
            persistText: @escaping @MainActor (String) -> Void,
            persistAttachments: @escaping @MainActor (ComposerAttachments) -> Void,
            imageSize: @escaping @MainActor () -> ImageSizePreset = { .original },
            derive: (@MainActor (AttachmentID, ImageSizePreset) async throws -> AttachmentInfo)? = nil,
            didSend: @escaping @MainActor () -> Void = {},
            clearsOnSend: Bool = true
        ) {
            self.clearsOnSend = clearsOnSend
            self.send = send
            self.persistText = persistText
            self.persistAttachments = persistAttachments
            self.imageSize = imageSize
            self.derive = derive
            self.didSend = didSend
        }
    }

    /// The part of the attachments a host writes out (`ComposerAttachments`' Codable keeps ready items only): reported
    /// only when it changes, never per progress tick.
    struct Persisted: Equatable {
        struct Entry: Equatable {
            var number: Int
            var info: AttachmentInfo
            var imageSize: ImageSizePreset?
            var sourceID: AttachmentID?
        }

        var items: [Entry]
        var nextNumber: Int

        init(_ attachments: ComposerAttachments) {
            items = attachments.items.compactMap { item in
                item.state == .ready
                    ? item.info.map { Entry(number: item.number, info: $0, imageSize: item.imageSize, sourceID: item.sourceID) } : nil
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
    /// The prompt of the send in flight (`PendingShortcuts.shouldResignComposerFocus`).
    @ObservationIgnored private(set) var sendingText: String?
    /// What a kept press declines (#930), read when it was pressed.
    @ObservationIgnored private var pendingDeclining: String?

    /// The strip's × took the last item (#908: a New Session draft discards what it staged).
    @ObservationIgnored var onEmptied: (@MainActor () -> Void)?
    @ObservationIgnored private let hooks: Hooks
    @ObservationIgnored private var persisted: Persisted
    /// Stored items being derived (#271): each as it last settled, what a failed derive puts back.
    @ObservationIgnored private var settledBeforeResize: [Int: ComposerAttachments.Item] = [:]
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

    /// Attachments being read (`beginLoading`).
    private var loading = 0
    /// Kept, sending or reading attachments: the composer takes no other press.
    public var isBusy: Bool { pendingSend != nil || isSending || loading > 0 }
    /// What the composer still holds waits (a kept press, attachments being read, or a send that empties it on
    /// success): it shows the spinner.
    public var showsProgress: Bool { pendingSend != nil || loading > 0 || (isSending && !hooks.clearsOnSend) }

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
        // #271: an upload with nothing to resize (not a still ImageIO reads, or within every preset) offers no size.
        for item in next.items where item.imageSize != nil && item.state == .ready {
            guard let token = item.token, uploads.source(of: token) != nil else { continue }
            if uploads.images[token]?.resized.isEmpty ?? true { next.clearImageSize(item.number) }
        }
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

    /// Sources are being read (#1076: an iCloud photo, a large file): no Send until `endLoading`, so the prompt can't
    /// leave without them. Cancels a kept press like any edit.
    func beginLoading() {
        pendingSend = nil
        loading += 1
    }

    func endLoading() { loading -= 1 }

    func attach(_ sources: [ComposerAttachmentFlow.DescribedSource], text current: String, selection: Range<String.Index>?)
        -> ComposerAttachmentFlow.Attached {
        pendingSend = nil
        let uploads = uploads
        let size = hooks.imageSize()
        let result = ComposerAttachmentFlow.attach(
            sources, to: &attachments, text: current, selection: selection, imageSize: size,
            start: { uploads.start($0, imageSize: size) }, cancel: { uploads.cancel($0) })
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
        if attachments.items.isEmpty { onEmptied?() }
        return result
    }

    /// Whether item `number`'s size can change (#271): an image upload whose source this run still has, or a stored image
    /// with a full-size source the daemon resizes. Items restored after a relaunch or from a queued message can't.
    public func canResize(_ number: Int) -> Bool {
        guard let item = attachments.item(number), item.kind == .image, item.imageSize != nil else { return false }
        if let token = item.token { return uploads.source(of: token) != nil }
        return item.sourceID != nil && hooks.derive != nil
    }

    /// The strip's Size menu (#271): an upload is sent again from its source at `preset`; a stored image is derived by the
    /// daemon from its full source (a failure puts the item back as it was). Cancels a kept press like any edit.
    public func resize(_ number: Int, to preset: ImageSizePreset) {
        guard canResize(number), let item = attachments.item(number), item.imageSize != preset else { return }
        pendingSend = nil
        if let token = item.token {
            attachments.beginResize(number, to: preset)
            uploads.resize(token, to: preset)
            apply(uploads.states)
            changed()
            return
        }
        guard let source = item.sourceID, let derive = hooks.derive, let began = attachments.beginResize(number, to: preset) else { return }
        // A pick while another derive runs: a failure goes back to the item as it last settled, not the half-done one.
        let before = settledBeforeResize[number] ?? began
        settledBeforeResize[number] = before
        changed()
        Task { [weak self] in
            let info = try? await derive(source, preset)
            guard let self else { return }
            guard self.attachments.item(number)?.imageSize == preset else { return } // a later pick owns the item
            self.settledBeforeResize[number] = nil
            self.attachments.endResize(number, preset: preset, info: info, before: before)
            self.changed()
            self.resolvePending()
        }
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
    /// after the text (one space). `source`/`imageSize` (#271): the full capture it was resized from, for the Size menu. The host's stored text follows (`persistText`: no composer may be on screen). The
    /// notice says why it didn't (strip full, numbers exhausted); then nothing changes (a kept press stays kept).
    @discardableResult
    public func attachStored(_ stored: StoredAttachment) -> String? {
        attachStored(stored.info, source: stored.source, imageSize: stored.imageSize)
    }

    @discardableResult
    public func attachStored(_ info: AttachmentInfo, source: AttachmentID? = nil, imageSize: ImageSizePreset? = nil) -> String? {
        var next = attachments
        let taken = [PromptAttachment(number: 1, id: info.id, info: info)]
        let restored = next.restore(taken, text: ComposerAttachments.tokenText(1, kind: info.kind), currentText: text)
        if let notice = ComposerAttachmentFlow.skippedNotice(restored.skipped) { return notice }
        if let source, let imageSize, let number = next.items.last?.number { next.setSource(number, source, imageSize: imageSize) }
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
    func press(_ prompt: String, declining: String? = nil) -> ComposerAttachmentFlow.Press {
        guard !isBusy else { return .none }
        text = prompt
        let press = ComposerAttachmentFlow.press(prompt, attachments: attachments)
        if press == .wait {
            pendingSend = prompt
            pendingDeclining = declining
        }
        return press
    }

    /// Sends `prompt` with `outgoing`. The text empties if it is still the prompt, and every item the draft has goes (a
    /// slash command leaves them): as the send starts with `Hooks.clearsOnSend`, else once sent. Refused: what went comes
    /// back (`putBack`), and `attachmentNotFound` marks that item missing.
    @discardableResult
    func send(_ prompt: String, attachments outgoing: [PromptAttachment], declining: String? = nil) async -> Bool {
        isSending = true
        sendingText = prompt
        hooks.didSend()
        // With what the strip knows of each, so the host can draw the prompt before the daemon echoes it.
        let described = outgoing.map { attachment in
            var attachment = attachment
            attachment.info = attachments.item(attachment.number)?.info
            return attachment
        }
        let numbers = Set(attachments.items.map(\.number))
        let early = hooks.clearsOnSend ? clear(prompt, removing: numbers) : nil
        let outcome = await hooks.send(prompt, described, declining)
        isSending = false
        sendingText = nil
        switch outcome {
        case .sent:
            let cleared = early ?? clear(prompt, removing: numbers)
            if cleared.text { hooks.persistText(text) }
            for token in cleared.items.compactMap(\.token) { uploads.cancel(token) }
            changed()
            return true
        case .refused(let error):
            if let early { putBack(early, prompt: prompt) }
            ComposerAttachmentFlow.noteRefusal(error, in: &attachments)
            changed()
            return false
        }
    }

    /// What a send took out of the composer.
    private struct Taken {
        var text = false
        var items: [ComposerAttachments.Item] = []
    }

    /// Empties the composer of what was sent. Nothing is persisted or released yet: the host still holds it until the
    /// send succeeds.
    private func clear(_ prompt: String, removing numbers: Set<Int>) -> Taken {
        var taken = Taken()
        if text == prompt {
            text = ""
            taken.text = true
        }
        if !prompt.hasPrefix("/") {
            taken.items = attachments.items.filter { numbers.contains($0.number) }
            _ = ComposerAttachmentFlow.afterSend(removing: numbers, attachments: &attachments)
        }
        return taken
    }

    /// A refused send's text and items return, the text ahead of anything typed meanwhile. Items keep their numbers
    /// (numbers are never reused, so one attached meanwhile can't hold them).
    private func putBack(_ taken: Taken, prompt: String) {
        attachments.putBack(taken.items)
        guard taken.text else { return }
        text = ComposerState.isEmpty(text) ? prompt : prompt + "\n\n" + text
        hooks.persistText(text)
    }

    private func resolvePending() {
        guard let pending = pendingSend else { return }
        switch ComposerAttachmentFlow.resolve(pending: pending, text: text, attachments: attachments) {
        case .keep: break
        case .cancel: pendingSend = nil
        case .send(let outgoing):
            pendingSend = nil
            isSending = true // busy from here, not only once the task runs
            let declining = pendingDeclining
            Task { await send(pending, attachments: outgoing, declining: declining) }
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

/// A stored attachment joining a draft (#290): a simulator screenshot the daemon committed, with the full capture it was
/// resized from when it was (#271, `source`/`imageSize`: the Size menu derives other sizes from it).
public struct StoredAttachment: Hashable, Sendable {
    public var info: AttachmentInfo
    public var source: AttachmentID?
    public var imageSize: ImageSizePreset?

    public init(info: AttachmentInfo, source: AttachmentID? = nil, imageSize: ImageSizePreset? = nil) {
        self.info = info
        self.source = source
        self.imageSize = imageSize
    }
}
