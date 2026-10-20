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
    @State private var text = ""
    @State private var isSending = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            if let query = SlashCommands.query(in: text),
               case let matches = SlashCommands.matches(for: query, in: session.conversation.info?.slashCommands ?? []),
               !matches.isEmpty {
                SlashCommandPopover(commands: matches) { text = SlashCommands.completing(text, with: $0) }
                    .background(.regularMaterial, in: .rect(cornerRadius: 10))
            }
            if let failure = session.failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red)
            }
            HStack(alignment: .bottom, spacing: Spacing.m) {
                TextField(text: $text, axis: .vertical) {
                    if isDisabled { Text("The conversation is open in a terminal", bundle: .module) } else { Text("Message the agent", bundle: .module) }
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
    }

    private func send() {
        guard ComposerState.canSend(text: text, isSending: isSending, isDisabled: isDisabled) else { return }
        let prompt = text
        isSending = true
        onSend()
        Task {
            if await session.send(prompt), text == prompt { text = "" }
            isSending = false
        }
    }
}
