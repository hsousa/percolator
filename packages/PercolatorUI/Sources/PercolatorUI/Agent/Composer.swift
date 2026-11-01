import PercolatorClient
import PercolatorProtocol
import SwiftUI

enum ComposerState {
    static func canSend(text: String, isSending: Bool, isDisabled: Bool = false) -> Bool {
        !isDisabled && !isSending && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Interrupt replaces Send only while a turn runs here; a terminal-mode conversation can't be interrupted from the composer.
    static func showsInterrupt(isTurnActive: Bool, isDisabled: Bool) -> Bool { isTurnActive && !isDisabled }

    /// What the field becomes once a command run with `ranWith` finishes: emptied only while it still holds that text; nil
    /// keeps whatever the person typed (or deleted) meanwhile.
    static func draftAfterCommand(current: String, ranWith: String) -> String? { current == ranWith ? "" : nil }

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
    @State private var text: String
    @State private var draftTask: Task<Void, Never>?
    @State private var isSending = false
    @State private var notice: ComposerNotice?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        session: AgentSession, isTurnActive: Bool, focus: FocusState<Bool>.Binding, isDisabled: Bool = false,
        initialText: String = "", onSend: @escaping () -> Void = {}, onDraftChange: @escaping (String) -> Void = { _ in },
        statusBar: StatusBarModel.Input? = nil, onPick: ((AgentSettings) async -> Void)? = nil,
        onOpenTerminal: (() -> Void)? = nil, onClear: (() async throws -> Void)? = nil,
        insertion: ComposerInsertion? = nil, onEmptyChange: @escaping (Bool) -> Void = { _ in },
        projectCommands: [String]? = nil, hostCommands: [String] = [], providerID: String = "claude",
        providerSlashCommands: Bool = true
    ) {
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
        _text = State(initialValue: initialText)
    }

    private var hasSettingsCommands: Bool { statusBar != nil && onPick != nil }

    private var knownCommands: [String] {
        SlashCommandSource.known(
            live: ComposerState.liveCommands(session.slashCommands, providerSlashCommands: providerSlashCommands),
            project: projectCommands, host: hostCommands)
    }

    /// The popover's entries while it shows: a `/word` is being typed, something matches and no answering notice is up.
    private var slashMatches: [SlashCommandEntry]? {
        guard !ComposerNotice.hidesSlashPopover(notice), let query = SlashCommands.query(in: text) else { return nil }
        let matches = SlashCommands.entries(
            for: query, provider: providerID, commands: knownCommands,
            native: SlashCommandRouter.availableNames(
                hasStatus: hasSettingsCommands, canOpenTerminal: onOpenTerminal != nil, canClear: onClear != nil))
        return matches.isEmpty ? nil : matches
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            if let matches = slashMatches {
                SlashCommandPopover(commands: matches) { text = SlashCommands.completing(text, with: $0) }
                    .background(.regularMaterial, in: .rect(cornerRadius: 10))
                    .transition(.opacity)
            }
            if let notice {
                ComposerNoticeView(notice: notice, onOpenTerminal: onOpenTerminal, onChoose: { apply($0.settings) })
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            if let failure = session.failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.statusError)
            }
            HStack(alignment: .bottom, spacing: Spacing.m) {
                TextField(text: $text, axis: .vertical) {
                    if isDisabled {
                        Text("The conversation is open in a terminal", bundle: .module)
                    } else {
                        Text("Message the agent", bundle: .module)
                    }
                }
                .textFieldStyle(.plain)
                .lineLimit(1...8)
                .onSubmit(send)
                .disabled(isDisabled)
                .focused(focus)
                .accessibilityIdentifier("composer-field")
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
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: slashMatches != nil)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: showsInterrupt && showsSendWhileBusy)
        .padding(Spacing.l)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer")
        .padding(Spacing.l)
        .onChange(of: text) { _, new in
            // Typing dismisses a notice; an emptied field (sent) keeps the one the send raised.
            if !new.isEmpty { notice = nil }
            scheduleDraft(new)
        }
        .onChange(of: ComposerState.isEmpty(text), initial: true) { _, empty in onEmptyChange(empty) }
        .onChange(of: insertion) { _, new in
            guard let new else { return }
            text = ComposerState.text(afterTaking: new.text, current: text)
        }
        .onDisappear { flushDraft() }
    }

    private var showsInterrupt: Bool { ComposerState.showsInterrupt(isTurnActive: isTurnActive, isDisabled: isDisabled) }
    private var showsSendWhileBusy: Bool { ComposerState.showsSendWhileBusy(text: text, isTurnActive: isTurnActive) }

    /// Send, alone while idle; beside Interrupt while a turn runs and there is text (the daemon queues it).
    private var sendButton: some View {
        Button(action: send) {
            Label { Text("Send", bundle: .module) } icon: { Image(systemName: "arrow.up.circle.fill") }
        }
        .labelStyle(.iconOnly).buttonStyle(.plain).font(.title2)
        .disabled(!ComposerState.canSend(text: text, isSending: isSending, isDisabled: isDisabled))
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

    private func send() {
        guard ComposerState.canSend(text: text, isSending: isSending, isDisabled: isDisabled) else { return }
        let prompt = text
        let action = SlashCommandPlan.action(
            for: prompt, known: knownCommands,
            status: hasSettingsCommands ? statusBar.map { StatusBarModel($0, now: .now) } : nil,
            canOpenTerminal: onOpenTerminal != nil, canClear: onClear != nil)
        switch action {
        case .send:
            notice = nil
            sendPrompt(prompt)
        case .sendWithNotice(let name):
            notice = .unknownCommand(name)
            sendPrompt(prompt)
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

    private func sendPrompt(_ prompt: String) {
        isSending = true
        onSend()
        Task {
            if await session.send(prompt) {
                // The view may be gone (tab switched mid-send): `text` changes there fire no onChange, so clear the stored draft explicitly.
                draftTask?.cancel()
                onDraftChange("")
                if text == prompt { text = "" }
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
