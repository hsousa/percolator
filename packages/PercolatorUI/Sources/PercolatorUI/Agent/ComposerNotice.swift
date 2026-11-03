import SwiftUI

/// An inline message above the composer's field.
enum ComposerNotice: Equatable {
    /// `/name` isn't one of the composer's commands or claude's; the message was sent anyway.
    case unknownCommand(String)
    /// A settings command's argument was refused; the draft is still in the field.
    case invalid(String)
    /// A bare settings command: pick one of these.
    case choices(command: String, [SlashChoice])
    /// `/clear` was refused by the daemon.
    case failure(String)
    /// Attachments that couldn't be added (the draft is full) or restored by a queued message's Edit (#130).
    case attachment(String)

    /// Whether the slash-command popover stays hidden while `notice` shows: a notice that answers a command (a choice list or a
    /// refusal) owns the space above the field; the unknown-command note doesn't compete with a new `/` query.
    static func hidesSlashPopover(_ notice: ComposerNotice?) -> Bool {
        switch notice {
        case .choices, .invalid, .failure: true
        case .unknownCommand, .attachment, nil: false
        }
    }

    /// The unknown-command note: it points at the terminal only when "Open in terminal" is offered.
    static func unknownCommandMessage(_ name: String, canOpenTerminal: Bool) -> String {
        canOpenTerminal
            ? String(localized: "/\(name) isn't a command this agent lists. It was sent as a message; the terminal may know it.", bundle: .module)
            : String(localized: "/\(name) isn't a command this agent lists. It was sent as a message.", bundle: .module)
    }
}

struct ComposerNoticeView: View {
    let notice: ComposerNotice
    /// nil hides "Open in terminal".
    let onOpenTerminal: (() -> Void)?
    let onChoose: (SlashChoice) -> Void

    var body: some View {
        switch notice {
        case .unknownCommand(let name):
            HStack(spacing: Spacing.m) {
                Label {
                    Text(verbatim: ComposerNotice.unknownCommandMessage(name, canOpenTerminal: onOpenTerminal != nil))
                } icon: {
                    Image(systemName: "info.circle")
                }
                .font(.caption).foregroundStyle(.secondary)
                if let onOpenTerminal {
                    Button(action: onOpenTerminal) { Text("Open in terminal", bundle: .module) }
                        .buttonStyle(.link).font(.caption)
                        .accessibilityIdentifier("composer-open-terminal")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("composer-unknown-command")
        case .invalid(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.statusError)
                .accessibilityIdentifier("composer-slash-error")
        case .failure(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.statusError)
                .accessibilityIdentifier("composer-clear-error")
        case .attachment(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.statusWaitingText)
                .accessibilityIdentifier("composer-attachment-notice")
        case .choices(let command, let choices):
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(verbatim: "/\(command)").font(.caption.monospaced()).foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Spacing.s) {
                        ForEach(choices) { choice in
                            Button { onChoose(choice) } label: { Text(verbatim: choice.label) }
                                .buttonStyle(.bordered).controlSize(.small)
                                .accessibilityIdentifier("composer-choice-\(choice.id)")
                        }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("composer-choices")
        }
    }
}
