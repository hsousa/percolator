import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// The composer's per-agent state (ADR 0016, #792): what is in flight or must come back when a composer shows the agent
/// again. One per (window, agent), held by `AgentSurfaceState`; the composer view keeps only what is the same for every
/// agent (geometry, drop highlight, caches).
///
/// Every change goes through here with the agent's `Target` (where its text lives and is written), never through a
/// view's `onChange`: a composer kept across agents would see an agent switch as an edit. Work in flight (a send, a
/// command, the debounced draft write) holds this model and its target, so it lands on its own agent whichever composer
/// shows by then.
@MainActor @Observable
final class ComposerModel {
    /// Where an agent's text lives: the window's draft when there is one (it mirrors every edit and every stored attach,
    /// #395), else this model, seeded from the host's stored text; `write` stores the unsent text with the host.
    struct Target {
        var draft: ComposerDraft?
        var initialText: String
        var write: (String) -> Void
    }

    /// The pause after typing before the text is written (an emptied field is written at once).
    static let draftWriteDelay: Duration = .milliseconds(150)

    /// The text without a draft; nil until first changed (the host's initial text).
    private var ownText: String?
    /// The field's caret/selection (model offsets); nil: the end of the text.
    private var storedSelection: ComposerSelection?
    var notice: ComposerNotice?
    /// The text an attach or Edit left together with the notice it raised: that change doesn't dismiss it.
    private(set) var noticeHeldFor: String?
    /// A send or command from this composer is in flight.
    private(set) var isSending = false
    /// The prompt of a send in flight (`PendingShortcuts.shouldResignComposerFocus`).
    @ObservationIgnored private(set) var sendingText: String?
    /// The slash popover's highlighted row, by id (`SlashPopoverRules.highlightedIndex`); back to the first on every
    /// text or token change.
    var slashHighlightID: SlashRow.ID?
    /// The text and token Esc dismissed the popover on: it stays hidden until either changes.
    private(set) var slashDismissed: SlashDismissal?
    /// The file picker is up.
    var importing = false
    /// The photo picker and the camera (iOS, #1076).
    var pickingPhotos = false
    var takingPhoto = false
    /// Quick Look's file.
    var previewURL: URL?
    /// The text is empty (`ComposerState.isEmpty`): a queued message's Edit is offered only then (#794). Kept by this
    /// model's own writes and reported by the composer showing it, so a surface reads it without reading the text. Text
    /// written elsewhere while no composer showed it (a stored draft, a simulator attach) counts once a composer shows
    /// the agent, in that update; an Edit taken before puts its text after it (`ComposerState.text(afterTaking:)`).
    private(set) var isEmpty = true
    /// ↑/↓ through the agent's sent prompts (#613); a send or command starts it over.
    @ObservationIgnored var history = ComposerHistory()

    /// The text shown for this model is (not) empty: assigned only on a change, so an observer wakes only then.
    func noteEmpty(_ empty: Bool) {
        if isEmpty != empty { isEmpty = empty }
    }

    @ObservationIgnored private let clock: any Clock<Duration>
    /// The target of the debounced write: written with its text as it is when the write runs.
    @ObservationIgnored private var pendingWrite: Target?
    @ObservationIgnored private var draftWriteTask: Task<Void, Never>?
    /// The text changed within the last `QuestionKeyGate.quiet` (#848): a question card appearing now doesn't take the
    /// keyboard from the field (`PendingShortcuts.shouldResignComposerFocus`).
    @ObservationIgnored private(set) var typedRecently = false
    @ObservationIgnored private var typingTask: Task<Void, Never>?
    /// Times `typedRecently` (its own clock: the draft write's tests count that clock's sleepers).
    @ObservationIgnored private let typingClock: any Clock<Duration>

    init(clock: any Clock<Duration> = ContinuousClock(), typingClock: any Clock<Duration> = ContinuousClock()) {
        self.clock = clock
        self.typingClock = typingClock
    }

    isolated deinit {
        draftWriteTask?.cancel()
        typingTask?.cancel()
    }

    // MARK: Reading

    func text(in target: Target) -> String {
        target.draft?.text ?? ownText ?? target.initialText
    }

    func selection(in text: String) -> ComposerSelection { storedSelection ?? .end(of: text) }

    // MARK: Changes

    func setText(_ new: String, in target: Target) {
        replaceText(in: target) { new }
    }

    /// Replaces the text with what `edit` returns (a draft's edit may already hold it) and does what a text change does:
    /// dismisses the notice (unless emptied or the change it came with), resets the slash highlight, ends an Esc on other
    /// text and schedules the draft write.
    func replaceText(in target: Target, _ edit: () -> String) {
        let old = text(in: target)
        let oldToken = SlashCommands.token(in: old, selection: selection(in: old))
        let new = edit()
        if let draft = target.draft { draft.setText(new) } else { ownText = new }
        noteEmpty(ComposerState.isEmpty(new))
        guard new != old else { return }
        noteTyped()
        textChanged(to: new)
        followToken(from: oldToken, in: target)
        scheduleDraftWrite(new, in: target)
    }

    private func noteTyped() {
        typedRecently = true
        typingTask?.cancel()
        let clock = typingClock
        typingTask = Task { [weak self] in
            try? await clock.sleep(for: QuestionKeyGate.quiet)
            guard !Task.isCancelled else { return }
            self?.typedRecently = false
        }
    }

    /// The draft changed its text itself (a stored attach, its send's clear): what a text change does to the notice and
    /// the popover; the draft has already stored the text.
    func draftTextChanged(to new: String) {
        noteEmpty(ComposerState.isEmpty(new))
        textChanged(to: new)
    }

    private func textChanged(to new: String) {
        if ComposerState.dismissesNotice(newText: new, heldFor: noticeHeldFor) {
            notice = nil
            noticeHeldFor = nil
        }
        slashHighlightID = nil
        if let dismissed = slashDismissed, dismissed.text != new { slashDismissed = nil }
    }

    /// The file picker and Quick Look belong to the composer showing this agent: they end when it stops showing it, so
    /// neither reopens on its own later nor hands its result to another agent.
    func endPresentations() {
        importing = false
        pickingPhotos = false
        takingPhoto = false
        previewURL = nil
    }

    func setSelection(_ new: ComposerSelection, in target: Target) {
        let text = text(in: target)
        let oldToken = SlashCommands.token(in: text, selection: selection(in: text))
        storedSelection = new
        followToken(from: oldToken, in: target)
    }

    /// A new query or token (the caret moving within or to another token) resets the highlight and ends an Esc.
    private func followToken(from old: SlashToken?, in target: Target) {
        let text = text(in: target)
        let new = SlashCommands.token(in: text, selection: selection(in: text))
        guard new != old else { return }
        slashHighlightID = nil
        if let dismissed = slashDismissed, dismissed != new.map({ SlashDismissal(text: text, range: $0.range) }) {
            slashDismissed = nil
        }
    }

    /// Esc on the popover: hidden until the text or the caret's token changes.
    func dismissSlash(in target: Target) {
        let text = text(in: target)
        guard let token = SlashCommands.token(in: text, selection: selection(in: text)) else { return }
        slashDismissed = SlashDismissal(text: text, range: token.range)
    }

    /// A notice raised together with a text change the composer made (attach, Edit): that change doesn't dismiss it.
    func raise(_ raised: ComposerNotice, in target: Target) {
        notice = raised
        noticeHeldFor = text(in: target)
    }

    // MARK: Sending

    /// Sends `prompt` with `outgoing`. With a draft the send and its answer are the draft's; without one, the text
    /// empties at once (only while it holds the prompt) and a refused prompt comes back. Either way only this agent's.
    func send(
        _ prompt: String, attachments outgoing: [PromptAttachment], delivery: PromptDelivery = .now, inBackground: Bool = false,
        session: any ComposerAgent, in target: Target,
        onSend: () -> Void = {}
    ) {
        isSending = true
        sendingText = prompt
        history.reset()
        // Read at the press: a request that appears while this is on its way was never seen (#930).
        let declining = session.pendingRequestID
        // A draft empties and restores its own text.
        var cleared = false
        if target.draft == nil {
            onSend() // a draft's sends run the host's `ComposerDraft.Hooks.didSend` instead (#800)
            if let next = ComposerState.draftAfterSend(current: text(in: target), sent: prompt) {
                setText(next, in: target)
                cleared = true
            }
        }
        Task {
            let sent = if let draft = target.draft {
                await draft.send(prompt, attachments: outgoing, .init(declining: declining, delivery: delivery, inBackground: inBackground))
            } else {
                await session.sendTyped(prompt, attachments: [], declining: declining, delivery: delivery)
            }
            if !sent, cleared {
                let typed = text(in: target)
                setText(ComposerState.isEmpty(typed) ? prompt : prompt + "\n\n" + typed, in: target)
            }
            isSending = false
            sendingText = nil
        }
    }

    /// Runs a command typed as `typed` (a settings pick, `/clear`): the text empties when it succeeds and the field
    /// still holds `typed`; a throw is shown as the notice.
    func run(typed: String, in target: Target, _ command: @escaping @MainActor () async throws -> Void) {
        notice = nil
        history.reset()
        isSending = true
        Task {
            do {
                try await command()
                clear(ifStill: typed, in: target)
            } catch {
                notice = .failure((error as? ProtocolError)?.message ?? error.localizedDescription)
            }
            isSending = false
        }
    }

    /// Empties the text (written at once), but only while it still holds `typed`: the person may have typed on meanwhile.
    func clear(ifStill typed: String, in target: Target) {
        history.reset()
        guard let next = ComposerState.draftAfterCommand(current: text(in: target), ranWith: typed) else { return }
        setText(next, in: target)
    }

    // MARK: A queued message's Edit

    /// The taken text after what the field holds and, with a draft, its items back in the strip; the caret after it.
    /// Applied here, with or without a composer on screen (#792: a take answered while none showed was lost).
    func restore(_ insertion: ComposerInsertion, in target: Target) {
        var notice: String?
        replaceText(in: target) {
            let current = text(in: target)
            guard let draft = target.draft else { return insertion.joined(insertion.text, after: current) }
            let restored = draft.restore(insertion, text: current)
            notice = restored.notice
            return restored.text
        }
        if let notice { raise(.attachment(notice), in: target) }
        // The field would move the old caret with the edit (the start of an empty field): typing goes on after the text.
        setSelection(.end(of: text(in: target)), in: target)
    }

    // MARK: Draft write

    /// An emptied field (sent or cleared) is written at once; typing after a pause.
    private func scheduleDraftWrite(_ value: String, in target: Target) {
        draftWriteTask?.cancel()
        draftWriteTask = nil
        if value.isEmpty {
            pendingWrite = nil
            target.write(value)
            return
        }
        pendingWrite = target
        let clock = clock
        draftWriteTask = Task { [weak self] in
            try? await clock.sleep(for: Self.draftWriteDelay)
            guard !Task.isCancelled else { return }
            self?.flushDraftWrite()
        }
    }

    /// Writes the pending text now (the composer leaves this agent); with `orWriting`, writes that target's text even
    /// when nothing is pending (the composer disappears).
    func flushDraftWrite(orWriting fallback: Target? = nil) {
        draftWriteTask?.cancel()
        draftWriteTask = nil
        guard let target = pendingWrite ?? fallback else { return }
        pendingWrite = nil
        target.write(text(in: target))
    }
}
