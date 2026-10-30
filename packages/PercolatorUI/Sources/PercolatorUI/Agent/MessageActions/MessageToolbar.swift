#if os(macOS)
import SwiftUI

/// The buttons under a message, in `MessageActions` order, then a trailing accessory (#146's timestamp). Shown and hidden
/// by `MessageChrome`; a button flashes its confirmation symbol after it runs.
struct MessageToolbar<Accessory: View>: View {
    let target: MessageTarget
    let actions: [MessageAction]
    let focusedAction: FocusState<String?>.Binding
    @ViewBuilder let accessory: Accessory
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmed: String?
    @State private var confirmationTask: Task<Void, Never>?

    /// How long a confirmation symbol shows: 1.5 s, or the `PercolatorMessageConfirmationSeconds` default when positive
    /// (UI tests pass it as a launch argument: XCUITest's post-click idle wait can outlast 1.5 s and miss the flash).
    static var confirmationDuration: Duration {
        let seconds = UserDefaults.standard.double(forKey: "PercolatorMessageConfirmationSeconds")
        return seconds > 0 ? .seconds(seconds) : .milliseconds(1500)
    }

    var body: some View {
        HStack(spacing: Spacing.xs) {
            ForEach(actions) { action in button(action) }
            accessory
        }
        .onDisappear { confirmationTask?.cancel() }
    }

    private func button(_ action: MessageAction) -> some View {
        Button { run(action) } label: {
            switch action.style {
            case .icon:
                Image(systemName: confirmed == action.id ? action.confirmationSymbol ?? action.symbol : action.symbol)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 22, height: 22)
            case .labeled:
                Text(verbatim: action.title).padding(.horizontal, Spacing.m).frame(height: 22)
            }
        }
        .buttonStyle(MessageToolbarButtonStyle(prominent: action.style == .labeled))
        .disabled(!action.isEnabled)
        .focused(focusedAction, equals: action.id)
        .help(Text(verbatim: "\(action.title)\n\(action.detail)"))
        .accessibilityLabel(Text(verbatim: action.title))
        .accessibilityHint(Text(verbatim: action.detail))
        .accessibilityValue(Text(verbatim: confirmed == action.id ? (action.confirmation ?? "") : ""))
        .accessibilityIdentifier("message-action-\(action.id)-\(target.rowID)")
    }

    private func run(_ action: MessageAction) {
        action.perform()
        guard action.confirmationSymbol != nil || action.confirmation != nil else { return }
        if let confirmation = action.confirmation { AccessibilityNotification.Announcement(confirmation).post() }
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { confirmed = action.id }
        confirmationTask?.cancel()
        confirmationTask = Task {
            try? await Task.sleep(for: Self.confirmationDuration)
            guard !Task.isCancelled else { return }
            withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { confirmed = nil }
        }
    }
}

/// Secondary-coloured symbol with a hover background, as in Claude Desktop's message toolbar.
private struct MessageToolbarButtonStyle: ButtonStyle {
    let prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        MessageToolbarButtonLabel(configuration: configuration, prominent: prominent)
    }
}

/// A view (not the style) owns the hover state.
private struct MessageToolbarButtonLabel: View {
    let configuration: ButtonStyleConfiguration
    let prominent: Bool
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .font(.callout)
            .foregroundStyle(prominent ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .opacity(isEnabled ? 1 : 0.4)
            .background(
                (prominent || isHovered || configuration.isPressed) ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear),
                in: .rect(cornerRadius: 5)
            )
            .contentShape(.rect)
            .onHover { isHovered = $0 }
    }
}
#endif
