import SwiftUI

/// A top-level message row's content plus its actions: on macOS a fixed strip under the content holding the toolbar,
/// shown while the row is hovered, while one of its buttons has keyboard focus, or always for kinds that ask; elsewhere
/// a context menu with the same actions. The strip is always there, so showing the toolbar never changes the row's height.
struct MessageChrome<Content: View>: View {
    let target: MessageTarget
    /// Lines the toolbar up with the message text (a prompt's text sits right of its accent rule).
    let leadingInset: CGFloat
    @ViewBuilder let content: Content
    @Environment(\.messageActionContext) private var context
    #if os(macOS)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @FocusState private var focusedAction: String?
    #endif

    var body: some View {
        let actions = MessageActions.actions(for: target, context: context)
        #if os(macOS)
        VStack(alignment: .leading, spacing: 0) {
            // VoiceOver reaches the actions on the message itself, without hover.
            content.accessibilityActions { accessibilityActions(actions) }
                .modifier(SentAccessibility(sentAt: target.sentAt))
            strip(actions)
        }
        .contentShape(.rect)
        .onHover { isHovered = $0 }
        #else
        content.contextMenu {
            ForEach(actions) { action in
                Button { action.perform() } label: { Label(action.title, systemImage: action.symbol) }
                    .disabled(!action.isEnabled)
            }
        }
        #endif
    }

    #if os(macOS)
    @ViewBuilder private func accessibilityActions(_ actions: [MessageAction]) -> some View {
        ForEach(actions) { action in
            Button { action.perform() } label: { Text(verbatim: action.title) }.disabled(!action.isEnabled)
        }
    }

    private var isShown: Bool {
        isHovered || focusedAction != nil || MessageActions.toolbarAlwaysVisible(for: target.kind)
            || MessageActions.toolbarForcedVisible(for: target, context: context)
    }

    /// An always-present base carries the id, so the strip stays in the accessibility tree while the toolbar on it is
    /// transparent. A transparent toolbar's buttons leave the tree (VoiceOver doesn't land on invisible buttons; the row's
    /// own actions cover it), so a button's presence is what says the toolbar shows. A `.contain` group exposes no value.
    private func strip(_ actions: [MessageAction]) -> some View {
        Color.clear
            .frame(maxWidth: .infinity, minHeight: MessageActions.stripHeight, maxHeight: MessageActions.stripHeight)
            .overlay(alignment: .leading) {
                MessageToolbar(target: target, actions: actions, focusedAction: $focusedAction) {
                    if let sentAt = target.sentAt { MessageToolbarTimestamp(sentAt: sentAt, rowID: target.rowID) }
                }
                    .padding(.leading, leadingInset)
                    .opacity(isShown ? 1 : 0)
                    // Hidden: clicks in the strip do nothing; the buttons stay focusable so keyboard navigation reveals them.
                    .allowsHitTesting(isShown)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("message-toolbar-\(target.rowID)")
            // One mechanism for every reveal (hover, focus): the fade follows `isShown`, immediate under Reduce Motion.
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: isShown)
    }
    #endif
}

#if os(macOS)
/// The full send date as custom accessibility content on the row, so VoiceOver reads it without the toolbar showing.
/// Custom content leaves the row's label, value and height alone.
private struct SentAccessibility: ViewModifier {
    let sentAt: Date?
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone

    func body(content: Content) -> some View {
        if let sentAt {
            content.accessibilityCustomContent(
                Text("Sent", bundle: #bundle),
                Text(verbatim: MessageTimestamp.detail(sentAt, locale: locale, timeZone: timeZone))
            )
        } else {
            content
        }
    }
}
#endif
