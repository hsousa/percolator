#if os(macOS)
import AppKit
#endif
import PercolatorClient
import PercolatorProtocol
import SwiftUI

enum ComposerState {
    static func canSend(text: String, isSending: Bool, isDisabled: Bool = false) -> Bool {
        canSend(text: text, attachments: ComposerAttachments(), isSending: isSending, isDisabled: isDisabled)
    }

    /// Slash commands ignore attachments; otherwise sendable when ready or waiting for uploads (the press is kept).
    static func canSend(text: String, attachments: ComposerAttachments, isSending: Bool, isDisabled: Bool = false) -> Bool {
        guard !isDisabled, !isSending else { return false }
        return ComposerAttachmentFlow.press(text, attachments: attachments) != .none
    }

    /// A text change dismisses the notice, except an emptied field (sent) and the change the notice came with (`heldFor`:
    /// the text an attach or Edit left, raised together with its notice).
    static func dismissesNotice(newText: String, heldFor: String?) -> Bool { !newText.isEmpty && newText != heldFor }

    /// Interrupt replaces Send only while a turn runs here; a terminal-mode conversation can't be interrupted from the composer.
    static func showsInterrupt(isTurnActive: Bool, isDisabled: Bool) -> Bool { isTurnActive && !isDisabled }

    /// What the field becomes once a command run with `ranWith` finishes: emptied only while it still holds that text; nil
    /// keeps whatever the person typed (or deleted) meanwhile.
    static func draftAfterCommand(current: String, ranWith: String) -> String? { current == ranWith ? "" : nil }

    /// What the field and the stored draft become once `sent` was sent: emptied only while the field still holds it (what
    /// was typed during the send stays); nil keeps it.
    static func draftAfterSend(current: String, sent: String) -> String? { draftAfterCommand(current: current, ranWith: sent) }

    /// While a turn runs, Send shows beside Interrupt once there is something to send: the daemon queues it, so the mouse
    /// can queue as Return does.
    static func showsSendWhileBusy(text: String, isTurnActive: Bool) -> Bool { isTurnActive && !isEmpty(text) }

    /// Nothing but whitespace: nothing a queued message's Edit would overwrite.
    static func isEmpty(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// The agent's own reported commands, only while its provider has slash commands (a provider without them may
    /// still report a list, which must not make its `/word`s prompts).
    static func liveCommands(_ live: [String], providerSlashCommands: Bool) -> [String] {
        providerSlashCommands ? live : []
    }

    /// The field once a queued message's text is taken back into it: the text alone in an empty field; after whatever
    /// was typed while the take was answered, with a blank line between, so nothing is lost.
    static func text(afterTaking taken: String, current: String) -> String {
        isEmpty(current) ? taken : current + "\n\n" + taken
    }
}

/// Text the host puts into the composer (a queued message's Edit): `serial` changes for each one, so the same text
/// taken twice still applies.
struct ComposerInsertion: Equatable {
    var serial: Int
    var text: String
    /// The taken prompt's attachments (with info), restored into the strip (#130).
    var attachments: [PromptAttachment] = []
}

/// The glass capsule pinned under the transcript: multiline field, send (return; shift-return for a newline) and, while a
/// turn runs, interrupt (with send beside it once there is text: the daemon queues what is sent meanwhile). Model, effort
/// and mode live in the `StatusBar` below it.
///
/// A `/word` first goes through `SlashCommandPlan`: `/model`, `/effort`, `/permissions` (validated against `statusBar`, sent to
/// `onPick`), `/terminal` (`onOpenTerminal`) and `/clear` (`onClear`) run here; a command claude lists — the agent's united
/// with the caller's `projectCommands`, else its `hostCommands` — is a prompt; any other `/word` is sent after an inline notice. A capability whose hook
/// is nil sends its command as a prompt.
struct Composer: View {
    let session: AgentSession
    /// From the daemon (`AgentActivity`): Interrupt shows while a turn runs (Send beside it only with text).
    let isTurnActive: Bool
    let focus: FocusState<Bool>.Binding
    /// The conversation runs in a terminal: nothing can be sent from here.
    var isDisabled = false
    /// Called as a prompt is sent, before the daemon echoes it.
    var onSend: () -> Void = {}
    /// Reports the unsent text (debounced while typing, at once when emptied or on disappear) so the caller can keep it as a draft.
    var onDraftChange: (String) -> Void = { _ in }
    /// What the status bar would show: the data `/model`, `/effort` and `/permissions` validate against. With `onPick`, both
    /// are needed for those commands to run here.
    var statusBar: StatusBarModel.Input?
    var onPick: ((AgentSettings) async -> Void)?
    /// `/terminal` and the notice's "Open in terminal".
    var onOpenTerminal: (() -> Void)?
    /// `/clear`; a throw is shown inline.
    var onClear: (() async throws -> Void)?
    /// Text the host puts in (a queued message's Edit), after anything typed meanwhile.
    var insertion: ComposerInsertion?
    /// Whether the field is empty (`ComposerState.isEmpty`), at once on every change and on appear.
    var onEmptyChange: (Bool) -> Void = { _ in }
    /// The project's last known commands, united with the agent's own (#197).
    var projectCommands: [String]?
    /// The host's commands, known only while the agent's and the project's lists are both empty (#197).
    var hostCommands: [String] = []
    /// The agent's provider id, which the popover marks non-native commands with.
    var providerID = "claude"
    /// The provider has slash commands: without them the agent's own reported list is ignored too.
    var providerSlashCommands = true
    /// The provider's descriptions and argument hints by command name (`DaemonStore.slashCommandDetails`); a missing
    /// entry has none. The composer's own commands describe themselves (`SlashNativeDetails`).
    var commandDetails: [String: SlashCommandDetail] = [:]
    /// Attachments (#130); nil: no + menu, paste, drop or strip.
    let attachmentsInput: ComposerAttachmentsInput?
    @State var text: String
    @State var draftTask: Task<Void, Never>?
    @State var isSending = false
    @State var notice: ComposerNotice?
    /// The text an attach or Edit left together with the notice it raised: that change doesn't dismiss it.
    @State var noticeHeldFor: String?
    /// The field's caret/selection, which finds the `/command` token being typed anywhere in the prompt (#269).
    @State var selection: TextSelection?
    @State var importing = false
    @State var canPasteImage = false
    @State var dropTargeted = false
    @State var previewURL: URL?
    /// The popover's highlighted row, by id (rows can change under it: live commands, details arriving); resolved to an
    /// index when read (`SlashPopoverRules.highlightedIndex`, the first row when gone); back to the first on every text change.
    @State private var slashHighlightID: SlashRow.ID?
    /// The text and token Esc dismissed the popover on: it stays hidden until either changes.
    @State private var slashDismissed: SlashDismissal?
    /// The glass capsule's frame (global), which the surface floats the popover above.
    @State private var slashCapsuleFrame: CGRect = .zero
    /// The field's leading edge (global x), where the popover's rows' text lines up (an attach button may precede it).
    @State private var slashFieldMinX: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.providerInfo) private var providerInfo

    init(
        session: AgentSession, isTurnActive: Bool, focus: FocusState<Bool>.Binding, isDisabled: Bool = false,
        initialText: String = "", onSend: @escaping () -> Void = {}, onDraftChange: @escaping (String) -> Void = { _ in },
        statusBar: StatusBarModel.Input? = nil, onPick: ((AgentSettings) async -> Void)? = nil,
        onOpenTerminal: (() -> Void)? = nil, onClear: (() async throws -> Void)? = nil,
        insertion: ComposerInsertion? = nil, onEmptyChange: @escaping (Bool) -> Void = { _ in },
        projectCommands: [String]? = nil, hostCommands: [String] = [], providerID: String = "claude",
        providerSlashCommands: Bool = true, attachments: ComposerAttachmentsInput? = nil,
        commandDetails: [String: SlashCommandDetail] = [:]
    ) {
        self.commandDetails = commandDetails
        self.session = session
        self.isTurnActive = isTurnActive
        self.focus = focus
        self.isDisabled = isDisabled
        self.onSend = onSend
        self.onDraftChange = onDraftChange
        self.statusBar = statusBar
        self.onPick = onPick
        self.onOpenTerminal = onOpenTerminal
        self.onClear = onClear
        self.insertion = insertion
        self.onEmptyChange = onEmptyChange
        self.projectCommands = projectCommands
        self.hostCommands = hostCommands
        self.providerID = providerID
        self.providerSlashCommands = providerSlashCommands
        self.attachmentsInput = attachments
        _text = State(initialValue: initialText)
    }

    /// The window's draft for this agent (attachments, kept press), outliving this view; nil without attachments.
    var draft: ComposerDraft? { attachmentsInput?.draft }
    var attachments: ComposerAttachments { draft?.attachments ?? ComposerAttachments() }
    /// A send in flight here or in the draft, or a press the draft keeps.
    private var isBusy: Bool { isSending || draft?.isBusy == true }
    /// The source tag's provider name: the host's display name for `providerID`, else Claude's built-in or the id itself.
    private var providerName: String {
        if let providerInfo, providerInfo.id.rawValue == providerID { return ProviderDisplay.name(for: providerInfo) }
        return providerID == ProviderID.claude.rawValue ? ProviderDisplay.name(for: nil) : providerID
    }

    private var hasSettingsCommands: Bool { statusBar != nil && onPick != nil }

    private var knownCommands: [String] {
        SlashCommandSource.known(
            live: ComposerState.liveCommands(session.slashCommands, providerSlashCommands: providerSlashCommands),
            project: projectCommands, host: hostCommands)
    }

    /// The `/command` token under the caret, anywhere in the prompt (`SlashCommands.token`).
    private var slashToken: SlashToken? { SlashCommands.token(in: text, selection: selection) }

    /// The popover's rows (and the token they complete) while it shows: the field is enabled, the caret is in a
    /// `/command` token, something matches, no answering notice is up and Esc wasn't pressed on this text and token.
    private var slashState: (rows: [SlashRow], token: SlashToken)? {
        guard !isDisabled, !ComposerNotice.hidesSlashPopover(notice), let token = slashToken else { return nil }
        let rows = SlashPopoverRules.rows(
            for: token.query, provider: providerID, commands: knownCommands,
            native: SlashCommandRouter.availableNames(
                hasStatus: hasSettingsCommands, canOpenTerminal: onOpenTerminal != nil, canClear: onClear != nil),
            details: commandDetails)
        let key = SlashDismissal(text: text, range: token.range)
        return SlashPopoverRules.visible(rows, at: key, dismissed: slashDismissed).map { ($0, token) }
    }

    private var slashRows: [SlashRow]? { slashState?.rows }

    var body: some View {
        let state = slashState
        // The popover isn't drawn here: the capsule hands it, with its global frame, to the agent surface, which floats it
        // from a full-size layer (`SlashPopoverLayer`). Showing it never resizes or moves the composer. It stays at the
        // field's leading edge even for a token mid-prompt; following the caret is #280 (needs the caret's rect, #270).
        attachmentHandling(capsule)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { slashCapsuleFrame = $0 }
            .preference(key: SlashPopoverRequestKey.self, value: state.map { state in
                SlashPopoverRequest(
                    capsule: slashCapsuleFrame, fieldMinX: slashFieldMinX, rows: state.rows, providerName: providerName,
                    highlighted: SlashPopoverRules.highlightedIndex(slashHighlightID, in: state.rows),
                    onHover: { slashHighlightID = $0 }, onPick: { pickSlash($0, forceComplete: false) })
            })
            .padding(Spacing.l)
            .onChange(of: text) { _, new in
                // Typing dismisses a notice; an emptied field (sent) keeps the one the send raised.
                if ComposerState.dismissesNotice(newText: new, heldFor: noticeHeldFor) {
                    notice = nil
                    noticeHeldFor = nil
                }
                slashHighlightID = nil
                if let dismissed = slashDismissed, dismissed.text != new { slashDismissed = nil }
                scheduleDraft(new)
                draft?.setText(new) // anything but a kept press's text cancels it
            }
            // A new query or token (the caret moving within or to another token) resets the highlight and ends an Esc.
            .onChange(of: slashToken) { _, new in
                slashHighlightID = nil
                if let dismissed = slashDismissed, dismissed != new.map({ SlashDismissal(text: text, range: $0.range) }) {
                    slashDismissed = nil
                }
            }
            .onChange(of: draft?.text) { _, new in
                // The draft sent while kept (or while this view was away) and cleared its text.
                if let new, new != text { text = new }
            }
            .onChange(of: draft?.sendCount) { old, new in
                if old != nil, new != old { onSend() }
            }
            .onChange(of: ComposerState.isEmpty(text), initial: true) { _, empty in onEmptyChange(empty) }
            .onChange(of: insertion) { _, new in
                guard let new else { return }
                restore(new)
            }
            .onDisappear { flushDraft() }
    }

    /// The glass capsule: notice, attachment strip, failure, field and buttons.
    private var capsule: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            if let notice {
                ComposerNoticeView(notice: notice, onOpenTerminal: onOpenTerminal, onChoose: { apply($0.settings) })
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            if let failure = session.failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.statusError)
            }
            if let input = attachmentsInput, !attachments.isEmpty {
                AttachmentStrip(
                    agent: session.agentID, attachments: attachments, text: text, previews: input.previews,
                    source: { item in item.token.flatMap { input.draft.uploads.source(of: $0) } },
                    onClick: clickAttachment, onRemove: removeAttachment, onMissing: markMissing)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            HStack(alignment: .bottom, spacing: Spacing.m) {
                if attachmentsInput != nil { attachMenu }
                TextField(text: $text, selection: $selection, axis: .vertical) {
                    if isDisabled {
                        Text("The conversation is open in a terminal", bundle: .module)
                    } else {
                        Text("Message the agent", bundle: .module)
                    }
                }
                .textFieldStyle(.plain)
                .lineLimit(1...8)
                // A handled key press never submits. Return reaches here with the popover showing only when
                // `handleSlashKey` ignored it (a command in flight): then nothing is sent. After a pick runs, the popover
                // stays dismissed on its text, so a later Return sends through here and `canSend` refuses while it runs.
                .onSubmit { if slashRows == nil { send() } }
                .onKeyPress(keys: [.upArrow, .downArrow, .tab, .return, .escape]) { handleSlashKey($0) }
                .disabled(isDisabled)
                .focused(focus)
                .accessibilityIdentifier("composer-field")
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX } action: { slashFieldMinX = $0 }
                .background { pasteMonitor }
                if showsInterrupt {
                    if showsSendWhileBusy {
                        sendButton.transition(.opacity.combined(with: .scale))
                    }
                    Button {
                        Task { await session.interrupt() }
                    } label: {
                        Label { Text("Interrupt", bundle: .module) } icon: { Image(systemName: "stop.circle.fill") }
                    }
                    .labelStyle(.iconOnly).buttonStyle(.plain).font(.title2)
                    .keyboardShortcut(".", modifiers: .command)
                    .accessibilityIdentifier("composer-interrupt")
                } else {
                    sendButton
                }
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: notice)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: showsInterrupt && showsSendWhileBusy)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: attachments.isEmpty)
        .padding(Spacing.l)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .overlay { dropTarget }
        .overlay {
            if dropTargeted {
                ZStack {
                    RoundedRectangle(cornerRadius: 20).strokeBorder(Color.accentColor, lineWidth: 2)
                    Text("Drop to attach", bundle: .module)
                        .font(.headline).padding(.horizontal, Spacing.m).padding(.vertical, Spacing.s)
                        .background(.regularMaterial, in: .capsule)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: dropTargeted)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer")
    }

    private var showsInterrupt: Bool { ComposerState.showsInterrupt(isTurnActive: isTurnActive, isDisabled: isDisabled) }
    private var showsSendWhileBusy: Bool { ComposerState.showsSendWhileBusy(text: text, isTurnActive: isTurnActive) }

    /// Send, alone while idle; beside Interrupt while a turn runs and there is text (the daemon queues it).
    /// While a press waits for uploads it shows a spinner (and can't be pressed again).
    private var sendButton: some View {
        Button(action: send) {
            Label { Text("Send", bundle: .module) } icon: {
                if draft?.isBusy == true {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.up.circle.fill")
                }
            }
        }
        .labelStyle(.iconOnly).buttonStyle(.plain).font(.title2)
        .disabled(!ComposerState.canSend(text: text, attachments: attachments, isSending: isBusy, isDisabled: isDisabled))
        .accessibilityIdentifier("composer-send")
    }

    private func scheduleDraft(_ value: String) {
        draftTask?.cancel()
        // An emptied field (sent or cleared) is stored at once; typing is stored after a pause.
        if value.isEmpty { onDraftChange(value); return }
        draftTask = Task {
            try? await Task.sleep(for: .milliseconds(150))
            if !Task.isCancelled { onDraftChange(value) }
        }
    }

    private func flushDraft() {
        draftTask?.cancel()
        onDraftChange(text)
    }

    /// Empties the field and the stored draft, but only while the field still holds `typed`, the text the command ran with: the
    /// person may have typed on while a pick or clear was in flight, as `sendPrompt` also checks. (The view may be gone:
    /// `text` changes there fire no `onChange`, hence the explicit `onDraftChange`.)
    private func clearDraft(ifStill typed: String) {
        guard let next = ComposerState.draftAfterCommand(current: text, ranWith: typed) else { return }
        draftTask?.cancel()
        onDraftChange(next)
        text = next
    }

    /// ↑/↓ move the popover's highlight (wrapping, announced), Tab completes, Return picks (`pickSlash`; mid-prompt it
    /// only completes), Esc dismisses it until the text or the caret's token changes. Ignored (the field's own behaviour) while no popover shows or with Shift, Control, Option or
    /// Command held, except Shift-Return, which adds a line (`insertLineBreak`). Arrow keys carry the numeric-pad/function
    /// flags, so only those four count.
    private func handleSlashKey(_ press: KeyPress) -> KeyPress.Result {
        let modifiers = press.modifiers.intersection([.shift, .control, .option, .command])
        if press.key == .return, modifiers == .shift { return insertLineBreak() }
        // An input method composing (marked text) owns its keys: Return/Tab commit the composition, never a pick.
        guard let (rows, token) = slashState, modifiers.isEmpty, !fieldHasMarkedText() else { return .ignored }
        let current = SlashPopoverRules.highlightedIndex(slashHighlightID, in: rows)
        switch press.key {
        case .upArrow, .downArrow:
            let row = rows[SlashPopoverRules.moved(current, by: press.key == .upArrow ? -1 : 1, count: rows.count)]
            slashHighlightID = row.id
            AccessibilityNotification.Announcement("/" + row.name).post()
        case .tab: pickSlash(rows[current], forceComplete: true)
        case .return: return pickSlash(rows[current], forceComplete: false) ? .handled : .ignored
        case .escape: slashDismissed = SlashDismissal(text: text, range: token.range)
        default: return .ignored
        }
        return .handled
    }

    /// The focused field editor holds marked text (an input method mid-composition).
    private func fieldHasMarkedText() -> Bool {
        #if os(macOS)
        (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() ?? false
        #else
        false
        #endif
    }

    /// Shift-Return: a line break at the insertion point. A Return the field gets back from `onKeyPress` (`.ignored`)
    /// arrives without its Shift and submits, so the field's text view is asked for the line break directly.
    private func insertLineBreak() -> KeyPress.Result {
        #if os(macOS)
        NSApp.sendAction(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil) ? .handled : .ignored
        #else
        .ignored
        #endif
    }

    /// Replaces the caret's token with `row` (`SlashPopoverRules.pick`, the caret after it) and, when the token is the
    /// whole field and the rules say so, runs the bare command; the popover stays dismissed on that text while it runs.
    /// Mid-prompt a pick only completes. A run while a command is still in flight does nothing (false): `send` would
    /// refuse it after the field was already rewritten.
    @discardableResult
    private func pickSlash(_ row: SlashRow, forceComplete: Bool) -> Bool {
        guard let token = slashToken else { return false }
        let pick = SlashPopoverRules.pick(row, token: token, in: text, forceComplete: forceComplete)
        if pick.runs, isBusy { return false }
        text = pick.text
        selection = TextSelection(insertionPoint: pick.caret)
        guard pick.runs else { return true }
        slashDismissed = SlashDismissal(text: pick.text, range: pick.text.startIndex..<pick.text.endIndex)
        send()
        return true
    }

    private func send() {
        guard ComposerState.canSend(text: text, attachments: attachments, isSending: isBusy, isDisabled: isDisabled) else { return }
        let prompt = text
        let action = SlashCommandPlan.action(
            for: prompt, known: knownCommands,
            status: hasSettingsCommands ? statusBar.map { StatusBarModel($0, now: .now) } : nil,
            canOpenTerminal: onOpenTerminal != nil, canClear: onClear != nil)
        switch action {
        case .send:
            notice = nil
            sendOrWait(prompt)
        case .sendWithNotice(let name):
            notice = .unknownCommand(name)
            sendOrWait(prompt)
        case .reject(let message):
            notice = .invalid(message)
        case .choose(let command, let choices):
            notice = .choices(command: command, choices)
        case .apply(let settings):
            apply(settings)
        case .openTerminal:
            notice = nil
            onOpenTerminal?()
            clearDraft(ifStill: prompt)
        case .clear:
            clear()
        }
    }

    /// Sends `prompt` with `outgoing`. With a draft the send and its answer are the draft's (it outlives this view: the
    /// field empties if unchanged, the items go, a missing one is marked, in the host's state).
    func sendPrompt(_ prompt: String, attachments outgoing: [PromptAttachment]) {
        isSending = true
        if draft == nil { onSend() } // a draft's sends run `onSend` through `sendCount`
        Task {
            let sent = if let draft { await draft.send(prompt, attachments: outgoing) } else { await session.send(prompt) }
            // Only while the field still holds what was sent: text typed during the send stays, here and stored. The view
            // may be gone (tab switched mid-send): `text` changes there fire no onChange, so clear the stored draft explicitly.
            if sent, let next = ComposerState.draftAfterSend(current: text, sent: prompt) {
                draftTask?.cancel()
                onDraftChange(next)
                text = next
            }
            isSending = false
        }
    }

    /// A validated settings pick (typed or chosen): `onPick` surfaces a refusal itself, so the draft clears either way (unless
    /// the person typed something else meanwhile).
    private func apply(_ settings: AgentSettings) {
        notice = nil
        isSending = true
        let typed = text
        Task {
            await onPick?(settings)
            clearDraft(ifStill: typed)
            isSending = false
        }
    }

    private func clear() {
        notice = nil
        isSending = true
        let typed = text
        Task {
            do {
                try await onClear?()
                clearDraft(ifStill: typed)
            } catch {
                notice = .failure((error as? ProtocolError)?.message ?? error.localizedDescription)
            }
            isSending = false
        }
    }
}
