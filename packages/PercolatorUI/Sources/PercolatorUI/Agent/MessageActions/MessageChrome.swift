import CoreGraphics
import SwiftUI

/// Where a message's action strip sits (#739), for the hosted rows' `MessageChrome` and the drawn rows' table overlay
/// alike: a reply's toolbar at the leading edge, a prompt's and a queued prompt's under their right-aligned bubble.
enum MessageStripPlacement {
    enum Alignment: Equatable, Sendable {
        case leading, trailing

        var swiftUI: SwiftUI.Alignment { self == .leading ? .leading : .trailing }
    }

    static func alignment(for kind: MessageKind) -> Alignment { kind == .reply ? .leading : .trailing }

    /// A drawn row's strip in the table: across its content column (`contentX` from the row's leading edge,
    /// `columnWidth` wide), `MessageActions.stripHeight` tall, right under the row's content: at the top of the row's
    /// gap below it (`gapBelow`, #1338; `TranscriptGap` keeps it at least that tall), as the hosted row's strip sits
    /// under its content.
    static func rect(rowFrame: CGRect, gapBelow: Double, contentX: Double, columnWidth: Double) -> CGRect {
        CGRect(x: rowFrame.minX + contentX, y: rowFrame.maxY - gapBelow, width: columnWidth, height: MessageActions.stripHeight)
    }
}

/// A top-level message row's content plus its actions: on macOS a fixed strip under the content holding the toolbar,
/// shown while the row is hovered, while one of its buttons has keyboard focus, or always for kinds that ask; elsewhere
/// a context menu with the same actions. The strip is always there, so showing the toolbar never changes the row's height.
struct MessageChrome<Content: View>: View {
    let target: MessageTarget
    @ViewBuilder let content: Content
    @Environment(\.messageActionContext) private var context
    #if os(macOS)
    @State private var isHovered = false
    #endif

    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 0) {
            // VoiceOver reaches the actions on the message itself, without hover.
            content.accessibilityActions { accessibilityActions(MessageActions.actions(for: target, context: context)) }
                .modifier(SentAccessibility(sentAt: target.sentAt))
            MessageStrip(target: target, isHovered: isHovered)
        }
        .contentShape(.rect)
        .onHover { isHovered = $0 }
        #else
        content.contextMenu {
            ForEach(MessageActions.actions(for: target, context: context)) { action in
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
    #endif
}

#if os(macOS)
/// A message's action strip (`MessageActions.stripHeight` tall, its row's width): the toolbar shown while `isHovered`,
/// while one of its buttons has keyboard focus (SwiftUI's on a hosted row, `keyboardFocus` on a drawn one), or always for
/// kinds that ask. Under a hosted row's content
/// (`MessageChrome`) and in the drawn rows' table overlay (`TranscriptChromeOverlay`).
struct MessageStrip: View {
    /// The strip's coordinate space: where its reported items are (`MessageStripReport.Item.frame`).
    static let space = "message-strip"

    let target: MessageTarget
    let isHovered: Bool
    /// The button a drawn row's keyboard focus is on (#200; the table's, `MessageStripKeyFocus`): the toolbar shows with it
    /// drawn focused.
    var keyboardFocus: String?
    @Environment(\.messageActionContext) private var context
    @Environment(\.messageStripReporter) private var reporter
    @State private var items: [MessageStripReport.Item] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focusedAction: String?

    private var isShown: Bool {
        isHovered || focusedAction != nil || keyboardFocus != nil || MessageActions.toolbarAlwaysVisible(for: target.kind)
            || MessageActions.toolbarForcedVisible(for: target, context: context)
    }

    /// An always-present base carries the id, so the strip stays in the accessibility tree while it has no toolbar. The
    /// toolbar exists only while shown (#788: a table's strips are built per switch, most never hovered); a hidden strip's
    /// buttons are absent (VoiceOver and the keyboard reach the row's own actions: its accessibility actions and menu), so
    /// a button's presence is what says the toolbar shows. A `.contain` group exposes no value.
    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, minHeight: MessageActions.stripHeight, maxHeight: MessageActions.stripHeight)
            .overlay(alignment: MessageStripPlacement.alignment(for: target.kind).swiftUI) {
                if isShown {
                    MessageToolbar(target: target, actions: MessageActions.actions(for: target, context: context),
                                   focusedAction: $focusedAction, keyboardFocus: keyboardFocus) {
                        if let sentAt = target.sentAt { MessageToolbarTimestamp(sentAt: sentAt, rowID: target.rowID) }
                    }
                    .transition(.opacity)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("message-toolbar-\(target.rowID)")
            .coordinateSpace(.named(Self.space))
            .onPreferenceChange(MessageStripItemsKey.self) { items = $0 }
            .onChange(of: MessageStripReport(isShown: isShown, items: items), initial: true) { _, report in
                reporter?.report(target.rowID, report)
            }
            // One mechanism for every reveal (hover, focus): the fade follows `isShown`, immediate under Reduce Motion.
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: isShown)
    }
}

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
