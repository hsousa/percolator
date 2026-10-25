import PercolatorClient
import PercolatorProtocol
import SwiftUI

enum ComposerState {
    static func canSend(text: String, isSending: Bool, isDisabled: Bool = false) -> Bool {
        !isDisabled && !isSending && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Interrupt replaces Send only while a turn runs here; a terminal-mode conversation can't be interrupted from the composer.
    static func showsInterrupt(isTurnActive: Bool, isDisabled: Bool) -> Bool { isTurnActive && !isDisabled }
}

/// The glass capsule pinned under the transcript: multiline field, model, effort and permission mode as read-only labels,
/// send (return; shift-return for a newline) or interrupt while a turn runs.
struct Composer: View {
    let session: AgentSession
    /// From the daemon (`AgentActivity`): Interrupt replaces Send while a turn runs.
    let isTurnActive: Bool
    let focus: FocusState<Bool>.Binding
    /// The conversation runs in a terminal: nothing can be sent from here.
    var isDisabled = false
    /// Called as a prompt is sent, before the daemon echoes it.
    var onSend: () -> Void = {}
    /// Reports the unsent text (debounced while typing, at once when emptied or on disappear) so the caller can keep it as a draft.
    var onDraftChange: (String) -> Void = { _ in }
    @State private var text: String
    @State private var draftTask: Task<Void, Never>?
    @State private var isSending = false

    init(
        session: AgentSession, isTurnActive: Bool, focus: FocusState<Bool>.Binding, isDisabled: Bool = false,
        initialText: String = "", onSend: @escaping () -> Void = {}, onDraftChange: @escaping (String) -> Void = { _ in }
    ) {
        self.session = session
        self.isTurnActive = isTurnActive
        self.focus = focus
        self.isDisabled = isDisabled
        self.onSend = onSend
        self.onDraftChange = onDraftChange
        _text = State(initialValue: initialText)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            if let query = SlashCommands.query(in: text),
               case let matches = SlashCommands.matches(for: query, in: session.conversation.info?.slashCommands ?? []),
               !matches.isEmpty {
                SlashCommandPopover(commands: matches) { text = SlashCommands.completing(text, with: $0) }
                    .background(.regularMaterial, in: .rect(cornerRadius: 10))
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
                if ComposerState.showsInterrupt(isTurnActive: isTurnActive, isDisabled: isDisabled) {
                    Button {
                        Task { await session.interrupt() }
                    } label: {
                        Label { Text("Interrupt", bundle: .module) } icon: { Image(systemName: "stop.circle.fill") }
                    }
                    .labelStyle(.iconOnly).buttonStyle(.plain).font(.title2)
                    .keyboardShortcut(".", modifiers: .command)
                    .accessibilityIdentifier("composer-interrupt")
                } else {
                    Button(action: send) {
                        Label { Text("Send", bundle: .module) } icon: { Image(systemName: "arrow.up.circle.fill") }
                    }
                    .labelStyle(.iconOnly).buttonStyle(.plain).font(.title2)
                    .disabled(!ComposerState.canSend(text: text, isSending: isSending, isDisabled: isDisabled))
                    .accessibilityIdentifier("composer-send")
                }
            }
            if let info = session.conversation.info {
                HStack(spacing: Spacing.m) {
                    if let model = info.model { Label(model, systemImage: "cpu") }
                    if let mode = info.permissionMode { Label(mode, systemImage: "lock.shield") }
                    if let effort = info.effort { Label(effort, systemImage: "gauge.with.dots.needle.50percent") }
                }
                .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(Spacing.l)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .padding(Spacing.l)
        .onChange(of: text) { _, new in scheduleDraft(new) }
        .onDisappear { flushDraft() }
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

    private func send() {
        guard ComposerState.canSend(text: text, isSending: isSending, isDisabled: isDisabled) else { return }
        let prompt = text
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
}
