#if os(macOS)
import SwiftUI

/// When the message was sent, after the toolbar's buttons: a relative label that refreshes every 30 s, with the full date as
/// its tooltip and accessibility value. Not a button and not focusable; it fades with the toolbar it sits in.
struct MessageToolbarTimestamp: View {
    let sentAt: Date
    let rowID: String
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone

    var body: some View {
        let detail = MessageTimestamp.detail(sentAt, locale: locale, timeZone: timeZone)
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let label = MessageTimestamp.label(sentAt, now: context.date, locale: locale, timeZone: timeZone)
            Text(verbatim: label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                // On top of the toolbar's spacing: sets the passive label apart from the buttons.
                .padding(.leading, Spacing.xs)
                .help(detail)
                .accessibilityLabel(Text(verbatim: label))
                .accessibilityValue(Text(verbatim: detail))
                .accessibilityIdentifier("message-time-\(rowID)")
                .messageStripItem(.init(id: "message-time-\(rowID)", role: .text, label: label, value: detail))
        }
    }
}
#endif
